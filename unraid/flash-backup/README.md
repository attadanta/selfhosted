# Flash drive backup

The Unraid flash drive holds the whole server configuration: disk
assignments, shares, network, users, plugins, the license key. Unraid Connect
can back it up to Unraid's cloud; this does it at home instead.

Every night `flash-backup.sh` mirrors `/boot` into
`/mnt/zfs/appdata/unraid-flash`, which Duplicati backs up with the rest of
appdata:

```
unraid-flash/
  flash/   a copy of the whole stick
  state/   disks.ini (which disk is in which slot, by serial), the Unraid
           version, zpool status and zfs list
```

The copy is owned by Duplicati's uid (1000) and only it can read it, since it
holds password hashes, the license key and any WireGuard or SSH keys.

A run reports to a check in the monitor stack's Healthchecks: `/start`, then
its exit status with the end of its log. A missed night alerts too. Failures
also raise an Unraid notification. The log goes to the syslog under
`flash-backup`.

A run refuses to go on, and reports a failure, if `/boot` isn't mounted or
doesn't look like the stick, if the pool isn't mounted, or if rsync can't read
part of the stick. In each of those cases a mirror would have deleted good
files from the copy.

## Installing

1. Make the dataset (check the pool's name with `zfs list`):

   ```sh
   zfs create zfs/appdata/unraid-flash
   ```

2. Copy the files onto the stick. The cron file goes in `dynamix/`, not beside
   the script: `update_cron` only reads `.cron` files from there and from the
   folders of installed plugins, which this isn't:

   ```sh
   ssh root@192.168.0.3 mkdir -p /boot/config/plugins/flash-backup
   scp flash-backup.sh root@192.168.0.3:/boot/config/plugins/flash-backup/
   scp flash-backup.cron root@192.168.0.3:/boot/config/plugins/dynamix/
   ```

3. In Healthchecks, add a check `unraid-flash`: period 1 day, grace 2 hours.
   Put its UUID in `/boot/config/plugins/flash-backup/.env`, following
   `.env.example`.

4. Install the cron entry and do a first run:

   ```sh
   update_cron
   grep flash-backup /etc/cron.d/root
   bash /boot/config/plugins/flash-backup/flash-backup.sh; echo $?
   ```

5. In Duplicati, check that the job covers `/source/appdata/unraid-flash/`,
   that it runs after 02:30, and that it keeps versions going back weeks, not
   just the latest few. A stick that fails slowly gets mirrored too, and the
   only good copy is then an older version.

After the next reboot, check that `grep flash-backup /etc/cron.d/root` still
finds the entry.

## Restoring onto a new stick

1. Get the copy: restore `appdata/unraid-flash` from Duplicati on any machine,
   which needs the destination's credentials and the backup passphrase, so
   keep both outside the NAS. Alternatively, read it off the pool from a live
   Linux with ZFS: `zpool import -o readonly=on zfs`.
2. Make the new stick bootable with the Unraid USB Flash Creator, at the
   version in `state/unraid-version`.
3. Replace `config/` on the new stick with `flash/config/` from the copy.
4. Boot. **Before starting the array**, check the assignments against the
   serials in `state/disks.ini`. Never put a data disk in a parity slot.
5. The license key is tied to the old stick's GUID. Move it to the new one
   with Tools → Registration → Replace Key. That uses Unraid's key server and
   needs no Connect account.
