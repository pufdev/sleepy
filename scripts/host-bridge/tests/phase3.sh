#!/usr/bin/env bash

# shellcheck disable=SC2031
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
start_script="${repo_root}/scripts/host-bridge/start"
status_script="${repo_root}/scripts/host-bridge/status"
stop_script="${repo_root}/scripts/host-bridge/stop"
invoke_script="${repo_root}/scripts/host-bridge/invoke"
user_name="$(id -un)"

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

json_nested_get() {
  local path="$1"
  python3 -c 'import json,sys; data=json.load(sys.stdin); value=data
for key in sys.argv[1].split("."):
    value=value.get(key, "") if isinstance(value, dict) else ""
print(value)' "${path}"
}

pid_started_at() {
  ps -p "$1" -o lstart= | sed 's/^[[:space:]]*//'
}

launch_fake_bridge_daemon() {
  local config_path="$1"

  bash -c "exec -a 'sshd -f ${config_path}' sleep 300" >/dev/null 2>&1 < /dev/null &
  printf '%s\n' "$!"
}

write_transport_files() {
  local session_dir="$1"

  : > "${session_dir}/client_ed25519"
  : > "${session_dir}/known_hosts"
}

write_session_config() {
  local session_dir="$1"

  cat > "${session_dir}/sshd_config" <<EOF
PidFile ${session_dir}/sshd.pid
EOF
}

write_session_metadata() {
  local session_dir="$1"
  local connection_host="$2"
  local port="$3"
  local pid_started_at_value="${4:-}"

  cat > "${session_dir}/session.json" <<EOF
{"listen_address":"127.0.0.1","connection_host":"${connection_host}","port":${port},"user":"${user_name}","pid_started_at":"${pid_started_at_value}","client_key_path":"${session_dir}/client_ed25519","known_hosts_path":"${session_dir}/known_hosts","started_at":"2026-03-25T00:00:00Z"}
EOF
}

cleanup() {
  local pid

  for pid in $(jobs -pr); do
    kill "${pid}" 2>/dev/null || true
  done
  rm -rf "${tmpdir}"
}

tmpdir="$(mktemp -d)"
trap cleanup EXIT

fake_ssh="${tmpdir}/fake-ssh"
cat > "${fake_ssh}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${FAKE_SSH_CAPTURE:-}" ]]; then
  printf '%s\n' "$@" > "${FAKE_SSH_CAPTURE}"
fi
if [[ -n "${FAKE_SSH_OUTPUT:-}" ]]; then
  printf '%s\n' "${FAKE_SSH_OUTPUT}"
else
  printf '{"error":{"code":"invalid_command"}}\n'
fi
exit "${FAKE_SSH_EXIT_CODE:-0}"
EOF
chmod +x "${fake_ssh}"

host_fallback_ssh="${tmpdir}/host-fallback-ssh"
cat > "${host_fallback_ssh}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${FAKE_SSH_CAPTURE:-}" ]]; then
  printf '%s\n' "$*" >> "${FAKE_SSH_CAPTURE}"
fi
for arg in "$@"; do
  case "${arg}" in
    *@host.docker.internal)
      exit 255
      ;;
    *@127.0.0.1)
      printf '{"error":{"code":"invalid_command"}}\n'
      exit 0
      ;;
  esac
done
exit 255
EOF
chmod +x "${host_fallback_ssh}"

fake_ssh_keygen="${tmpdir}/fake-ssh-keygen"
cat > "${fake_ssh_keygen}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
output_path=""
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    -f)
      output_path="${2:-}"
      shift 2
      ;;
    -C|-N|-t)
      shift 2
      ;;
    -q)
      shift
      ;;
    *)
      shift
      ;;
  esac
done
[[ -n "${output_path}" ]] || exit 64
printf 'PRIVATE KEY\n' > "${output_path}"
printf 'ssh-ed25519 AAAATEST sleepy-host-bridge\n' > "${output_path}.pub"
EOF
chmod +x "${fake_ssh_keygen}"

fake_sshd="${tmpdir}/fake-sshd"
cat > "${fake_sshd}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
config_path=""
log_path=""
test_only=0
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    -t)
      test_only=1
      shift
      ;;
    -E)
      log_path="$2"
      shift 2
      ;;
    -f)
      config_path="$2"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done
