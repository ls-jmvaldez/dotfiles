#!/usr/bin/env bash
# PreToolUse hook (Bash, Write, Edit, MultiEdit): blocks any claude-screenshots/ path that
# breaks the naming convention. Reads, ls, open and similar read-only verbs pass; mv/cp are
# judged by their destination only.
#
# Stdout MUST be clean JSON. All other output goes to /dev/null.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/screenshot-convention.sh" >/dev/null 2>&1

INPUT=$(cat)
TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)

deny() {
  local msg reason
  msg="Blocked: screenshot path breaks the naming convention. Offending path: $1 ($SS_ERR). $SS_CONVENTION"
  reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null)
  printf '{"decision":"block","reason":%s}' "$reason"
  exit 0
}

TOKEN_RE='claude-screenshots/[^[:space:]"'"'"'`;|&<>()]*'
READ_VERBS=" ls open cat file stat find du head tail wc identify tree grep rg jq less qlmanage "
WRITE_VERBS=" mv cp rsync install ln "

case "$TOOL" in
  Write | Edit | MultiEdit | NotebookEdit)
    P=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
    case "$P" in
      *claude-screenshots/*)
        tail="${P#*claude-screenshots/}"
        check_tail "$tail" >/dev/null 2>&1 || deny "$P" ;;
    esac
    ;;
  Bash)
    CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
    case "$CMD" in *claude-screenshots/*) ;; *) exit 0 ;; esac
    while IFS= read -r seg || [ -n "$seg" ]; do
      case "$seg" in *claude-screenshots/*) ;; *) continue ;; esac
      words=$(printf '%s' "$seg" | sed -E 's/^[[:space:]]+//; s/^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)+//')
      verb="${words%%[[:space:]]*}"
      verb="${verb##*/}"
      if [[ "$READ_VERBS" == *" $verb "* ]] && ! printf '%s' "$seg" | grep -qE '>|-delete|-exec'; then
        continue
      fi
      if [[ "$WRITE_VERBS" == *" $verb "* ]]; then
        last=$(printf '%s' "$words" | awk '{print $NF}' | tr -d "\"'")
        case "$last" in *claude-screenshots/*) ;; *) continue ;; esac
        paths="${last#*claude-screenshots/}"
        paths="claude-screenshots/$paths"
      else
        paths=$(printf '%s' "$seg" | grep -oE "$TOKEN_RE" 2>/dev/null)
      fi
      while IFS= read -r p || [ -n "$p" ]; do
        [ -z "$p" ] && continue
        tail="${p#claude-screenshots/}"
        check_tail "$tail" >/dev/null 2>&1 || deny "~/Documents/$p"
      done <<<"$paths"
    done < <(printf '%s' "$CMD" | perl -pe 's/(&&|\|\||;|\|)/\n/g')
    ;;
esac
exit 0
