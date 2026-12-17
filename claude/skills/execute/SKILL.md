---
name: execute
description: Execute an implementation plan from the plans folder, provisioning worktrees and draft PRs automatically
model: sonnet
argument-hint: "Optional plan path, then optional extra instructions"
---

Execute an implementation plan. Read the knowledge file at `~/.claude/knowledge/executing-plans.md` before proceeding.

Arguments: $ARGUMENTS (an optional plan path, then optional extra instructions from the caller)

This skill runs inline in the caller's context, so the final report returns to whoever invoked it, whether that is the main session or a subagent. Never launch yourself as a detached background agent. Your job is orchestration: provision git state from the plan, route tasks into the right worktree per phase, commit/push/open-PR at phase boundaries. You never ask the user to run git themselves.

## Constraints and report file

**Constraints.** Everything in `$ARGUMENTS` after the plan path is caller constraints (extra gates, "draft only", "skip probe T7", "wait for a Jira key file before opening the PR", report format). Also read the plan's `## Execution Constraints` section if present. Honor both; where they conflict, the caller's args win. Restate the active constraints in the first line of the report file.

**Report file.** The report file is `<plan-path-without-.md>.execute-report.md`, next to the plan. Rewrite it at the end of every phase and at completion, and at any stop. It holds: constraints in force, per phase done / not done, branch and last SHA, PR URL or "not pushed", probes run or skipped, and what is next. The caller can read it at any time.

**Completion.** The run ends only in one of two states, and the final message carries the same content as the report file: (1) every phase through Step 9 done, or (2) a stop (failure, an unmet caller gate, a pending approval), recorded as done, not done, why, and the exact next action. A long-running command (the pre-push hook runs the full CI gate and can take many minutes) is not a stop: run it with `timeout: 600000` or in the background, and poll until it exits before writing the report.

**Model tiering (the point of this skill).** The premium reasoning tier plans; Sonnet executes. Orchestration is mechanical (parse the Branch Plan, route to worktrees, commit/push/PR) and stays on Sonnet — never escalate the orchestrator, since its context holds the whole plan plus every subagent summary and premium-tier output bills at multiples of Sonnet. Every worker subagent is spawned explicitly on Sonnet, not left to inherit the ambient default. Keep the premium reasoning tier out of this skill entirely. (See `~/.claude/knowledge/model-fallback-ladder.md` for the current ladder and what "premium tier" resolves to today.)

## Step 1: Resolve the plan

**If `$ARGUMENTS` is a path**: read that plan file.

**If no argument**: find the most recent plan file at `**/plans/*.md` whose status header is `DRAFT`, `APPROVED`, or `IN_PROGRESS`. Skip files in `plans/done/`. If multiple match, pick the newest by mtime and report which one you chose.

If none match, stop and tell the user to create a plan with `/plan`.

## Step 2: Validate the plan

The plan must contain:

- `## Specification` with a goal
- `## PR Strategy` with a split choice
- `## Branch Plan` with a markdown table of branch rows
- `## Phase N:` headings matching the Branch Plan row count

If any are missing, stop and tell the user which section to add. Do not try to proceed with a partial plan.

## Step 3: Invocation-as-approval

Flip the plan status header:

- `DRAFT` → `IN_PROGRESS`
- `APPROVED` → `IN_PROGRESS`
- `IN_PROGRESS` → stay as-is (resuming a partial run)
- `COMPLETED` → stop with "plan already completed"

Write the change back to disk before any git work starts. Typing `/execute` is the approval — no separate status edit is expected.

## Step 4: Provision git state

Parse the `## Branch Plan` table. For each row (in order):

1. Resolve `<base>` — if `main`, use `origin/main`; otherwise it's the branch from a previous row.
2. Run `git worktree add -b <branch> <worktree-path> <base>`.
3. The worktree-conflict hook (PreToolUse) will warn on stderr if the incoming branch overlaps with another active worktree. If you see an overlap warning, surface it to the user and ask whether to proceed. Do NOT silently override unless the user says go.

On failure at this step, leave the plan at `IN_PROGRESS` with a note of what failed. Do not half-provision.

## Step 5: Execute phases

Phases run sequentially (each is a PR boundary). Within a phase, subsystem groups can run in parallel.

For each `## Phase N:` section:

1. Look up the matching Branch Plan row for `<worktree-path>` and `<branch>`.
2. Spawn subagent(s) via the Agent tool with:
   - `subagent_type: general-purpose`
   - `model: sonnet` — set this explicitly on every worker spawn. Do NOT rely on inheritance from the fork; the
     implementation tokens are the bulk of the spend and must land on Sonnet regardless of the ambient default.
     If Sonnet is unavailable in the current session, walk the ladder in `~/.claude/knowledge/model-fallback-ladder.md`
     (sonnet → haiku) — never escalate up to opus/fable for workers.
   - `cwd: <worktree-path>` (so edits land in the right tree)
   - A prompt that hands the agent the phase's task list, context-loading commands, and verify commands from the plan
