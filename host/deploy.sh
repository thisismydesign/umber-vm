#!/usr/bin/env bash
# Release a directory into the VM. Usage: host/deploy.sh <vm> <release>; vm/deploy.sh says what a release holds.
set -euo pipefail
NAME=${1:?vm name}; RELEASE=${2:?release directory}
tar -cf - -C "$RELEASE" . | sudo incus exec "$NAME" -- /opt/ferrumbase-vm/deploy.sh
