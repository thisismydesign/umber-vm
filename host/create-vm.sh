#!/usr/bin/env bash
# Create an Umber VM on this host. Usage: host/create-vm.sh <name> <frontend-url> [cpu] [memory] [disk]
set -euo pipefail
NAME=${1:?vm name, e.g. umber-notes}
SITE_URL=${2:?frontend url, e.g. https://notes.example.com}
CPU=${3:-2}; MEM=${4:-512MiB}; DISK=${5:-10GiB}
HERE=$(cd "$(dirname "$0")/.." && pwd)

if ! command -v incus >/dev/null; then
  sudo apt-get -qq update
  sudo apt-get install -y -qq incus
  sudo incus admin init --auto
  sudo usermod -aG incus-admin "$USER"
  # ufw: let the VM bridge forward; Docker's FORWARD policy would otherwise drop it.
  sudo ufw allow in on incusbr0 >/dev/null
  sudo ufw route allow in on incusbr0 >/dev/null
  sudo ufw route allow out on incusbr0 >/dev/null
  # Each declaration empties DOCKER-USER: declare it only when no earlier block does.
  sudo grep -q '^:DOCKER-USER ' /etc/ufw/after.rules && DECLARE= || DECLARE=':DOCKER-USER - [0:0]'
  sudo tee -a /etc/ufw/after.rules >/dev/null <<RULES

# BEGIN incus: VM bridge traffic bypasses Docker's FORWARD drop
*filter
$DECLARE
-I DOCKER-USER -i incusbr0 -j ACCEPT
-I DOCKER-USER -o incusbr0 -j ACCEPT
COMMIT
# END incus
RULES
  sudo ufw reload >/dev/null
fi

INCUS="sudo incus"
PUBLIC_URL="https://$NAME.$(tailscale status --json | jq -r .MagicDNSSuffix)"
await_agent() { until $INCUS exec "$NAME" -- true 2>/dev/null; do sleep 1; done; }

# On the VM's own network card, so it holds before ufw, Docker's rules and Tailscale's, and for VMs on the same bridge.
# The host's addresses are listed because its public one is in no private range.
addresses() { ip -j address show "$@" | jq -r '[.[].addr_info[] | select(.scope == "global").local] | join(",")'; }
$INCUS network acl show umber </dev/null >/dev/null 2>&1 || $INCUS network acl create umber </dev/null
$INCUS network acl edit umber <<ACL
description: The internet and nothing nearer; only the host connects in
egress:
- action: reject
  state: enabled
  destination: $(addresses),10.0.0.0/8,100.64.0.0/10,169.254.0.0/16,172.16.0.0/12,192.168.0.0/16,fc00::/7,fe80::/10
- action: allow
  state: enabled
ingress:
- action: allow
  state: enabled
  source: $(addresses dev incusbr0)
config: {}
ACL

# QEMU sets 64 MiB aside for firmware that needs 16, and keeps what the guest has freed unless told otherwise.
QEMU="-global mch.extended-tseg-mbytes=16 -global virtio-balloon-pci.free-page-reporting=on"

# incus takes instance settings from stdin when it is not a terminal.
$INCUS launch images:debian/13 "$NAME" --vm \
  -c limits.cpu="$CPU" -c limits.memory="$MEM" -c boot.autostart=true -c raw.qemu="$QEMU" \
  -d root,size="$DISK" -d eth0,security.acls=umber -d eth0,security.mac_filtering=true -d eth0,security.ipv4_filtering=true </dev/null
echo "waiting for the VM agent"
await_agent
$INCUS file push -q -r "$HERE/vm" "$NAME/opt/"
$INCUS exec "$NAME" -- mv /opt/vm /opt/umber-vm
# CI deploys over SSH with this key; its private half becomes the project's repo secret.
[ -f ~/.ssh/"$NAME"-ci ] || ssh-keygen -q -t ed25519 -N "" -C "$NAME-ci" -f ~/.ssh/"$NAME"-ci
$INCUS file push -q ~/.ssh/"$NAME"-ci.pub "$NAME/opt/umber-vm/ci.pub"
$INCUS exec "$NAME" -- bash /opt/umber-vm/setup.sh "$PUBLIC_URL" "$SITE_URL"
$INCUS restart "$NAME"   # setup.sh changed the kernel's command line
await_agent
# Tagged from the start: until it is, a VM counts as its owner's own device and reaches what they do.
# Not Tailscale SSH: it takes over port 22 and the tailnet's SSH policy, not authorized_keys, would decide who gets in.
$INCUS exec "$NAME" -- tailscale up --hostname "$NAME" --advertise-tags tag:vm --timeout 10s 2>&1 | grep -E "https://|Success" || true
echo "approve the login URL above, then run:"
echo "  host/deploy.sh $NAME <release>"
echo "  sudo incus exec $NAME -- /opt/umber-vm/expose.sh"
