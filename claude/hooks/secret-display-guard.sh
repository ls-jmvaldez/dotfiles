#!/usr/bin/env bash
# PreToolUse hook (matcher Bash): blocks shell commands that would print secret
# values into the transcript.
#
# Blocked:
#   - rdeploy value-revealing flags: --display-values, --show-runtime-json,
#     --check-config-parity (unless the keys are cut out), plus reads of the
#     rdeploy auth cookie, state and log files
#   - kubectl get secret|configmap with -o yaml/json/jsonpath/go-template,
#     kubectl get secret piped to base64, kubectl get deployment -o yaml/json
#   - 1Password reads that print: op read, op item get --reveal / secret fields /
#     --format json, op inject to stdout, op run --no-masking
#   - environment dumps: env, printenv, set, export -p, declare -x/-p, and
#     echo/printf/printenv of a variable whose name looks secret
#   - reading files that look like secret dumps (secrets, .raw, token files),
#     and Bash reads of .env*, credentials.json, *.pem, *.key
#
# Allowed: listing secret names, op run ... -- <anything that does not print the
# environment>, `$(op read ...)` consumed as an argument, ${#VAR}, ${VAR:+set}.
#
# Stdout MUST be clean JSON. Everything else goes to /dev/null.

INPUT=$(cat)
TOOL_NAME=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
[ "$TOOL_NAME" = "Bash" ] || exit 0

CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
[ -n "$CMD" ] || exit 0

deny() {
    local reason_json
    reason_json=$(printf '%s' "$1" | jq -Rs . 2>/dev/null)
    printf '{"decision":"block","reason":%s}' "$reason_json"
    exit 0
}

SAFE_ALT="Inject the value with \`op run --env-file <file> -- <cmd>\` and use it inside that command without printing it; check it is set with \`[ -n \"\$VAR\" ] && echo set\`; show only its length with \`\${#VAR}\`."

# Command position: start of segment, after "--", "$(", a backtick, a pipe, or "-c '".
CP='(^[[:space:]]*|--[[:space:]]+|\$\(|`|-c[[:space:]]+["'"'"']|\|[[:space:]]*)(command[[:space:]]+|builtin[[:space:]]+)?'
END='["'"'"']?([[:space:]]*($|[|>)]))'
SECRET_WORD='(SECRET|PASSWORD|PASSWD|PWD|TOKEN|KEY|LICENSE|CONNECTIONSTRING|CREDENTIAL)'

has() { [ "$1" = -- ] && shift; printf '%s' "$SEG" | grep -qiE -- "$1"; }
hasc() { [ "$1" = -- ] && shift; printf '%s' "$SEG" | grep -qE -- "$1"; }

# Narrow exception: the one committed script that copies rdeploy values into 1Password without
# printing them. Allowed only as a bare invocation by absolute path (optionally under `bash`): the
# argument charset has no pipe, redirect, `;`, `&`, `$`, backtick or backslash (parentheses only appear in item titles).
TRUSTED_SCRIPT="$HOME/.config/dotfiles/claude/bin/rdeploy-secrets-to-1password.sh"
TRUSTED_RE="^[[:space:]]*(bash[[:space:]]+)?${TRUSTED_SCRIPT//./\\.}([[:space:]]+[A-Za-z0-9_./:=@()\" '-]+)?[[:space:]]*\$"
if printf '%s' "$CMD" | grep -qE -- "$TRUSTED_RE"; then
    exit 0
fi
if printf '%s' "$CMD" | grep -qF -- "$TRUSTED_SCRIPT"; then
    deny "Blocked: ${TRUSTED_SCRIPT##*/} is allowed only as a bare invocation by absolute path, with no pipes, redirects, \`;\`, \`&&\` or command substitution around it."
fi

