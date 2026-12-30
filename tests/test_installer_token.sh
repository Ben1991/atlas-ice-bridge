#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$repo_root/scripts/token-setup.sh"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

MOCK_GENERATED_TOKEN="$(printf 'b%.0s' {1..64})"
MOCK_EXISTING_TOKEN="$(printf 'a%.0s' {1..64})"
MOCK_GENERATION_MARKER="$(mktemp)"
MOCK_OUTPUT="$(mktemp)"
trap 'rm -f -- "$MOCK_GENERATION_MARKER" "$MOCK_OUTPUT"' EXIT

MOCK_GENERATE_CHOICE=""
MOCK_SECRET_VALUES=()
MOCK_SECRET_INDEX=0

atlas-ice() {
  [[ "$*" == "token new" ]] || {
    printf 'unexpected atlas-ice invocation\n' >&2
    return 2
  }
  printf 'generated\n' >> "$MOCK_GENERATION_MARKER"
  printf '%s' "$MOCK_GENERATED_TOKEN"
}

show_token_prompt() {
  :
}

read_token_choice() {
  printf -v "$1" '%s' "$MOCK_GENERATE_CHOICE"
}

ask_secret() {
  local variable_name="$1" default_value="$3" answer=""
  answer="${MOCK_SECRET_VALUES[$MOCK_SECRET_INDEX]:-}"
  MOCK_SECRET_INDEX=$((MOCK_SECRET_INDEX + 1))
  printf -v "$variable_name" '%s' "${answer:-$default_value}"
}

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  [[ "$1" == "$2" ]] || fail "$3 (expected '$2', got '$1')"
}

test_first_install_generates_and_captures_without_printing() {
  : > "$MOCK_GENERATION_MARKER"
  yes_mode=false
  atlas_token=""
  MOCK_GENERATE_CHOICE=""
  MOCK_SECRET_VALUES=()
  MOCK_SECRET_INDEX=0

  configure_atlas_token > "$MOCK_OUTPUT"
  assert_eq "$atlas_token" "$MOCK_GENERATED_TOKEN" 'generated token was not captured'
  [[ -s "$MOCK_GENERATION_MARKER" ]] || fail 'token generation command was not called'
  if grep -Fq "$MOCK_GENERATED_TOKEN" "$MOCK_OUTPUT"; then
    fail 'generated token was printed to installer output'
  fi
}

test_update_keeps_stored_token_without_explicit_rotation() {
  : > "$MOCK_GENERATION_MARKER"
  yes_mode=false
  atlas_token="$MOCK_EXISTING_TOKEN"
  MOCK_GENERATE_CHOICE=""
  MOCK_SECRET_VALUES=("")
  MOCK_SECRET_INDEX=0

  configure_atlas_token > "$MOCK_OUTPUT"
  assert_eq "$atlas_token" "$MOCK_EXISTING_TOKEN" 'stored token changed without explicit consent'
  [[ ! -s "$MOCK_GENERATION_MARKER" ]] || fail 'stored token was rotated without explicit consent'
}

test_explicit_rotation_replaces_token() {
  : > "$MOCK_GENERATION_MARKER"
  yes_mode=false
  atlas_token="$MOCK_EXISTING_TOKEN"
  MOCK_GENERATE_CHOICE=y
  MOCK_SECRET_VALUES=()
  MOCK_SECRET_INDEX=0

  configure_atlas_token > "$MOCK_OUTPUT"
  assert_eq "$atlas_token" "$MOCK_GENERATED_TOKEN" 'explicit rotation did not capture the replacement token'
  [[ -s "$MOCK_GENERATION_MARKER" ]] || fail 'explicit rotation did not call ATLAS token generation'
}

test_empty_interactive_input_warns_then_reprompts() {
  : > "$MOCK_GENERATION_MARKER"
  yes_mode=false
  atlas_token=""
  MOCK_GENERATE_CHOICE=n
  MOCK_SECRET_VALUES=("" "$MOCK_EXISTING_TOKEN")
  MOCK_SECRET_INDEX=0

  configure_atlas_token > "$MOCK_OUTPUT" 2>&1
  assert_eq "$atlas_token" "$MOCK_EXISTING_TOKEN" 'installer did not reprompt after empty input'
  assert_eq "$MOCK_SECRET_INDEX" 2 'installer did not ask again after empty input'
  [[ ! -s "$MOCK_GENERATION_MARKER" ]] || fail 'declining generation still generated a token'
  grep -Fq 'The API check was not sent' "$MOCK_OUTPUT" || fail 'empty input warning was not shown'
}

test_empty_yes_mode_exits_without_retrying() {
  yes_mode=true
  atlas_token=""
  MOCK_GENERATE_CHOICE=""
  MOCK_SECRET_VALUES=()
  MOCK_SECRET_INDEX=0

  if ( configure_atlas_token > "$MOCK_OUTPUT" 2>&1 ); then
    fail 'empty --yes configuration unexpectedly succeeded'
  fi
  grep -Fq 'A token is required with --yes' "$MOCK_OUTPUT" || fail 'empty --yes configuration did not explain how to fix it'
  assert_eq "$MOCK_SECRET_INDEX" 0 '--yes attempted an interactive retry'
}

test_first_install_generates_and_captures_without_printing
test_update_keeps_stored_token_without_explicit_rotation
test_explicit_rotation_replaces_token
test_empty_interactive_input_warns_then_reprompts
test_empty_yes_mode_exits_without_retrying

printf 'Installer token flow tests passed.\n'
