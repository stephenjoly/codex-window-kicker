#!/bin/zsh
# Check the artifacts offline and render the native demo via a separate copy.
set -euo pipefail
cd "$(dirname "$0")/.."
output="$PWD/dist"
typeset -a architectures
case "$#" in
  0) architectures=(arm64 x86_64) ;;
  1) [[ "$1" == --native ]] || { print -u2 'Expected --native or no arguments'; exit 2; }
     architectures=("$(uname -m)") ;;
  *) print -u2 'Expected --native or no arguments'; exit 2 ;;
esac
(cd "$output" && shasum -a 256 -c SHA256SUMS)
work="$(mktemp -d -t WindowKickerCheck)"
trap 'rm -r -- "$work"' EXIT

function verify_kicker_archive {
  local name="$1" zip="$2" identifier="$3"
  local bundle="$work/$name.app" installed="$output/$name.app"
  local plist="$bundle/Contents/Info.plist" binary="$bundle/Contents/MacOS/WindowKicker"
  ditto -x -k "$output/$zip.zip" "$work"
  codesign --verify --strict --all-architectures "$bundle"
  codesign --verify --strict --all-architectures "$installed"
  cmp "$binary" "$installed/Contents/MacOS/WindowKicker"
  cmp "$plist" "$installed/Contents/Info.plist"
  local arch
  for arch in "${architectures[@]}"; do
    lipo "$binary" -verify_arch "$arch"
  done
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$identifier" ]]
  [[ "$(plutil -extract LSMinimumSystemVersion raw -o - "$plist")" == "15.0" ]]
  [[ "$(plutil -extract LSUIElement raw -o - "$plist")" == "true" ]]
  [[ -s "$bundle/Contents/Resources/WindowKicker.icns" ]]
  # Reject build-relative linkage, local frameworks and third-party dylibs.
  otool -L "$binary" | awk '/^[[:space:]]/ && $1 !~ /^\/(System\/Library|usr\/lib)\// {
      print "Unexpected dependency", $1; exit 1
  }'
  print "Verified $name"
}

verify_kicker_archive 'Window Kicker' 'Window-Kicker' 'com.stephenjoly.window-kicker'
verify_kicker_archive 'Window Kicker Demo' 'Window-Kicker-Demo' 'com.stephenjoly.window-kicker.demo'
if plutil -extract WindowKickerDemo raw -o - "$work/Window Kicker.app/Contents/Info.plist" &>/dev/null; then
  print -u2 'Production bundle unexpectedly enables demo mode'
  exit 1
fi
[[ "$(plutil -extract WindowKickerDemo raw -o - "$work/Window Kicker Demo.app/Contents/Info.plist")" == "true" ]]

# Run outside the checkout. The fixture app exports the same views shown by the menu bar.
(cd "$work" && './Window Kicker Demo.app/Contents/MacOS/WindowKicker' --render-previews "$work/previews")
for scheme in light dark; do
  for screen in popover-normal popover-fresh popover-limits popover-idle popover-failure paused \
                kickoff-preview prompt-accepted window-confirmed activity claude-activity empty-activity \
                settings settings-connections power-awake power-lid antigravity-limits claude-off \
                codex-detail antigravity-detail claude-detail usage-only usage-overview \
                usage-weekly usage-disconnected usage-off sample-auto-overview sample-gemini-on \
                popover-moving gemini-checking gemini-unused gemini-preview gemini-accepted gemini-confirmed; do
    [[ -s "$work/previews/$scheme/$screen.png" ]] || { print -u2 "Missing $scheme/$screen"; exit 1; }
  done
done
ditto "$work/previews" "$output/Screenshots"
print "Native previews verified in $output/Screenshots"
