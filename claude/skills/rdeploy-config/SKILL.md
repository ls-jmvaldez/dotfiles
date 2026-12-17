---
name: rdeploy-config
description: Use when adding, updating, or rotating an app's variables or secrets with rdeploy, or running refresh_configs to apply them. Layers a one-environment-at-a-time workflow on the vetted rdeploy plugin.
---

# rdeploy config changes

The vetted `rdeploy` plugin owns flags, topology, and general operations. Read its SKILL.md and run `--help` on every script before composing a command. This skill adds the order of work for a variable or secret change. Symptoms and fixes live in [ref-gotchas.md](ref-gotchas.md).

A local app failing with a 401 on machine-token calls needs its env file refreshed from a deployed environment: use the `refresh-local-env` skill, not this checklist.

Every command runs from `~/Public/source/rdeploy`, in this form:

```bash
IDENTITIES_URL=https://identities.api.legalshield.com op run --account pplsi.1password.com --env-file ~/.rdeploy/identity.op -- ./rancher2/<script>.sh ...
```

`<script>` below means that full prefix. Use long-form flags only. `IDENTITIES_*` names belong to rdeploy's credentials, so any shell variable you create gets a different name.

## Checklist

Done means every step ends on its stated check. Do not advance on a guess.

1. **Smoke test.** `<script>` `projects.sh --operation info-short --project int-membership-details` prints project info. Then `tail -50 rancher2.log` shows no `401`. An empty token or a 401 means stop: credentials are broken, and later "project not found" errors are misleading symptoms of it.
2. **Resolve the project.** `<script>` `find_project.sh --search-repos <repo-or-fragment>` returns the project name (it differs from the repo name). Then `list_deployments.sh --project <p>` gives the environments, slots, and region. Pass environment and region exactly as the plugin's topology reference describes (lowercase region, bare name for slot 0).
3. **Order the environments.** sandbox, then uat, then each production deployment. Run steps 4 to 8 for one environment, finish it, then move to the next.
4. **Read before write.** `list_variables.sh` or `list_secrets.sh` (keys only, never `--display-values`) for `--project <p> --environment <env>`. Key present means `--update`; absent means a plain add. The add scripts refuse an existing key without `--update`.
5. **Write the value from 1Password, inline.** Pass `--value "$(op read --account pplsi.1password.com 'op://...')"` straight into the command. The value stays out of your reply, out of echo, and out of any named variable.
   - Credential: `add_secret.sh`. It masks `--value` in its log line.
   - Plain config: `add_variable.sh`. It logs the full command line, value included, so it never carries a credential.
   - Identities app: `IDENTITIES_KEY` is a variable holding the app's `id` (the applicationId UUID, not the `key` field, which is the app slug). `IDENTITIES_SECRET` is a secret.
   - Optional shape check, booleans only: `op read --account pplsi.1password.com 'op://...' | python3 -I -c 'import re,sys; print(bool(re.fullmatch(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}", sys.stdin.read().strip())))'` prints `True`.
   - Re-run step 4's list. The key now appears.
6. **Choose the restart.** `refresh_configs.sh --project <p> --environment <env>` renders, pushes, and restarts. `--no-restart` stages only, so running pods keep the old values. State which one you are using and why.
   - Before restarting a deployment that serves production traffic, run `check_deployment.sh` for replicas and `traffic.sh --operation status` for the live slot. A single replica restarts with about a minute of 503.
   - Production: ask the user, echoing project, environment, key, and restart choice. Wait for an explicit yes before every write.
7. **Verify the environment.** Poll the app's health endpoint until it returns 200, then run `check_deployment.sh --project <p> --environment <env> --region <r>` and confirm the replica counts are ready.
8. **Advance** to the next environment only when step 7 passed.
9. **Clean the log.** `rancher2.log` keeps variable values and full config JSON including secrets. After the session: `python3 -I ~/.config/dotfiles/claude/skills/rdeploy-config/scripts/redact_log.py 'op://...' 'op://...'` with one ref per value you wrote or fetched. It reports counts only. Done means it reports at least one value masked and nothing skipped unexpectedly.
