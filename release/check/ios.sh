#!/usr/bin/env bash
# Installs the compiled iOS SDK the way a partner does, before it is released:
#   1. Swift Package Manager: the iOS sample app, built on the assembled
#      package, started in a simulator, and it must load real listings. Then
#      again with every Swift snippet of the docs in a second target.
#   2. CocoaPods: release-checks/cocoapods, with the assembled files as a tagged
#      git repo. It runs the podspec's own download step, next to upstream
#      PrebidMobile.
#   3. The oldest Google Mobile Ads we allow (Package.swift): the frameworks
#      are compiled against the newest, and an app may still have the oldest.
# Usage: release/check/ios.sh <frameworks dir from build.sh> <new or empty work dir> [spm|pods|oldest-ads]
set -euo pipefail
export LANG=en_US.UTF-8
root="$(cd "$(dirname "$0")/../.." && pwd)"
frameworks="$(cd "$1" && pwd)"
mkdir -p "$2"
work="$(cd "$2" && pwd)"
only="${3:-all}"
[ -z "$(ls -A "$work")" ] || { echo "check: $work is not empty; give a new folder" >&2; exit 1; }

node "$root/release/assemble.mjs" "$frameworks" "$work/release" --local
repo="$work/release/repo"

build() { # name, xcodebuild arguments...
  local name="$1"; shift
  if ! xcodebuild "$@" -destination 'generic/platform=iOS Simulator' \
    CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO > "$work/$name.log" 2>&1; then
    grep -E 'error:|Undefined symbol|ld: ' "$work/$name.log" | sort -u | head -30 >&2
    echo "check: $name failed (log: $work/$name.log)" >&2
    exit 1
  fi
  echo "$name: builds"
}

if [ "$only" = all ] || [ "$only" = spm ]; then
  mkdir "$work/spm"
  cp -R "$root/samples/feed-demo-ios/SellwildSample" "$root/ios/Tests/DocsVerifyTests" "$work/spm/"
  # The sample's project, on the compiled package.
  sed "s#path: ../../#path: $repo#" "$root/samples/feed-demo-ios/project.yml" > "$work/spm/project.yml"
  # The same with the docs snippets in a second target that uses the SDK: Xcode
  # links a package that two targets share in another way.
  cat > "$work/spm/two.yml" <<'YML'
include: [project.yml]
name: TwoTargets
targets:
  DocsVerifyTests:
    type: bundle.unit-test
    platform: iOS
    sources: [DocsVerifyTests]
    dependencies:
      - target: SellwildSample
      - package: SellwildSDK
        product: SellwildSDK
    settings:
      base:
        GENERATE_INFOPLIST_FILE: YES
schemes:
  TwoTargets:
    build:
      targets:
        SellwildSample: all
        DocsVerifyTests: [test]
    test:
      targets: [DocsVerifyTests]
YML
  (cd "$work/spm" && xcodegen generate --quiet && xcodegen generate --quiet --spec two.yml)
  build spm build -project "$work/spm/SellwildSample.xcodeproj" -scheme SellwildSample -configuration Release \
    -derivedDataPath "$work/spm/dd" -clonedSourcePackagesDirPath "$work/spm/packages"
  bash "$root/release/check/run-sample.sh" "$work/spm/dd/Build/Products/Release-iphonesimulator/SellwildSample.app" "$work"
  build spm-two-targets build-for-testing -project "$work/spm/TwoTargets.xcodeproj" -scheme TwoTargets -configuration Debug \
    -derivedDataPath "$work/spm/dd-two" -clonedSourcePackagesDirPath "$work/spm/packages"
fi

if [ "$only" = all ] || [ "$only" = pods ]; then
  version="$(sed -n "s/^ *s\.version *= *'\([^']*\)'.*/\1/p" "$repo/SellwildSDK.podspec")"
  fork="$(sed -n "s/^ *s\.dependency 'SellwildPrebid', *'\([^']*\)'.*/\1/p" "$repo/SellwildSDK.podspec")"
  # What the public repo holds at the tag: no frameworks in git.
  mkdir "$work/tagged"
  cp -R "$repo/SellwildSDK.podspec" "$repo/LICENSE" "$repo/README.md" "$repo/Sources" "$work/tagged/"
  (cd "$work/tagged" && git init -q && git add -A &&
    git -c user.name=check -c user.email=check@example.com -c commit.gpgsign=false commit -qm release && git tag "$version")
  cp -R "$root/release-checks/cocoapods" "$work/pods"
  (cd "$work/pods" && xcodegen generate --quiet &&
    SELLWILD_SDK_GIT="file://$work/tagged" SELLWILD_SDK_TAG="$version" SELLWILD_FORK_TAG="$fork" pod install --silent)
  test -d "$work/pods/Pods/SellwildSDK/SellwildSDK.xcframework"
  # No `| grep -q`: with pipefail, a find that is cut short reads as "none".
  source="$(find "$work/pods/Pods/SellwildSDK" -name '*.swift')"
  [ -z "$source" ] || { echo "check: the pod has Swift source: $source" >&2; exit 1; }
  build pods build -workspace "$work/pods/ReleaseCheck.xcworkspace" -scheme ReleaseCheck -configuration Debug \
    -derivedDataPath "$work/pods/dd"
fi

if [ "$only" = all ] || [ "$only" = oldest-ads ]; then
  oldest="$(sed -n 's/.*google-mobile-ads\.git", "\([0-9.]*\)"\.\..*/\1/p' "$repo/Package.swift")"
  [ -n "$oldest" ] || { echo "check: no Google Mobile Ads range in Package.swift" >&2; exit 1; }
  mkdir "$work/oldest"
  cp -R "$repo" "$work/oldest/repo"
  sed "s#google-mobile-ads\.git\", .*#google-mobile-ads.git\", exact: \"$oldest\"),#" "$repo/Package.swift" > "$work/oldest/repo/Package.swift"
  grep -q "exact: \"$oldest\"" "$work/oldest/repo/Package.swift"
  cp -R "$root/samples/feed-demo-ios/SellwildSample" "$work/oldest/"
  sed "s#path: ../../#path: repo#" "$root/samples/feed-demo-ios/project.yml" > "$work/oldest/project.yml"
  (cd "$work/oldest" && xcodegen generate --quiet)
  build oldest-ads build -project "$work/oldest/SellwildSample.xcodeproj" -scheme SellwildSample -configuration Release \
    -derivedDataPath "$work/oldest/dd"
  echo "oldest-ads: Google Mobile Ads $oldest"
fi
