#!/usr/bin/env bash
# sf stage 8: mechanistic code review by GPT-6.3 Astra through the Codex CLI (read-only sandbox).
# Claude does not review; it triages this file's findings and re-opens the slice where they hold.
# Usage: astra-review.sh [--base BRANCH | --commit SHA | --uncommitted] [--hunt FILE] [--out FILE]
# Prints the path of the findings file. Exit 3: codex not signed in.
set -euo pipefail

diffcmd="git diff main...HEAD"
hunt=""
out=".claude/reviews/astra-$(date +%Y%m%d-%H%M%S).md"
while [ $# -gt 0 ]; do
  case "$1" in
    --base) diffcmd="git diff $2...HEAD"; shift 2 ;;
    --commit) diffcmd="git show $2"; shift 2 ;;
    --uncommitted) diffcmd="git diff HEAD (plus untracked files from git status)"; shift ;;
    --hunt) hunt="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    *) echo "astra-review: unknown argument $1" >&2; exit 2 ;;
  esac
done

codex login status >/dev/null 2>&1 || { echo "astra-review: codex is not signed in; run: codex login" >&2; exit 3; }
mkdir -p "$(dirname "$out")"

prompt="Review the change shown by: $diffcmd. Read the surrounding code and callers as needed; you are in a read-only sandbox.
"'You are the independent reviewer for this change. Be skeptical, not agreeable.
Hunt specifically for:
1. Correctness bugs: wrong logic, unhandled edge cases, broken callers, data loss.
2. The "third state": a test or gate that passes for the wrong reason (asserts nothing real, tests a mock, skips silently, or a gate whose pass logic was written by the same author as the code it judges).
3. Security problems at trust boundaries, and secrets in code or logs.
4. Spec drift: behaviour the change claims but does not deliver.
For each finding give: file:line, severity (critical/high/medium/low), what is wrong, a concrete failing input or scenario, and the smallest fix. Say "no findings" if there are none. Do not pad with style nits.'
if [ -n "$hunt" ]; then
  prompt+=$'\n\nAlso check each of these open findings from the requirements sweep, and say whether the change leaves it open:\n'"$(cat "$hunt")"
fi

# `codex exec review` refuses custom instructions alongside a diff scope, so use exec read-only.
printf '%s' "$prompt" | codex exec -s read-only -m "${ASTRA_MODEL:-gpt-6.3-astra}" --ephemeral \
  -o "$out" - >"$out.log" 2>&1
echo "$out"
