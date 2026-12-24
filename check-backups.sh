#!/usr/bin/env bash
# Emails an alert if last night's backups are missing on this server or in OneDrive. Run from cron, after the backups:
#   0 6 * * * $HOME/carle7-edge/check-backups.sh >> $HOME/check-backups.log 2>&1
#
# It looks at the files rather than at exit codes, so it also catches a job that never ran. It can't report that this
# server is down, or that cron has stopped.
#
# The recipient is the first line of ~/.backup-alert-to. Mail goes through Resend, with the key carle7-auth already
# uses (SMTP_PASSWORD in ~/carle7-auth/.env).
#
#   check-backups.sh --dry-run   print what would be reported, send nothing
#   check-backups.sh --test      send a test email
set -uo pipefail

rclone="$HOME/bin/rclone"
backups="${BACKUP_DIR:-$HOME/docker-backup}"
mode="${1:-}"
problems=()

problem() { problems+=("$1"); }

# a non-empty backup from the last 24 hours, here and in the cloud
check() {
  local app=$1 pattern=$2 found
  found=$(find "$backups/$app" -maxdepth 1 -type f -name "$pattern" -mmin -1440 -size +0 2>/dev/null)
  [ -n "$found" ] || problem "$app: no backup on the server in the last 24 hours ($pattern)"
  found=$("$rclone" lsf "cloud:nightly/$app" --files-only --include "$pattern" --max-age 24h 2>/dev/null)
  [ -n "$found" ] || problem "$app: no backup in OneDrive from the last 24 hours ($pattern)"
}

send() {
  local subject=$1 body=$2 to key
  to=$(head -n 1 "$HOME/.backup-alert-to" | tr -d '\r')
  key=$(grep '^SMTP_PASSWORD=' "$HOME/carle7-auth/.env" | head -n 1 | cut -d= -f2- | tr -d "\"'\r")
  [ -n "$to" ] && [ -n "$key" ] || { echo "no recipient or mail key" >&2; return 1; }
  # the key goes to curl on stdin, so that it never shows in the process list
  printf 'user = "resend:%s"\n' "$key" | curl --silent --show-error --fail --max-time 60 --config - \
    --url smtp://smtp.resend.com:587 --ssl-reqd --mail-from noreply@carle7.com --mail-rcpt "$to" \
    --upload-file <(printf 'From: carle7 backups <noreply@carle7.com>\r\nTo: %s\r\nSubject: %s\r\nDate: %s\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n%s\r\n' \
      "$to" "$subject" "$(date -R)" "$body")
}

if [ "$mode" = "--test" ]; then
  send "carle7 backups: test alert" "This is a test. Alerts about failed backups on $(hostname) will arrive like this." &&
    echo "$(date -Is) test email sent"
  exit
fi

check carle7-auth 'carle7-auth-*.sql.gz'
check bp-monitor 'daily-bpmonitor-*.gz'
check portfolio-tracker 'daily-portfolio_tracker-*.gz'
check wordwang 'daily-wordwang-prod-*.gz'
check energytracker 'daily-energytracker-prod-*.gz'
# the second Energy Tracker, for as long as it is deployed
if grep -q '^  app2:' "$HOME/energytracker/docker-compose.yml" 2>/dev/null; then
  check energytracker 'daily-energytracker2-prod-*.gz'
fi

# anything else waiting in the upload folder for over an hour
if ! missing=$("$rclone" check "$HOME/cloud-backup" cloud: --one-way --size-only --min-age 1h --exclude '*.part' 2>&1); then
  problem "files in ~/cloud-backup are not in OneDrive: $(grep -E 'ERROR' <<< "$missing" | head -n 5)"
fi

# room left in OneDrive: warn under 500 MB
free=$("$rclone" about onedrive: --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["free"])' 2>/dev/null)
if [ -z "$free" ]; then
  problem "could not read the space left in OneDrive (has the sign-in lapsed?)"
elif [ "$free" -lt 500000000 ]; then
  problem "OneDrive has only $((free / 1000000)) MB free"
fi

if [ ${#problems[@]} -eq 0 ]; then
  echo "$(date -Is) all backups present"
  exit 0
fi

report=$(printf -- '- %s\n' "${problems[@]}")
echo "$(date -Is) problems found:"
echo "$report"
[ "$mode" = "--dry-run" ] && exit 1
send "carle7 backups: ${#problems[@]} problem(s)" "$report

Logs on $(hostname): ~/docker-backup/<app>/backup.log, ~/cloud-backup.log, ~/check-backups.log" && echo "alert sent"
exit 1
