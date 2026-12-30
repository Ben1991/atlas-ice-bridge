#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$repo_root/scripts/go-toolchain.sh"

test_dir="$(mktemp -d)"
trap 'rm -rf -- "$test_dir"' EXIT
mock_bin="$test_dir/mock-bin"
mkdir -p "$mock_bin"
original_path="$PATH"
export PATH="$mock_bin:$PATH"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  [[ "$1" == "$2" ]] || fail "$3 (expected '$2', got '$1')"
}

write_go() {
  local path="$1" version="$2" mode="${3:-ok}"
  mkdir -p "$(dirname -- "$path")"
  cat >"$path" <<EOF
#!/usr/bin/env bash
[[ "$mode" == ok ]] || exit 1
printf 'go version go%s linux/arm64\\n' '$version'
EOF
  chmod +x "$path"
}

cat >"$mock_bin/sha256sum" <<'MOCK_SHA'
#!/usr/bin/env bash
[[ "${MOCK_CHECKSUM_FAIL:-false}" != true ]]
MOCK_SHA
chmod +x "$mock_bin/sha256sum"

cat >"$mock_bin/tar" <<'MOCK_TAR'
#!/usr/bin/env bash
set -Eeuo pipefail
destination=""
while (($#)); do
  case "$1" in
    -C) destination="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[[ -n "$destination" ]]
printf 'tar called\n' >>"$MOCK_TAR_MARKER"
mkdir -p "$destination/bin"
cat >"$destination/bin/go" <<EOF
#!/usr/bin/env bash
[[ "${MOCK_EXTRACT_MODE:-ok}" == ok ]] || exit 1
printf 'go version go%s linux/arm64\\n' "${MOCK_EXTRACT_VERSION:-1.27.5}"
EOF
chmod +x "$destination/bin/go"
MOCK_TAR
chmod +x "$mock_bin/tar"

test_compatible_go_in_path_is_reused() {
  local managed="$test_dir/managed/go"
  write_go "$mock_bin/go" "1.27.5"
  write_go "$managed" "1.27.5"
  assert_eq "$(find_compatible_go "$managed")" "$mock_bin/go" 'compatible Go in PATH was not preferred'
}

test_managed_go_is_reused_when_path_version_is_old() {
  local managed="$test_dir/managed-old-path/go"
  write_go "$mock_bin/go" "1.25.0"
  write_go "$managed" "1.27.5"
  assert_eq "$(find_compatible_go "$managed")" "$managed" 'compatible managed Go was ignored when PATH Go was too old'
}

test_missing_go_is_installed_from_valid_archive() {
  local archive="$test_dir/go.tar.gz" target="$test_dir/install/go1.27.5" result
  printf 'fixture archive' >"$archive"
  write_go "$mock_bin/go" "1.25.0"
  export MOCK_TAR_MARKER="$test_dir/tar-called"
  unset MOCK_CHECKSUM_FAIL
  export MOCK_EXTRACT_VERSION="1.27.5" MOCK_EXTRACT_MODE=ok

  result="$(install_managed_go_archive "$archive" valid-sha "$target" "$test_dir/stage")"
  assert_eq "$result" "$target/bin/go" 'installer returned the wrong managed Go path'
  go_is_compatible "$result" || fail 'installed managed Go failed its version check'
  [[ -s "$MOCK_TAR_MARKER" ]] || fail 'valid archive was not extracted'
}

test_bad_archive_preserves_existing_toolchain() {
  local archive="$test_dir/bad-go.tar.gz" target="$test_dir/preserve/go1.27.5" result
  printf 'bad fixture archive' >"$archive"
  write_go "$mock_bin/go" "1.25.0"
  write_go "$target/bin/go" "1.27.5"
  export MOCK_TAR_MARKER="$test_dir/tar-should-not-run"
  rm -f "$MOCK_TAR_MARKER"
  export MOCK_CHECKSUM_FAIL=true

  if result="$(install_managed_go_archive "$archive" bad-sha "$target" "$test_dir/stage" 2>&1)"; then
    fail 'archive with a bad checksum was accepted'
  fi
  go_is_compatible "$target/bin/go" || fail 'existing managed toolchain was damaged by a checksum failure'
  [[ ! -e "$MOCK_TAR_MARKER" ]] || fail 'archive extraction ran before checksum validation'
}

test_invalid_extracted_go_preserves_existing_toolchain() {
  local archive="$test_dir/invalid-extract.tar.gz" target="$test_dir/preserve-extract/go1.27.5" result
  printf 'fixture archive' >"$archive"
  write_go "$mock_bin/go" "1.25.0"
  write_go "$target/bin/go" "1.27.5"
  export MOCK_TAR_MARKER="$test_dir/invalid-extract-tar-called"
  unset MOCK_CHECKSUM_FAIL
  export MOCK_EXTRACT_VERSION="1.25.0" MOCK_EXTRACT_MODE=ok

  if result="$(install_managed_go_archive "$archive" valid-sha "$target" "$test_dir/invalid-extract-stage" 2>&1)"; then
    fail 'archive containing an unsupported Go version was accepted'
  fi
  go_is_compatible "$target/bin/go" || fail 'existing managed toolchain was damaged by extracted-version validation failure'
}

test_unusable_managed_toolchain_is_replaced_after_validation() {
  local archive="$test_dir/replacement.tar.gz" target="$test_dir/replace/go1.27.5" result
  printf 'fixture archive' >"$archive"
  write_go "$mock_bin/go" "1.25.0"
  write_go "$target/bin/go" "1.25.0"
  export MOCK_TAR_MARKER="$test_dir/replacement-tar-called"
  unset MOCK_CHECKSUM_FAIL
  export MOCK_EXTRACT_VERSION="1.27.5" MOCK_EXTRACT_MODE=ok

  result="$(install_managed_go_archive "$archive" valid-sha "$target" "$test_dir/replacement-stage")"
  assert_eq "$result" "$target/bin/go" 'replacement returned the wrong path'
  go_is_compatible "$result" || fail 'unusable managed Go was not replaced'
  [[ -s "$MOCK_TAR_MARKER" ]] || fail 'replacement archive was not validated and extracted'
}

test_compatible_go_in_path_is_reused
test_managed_go_is_reused_when_path_version_is_old
test_missing_go_is_installed_from_valid_archive
test_bad_archive_preserves_existing_toolchain
test_invalid_extracted_go_preserves_existing_toolchain
test_unusable_managed_toolchain_is_replaced_after_validation

PATH="$original_path"
printf 'Installer Go toolchain tests passed.\n'
