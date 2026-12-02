#!/usr/bin/env bash

set -euo pipefail

bridge_lib_dir() {
  cd "$(dirname "${BASH_SOURCE[0]}")" && pwd
}

bridge_repo_root() {
  if [[ -n "${SLEEPY_BRIDGE_REPO_ROOT:-}" ]]; then
    printf '%s\n' "${SLEEPY_BRIDGE_REPO_ROOT}"
    return
  fi

  cd "$(bridge_lib_dir)/../../.." && pwd
}

bridge_session_dir() {
  if [[ -n "${SLEEPY_BRIDGE_SESSION_DIR:-}" ]]; then
    printf '%s\n' "${SLEEPY_BRIDGE_SESSION_DIR}"
    return
  fi

  printf '%s/.build/host-bridge/session\n' "$(bridge_repo_root)"
}

bridge_logs_dir() {
  printf '%s/logs\n' "$(bridge_session_dir)"
}

bridge_tmp_dir() {
  printf '%s/tmp\n' "$(bridge_session_dir)"
}

bridge_session_metadata_path() {
  printf '%s/session.json\n' "$(bridge_session_dir)"
}

bridge_session_pid_path() {
  printf '%s/sshd.pid\n' "$(bridge_session_dir)"
}

bridge_sshd_log_path() {
  printf '%s/sshd.log\n' "$(bridge_session_dir)"
}

bridge_host_key_path() {
  printf '%s/ssh_host_ed25519_key\n' "$(bridge_session_dir)"
}

bridge_client_key_path() {
  printf '%s/client_ed25519\n' "$(bridge_session_dir)"
}

bridge_authorized_keys_path() {
  printf '%s/authorized_keys\n' "$(bridge_session_dir)"
}

bridge_sshd_config_path() {
  printf '%s/sshd_config\n' "$(bridge_session_dir)"
}

bridge_known_hosts_path() {
  printf '%s/known_hosts\n' "$(bridge_session_dir)"
}

bridge_current_user() {
  id -un
}

bridge_os_name() {
  if [[ -n "${SLEEPY_BRIDGE_OS_NAME:-}" ]]; then
    printf '%s\n' "${SLEEPY_BRIDGE_OS_NAME}"
    return
  fi

  uname -s
}

bridge_require_repo_root() {
  local repo_root
  repo_root="$(bridge_repo_root)"

  if [[ ! -d "${repo_root}" ]]; then
    printf 'missing repo root: %s\n' "${repo_root}" >&2
    exit 1
  fi
}

bridge_prepare_session_dirs() {
  mkdir -p "$(bridge_logs_dir)" "$(bridge_tmp_dir)"
  chmod 700 "$(bridge_session_dir)" "$(bridge_logs_dir)" "$(bridge_tmp_dir)"
}

bridge_now_utc() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}

bridge_epoch_seconds() {
  date -u +"%s"
}

