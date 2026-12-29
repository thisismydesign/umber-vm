# Backups

The examples use the `notes` VM from the [setup guide](../README.md). Run Incus commands on the host.

## Back up the database

You can enable encrypted backups of the `postgres` database to Cloudflare R2. They run at 03:00 in `Europe/Budapest` and follow daylight saving time. If the VM is off, it catches up when it starts.

The database backup excludes uploaded files, VM settings and PostgreSQL roles. To include them, [export the VM](#export-the-vm).

### Create a key

On a machine outside the VM, use [age](https://github.com/FiloSottile/age) to create a key pair. Debian 13's version of age needs an X25519 key. With age before 1.4, omit `-pq=false`.

```sh
age-keygen -pq=false -o ~/notes.agekey
age-keygen -y ~/notes.agekey
```

Save the private key file `~/notes.agekey` somewhere you can access if you lose the host. Only the public key printed by the second command goes into the VM.

### Set up R2

Create a private bucket for this VM and an [R2 token](https://developers.cloudflare.com/r2/api/tokens/) with **Object Read & Write** for that bucket alone. This lets the VM delete old backups. The examples use a bucket named `notes-backups`.

On the host, create `~/notes.rclone` with permissions `600`. Put only this [rclone configuration](https://developers.cloudflare.com/r2/examples/rclone/) in it. Use the bucket's S3 endpoint and the access keys from Cloudflare.

```ini
[backup]
type = s3
provider = Cloudflare
access_key_id = <access-key-id>
secret_access_key = <secret-access-key>
endpoint = https://<account-id>.r2.cloudflarestorage.com
no_check_bucket = true
```

### Enable backups

If the VM predates backup support, copy these files from the repo first.

```sh
sudo incus file push -q vm/backup.sh vm/enable-backup.sh vm/umber-backup.service vm/umber-backup.timer notes/opt/umber-vm/
```

Enabling backups installs about 65 MiB of packages. Allow space for one compressed, encrypted dump. The backup process only runs during the job.

Replace `notes-backups` with your bucket name and `age1...` with your public key. This example keeps the five newest backups. To keep 30 days of backups instead, change `5` to `30d`. Run the command again to change the policy.

```sh
sudo incus exec notes -- /opt/umber-vm/enable-backup.sh notes-backups age1... 5 < ~/notes.rclone
```

### Run a backup now

```sh
sudo incus exec notes -- systemctl start umber-backup
sudo incus exec notes -- journalctl -u umber-backup
```

The job reads the encrypted upload back and checks it byte for byte before removing older backups. Reserve `postgres/` in the bucket for this VM. Completed backups have a timestamp and end in `.dump.age`.

To stop scheduled backups, run the following command.

```sh
sudo incus exec notes -- systemctl disable --now umber-backup.timer
```

## Restore a database

A restore lets you check that your saved private key opens the backup and PostgreSQL can load it. This can be useful after setup or a key change. The scheduled job only has the public key.

Use a separate VM with matching PostgreSQL roles and extensions. This example uses a VM named `recovery` and creates an empty database called `recovered`.

On a trusted machine with rclone, age and access to Incus, list the backups. You need the R2 configuration and the private key for the backup you choose.

```sh
rclone --config ~/notes.rclone lsf backup:notes-backups/postgres/
```

In Bash, replace the example filename with one from the list. The private key stays on the machine running age.

```sh
set -o pipefail
file=20261229T020000.123456789Z.dump.age
sudo incus exec recovery -- runuser -u postgres -- createdb -T template0 recovered &&
rclone --config ~/notes.rclone cat "backup:notes-backups/postgres/$file" |
  age -d -i ~/notes.agekey |
  sudo incus exec recovery -- runuser -u postgres -- pg_restore -e -d recovered
```

After the restore succeeds, check a record you expect to find.

```sh
sudo incus exec recovery -- runuser -u postgres -- psql -d recovered
```

## Take a snapshot

A snapshot saves the whole VM on the same disk. The VM pauses while Incus takes the snapshot.

```sh
sudo incus snapshot create notes before-change
```

To undo the change, restore the snapshot. This also rolls back any data written since then.

```sh
sudo incus snapshot restore notes before-change
```

Once you no longer need the snapshot, remove it.

```sh
sudo incus snapshot delete notes before-change
```

## Export the VM

An export includes the database, files, settings and keys. Exporting a temporary copy lets the original VM resume as soon as the snapshot finishes.

```sh
sudo incus snapshot create notes export
sudo incus copy notes/export notes-export
sudo incus snapshot delete notes export
sudo sh -c 'umask 077 && incus export notes-export /var/backups/notes.tar.gz --instance-only'
sudo incus delete notes-export
```

Copy the archive to another machine. To restore it on a host where the name `notes` is available, import the archive.

```sh
sudo incus import /var/backups/notes.tar.gz notes
```
