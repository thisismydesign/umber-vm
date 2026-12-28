# umber-vm

Self-hosted [Umber](https://github.com/thisismydesign/umber), a small Supabase-compatible backend, one VM per project, on a VPS. What [supabase-vm](https://github.com/thisismydesign/supabase-vm) is for Supabase, at a fraction of the footprint. The VM is the boundary, both ways: who breaks into one has that project and not the host or the next VM, and accidents on the host (tool installs, Docker restarts) do not reach it. It does not hold against the host's root, `docker` or `incus-admin` users: they own every VM.

- **VM** — incus on the host, Debian 13 image, fixed CPU, memory and disk, autostart.
- **Umber** — one binary and Debian's PostgreSQL 17 as systemd services. No Docker. PostgreSQL has no network and no passwords: it takes the service and the superuser over its socket, by system user.
- **Access** — a proxy inside the VM forwards to the API on localhost. No port is opened on the host. Two options:

| Access     | Tailscale (no domain needed)                                | Own domain                                     |
| ---------- | ----------------------------------------------------------- | ---------------------------------------------- |
| Public API | Funnel at `https://<vm>.<tailnet>.ts.net`                   | Cloudflare Tunnel at `https://<host>.<domain>` |
| Deploy     | Tailscale GitHub Action joins CI to the tailnet; SSH 22     | SSH as a TCP service behind Access             |
| Shell      | `sudo incus exec <vm> -- bash` on the host                  | The same                                       |
| Depends on | Tailscale relays and account                                | Cloudflare and the domain                      |

- **Network** — the VM reaches the internet and the host's DNS, not the host, its containers, its tailnet or other VMs; only the host connects in. `create-vm.sh` keeps this in the Incus ACL `umber`, and each run updates it for every VM that has it. Nor can the VM take another's IPv4 address; IPv6 ones it can. The VM is also a device on the tailnet, where [the tailnet policy](#tailnet-policy) decides instead.

Tailscale is what the scripts set up today. Swap to the domain once it exists: install cloudflared in the VM, route the hostname to `localhost:8000`, set `UMBER_PUBLIC_URL` in `/etc/umber/env` and restart `umber`.

## Host, once

The host is x86-64, tried on Ubuntu 26.04. It MUST have:

- An `incus` package of 6.0.4 or newer, as Debian 13 has. Ubuntu 24.04's cannot keep a VM off the host's network.
- KVM. Many VPSes do not offer it; `ls /dev/kvm` tells.
- `sudo`, `ufw` and `jq`.
- [Tailscale](https://tailscale.com/download), logged in.

```sh
git clone https://github.com/thisismydesign/umber-vm && cd umber-vm
```

`host/create-vm.sh` installs incus and the firewall rules on first use, the same as supabase-vm's; both kinds of VM run side by side.

Incus MUST find GNU `dd` first, or snapshots fail with `dd: IO error: Invalid input`. Ubuntu 25.10 and later default to uutils' `dd`, which cannot copy a VM's disk (seen with 0.10.0 on 26.04). When `dd --version` says `uutils`:

```sh
sudo apt-get install gnu-coreutils
sudo ln -s /usr/bin/gnudd /usr/local/bin/dd   # no restart needed
```

The host MUST have no public ports, and where it runs Docker, its ufw MUST drop new connections from the public interface in `DOCKER-USER`. `/etc/ufw/after.rules` MUST declare `DOCKER-USER` once; `create-vm.sh` declares it only when no earlier block does. Check with `sudo iptables -L DOCKER-USER -n`.

### Tailnet policy

A tailnet's first policy lets every device reach every other on every port, so a VM that is broken into reaches the host's SSH that way. The policy MUST NOT let a VM open connections. In the [admin console](https://login.tailscale.com/admin/acls), for a tailnet with nothing else in it:

```json
{
  "tagOwners": { "tag:ci": ["autogroup:admin"], "tag:vm": ["autogroup:admin"] },
  "grants": [
    { "src": ["autogroup:member"], "dst": ["*"], "ip": ["*"] },
    { "src": ["tag:ci"], "dst": ["tag:vm"], "ip": ["tcp:22"] }
  ],
  "nodeAttrs": [{ "target": ["tag:vm"], "attr": ["funnel"] }]
}
```

The policy MUST be there before the first VM: `create-vm.sh` logs each in as `tag:vm`, which an admin approves, and Tailscale refuses a tag it does not know. A VM without the tag counts as its owner's own device. From a VM, `timeout 5 bash -c '</dev/tcp/<host's tailnet IP>/22'` MUST fail.

## Per project

```sh
host/create-vm.sh umber-<project> https://<frontend-url>   # about a minute
# approve the printed Tailscale login URL, then:
host/deploy.sh umber-<project> release/                    # what runs in it, see below
sudo incus exec umber-<project> -- /opt/umber-vm/expose.sh
```

The first deploy makes the keys. They live in `/etc/umber/env` inside the VM, with any other [variable](https://github.com/thisismydesign/umber/blob/main/docs/deploy.md#variables) worth setting; restart `umber` after a change. Keep a copy, which is gitignored:

```sh
sudo incus file pull umber-<project>/etc/umber/env - > .env.umber-<project>
```

## Deploying a project to it

A release is a directory:

| | |
| --- | --- |
| `umber` | The binary: prepares the database, and serves unless there is a `server` |
| `server` | Optional. The application's own binary, built on the library, when it has functions |
| `migrations/` | Optional. The application's, usually `supabase/migrations` |

```sh
gh run download -R thisismydesign/umber -n umber-x86_64-linux -D release
cp -r supabase/migrations release/
```

It MUST NOT hold links. Binaries MUST be built against glibc 2.41 or older; any GitHub Ubuntu runner up to 24.04 does.

A deploy applies the new migrations, switches to the release and checks that it answers. If a migration fails, nothing is switched; if the server does not answer, the previous release is put back. Migrations that ran stay.

From GitHub Actions, after joining the tailnet with `tailscale/github-action` (OAuth client tagged `tag:ci`):

```sh
tar -cf - -C release . | ssh -i <key> -o StrictHostKeyChecking=accept-new root@<vm>.<tailnet>.ts.net
```

`create-vm.sh` generates the SSH key on the host as `~/.ssh/<vm>-ci`; its private half is a repo secret. It can deploy and nothing else: no shell, no tunnel. Tailscale SSH is off in the VM, so OpenSSH and `authorized_keys` decide, not the SSH policy.

The frontend gets `https://<vm>.<tailnet>.ts.net` as its URL and `UMBER_PUBLISHABLE_KEYS` as its key.

## Coming from supabase-vm

- One command replaces `supabase db push`, copying functions and restarting them. PostgreSQL is not on the tailnet, so there is no `SUPABASE_DB_URL`, and `tag:ci` needs no 5432.
- Edge Functions become handlers in the project's `server`. Umber can also run them on Deno, which this VM does not have. They are [written in Rust](https://github.com/thisismydesign/umber/blob/main/docs/functions-in-rust.md).
- Umber's own dashboard replaces Studio: `UMBER_STUDIO=true` in `/etc/umber/env` serves it at `/studio/`, on the public address too, behind a secret key.
- Clients cannot watch tables (`postgres_changes`); that needs `wal_level = logical`. Broadcast and presence work.
- Moving users, rows and files is [Umber's to describe](https://github.com/thisismydesign/umber/blob/main/docs/deploy.md#moving-from-supabase). Put Supabase's JWT secret and API keys in `/etc/umber/env` before the first deploy, and no new ones are made.

## Footprint

Defaults: 2 vCPU, 512 MiB, 10 GiB, settable per VM on `create-vm.sh`. The same application's backend on both, 2026-12-25; the Supabase VM has 4 vCPU, 3 GiB and has been in use for weeks, the Umber one was new and not logged in to Tailscale:

| Idle                        | supabase-vm | umber-vm      |
| --------------------------- | ----------- | ------------- |
| CPU, of one core            | 21%         | 1%            |
| Memory used in the VM       | 2.2 GiB     | 0.17 GiB      |
| Memory the host gives up    | 2.7 GiB     | 0.43–0.54 GiB |
| Disk on the host            | 13 GiB      | 1.0 GiB       |

Under load, 16 to 64 connections reading, writing, signing in and fetching images, 190 MiB of the 512 stayed available. On those 2 vCPU it answered 5,100 one-row reads, 1,800 inserts or 44 sign-ins a second.

- 512 MiB is the least: with 384, installing packages and Umber's compatibility suite run out of memory. A project whose images are transformed SHOULD have more; Umber [asks for](https://github.com/thisismydesign/umber/blob/main/docs/deploy.md#what-it-needs) 1 GiB beside PostgreSQL.
- Memory is a hard cap: the guest drops cache, then kills a process, and the host is never affected. What the guest frees goes back to the host. Change it with `sudo incus config set <vm> limits.memory=1GiB`.
- The disk is sparse, so the limit is a cap, not a cost. It can grow later and not shrink. Pictures and other files count towards it; blocks they free return to the host weekly.

## Operate

Nothing upgrades itself.

| Task      | Command                                                                                             |
| --------- | --------------------------------------------------------------------------------------------------- |
| Shell     | `sudo incus exec <vm> -- bash` on the host                                                          |
| Database  | `sudo incus exec <vm> -- runuser -u postgres psql`                                                  |
| Logs      | `sudo incus exec <vm> -- journalctl -fu umber`; `-t postgres` for the database                      |
| Snapshot  | `sudo incus snapshot create <vm> before-<change>`; holds the database, files and keys               |
| Roll back | `sudo incus snapshot restore <vm> before-<change>`, or deploy the older release to keep the data    |
| Clean up  | `sudo incus snapshot delete <vm> before-<change>`                                                   |
| Upgrade   | Umber: deploy. The rest: `sudo incus exec <vm> -- bash -c 'apt-get update && apt-get -y upgrade'`   |

A snapshot pauses the VM for a few seconds and takes as much disk as the VM uses. It lives on the same disk as the VM, so it is not a backup. An export is a file that can leave the host. Made from a copy, it takes no more than the snapshot's pause, and the VM's disk use once more until the copy is gone. It has the keys in it, so only root may read it:

```sh
sudo incus snapshot create <vm> export
sudo incus copy <vm>/export <vm>-export
sudo incus snapshot delete <vm> export
sudo sh -c 'umask 077; incus export <vm>-export /var/backups/<vm>.tar.gz --instance-only'
sudo incus delete <vm>-export
```

`sudo incus import /var/backups/<vm>.tar.gz <vm>` brings it back, once no VM has that name.
