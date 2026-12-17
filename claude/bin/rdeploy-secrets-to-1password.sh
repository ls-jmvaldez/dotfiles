#!/usr/bin/env bash
# Copies rdeploy secrets or variables into a 1Password item without printing them.
# This is the only script secret-display-guard.sh lets use rdeploy's value flag.
#
#   rdeploy-secrets-to-1password.sh --project <p> --environment <env> --region <r> \
#       --title <item title> --vault <vault> KEY [KEY...]
#
# Values live only in shell variables and the environment of jq (never argv).
# Output is `created|updated <title>` plus field labels, or `failed at <step>`.
# Production environments are refused.

set -u

ACCOUNT="pplsi.1password.com"
RDEPLOY_DIR="$HOME/Public/source/rdeploy"
ENV_FILE="$HOME/.rdeploy/identity.op"
REDACT="$HOME/.config/dotfiles/claude/skills/rdeploy-config/scripts/redact_log.py"

fail() {
    printf 'failed at %s: %s\n' "$1" "$2"
    exit 1
}

PROJECT="" ENVIRONMENT="" REGION="" TITLE="" VAULT=""
KEYS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --project) PROJECT=${2:-}; shift 2 ;;
        --environment) ENVIRONMENT=${2:-}; shift 2 ;;
        --region) REGION=${2:-}; shift 2 ;;
        --title) TITLE=${2:-}; shift 2 ;;
        --vault) VAULT=${2:-}; shift 2 ;;
        --*) fail args "unknown flag $1" ;;
        *) KEYS+=("$1"); shift ;;
    esac
done

[ -n "$PROJECT" ] && [ -n "$ENVIRONMENT" ] && [ -n "$REGION" ] && [ -n "$TITLE" ] && [ -n "$VAULT" ] \
    && [ "${#KEYS[@]}" -gt 0 ] || fail args "need --project --environment --region --title --vault and at least one KEY"

case "$(printf '%s' "$ENVIRONMENT" | tr '[:upper:]' '[:lower:]')" in
    *prod*) fail args "production environments do not go through this script" ;;
esac

rdeploy_simple() {
    (
        cd "$RDEPLOY_DIR" || exit 1
        IDENTITIES_URL=https://identities.api.legalshield.com op run --account "$ACCOUNT" --env-file "$ENV_FILE" -- \
            "$@" 2>/dev/null
    )
}

SECRETS_OUT=$(rdeploy_simple rancher2/list_secrets.sh --project "$PROJECT" --environment "$ENVIRONMENT" --region "$REGION" --display-values --simple) \
    || fail "read secrets" "rdeploy list_secrets.sh exited non-zero"
VARS_OUT=$(rdeploy_simple rancher2/list_variables.sh --project "$PROJECT" --environment "$ENVIRONMENT" --region "$REGION" --simple) \
    || VARS_OUT=""

lookup() {
    local line
    while IFS= read -r line; do
        if [ "${line%%=*}" = "$2" ]; then
            printf '%s' "${line#*=}"
            return 0
        fi
    done <<<"$1"
    return 1
}

i=0
for K in "${KEYS[@]}"; do
    V=""
    if V=$(lookup "$SECRETS_OUT" "$K") && [ "$V" != "[not found]" ] && [ "$V" != "[not displayed]" ]; then :
    elif V=$(lookup "$VARS_OUT" "$K"); then :
    else
        unset SECRETS_OUT VARS_OUT V
        fail "lookup" "key $K not found in secrets or variables for $PROJECT $ENVIRONMENT-$REGION"
    fi
    [ -n "$V" ] || fail "lookup" "key $K is empty"
    export "VAL_$i=$V"
    i=$((i + 1))
done
unset SECRETS_OUT VARS_OUT V

export ITEM_TITLE="$TITLE" FIELD_LABELS
FIELD_LABELS=$(printf '%s\n' "${KEYS[@]}")
export NOTE_TEXT="Copied from rdeploy: project $PROJECT, environment $ENVIRONMENT-$REGION, on $(date +%F)."

ITEM_JSON=$(jq -n '
  {
    title: $ENV.ITEM_TITLE,
    category: "API_CREDENTIAL",
    fields: (
      ($ENV.FIELD_LABELS | split("\n") | to_entries | map({
        id: .value, label: .value, type: "CONCEALED", value: $ENV["VAL_\(.key)"]
      }))
      + [{id: "notesPlain", label: "notes", type: "STRING", value: $ENV.NOTE_TEXT}]
    )
  }') || fail "build item" "jq failed"
for ((n = 0; n < i; n++)); do unset "VAL_$n"; done

if op item get "$TITLE" --vault "$VAULT" --account "$ACCOUNT" >/dev/null 2>&1; then
    printf '%s' "$ITEM_JSON" | op item edit "$TITLE" --vault "$VAULT" --account "$ACCOUNT" --template /dev/stdin >/dev/null 2>&1 \
        || fail "op item edit" "1Password rejected the update"
    RESULT=updated
else
    printf '%s' "$ITEM_JSON" | op item create --account "$ACCOUNT" --vault "$VAULT" --template /dev/stdin >/dev/null 2>&1 \
        || fail "op item create" "1Password rejected the create"
    RESULT=created
fi
unset ITEM_JSON

REFS=()
for K in "${KEYS[@]}"; do REFS+=("op://$VAULT/$TITLE/$K"); done
python3 -I "$REDACT" "${REFS[@]}" >/dev/null 2>&1 || fail "redact log" "redact_log.py exited non-zero (item was $RESULT)"

printf '%s %s (fields: %s)\n' "$RESULT" "$TITLE" "${KEYS[*]}"
