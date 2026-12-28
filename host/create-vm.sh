#!/usr/bin/env bash
# Create an Umber VM on this host. Usage: host/create-vm.sh [--deno] <name> <frontend-url> [cpu] [memory] [disk]
# --deno is for functions in TypeScript. UMBER_PUBLIC_URL=https://... makes one for a tunnel other than Tailscale's.
set -euo pipefail
DENO=; LEAST=512MiB
[ "${1:-}" != --deno ] || { DENO=yes; LEAST=1GiB; shift; }
NAME=${1:?vm name, e.g. umber-notes}
SITE_URL=${2:?frontend url, e.g. https://notes.example.com}
CPU=${3:-2}; MEM=${4:-$LEAST}; DISK=${5:-10GiB}
HERE=$(cd "$(dirname "$0")/.." && pwd)

need() { "${@:2}" >/dev/null 2>&1 || LACKS+=("$1"); }
gnu_dd() { ! dd --version | grep uutils; }
# Older ones have no ACLs on a bridged network card.
new_incus() {
  if command -v incus; then
    sudo incus info </dev/null | grep network_bridge_acl_devices
  else
    sudo apt-get -qq update
    dpkg --compare-versions "$(apt-cache policy incus | awk '/Candidate/ {print $2}')" ge 6.0.4
  fi
}
LACKS=()
need "an x86-64 machine" [ "$(uname -m)" = x86_64 ]
need "KVM (/dev/kvm): turn on virtualization in the BIOS, or nested virtualization at the cloud provider" [ -e /dev/kvm ]
need "Incus 6.0.4 or newer: Debian 13, Ubuntu 25.10 and anything later have it" new_incus
need "ufw: sudo apt-get install ufw" [ -x /usr/sbin/ufw ]
need "jq: sudo apt-get install jq" command -v jq
need "GNU dd, or snapshots fail: sudo apt-get install gnu-coreutils && sudo ln -s /usr/bin/gnudd /usr/local/bin/dd" gnu_dd
[ -n "${UMBER_PUBLIC_URL:-}" ] || need "Tailscale, logged in: https://tailscale.com/download, then sudo tailscale up; or set UMBER_PUBLIC_URL to do without" tailscale status
if [ ${#LACKS[@]} -gt 0 ]; then
  echo "this machine needs:" >&2
  printf -- '- %s\n' "${LACKS[@]}" >&2
  exit 1
fi

if ! command -v incus >/dev/null; then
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
PUBLIC_URL=${UMBER_PUBLIC_URL:-https://$NAME.$(tailscale status --json | jq -r .MagicDNSSuffix)}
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
[ -z "$DENO" ] || $INCUS exec "$NAME" -- /opt/umber-vm/deno.sh
$INCUS restart "$NAME"   # setup.sh changed the kernel's command line
await_agent
# Tagged from the start: until it is, a VM counts as its owner's own device and reaches what they do.
# Not Tailscale SSH: it takes over port 22 and the tailnet's SSH policy, not authorized_keys, would decide who gets in.
if [ -z "${UMBER_PUBLIC_URL:-}" ]; then
  $INCUS exec "$NAME" -- tailscale up --hostname "$NAME" --advertise-tags tag:vm --timeout 10s 2>&1 | grep -E "https://|Success" || true
  echo "approve the login URL above, then run:"
  echo "  host/deploy.sh $NAME <release>"
  echo "  sudo incus exec $NAME -- /opt/umber-vm/expose.sh"
else
  echo "point the tunnel for $PUBLIC_URL to http://localhost:8000 in the VM, then run:"
  echo "  host/deploy.sh $NAME <release>"
fi
