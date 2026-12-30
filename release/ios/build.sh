#!/usr/bin/env bash
# Builds the compiled iOS SDK: SellwildSDK and the Prebid fork it links, as
# static XCFrameworks for devices and simulators, plus the fork's OMSDK.
#
# The two are built together because they must match. SellwildSDK calls the
# fork through its library-evolution interface, which is how CocoaPods builds
# the fork from source (BUILD_LIBRARY_FOR_DISTRIBUTION in its podspec). Swift
# Package Manager would build it without, so SPM users get this fork build.
#
# Usage: release/ios/build.sh [new or empty output dir, default build/release/ios-<time>]
# Needs xcodegen and CocoaPods. For a release use the oldest Xcode we support:
# older compilers can't read an interface written by a newer one.
set -euo pipefail
export LANG=en_US.UTF-8

root="$(cd "$(dirname "$0")/../.." && pwd)"
out="${1:-$root/build/release/ios-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
# Nothing is cleaned up here, so nothing can be deleted by mistake.
[ -z "$(ls -A "$out")" ] || { echo "build.sh: $out is not empty; give a new folder" >&2; exit 1; }
work="$out/work"
export SELLWILD_SDK_DIR="$root"
SELLWILD_FORK_TAG="$(sed -n "s/^ *s\.dependency 'SellwildPrebid', *'\([^']*\)'.*/\1/p" "$root/SellwildSDK.podspec")"
export SELLWILD_FORK_TAG
[ -n "$SELLWILD_FORK_TAG" ] || { echo "build.sh: no SellwildPrebid pin in SellwildSDK.podspec" >&2; exit 1; }

xcodebuild -version | tr '\n' ' '; echo "fork $SELLWILD_FORK_TAG"
mkdir -p "$work/Host"
cp "$root/release/ios/Podfile" "$root/release/ios/project.yml" "$work/"
echo 'import Foundation' > "$work/Host/Host.swift"
cd "$work"
xcodegen generate --quiet
pod install --silent

build() { # sdk, platform name
  if ! xcodebuild build -quiet -project Pods/Pods.xcodeproj -scheme SellwildSDK -configuration Release \
    -sdk "$1" -destination "generic/platform=$2" SYMROOT="$work/out" OBJROOT="$work/obj" \
    CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO > "$work/$1.log" 2>&1; then
    grep -E 'error:' "$work/$1.log" | sort -u | head -30 >&2
    echo "build.sh: the $1 build failed (log: $work/$1.log)" >&2
    exit 1
  fi
  echo "built for $1"
}
build iphoneos 'iOS'
build iphonesimulator 'iOS Simulator'

node "$root/release/ios/package.mjs" "$work" "$out"
node "$root/release/ios/inspect.mjs" "$out"
echo "xcframeworks: $out"