# Script files are scanned too, so `bash /tmp/x.sh` cannot carry the flag past the command text.
# rdeploy's own scripts mention the flag in their usage text, so that repo is exempt.
RDEPLOY_REPO="$HOME/Public/source/rdeploy/"
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
PREV=""
set -f
for W in $CMD; do
    W=${W//[\"\'\`;&|()<>]/}
    case "$W" in "~/"*) W="$HOME/${W#\~/}" ;; esac
    CANDIDATE=""
    VIA_SHELL=0
    case "$PREV" in
        bash|sh|zsh|source|.) CANDIDATE=$W; VIA_SHELL=1 ;;
        *) case "$W" in ./*|../*|/*) CANDIDATE=$W ;; esac ;;
    esac
    PREV=$W
    [ -n "$CANDIDATE" ] || continue
    case "$CANDIDATE" in /*) ;; *) CANDIDATE="${CWD:-.}/$CANDIDATE" ;; esac
    [ -f "$CANDIDATE" ] || continue
    case "$CANDIDATE" in "$RDEPLOY_REPO"*|"$TRUSTED_SCRIPT") continue ;; esac
    # A bare path is only a script when it is executable; shell interpreters read any file.
    [ "$VIA_SHELL" = 1 ] || [ -x "$CANDIDATE" ] || continue
    if grep -qIsE -- '--display-values|--show-runtime-json' "$CANDIDATE" >/dev/null 2>&1; then
        deny "Blocked: the script \`${CANDIDATE##*/}\` contains an rdeploy flag that prints live secret or config values into the transcript. Run values through ${TRUSTED_SCRIPT##*/} (copies them into 1Password without printing), or ask Joe to run it himself."
    fi
done
set +f

# Whole-command checks (flags can sit anywhere in a pipeline).
if printf '%s' "$CMD" | grep -qE -- '--display-values|--show-runtime-json'; then
    deny "Blocked: this rdeploy flag prints live secret or config values (passwords included) into the transcript. Use the keys-only form (\`list_secrets.sh --project <p> --environment <env>\`) or \`--check-config-parity | cut -d= -f1\` to compare key names. If the value is truly needed, ask Joe to run it himself."
fi

# Narrow exception: under `op run`, `NAME="$(printf '%s:%s' "$KEY" "$SECRET" | base64)"` captures
# the encoded value without printing it. Collapse only that expression to a placeholder so every
# rule below still runs on the rest of the command, and refuse to let the captured name be echoed.
CAPTURE_RE='[A-Za-z_][A-Za-z_0-9]*=\\?"\$\(printf[[:space:]][^()|`]*\|[[:space:]]*base64([[:space:]]+-w[[:space:]]*0)?[[:space:]]*\)\\?"'
# Same idea for `NAME="$(curl ... | jq -r '<filter>')"`: jq reads the curl pipe (never a file, so the
# filter must be the last jq argument) and the minted token stays in a shell variable.
JQ_FILTER_RE='('"'"'[^'"'"']*'"'"'|\\?"[^"]*\\?"|[^[:space:]()|`"'"'"']+)'
CURL_CAPTURE_RE='[A-Za-z_][A-Za-z_0-9]*=\\?"\$\(curl[[:space:]][^()|`]*\|[[:space:]]*jq[[:space:]]+(-[A-Za-z]+[[:space:]]+)*'"$JQ_FILTER_RE"'[[:space:]]*\)\\?"'
if printf '%s' "$CMD" | grep -qE -- '(^|[[:space:]])op[[:space:]]+run[[:space:]]'; then
    CAPTURED=$( { printf '%s' "$CMD" | grep -oE -- "$CAPTURE_RE"; printf '%s' "$CMD" | grep -oE -- "$CURL_CAPTURE_RE"; } 2>/dev/null | sed -E 's/=.*//')
    if [ -n "$CAPTURED" ]; then
        CMD=$(printf '%s' "$CMD" | sed -E "s/${CAPTURE_RE}/CAPTURED_B64=redacted/g; s/${CURL_CAPTURE_RE}/CAPTURED_TOKEN=redacted/g")
        for N in $CAPTURED; do
            if printf '%s' "$CMD" | grep -qE -- "(echo|printf|cat|tee|<<<)[^|;&]*\\\$\{?${N}([^A-Za-z_0-9]|$)"; then
                deny "Blocked: \$$N holds a captured secret (a base64 credential or a minted token), so it must not be echoed, printed or written out. Use it only inside the consuming command, for example in a curl header."
            fi
        done
    fi
