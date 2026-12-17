#!/usr/bin/env bash
# PostToolUse hook (Bash): catches files written by scripts the PreToolUse guard cannot see.
# Scans the screenshots root for files changed in the last 10 minutes that break the naming
# convention and reports each with its correct form. Older files are left alone.
#
# Stdout MUST be clean JSON. All other output goes to /dev/null.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/screenshot-convention.sh" >/dev/null 2>&1

ROOT="${CLAUDE_SCREENSHOTS_ROOT:-$HOME/Documents/claude-screenshots}"
[ -d "$ROOT" ] || exit 0
cat >/dev/null

lines=""
while IFS= read -r f; do
  rel="${f#"$ROOT"/}"
  [ "${rel##*/}" = ".DS_Store" ] && continue
  if ! check_tail "$rel" >/dev/null 2>&1; then
    lines="${lines}- ~/Documents/claude-screenshots/${rel} -> $(suggest_path "$rel")"$'\n'
  fi
done < <(find "$ROOT" -type f -mmin -10 2>/dev/null)

[ -z "$lines" ] && exit 0
msg="Screenshot naming violation. These files were written in the last 10 minutes and break the convention. Rename each with mv (do not delete the content):"$'\n'"${lines}${SS_CONVENTION}"
reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null)
printf '{"decision":"block","reason":%s}' "$reason"
exit 0
