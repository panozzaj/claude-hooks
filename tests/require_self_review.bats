#!/usr/bin/env bats
#
# Tests for the require_self_review PreToolUse hook and record_self_review.

bats_require_minimum_version 1.5.0

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../scripts/PreToolUse/require_self_review"
  RECORD="$BATS_TEST_DIRNAME/../scripts/common/record_self_review"
  export SELF_REVIEW_DIR="$BATS_TEST_TMPDIR/reviews"
  REPO="$BATS_TEST_TMPDIR/myrepo"
  git init -q -b main "$REPO"
  git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
  git -C "$REPO" checkout -q -b QUAL-1-feature
  git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m work
}

run_hook() {
  jq -n --arg cmd "$1" --arg cwd "${2:-$REPO}" \
    '{tool_name: "Bash", tool_input: {command: $cmd}, cwd: $cwd}' | "$SCRIPT"
}

commit() {
  git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "$1"
}

denied() { [[ "$output" == *'"permissionDecision": "deny"'* ]]; }

@test "ignores commands other than gh pr create" {
  run run_hook "gh pr view 12"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "denies gh pr create with no receipt" {
  run run_hook "gh pr create --title x --body y"
  denied
  [[ "$output" == *"No self-review recorded for myrepo branch QUAL-1-feature"* ]]
}

@test "allows once the branch head is recorded" {
  (cd "$REPO" && "$RECORD" --level high --model fable --findings 2) >/dev/null
  run run_hook "gh pr create --title x"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "still allows after fix commits on top of the reviewed commit" {
  (cd "$REPO" && "$RECORD") >/dev/null
  commit "fix review finding"
  run run_hook "gh pr create --title x"
  [ -z "$output" ]
}

@test "denies when the reviewed commit left the branch history" {
  (cd "$REPO" && "$RECORD") >/dev/null
  git -C "$REPO" reset -q --hard HEAD~1
  commit "rewritten"
  run run_hook "gh pr create --title x"
  denied
  [[ "$output" == *"isn't part of the branch's current history"* ]]
}

@test "uses --head and a leading cd from another directory" {
  git -C "$REPO" checkout -q main
  run run_hook "cd $REPO && gh pr create --head QUAL-1-feature --title x" "$BATS_TEST_TMPDIR"
  denied
  [[ "$output" == *"branch QUAL-1-feature"* ]]
  (cd "$REPO" && "$RECORD" QUAL-1-feature) >/dev/null
  run run_hook "cd $REPO && gh pr create --head QUAL-1-feature --title x" "$BATS_TEST_TMPDIR"
  [ -z "$output" ]
}

@test "a worktree shares the main checkout's receipts" {
  git -C "$REPO" worktree add -q "$BATS_TEST_TMPDIR/myrepo-wt" -b QUAL-2-other main
  run run_hook "gh pr create" "$BATS_TEST_TMPDIR/myrepo-wt"
  [[ "$output" == *"myrepo branch QUAL-2-other"* ]]
  (cd "$BATS_TEST_TMPDIR/myrepo-wt" && "$RECORD") >/dev/null
  run run_hook "gh pr create" "$BATS_TEST_TMPDIR/myrepo-wt"
  [ -z "$output" ]
}

@test "SKIP_SELF_REVIEW=1 in the command skips the check" {
  run run_hook "SKIP_SELF_REVIEW=1 gh pr create --title x"
  [ -z "$output" ]
}

@test "ignores the phrase inside quotes or arguments" {
  run run_hook 'echo "gh pr create --title x"'
  [ -z "$output" ]
  run run_hook "grep -n 'gh pr create' notes.md"
  [ -z "$output" ]
}

@test "catches it after && or ; and with env prefixes" {
  run run_hook "git push && gh pr create --title x"
  denied
  run run_hook "true; GH_DEBUG=1 gh pr create"
  denied
}

@test "--sha records an earlier reviewed commit" {
  reviewed=$(git -C "$REPO" rev-parse HEAD)
  commit "fix after review"
  (cd "$REPO" && "$RECORD" --sha "$reviewed") >/dev/null
  [ "$(jq -r .reviewed_sha "$SELF_REVIEW_DIR/myrepo/QUAL-1-feature.json")" = "$reviewed" ]
  run run_hook "gh pr create"
  [ -z "$output" ]
}

@test "--sha refuses a commit that isn't on the branch" {
  git -C "$REPO" checkout -q -b elsewhere main
  commit "unrelated"
  other=$(git -C "$REPO" rev-parse HEAD)
  git -C "$REPO" checkout -q QUAL-1-feature
  run bash -c "cd '$REPO' && '$RECORD' --sha $other"
  [ "$status" -ne 0 ]
  [[ "$output" == *"is not on branch QUAL-1-feature"* ]]
}

@test "outside a git repo, does nothing" {
  run run_hook "gh pr create" "$BATS_TEST_TMPDIR"
  [ -z "$output" ]
}

log_events() { jq -r .event "$SELF_REVIEW_DIR/log.jsonl" | paste -sd, -; }

@test "log.jsonl keeps every review and each hook decision" {
  run run_hook "gh pr create"
  (cd "$REPO" && "$RECORD" --level high --model fable --findings 3) >/dev/null
  commit "fix review finding"
  run run_hook "gh pr create"
  git -C "$REPO" reset -q --hard HEAD~2
  commit "rewritten"
  run run_hook "gh pr create"
  (cd "$REPO" && "$RECORD") >/dev/null
  run run_hook "SKIP_SELF_REVIEW=1 gh pr create"
  [ "$(log_events)" = "deny_missing,review,allow,deny_stale,review,skip" ]
  run jq -c 'select(.event == "review") | [.repo, .branch, .level, .model, .findings]' "$SELF_REVIEW_DIR/log.jsonl"
  [ "${lines[0]}" = '["myrepo","QUAL-1-feature","high","fable",3]' ]
  [ "$(jq -c 'select(.event == "allow") | .commits_after_review' "$SELF_REVIEW_DIR/log.jsonl")" = 1 ]
  [ "$(jq -r 'select(.event == "deny_stale") | .reason' "$SELF_REVIEW_DIR/log.jsonl")" = not_ancestor ]
  [ "$(jq -s 'map(select(.event == "review") | .findings) | add' "$SELF_REVIEW_DIR/log.jsonl")" = 3 ]
}

@test "the skip token only counts as a prefix on gh pr create" {
  run run_hook "gh pr create --body 'note: SKIP_SELF_REVIEW=1 was not used'"
  denied
  run run_hook "SKIP_SELF_REVIEW=10 gh pr create"
  denied
  run run_hook "git push && GH_DEBUG=1 SKIP_SELF_REVIEW=1 gh pr create --title x"
  [ -z "$output" ]
}

@test "deny_stale gives a reason for an unreadable receipt or a missing branch" {
  mkdir -p "$SELF_REVIEW_DIR/myrepo"
  : >"$SELF_REVIEW_DIR/myrepo/QUAL-1-feature.json"
  run run_hook "gh pr create"
  denied
  (cd "$REPO" && "$RECORD") >/dev/null
  cp "$SELF_REVIEW_DIR/myrepo/QUAL-1-feature.json" "$SELF_REVIEW_DIR/myrepo/nope.json"
  run run_hook "gh pr create --head nope"
  denied
  [ "$(jq -r 'select(.event == "deny_stale") | .reason' "$SELF_REVIEW_DIR/log.jsonl" | paste -sd, -)" = "unreadable_receipt,branch_not_found" ]
}

@test "logs a skip or an allow even when the repo or branch can't be resolved" {
  git -C "$REPO" checkout -q --detach
  run run_hook "SKIP_SELF_REVIEW=1 gh pr create"
  [ -z "$output" ]
  run run_hook "gh pr create" "$BATS_TEST_TMPDIR"
  [ -z "$output" ]
  [ "$(log_events)" = "skip,allow_unresolved" ]
}

@test "a log write failure doesn't change the hook's decision" {
  (cd "$REPO" && "$RECORD") >/dev/null
  rm "$SELF_REVIEW_DIR/log.jsonl"
  mkdir "$SELF_REVIEW_DIR/log.jsonl"
  run run_hook "gh pr create"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run run_hook "SKIP_SELF_REVIEW=1 gh pr create"
  [ -z "$output" ]
  commit "rewritten"
  git -C "$REPO" reset -q --hard HEAD~2
  commit "rewritten again"
  run --separate-stderr run_hook "gh pr create"
  [ -z "$stderr" ]
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$output"
  rm -r "$SELF_REVIEW_DIR/myrepo"
  run --separate-stderr run_hook "gh pr create"
  [ -z "$stderr" ]
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$output"
}
