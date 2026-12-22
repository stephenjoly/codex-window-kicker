#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
typeset -a flags
# Some standalone CLT releases put Swift Testing outside SwiftPM's default search paths.
developer="$(xcode-select -p)"
frameworks="$developer/Library/Developer/Frameworks"
plugins="$developer/usr/lib/swift/host/plugins/testing"
if [[ -d "$frameworks/Testing.framework" && -f "$plugins/libTestingMacros.dylib" ]]; then
  flags+=(-Xswiftc -F -Xswiftc "$frameworks" -Xswiftc -plugin-path -Xswiftc "$plugins"
          -Xlinker -F -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$frameworks")
fi
exec swift test --disable-xctest --enable-swift-testing --disable-automatic-resolution "${flags[@]}" "$@"