[[ -n "${config_path}" ]] || exit 64
if [[ "${test_only}" -eq 1 ]]; then
  exit 0
fi
pid_file="$(sed -n 's/^PidFile[[:space:]]\+//p' "${config_path}" | head -n 1)"
[[ -n "${pid_file}" ]] || exit 64
bash -c "exec -a 'sshd -f ${config_path}' sleep 300" >/dev/null 2>&1 < /dev/null &
child_pid="$!"
printf '%s\n' "${child_pid}" > "${pid_file}"
if [[ -n "${log_path}" ]]; then
  printf 'fake sshd launched %s\n' "${child_pid}" >> "${log_path}"
fi
if [[ -n "${SLEEPY_TEST_SSHD_LAUNCHES:-}" ]]; then
  printf '%s %s\n' "${child_pid}" "${config_path}" >> "${SLEEPY_TEST_SSHD_LAUNCHES}"
fi
EOF
chmod +x "${fake_sshd}"

no_session_status="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${tmpdir}/none" \
  "${status_script}"
)"
assert_eq "no_session" "$(printf '%s' "${no_session_status}" | json_get status)" "status no_session"

stale_dir="${tmpdir}/stale"
mkdir -p "${stale_dir}"
cat > "${stale_dir}/session.json" <<EOF
{"listen_address":"127.0.0.1","connection_host":"127.0.0.1","port":22222,"user":"${user_name}","client_key_path":"${stale_dir}/client","known_hosts_path":"${stale_dir}/known_hosts","started_at":"2026-03-25T00:00:00Z"}
EOF
printf '999999\n' > "${stale_dir}/sshd.pid"

stale_status="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${stale_dir}" \
  "${status_script}"
)"
assert_eq "stale_session" "$(printf '%s' "${stale_status}" | json_get status)" "status stale_session"

active_dir="${tmpdir}/active"
mkdir -p "${active_dir}"
(sleep 300) >/dev/null 2>&1 < /dev/null &
active_pid="$!"
active_started_at="$(pid_started_at "${active_pid}")"
cat > "${active_dir}/session.json" <<EOF
{"listen_address":"127.0.0.1","connection_host":"host.docker.internal","port":22444,"user":"${user_name}","pid_started_at":"${active_started_at}","client_key_path":"${active_dir}/client_ed25519","known_hosts_path":"${active_dir}/known_hosts","started_at":"2026-03-25T00:00:00Z"}
EOF
printf '%s\n' "${active_pid}" > "${active_dir}/sshd.pid"
write_transport_files "${active_dir}"

active_status="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${active_dir}" \
  "${status_script}"
)"
assert_eq "active" "$(printf '%s' "${active_status}" | json_get status)" "status active"
assert_eq "host.docker.internal" "$(printf '%s' "${active_status}" | json_get connection_host)" "status connection host"

mismatch_dir="${tmpdir}/mismatch"
mkdir -p "${mismatch_dir}"
cat > "${mismatch_dir}/session.json" <<EOF
{"listen_address":"127.0.0.1","connection_host":"host.docker.internal","port":22444,"user":"${user_name}","pid_started_at":"1970 Jan 01 00:00:00","client_key_path":"${mismatch_dir}/client_ed25519","known_hosts_path":"${mismatch_dir}/known_hosts","started_at":"2026-03-25T00:00:00Z"}
EOF
printf '%s\n' "${active_pid}" > "${mismatch_dir}/sshd.pid"
write_transport_files "${mismatch_dir}"

mismatch_status="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${mismatch_dir}" \
  "${status_script}"
)"
assert_eq "stale_session" "$(printf '%s' "${mismatch_status}" | json_get status)" "status pid fingerprint mismatch"

invalid_host_dir="${tmpdir}/invalid-host"
mkdir -p "${invalid_host_dir}"
cat > "${invalid_host_dir}/session.json" <<EOF
{"listen_address":"127.0.0.1","connection_host":"evil.example.com","port":22444,"user":"${user_name}","pid_started_at":"${active_started_at}","client_key_path":"${invalid_host_dir}/client_ed25519","known_hosts_path":"${invalid_host_dir}/known_hosts","started_at":"2026-03-25T00:00:00Z"}
EOF
printf '%s\n' "${active_pid}" > "${invalid_host_dir}/sshd.pid"
write_transport_files "${invalid_host_dir}"

