#!/usr/bin/env bash
# Copies everything in ~/cloud-backup to OneDrive, encrypted (rclone remote `cloud`, see ~/.config/rclone/rclone.conf).
# Run from cron:
#   */15 * * * * $HOME/carle7-edge/cloud-backup.sh >> $HOME/cloud-backup.log 2>&1
#
# Anything you put in ~/cloud-backup is uploaded once it is 5 minutes old. It is copied, never mirrored: deleting a file
# here does not delete it in the cloud.
#
# ~/cloud-backup/nightly is managed by this script: it links in the database backups from ~/docker-backup, keeps them
# here for 14 days and in the cloud for 30. Don't put your own files in it.
#
# Restore: ~/bin/rclone copy cloud:nightly/<app> <directory>, then follow the notes at the top of that app's backup.sh.
set -euo pipefail
umask 077

rclone="$HOME/bin/rclone"
folder="$HOME/cloud-backup"
backups="$HOME/docker-backup"
mkdir -p "$folder/nightly"

# skip this run if the previous one is still uploading
exec 9> "$HOME/.cloud-backup.lock"
flock -n 9 || exit 0

# hard links, so the copies take no extra disk space
find "$backups" -mindepth 2 -maxdepth 2 -type f \( -name 'daily-*.gz' -o -name 'carle7-auth-*.sql.gz' \) -mmin +5 -mtime -14 |
  while read -r file; do
    app=$(basename "$(dirname "$file")")
    mkdir -p "$folder/nightly/$app"
    [ -e "$folder/nightly/$app/$(basename "$file")" ] || ln "$file" "$folder/nightly/$app/"
  done
find "$folder/nightly" -type f -mtime +14 -delete

"$rclone" copy "$folder" cloud: --min-age 5m --exclude '*.part' --log-level INFO --stats 0
# only the nightly backups expire; anything else stays until you delete it
if "$rclone" lsf cloud: --dirs-only | grep -qx 'nightly/'; then
  "$rclone" delete cloud:nightly --min-age 30d --log-level INFO
fi
