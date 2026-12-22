# Deployment Guide

## Docs Site

The docs site is a VitePress static site deployed to S3 + CloudFront at https://docs.sellwild.com. Its old address, https://sdk.sellwild.com, redirects there (since 2026-12-21). The S3 bucket keeps the old name, `sdk.sellwild.com`.

## Prerequisites

- AWS CLI configured with account `457870823482`
- Node.js 18+

## Build

```bash
cd docs-site
npm install
npm run build
```

Output lands in `docs-site/.vitepress/dist/`.

## Deploy to S3

```bash
aws s3 sync .vitepress/dist/ s3://sdk.sellwild.com/ \
  --cache-control "max-age=3600,public" \
  --delete
```

## Invalidate CloudFront Cache

```bash
aws cloudfront create-invalidation \
  --distribution-id E2I8MYVEM6ZX5R \
  --paths "/*"
```

Invalidation takes 1-2 minutes to propagate globally.

## Addresses: docs.sellwild.com, the old sdk.sellwild.com, and no .html

The site is built with `cleanUrls`, so its links look like `/guide/ios`. The S3 website endpoint only serves `guide/ios.html`, so a CloudFront Function, `sdk-sellwild-clean-urls`, first sends any request for `sdk.sellwild.com` to the same path and query on `docs.sellwild.com` (301), then adds `.html` to any path whose last part has no dot, and redirects `/guide` and `/web` to `/guide/` and `/web/`. It runs on viewer requests for the default behaviour. Its source is `docs-site/infra/clean-urls.js`; run the commands below from `docs-site`.

To change it, edit the file, then update and publish the function. The local AWS CLI v2.0 has no CloudFront Functions commands; use a current CLI or boto3:

```bash
aws cloudfront describe-function --name sdk-sellwild-clean-urls   # note the ETag
aws cloudfront update-function --name sdk-sellwild-clean-urls --if-match <ETag> \
  --function-config '{"Comment":"Docs site: sdk.sellwild.com to docs.sellwild.com, add .html to extensionless paths","Runtime":"cloudfront-js-2.0"}' \
  --function-code fileb://infra/clean-urls.js
aws cloudfront test-function --name sdk-sellwild-clean-urls --if-match <new ETag> --event-object fileb://<event>.json
aws cloudfront publish-function --name sdk-sellwild-clean-urls --if-match <new ETag>
```

To turn it off, remove the function association from the distribution's default cache behaviour. `sdk.sellwild.com` then serves the site again instead of redirecting, and `.html` addresses keep working either way.

## One-liner

```bash
npm run build && \
aws s3 sync .vitepress/dist/ s3://sdk.sellwild.com/ --cache-control "max-age=3600,public" --delete && \
aws cloudfront create-invalidation --distribution-id E2I8MYVEM6ZX5R --paths "/*"
```

## Infrastructure

| Resource | Value |
|---|---|
| S3 Bucket | `sdk.sellwild.com` |
| CloudFront Distribution | `E2I8MYVEM6ZX5R` |
| CloudFront Function | `sdk-sellwild-clean-urls` (viewer request), source `docs-site/infra/clean-urls.js` |
| CloudFront Domain | `d3dsg4mdklzb65.cloudfront.net` |
| ACM Certificate (old, unused) | `arn:aws:acm:us-east-1:457870823482:certificate/98b905b8-c410-4280-b3b9-c32aa5b0dc8a` |
| Route53 Zone | `Z3G3982AWLHGHP` (sellwild.com) |
| Aliases | `docs.sellwild.com` (the site), `sdk.sellwild.com` (redirects) |
| Certificate in use | The `*.sellwild.com` wildcard, `arn:aws:acm:us-east-1:457870823482:certificate/451b15b8-7eff-4830-bfaf-b4cecba64382`, since 2026-12-21. The certificate above is no longer attached |
| DNS | `docs.sellwild.com`: Route 53 alias A and AAAA → CloudFront. `sdk.sellwild.com`: CNAME → CloudFront |

## Local Development

```bash
cd docs-site
npm install
npm run dev
```

Runs at `http://localhost:5173` with hot reload.

---

## Android SDK (Maven)

The Android SDK is published as an AAR to a self-hosted Maven repository at https://maven.sellwild.com/releases.

### Prerequisites

- Android Studio with SDK platform 35 and build tools
- AWS CLI configured

### Build and Publish

```bash
cd android
./gradlew publishReleasePublicationToMavenLocal
```

This outputs the AAR, POM and Gradle module to `~/.m2/repository/com/sellwild/sdk/<version>/`. The full release procedure (version bump, upload, metadata, verification) is in [RELEASING.md](../RELEASING.md).

### Deploy to S3

```bash
aws s3 sync ~/.m2/repository/com/sellwild/ s3://maven.sellwild.com/releases/com/sellwild/ \
  --cache-control "max-age=86400,public"
```

### Invalidate CloudFront Cache

```bash
aws cloudfront create-invalidation \
  --distribution-id E16P8KJDWTNW2W \
  --paths "/*"
```

### One-liner

```bash
cd android && \
./gradlew publishReleasePublicationToMavenLocal && \
aws s3 sync ~/.m2/repository/com/sellwild/ s3://maven.sellwild.com/releases/com/sellwild/ --cache-control "max-age=86400,public" && \
aws cloudfront create-invalidation --distribution-id E16P8KJDWTNW2W --paths "/*"
```

### Infrastructure

| Resource | Value |
|---|---|
| S3 Bucket | `maven.sellwild.com` |
| CloudFront Distribution | `E16P8KJDWTNW2W` |
| CloudFront Domain | `d1ey29h6mr9765.cloudfront.net` |
| ACM Certificate | `arn:aws:acm:us-east-1:457870823482:certificate/689f47f8-081d-423b-a427-f6c454e4d4c6` |
| Route53 Zone | `Z3G3982AWLHGHP` (sellwild.com) |
| DNS | `maven.sellwild.com` CNAME → CloudFront |
| Maven Coordinates | `com.sellwild:sdk:<version>` (latest: 1.12.1) |
| Also hosted | `com.sellwild:PrebidMobile-*` / `omsdk-android` (Prebid fork), `com.boltive:boltive-sdk` (Boltive mirror) |

---

## npm Packages

Published to npmjs.com under the `@sellwild` org.

```bash
cd core && npm publish --access public
cd react-native && npm publish --access public
```

Publish `@sellwild/sdk-core` **before** `@sellwild/react-native-sdk`, because RN loads core APIs at startup. Publishing requires `npm login` and 2FA. npm only accepts a **security key** (Touch ID or a passkey) for new 2FA: `npm publish` prints an auth link, and you approve it in the browser. Publishers: `rphansen91`, `nsp37`.

| Package | Registry |
|---|---|
| `@sellwild/sdk-core` | [npmjs.com](https://www.npmjs.com/package/@sellwild/sdk-core) |
| `@sellwild/react-native-sdk` | [npmjs.com](https://www.npmjs.com/package/@sellwild/react-native-sdk) |

---

## iOS SDK (CocoaPods)

CocoaPods trunk became read-only on 2026-12-02 and takes no new versions; 1.9.0 is the last SellwildSDK on trunk. From 1.10.0 there is no publish step: the git tag is the release, and CocoaPods users install from it:

```ruby
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.12.1'
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
```

See [RELEASING.md](../RELEASING.md) for the release and verification steps.

| Resource | Value |
|---|---|
| Pod | [SellwildSDK](https://cocoapods.org/pods/SellwildSDK) |
| Trunk Owners | The SDK maintainers (`pod trunk info SellwildSDK` lists them) |
