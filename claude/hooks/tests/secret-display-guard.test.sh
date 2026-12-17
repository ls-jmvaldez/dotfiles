#!/usr/bin/env bash
# Tests for claude/hooks/secret-display-guard.sh. Fake values only.
#   bash claude/hooks/tests/secret-display-guard.test.sh

set -uo pipefail
HOOK="$(cd "$(dirname "$0")/.." && pwd)/secret-display-guard.sh"
PASS=0
FAIL=0

run() {
    jq -n --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' | bash "$HOOK" 2>/dev/null
}

expect_block() {
    local out
    out=$(run "$2")
    if printf '%s' "$out" | jq -e '.decision == "block" and (.reason | length > 0)' >/dev/null 2>&1; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1)); echo "FAIL (expected block): $1 :: $2"
    fi
}

expect_allow() {
    local out
    out=$(run "$2")
    if [ -z "$out" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1)); echo "FAIL (expected allow): $1 :: $2 => $out"
    fi
}

# Blocks
expect_block "rdeploy display-values" './rancher2/list_secrets.sh --project demo --environment uat --display-values'
expect_block "display-values piped to grep" './rancher2/list_secrets.sh --project demo --environment uat --display-values | grep -i CONNECTIONSTRINGS'
expect_block "show-runtime-json" './rancher2/check_runtime.sh --project demo --environment uat --show-runtime-json'
expect_block "config parity raw" './rancher2/check_runtime.sh --project demo --environment uat --check-config-parity'
expect_block "kubectl secret yaml" 'kubectl get secret demo-secret -n demo -o yaml'
expect_block "rancher kubectl secret json" 'rancher kubectl get secrets demo-secret -o json'
expect_block "kubectl secret jsonpath b64" "kubectl get secret demo-secret -o jsonpath='{.data.pw}' | base64 -d"
expect_block "kubectl secret base64 no -o" 'kubectl get secret demo-secret | base64 --decode'
expect_block "kubectl configmap yaml" 'kubectl get configmap demo-cfg -o yaml'
expect_block "kubectl deployment json" 'kubectl get deployment demo -o json'
expect_block "op read" 'op read "op://Vault/Item/password"'
expect_block "op read chained" 'cd /tmp && op read --account x.1password.com "op://Vault/Item/credential"'
expect_block "echo op read" 'echo "$(op read op://Vault/Item/password)"'
expect_block "op item get reveal" 'op item get "SystemI - Dev" --reveal'
expect_block "op item get password field" 'op item get "SystemI - Dev" --fields password'
expect_block "op item get json" 'op item get demo --format json'
expect_block "op inject stdout" 'op inject -i tpl.env'
expect_block "op run env" 'op run --env-file ~/.rdeploy/identity.op -- env'
expect_block "op run printenv" 'op run --env-file e.op -- printenv'
expect_block "op run printenv secret name" 'op run --env-file e.op -- printenv IDENTITIES_SECRET'
expect_block "op run sh -c env" "op run --env-file e.op -- sh -c 'env | grep ID'"
expect_block "export -p" 'export -p'
expect_block "declare -x" 'declare -x | grep TOKEN'
expect_block "bare set" 'set | grep PASS'
expect_block "echo secret var" 'op run --env-file e.op -- sh -c '"'"'echo $IDENTITIES_SECRET'"'"
expect_block "echo token var" 'echo "$NEW_RELIC_LICENSE_KEY"'
expect_block "printf password var" 'printf "%s\n" "${DB_PASSWORD}"'
expect_block "echo connectionstring" 'echo $CONNECTIONSTRINGS__DATABASE'
expect_block "dump to file then read" 'T=$(mktemp); ./rancher2/list_secrets.sh --project demo --environment uat --display-values > $T; cat $T'
expect_block "cat gw_secrets.raw" 'cat /tmp/x/gw_secrets.raw'
expect_block "jq secrets json" "jq '.data' /tmp/x/secrets.json"
expect_block "head token file" 'head -c 40 /tmp/x/token.txt'
expect_block "cat dotenv" 'cat apps/foo/.env.local'
expect_block "cat auth cookie" 'cat ~/.rdeploy/.auth_cookie'
expect_block "op run no-masking" 'op run --no-masking --env-file e.op -- dotnet test'