invalid_host_status="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${invalid_host_dir}" \
  "${status_script}"
)"
assert_eq "stale_session" "$(printf '%s' "${invalid_host_status}" | json_get status)" "status rejects tampered connection host"

probe_dir="${tmpdir}/probe"
mkdir -p "${probe_dir}"
cat > "${probe_dir}/session.json" <<EOF
{"listen_address":"127.0.0.1","connection_host":"host.docker.internal","port":22444,"user":"${user_name}","client_key_path":"/etc/passwd","known_hosts_path":"/etc/hosts","started_at":"2026-03-25T00:00:00Z"}
EOF
printf '999999\n' > "${probe_dir}/sshd.pid"
write_transport_files "${probe_dir}"

probe_status="$(
  FAKE_SSH_CAPTURE="${tmpdir}/ssh.args" \
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${probe_dir}" \
  SLEEPY_BRIDGE_SSH_BIN="${fake_ssh}" \
  "${status_script}"
)"
assert_eq "active" "$(printf '%s' "${probe_status}" | json_get status)" "status probe fallback"

host_probe_dir="${tmpdir}/host-probe"
mkdir -p "${host_probe_dir}"
cat > "${host_probe_dir}/session.json" <<EOF
{"listen_address":"127.0.0.1","connection_host":"host.docker.internal","port":22445,"user":"${user_name}","client_key_path":"${host_probe_dir}/client_ed25519","known_hosts_path":"${host_probe_dir}/known_hosts","started_at":"2026-03-25T00:00:00Z"}
EOF
write_transport_files "${host_probe_dir}"

host_probe_status="$(
  FAKE_SSH_CAPTURE="${tmpdir}/host-probe.args" \
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${host_probe_dir}" \
  SLEEPY_BRIDGE_SSH_BIN="${host_fallback_ssh}" \
  "${status_script}"
)"
assert_eq "active" "$(printf '%s' "${host_probe_status}" | json_get status)" "status falls back from connection_host to listen_address"
host_probe_args="$(cat "${tmpdir}/host-probe.args")"
assert_contains "${host_probe_args}" "${user_name}@host.docker.internal" "status first probes connection_host"
assert_contains "${host_probe_args}" "${user_name}@127.0.0.1" "status then probes listen_address"

invoke_output="$(
  FAKE_SSH_CAPTURE="${tmpdir}/ssh.args" \
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${probe_dir}" \
  SLEEPY_BRIDGE_SSH_BIN="${fake_ssh}" \
  "${invoke_script}" logs --tail 200
)"
assert_eq '{"error":{"code":"invalid_command"}}' "${invoke_output}" "invoke transport output"
ssh_args="$(tr '\n' ' ' < "${tmpdir}/ssh.args")"
assert_eq "-p 22444 -F /dev/null -i ${probe_dir}/client_ed25519 -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=${probe_dir}/known_hosts -o GlobalKnownHostsFile=/dev/null -o RequestTTY=no -o ClearAllForwardings=yes -o PermitLocalCommand=no -o ProxyCommand=none -o CanonicalizeHostname=no -o IdentityAgent=none -o UpdateHostKeys=no ${user_name}@host.docker.internal sleepy-bridge logs --tail 200 " "${ssh_args}" "invoke ssh arguments"

start_launches="${tmpdir}/start.launches"
start_dir="${tmpdir}/start-session"
start_output="$(
  SLEEPY_TEST_SSHD_LAUNCHES="${start_launches}" \
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${start_dir}" \
  SLEEPY_BRIDGE_PORT=22661 \
  SLEEPY_BRIDGE_SSHD_BIN="${fake_sshd}" \
  SLEEPY_BRIDGE_SSH_BIN="${fake_ssh}" \
  SLEEPY_BRIDGE_SSH_KEYGEN_BIN="${fake_ssh_keygen}" \
  "${start_script}" --listen-address 127.0.0.1
)"
assert_eq "127.0.0.1" "$(printf '%s' "${start_output}" | json_get listen_address)" "start fresh listen address"
assert_eq "22661" "$(printf '%s' "${start_output}" | json_get port)" "start fresh port"
start_pid="$(<"${start_dir}/sshd.pid")"
assert_contains "$(cat "${start_launches}")" "${start_pid}" "start launched fake sshd"

