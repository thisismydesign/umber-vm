#!/usr/bin/env bash
# Inside the VM: PostgreSQL, the Umber service without a release yet, SSH for CI, Tailscale.
# Usage: setup.sh <public-url> <site-url>
set -euo pipefail
PUBLIC_URL=$1; SITE_URL=$2
export DEBIAN_FRONTEND=noninteractive
cd /opt/umber-vm
chown -R root:root . && chmod 755 . ./*.sh && chmod 644 ./*.conf ./*.service

install -m 644 dpkg.conf /etc/dpkg/dpkg.cfg.d/umber
rm -rf /usr/share/{doc,man,info,locale}/*
apt-get -qq update
install -D -m 644 createcluster.conf /etc/postgresql-common/createcluster.d/umber.conf   # read when the package makes its cluster
apt-get -y -qq --no-install-recommends install ca-certificates curl openssh-server postgresql-17 >/dev/null
install -m 644 postgresql.conf /etc/postgresql/17/main/conf.d/umber.conf
systemctl restart postgresql@17-main

id umber >/dev/null 2>&1 || useradd --system --home-dir /var/lib/umber --shell /usr/sbin/nologin umber
install -d /opt/umber /etc/umber
[ -f /etc/umber/env ] || (umask 077 && cat > /etc/umber/env <<ENV
UMBER_PUBLIC_URL=$PUBLIC_URL
UMBER_SITE_URL=$SITE_URL
ENV
)
install -m 644 umber.service /etc/systemd/system/
systemctl daemon-reload
systemctl -q enable umber

# CI's key can deploy and nothing else.
printf 'PasswordAuthentication no\nPermitRootLogin forced-commands-only\n' > /etc/ssh/sshd_config.d/umber.conf
install -d -m 700 /root/.ssh
echo "restrict,command=\"/opt/umber-vm/deploy.sh\" $(cat ci.pub)" > /root/.ssh/authorized_keys
systemctl restart ssh

[[ $PUBLIC_URL != *.ts.net ]] || command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh >/dev/null

install -d /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=64M\n' > /etc/systemd/journald.conf.d/umber.conf
# The kernel sets 64 MiB aside for devices that cannot reach all memory; every device here can.
echo 'GRUB_CMDLINE_LINUX="swiotlb=2048,1"' > /etc/default/grub.d/60-umber.cfg
update-grub 2>/dev/null

apt-get clean && rm -rf /var/lib/apt/lists/*
sync && fstrim /   # gives the freed blocks back to the host, once the journal has let go of them