# Allows
expect_allow "op run rdeploy deploy" 'op run --env-file ~/.rdeploy/identity.op -- rdeploy deploy --project demo --environment uat'
expect_allow "op run rdeploy status" 'op run --env-file ~/.rdeploy/identity.op -- rdeploy status --project demo'
expect_allow "op run rdeploy list" 'op run --env-file ~/.rdeploy/identity.op -- rdeploy list'
expect_allow "op run rdeploy logs" 'op run --env-file ~/.rdeploy/identity.op -- rdeploy logs --project demo'
expect_allow "op run dotnet test" 'op run --env-file e.op -- dotnet test --filter Category=Integration'
expect_allow "op run dotnet run" 'op run --env-file e.op -- dotnet run --project src/Demo'
expect_allow "list_secrets names only" './rancher2/list_secrets.sh --project demo --environment uat'
expect_allow "list_variables" './rancher2/list_variables.sh --project demo --environment uat'
expect_allow "parity keys only" './rancher2/check_runtime.sh --project demo --environment uat --check-config-parity | cut -d= -f1'
expect_allow "kubectl get pods" 'kubectl get pods -n demo'
expect_allow "kubectl get secret names" 'kubectl get secret -n demo'
expect_allow "kubectl describe secret" 'kubectl describe secret demo-secret -n demo'
expect_allow "kubectl deployment image" "kubectl get deployment demo -o jsonpath='{.spec.template.spec.containers[0].image}'"
expect_allow "echo PWD" 'echo $PWD'
expect_allow "echo HOME" 'echo $HOME'
expect_allow "echo braces PWD" 'echo "${PWD}/src"'
expect_allow "git status" 'git status && git log -n 5'
expect_allow "gh pr view" 'gh pr view 123 --json title'
expect_allow "grep code for SECRET" 'grep -r SECRET src/'
expect_allow "grep env in code" 'grep -rn "process.env" apps/ | head'
expect_allow "cat token source" 'cat src/auth/token.ts'
expect_allow "cat env example" 'cat .env.example'
expect_allow "curl with token in op run" 'op run --env-file e.op -- sh -c '"'"'curl -s -H "Authorization: sso-jwt $TOKEN" https://example.test/api'"'"
expect_allow "length only" 'op run --env-file e.op -- sh -c '"'"'echo ${#IDENTITIES_SECRET}'"'"
expect_allow "set check" 'op run --env-file e.op -- sh -c '"'"'[ -n "$IDENTITIES_SECRET" ] && echo set'"'"
expect_allow "echo plus-set expansion" 'echo "${TOKEN:+set}"'
expect_allow "op read as argument" 'rancher2/add_secret.sh --project demo --environment sandbox --key K --value "$(op read --account x.1password.com op://Vault/Item/credential)"'
expect_allow "op item get username" 'op item get "SystemI - Dev" --fields label=username'
expect_allow "env prefix command" 'env FOO=1 pnpm test'
expect_allow "commit message with set" 'git commit -m "set up env"'
expect_allow "pnpm test" 'pnpm -w format:check && pnpm -r test'

# base64 capture exception (op run only, captured by command substitution)
expect_allow "op run base64 capture into curl" 'op run --env-file=x -- bash -c '"'"'AUTH="$(printf "%s:%s" "$IDENTITIES_KEY" "$IDENTITIES_SECRET" | base64)"; curl -s -H "Authorization: sso-keysecret $AUTH" https://example.invalid/v1/tokens -d "{}" -o /tmp/out.json'"'"
expect_block "bare printf to base64 under op run" 'op run --env-file=x -- bash -c '"'"'printf "%s:%s" "$IDENTITIES_KEY" "$IDENTITIES_SECRET" | base64'"'"
expect_block "echo captured base64" 'op run --env-file=x -- bash -c '"'"'AUTH="$(printf "%s:%s" "$IDENTITIES_KEY" "$IDENTITIES_SECRET" | base64)"; echo "$AUTH"'"'"
expect_block "base64 capture without op run" 'AUTH="$(printf "%s:%s" "$IDENTITIES_KEY" "$IDENTITIES_SECRET" | base64)"'
expect_block "echo raw secret next to capture" 'op run --env-file=x -- bash -c '"'"'AUTH="$(printf "%s:%s" "$IDENTITIES_KEY" "$IDENTITIES_SECRET" | base64)"; echo $IDENTITIES_KEY'"'"
expect_block "echo secret var" 'echo $IDENTITIES_KEY'

# curl | jq capture exception (op run only, jq reads the curl pipe)
MINT='AUTH="$(printf "%s:%s" "$IDENTITIES_KEY" "$IDENTITIES_SECRET" | base64)"; MT="$(curl -s -X POST https://example.invalid/v1/tokens -H "Authorization: sso-keysecret $AUTH" -d "{}" | jq -r ".token // empty")"'
expect_allow "op run curl|jq capture into curl header" "op run --env-file=x -- bash -c '${MINT}; curl -s -o /tmp/b.json -w \"%{http_code}\" -H \"Authorization: sso-jwt \$MT\" http://127.0.0.1:5187/v1/x'"
expect_block "echo captured token" "op run --env-file=x -- bash -c '${MINT}; curl -s -o /tmp/b.json -H \"Authorization: sso-jwt \$MT\" http://127.0.0.1:5187/v1/x; echo \"\$MT\"'"
expect_block "bare curl|jq token to stdout" "op run --env-file=x -- bash -c 'curl -s https://example.invalid/v1/tokens | jq -r .token'"
expect_block "jq token from file under op run" "op run --env-file=x -- bash -c 'MT=\"\$(jq -r .token /tmp/mint.json)\"'"
expect_block "curl|jq capture without op run" 'MT="$(curl -s -X POST https://example.invalid/v1/tokens -d "{}" | jq -r ".token // empty")"'
expect_block "curl|jq capture written to file" "op run --env-file=x -- bash -c 'MT=\"\$(curl -s https://example.invalid/v1/tokens | jq -r .token)\"; printf \"%s\" \"\$MT\" > /tmp/t'"
expect_block "curl|jq capture with file arg" "op run --env-file=x -- bash -c 'MT=\"\$(curl -s https://example.invalid/v1/tokens | jq -r .token /tmp/mint.json)\"'"

