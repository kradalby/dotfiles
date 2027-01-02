# dev.oracfurt

VM at Oracle Frankfurt: identity provider, atuin, cook-server, arm64 builds and an
exit node. It has a public address, so it holds no personal files. Its one
Syncthing instance, `cooklang`, shares the recipes of cook-server.

## Delete the personal `~/Sync`

The host no longer runs the personal Syncthing, but a switch leaves its files. Delete
them by hand, in this order. While a peer still shares the folder with a running
instance here, the delete syncs to every copy.

1. Deploy each peer: core.tjoda, storage.ldn, dev.ldn, deploy.giga, krair. Each must
   print 0 for the old device ID:

   ```sh
   grep -c JKYGSCI /var/lib/syncthing/*/config/config.xml               # Linux
   grep -c JKYGSCI ~/Library/Application\ Support/Syncthing/config.xml  # krair
   ```

2. Deploy core.oracldn, so that it stops the scrape, then this host. Here,
   `systemctl is-active syncthing-personal` must print `inactive`, and
   `ss -ltn 'sport = :22000'` no listener.
3. List the files that only this host has. Run it in bash on krair, once for each of
   `storage-ldn` and `core-tjoda`. Each must print nothing, or only files that were
   since deleted or renamed elsewhere:

   ```sh
   list() { ssh "root@$1" "find $2 -type f -printf '%s %P\n'" | LC_ALL=C sort; }
   comm -23 <(list dev-oracfurt /home/kradalby/Sync) <(list storage-ldn /storage/sync/kradalby)
   ```

4. Delete the files, the old instance's index and identity, and the links into `~/Sync`:

   ```sh
   rm -rf /home/kradalby/Sync /var/lib/syncthing/personal
   rm /home/kradalby/.ssh/id_ed25519 /home/kradalby/.ssh/id_ed25519.pub
   ```

5. `systemctl is-active syncthing-cooklang` must print `active`.

An older generation of this host starts the personal instance again. After step 4 it
gets a new device ID, which no peer accepts. The restic repositories never held `~/Sync`.
