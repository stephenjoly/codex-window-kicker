#!/bin/zsh
# Optional, one-time migration for the current user's old local LaunchAgents.
# Never starts an agent. Remote timers, old apps, histories and logs are untouched.
emulate -LR zsh
set -euo pipefail
umask 077
action="${1:---status}"
domain="gui/$(id -u)"
agents="$HOME/Library/LaunchAgents"
archives="$HOME/Library/Application Support/WindowKicker/Legacy"
labels=(com.codex-window-kicker.agent com.claude-window-kicker.agent com.stephenjoly.codex-window-kicker)
typeset -a found
function migration_error {
  print -u2 -- "$1"
  exit 1
}
function legacy_loaded {
  launchctl print "$domain/$1" >/dev/null 2>&1
}
function legacy_override {
  launchctl print-disabled "$domain" | awk -v label="\"$1\"" '
    $1 == label { value=$3 }
    END { print value ? value : "default" }'
}
function check_label {
  local file="$1" expected="$2"
  [[ -f "$file" && ! -L "$file" ]] && [[ "$(plutil -extract Label raw -o - "$file")" == "$expected" ]] ||
    migration_error "Refusing unexpected file for $expected"
}
case "$action" in
  --status|--retire) (( $# <= 1 )) || migration_error "Unexpected extra arguments" ;;
  --restore-files)
    (( $# == 2 )) || migration_error "Supply an archive directory"
    backup="$2"
    [[ -d "$backup" && ! -L "$backup" && "$backup:h" == "$archives" && "$backup:t" == jobs.* ]] ||
      migration_error "Expected a Window Kicker Legacy archive"
    ;;
  *) migration_error "Usage: scripts/retire-legacy.zsh [--status | --retire | --restore-files ARCHIVE]" ;;
esac
launchctl print-disabled "$domain" >/dev/null || migration_error "Cannot inspect this login session"
for label in "${labels[@]}"; do
  file="$agents/$label.plist"
  if [[ "$action" == --restore-files ]]; then
    [[ -e "$backup/$label.plist" || -L "$backup/$label.plist" ]] || continue
    check_label "$backup/$label.plist" "$label"
    [[ ! -e "$file" && ! -L "$file" ]] || migration_error "Won’t overwrite $file"
    [[ "$(legacy_override "$label")" == disabled ]] || migration_error "Restore requires a disabled label for $label"
    if legacy_loaded "$label"; then migration_error "Cannot restore over a loaded job"; fi
    found+=("$label")
    continue
  fi
  installed=no
  loaded=no
  if [[ -e "$file" || -L "$file" ]]; then
    check_label "$file" "$label"
    installed=yes
  fi
  if legacy_loaded "$label"; then loaded=yes; fi
  override="$(legacy_override "$label")"
  print -- "$label   plist=$installed   loaded=$loaded   override=$override"
  if [[ "$installed" == yes || "$loaded" == yes ]]; then found+=("$label"); fi
done
if [[ "$action" == --status ]]; then exit 0; fi
if (( $#found == 0 )); then print "No matching files or jobs."; exit 0; fi
if [[ "$action" == --restore-files ]]; then
  mkdir -p "$agents"
  for label in "${found[@]}"; do
    cp -pn "$backup/$label.plist" "$agents/$label.plist"
    cmp "$backup/$label.plist" "$agents/$label.plist"
  done
  print "Files restored. Jobs remain disabled."
  exit 0
fi
mkdir -p "$archives"
backup="$(mktemp -d "$archives/jobs.XXXXXXXX")"
print "Archive  $backup"
for label in "${found[@]}"; do
  loaded=no
  if legacy_loaded "$label"; then loaded=yes; fi
  override="$(legacy_override "$label")"
  printf '%s\t%s\t%s\n' "$label" "$loaded" "$override" >> "$backup/before.tsv"
done
for label in "${found[@]}"; do
  launchctl disable "$domain/$label"
  if legacy_loaded "$label"; then launchctl bootout "$domain/$label"; fi
  [[ "$(legacy_override "$label")" == disabled ]] || migration_error "Couldn’t confirm disable for $label"
  if legacy_loaded "$label"; then migration_error "Still loaded: $label"; fi
done
# Only move files after every matching label has been verified inactive.
for label in "${found[@]}"; do
  file="$agents/$label.plist"
  if [[ -e "$file" || -L "$file" ]]; then
    check_label "$file" "$label"
    mv -n "$file" "$backup/$label.plist"
    [[ ! -e "$file" && -f "$backup/$label.plist" ]] || migration_error "Couldn’t archive $label"
  fi
done
print "Local legacy jobs are disabled and unloaded. No remote timers were changed."