fi

# Split into segments on ; && || and newlines, then check each.
while IFS= read -r SEG; do
    [ -n "${SEG//[[:space:]]/}" ] || continue
    STRIPPED=$(printf '%s' "$SEG" | sed -E 's/\$\([^()]*\)//g')

    # rdeploy config parity prints key=value pairs for mismatches.
    if has 'check_runtime|check-config-parity' && has -- '--check-config-parity' \
        && ! has 'cut[[:space:]]+-d[[:space:]]*=?[[:space:]]*"?=?"?[[:space:]]+-f[[:space:]]*1'; then
        deny "Blocked: \`--check-config-parity\` prints \`key=value\` pairs for missing entries, which leaks secrets. Pipe it through \`cut -d= -f1\` to show key names only."
    fi

    # rdeploy auth and log files hold tokens and config values.
    if has '(cat|head|tail|less|more|grep|jq|sed|awk|bat|strings|xxd|od)[[:space:]].*(\.rdeploy/\.auth_cookie|rancher2\.state|rancher2\.log|\.rdeploy/backups|r2_credentials)'; then
        deny "Blocked: rdeploy auth cookie, state and log files hold tokens and config values. Use rdeploy status/list commands for state; ask Joe if a credential file needs inspection."
    fi

    # kubectl get secret / configmap / deployment with value-bearing output.
    if has '(^|[[:space:]/])kubectl[[:space:]]'; then
        OUTFMT='(-o|--output)[ =]?(yaml|json|jsonpath|go-template|template|custom-columns)'
        if has '[[:space:]]get[[:space:]].*(secrets?|configmaps?|cm)([[:space:]/]|$)' && has "$OUTFMT"; then
            deny "Blocked: \`kubectl get secret|configmap -o yaml|json|jsonpath\` prints live values. \`kubectl get secret\` with no output format lists names; \`kubectl describe secret\` shows key names and sizes. Test for one key with \`kubectl get secret <n> -o jsonpath='{.data.<key>}' | wc -c\` only through Joe."
        fi
        if has '[[:space:]]get[[:space:]].*secrets?([[:space:]/]|$).*\|.*(base64|openssl[[:space:]]+base64)'; then
            deny "Blocked: decoding \`kubectl get secret\` output prints the secret in clear text. List names with \`kubectl get secret\` or sizes with \`kubectl describe secret\`."
        fi
        if has '[[:space:]]get[[:space:]].*(deployments?|deploy|pods?|statefulsets?|daemonsets?)([[:space:]/]|$)' \
            && { has '(-o|--output)[ =]?(yaml|json|go-template)([[:space:]=]|$)' || has '(-o|--output)[ =]?jsonpath.*env'; }; then
            deny "Blocked: a Deployment or Pod dumped as yaml/json includes env values, secrets among them. Use \`-o jsonpath='{...image}'\`, \`-o wide\`, or \`kubectl describe\` for the fields you need, or \`--check-config-parity | cut -d= -f1\` for config key names."
        fi
    fi

    # 1Password reads that print values.
    if hasc '(echo|printf)[^|]*\$\([[:space:]]*op[[:space:]]+(read|inject|item[[:space:]]+get)'; then
        deny "Blocked: echoing an \`op\` lookup prints the secret. Pass it inline as an argument (\`--value \"\$(op read ...)\"\`) or use \`op run --env-file\` so it never reaches stdout."
    fi
    if printf '%s' "$STRIPPED" | grep -qE -- "${CP}op[[:space:]]+read([[:space:]]|$)"; then
        if ! printf '%s' "$STRIPPED" | grep -qE -- '\|[[:space:]]*(pbcopy|wc|shasum)|>[[:space:]]*/dev/null'; then
            deny "Blocked: \`op read\` prints the secret value. Use it inline as an argument (\`--value \"\$(op read ...)\"\`) or inject it with \`op run --env-file <file> -- <cmd>\` without printing."
        fi
    fi
    if has 'op[[:space:]]+item[[:space:]]+get'; then
        if has -- '--reveal|--otp|--share-link' \
            || has -- '--fields[ =]+"?(label=)?[a-z_ ,]*(password|credential|secret|token|key|license|pwd|passphrase)' \
            || has -- '--format[ =]+json'; then
            deny "Blocked: this \`op item get\` form prints a secret value. Fetch metadata only (\`op item get <item> --fields label=username\`), or inject the value with \`op run --env-file <file> -- <cmd>\`."
        fi
    fi
    if has 'op[[:space:]]+document[[:space:]]+get' && ! has -- '(-o|--out-file)'; then
        deny "Blocked: \`op document get\` to stdout prints the document. Use \`op run --env-file\` to inject what you need."
    fi
    if printf '%s' "$STRIPPED" | grep -qE -- "${CP}op[[:space:]]+inject" \
        && ! has -- '(-o|--out-file)[ =]' ; then
        deny "Blocked: \`op inject\` without \`-o\` prints the rendered secrets to stdout. Use \`op run --env-file <file> -- <cmd>\` instead."
    fi
    if has 'op[[:space:]]+run' && has -- '--no-masking'; then
        deny "Blocked: \`op run --no-masking\` turns off the output redaction that keeps secrets out of the transcript. Drop the flag."
    fi

    # Environment dumps. Quoted strings are masked first so a `|env|` inside a grep regex does not
    # look like a pipe into `env`; the payload of `-c '...'` is left readable, and strings holding
    # `$(` or a backtick stay readable because they run commands.
    MSEG=$(printf '%s' "$SEG" | perl -pe 's/(-c\s+)?(\x27[^\x27]*\x27|"[^"]*")/my $a=$&; my $q=$2; defined $1 ? $a : ($q =~ m{\$\(|`} ? $q : substr($q,0,1) . ("x" x (length($q)-2)) . substr($q,0,1))/ge' 2>/dev/null)
    [ -n "$MSEG" ] || MSEG=$SEG
    hasm() { printf '%s' "$MSEG" | grep -qE -- "$1"; }
    if hasm "${CP}(env|printenv|set|export[[:space:]]+-p|declare[[:space:]]+-[xp]+|typeset[[:space:]]+-x|compgen[[:space:]]+-e)${END}" \
        && ! has '>[[:space:]]*/dev/null'; then
        deny "Blocked: printing the whole environment dumps every secret that \`op run\` or the shell injected. Print one non-secret variable by name, check a secret with \`[ -n \"\$VAR\" ] && echo set\`, or show its length with \`\${#VAR}\`."
    fi
    if hasm "${CP}printenv[[:space:]]+[\"']?[A-Za-z_0-9]*${SECRET_WORD}" && ! has '>[[:space:]]*/dev/null'; then
        deny "Blocked: \`printenv\` of a secret-named variable prints its value. Check it is set with \`[ -n \"\$VAR\" ] && echo set\` or its length with \`\${#VAR}\`."
    fi

    # echo / printf of a secret-looking variable.
    NOSAFE=$(printf '%s' "$SEG" | sed -E 's/\$\{[A-Za-z_0-9]+:[+]\}?[^}]*\}//g; s/\$\{[A-Za-z_0-9]+:\+[^}]*\}//g')
    if printf '%s' "$NOSAFE" | grep -qE -- "${CP}(echo|printf)[[:space:]]"; then
        VARS=$(printf '%s' "$NOSAFE" | grep -oE '\$\{?[A-Za-z_][A-Za-z_0-9]*' | sed -E 's/^\$\{?//')
        for V in $VARS; do
            case "$V" in PWD|OLDPWD) continue ;; esac
            if printf '%s' "$V" | grep -qiE "$SECRET_WORD"; then
                if ! printf '%s' "$NOSAFE" | grep -qE -- '\|[[:space:]]*(wc|shasum|sha[0-9]*sum|md5|md5sum|pbcopy|curl|openssl[[:space:]]+dgst)|>[[:space:]]*/dev/null'; then
                    deny "Blocked: echoing \$$V would print a secret value. Check it is set with \`[ -n \"\$$V\" ] && echo set\`, show only its length with \`\${#$V}\`, or use it directly inside the consuming command."
                fi
            fi
        done
    fi

    # Dump-then-read: reading files whose name says secret dump / token / env / key.
    if hasc '(^|[[:space:]|;(`])(cat|head|tail|less|more|grep|egrep|rg|jq|sed|awk|bat|strings|xxd|od|cut|sort|nl)[[:space:]]'; then
        # The first positional word after grep/egrep/fgrep/rg is the search pattern, not a file,
        # so a pattern or URL like ".../v1/tokens" must not be judged as a token file. With -e/-f
        # the pattern position is ambiguous, so nothing is skipped.
        GREPMODE=0; PATSEEN=0; INQ=""
        SKIPPAT=1
        printf '%s' "$SEG" | grep -qE -- '(^|[[:space:]])-[A-Za-z]*[ef]([[:space:]]|$)|--regexp|--file' && SKIPPAT=0
        for W in $SEG; do
            if [ -n "$INQ" ]; then
                case "$W" in *"$INQ") INQ="" ;; esac
                continue
            fi
            case "$W" in
                '|') GREPMODE=0; continue ;;
                grep|egrep|fgrep|rg) GREPMODE=$SKIPPAT; PATSEEN=0; continue ;;
            esac
            if [ "$GREPMODE" = 1 ] && [ "$PATSEEN" = 0 ]; then
                case "$W" in
                    -*) ;;
                    *)
                        PATSEEN=1
                        Q=${W:0:1}
                        if [ "$Q" = '"' ] || [ "$Q" = "'" ]; then
                            if [ "${#W}" -lt 2 ] || [ "${W: -1}" != "$Q" ]; then INQ="$Q"; fi
                        fi
                        continue
                        ;;
                esac
            fi
            W=${W//[\"\'\`]/}
            B=${W##*/}
            printf '%s' "$W" | grep -qiE '^-*secrets?$' && continue
            case "$B" in
                .env.example|.env.sample|.env.template|*.example|*.sample|*.template) continue ;;
            esac
            if printf '%s' "$B" | grep -qiE '(^|[._-])secrets?([._-]|$)|\.raw$|^\.?(auth_)?tokens?(\.(txt|raw|json|dump|out|log))?$|[._-]tokens?\.(txt|raw|json|dump|out|log)$|^\.env(\..+)?$|^\.envrc$|^\.?credentials\.json$|\.pem$|\.key$|^settings\.local\.json$'; then
                case "$B" in
                    *.ts|*.tsx|*.js|*.jsx|*.mjs|*.cs|*.java|*.md|*.py|*.sh|*.sql) continue ;;
                esac
                [ -d "$W" ] && continue
                deny "Blocked: reading \`$B\` would print secret values (a secrets dump, token file, or env file). Never dump secrets to disk and read them back. Inject them with \`op run --env-file <file> -- <cmd>\` and use them without printing; list key names only when you need to compare."
            fi
        done
    fi
done < <(printf '%s' "$CMD" | awk '{ gsub(/;|&&|\|\|/, "\n"); print }')

exit 0