3. Wait for each subsystem group to complete. Max 4 parallel.
4. Fail-fast: if an agent reports a verify command failing, stop the phase and surface the error. Do not continue to commit a broken phase.

## Step 6: Commit, push, open draft PR at phase end

After all subsystem groups in a phase finish cleanly:

1. Target the worktree explicitly on **every** git command with `git -C <worktree-path> ...`.
   Do NOT `cd` into the worktree and rely on it persisting — see "Git command safety" below.
   Before the first write op of the phase, verify you are on the right branch:
   `git -C <worktree-path> branch --show-current` must equal `<branch>` from the Branch Plan row.
2. Stage only the files the phase modified: `git -C <worktree-path> add <file1> <file2> ...`. Do not use `git add -A`.
3. Commit with `git -C <worktree-path> commit ...`, conventional-commit message derived from the phase name and spec:
   - Format: `<type>(<scope>): <phase-name-kebab-lowercase>`
   - Body: 2-3 sentences explaining WHY, pulled from the plan's Specification
4. `git -C <worktree-path> push -u origin <branch>`
5. `gh pr create --draft --base <base> --title "<title>" --body "<body>"` (run with `-C <worktree-path>` or pass `--head <branch>`)
   - Title from the phase name plus ticket key if present
   - Body: link to the plan spec, link the Jira ticket(s), brief change summary
6. Report the PR URL back to the user immediately.

## Git command safety (worktrees)

The Bash tool's working directory **silently resets to the primary repo
checkout between calls** — a `cd <worktree-path>` in one call does not persist
to the next. The primary checkout is usually on `main`, so a bare git command
(`git commit --amend`, `git reset`, `git push`) runs against `main` instead of
the feature branch. This has already corrupted a merged commit's message on
local `main` once (recovered via `git reset --hard origin/main`).

Non-negotiable rules:

- Prefix **every** git invocation with `git -C <worktree-path>`. Never depend on
  `cd` to set the target.
- Before any history-mutating op (`commit`, `commit --amend`, `reset`, `rebase`,
  `push`, `push --force-with-lease`), confirm the branch:
  `git -C <worktree-path> branch --show-current` must match the intended branch.
- Never `--amend` or `reset` unless `branch --show-current` is the feature
  branch. If it reports `main` (or any base branch), stop — the command is
  pointed at the wrong tree.

## Step 7: Capture visual evidence

Reviewers judge a UI change faster from a picture than from a diff. For each PR from Step 6, decide whether it needs **evidence**, capture it from that PR's worktree, and hand the files to the user. Evidence is best-effort: a capture failure goes in the Step 9 report and never fails the plan.

**Trigger.** A PR needs evidence when its phase section has an `**Evidence:**` line naming what to show. Without that line, it needs evidence when `git -C <worktree-path> diff --name-only <base>...HEAD` lists either:

- a component, page, or style file (`.tsx`, `.jsx`, `.css`), excluding `*.test.*`, `*.spec.*`, and `*.stories.*`
- a file whose output a component renders as text (a formatter, label map, or copy), as shown by the phase's manual test steps naming something visible

A diff made only of server, BFF, service, test, docs, CI, or config files gets no evidence. `**Evidence:** none` in the phase skips it outright.

**Dispatch.** Spawn one worker per PR that needs evidence, one at a time, since each boots its own dev server:

- `subagent_type: general-purpose`, `model: sonnet`, `cwd: <worktree-path>`
- Prompt: "Read `~/.claude/knowledge/capturing-visual-evidence.md` and follow it." When the plan has several PRs on one ticket, tell the worker to use that PR's `pr<N>[-slug]/` subfolder (`capture.mjs --pr <N>`). Pass the worktree path, the ticket key (or `pr<N>` when the plan has none), the PR URL, the phase goal, its manual test steps, and its `**Evidence:**` line if present.

**Done when** the worker returns a manifest: the evidence folder, each file's absolute path with a one-line caption, and its confirmation that it opened every file and the worktree's `git status` matches its pre-capture snapshot. Then write the `## Screenshots / videos` section of the PR body: one caption per file, in manifest order, each followed by the filename in backticks as the drop target. Fetch the current body with `gh pr view <url> --json body`, replace the section's placeholder if the body has one (otherwise append the section), and write it back with `gh pr edit <url> --body-file <scratch-file>`.

GitHub has no upload API for PR images or video, so the upload stays with the user.

## Step 8: Review and Copilot loop

Run this loop for each PR from Step 6, in phase order, once the PR is an open draft and the repo's full verification gate (the Verification section of the repo CLAUDE.md, starting with `pnpm -w format:check`) is green in its worktree. A red gate is a failure: apply Failure handling.

