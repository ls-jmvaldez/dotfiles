#!/usr/bin/env bash
# Shared validator for the claude-screenshots naming convention. Sourced by
# screenshot-path-guard.sh (PreToolUse) and screenshot-backstop.sh (PostToolUse).
# Source of truth for names: ~/.claude/skills/run-membership-details/capture.mjs.

SS_KEY_RE='^([A-Z][A-Z0-9]+-[0-9]+|pr[0-9]+)$'
SS_FILE_RE='^([A-Z][A-Z0-9]+-[0-9]+|pr[0-9]+)-([0-9]{2})-([a-z0-9]+(-[a-z0-9]+)*)(-(light|dark)\.png|\.mp4|\.webm)$'

# Optional single subfolder under <TICKET>, one per PR of a stack. Its files must carry the same pr<N>- subject prefix.
SS_SUB_RE='^pr([0-9]+)(-[a-z0-9]+(-[a-z0-9]+)*)?$'

SS_CONVENTION='Convention: ~/Documents/claude-screenshots/<TICKET>/<TICKET>-<NN>-<subject>-<theme>.png for stills, <TICKET>-<NN>-<subject>.mp4 for video. <TICKET> is a Jira key (e.g. COREAPP1-4561), or pr<N> only when no ticket exists. <NN> is two-digit shot order across the whole ticket; light and dark of one shot share <NN>. <theme> is light or dark. <subject> is lowercase kebab-case. Correct example: ~/Documents/claude-screenshots/COREAPP1-4561/COREAPP1-4561-01-search-200-light.png. Optional: ONE subfolder level <TICKET>/pr<N>[-slug]/ for stacked PRs (one folder per PR); files inside must have a subject starting with the same pr<N>- token, e.g. ~/Documents/claude-screenshots/COREAPP1-4397/pr498-action-bar/COREAPP1-4397-44-pr498-approve-dialog-light.png. Flat files directly under <TICKET>/ stay valid; deeper nesting or a subfolder not named pr<N>[-slug] is a violation. Ticket key source, in order: the PR body "## Tickets" section, the branch name, the plan; pr<N> only if none has a key. Use capture.mjs --ticket <KEY> [--pr <N> [--pr-slug <slug>]] instead of naming files by hand.'

# check_tail <path after "claude-screenshots/">; returns 0 if conforming, else 1 with SS_ERR set.
check_tail() {
  local tail="$1" folder rest sub file prnum fprefix fsubject
  SS_ERR=""
  [ -z "$tail" ] && return 0
  case "$tail" in
    *'$'* | *'{'* | *'*'* | *'`'*)
      SS_ERR="path is built from a variable or glob, so it cannot be verified; use a literal conforming path"
      return 1 ;;
  esac
  folder="${tail%%/*}"
  if [[ "$tail" != */* ]]; then
    if [[ "$tail" == *.* ]]; then
      SS_ERR="file sits in the root; it must live in a <TICKET> folder"
      return 1
    fi
  fi
  if ! [[ "$folder" =~ $SS_KEY_RE ]]; then
    SS_ERR="folder '$folder' is not a Jira key or pr<N>"
    return 1
  fi
  [[ "$tail" != */* ]] && return 0
  rest="${tail#*/}"
  [ -z "$rest" ] && return 0
  sub=""
  if [[ "$rest" == */* ]]; then
    sub="${rest%%/*}"
    file="${rest#*/}"
  elif [[ "$rest" != *.* ]]; then
    # A dotless name directly under <TICKET> can only be a folder (mkdir), so judge it as one.
    sub="$rest"
    file=""
  else
    file="$rest"
  fi
  if [ -n "$sub" ]; then
    if ! [[ "$sub" =~ $SS_SUB_RE ]]; then
      SS_ERR="subfolder '$sub' is not pr<N> or pr<N>-<kebab-slug>"
      return 1
    fi
    prnum="${BASH_REMATCH[1]}"
    [ -z "$file" ] && return 0
    if [[ "$file" == */* ]]; then
      SS_ERR="nested folders are not allowed below <TICKET>/pr<N>[-slug]"
      return 1
    fi
  fi
  if ! [[ "$file" =~ $SS_FILE_RE ]]; then
    SS_ERR="file '$file' does not match <TICKET>-<NN>-<subject>-<theme>.png or <TICKET>-<NN>-<subject>.mp4"
    return 1
  fi
  fprefix="${BASH_REMATCH[1]}"
  fsubject="${BASH_REMATCH[3]}"
  if [ "$fprefix" != "$folder" ]; then
    SS_ERR="file prefix '$fprefix' does not match folder '$folder'"
    return 1
  fi
  if [ -n "$sub" ] && [[ "$fsubject" != "pr${prnum}-"* ]]; then
    SS_ERR="file subject '$fsubject' must start with 'pr${prnum}-' to match subfolder '$sub'"
    return 1
  fi
  return 0
}

# suggest_path <relative path under the root>: best-effort correct form.
suggest_path() {
  local rel="$1" folder file ticket nn subject theme ext rest sub="" subdir="" prtok=""
  folder="${rel%%/*}"
  file="${rel##*/}"
  if [[ "$rel" == */*/* ]]; then
    sub="${rel#*/}"
    sub="${sub%%/*}"
    if [[ "$sub" =~ $SS_SUB_RE ]]; then
      subdir="$sub/"
      prtok="pr${BASH_REMATCH[1]}-"
    fi
  fi
  ticket="<TICKET>"
  [[ "$folder" =~ $SS_KEY_RE ]] && ticket="$folder"
  if [[ "$file" =~ ^([A-Z][A-Z0-9]+-[0-9]+|pr[0-9]+)-(.*)$ ]]; then
    rest="${BASH_REMATCH[2]}"
    [ "$ticket" = "<TICKET>" ] && [[ "${BASH_REMATCH[1]}" =~ ^[A-Z] ]] && ticket="${BASH_REMATCH[1]}"
  else
    rest="$file"
  fi
  ext="${rest##*.}"
  [ "$ext" = "$rest" ] && ext="png"
  rest="${rest%.*}"
  nn="NN"
  if [[ "$rest" =~ ^([0-9]{2})-(.*)$ ]]; then nn="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[2]}"; fi
  theme=""
  if [[ "$rest" =~ ^(.*)-(light|dark)$ ]]; then rest="${BASH_REMATCH[1]}"; theme="${BASH_REMATCH[2]}"; fi
  subject=$(printf '%s' "$rest" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+|-+$//g')
  [ -z "$subject" ] && subject="<subject>"
  [ -n "$prtok" ] && [[ "$subject" != "$prtok"* ]] && subject="${prtok}${subject}"
  if [ "$ext" = "mp4" ] || [ "$ext" = "webm" ]; then
    printf '~/Documents/claude-screenshots/%s/%s%s-%s-%s.mp4' "$ticket" "$subdir" "$ticket" "$nn" "$subject"
  else
    printf '~/Documents/claude-screenshots/%s/%s%s-%s-%s-%s.png' "$ticket" "$subdir" "$ticket" "$nn" "$subject" "${theme:-<light|dark>}"
  fi
}