rm -f "${start_dir}/sshd.pid"
start_reuse_output="$(
  SLEEPY_TEST_SSHD_LAUNCHES="${start_launches}" \
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${start_dir}" \
  SLEEPY_BRIDGE_PORT=22999 \
  SLEEPY_BRIDGE_SSHD_BIN="${fake_sshd}" \
  SLEEPY_BRIDGE_SSH_BIN="${fake_ssh}" \
  SLEEPY_BRIDGE_SSH_KEYGEN_BIN="${fake_ssh_keygen}" \
  "${start_script}" --listen-address 127.0.0.1
)"
assert_eq "22661" "$(printf '%s' "${start_reuse_output}" | json_get port)" "start reuses existing session metadata"
assert_eq "${start_pid}" "$(<"${start_dir}/sshd.pid")" "start repairs missing pid file"
assert_eq "1" "$(wc -l < "${start_launches}" | tr -d ' ')" "start does not launch a second daemon"

partial_start_dir="${tmpdir}/partial-start"
mkdir -p "${partial_start_dir}"
printf 'orphaned state\n' > "${partial_start_dir}/orphan.txt"
partial_start_launches="${tmpdir}/partial-start.launches"
partial_start_output="$(
  SLEEPY_TEST_SSHD_LAUNCHES="${partial_start_launches}" \
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${partial_start_dir}" \
  SLEEPY_BRIDGE_PORT=22662 \
  SLEEPY_BRIDGE_SSHD_BIN="${fake_sshd}" \
  SLEEPY_BRIDGE_SSH_BIN="${fake_ssh}" \
  SLEEPY_BRIDGE_SSH_KEYGEN_BIN="${fake_ssh_keygen}" \
  "${start_script}" --listen-address 127.0.0.1
)"
assert_eq "22662" "$(printf '%s' "${partial_start_output}" | json_get port)" "start cleans stale partial session"
[[ ! -e "${partial_start_dir}/orphan.txt" ]] || fail "start did not clean stale partial state"

replace_dir="${tmpdir}/replace-start"
mkdir -p "${replace_dir}"
write_transport_files "${replace_dir}"
write_session_config "${replace_dir}"
replace_old_pid="$(launch_fake_bridge_daemon "${replace_dir}/sshd_config")"
replace_old_started_at="$(pid_started_at "${replace_old_pid}")"
write_session_metadata "${replace_dir}" "evil.example.com" 22663 "${replace_old_started_at}"
replace_launches="${tmpdir}/replace-start.launches"
replace_output="$(
  SLEEPY_TEST_SSHD_LAUNCHES="${replace_launches}" \
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${replace_dir}" \
  SLEEPY_BRIDGE_PORT=22664 \
  SLEEPY_BRIDGE_SSHD_BIN="${fake_sshd}" \
  SLEEPY_BRIDGE_SSH_BIN="${fake_ssh}" \
  SLEEPY_BRIDGE_SSH_KEYGEN_BIN="${fake_ssh_keygen}" \
  "${start_script}" --listen-address 127.0.0.1
)"
assert_eq "22664" "$(printf '%s' "${replace_output}" | json_get port)" "start relaunches replaceable live session"
replace_new_pid="$(<"${replace_dir}/sshd.pid")"
[[ "${replace_new_pid}" != "${replace_old_pid}" ]] || fail "start reused a daemon that should have been replaced"
if kill -0 "${replace_old_pid}" 2>/dev/null; then
  fail "start left the replaceable old daemon running"
fi

stop_output="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${active_dir}" \
  "${stop_script}"
)"
assert_eq "stopped" "$(printf '%s' "${stop_output}" | json_get status)" "stop status"
[[ ! -d "${active_dir}" ]] || fail "stop did not remove session directory"

