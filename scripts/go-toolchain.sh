#!/usr/bin/env bash

go_is_compatible() {
  local candidate="$1" output version major minor
  [[ -x "$candidate" ]] || return 1
  output="$("$candidate" version 2>/dev/null)" || return 1
  version="${output#go version go}"
  version="${version%% *}"
  [[ "$version" =~ ^([0-9]+)\.([0-9]+) ]] || return 1
  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  (( major > 1 || (major == 1 && minor >= 26) ))
}

find_compatible_go() {
  local managed_go="$1" system_go candidate
  local -a candidates=()
  system_go="$(command -v go || true)"
  [[ -n "$system_go" ]] && candidates+=("$system_go")
  [[ "$system_go" == "$managed_go" ]] || candidates+=("$managed_go")

  for candidate in "${candidates[@]}"; do
    if go_is_compatible "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

install_managed_go_archive() {
  local archive="$1" expected_sha="$2" toolchain_dir="$3" staging_dir="$4"
  local staged_go

  # Verify and start the replacement before changing the managed installation.
  printf '%s  %s\n' "$expected_sha" "$archive" | sha256sum --check --status || return 1
  rm -rf -- "$staging_dir"
  mkdir -p -- "$staging_dir" || return 1
  tar -xzf "$archive" -C "$staging_dir" --strip-components=1 || return 1
  staged_go="$staging_dir/bin/go"
  go_is_compatible "$staged_go" || return 1

  if [[ -e "$toolchain_dir" || -L "$toolchain_dir" ]]; then
    if [[ -d "$toolchain_dir" ]] && go_is_compatible "$toolchain_dir/bin/go"; then
      rm -rf -- "$staging_dir"
      printf '%s\n' "$toolchain_dir/bin/go"
      return 0
    fi
    rm -rf -- "$toolchain_dir" || return 1
  fi

  install -d -m 0755 "$(dirname -- "$toolchain_dir")" || return 1
  mv -- "$staging_dir" "$toolchain_dir" || return 1
  printf '%s\n' "$toolchain_dir/bin/go"
}
