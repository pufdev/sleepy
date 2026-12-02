# Host Bridge

The host bridge lets the Debian devcontainer trigger a narrow set of macOS-host workflows from the shared repository workspace. It uses an ephemeral same-user OpenSSH daemon started by the current macOS user and a forced-command wrapper that only exposes the documented bridge verbs.

## Session Lifecycle

Start a session on the macOS host from the repository root:

```bash
scripts/host-bridge/start
```

Inspect the current session from either the host or the container:

```bash
scripts/host-bridge/status
```

Invoke the allowed host workflows from the devcontainer:

```bash
scripts/host-bridge/invoke generate
scripts/host-bridge/invoke build
scripts/host-bridge/invoke test
scripts/host-bridge/invoke run
scripts/host-bridge/invoke package
scripts/host-bridge/invoke logs --tail 200
```

Stop the session on the macOS host:

```bash
scripts/host-bridge/stop
```

`stop` is idempotent. `start` automatically cleans stale or partial session state from interrupted runs, repairs a recoverable active session when host-local state like `sshd.pid` is missing, and only fails with `cleanup_failed` when a live bridge cannot be safely bounded or cleaned up. `stop` also uses the same host-local recovery path before reporting success, so it does not claim success while leaving a recoverable bridge daemon running.

The session metadata also records the `sshd` process start timestamp. `status`, `invoke`, and `stop` use that fingerprint to avoid treating an unrelated reused pid as the active bridge process.

## Session State

All bridge state is ephemeral and repo-local under `.build/host-bridge/session`:

```text
.build/host-bridge/session/
  session.json
  sshd.pid
  sshd.log
  ssh_host_ed25519_key
  ssh_host_ed25519_key.pub
  client_ed25519
  client_ed25519.pub
  authorized_keys
  sshd_config
  known_hosts
  logs/
  tmp/
```

`session.json` is the contract between the bridge scripts. It records the selected listen address, the container-facing connection host, the port, the current macOS user, and the repo-relative paths to the session files. Later tickets should call the bridge scripts instead of reading or mutating session files directly.

## Address Selection

`start` supports exactly three address-selection modes:

```bash
scripts/host-bridge/start --listen-address <ipv4>
scripts/host-bridge/start --interface <name>
scripts/host-bridge/start
```

- `--listen-address` binds `sshd` to the provided IPv4 address only.
- `--interface` resolves one IPv4 address from that interface and binds to that address only.
- With no option, the bridge attempts Docker-specific auto-discovery by checking `bridge100` and `docker0`.

Auto-discovery succeeds only when it finds exactly one valid IPv4 address. On macOS, if Docker-specific discovery does not produce exactly one address, the current implementation falls back to `127.0.0.1` as the listen address and records `host.docker.internal` as the container-facing connection host. The bridge never broadens to `0.0.0.0` or all interfaces.

If address resolution fails outside that macOS loopback fallback, `start` exits with structured JSON and guidance to retry with `--listen-address` or `--interface`.

## Command Contract

The forced-command wrapper exposes only these verbs:

```text
generate
build
test
run
package
logs [--tail <positive-integer>]
```

The wrapper rejects empty, malformed, or unknown commands. It does not pass through arbitrary shell commands or arguments.

Each invocation returns machine-readable JSON. Success and failure payloads include:

- `ok`
- `command`
- `exit_code`
- `started_at`
- `finished_at`
- `duration_ms`
- `repo_root`
- `log_path`
- optional `artifacts`
- optional `error`

`repo_root` is always `"."` because the contract is repo-root relative. Bridge-managed paths such as `log_path`, `artifacts.app_path`, `session_dir`, and the metadata file references are emitted relative to the repository when they live inside the repo workspace.

`run` includes an `artifacts.app_path` entry for the built app bundle. On macOS it quits the previous instance of that bundle and confirms the rebuilt instance is running. `package` runs `scripts/release/package` with `.build/release/<commit>/` as its output directory and records the ZIP path and checksum in its log. `logs` reads only bridge-managed log files from `.build/host-bridge/session/logs` and excludes the current `logs` command response file.

## Security Boundary

This bridge is a same-user restricted-command transport, not an OS-level isolation boundary.

What it does:

- starts a session-local `sshd` as the current macOS user
- generates a fresh session host key and client key pair
- uses a session-local `authorized_keys` file that contains only the temporary client key
- forces all successful authentication through `scripts/host-bridge/wrapper/sleepy-bridge`
- disables PTY allocation and forwarding features in `sshd_config`
- sanitizes `PATH`, `TMPDIR`, and SSH-related environment variables inside the wrapper
- waits for the bridge `sshd` to exit during `stop`, escalating to `SIGKILL` before session cleanup if a normal termination does not complete

What it does not do:

- create a dedicated bridge user
- use `sudo`
- install persistent host services
- provide arbitrary command execution
- claim isolation from other processes owned by the same macOS user
