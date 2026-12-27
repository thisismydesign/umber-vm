#!/usr/bin/env bash
# Inside the VM, after the Tailscale login is approved: public API via Funnel.
set -euo pipefail
tailscale funnel --bg 8000 2>&1 | grep -E "https://|Funnel" || true
tailscale serve status
