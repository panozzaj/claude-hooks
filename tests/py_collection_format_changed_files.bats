#!/usr/bin/env bats

load test_helper

setup() {
  setup_test_repo
  SCRIPT_PATH="$SCRIPTS_DIR/py_collection_format_changed_files"
}

teardown() {
  teardown_test_repo
}

write_clean_py() {
  cat > "$1" << 'EOF'
NAMES = frozenset({
    "alpha",
    "beta",
    "gamma",
    "zeta",
})
PAIR = ("x", "y")
EOF
}

write_bad_inline_py() {
  cat > "$1" << 'EOF'
BAD = {"d", "c", "b", "a"}
EOF
}

write_bad_grouped_py() {
  cat > "$1" << 'EOF'
BAD = {
    "alpha", "beta",
    "gamma",
    "zeta",
}
EOF
}

@test "shows N/A when called with no file arguments" {
  run "$SCRIPT_PATH"
  [ "$status" -eq 0 ]
  output_stripped=$(echo "$output" | strip_colors)
  [[ "$output_stripped" == "py_collection_format: N/A" ]]
}

@test "shows N/A for non-Python file via JSON input" {
  run bash -c 'echo "{\"tool_input\": {\"file_path\": \"test.rs\"}}" | '"$SCRIPT_PATH"
  [ "$status" -eq 0 ]
  output_stripped=$(echo "$output" | strip_colors)
  [[ "$output_stripped" == "py_collection_format: N/A" ]]
}

@test "passes clean file (one per line, alphabetized, tuple inline)" {
  write_clean_py good.py
  run "$SCRIPT_PATH" good.py
  [ "$status" -eq 0 ]
  output_stripped=$(echo "$output" | strip_colors)
  [[ "$output_stripped" == "py_collection_format: ✓" ]]
}

@test "fails single-line 4-entry unsorted set (untracked = all lines new)" {
  write_bad_inline_py bad.py
  run "$SCRIPT_PATH" bad.py
  [ "$status" -eq 2 ]
  [[ "$output" == *"split one entry per line"* ]]
  [[ "$output" == *"not alphabetized"* ]]
}

@test "fails multiline set with entries sharing a line" {
  write_bad_grouped_py grouped.py
  run "$SCRIPT_PATH" grouped.py
  [ "$status" -eq 2 ]
  [[ "$output" == *"one entry per line"* ]]
}

@test "respects fmt-ok and order-ok escapes" {
  cat > escaped.py << 'EOF'
DELTAS = {"w", "e", "n", "s"}  # fmt-ok: compass pairs  # order-ok: compass pairs
EOF
  run "$SCRIPT_PATH" escaped.py
  [ "$status" -eq 0 ]
}

@test "diff-aware: committed violations are not flagged on unrelated edit" {
  write_bad_inline_py legacy.py
  git add legacy.py
  git commit -q -m "legacy violation"
  echo 'X = 1' >> legacy.py
  run "$SCRIPT_PATH" legacy.py
  [ "$status" -eq 0 ]
}

@test "diff-aware: violation on a changed line is flagged" {
  write_clean_py evolving.py
  git add evolving.py
  git commit -q -m "clean"
  echo 'BAD = {"d", "c", "b", "a"}' >> evolving.py
  run "$SCRIPT_PATH" evolving.py
  [ "$status" -eq 2 ]
  [[ "$output" == *"not alphabetized"* ]]
}

@test "via JSON input flags a bad file" {
  write_bad_inline_py json_bad.py
  run bash -c 'echo "{\"tool_input\": {\"file_path\": \"json_bad.py\"}}" | '"$SCRIPT_PATH"
  [ "$status" -eq 2 ]
  [[ "$output" == *"split one entry per line"* ]]
}
