# Shared stub helpers — `load helpers/stubs` in setup().
#
# Tests that must not reach launchctl, osascript, or a sibling repo's
# python/git/pip put fake commands first on PATH. Each fake appends
# "<name> <args>" to $STUB_CALLS, so a test can assert what was called and
# with which label, then runs the body it was given (default: exit 0).
#
# The fakes are /bin/sh scripts on purpose: scripts/coverage.sh traces zsh
# and this repo's bash scripts, and has no business tracing a fake.

# Creates $TEST_DIR/bin and an empty call log. Needs TEST_DIR set.
make_stub_bin() {
  STUB_BIN="$TEST_DIR/bin"
  STUB_CALLS="$TEST_DIR/calls.log"
  mkdir -p "$STUB_BIN"
  : > "$STUB_CALLS"
}

# stub NAME [BODY] [DIR] — writes fake command NAME into DIR (default
# $STUB_BIN). BODY is /bin/sh code; pass it in single quotes.
stub() {
  local name="$1" body="${2:-exit 0}" dir="${3:-$STUB_BIN}"
  mkdir -p "$dir"
  {
    printf '#!/bin/sh\n'
    printf 'echo "%s $*" >> "%s"\n' "$name" "$STUB_CALLS"
    printf '%s\n' "$body"
  } > "$dir/$name"
  chmod +x "$dir/$name"
}

# A fake sibling repo with a venv whose `activate` does nothing: the fake
# python on PATH stays the one that runs.
make_fake_repo() {
  mkdir -p "$1/.venv/bin" "$1/scripts"
  : > "$1/.venv/bin/activate"
}

# The label every sandboxed test uses. Never the real schedule's label.
test_label() {
  echo "com.sbecker11.recruiting-automation-TEST-$$"
}

# refute_grep PATTERN FILE — fails the test when FILE has a matching line.
# (A bare `! grep …` in the middle of a bats test never fails it.)
refute_grep() {
  if grep -q -- "$1" "$2"; then
    echo "unexpected match for '$1' in $2:" >&2
    grep -- "$1" "$2" >&2
    return 1
  fi
}

# output_has TEXT — fails the test unless bats' $output contains TEXT.
# Use this and `[ … ]` for assertions: under the bash 3.2 that macOS ships,
# a failing `[[ … ]]` or `(( … ))` that is not the last line of a test does
# not fail it.
output_has() {
  case "$output" in
    *"$1"*) return 0 ;;
  esac
  echo "output lacks '$1':" >&2
  echo "$output" >&2
  return 1
}

# output_lacks TEXT — fails the test when bats' $output contains TEXT.
output_lacks() {
  case "$output" in
    *"$1"*)
      echo "output has unexpected '$1':" >&2
      echo "$output" >&2
      return 1
      ;;
  esac
}
