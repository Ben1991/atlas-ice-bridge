#!/usr/bin/env bash

bridge_build_pid=""
bridge_build_progress_pid=""

cleanup_bridge_build() {
  if [[ -n "$bridge_build_pid" ]]; then
    kill "$bridge_build_pid" >/dev/null 2>&1 || true
    wait "$bridge_build_pid" >/dev/null 2>&1 || true
    bridge_build_pid=""
  fi
  if [[ -n "$bridge_build_progress_pid" ]]; then
    kill "$bridge_build_progress_pid" >/dev/null 2>&1 || true
    wait "$bridge_build_progress_pid" >/dev/null 2>&1 || true
    bridge_build_progress_pid=""
  fi
}

bridge_build_progress_enabled() {
  [[ -t 1 ]]
}

build_bridge_binary() {
  local go_bin="$1" repository_dir="$2" output_path="$3" build_log="$4"
  local build_status elapsed

  bridge_build_pid=""
  bridge_build_progress_pid=""
  GOMAXPROCS=2 "$go_bin" -C "$repository_dir" build -p=1 -trimpath -ldflags='-s -w' -o "$output_path" ./cmd/bridge >"$build_log" 2>&1 &
  bridge_build_pid=$!

  if bridge_build_progress_enabled; then
    (
      build_started="$SECONDS"
      while kill -0 "$bridge_build_pid" >/dev/null 2>&1; do
        elapsed=$((SECONDS - build_started))
        printf '\rPreparing Bridge... %02d:%02d elapsed' "$((elapsed / 60))" "$((elapsed % 60))"
        sleep 1
      done
      printf '\r'
    ) &
    bridge_build_progress_pid=$!
  fi

  if wait "$bridge_build_pid"; then
    bridge_build_pid=""
    if [[ -n "$bridge_build_progress_pid" ]]; then
      kill "$bridge_build_progress_pid" >/dev/null 2>&1 || true
      wait "$bridge_build_progress_pid" >/dev/null 2>&1 || true
      bridge_build_progress_pid=""
      printf '\rBuild complete.                                      \n'
    else
      cat "$build_log"
      printf 'Build complete.\n'
    fi
  else
    build_status=$?
    bridge_build_pid=""
    if [[ -n "$bridge_build_progress_pid" ]]; then
      kill "$bridge_build_progress_pid" >/dev/null 2>&1 || true
      wait "$bridge_build_progress_pid" >/dev/null 2>&1 || true
      bridge_build_progress_pid=""
      printf '\n'
    fi
    cat "$build_log" >&2
    return "$build_status"
  fi
}

