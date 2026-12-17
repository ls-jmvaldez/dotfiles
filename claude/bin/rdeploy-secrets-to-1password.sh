#!/usr/bin/env bash
# Copies rdeploy secrets or variables into a 1Password item without printing them, and can
# refresh the same KEY lines of a local env file from that item.
# This is the only script secret-display-guard.sh lets use rdeploy's value flag.
#
#   rdeploy-secrets-to-1password.sh --project <p> --environment <env> --region <r> \
#       --title <item title> --vault <vault> [--env-file <path>] KEY [KEY...]
#
# Values live only in shell variables, the environment of jq (never argv), and scratch files
# (umask 077) that are deleted on exit. Output is `created|updated <title>` plus field labels,
# an env-file summary of names and lengths when --env-file is given, or `failed at <step>`.
# Production environments are refused. The region is lowercased and `<env>-0` becomes `<env>`.

set -u
umask 077

ACCOUNT="pplsi.1password.com"
RDEPLOY_DIR="$HOME/Public/source/rdeploy"
ENV_FILE="$HOME/.rdeploy/identity.op"
REDACT="$HOME/.config/dotfiles/claude/skills/rdeploy-config/scripts/redact_log.py"

SCRATCH=""
cleanup() { [ -z "$SCRATCH" ] || rm -rf "$SCRATCH"; }
trap cleanup EXIT

fail() {
    printf 'failed at %s: %s\n' "$1" "$2"
    exit 1
}

PROJECT="" ENVIRONMENT="" REGION="" TITLE="" VAULT="" TARGET=""
KEYS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --project) PROJECT=${2:-}; shift 2 ;;
        --environment) ENVIRONMENT=${2:-}; shift 2 ;;
        --region) REGION=${2:-}; shift 2 ;;
        --title) TITLE=${2:-}; shift 2 ;;
        --vault) VAULT=${2:-}; shift 2 ;;
        --env-file) TARGET=${2:-}; shift 2 ;;
        --*) fail args "unknown flag $1" ;;
        *) KEYS+=("$1"); shift ;;
    esac
done

[ -n "$PROJECT" ] && [ -n "$ENVIRONMENT" ] && [ -n "$REGION" ] && [ -n "$TITLE" ] && [ -n "$VAULT" ] \
    && [ "${#KEYS[@]}" -gt 0 ] || fail args "need --project --environment --region --title --vault and at least one KEY"

REGION=$(printf '%s' "$REGION" | tr '[:upper:]' '[:lower:]')
ENVIRONMENT=$(printf '%s' "$ENVIRONMENT" | tr '[:upper:]' '[:lower:]')
ENVIRONMENT=${ENVIRONMENT%-0}

case "$ENVIRONMENT" in
    *prod*) fail args "production environments do not go through this script" ;;
esac

for K in "${KEYS[@]}"; do
    printf '%s' "$K" | grep -qE '^[A-Za-z_][A-Za-z0-9_]*$' || fail args "invalid key name: $K"
done

# Each file the script touches is checked before the first remote call, so a bad request has no side effects.
if [ -n "$TARGET" ]; then
    [ -f "$TARGET" ] || fail "env file" "$TARGET is not a file"
    for K in "${KEYS[@]}"; do
        [ "$K" != LAUNCHDARKLY_SDK_KEY ] || fail "env file" "LAUNCHDARKLY_SDK_KEY must stay as is: deployed and local read different LaunchDarkly environments"
        N=$(grep -c "^${K}=" "$TARGET")
        [ "$N" = 1 ] || fail "env file" "expected exactly one $K= line in $TARGET, found $N"
    done
fi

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
      + [{id: "notesPlain", label: "notesPlain", type: "STRING", purpose: "NOTES", value: $ENV.NOTE_TEXT}]
    )
  }') || fail "build item" "jq failed"
for ((n = 0; n < i; n++)); do unset "VAL_$n"; done

# Item ids are metadata, so listing them is safe. References use the id because op:// rejects "(" in titles.
find_item_ids() {
    local listing
    listing=$(op item list --vault "$VAULT" --account "$ACCOUNT" --format json 2>/dev/null) || return 1
    printf '%s' "$listing" | jq -r --arg t "$TITLE" '.[] | select(.title == $t) | .id'
}

IDS=$(find_item_ids) || fail "op item list" "could not list items in $VAULT"
COUNT=$(printf '%s' "$IDS" | grep -c .)
[ "$COUNT" -le 1 ] || fail "op item list" "$COUNT items titled \"$TITLE\" in $VAULT; remove the duplicates first"

if [ "$COUNT" = 1 ]; then
    printf '%s' "$ITEM_JSON" | op item edit "$IDS" --vault "$VAULT" --account "$ACCOUNT" >/dev/null 2>&1 \
        || fail "op item edit" "1Password rejected the update"
    RESULT=updated
