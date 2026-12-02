#!/usr/bin/env bash

# shellcheck disable=SC2031
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
wrapper="${repo_root}/scripts/host-bridge/wrapper/sleepy-bridge"
common_sh="${repo_root}/scripts/host-bridge/lib/common.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local message="$3"

  [[ "${expected}" == "${actual}" ]] || fail "${message}: expected '${expected}', got '${actual}'"
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local message="$3"

  [[ "${haystack}" == *"${needle}"* ]] || fail "${message}: missing '${needle}'"
}

json_get() {
  local key="$1"

  python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1], ""))' "${key}"
}

json_bool() {
  local key="$1"

  python3 -c 'import json,sys; value=json.load(sys.stdin).get(sys.argv[1]); print("true" if value else "false")' "${key}"
}

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}" "${repo_root}/.build/host-bridge/test-phase1-session"' EXIT

bin_dir="${tmpdir}/bin"
session_dir="${repo_root}/.build/host-bridge/test-phase1-session"
mkdir -p "${bin_dir}" "${session_dir}"

cat > "${bin_dir}/xcodegen" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'xcodegen %s\n' "$*"
EOF

cat > "${bin_dir}/xcodebuild" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'xcodebuild %s\n' "$*"
if [[ "$*" == *"-derivedDataPath ./.build build"* ]]; then
  mkdir -p ./.build/Build/Products/Debug
  : > ./.build/Build/Products/Debug/Sleepy.app
fi
EOF

cat > "${bin_dir}/open" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'open %s\n' "$*"
EOF

chmod +x "${bin_dir}/xcodegen" "${bin_dir}/xcodebuild" "${bin_dir}/open"

default_session_dir="$(
  # shellcheck source=scripts/host-bridge/lib/common.sh
  source "${common_sh}"
  bridge_session_dir
)"
assert_eq "${repo_root}/.build/host-bridge/session" "${default_session_dir}" "default session directory"

result="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${session_dir}" \
  SLEEPY_BRIDGE_XCODEGEN_BIN="${bin_dir}/xcodegen" \
  SLEEPY_BRIDGE_XCODEBUILD_BIN="${bin_dir}/xcodebuild" \
  SLEEPY_BRIDGE_OPEN_BIN="${bin_dir}/open" \
  "${wrapper}" generate
)"

assert_eq "true" "$(printf '%s' "${result}" | json_bool ok)" "generate ok field"
assert_eq "generate" "$(printf '%s' "${result}" | json_get command)" "generate command field"
assert_eq "." "$(printf '%s' "${result}" | json_get repo_root)" "repo root field"
assert_contains "$(printf '%s' "${result}" | json_get log_path)" ".build/host-bridge/test-phase1-session/logs/generate." "generate log path"

invalid_result="$(
  set +e
  "${wrapper}" unknown 2>/dev/null
  exit 0
)"
assert_eq "false" "$(printf '%s' "${invalid_result}" | json_bool ok)" "invalid command failure field"
assert_eq "64" "$(printf '%s' "${invalid_result}" | json_get exit_code)" "invalid command exit code"

if [[ -e "${repo_root}/scripts/host-bridge/install" || -e "${repo_root}/scripts/host-bridge/uninstall" ]]; then
  fail "unexpected install/uninstall entrypoints"
fi

disallowed_refs="$(
  rg -n 'sudo|bridge-root|SLEEPY_BRIDGE_SUDO|/usr/local/var|/var/run|sysadminctl|dscl' \
    "${repo_root}/scripts/host-bridge/lib" \
    "${repo_root}/scripts/host-bridge/start" \
    "${repo_root}/scripts/host-bridge/status" \
    "${repo_root}/scripts/host-bridge/invoke" \
    "${repo_root}/scripts/host-bridge/stop" \
    "${repo_root}/scripts/host-bridge/wrapper" \
    || true
)"
assert_eq "" "${disallowed_refs}" "disallowed legacy references"

printf 'phase1 checks passed\n'
