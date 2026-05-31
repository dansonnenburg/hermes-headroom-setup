# hermes-headroom-setup

Repeatable setup for running [Headroom](https://github.com/NousResearch/headroom) in front of Hermes Agent provider calls.

This repository contains a single idempotent installer:

- installs `headroom` into an existing Hermes virtualenv when possible
- enables `headroom:` in `config.yaml`
- configures supported providers to route through the local proxy
- writes an executable watchdog script
- installs persistence using user systemd when available, otherwise `crontab @reboot`
- starts the proxy and verifies `/livez`

## Quick start

```bash
curl -fsSL https://raw.githubusercontent.com/dansonnenburg/hermes-headroom-setup/main/setup-hermes-headroom.sh | bash
```

Or clone and run locally:

```bash
git clone https://github.com/dansonnenburg/hermes-headroom-setup.git
cd hermes-headroom-setup
./setup-hermes-headroom.sh
```

## Environment variables

- `HERMES_HOME`: Hermes profile/home directory. Default: `/opt/data`, then `~/.hermes` if `/opt/data` is absent.
- `HERMES_REPO`: Hermes source/install directory. Default: `/opt/hermes`.
- `HEADROOM_HOST`: proxy bind host. Default: `127.0.0.1`.
- `HEADROOM_PORT`: proxy port. Default: `8787`.
- `HEADROOM_VERSION`: package spec/version. Default: latest `headroom`.
- `HEADROOM_PROVIDERS`: comma-separated provider ids. Default: `openai-codex,openai,anthropic,openrouter,xai,nous`.
- `INSTALL_PERSISTENCE`: `1` or `0`. Default: `1`.

Example:

```bash
HERMES_HOME=/opt/data HERMES_REPO=/opt/hermes HEADROOM_PORT=8787 ./setup-hermes-headroom.sh
```

## Verification

After setup:

```bash
curl -fsS http://127.0.0.1:8787/livez
curl -fsS http://127.0.0.1:8787/stats
```

Then run a real Hermes request and confirm `api_requests` increases in `/stats`.

## Notes

Hermes must already include runtime-provider Headroom support. The installer configures Headroom and persistence; it does not patch Hermes source code.
