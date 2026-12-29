# umber-vm

Run [Umber](https://github.com/thisismydesign/umber), a small Supabase-compatible backend, on your own Linux machine. Each project gets its own virtual machine with Umber and PostgreSQL.

- **Isolated.** Each VM can reach the internet. It can't connect to the host or other VMs.
- **Simple.** One command creates a VM. Another deploys your app.
- **Small.** An idle VM uses about half a gigabyte of memory and 1 GB of disk.
- **No open ports on the host.** You publish the API through Tailscale or Cloudflare.

## 1. Create a VM

Run these commands on the Linux machine that will host your projects. The examples use a project called `notes` with a frontend at `https://notes.example.com`.

```sh
git clone https://github.com/thisismydesign/umber-vm
cd umber-vm
```

Choose one of the two options below. If your app has TypeScript Edge Functions, add `--deno` before `notes` in either command. The script checks the machine first and tells you if anything is missing.

### Cloudflare

Add your domain to Cloudflare and choose an address for the API. You can use Cloudflare without Tailscale.

```sh
UMBER_PUBLIC_URL=https://api.example.com host/create-vm.sh notes https://notes.example.com
```

### Tailscale

You can use Tailscale without a domain. Install Tailscale on the host and log in.

Before creating your first VM, replace the default rule in your [access policy](https://login.tailscale.com/admin/acls) that lets every device reach every other device. The policy below lets you and your CI reach the VMs while keeping the VMs isolated.

<details>
<summary>Show the policy for a new Tailscale network</summary>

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

</details>

```sh
host/create-vm.sh notes https://notes.example.com
```

Open the link the script prints to approve the VM.

## 2. Deploy

Download Umber into a new `release` folder.

```sh
mkdir release
curl -fsSL https://github.com/thisismydesign/umber/releases/latest/download/umber-x86_64-linux.tar.gz | tar xz -C release
```

Add the parts your app uses. These examples assume your app is in `../notes`.

| If your app has | Add to the release |
| --- | --- |
| Database migrations | `cp -r ../notes/supabase/migrations release/` |
| [TypeScript Edge Functions](#typescript-edge-functions) | `cp -r ../notes/supabase/functions ../notes/supabase/config.toml release/` |
| [Rust Edge Functions](https://github.com/thisismydesign/umber/blob/main/docs/functions-in-rust.md) | Copy your compiled server to `release/server`. |

Deploy the folder to the VM.

```sh
host/deploy.sh notes release
```

To update Umber or your app, deploy a fresh release the same way. If the new version fails to start, the previous version takes over. Database migrations that already ran stay in effect.

## 3. Publish the API

### Cloudflare Tunnel

[Create a tunnel](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/get-started/create-remote-tunnel/) in Cloudflare and choose Debian. Open a shell in the VM.

```sh
sudo incus exec notes -- bash
```

Run the installation commands Cloudflare gives you, then type `exit` to return to the host. In Cloudflare, publish `api.example.com` on the tunnel with `http://localhost:8000` as the service.

### Tailscale Funnel

Run this on the host. It prints the API address.

```sh
sudo incus exec notes -- /opt/umber-vm/expose.sh
```

## 4. Connect your frontend

Give your Supabase client the API address and the publishable key printed by this command.

```sh
sudo incus exec notes -- grep UMBER_PUBLISHABLE_KEYS /etc/umber/env
```

## Backups

You can [set up automatic backups to Cloudflare R2](docs/backups.md#back-up-the-database). The VM saves an encrypted copy of the database each night. You choose how many copies to keep or how long to keep them.

To include uploaded files, settings and keys, [export the whole VM](docs/backups.md#export-the-vm). Before a change you might want to undo, [take a snapshot](docs/backups.md#take-a-snapshot) on the same machine.

## Useful commands

Run these on the host.

| To | Run |
| --- | --- |
| Open a shell in the VM | `sudo incus exec notes -- bash` |
| Query the database | `sudo incus exec notes -- runuser -u postgres -- psql` |
| Follow Umber's logs | `sudo incus exec notes -- journalctl -fu umber` |
| Follow PostgreSQL's logs | `sudo incus exec notes -- journalctl -ft postgres` |
| Update system packages | `sudo incus exec notes -- bash -c 'apt-get update && apt-get -y upgrade'` |
| Update Deno | `sudo incus exec notes -- sh -c 'deno upgrade && systemctl restart umber'` |

## Settings

Edit [Umber's settings](https://github.com/thisismydesign/umber/blob/main/docs/deploy.md#variables) in `/etc/umber/env` inside the VM. Then restart Umber from the host.

```sh
sudo incus exec notes -- systemctl restart umber
```

## TypeScript Edge Functions

The `--deno` option installs [Deno](https://deno.com) and relaxes some of Umber's process restrictions so Deno can run. If you created the VM without it, [give the VM at least 1 GiB of memory](#vm-size), install Deno and deploy again.

```sh
sudo incus exec notes -- /opt/umber-vm/deno.sh
```

Put secrets in `/etc/umber/functions.env` inside the VM, one `NAME=value` per line, and restart Umber. These values override those in `config.toml`. Umber ignores `.env` files in the release.

Use `supabase-js` to access the database from a function. Direct connections via `SUPABASE_DB_URL` won't work because PostgreSQL only accepts local socket connections.

## Deploy from CI

When you create the VM, the script saves a deploy key on the host at `~/.ssh/notes-ci`. Store the private key as a CI secret. The key only permits deployments.

Your CI runner needs SSH access to the VM. For example, it can join your Tailscale network with the tag `tag:ci`. Send the [release folder](#2-deploy) over SSH using the key file and address available to the runner.

```sh
tar -cf - -C release . | ssh -i "$KEY_FILE" -o StrictHostKeyChecking=accept-new "root@$VM_ADDRESS"
```

## VM size

The default is 2 CPU cores, 512 MiB of memory and 10 GiB of disk. The minimum memory is 512 MiB, or 1 GiB with `--deno`. Allow at least 1 GiB if your app resizes images.

You can choose the CPU, memory and disk size when you create the VM.

```sh
host/create-vm.sh notes https://notes.example.com 4 1GiB 20GiB
```

You can also resize an existing VM. The disk can grow but can't shrink. It only uses as much space on the host as the VM writes.

```sh
sudo incus config set notes limits.cpu=4 limits.memory=1GiB
sudo incus config device set notes root size=20GiB
sudo incus restart notes
```
