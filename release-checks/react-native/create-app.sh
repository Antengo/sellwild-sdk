#!/usr/bin/env bash
# Creates the scratch app in ./scratch/$APP_NAME, installs the published
# package and applies the guide's install steps. Run from the repo root.
# Reads APP_NAME, INPUT_VERSION (blank = react-native/package.json) and
# INPUT_RN (React Native version, default latest).
set -euo pipefail

app="${APP_NAME:-ScratchApp}"
version="${INPUT_VERSION:-}"
if [ -z "$version" ]; then
  version=$(node -p "require('./react-native/package.json').version")
fi
case "$version" in
  ''|*[!0-9.]*) echo "Not a version: '$version'"; exit 1 ;;
esac
rn="${INPUT_RN:-latest}"
case "$rn" in
  *[!0-9A-Za-z.-]*) echo "Not a React Native version: '$rn'"; exit 1 ;;
esac

# The fork tag the released iOS SDK pins, read from its tag.
fork=$(curl -fsSL "https://raw.githubusercontent.com/Antengo/sellwild-sdk/$version/SellwildSDK.podspec" \
  | sed -n "s/^ *s\.dependency 'SellwildPrebid', *'\([^']*\)'.*/\1/p")
if [ -z "$fork" ]; then echo "No fork pin found in the podspec at tag $version"; exit 1; fi
echo "SDK $version, fork $fork, React Native $rn"

here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p scratch
cd scratch
npx --yes @react-native-community/cli@latest init "$app" \
  --version "$rn" --skip-install --skip-git-init --install-pods false
cd "$app"
npm install --no-audit --no-fund
npm install --no-audit --no-fund "@sellwild/react-native-sdk@$version"
node -p "'react-native ' + require('react-native/package.json').version"

node "$here/patch-app.mjs" . "$app" "$version" "$fork"

# Autolinking found the package.
npx react-native config | grep -q '"@sellwild/react-native-sdk"'
echo "autolinking: found @sellwild/react-native-sdk"

# The JavaScript resolves against the published core.
npx react-native bundle --platform android --dev false \
  --entry-file index.js --bundle-output "${RUNNER_TEMP:-/tmp}/scratch.bundle.js" >/dev/null
echo "bundle: ok"
