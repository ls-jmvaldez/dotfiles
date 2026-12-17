---
name: refresh-local-env
description: Refresh local app env secrets from a deployed rdeploy environment. Use when a local app (int-membership-details, int-back-office, int-provider-resolutions, any rdeploy app) logs a 401 on machine-token or identities calls ("Failed to generate machine token"), or Joe says keys rotated or env secrets need refreshing.
---

# Refresh local env from rdeploy

Rotated `IDENTITIES_KEY` / `IDENTITIES_SECRET` make a local app fail with `Failed to generate machine token: 401`. The deployed environment holds the working pair. One command copies it into 1Password and rewrites only those lines in the local env file.

## Map the env file to the rdeploy environment

| Local env file (`apps/<app>/`) | rdeploy `--environment` |
| ------------------------------ | ----------------------- |
| `.env.dev.local`               | `sandbox`               |
| `.env.uat.local`               | `uat`                   |
| `.env.prod.local`              | refused, ask Joe        |

`dev` locally is the DEV upstream, served by the deployed `sandbox` environment. Region is `us`. The rdeploy project name differs from the repo name: `int-back-office` and `int-membership-details` match their apps; for any other app resolve it first with `find_project.sh --search-repos <repo>` (see `rdeploy-config`).

## Run

One bare command, nothing before or after it (the hook allows it only as a bare invocation):

```
~/.config/dotfiles/claude/bin/rdeploy-secrets-to-1password.sh --project <project> --environment <sandbox|uat> --region us --title "<app> <DEV|UAT> identities (<environment>)" --vault Employee --env-file <absolute path to the env file> IDENTITIES_KEY IDENTITIES_SECRET
```

Touch ID prompts several times; if it times out, run the same command once more.

Done means the output shows `updated` or `created`, an `env file updated` block with the backup name, each KEY `masked:false` with a plausible length (a 36-character UUID for both identities values), and `redact: ok`. Any `failed at <step>` line means stop and read that step; the env file is untouched unless the failure says otherwise.

Then restart the app: Next.js reads env at boot. A restart is needed only when the values changed.

## Keep out of the refresh

- `LAUNCHDARKLY_SDK_KEY` stays as is. Deployed sandbox reads the LaunchDarkly `sandbox` environment, local reads `test`. The script refuses it with `--env-file`.
- Production environments are refused.

## Rules the script already enforces

Know these when running pieces by hand; do not hand-roll the flow.

- rdeploy takes a lowercase region and the bare environment name for slot 0 (`sandbox`, not `sandbox-0`).
- `op` references use the item ID. A `(` in a title breaks `op://Vault/<title>/KEY`.
- Capturing `op run` stdout into a file writes the literal `<concealed by 1Password>`. Render values with `op inject -i <template> -o <out> -f`, with the template in a `umask 077` scratch directory, deleted right away.
- Replace the env file only after validation: same line count, no `{{`, no mask text, each KEY exactly once. A failed command followed by `cat tmp > file` empties the file.
- The backup `<file>.bak.<epoch>` holds the old plaintext secrets. Delete it once the app works, and never `git add` it.
