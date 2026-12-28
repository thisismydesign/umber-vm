#!/usr/bin/env bash
# Inside the VM: Deno, for functions in TypeScript. The next deploy may have some.
set -euo pipefail
ZIP=https://github.com/denoland/deno/releases/latest/download/deno-x86_64-unknown-linux-gnu.zip
if ! command -v deno >/dev/null; then
  curl -fsSL "$ZIP" | perl -MIO::Uncompress::Unzip=:all -e 'unzip "-" => "-" or die "$UnzipError\n"' > /usr/local/bin/deno
  chmod 755 /usr/local/bin/deno
fi
[ ! -e /opt/umber/current ] || mkdir -p /opt/umber/current/functions
[ -f /etc/umber/functions.env ] || install -m 640 -g umber /dev/null /etc/umber/functions.env
install -D -m 644 /opt/umber-vm/deno.conf /etc/systemd/system/umber.service.d/deno.conf
systemctl daemon-reload
deno --version
