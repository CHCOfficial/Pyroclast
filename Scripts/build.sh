#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
bundle="${1:-$project/.build/Pyroclast.app}"
build_directory="${PYROCLAST_BUILD_DIR:-$project/.build}"
if [[ "$bundle" != *.app ]]; then
  printf 'Pass an output path ending in .app.\n' >&2
  exit 2
fi
if [[ "$(uname -m)" != arm64 ]]; then
  printf 'Build on an Apple silicon Mac or run the terminal natively as ARM64.\n' >&2
  exit 2
fi

mkdir -p "$build_directory"
# Sign in system temporary storage so Finder metadata on a synced checkout
# cannot get added while the bundle is being sealed.
temporary="${TMPDIR:-/tmp}"
scratch="$(mktemp -d "${temporary%/}/pyroclast-build.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
staged="$scratch/Pyroclast.app"
mkdir -p "$staged/Contents/MacOS" "$staged/Contents/Resources/Shaders"

source_files=("$project"/Sources/{App,Core,Metal,Tools}/*.swift "$project"/Tests/*.swift)
/usr/bin/xcrun --sdk macosx swiftc -target arm64-apple-macosx14.0 -swift-version 5 \
  -O -whole-module-optimization -warnings-as-errors -module-name Pyroclast \
  -module-cache-path "$build_directory/module-cache" "${source_files[@]}" \
  -o "$staged/Contents/MacOS/Pyroclast"

cp -X "$project/AppResources/Info.plist" "$staged/Contents/Info.plist"
cp -X "$project"/Shaders/* "$staged/Contents/Resources/Shaders/"
if [[ -f "$project/AppResources/AppIcon.icns" ]]; then
  cp -X "$project/AppResources/AppIcon.icns" "$staged/Contents/Resources/"
fi
/usr/bin/codesign --force --sign - "$staged"
/usr/bin/codesign --verify --strict "$staged"

mkdir -p "$(dirname -- "$bundle")"
/usr/bin/ditto --norsrc "$staged" "$bundle"
/usr/bin/codesign --verify "$bundle"
printf 'Built %s\n' "$bundle"