# False positives: search patterns, URLs and quoted regexes are not secret reads
expect_allow "grep URL ending in tokens" 'grep -n "dev-shield-service.com/v1/tokens" /Users/x/.config/dotfiles/bin/op-sync-gateway-creds'
expect_allow "grep word token in markdown" 'grep -n -i "token" /Users/x/.claude/plugins/cache/m/skills/member-factory/references/credentials.md | head -20'
expect_allow "quoted regex with |env|" "git -C /some/wt status --porcelain; ls /some/dir | grep -E 'tok|env|json|log'; pgrep -fl 'Internal.ISeries.Gateway' || echo none; grep -n 'MACHINE_AUTHZ\\|INTERNAL_AUTHZ' /some/Controller.cs | head -4"
expect_allow "grep multi-word quoted pattern" 'grep -n "get a token now" /tmp/notes.txt'

# Protections that must stay
expect_block "bare env" 'env'
expect_block "bare printenv" 'printenv'
expect_block "op run bash -c env" "op run --env-file=x -- bash -c 'env'"
expect_block "bash -c double-quoted printenv" 'bash -c "printenv"'
expect_block "echo GITHUB_TOKEN" 'echo $GITHUB_TOKEN'
expect_block "cat /tmp/token.json" 'cat /tmp/token.json'
expect_block "jq .token from mint.json" 'jq -r .token /tmp/mint.json'
expect_block "cat .env.local" 'cat .env.local'
expect_block "grep KEY .env" 'grep KEY .env'
expect_block "ls piped to env" 'ls | env'
expect_block "grep pattern over token file" 'grep -i token ~/.secrets/token'
expect_block "grep -e pattern over token file" 'grep -e foo /tmp/token.txt'
expect_block "env inside command substitution in quotes" 'echo "$(env)"'

# Trusted rdeploy-to-1Password script and script-file scanning
TRUSTED="$HOME/.config/dotfiles/claude/bin/rdeploy-secrets-to-1password.sh"
SCRATCH=$(mktemp -d)
printf '#!/usr/bin/env bash\n./rancher2/list_secrets.sh --project demo --display-values\n' >"$SCRATCH/leak.sh"
chmod +x "$SCRATCH/leak.sh"
printf '#!/usr/bin/env bash\necho hi\n' >"$SCRATCH/clean.sh"
expect_allow "trusted script" "$TRUSTED --project demo --environment sandbox --region us --title 'demo item' --vault Employee KEY_A KEY_B"
expect_allow "trusted script with parens in title" "$TRUSTED --project demo --environment sandbox --region us --title 'demo (sandbox)' --vault Employee KEY_A"
expect_allow "trusted script under bash" "bash $TRUSTED --project demo --environment sandbox --region us --title demo --vault Employee KEY_A"
expect_allow "trusted script with env-file" "$TRUSTED --project demo --environment sandbox --region us --title 'demo (sandbox)' --vault Employee --env-file /Users/someone/src/repo/apps/demo/.env.dev.local KEY_A KEY_B"
expect_block "trusted script with env-file piped" "$TRUSTED --project demo --environment sandbox --region us --title demo --vault Employee --env-file /tmp/x/.env.dev.local KEY_A | cat"
expect_block "trusted script with env-file command substitution" "$TRUSTED --project demo --title demo --env-file \$(echo /tmp/x) KEY_A"
expect_block "trusted script piped" "$TRUSTED --project demo --environment sandbox --region us --title demo --vault Employee KEY_A | cat"
expect_block "trusted script redirected" "$TRUSTED --project demo --title demo KEY_A > /tmp/out"
expect_block "trusted script chained" "$TRUSTED --project demo --title demo KEY_A; echo done"
expect_block "bash on file holding the flag" "bash $SCRATCH/leak.sh"
expect_block "executable file holding the flag" "$SCRATCH/leak.sh"
expect_allow "bash on clean file" "bash $SCRATCH/clean.sh"
rm -rf "$SCRATCH"

# Non-Bash tool is ignored
out=$(jq -n '{tool_name:"Read",tool_input:{file_path:"x"}}' | bash "$HOOK" 2>/dev/null)
if [ -z "$out" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: non-Bash tool"; fi

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
