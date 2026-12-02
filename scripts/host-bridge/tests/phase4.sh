#!/usr/bin/env bash

# shellcheck disable=SC2031
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
wrapper="${repo_root}/scripts/host-bridge/wrapper/sleepy-bridge"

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

json_nested_get() {
  local path="$1"
  python3 -c 'import json,sys; data=json.load(sys.stdin); value=data
for key in sys.argv[1].split("."):
    value=value.get(key, "") if isinstance(value, dict) else ""
print(value)' "${path}"
}

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT

bin_dir="${tmpdir}/bin"
session_dir="${tmpdir}/session"
mkdir -p "${bin_dir}" "${session_dir}/logs"

cat > "${bin_dir}/xcodegen" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${SLEEPY_TEST_FAIL_GENERATE:-0}" == "1" ]]; then
  printf 'generate failed\n' >&2
  exit 7
fi
printf 'xcodegen %s\n' "$*"
EOF

cat > "${bin_dir}/xcodebuild" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${SLEEPY_TEST_FAIL_XCODEBUILD:-}" in
  build)
    if [[ "$*" == *" build"* ]] && [[ "$*" != *"-derivedDataPath ./.build build"* ]]; then
      printf 'build failed\n' >&2
      exit 8
    fi
    ;;
  test)
    if [[ "$*" == *" test"* ]]; then
      printf 'test failed\n' >&2
      exit 9
    fi
    ;;
  run)
    if [[ "$*" == *"-derivedDataPath ./.build build"* ]]; then
      printf 'run build failed\n' >&2
      exit 10
    fi
    ;;
esac
printf 'xcodebuild %s\n' "$*"
if [[ "$*" == *"-derivedDataPath ./.build build"* ]]; then
  mkdir -p ./.build/Build/Products/Debug/Sleepy.app
fi
EOF

cat > "${bin_dir}/open" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${SLEEPY_TEST_FAIL_OPEN:-0}" == "1" ]]; then
  printf 'open failed\n' >&2
  exit 11
fi
printf 'open %s\n' "$*"
EOF

chmod +x "${bin_dir}/xcodegen" "${bin_dir}/xcodebuild" "${bin_dir}/open"

cat > "${bin_dir}/launchctl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "${FAKE_LAUNCHCTL_CAPTURE}"
shift 2
env -i "$@"
EOF
chmod +x "${bin_dir}/launchctl"

printf 'existing build log\n' > "${session_dir}/logs/build.sample.log"
printf 'existing test log\n' > "${session_dir}/logs/test.sample.log"
printf 'prior logs output\n' > "${session_dir}/logs/logs.prior.log"
printf 'outside secret\n' > "${tmpdir}/outside-secret.txt"
ln "${tmpdir}/outside-secret.txt" "${session_dir}/logs/build.malicious.log"

common_env=(
  "SLEEPY_BRIDGE_REPO_ROOT=${repo_root}"
  "SLEEPY_BRIDGE_SESSION_DIR=${session_dir}"
  "SLEEPY_BRIDGE_XCODEGEN_BIN=${bin_dir}/xcodegen"
  "SLEEPY_BRIDGE_XCODEBUILD_BIN=${bin_dir}/xcodebuild"
  "SLEEPY_BRIDGE_OPEN_BIN=${bin_dir}/open"
)

generate_output="$(env "${common_env[@]}" "${wrapper}" generate)"
assert_eq "true" "$(printf '%s' "${generate_output}" | json_bool ok)" "generate ok"
assert_eq "generate" "$(printf '%s' "${generate_output}" | json_get command)" "generate command"
assert_eq "." "$(printf '%s' "${generate_output}" | json_get repo_root)" "generate repo root"
assert_contains "$(printf '%s' "${generate_output}" | json_get log_path)" "${session_dir}/logs/generate." "generate log path"

