#!/usr/bin/env bats

load test_helper

setup() {
  setup_test_repo
  SCRIPT_PATH="$SCRIPTS_DIR/typescript_check_changed_files"

  # Mock npx: report where tsc ran, and fail so the hook prints its output.
  MOCK_DIR="$TEST_REPO/.mocks"
  mkdir -p "$MOCK_DIR"
  cat > "$MOCK_DIR/npx" << 'EOF_MOCK'
#!/bin/bash
echo "tsc ran in $(pwd -P)"
exit 1
EOF_MOCK
  chmod +x "$MOCK_DIR/npx"
  export PATH="$MOCK_DIR:$PATH"
  # Keep nvm out of the way so the mock is used.
  export NVM_DIR="$TEST_REPO/.no-nvm"
}

teardown() {
  teardown_test_repo
}

@test "type-checks in the edited file's project, not the current directory" {
  # e.g. a git worktree whose node_modules differ from the checkout the
  # session was started in
  cd "$TEST_REPO"
  echo '{}' > package.json
  echo '{}' > tsconfig.json
  mkdir -p "$TEST_REPO/worktree/app"
  echo '{}' > "$TEST_REPO/worktree/package.json"
  echo '{}' > "$TEST_REPO/worktree/tsconfig.json"
  touch "$TEST_REPO/worktree/app/foo.ts"

  run "$SCRIPT_PATH" "$TEST_REPO/worktree/app/foo.ts"

  [[ "$output" == *"tsc ran in $(cd "$TEST_REPO/worktree" && pwd -P)"* ]]
}

@test "still type-checks from the current project for a relative path" {
  cd "$TEST_REPO"
  echo '{}' > package.json
  echo '{}' > tsconfig.json
  mkdir -p app
  touch app/foo.ts

  run "$SCRIPT_PATH" app/foo.ts

  [[ "$output" == *"tsc ran in $(cd "$TEST_REPO" && pwd -P)"* ]]
}
