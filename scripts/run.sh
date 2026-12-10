#!/usr/bin/env bash
# Build and run Machete with SwiftPM (the Command Line Tools are enough; Xcode is not used).
# For a quick run without a bundle: `swift run Machete [file…]`.
#
#   scripts/run.sh [app] [file…]         Build Machete.app and open it (optionally with files)
#   scripts/run.sh bundle                Only build build/Machete.app
#   scripts/run.sh cli <args…>           Run the binspect command-line viewer
#   scripts/run.sh test [swift-test args] Run the parser's unit tests
#
# Set CONFIG=debug for a debug build (default: release).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
CONFIG="${CONFIG:-release}"
APP="$root/build/Machete.app"
# The parser is a package dependency (see Package.swift). `test` and `cli` use SwiftPM's checkout
# of it, or a local clone named by MACHOPARSER_DIR.
parser_dir() {
  if [[ -n "${MACHOPARSER_DIR:-}" ]]; then echo "$MACHOPARSER_DIR"; return; fi
  swift package resolve >/dev/null
  echo "$root/.build/checkouts/MachOParser"
}

mode="${1:-app}"
case "$mode" in
  app | bundle | cli | test) shift || true ;;
  *) mode=app ;; # e.g. `scripts/run.sh /bin/ls` opens the file in the app
esac

build_bundle() {
  swift build -c "$CONFIG" --product Machete
  local bin
  bin="$(swift build -c "$CONFIG" --show-bin-path)/Machete"
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$bin" "$APP/Contents/MacOS/Machete"
  cp Config/Info.plist "$APP/Contents/Info.plist"
  cp App/Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  printf 'APPL????' > "$APP/Contents/PkgInfo"
  # Ad-hoc sign with the sandbox entitlements.
  codesign --force --sign - --entitlements Config/Machete.entitlements "$APP" >/dev/null
  # Make Launch Services pick up the document types (for Open With and the Dock icon).
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
  echo "Built $APP"
}

case "$mode" in
  bundle)
    build_bundle
    ;;
  app)
    build_bundle
    if [[ $# -gt 0 ]]; then open -a "$APP" "$@"; else open "$APP"; fi
    ;;
  cli)
    parser="$(parser_dir)"
    scratch=(--package-path "$parser" --scratch-path "$root/.build/machoparser")
    swift build "${scratch[@]}" -c "$CONFIG" --product binspect
    exec "$(swift build "${scratch[@]}" -c "$CONFIG" --show-bin-path)/binspect" "$@"
    ;;
  test)
    parser="$(parser_dir)"
    flags=(--package-path "$parser" --scratch-path "$root/.build/machoparser")
    # Without Xcode, Swift Testing lives in the Command Line Tools and must be located explicitly.
    if [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]]; then
      dev="$(xcode-select -p)/Library/Developer"
      flags+=(-Xswiftc -F -Xswiftc "$dev/Frameworks"
             -Xlinker -F -Xlinker "$dev/Frameworks"
             -Xlinker -rpath -Xlinker "$dev/Frameworks"
             -Xlinker -rpath -Xlinker "$dev/usr/lib")
    fi
    exec swift test "${flags[@]}" "$@"
    ;;
esac
