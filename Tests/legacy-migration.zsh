#!/bin/zsh
# Isolated fake home and command search path. No access to the real launchctl.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
work="$(mktemp -d "$PWD/.build/migration-test.XXXXXX")"
trap '/bin/rm -r -- "$work"' EXIT
export HOME="$work/home"
agents="$HOME/Library/LaunchAgents"
mkdir -p "$work/bin" "$agents"
for name in awk cmp cp id mkdir mktemp mv plutil; do
  ln -s "$(whence -p "$name")" "$work/bin/$name"
done
cat > "$work/bin/launchctl" <<'TEST_LAUNCHCTL'
#!/bin/zsh -f
set -euo pipefail
target="$2:t"
case "$1" in
  print-disabled)
    for file in "$HOME"/*.disabled(N); do
      printf '"%s" => disabled\n' "$file:t:r"
    done
    ;;
  print) [[ -e "$HOME/$target.loaded" ]] ;;
  disable)
    [[ ! -e "$HOME/deny.$target" ]] || exit 7
    : > "$HOME/$target.disabled"
    ;;
  bootout)
    [[ -e "$HOME/$target.disabled" ]] || exit 8
    mv "$HOME/$target.loaded" "$HOME/$target.stopped"
    ;;
  *) print -u2 "Unexpected operation $1"; exit 9 ;;
esac
TEST_LAUNCHCTL
chmod +x "$work/bin/launchctl"
export PATH="$work/bin"
[[ "$(whence -p launchctl)" == "$work/bin/launchctl" ]]
tool="$PWD/scripts/retire-legacy.zsh"
a=com.codex-window-kicker.agent
b=com.claude-window-kicker.agent
for label in "$a" "$b"; do
  plutil -create xml1 "$agents/$label.plist"
  plutil -insert Label -string "$label" "$agents/$label.plist"
  cp "$agents/$label.plist" "$work/$label.original"
done
: > "$HOME/$a.loaded"
: > "$agents/other.plist"
"$tool" > "$work/status"
[[ -e "$HOME/$a.loaded" && ! -e "$HOME/$a.disabled" && -f "$agents/$a.plist" ]]
plutil -replace Label -string unrelated "$agents/$b.plist"
if "$tool" --retire >/dev/null 2>&1; then exit 11; fi
[[ ! -e "$HOME/$a.disabled" ]]
cp "$work/$b.original" "$agents/$b.plist"
: > "$HOME/deny.$b"
if "$tool" --retire >/dev/null 2>&1; then exit 12; fi
[[ -e "$HOME/$a.stopped" && -e "$agents/$a.plist" && -e "$agents/$b.plist" ]]
mv "$HOME/deny.$b" "$work/deny-archived"
"$tool" --retire > "$work/retired"
backup="$(awk '/^Archive  / {sub(/^Archive  /,""); print}' "$work/retired")"
for label in "$a" "$b"; do
  [[ -e "$HOME/$label.disabled" && ! -e "$HOME/$label.loaded" && ! -e "$agents/$label.plist" ]]
  cmp "$work/$label.original" "$backup/$label.plist"
done
[[ -f "$agents/other.plist" && -s "$backup/before.tsv" ]]
"$tool" --retire >/dev/null
"$tool" --restore-files "$backup" >/dev/null
if "$tool" --restore-files "$backup" >/dev/null 2>&1; then exit 13; fi
for label in "$a" "$b"; do
  [[ -e "$HOME/$label.disabled" && ! -e "$HOME/$label.loaded" ]]
  cmp "$work/$label.original" "$agents/$label.plist"
done
print 'Legacy migration passed. Fake jobs only.'