else
    printf '%s' "$ITEM_JSON" | op item create --account "$ACCOUNT" --vault "$VAULT" >/dev/null 2>&1 \
        || fail "op item create" "1Password rejected the create"
    RESULT=created
fi
unset ITEM_JSON

IDS=$(find_item_ids) || fail "op item list" "could not re-list items in $VAULT (item was $RESULT)"
[ "$(printf '%s' "$IDS" | grep -c .)" = 1 ] || fail "op item list" "expected exactly one item titled \"$TITLE\" after $RESULT"
ITEM_ID=$IDS

if [ -n "$TARGET" ]; then
    SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/rdeploy-env.XXXXXX") || fail "env file" "could not create scratch directory"
    TEMPLATE="$SCRATCH/template" INJECTED="$SCRATCH/injected" CANDIDATE="$SCRATCH/candidate"

    # Template holds only the KEY lines, each keeping its original quote style, so no other
    # value in the file is ever copied into scratch.
    : >"$TEMPLATE"
    for K in "${KEYS[@]}"; do
        LINE=$(grep "^${K}=" "$TARGET")
        REST=${LINE#*=}
        case "${REST:0:1}" in
            '"') Q='"' ;;
            "'") Q="'" ;;
            *) Q="" ;;
        esac
        printf '%s=%s{{ op://%s/%s/%s }}%s\n' "$K" "$Q" "$VAULT" "$ITEM_ID" "$K" "$Q" >>"$TEMPLATE"
    done
    unset LINE REST

    op inject --account "$ACCOUNT" -i "$TEMPLATE" -o "$INJECTED" -f >/dev/null 2>&1 \
        || fail "op inject" "1Password could not render the KEY lines (env file untouched)"

    awk 'NR == FNR { k = substr($0, 1, index($0, "=") - 1); map[k] = $0; next }
         { k = substr($0, 1, index($0, "=") - 1); if (k in map) print map[k]; else print $0 }' \
        "$INJECTED" "$TARGET" >"$CANDIDATE" \
        || fail "env file" "could not build the new file (env file untouched)"

    OLD_LINES=$(awk 'END { print NR }' "$TARGET")
    NEW_LINES=$(awk 'END { print NR }' "$CANDIDATE")
    [ "$OLD_LINES" = "$NEW_LINES" ] || fail "env file" "line count changed from $OLD_LINES to $NEW_LINES (env file untouched)"
    ! grep -qF '{{' "$CANDIDATE" || fail "env file" "unrendered template text in the new file (env file untouched)"
    ! grep -qF 'concealed by 1Password' "$CANDIDATE" || fail "env file" "1Password mask text in the new file (env file untouched)"
    for K in "${KEYS[@]}"; do
        [ "$(grep -c "^${K}=" "$CANDIDATE")" = 1 ] || fail "env file" "$K is not present exactly once in the new file (env file untouched)"
    done
    CHANGED=$(diff "$TARGET" "$CANDIDATE" | grep -c '^>')
    [ "$CHANGED" -le "${#KEYS[@]}" ] || fail "env file" "$CHANGED lines differ, more than the ${#KEYS[@]} requested (env file untouched)"

    BACKUP="$TARGET.bak.$(date +%s)"
    cp -p "$TARGET" "$BACKUP" || fail "env file" "backup failed (env file untouched)"
    cp "$CANDIDATE" "$TARGET" || fail "env file" "replace failed; backup is $BACKUP"

    printf 'env file updated: %s\nbackup: %s\nlines: %s\n' "$TARGET" "$BACKUP" "$NEW_LINES"
    for K in "${KEYS[@]}"; do
        VALUE=$(grep "^${K}=" "$TARGET")
        VALUE=${VALUE#*=}
        case "${VALUE:0:1}" in
            '"' | "'") VALUE=${VALUE#?}; VALUE=${VALUE%?} ;;
        esac
        MASKED=false
        case "$VALUE" in *"concealed by"*) MASKED=true ;; esac
        printf '  %s length=%s masked:%s\n' "$K" "${#VALUE}" "$MASKED"
    done
    unset VALUE
fi

REFS=()
for K in "${KEYS[@]}"; do REFS+=("op://$VAULT/$ITEM_ID/$K"); done
REDACT_OUT=$(python3 -I "$REDACT" "${REFS[@]}" 2>&1) \
    || fail "redact log" "redact_log.py exited non-zero (item was $RESULT): $(printf '%s' "$REDACT_OUT" | tail -1)"

printf '%s %s (fields: %s)\nredact: ok (%s)\n' "$RESULT" "$TITLE" "${KEYS[*]}" "$(printf '%s' "$REDACT_OUT" | tail -1)"