recover_stop_dir="${tmpdir}/recover-stop"
mkdir -p "${recover_stop_dir}"
write_transport_files "${recover_stop_dir}"
write_session_config "${recover_stop_dir}"
recover_stop_pid="$(launch_fake_bridge_daemon "${recover_stop_dir}/sshd_config")"
recover_stop_started_at="$(pid_started_at "${recover_stop_pid}")"
write_session_metadata "${recover_stop_dir}" "127.0.0.1" 22665 "${recover_stop_started_at}"
recover_stop_output="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${recover_stop_dir}" \
  SLEEPY_BRIDGE_SSH_BIN="${fake_ssh}" \
  "${stop_script}"
)"
assert_eq "stopped" "$(printf '%s' "${recover_stop_output}" | json_get status)" "stop recovers missing pid"
if kill -0 "${recover_stop_pid}" 2>/dev/null; then
  fail "stop did not terminate the recovered daemon"
fi
[[ ! -d "${recover_stop_dir}" ]] || fail "stop did not clean recovered missing-pid session"

stale_stop_dir="${tmpdir}/stale-stop"
mkdir -p "${stale_stop_dir}"
printf 'partial state\n' > "${stale_stop_dir}/leftover.txt"
stale_stop_output="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${stale_stop_dir}" \
  "${stop_script}"
)"
assert_eq "stopped" "$(printf '%s' "${stale_stop_output}" | json_get status)" "stop cleans stale partial state"
[[ ! -d "${stale_stop_dir}" ]] || fail "stop did not remove stale partial session directory"

unrecoverable_stop_dir="${tmpdir}/unrecoverable-stop"
mkdir -p "${unrecoverable_stop_dir}"
write_transport_files "${unrecoverable_stop_dir}"
write_session_config "${unrecoverable_stop_dir}"
write_session_metadata "${unrecoverable_stop_dir}" "127.0.0.1" 22666 ""
unrecoverable_stop_output="$(
  set +e
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${unrecoverable_stop_dir}" \
  SLEEPY_BRIDGE_SSH_BIN="${fake_ssh}" \
  "${stop_script}"
  exit 0
)"
assert_eq "cleanup_failed" "$(printf '%s' "${unrecoverable_stop_output}" | json_get status)" "stop refuses unrecoverable active session"
assert_eq "cleanup_failed" "$(printf '%s' "${unrecoverable_stop_output}" | json_nested_get error.code)" "stop cleanup failure error code"
[[ -d "${unrecoverable_stop_dir}" ]] || fail "stop removed unrecoverable active session state"

stubborn_dir="${tmpdir}/stubborn"
mkdir -p "${stubborn_dir}"
bash -c 'trap "" TERM; while :; do sleep 1; done' >/dev/null 2>&1 &
stubborn_pid="$!"
stubborn_started_at="$(pid_started_at "${stubborn_pid}")"
cat > "${stubborn_dir}/session.json" <<EOF
{"listen_address":"127.0.0.1","connection_host":"host.docker.internal","port":22444,"user":"${user_name}","pid_started_at":"${stubborn_started_at}","client_key_path":"${stubborn_dir}/client_ed25519","known_hosts_path":"${stubborn_dir}/known_hosts","started_at":"2026-03-25T00:00:00Z"}
EOF
printf '%s\n' "${stubborn_pid}" > "${stubborn_dir}/sshd.pid"
write_transport_files "${stubborn_dir}"

stubborn_stop="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${stubborn_dir}" \
  "${stop_script}"
)"
assert_eq "stopped" "$(printf '%s' "${stubborn_stop}" | json_get status)" "stop escalates to kill"
if kill -0 "${stubborn_pid}" 2>/dev/null; then
  fail "stubborn process was not terminated"
fi

stop_again="$(
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${active_dir}" \
  "${stop_script}"
)"
assert_eq "no_session" "$(printf '%s' "${stop_again}" | json_get status)" "stop idempotent"

invoke_no_session="$(
  set +e
  SLEEPY_BRIDGE_REPO_ROOT="${repo_root}" \
  SLEEPY_BRIDGE_SESSION_DIR="${tmpdir}/missing" \
  "${invoke_script}" build
  exit 0
)"
assert_eq "no_active_session" "$(printf '%s' "${invoke_no_session}" | json_nested_get error.code)" "invoke no session"

kill "${active_pid}" 2>/dev/null || true
kill "${start_pid}" 2>/dev/null || true
kill "${replace_new_pid}" 2>/dev/null || true
kill "${replace_old_pid}" 2>/dev/null || true
kill "${recover_stop_pid}" 2>/dev/null || true
kill "${stubborn_pid}" 2>/dev/null || true

printf 'phase3 checks passed\n'