build_failure="$(env "${common_env[@]}" SLEEPY_TEST_FAIL_XCODEBUILD=build "${wrapper}" build || true)"
assert_eq "false" "$(printf '%s' "${build_failure}" | json_bool ok)" "build failure ok"
assert_eq "8" "$(printf '%s' "${build_failure}" | json_get exit_code)" "build failure exit code"
assert_eq "command_failed" "$(printf '%s' "${build_failure}" | json_nested_get error.code)" "build failure error code"

test_failure="$(env "${common_env[@]}" SLEEPY_TEST_FAIL_XCODEBUILD=test "${wrapper}" test || true)"
assert_eq "false" "$(printf '%s' "${test_failure}" | json_bool ok)" "test failure ok"
assert_eq "9" "$(printf '%s' "${test_failure}" | json_get exit_code)" "test failure exit code"

run_output="$(env "${common_env[@]}" "${wrapper}" run)"
assert_eq "true" "$(printf '%s' "${run_output}" | json_bool ok)" "run ok"
assert_eq ".build/Build/Products/Debug/Sleepy.app" "$(printf '%s' "${run_output}" | json_nested_get artifacts.app_path)" "run app artifact"

logs_output="$(env "${common_env[@]}" "${wrapper}" logs --tail 1)"
assert_eq "true" "$(printf '%s' "${logs_output}" | json_bool ok)" "logs ok"
logs_log_path="$(printf '%s' "${logs_output}" | json_get log_path)"
if [[ "${logs_log_path}" == *"XXXXXX"* ]]; then
  fail "logs command returned a non-expanded mktemp path"
fi
assert_contains "$(cat "${logs_log_path}")" "existing build log" "logs command includes managed log output"
assert_contains "$(cat "${logs_log_path}")" "prior logs output" "logs command includes prior logs output"
if grep -q "outside secret" "${logs_log_path}"; then
  fail "logs command exposed non-bridge log content"
fi
if grep -q "==> ${logs_log_path} <==" "${logs_log_path}"; then
  fail "logs command aggregated its own output file"
fi

invalid_command="$(env "${common_env[@]}" "${wrapper}" unknown || true)"
assert_eq "false" "$(printf '%s' "${invalid_command}" | json_bool ok)" "unknown command ok"
assert_eq "invalid_command" "$(printf '%s' "${invalid_command}" | json_nested_get error.code)" "unknown command error code"

no_command="$(env "${common_env[@]}" "${wrapper}" || true)"
assert_eq "false" "$(printf '%s' "${no_command}" | json_bool ok)" "no command ok"
assert_eq "invalid_command" "$(printf '%s' "${no_command}" | json_nested_get error.code)" "no command error code"

invalid_logs_args="$(env "${common_env[@]}" "${wrapper}" logs --tail 0 || true)"
assert_eq "false" "$(printf '%s' "${invalid_logs_args}" | json_bool ok)" "invalid logs args ok"
assert_eq "invalid_arguments" "$(printf '%s' "${invalid_logs_args}" | json_nested_get error.code)" "invalid logs args error"

ssh_original="$(env "${common_env[@]}" SSH_ORIGINAL_COMMAND='sleepy-bridge logs --tail 1' "${wrapper}")"
assert_eq "true" "$(printf '%s' "${ssh_original}" | json_bool ok)" "ssh original command ok"

darwin_test_output="$(
  FAKE_LAUNCHCTL_CAPTURE="${tmpdir}/launchctl.args" \
  env "${common_env[@]}" \
    SLEEPY_BRIDGE_OS_NAME=Darwin \
    SLEEPY_BRIDGE_LAUNCHCTL_BIN="${bin_dir}/launchctl" \
    "${wrapper}" test
)"
assert_eq "true" "$(printf '%s' "${darwin_test_output}" | json_bool ok)" "darwin test ok"
launchctl_args="$(tr '\n' ' ' < "${tmpdir}/launchctl.args")"
assert_contains "${launchctl_args}" "asuser " "launchctl asuser used"
assert_contains "${launchctl_args}" "${bin_dir}/xcodebuild " "launchctl command target"

printf 'phase4 checks passed\n'
