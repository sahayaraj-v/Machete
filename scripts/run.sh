#!/usr/bin/env bash
# Build and run BinaryInspector.
#
#   scripts/run.sh [app] [file]          Launch the SwiftUI viewer (default)
#   scripts/run.sh cli <args…>           Run the binspect command-line viewer
#   scripts/run.sh test [swift-test args] Run the test suite
#
# Set CONFIG=debug for a debug build (default: release).
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG="${CONFIG:-release}"

mode="${1:-app}"
case "$mode" in
  app | cli | test) shift || true ;;
  *) mode=app ;; # e.g. `scripts/run.sh /bin/ls` opens the file in the app
esac

case "$mode" in
  app)
    swift build -c "$CONFIG" --product BinaryInspector
    exec ".build/$CONFIG/BinaryInspector" "$@"
    ;;
  cli)
    swift build -c "$CONFIG" --product binspect
    exec ".build/$CONFIG/binspect" "$@"
    ;;
  test)
    flags=()
    # Without Xcode, Swift Testing lives in the Command Line Tools and must be located explicitly.
    if [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]]; then
      dev="$(xcode-select -p)/Library/Developer"
      flags=(-Xswiftc -F -Xswiftc "$dev/Frameworks"
             -Xlinker -F -Xlinker "$dev/Frameworks"
             -Xlinker -rpath -Xlinker "$dev/Frameworks"
             -Xlinker -rpath -Xlinker "$dev/usr/lib")
    fi
    exec swift test "${flags[@]}" "$@"
    ;;
esac
