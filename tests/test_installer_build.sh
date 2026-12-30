#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=../scripts/build-bridge.sh
source "$repo_root/scripts/build-bridge.sh"

test_dir="$(mktemp -d)"
trap 'rm -rf -- "$test_dir"' EXIT
mock_go="$test_dir/mock-go"
mock_args="$test_dir/go-args"

cat >"$mock_go" <<'MOCK_GO'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n%s\n' "${GOMAXPROCS:-}" "$*" >"$MOCK_GO_ARGS"
case "${MOCK_GO_MODE:-success}" in
  failure)
    printf 'synthetic compiler diagnostic\n' >&2
    exit 23
    ;;
  interrupt)
    printf '%s\n' "$BASHPID" >"$MOCK_GO_PID_FILE"
    trap 'kill "$sleep_pid" >/dev/null 2>&1 || true; wait "$sleep_pid" >/dev/null 2>&1 || true; exit 143' TERM
    sleep 30 &
    sleep_pid=$!
    wait "$sleep_pid"
    ;;
  success)
    output_path=""
    previous=""
    for argument in "$@"; do
      if [[ "$previous" == -o ]]; then
        output_path="$argument"
        break
      fi
      previous="$argument"
    done
    [[ -n "$output_path" ]]
    printf 'mock bridge binary\n' >"$output_path"
    printf 'mock module download complete\n'
    ;;
  *) exit 99 ;;
esac
MOCK_GO
chmod +x "$mock_go"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

test_successful_build() {
  local binary="$test_dir/success-bridge" log="$test_dir/success.log" output="$test_dir/success-output"
  MOCK_GO_ARGS="$mock_args" build_bridge_binary "$mock_go" "$repo_root" "$binary" "$log" >"$output" 2>&1 || fail 'mock successful build returned failure'
  [[ -s "$binary" ]] || fail 'successful build did not create its binary'
  grep -Fxq '2' <(head -n 1 "$mock_args") || fail 'build did not set GOMAXPROCS=2'
  grep -Fq -- '-p=1' "$mock_args" || fail 'build did not limit Go package parallelism'
  grep -Fq 'mock module download complete' "$output" || fail 'successful build did not forward Go output'
  grep -Fq 'Build complete.' "$output" || fail 'successful build did not report completion'
}

test_failed_build_prints_diagnostic() {
  local binary="$test_dir/failure-bridge" log="$test_dir/failure.log" output="$test_dir/failure-output"
  if MOCK_GO_ARGS="$mock_args" MOCK_GO_MODE=failure build_bridge_binary "$mock_go" "$repo_root" "$binary" "$log" >"$output" 2>&1; then
    fail 'mock failed build unexpectedly succeeded'
  fi
  grep -Fq 'synthetic compiler diagnostic' "$output" || fail 'compiler diagnostic was not shown'
}

test_interruption_cleans_up_build_process() {
  local pid_file="$test_dir/build.pid" harness="$test_dir/build-harness.sh"
  local binary="$test_dir/interrupt-bridge" log="$test_dir/interrupt.log" output="$test_dir/interrupt-output"
  local harness_pid build_pid attempt

  cat >"$harness" <<'HARNESS'
#!/usr/bin/env bash
set -Eeuo pipefail
source "$BUILD_TEST_REPO/scripts/build-bridge.sh"
trap 'cleanup_bridge_build' EXIT
trap 'exit 143' TERM
bridge_build_progress_enabled() { return 0; }
build_bridge_binary "$BUILD_TEST_GO" "$BUILD_TEST_REPO" "$BUILD_TEST_OUTPUT" "$BUILD_TEST_LOG"
HARNESS

  BUILD_TEST_REPO="$repo_root" BUILD_TEST_GO="$mock_go" BUILD_TEST_OUTPUT="$binary" BUILD_TEST_LOG="$log" \
    MOCK_GO_ARGS="$mock_args" MOCK_GO_MODE=interrupt MOCK_GO_PID_FILE="$pid_file" \
    bash "$harness" >"$output" 2>&1 &
  harness_pid=$!

  for attempt in {1..100}; do
    [[ -s "$pid_file" ]] && break
    sleep 0.05
  done
  [[ -s "$pid_file" ]] || {
    kill "$harness_pid" >/dev/null 2>&1 || true
    wait "$harness_pid" >/dev/null 2>&1 || true
    fail 'mock build did not start for interruption test'
  }
  build_pid="$(cat "$pid_file")"

  kill -TERM "$harness_pid"
  wait "$harness_pid" >/dev/null 2>&1 || true
  for attempt in {1..100}; do
    kill -0 "$build_pid" >/dev/null 2>&1 || break
    sleep 0.05
  done
  if kill -0 "$build_pid" >/dev/null 2>&1; then
    fail 'interrupted installer left its Go build process running'
  fi
}

test_successful_build
test_failed_build_prints_diagnostic
test_interruption_cleans_up_build_process
printf 'Installer build lifecycle tests passed.\n'