bridge_json_escape() {
  local input
  input="${1-}"
  input=${input//\\/\\\\}
  input=${input//\"/\\\"}
  input=${input//$'\n'/\\n}
  input=${input//$'\r'/\\r}
  input=${input//$'\t'/\\t}
  printf '%s' "${input}"
}

bridge_json_string() {
  printf '"%s"' "$(bridge_json_escape "${1-}")"
}

bridge_repo_relative_path() {
  local path="${1-}"
  local repo_root

  if [[ -z "${path}" ]]; then
    printf '\n'
    return
  fi

  repo_root="$(bridge_repo_root)"
  if [[ "${path}" == "${repo_root}" ]]; then
    printf '.\n'
    return
  fi

  if [[ "${path}" == "${repo_root}/"* ]]; then
    printf '%s\n' "${path#"${repo_root}/"}"
    return
  fi

  printf '%s\n' "${path}"
}

bridge_is_integer() {
  [[ "${1-}" =~ ^[0-9]+$ ]]
}

bridge_is_positive_integer() {
  bridge_is_integer "${1-}" || return 1
  (( "${1}" > 0 ))
}

bridge_validate_port_number() {
  local port="${1-}"

  bridge_is_integer "${port}" || return 1
  (( port >= 1024 && port <= 65535 ))
}

bridge_validate_connection_host() {
  local host="${1-}"

  if [[ "${host}" == "host.docker.internal" ]]; then
    return 0
  fi

  bridge_validate_ipv4 "${host}"
}

bridge_validate_user_name() {
  local user_name="${1-}"

  [[ "${user_name}" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]
}

bridge_is_safe_regular_file() {
  local path="${1-}"

  [[ -n "${path}" && -f "${path}" && ! -L "${path}" ]]
}

bridge_is_live_pid() {
  local pid="${1-}"

  if ! bridge_is_integer "${pid}"; then
    return 1
  fi

  kill -0 "${pid}" 2>/dev/null
}

bridge_pid_started_at() {
  local pid="${1-}"

  if ! bridge_is_integer "${pid}"; then
    return 1
  fi

  ps -p "${pid}" -o lstart= 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

bridge_pid_looks_like_sshd() {
  local pid="${1-}"
  local command_line

  if ! bridge_is_live_pid "${pid}"; then
    return 1
  fi

  command_line="$(ps -p "${pid}" -o command= 2>/dev/null | sed 's/^[[:space:]]*//' || true)"
  [[ "${command_line}" == *sshd* ]]
}

bridge_pid_matches_metadata() {
  local metadata_path="$1"
  local pid="${2-}"
  local expected_started_at actual_started_at

  if ! bridge_is_live_pid "${pid}"; then
    return 1
  fi

  expected_started_at="$(bridge_json_file_get "${metadata_path}" "pid_started_at")"
  if [[ -z "${expected_started_at}" ]]; then
    return 0
  fi

  actual_started_at="$(bridge_pid_started_at "${pid}" || true)"
  [[ -n "${actual_started_at}" && "${actual_started_at}" == "${expected_started_at}" ]]
}

bridge_read_session_pid() {
  local pid_file

  pid_file="$(bridge_session_pid_path)"
  if [[ -f "${pid_file}" ]]; then
    cat "${pid_file}"
  fi
}

bridge_write_session_pid() {
  local pid="${1-}"

  bridge_is_integer "${pid}" || return 1
  printf '%s\n' "${pid}" > "$(bridge_session_pid_path)"
  chmod 600 "$(bridge_session_pid_path)"
}

bridge_recover_sshd_pid_for_session() {
  local metadata_path="$1"
  local session_dir="$2"
  local config_path pid command_line

  [[ -f "${metadata_path}" ]] || return 1

  pid="$(bridge_read_session_pid)"
  if [[ -n "${pid}" ]] && bridge_pid_matches_metadata "${metadata_path}" "${pid}"; then
    printf '%s\n' "${pid}"
    return 0
  fi

  config_path="$(bridge_sshd_config_path)"
  [[ -n "${config_path}" ]] || return 1

  while read -r pid command_line; do
    [[ "${command_line}" == *sshd* ]] || continue
    if [[ "${command_line}" != *"${config_path}"* && "${command_line}" != *"${session_dir}"* ]]; then
      continue
    fi
    if bridge_pid_matches_metadata "${metadata_path}" "${pid}"; then
      printf '%s\n' "${pid}"
      return 0
    fi
  done < <(ps -eo pid=,command= 2>/dev/null)

  return 1
}

bridge_wait_for_pid_exit() {
  local pid="${1-}"
  local attempts="${2:-20}"
  local count=0

  while bridge_is_live_pid "${pid}" && [[ "${count}" -lt "${attempts}" ]]; do
    sleep 0.1
    count="$((count + 1))"
  done

  ! bridge_is_live_pid "${pid}"
}

bridge_stop_pid_if_matches() {
  local pid="${1-}"
  local metadata_path="${2:-}"

  if ! bridge_is_live_pid "${pid}"; then
    return 0
  fi

  if [[ -n "${metadata_path}" && -f "${metadata_path}" ]]; then
    if ! bridge_pid_matches_metadata "${metadata_path}" "${pid}"; then
      return 1
    fi
  elif ! bridge_pid_looks_like_sshd "${pid}"; then
    return 1
  fi

  kill "${pid}" 2>/dev/null || true
  if bridge_wait_for_pid_exit "${pid}" 20; then
    return 0
  fi

  kill -KILL "${pid}" 2>/dev/null || true
  bridge_wait_for_pid_exit "${pid}" 20
}

bridge_session_is_active() {
  local metadata_path="$1"
  local pid="${2-}"

  if ! bridge_validate_session_transport_metadata "${metadata_path}"; then
    return 1
  fi

  if bridge_pid_matches_metadata "${metadata_path}" "${pid}"; then
    return 0
  fi

  bridge_session_probe "${metadata_path}"
}

bridge_host_prepare_start_session() {
  local session_dir metadata_path recorded_pid recovered_pid

  session_dir="$(bridge_session_dir)"
  metadata_path="$(bridge_session_metadata_path)"
  recorded_pid="$(bridge_read_session_pid)"
  recovered_pid=""

  BRIDGE_HOST_RECONCILE_STATUS="no_session"
  BRIDGE_HOST_RECONCILE_PID=""
  BRIDGE_HOST_RECONCILE_MESSAGE=""

  if [[ ! -d "${session_dir}" ]]; then
    return 0
  fi

  recovered_pid="$(bridge_recover_sshd_pid_for_session "${metadata_path}" "${session_dir}" || true)"

  if [[ -f "${metadata_path}" ]] && bridge_session_is_active "${metadata_path}" "${recorded_pid}"; then
    if [[ -z "${recovered_pid}" ]]; then
      BRIDGE_HOST_RECONCILE_STATUS="cleanup_failed"
      BRIDGE_HOST_RECONCILE_MESSAGE="A live bridge session exists but the host could not recover its daemon pid safely."
      return 1
    fi

    bridge_write_session_pid "${recovered_pid}"
    BRIDGE_HOST_RECONCILE_STATUS="active"
    BRIDGE_HOST_RECONCILE_PID="${recovered_pid}"
    return 0
  fi

  if [[ -n "${recovered_pid}" ]]; then
    if ! bridge_stop_pid_if_matches "${recovered_pid}" "${metadata_path}"; then
      BRIDGE_HOST_RECONCILE_STATUS="cleanup_failed"
      BRIDGE_HOST_RECONCILE_PID="${recovered_pid}"
      BRIDGE_HOST_RECONCILE_MESSAGE="Failed to stop the existing bridge daemon before starting a fresh session."
      return 1
    fi
  fi

  bridge_cleanup_session_dir
  if [[ -d "${session_dir}" ]]; then
    BRIDGE_HOST_RECONCILE_STATUS="cleanup_failed"
    BRIDGE_HOST_RECONCILE_PID="${recovered_pid}"
    BRIDGE_HOST_RECONCILE_MESSAGE="Failed to remove the previous bridge session directory."
    return 1
  fi

  BRIDGE_HOST_RECONCILE_STATUS="cleaned"
  BRIDGE_HOST_RECONCILE_PID="${recovered_pid}"
}

bridge_host_reconcile_stop_session() {
  local session_dir metadata_path recorded_pid recovered_pid

  session_dir="$(bridge_session_dir)"
  metadata_path="$(bridge_session_metadata_path)"
  recorded_pid="$(bridge_read_session_pid)"
  recovered_pid=""

  BRIDGE_HOST_RECONCILE_STATUS="no_session"
  BRIDGE_HOST_RECONCILE_PID=""
  BRIDGE_HOST_RECONCILE_MESSAGE=""

  if [[ ! -d "${session_dir}" ]]; then
    return 0
  fi

  recovered_pid="$(bridge_recover_sshd_pid_for_session "${metadata_path}" "${session_dir}" || true)"

  if [[ -f "${metadata_path}" ]] && bridge_session_is_active "${metadata_path}" "${recorded_pid}"; then
    if [[ -z "${recovered_pid}" ]]; then
      BRIDGE_HOST_RECONCILE_STATUS="cleanup_failed"
      BRIDGE_HOST_RECONCILE_MESSAGE="A live bridge session exists but the host could not recover its daemon pid safely."
      return 1
    fi
  fi

  if [[ -n "${recovered_pid}" ]]; then
    if ! bridge_stop_pid_if_matches "${recovered_pid}" "${metadata_path}"; then
      BRIDGE_HOST_RECONCILE_STATUS="cleanup_failed"
      BRIDGE_HOST_RECONCILE_PID="${recovered_pid}"
      BRIDGE_HOST_RECONCILE_MESSAGE="Failed to stop the bridge daemon cleanly."
      return 1
    fi
  fi

  bridge_cleanup_session_dir
  if [[ -d "${session_dir}" ]]; then
    BRIDGE_HOST_RECONCILE_STATUS="cleanup_failed"
    BRIDGE_HOST_RECONCILE_PID="${recovered_pid}"
    BRIDGE_HOST_RECONCILE_MESSAGE="Failed to remove the session directory."
    return 1
  fi

  BRIDGE_HOST_RECONCILE_STATUS="stopped"
  BRIDGE_HOST_RECONCILE_PID="${recovered_pid}"
}

bridge_validate_ipv4() {
  local address="${1-}"
  local octet
  local old_ifs="${IFS}"

  [[ "${address}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1

  IFS='.'
  for octet in ${address}; do
    bridge_is_integer "${octet}" || {
      IFS="${old_ifs}"
      return 1
    }
    (( octet >= 0 && octet <= 255 )) || {
      IFS="${old_ifs}"
      return 1
    }
  done
  IFS="${old_ifs}"
}

bridge_resolve_ipv4_for_interface() {
  local interface="${1-}"

  if command -v ip >/dev/null 2>&1; then
    ip -4 addr show dev "${interface}" \
      | awk '/inet / { sub(/\/.*/, "", $2); print $2; exit }'
    return
  fi

  if command -v ifconfig >/dev/null 2>&1; then
    ifconfig "${interface}" 2>/dev/null \
      | awk '/inet / { print $2; exit }'
    return
  fi

  return 1
}

bridge_json_file_get() {
  local file="$1"
  local key="$2"

  [[ -f "${file}" ]] || return 1

  sed -n "s/.*\"${key}\": *\"\\([^\"]*\\)\".*/\\1/p" "${file}" | head -n 1
}

bridge_json_file_get_number() {
  local file="$1"
  local key="$2"

  [[ -f "${file}" ]] || return 1

  sed -n "s/.*\"${key}\": *\\([0-9][0-9]*\\).*/\\1/p" "${file}" | head -n 1
}

bridge_session_connection_host() {
  local metadata_path="$1"
  local connection_host

  connection_host="$(bridge_json_file_get "${metadata_path}" "connection_host")"
  if [[ -n "${connection_host}" ]]; then
    printf '%s\n' "${connection_host}"
    return
  fi

  bridge_json_file_get "${metadata_path}" "listen_address"
}

bridge_session_listen_address() {
  local metadata_path="$1"

  bridge_json_file_get "${metadata_path}" "listen_address"
}

bridge_session_transport_metadata_user() {
  local metadata_path="$1"

  bridge_json_file_get "${metadata_path}" "user"
}

bridge_session_transport_metadata_port() {
  local metadata_path="$1"

  bridge_json_file_get_number "${metadata_path}" "port"
}

bridge_validate_session_transport_metadata() {
  local metadata_path="$1"
  local connection_host port user_name

  [[ -f "${metadata_path}" ]] || return 1

  connection_host="$(bridge_session_connection_host "${metadata_path}")"
  port="$(bridge_session_transport_metadata_port "${metadata_path}")"
  user_name="$(bridge_session_transport_metadata_user "${metadata_path}")"

  bridge_validate_connection_host "${connection_host}" || return 1
  bridge_validate_port_number "${port}" || return 1
  bridge_validate_user_name "${user_name}" || return 1
  bridge_is_safe_regular_file "$(bridge_client_key_path)" || return 1
  bridge_is_safe_regular_file "$(bridge_known_hosts_path)" || return 1
}

bridge_resolve_session_file_path() {
  local metadata_path="$1"
  local key="$2"
  local default_path="$3"
  local raw_path

  raw_path="$(bridge_json_file_get "${metadata_path}" "${key}")"
  if [[ -z "${raw_path}" ]]; then
    printf '%s\n' "${default_path}"
    return
  fi

  if [[ "${raw_path}" = /* ]]; then
    if [[ -e "${raw_path}" ]]; then
      printf '%s\n' "${raw_path}"
      return
    fi
    printf '%s\n' "${default_path}"
    return
  fi

  printf '%s/%s\n' "$(bridge_repo_root)" "${raw_path}"
}

bridge_populate_ssh_common_args() {
  local client_key_path="$1"
  local known_hosts_path="$2"

  BRIDGE_SSH_COMMON_ARGS=(
    -F /dev/null
    -i "${client_key_path}"
    -o IdentitiesOnly=yes
    -o BatchMode=yes
    -o StrictHostKeyChecking=yes
    -o UserKnownHostsFile="${known_hosts_path}"
    -o GlobalKnownHostsFile=/dev/null
    -o RequestTTY=no
    -o ClearAllForwardings=yes
    -o PermitLocalCommand=no
    -o ProxyCommand=none
    -o CanonicalizeHostname=no
    -o IdentityAgent=none
    -o UpdateHostKeys=no
  )
}

bridge_make_temp_file() {
  local prefix="$1"
  local tmp_dir

  tmp_dir="$(bridge_tmp_dir)"
  mkdir -p "${tmp_dir}"
  mktemp "${tmp_dir}/${prefix}.XXXXXX"
}

bridge_templates_dir() {
  printf '%s/scripts/host-bridge/templates\n' "$(bridge_repo_root)"
}

bridge_template_path() {
  printf '%s/%s\n' "$(bridge_templates_dir)" "$1"
}

bridge_wrapper_root() {
  printf '%s/scripts/host-bridge/wrapper\n' "$(bridge_repo_root)"
}

bridge_wrapper_path() {
  printf '%s/sleepy-bridge\n' "$(bridge_wrapper_root)"
}

bridge_commands_dir() {
  printf '%s/commands\n' "$(bridge_wrapper_root)"
}

bridge_command_script() {
  printf '%s/%s\n' "$(bridge_commands_dir)" "$1"
}

bridge_log_file_path() {
  local command_name="$1"
  local timestamp temp_path log_path

  timestamp="$(date -u +"%Y%m%dT%H%M%SZ")"
  temp_path="$(mktemp "$(bridge_logs_dir)/${command_name}.${timestamp}.XXXXXX")"
  log_path="${temp_path}.log"
  mv "${temp_path}" "${log_path}"
  printf '%s\n' "${log_path}"
}

bridge_is_managed_log_filename() {
  local basename="${1-}"

  case "${basename}" in
    generate.*.log|build.*.log|test.*.log|run.*.log|package.*.log|logs.*.log)
      return 0
      ;;
  esac

  return 1
}

bridge_tool_path() {
  local override_var="$1"
  local default_name="$2"
  local override_value="${!override_var:-}"

  if [[ -n "${override_value}" ]]; then
    printf '%s\n' "${override_value}"
    return
  fi

  if command -v "${default_name}" >/dev/null 2>&1; then
    command -v "${default_name}"
    return
  fi

  printf '%s\n' "${default_name}"
}

bridge_sshd_bin() {
  local override="${SLEEPY_BRIDGE_SSHD_BIN:-}"

  if [[ -n "${override}" ]]; then
    printf '%s\n' "${override}"
    return
  fi

  if [[ -x /usr/sbin/sshd ]]; then
    printf '/usr/sbin/sshd\n'
    return
  fi

  if command -v sshd >/dev/null 2>&1; then
    command -v sshd
    return
  fi

  return 1
}

bridge_ssh_bin() {
  bridge_tool_path SLEEPY_BRIDGE_SSH_BIN ssh
}

bridge_launchctl_bin() {
  bridge_tool_path SLEEPY_BRIDGE_LAUNCHCTL_BIN launchctl
}

bridge_exec_in_user_bootstrap() {
  if [[ "$(bridge_os_name)" != "Darwin" ]]; then
    "$@"
    return
  fi

  local launchctl_bin
  launchctl_bin="$(bridge_launchctl_bin)"

  if [[ -z "${launchctl_bin}" ]] || ! command -v "${launchctl_bin}" >/dev/null 2>&1; then
    "$@"
    return
  fi

  "${launchctl_bin}" asuser "$(id -u)" /usr/bin/env \
    HOME="${HOME}" \
    PATH="${PATH}" \
    TMPDIR="${TMPDIR}" \
    "$@"
}

bridge_session_probe_host() {
  local ssh_bin="$1"
  local port="$2"
  local user_name="$3"
  local target_host="$4"
  local probe_output probe_exit

  set +e
  probe_output="$(
    "${ssh_bin}" \
      -p "${port}" \
      "${BRIDGE_SSH_COMMON_ARGS[@]}" \
      -o ConnectTimeout=2 \
      "${user_name}@${target_host}" \
      2>/dev/null
  )"
  probe_exit=$?
  set -e

  if [[ "${probe_output}" == *'"error":{"code":"invalid_command"'* ]]; then
    return 0
  fi

  return "${probe_exit}"
}

bridge_session_probe() {
  local metadata_path="$1"
  local connection_host listen_address port user_name client_key_path known_hosts_path ssh_bin probe_exit

  bridge_validate_session_transport_metadata "${metadata_path}" || return 1
  connection_host="$(bridge_session_connection_host "${metadata_path}")"
  listen_address="$(bridge_session_listen_address "${metadata_path}")"
  port="$(bridge_session_transport_metadata_port "${metadata_path}")"
  user_name="$(bridge_session_transport_metadata_user "${metadata_path}")"
  client_key_path="$(bridge_client_key_path)"
  known_hosts_path="$(bridge_known_hosts_path)"
  ssh_bin="$(bridge_ssh_bin)" || return 1

  bridge_populate_ssh_common_args "${client_key_path}" "${known_hosts_path}"

  bridge_session_probe_host "${ssh_bin}" "${port}" "${user_name}" "${connection_host}"
  probe_exit=$?
  if [[ "${probe_exit}" -eq 0 ]]; then
    return 0
  fi

  if [[ -n "${listen_address}" && "${listen_address}" != "${connection_host}" ]]; then
    bridge_session_probe_host "${ssh_bin}" "${port}" "${user_name}" "${listen_address}"
    return $?
  fi

  return "${probe_exit}"
}

bridge_pick_port() {
  local port="${SLEEPY_BRIDGE_PORT:-}"

  if [[ -n "${port}" ]]; then
    bridge_is_integer "${port}" || return 1
    (( port >= 1024 && port <= 65535 )) || return 1
    printf '%s\n' "${port}"
    return
  fi

  printf '%s\n' "$(( (RANDOM % 10000) + 22000 ))"
}

bridge_auto_discover_listen_address() {
  local candidate address
  local first_address=""
  local address_count=0

  if [[ -n "${SLEEPY_BRIDGE_AUTO_LISTEN_ADDRESS:-}" ]]; then
    if ! bridge_validate_ipv4 "${SLEEPY_BRIDGE_AUTO_LISTEN_ADDRESS}"; then
      return 1
    fi
    printf '%s\n' "${SLEEPY_BRIDGE_AUTO_LISTEN_ADDRESS}"
    return
  fi

  for candidate in bridge100 docker0; do
    address="$(bridge_resolve_ipv4_for_interface "${candidate}" 2>/dev/null || true)"
    if [[ -n "${address}" ]] && bridge_validate_ipv4 "${address}"; then
      if [[ "${address}" == "${first_address}" ]]; then
        continue
      fi

      if [[ -z "${first_address}" ]]; then
        first_address="${address}"
      fi
      address_count="$((address_count + 1))"
    fi
  done

  if [[ "${address_count}" -eq 1 ]]; then
    printf '%s\n' "${first_address}"
    return
  fi

  if [[ "$(bridge_os_name)" == "Darwin" ]]; then
    printf '127.0.0.1\n'
    return
  fi

  return 1
}

bridge_render_template() {
  local template_path="$1"
  local output_path="$2"
  local content key value

  content="$(<"${template_path}")"
  shift 2

  while [[ "$#" -gt 1 ]]; do
    key="$1"
    value="$2"
    content="${content//__${key}__/${value}}"
    shift 2
  done

  printf '%s' "${content}" > "${output_path}"
}

bridge_write_session_metadata() {
  local metadata_path="$1"
  local listen_address="$2"
  local connection_host="$3"
  local port="$4"
  local started_at="$5"
  local pid_started_at="$6"

  cat > "${metadata_path}" <<EOF
{
  "listen_address": $(bridge_json_string "${listen_address}"),
  "connection_host": $(bridge_json_string "${connection_host}"),
  "port": ${port},
  "user": $(bridge_json_string "$(bridge_current_user)"),
  "pid_file": $(bridge_json_string "$(bridge_repo_relative_path "$(bridge_session_pid_path)")"),
  "pid_started_at": $(bridge_json_string "${pid_started_at}"),
  "client_key_path": $(bridge_json_string "$(bridge_repo_relative_path "$(bridge_client_key_path)")"),
  "known_hosts_path": $(bridge_json_string "$(bridge_repo_relative_path "$(bridge_known_hosts_path)")"),
  "authorized_keys_path": $(bridge_json_string "$(bridge_repo_relative_path "$(bridge_authorized_keys_path)")"),
  "sshd_config_path": $(bridge_json_string "$(bridge_repo_relative_path "$(bridge_sshd_config_path)")"),
  "sshd_log_path": $(bridge_json_string "$(bridge_repo_relative_path "$(bridge_sshd_log_path)")"),
  "session_dir": $(bridge_json_string "$(bridge_repo_relative_path "$(bridge_session_dir)")"),
  "started_at": $(bridge_json_string "${started_at}")
}
EOF
}

bridge_cleanup_session_dir() {
  rm -rf "$(bridge_session_dir)"
}

bridge_terminate_pid_if_live() {
  bridge_stop_pid_if_matches "${1-}" "${2:-}" >/dev/null 2>&1 || true
}

bridge_write_artifacts_json() {
  local artifacts_file="${SLEEPY_BRIDGE_ARTIFACTS_FILE:-}"

  if [[ -z "${artifacts_file}" ]]; then
    printf 'missing SLEEPY_BRIDGE_ARTIFACTS_FILE\n' >&2
    exit 1
  fi

  printf '%s\n' "${1}" > "${artifacts_file}"
}

bridge_emit_json_result() {
  local ok="$1"
  local command_name="$2"
  local exit_code="$3"
  local started_at="$4"
  local finished_at="$5"
  local duration_ms="$6"
  local log_path="$7"
  local artifacts_json="${8:-}"
  local error_code="${9:-}"
  local error_message="${10:-}"

  printf '{'
  printf '"ok":%s,' "${ok}"
  printf '"command":%s,' "$(bridge_json_string "${command_name}")"
  printf '"exit_code":%s,' "${exit_code}"
  printf '"started_at":%s,' "$(bridge_json_string "${started_at}")"
  printf '"finished_at":%s,' "$(bridge_json_string "${finished_at}")"
  printf '"duration_ms":%s,' "${duration_ms}"
  printf '"repo_root":%s,' "$(bridge_json_string ".")"
  printf '"log_path":%s' "$(bridge_json_string "$(bridge_repo_relative_path "${log_path}")")"

  if [[ -n "${artifacts_json}" ]]; then
    printf ',"artifacts":%s' "${artifacts_json}"
  fi

  if [[ -n "${error_code}" ]]; then
    printf ',"error":{"code":%s,"message":%s}' \
      "$(bridge_json_string "${error_code}")" \
      "$(bridge_json_string "${error_message}")"
  fi

  printf '}\n'
}

bridge_emit_simple_error() {
  local command_name="$1"
  local exit_code="$2"
  local error_code="$3"
  local error_message="$4"

  local now
  now="$(bridge_now_utc)"
  bridge_emit_json_result false "${command_name}" "${exit_code}" "${now}" "${now}" 0 "" "" "${error_code}" "${error_message}"
}
