#!/bin/zsh
# Produce relocatable local bundles without loading jobs or editing login items.
set -euo pipefail
cd "$(dirname "$0")/.."
output="$PWD/dist"
mkdir -p "$output" .build
work="$(mktemp -d "$PWD/.build/bundle.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
typeset -a architectures binaries
case "$#" in
  0) architectures=(arm64 x86_64) ;;
  1) [[ "$1" == --native ]] || { print -u2 'Usage: scripts/build-app.zsh [--native]'; exit 2; }
     architectures=("$(uname -m)") ;;
  *) print -u2 'Usage: scripts/build-app.zsh [--native]'; exit 2 ;;
esac
for arch in "${architectures[@]}"; do
  typeset -a build_args
  build_args=(-c release --disable-automatic-resolution --triple "${arch}-apple-macosx15.0" --scratch-path ".build/release-$arch")
  swift build --product WindowKicker "${build_args[@]}"
  binary="$(swift build "${build_args[@]}" --show-bin-path)/WindowKicker"
  lipo "$binary" -verify_arch "$arch"
  binaries+=("$binary")
done
if (( $#binaries > 1 )); then
  lipo -create "${binaries[@]}" -output "$work/WindowKicker"
else
  cp "$binaries[1]" "$work/WindowKicker"
fi
lipo "$work/WindowKicker" -archs
swift scripts/make-icon.swift "$work/WindowKicker.iconset"
iconutil -c icns "$work/WindowKicker.iconset" -o "$work/WindowKicker.icns"

function package_window_kicker {
  local name="$1" zipname="$2" bundle="$work/$1.app"
  local contents="$bundle/Contents"
  mkdir -p "$contents/MacOS" "$contents/Resources"
  cp app/Info.plist "$contents/Info.plist"
  cp "$work/WindowKicker.icns" "$contents/Resources/"
  install -m 755 "$work/WindowKicker" "$contents/MacOS/WindowKicker"
  if [[ "$name" == 'Window Kicker Demo' ]]; then
    plutil -replace CFBundleIdentifier -string 'com.stephenjoly.window-kicker.demo' "$contents/Info.plist"
    plutil -replace CFBundleDisplayName -string "$name" "$contents/Info.plist"
    plutil -replace CFBundleName -string "$name" "$contents/Info.plist"
    plutil -insert WindowKickerDemo -bool YES "$contents/Info.plist"
  fi
  plutil -lint "$contents/Info.plist"
  codesign --force --sign - --timestamp=none "$bundle"
  codesign --verify --strict --all-architectures "$bundle"
  # Refuse to replace an unrelated bundle. Keep the prior build until the new one is verified.
  if [[ -e "$output/$name.app" ]]; then
    [[ ! -L "$output/$name.app" && "$(plutil -extract CFBundleIdentifier raw -o - "$output/$name.app/Contents/Info.plist")" == "$(plutil -extract CFBundleIdentifier raw -o - "$contents/Info.plist")" ]] || return 1
    mv "$output/$name.app" "$work/previous-$name.app"
  fi
  mv "$bundle" "$output/$name.app"
  ditto -c -k --sequesterRsrc --keepParent "$output/$name.app" "$work/$zipname.zip"
  ditto -x -k "$work/$zipname.zip" "$work/check"
  codesign --verify --strict --all-architectures "$work/check/$name.app"
  mv -f "$work/$zipname.zip" "$output/$zipname.zip"
  print "Verified $output/$zipname.zip"
}
package_window_kicker 'Window Kicker' 'Window-Kicker'
package_window_kicker 'Window Kicker Demo' 'Window-Kicker-Demo'
(cd "$output" && shasum -a 256 Window-Kicker.zip Window-Kicker-Demo.zip > SHA256SUMS)
