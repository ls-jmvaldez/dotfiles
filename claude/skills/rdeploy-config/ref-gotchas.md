# Gotchas and symptoms

| Symptom | Cause | Fix |
|---|---|---|
| `project not found` or `No projects found` | Identities token is empty, registry returned 401 | Run through `op run --account pplsi.1password.com --env-file ~/.rdeploy/identity.op` with `IDENTITIES_URL` set; confirm the 401 in `rancher2.log` |
| `find_project.sh` finds nothing for the repo name | Project name differs from repo name (`int-iseries-gateway-svc` for `internal-iseries-gateway-service`) | Add `--search-repos` and search a fragment |
| Add script says the key exists | Add-only without `--update` | Read first, then pass `--update` |
| Value change has no effect on the app | Edit reached the Configs service only, or `--no-restart` was used | Run `refresh_configs.sh` without `--no-restart` |
| Identities calls return 401 after the change | `IDENTITIES_KEY` was set to the `key` field (app slug) | Use the app's `id` UUID |
| A credential shows in `rancher2.log` | It went through `add_variable.sh`, or a config fetch dumped it | Rotate it, run `redact_log.py`, move it to `add_secret.sh` |
| Brief 503 after refresh | Single replica restarted | Check replicas first; schedule or accept per environment |
| `--environment production-0` rejected | Display format is not input format | Use the bare name for slot 0 (plugin topology reference) |

Further rules:

- `-n` means `--no-restart` on `refresh_configs.sh` and `--notes` elsewhere. Long flags only.
- Do not follow `refresh_configs.sh` with `restart_app.sh`; the restart is included.
- `rancher2.log` is shared state: scripts write full config JSON to it on fetch, so run `redact_log.py` even when every write went through `add_secret.sh`.
- Never use a production credential in a lower environment.
