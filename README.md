# umber-vm

Run [Umber](https://github.com/thisismydesign/umber), a small Supabase-compatible backend, on your own Linux machine. Each project gets its own virtual machine.

- **Isolated:** projects can't reach each other or the host.
- **Small:** an idle VM takes about half a gigabyte of memory and 1 GB of disk.
- **Simple:** one command creates a VM, another deploys to it. Inside are Umber and PostgreSQL.
- **No open ports:** the API is published through Tailscale or Cloudflare.

## 1. Set up Tailscale or Cloudflare

Either one can publish your API. You only do this once.

**Tailscale:** install it on the machine and log in. Then add this to your [access policy](https://login.tailscale.com/admin/acls), in place of the default rule that lets every device reach every other. It keeps the VMs away from your other devices, lets you and your CI reach the VMs, and lets them publish an API.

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

**Cloudflare:** add your domain to Cloudflare.

## 2. Create a VM

```sh
git clone https://github.com/thisismydesign/umber-vm && cd umber-vm
host/create-vm.sh <project> https://<your-frontend>
```

If your app has Edge Functions in TypeScript, add `--deno` before the project's name. This installs [Deno](https://deno.com) in the VM, which runs them.

This first checks your machine. If anything is missing, it lists what to install and stops. At the end, it prints a Tailscale link. Open it to approve the VM.

For Cloudflare, also pass the address your API will have:

```sh
UMBER_PUBLIC_URL=https://<your-api> host/create-vm.sh <project> https://<your-frontend>
```

## 3. Deploy

Download Umber into a `release` folder, add your database migrations if you have any, and deploy the folder:

```sh
mkdir -p release
curl -L https://github.com/thisismydesign/umber/releases/latest/download/umber-x86_64-linux.tar.gz | tar xz -C release
cp -r <your-app>/supabase/migrations release/
host/deploy.sh <project> release
```

If your app has Edge Functions, add them too. An app can have both kinds:

- **In TypeScript:** `cp -r <your-app>/supabase/functions <your-app>/supabase/config.toml release/`. The VM needs [Deno](#functions-in-typescript).
- **In [Rust](https://github.com/thisismydesign/umber/blob/main/docs/functions-in-rust.md):** add the server you built as `release/server`.

Deploy the same way to update Umber or your app. If a deploy fails, the previous version keeps running, but migrations that already ran are not undone.

To deploy from CI, send the folder to the VM over SSH. `create-vm.sh` generates a key for this and saves it as `~/.ssh/<project>-ci`. Add it to your CI as a secret. The CI job also needs a connection to the VM, for example by joining your Tailscale network with the tag `tag:ci`.

```sh
tar -cf - -C release . | ssh -i <key-file> -o StrictHostKeyChecking=accept-new root@<vm-address>
```

## 4. Publish the API

**Tailscale:** run this. It prints the API's address.

```sh
sudo incus exec <project> -- /opt/umber-vm/expose.sh
```

**Cloudflare:** [create a tunnel](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/get-started/create-remote-tunnel/) in the dashboard and choose Debian. Run the commands it shows inside the VM, which you enter with `sudo incus exec <project> -- bash`. Then publish an application on the tunnel, with your API's address as the hostname and `http://localhost:8000` as the service.

## 5. Connect your frontend

Use the API's address as the Supabase URL, and this as the key:

```sh
sudo incus exec <project> -- grep UMBER_PUBLISHABLE_KEYS /etc/umber/env
```

## Settings

Umber's settings are in `/etc/umber/env` in the VM. Its docs [list them all](https://github.com/thisismydesign/umber/blob/main/docs/deploy.md#variables). Restart Umber after a change:

```sh
sudo incus exec <project> -- systemctl restart umber
```

## Functions in TypeScript

These need Deno in the VM. If you created the VM without `--deno`, you can still add it, then deploy again. Also give the VM [more memory](#vm-size).

```sh
sudo incus exec <project> -- /opt/umber-vm/deno.sh
```

Put your functions' secrets in `/etc/umber/functions.env` in the VM, one `NAME=value` per line, and restart Umber. They replace values of the same name in `config.toml`. `.env` files in the release are ignored.

Functions can use the database through `supabase-js`. They can't connect to it directly with `SUPABASE_DB_URL`, because PostgreSQL in the VM has no network port.

Deno makes the VM's protection around Umber slightly weaker, so leave it out if you don't need it.

## Useful commands

| To                       | Run                                                                           |
| ------------------------ | ----------------------------------------------------------------------------- |
| Open a shell             | `sudo incus exec <project> -- bash`                                           |
| Query the database       | `sudo incus exec <project> -- runuser -u postgres psql`                       |
| Follow Umber's logs      | `sudo incus exec <project> -- journalctl -fu umber`                           |
| Follow PostgreSQL's logs | `sudo incus exec <project> -- journalctl -ft postgres`                        |
| Update system packages   | `sudo incus exec <project> -- bash -c 'apt-get update && apt-get -y upgrade'` |
| Update Deno              | `sudo incus exec <project> -- sh -c 'deno upgrade && systemctl restart umber'` |

## Daily database backups

Optional. The VM can back up the `postgres` database to Cloudflare R2 at 03:00 Central European time, including daylight saving time. A missed run starts when the VM comes back up. The dump excludes cluster roles, stored files and VM settings.

Create a private bucket for one VM and an [R2 token](https://developers.cloudflare.com/r2/api/tokens/) with **Object Read & Write** for that bucket alone. The VM can delete backups. Keep a separate copy if you need protection against a compromised VM.

Outside the VM, generate an [age](https://github.com/FiloSottile/age) key. Keep the private key somewhere safe outside the repo and the VM. Losing it makes the backups unreadable. Debian 13's age needs an X25519 recipient. Omit `-pq=false` with age before 1.4.

```sh
age-keygen -pq=false -o ~/project.agekey
age-keygen -y ~/project.agekey
```

On the host, put only this [rclone remote](https://developers.cloudflare.com/r2/examples/rclone/) in `~/project.rclone` with mode `600`. Use the bucket's S3 endpoint.

```ini
[backup]
type = s3
provider = Cloudflare
access_key_id = <access-key-id>
secret_access_key = <secret-access-key>
endpoint = https://<account-id>.r2.cloudflarestorage.com
no_check_bucket = true
```

For a VM created before this feature, copy the scripts and units first.

```sh
sudo incus file push -q vm/backup.sh vm/enable-backup.sh vm/umber-backup.service vm/umber-backup.timer <project>/opt/umber-vm/
```

Use the public key printed above. `5` keeps the five newest backups. `30d` keeps the last 30 days. Run the same command again to change the policy.

```sh
sudo incus exec <project> -- /opt/umber-vm/enable-backup.sh <bucket> <age1...> 5 < ~/project.rclone
sudo incus exec <project> -- systemctl start umber-backup
sudo incus exec <project> -- journalctl -u umber-backup
```

Enabling backups installs about 65 MiB of packages. No backup process stays running. The test job peaked at 14 MiB of memory with a small database and a local destination. Allow disk space for one compressed, encrypted dump.

The job reads the upload back and checks it byte for byte before pruning. Reserve `postgres/` for this job. Only timestamped `.dump.age` files are backups. To stop the schedule, run `sudo incus exec <project> -- systemctl disable --now umber-backup.timer`.

### Test a restore

Use a separate VM with matching PostgreSQL roles and extensions. From a trusted machine with Incus access, choose a backup and restore it into an empty database.

```sh
set -o pipefail
rclone --config ~/project.rclone lsf backup:<bucket>/postgres/
sudo incus exec <recovery> -- runuser -u postgres -- createdb -T template0 recovered
rclone --config ~/project.rclone cat backup:<bucket>/postgres/<name>.dump.age |
  age -d -i ~/project.agekey |
  sudo incus exec <recovery> -- runuser -u postgres -- pg_restore -e -d recovered
```

## Whole-VM snapshots and backups

Both contain the whole VM: database, files and keys.

A snapshot is for undoing a change. It is stored on the same disk as the VM, and the VM pauses while it is taken:

```sh
sudo incus snapshot create <project> before-change
sudo incus snapshot restore <project> before-change
sudo incus snapshot delete <project> before-change
```

A backup is a file you can copy to another machine. It is made from a temporary copy, so the VM only pauses for the snapshot:

```sh
sudo incus snapshot create <project> export
sudo incus copy <project>/export <project>-export
sudo incus snapshot delete <project> export
sudo sh -c 'umask 077; incus export <project>-export /var/backups/<project>.tar.gz --instance-only'
sudo incus delete <project>-export
```

To restore a backup, delete the VM if it still exists, then:

```sh
sudo incus import /var/backups/<project>.tar.gz <project>
```

## VM size

The default is 2 CPU cores, 512 MiB of memory and 10 GiB of disk. 512 MiB is also the minimum. Give it 1 GiB or more if your app resizes images. With `--deno`, the default is 1 GiB: a function in use takes 50 to 70 MiB, and may take over 256 MiB. To pick a size when you create the VM:

```sh
host/create-vm.sh <project> https://<your-frontend> 4 1GiB 20GiB
```

To change it later:

```sh
sudo incus config set <project> limits.cpu=4 limits.memory=1GiB
sudo incus config device set <project> root size=20GiB
sudo incus restart <project>
```

The disk can grow but not shrink. It only takes up the space the VM actually uses.

## How the isolation works

A VM can reach the internet, but not the host, its local network or other VMs. The host can reach the VM. PostgreSQL only accepts connections from inside the VM.

- **With Tailscale,** the VM is also a device on your Tailscale network. The access policy above keeps it from connecting to your other devices.
- **With Cloudflare,** the tunnel only passes on requests to the API.
