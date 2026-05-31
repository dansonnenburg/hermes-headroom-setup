#!/usr/bin/env bash
set -Eeuo pipefail

log() { printf '[headroom-setup] %s\n' "$*"; }
warn() { printf '[headroom-setup] WARNING: %s\n' "$*" >&2; }
die() { printf '[headroom-setup] ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"; }

need python3
need curl

if [[ -z "${HERMES_HOME:-}" ]]; then
  if [[ -d /opt/data ]]; then
    HERMES_HOME=/opt/data
  else
    HERMES_HOME="$HOME/.hermes"
  fi
fi
HERMES_REPO="${HERMES_REPO:-/opt/hermes}"
HEADROOM_HOST="${HEADROOM_HOST:-127.0.0.1}"
HEADROOM_PORT="${HEADROOM_PORT:-8787}"
HEADROOM_VERSION="${HEADROOM_VERSION:-headroom}"
HEADROOM_PROVIDERS="${HEADROOM_PROVIDERS:-openai-codex,openai,anthropic,openrouter,xai,nous}"
INSTALL_PERSISTENCE="${INSTALL_PERSISTENCE:-1}"
PROXY_URL="http://${HEADROOM_HOST}:${HEADROOM_PORT}"
CONFIG_FILE="${HERMES_HOME}/config.yaml"
SCRIPT_DIR="${HERMES_HOME}/scripts"
WATCHDOG="${SCRIPT_DIR}/headroom_proxy_watchdog.sh"
LOG_DIR="${HERMES_HOME}/logs"
LOG_FILE="${LOG_DIR}/headroom-proxy.log"
PID_FILE="${HERMES_HOME}/headroom-proxy.pid"

mkdir -p "$HERMES_HOME" "$SCRIPT_DIR" "$LOG_DIR"

resolve_headroom_bin() {
  if [[ -x "${HERMES_REPO}/.venv/bin/headroom" ]]; then
    printf '%s\n' "${HERMES_REPO}/.venv/bin/headroom"
  elif command -v headroom >/dev/null 2>&1; then
    command -v headroom
  elif [[ -x "${HERMES_HOME}/.venv/bin/headroom" ]]; then
    printf '%s\n' "${HERMES_HOME}/.venv/bin/headroom"
  else
    return 1
  fi
}

install_headroom() {
  if resolve_headroom_bin >/dev/null 2>&1; then
    log "headroom already installed at $(resolve_headroom_bin)"
    return
  fi

  if [[ -x "${HERMES_REPO}/.venv/bin/python" ]]; then
    log "installing ${HEADROOM_VERSION} into ${HERMES_REPO}/.venv"
    "${HERMES_REPO}/.venv/bin/python" -m pip install -U "$HEADROOM_VERSION"
  else
    log "creating standalone venv at ${HERMES_HOME}/.venv and installing ${HEADROOM_VERSION}"
    python3 -m venv "${HERMES_HOME}/.venv"
    "${HERMES_HOME}/.venv/bin/python" -m pip install -U pip
    "${HERMES_HOME}/.venv/bin/python" -m pip install -U "$HEADROOM_VERSION"
  fi

  resolve_headroom_bin >/dev/null 2>&1 || die "headroom install finished but binary was not found"
}

write_config() {
  log "updating ${CONFIG_FILE}"
  CONFIG_FILE="$CONFIG_FILE" PROXY_URL="$PROXY_URL" HEADROOM_PROVIDERS="$HEADROOM_PROVIDERS" python3 - <<'PY'
from pathlib import Path
import os

path = Path(os.environ['CONFIG_FILE'])
proxy_url = os.environ['PROXY_URL']
providers = [p.strip() for p in os.environ['HEADROOM_PROVIDERS'].split(',') if p.strip()]
text = path.read_text() if path.exists() else ''
lines = text.splitlines()

# Remove existing top-level headroom block if present.
out = []
i = 0
while i < len(lines):
    line = lines[i]
    if line == 'headroom:' or line.startswith('headroom:') and not line.startswith((' ', '\t')):
        i += 1
        while i < len(lines) and (lines[i].startswith(' ') or lines[i].startswith('\t') or lines[i] == ''):
            i += 1
        continue
    out.append(line)
    i += 1

block = ['headroom:', '  enabled: true', f'  proxy_url: {proxy_url}', '  provider_ids:']
block.extend(f'  - {provider}' for provider in providers)

# Place headroom immediately after model block if present, otherwise at top.
insert_at = 0
if out and out[0].startswith('model:'):
    insert_at = 1
    while insert_at < len(out) and (out[insert_at].startswith(' ') or out[insert_at] == ''):
        insert_at += 1
new_lines = out[:insert_at] + block + out[insert_at:]
path.write_text('\n'.join(new_lines).rstrip() + '\n')
PY
}

write_watchdog() {
  local headroom_bin
  headroom_bin="$(resolve_headroom_bin)"
  log "writing ${WATCHDOG}"
  cat > "$WATCHDOG" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
HEADROOM_BIN="${headroom_bin}"
HEADROOM_HOST="${HEADROOM_HOST}"
HEADROOM_PORT="${HEADROOM_PORT}"
HERMES_HOME="${HERMES_HOME}"
LOG_FILE="${LOG_FILE}"
PID_FILE="${PID_FILE}"
mkdir -p "\$(dirname "\$LOG_FILE")"
if curl -fsS "http://\${HEADROOM_HOST}:\${HEADROOM_PORT}/livez" >/dev/null 2>&1; then
  exit 0
fi
if [[ -f "\$PID_FILE" ]] && kill -0 "\$(cat "\$PID_FILE")" 2>/dev/null; then
  # Process exists but health check failed; leave it alone and report failure.
  exit 1
fi
nohup "\$HEADROOM_BIN" proxy --host "\$HEADROOM_HOST" --port "\$HEADROOM_PORT" --no-telemetry >>"\$LOG_FILE" 2>&1 &
echo "\$!" > "\$PID_FILE"
sleep 2
curl -fsS "http://\${HEADROOM_HOST}:\${HEADROOM_PORT}/livez" >/dev/null
EOF
  chmod 0755 "$WATCHDOG"
}

install_systemd_user() {
  command -v systemctl >/dev/null 2>&1 || return 1
  systemctl --user status >/dev/null 2>&1 || return 1
  local unit_dir unit
  unit_dir="${HOME}/.config/systemd/user"
  unit="${unit_dir}/headroom-proxy.service"
  mkdir -p "$unit_dir"
  cat > "$unit" <<EOF
[Unit]
Description=Headroom proxy for Hermes Agent
After=network-online.target

[Service]
Type=simple
ExecStart=$(resolve_headroom_bin) proxy --host ${HEADROOM_HOST} --port ${HEADROOM_PORT} --no-telemetry
Restart=always
RestartSec=5
WorkingDirectory=${HERMES_HOME}
Environment=HERMES_HOME=${HERMES_HOME}

[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload
  systemctl --user enable --now headroom-proxy.service
  log "installed user systemd service headroom-proxy.service"
  return 0
}

install_crontab() {
  command -v crontab >/dev/null 2>&1 || return 1
  local tmp marker line
  marker="# Hermes Headroom proxy watchdog"
  line="@reboot ${WATCHDOG} >/dev/null 2>&1 # Hermes Headroom proxy watchdog"
  tmp="$(mktemp)"
  crontab -l 2>/dev/null | grep -vF "$marker" > "$tmp" || true
  printf '%s\n' "$line" >> "$tmp"
  crontab "$tmp"
  rm -f "$tmp"
  log "installed crontab @reboot watchdog"
  return 0
}

install_persistence() {
  [[ "$INSTALL_PERSISTENCE" == "1" ]] || { log "persistence disabled by INSTALL_PERSISTENCE=0"; return; }
  if install_systemd_user; then
    return
  fi
  if install_crontab; then
    return
  fi
  warn "could not install systemd user service or crontab; watchdog remains at ${WATCHDOG}"
}

install_headroom
write_config
write_watchdog
install_persistence

log "starting/verifying proxy"
"$WATCHDOG" || die "watchdog could not start healthy proxy; check ${LOG_FILE}"
log "healthy: $(curl -fsS "${PROXY_URL}/livez")"
log "done. Run a Hermes model request, then check: curl -fsS ${PROXY_URL}/stats"
