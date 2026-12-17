#!/usr/bin/env bash
# Tests for screenshot-path-guard.sh and screenshot-backstop.sh.
#   bash claude/hooks/tests/screenshot-guard.test.sh
set -uo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
CS="claude-screenshots"
R="~/Documents/$CS"
H="$HOME/Documents/$CS"
pass=0
fail=0

t() { # name expect(allow|block) tool value
	local out dec
	if [ "$3" = Bash ]; then
		out=$(jq -n --arg v "$4" '{tool_name:"Bash",tool_input:{command:$v}}' | bash "$D/screenshot-path-guard.sh")
	else
		out=$(jq -n --arg t "$3" --arg v "$4" '{tool_name:$t,tool_input:{file_path:$v}}' | bash "$D/screenshot-path-guard.sh")
	fi
	if [ -z "$out" ]; then dec=allow; else dec=$(printf '%s' "$out" | jq -r .decision 2>/dev/null || echo BADJSON); fi
	if [ "$dec" = "$2" ]; then
		pass=$((pass + 1))
		echo "ok    $2  $1"
	else
		fail=$((fail + 1))
		echo "FAIL  want $2 got $dec  $1"
	fi
}

t "jira light" allow Write "$H/COREAPP1-4561/COREAPP1-4561-01-search-200-light.png"
t "jira dark" allow Write "$H/COREAPP1-4561/COREAPP1-4561-01-search-200-dark.png"
t "pr mp4" allow Write "$H/pr484/pr484-02-flow.mp4"
t "nested still" allow Write "$H/COREAPP1-4397/pr498-action-bar-and-dialogs/COREAPP1-4397-44-pr498-approve-dialog-apply-cash-error-light.png"
t "nested video" allow Write "$H/COREAPP1-4397/pr499-mar-page-wiring/COREAPP1-4397-40-pr499-approve-apply-cash-refund-processing.mp4"
t "nested bare pr folder" allow Write "$H/COREAPP1-4397/pr498/COREAPP1-4397-01-pr498-bar-dark.png"
t "nested folder mismatch" block Write "$H/COREAPP1-4397/pr498-action-bar/COREAPP1-4397-01-pr497-bar-light.png"
t "nested prefix lookalike" block Write "$H/COREAPP1-4397/pr49/COREAPP1-4397-01-pr498-bar-light.png"
t "nested missing pr subject" block Write "$H/COREAPP1-4397/pr498-action-bar/COREAPP1-4397-01-bar-light.png"
t "non-pr subfolder" block Write "$H/COREAPP1-4397/action-bar/COREAPP1-4397-01-pr498-bar-light.png"
t "uppercase slug" block Write "$H/COREAPP1-4397/pr498-Action/COREAPP1-4397-01-pr498-bar-light.png"
t "two levels deep" block Write "$H/COREAPP1-4397/pr498-a/extra/COREAPP1-4397-01-pr498-bar-light.png"
t "flat file beside nested" allow Write "$H/COREAPP1-4397/COREAPP1-4397-02-flat-light.png"
t "bash mkdir pr subfolder" allow Bash "mkdir -p $R/COREAPP1-4397/pr498-action-bar"
t "bash mkdir non-pr subfolder" block Bash "mkdir -p $R/COREAPP1-4397/action-bar"
t "invented folder" block Write "$H/member-search-v2-bff/COREAPP1-4561-01-search-200-light.png"
t "folder/prefix mismatch" block Write "$H/COREAPP1-4561/pr484-01-search-200-light.png"
t "missing NN" block Write "$H/COREAPP1-4561/COREAPP1-4561-search-200-light.png"
t "uppercase subject" block Write "$H/COREAPP1-4561/COREAPP1-4561-01-Search-light.png"
t "missing theme" block Edit "$H/COREAPP1-4561/COREAPP1-4561-01-search.png"
t "bash cp to bad dest" block Bash "cp a.png $R/member-search-dev/a.png"
t "bash script path" block Bash "python3 -c \"open('$H/pr1/shot.png','w')\""
t "bash mkdir bad" block Bash "mkdir -p $R/dialog-dark-title"
t "bash variable path" block Bash "echo hi > $R/\$T/a.png"
t "ls bad folder" allow Bash "ls -la $R/member-search-dev"
t "open bad file" allow Bash "open $R/member-search-dev/a.png"
t "cat old file" allow Bash "cat $R/pr331/old.png | wc -c"
t "mv into conforming" allow Bash "mv $R/member-search-dev/a.png $R/COREAPP1-4561/COREAPP1-4561-01-a-light.png"
t "mv to bad dest" block Bash "mv a.png $R/member-search-dev/a.png"
t "mv out of bad folder" allow Bash "mv $R/member-search-dev/a.png /tmp/a.png"
t "placeholder in text" allow Bash "echo '$R/<TICKET>/'"
t "unrelated" allow Bash "git status"

S=$(mktemp -d)
export CLAUDE_SCREENSHOTS_ROOT="$S"
mkdir -p "$S/COREAPP1-4561" "$S/old-folder" "$S/member-search-v2-bff"
touch "$S/COREAPP1-4561/COREAPP1-4561-01-ok-light.png"
touch "$S/COREAPP1-4561/COREAPP1-4561-1-bad-light.png"
touch "$S/member-search-v2-bff/pr484-01-search-200-light.png"
mkdir -p "$S/COREAPP1-4397/pr498-x"
touch "$S/COREAPP1-4397/pr498-x/COREAPP1-4397-01-pr498-ok-light.png"
touch "$S/COREAPP1-4397/pr498-x/COREAPP1-4397-02-nopr-light.png"
touch -t 202001010000 "$S/old-folder/legacy.png"
out=$(echo '{}' | bash "$D/screenshot-backstop.sh")
reason=$(printf '%s' "$out" | jq -r .reason 2>/dev/null)
if [ "$(printf '%s' "$out" | jq -r .decision 2>/dev/null)" = block ] &&
	grep -q 'COREAPP1-4561-1-bad-light.png' <<<"$reason" &&
	grep -q 'member-search-v2-bff/pr484-01-search-200-light.png' <<<"$reason" &&
	grep -q 'COREAPP1-4397/pr498-x/COREAPP1-4397-02-pr498-nopr-light.png' <<<"$reason" &&
	! grep -q 'COREAPP1-4397-01-pr498-ok' <<<"$reason" &&
	! grep -q 'legacy.png' <<<"$reason" &&
	! grep -q -- '- [^ ]*COREAPP1-4561-01-ok' <<<"$reason"; then
	pass=$((pass + 1))
	echo "ok    backstop flags recent bad files, skips conforming and old"
else
	fail=$((fail + 1))
	echo "FAIL  backstop: $out"
fi
rm -rf "$S/COREAPP1-4397" "$S/member-search-v2-bff" "$S/COREAPP1-4561/COREAPP1-4561-1-bad-light.png"
out=$(echo '{}' | bash "$D/screenshot-backstop.sh")
if [ -z "$out" ]; then
	pass=$((pass + 1))
	echo "ok    backstop silent when clean"
else
	fail=$((fail + 1))
	echo "FAIL  backstop clean: $out"
fi
rm -rf "$S"
echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
