#!/usr/bin/env bash

# shellcheck disable=SC2031
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
start_script="${repo_root}/scripts/host-bridge/start"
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

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT

fake_sshd="${tmpdir}/fake-sshd"
cat > "${fake_sshd}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

mode="serve"
config=""
log_file=""

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    -t)
      mode="test"
      shift
      ;;
    -f)
      config="$2"
      shift 2
      ;;
    -E)
      log_file="$2"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done

[[ -n "${config}" ]] || exit 1
pid_file="$(sed -n 's/^PidFile //p' "${config}")"
[[ -n "${pid_file}" ]] || exit 1

for required in \
  'PasswordAuthentication no' \
  'PermitTTY no' \
  'DisableForwarding yes' \
  'AuthorizedKeysFile ' \
  'ForceCommand '; do
  grep -q "${required}" "${config}" || exit 1
done

if [[ "${mode}" == "test" ]]; then
  exit 0
fi

(sleep 300) >/dev/null 2>&1 < /dev/null &
daemon_pid="$!"
printf '%s\n' "${daemon_pid}" > "${pid_file}"
printf 'fake sshd started\n' >> "${log_file}"
exit 0
EOF
chmod +x "${fake_sshd}"

help_output="$("${start_script}" --help)"
assert_contains "${help_output}" "--listen-address <ipv4>" "start help listen-address"
assert_contains "${help_output}" "Docker-only auto-discovery" "start help autodiscovery"
assert_contains "${help_output}" "host.docker.internal" "start help mac fallback"

failure_output="$(
  set +e
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" "${start_script}" 2>/dev/null
  exit 0
)"
assert_eq "address_resolution_failed" "$(printf '%s' "${failure_output}" | python3 -c 'import json,sys; print(json.load(sys.stdin)["error"]["code"])')" "auto-discovery failure code"

session_dir="${tmpdir}/session"
success_output="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${session_dir}" \
  SLEEPY_BRIDGE_SSHD_BIN="${fake_sshd}" \
  SLEEPY_BRIDGE_PORT="22444" \
  "${start_script}" --listen-address 127.0.0.1
)"

assert_eq "127.0.0.1" "$(printf '%s' "${success_output}" | json_get listen_address)" "session listen address"
assert_eq "127.0.0.1" "$(printf '%s' "${success_output}" | json_get connection_host)" "explicit loopback connection host"
assert_eq "22444" "$(printf '%s' "${success_output}" | json_get port)" "session port"
assert_eq "${session_dir}" "$(printf '%s' "${success_output}" | json_get session_dir)" "session directory field"

for expected_file in \
  "${session_dir}/logs" \
  "${session_dir}/tmp" \
  "${session_dir}/session.json" \
  "${session_dir}/sshd.pid" \
  "${session_dir}/sshd.log" \
  "${session_dir}/ssh_host_ed25519_key" \
  "${session_dir}/ssh_host_ed25519_key.pub" \
  "${session_dir}/client_ed25519" \
  "${session_dir}/client_ed25519.pub" \
  "${session_dir}/authorized_keys" \
  "${session_dir}/sshd_config" \
  "${session_dir}/known_hosts"; do
  [[ -e "${expected_file}" ]] || fail "missing session file ${expected_file}"
done

assert_contains "$(
  # shellcheck source=scripts/host-bridge/lib/common.sh
  source "${common_sh}"
  bridge_json_file_get "${session_dir}/session.json" "known_hosts_path"
)" "${session_dir}/known_hosts" "known_hosts metadata path"
[[ -n "$(printf '%s' "${success_output}" | json_get pid_started_at)" ]] || fail "missing pid_started_at"
assert_contains "$(cat "${session_dir}/known_hosts")" "[127.0.0.1]:22444" "known_hosts explicit bind entry"

pid="$(<"${session_dir}/sshd.pid")"
kill "${pid}" 2>/dev/null || true

darwin_session_dir="${tmpdir}/darwin-session"
darwin_output="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${darwin_session_dir}" \
  SLEEPY_BRIDGE_SSHD_BIN="${fake_sshd}" \
  SLEEPY_BRIDGE_PORT="22445" \
  SLEEPY_BRIDGE_OS_NAME="Darwin" \
  "${start_script}"
)"

assert_eq "127.0.0.1" "$(printf '%s' "${darwin_output}" | json_get listen_address)" "darwin fallback listen address"
assert_eq "host.docker.internal" "$(printf '%s' "${darwin_output}" | json_get connection_host)" "darwin fallback connection host"
assert_contains "$(cat "${darwin_session_dir}/known_hosts")" "[127.0.0.1]:22445" "darwin known_hosts loopback entry"
assert_contains "$(cat "${darwin_session_dir}/known_hosts")" "[host.docker.internal]:22445" "darwin known_hosts connection entry"

pid="$(<"${darwin_session_dir}/sshd.pid")"
kill "${pid}" 2>/dev/null || true

printf 'phase2 checks passed\n'