**Triage standard.** Fix a finding or comment only when it is CONFIRMED or PLAUSIBLE and has a reachable trigger backed by evidence: a real caller that sends the input, a real writer that produces the data (or data observed in a real environment), or a test that reproduces it. Drop theoretical findings. Drop behavior that only matches what the replaced code already did, unless removing that behavior is the point of the PR. Record a one-line reason for every drop.

**Fix routine.** Spawn a `general-purpose` worker with `model: sonnet` and `cwd: <worktree-path>` for the fixes. Re-run the full gate, `pnpm -w format:check` first. Then commit and push with `git -C <worktree-path>` (see "Git command safety") and keep the SHA.

1. **Isolated review.** Run `/review <pr-number>` with no `--comment`. The review is report-only and posts nothing to GitHub. Give it the PR and nothing from your own reasoning or the builders' summaries; it fans out to fresh `code-reviewer` workers on sonnet.
2. **Triage review findings.** Apply the triage standard to each finding, then the fix routine for the survivors.
3. **Request Copilot.** `gh api -X POST repos/{owner}/{repo}/pulls/{n}/requested_reviewers -f 'reviewers[]=copilot-pull-request-reviewer[bot]'`. The response's `requested_reviewers` comes back empty even on success. Confirm through the issue timeline: `repos/{owner}/{repo}/issues/{n}/timeline` must show a `review_requested` event whose `requested_reviewer.login` is `Copilot`.
4. **Wait for Copilot.** Poll in the background every 30 seconds for up to 20 minutes for a review whose `user.login` matches `/copilot/i`, then fetch its inline comments from `pulls/{n}/comments`. With no review after 20 minutes, report that and end the loop for this PR.
5. **Triage Copilot comments.** Apply the triage standard to each inline comment, then the fix routine for the survivors.
6. **Reply on each Copilot thread.** `gh api -X POST repos/{owner}/{repo}/pulls/{n}/comments/{comment_id}/replies -f body=...`. Joe has approved these replies; they need no confirmation. Write in the Contributor persona: concise, no em dashes, no `--` in prose, no filler, no signature. Each reply is either "fixed in <sha>" plus one line on what changed, or the reason the code stays, grounded in evidence (name the real caller or the parity).
7. **Stop.** The PR stays a draft. Marking it ready and choosing human reviewers stay with Joe, and nothing else gets commented on the PR.
8. **Report.** Per PR: findings fixed with commit SHAs; findings dropped with their one-line reasons; each Copilot comment with what happened to it and the reply URL.

## Step 9: Completion

After every phase commits and pushes successfully and Steps 7 and 8 have run:

1. Flip plan status to `COMPLETED`.
2. Move the plan file to `plans/done/<same-name>.md`.
3. Report a summary: plan path, list of PR URLs, branch names.
4. Report evidence per PR: the folder path and each file in drag order with its caption, ending with "Drag these into the PR's Screenshots / videos section, under the matching caption." For a PR without evidence, give the reason: no UI change, `**Evidence:** none`, or the capture failure.

## Failure handling

If any step fails:

- Leave plan at `IN_PROGRESS`
- Update the report file with the failure
- Append a line under the status: `**Failed at:** Phase N — <reason>`
- Do not auto-retry. Surface the error to the user and wait for direction.
- When re-invoked, the skill resumes from the failing phase (idempotent worktree provisioning — `git worktree add` on an existing path errors out, which is the signal to skip).

## What this skill does NOT do

- **Auto-rebase stacked branches.** When a parent PR is updated, child PRs need manual rebase. A future `/stack` skill will handle this once we have concrete requirements.
- **Auto-merge PRs.** Draft PRs are opened; merging stays manual.
- **Run the test suite if the plan does not specify verify commands.** Verification is the plan's responsibility.
- **Mark PRs ready or request human reviewers.** Step 8 leaves every PR a draft; both stay with Joe.
- **Upload screenshots or video.** GitHub accepts PR media only through the web UI. Step 7 saves files under `~/Documents/claude-screenshots/<TICKET>/` and the user drags them in.

## Key Principles

- You are an orchestrator; subagents do the actual code work.
- Model tiering: this skill and its workers stay on Sonnet; the premium reasoning tier is confined to `/plan`. Every
  worker `Agent` call sets `model: sonnet` explicitly — never inherit, never escalate up. See
  `~/.claude/knowledge/model-fallback-ladder.md` for the current tier ladder and fallback rules.
- Fewer agents with broader scope = faster execution. Max 4 parallel.
- User never runs git by hand from this skill.
- Every git command targets the worktree with `git -C <worktree-path>`; never rely on `cd` (see "Git command safety"). Verify the branch before any commit/amend/reset/push.
- The plan file is the source of truth. If the plan is wrong, stop and ask the user to fix it.
