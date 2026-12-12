Pod::Spec.new do |s|
  s.name             = 'SellwildSDK'
  s.version          = '1.10.1'
  s.summary          = 'Sellwild mobile advertising SDK for iOS'
  s.description      = <<-DESC
    SellwildSDK provides native iOS components for embedding
    Sellwild marketplace listings and ad units in mobile apps.
    Banner ads run a native Prebid Mobile auction and render
    in a GAMBannerView — no WebView in the ad path.
  DESC

  s.homepage         = 'https://github.com/Antengo/sellwild-sdk'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = { 'Sellwild' => 'sdk@sellwild.com' }
  s.source           = { :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => s.version.to_s }

  s.ios.deployment_target = '15.0'
  s.swift_version = '5.5'

  # Required because GMA + UMP ship as static binaries; consumers should add
  # `use_frameworks! :linkage => :static` to their Podfile (or rely on this
  # static_framework flag to satisfy the transitive constraint).
  s.static_framework = true

  s.source_files = 'ios/Sources/SellwildSDK/**/*.swift'
  s.frameworks = 'UIKit', 'WebKit', 'Foundation'

  # Native ad stack — required, not optional.
  # SellwildAdView runs a Prebid Mobile auction and renders in a GAMBannerView.
  # Marketplace listings render natively (SellwildFeedView). WebKit is linked
  # only so SellwildAdAudioGuard can reach the ad SDK's own creative WKWebViews.
  #
  # SellwildPrebid is our namespace-shaded fork of Prebid Mobile SDK. This
  # allows Sellwild ads to coexist with a partner's own Prebid implementation
  # without singleton conflicts (SellwildPrebid.shared vs Prebid.shared).
  s.dependency 'SellwildPrebid', '1.5.0'
  s.dependency 'SellwildPrebidGAMEventHandlers', '1.5.0'
  s.dependency 'Google-Mobile-Ads-SDK', '>= 12.0', '< 14.0'
  # Boltive ad-quality monitor. Dormant unless MOBILE_BOLTIVE_ENABLED is on.
  # A range, not an exact pin, so a partner that already has the Boltive pod
  # resolves to one shared copy instead of failing pod install. Keep the floor
  # in step with the Package.swift binaryTarget.
  s.dependency 'Boltive', '>= 1.3.12', '< 2.0'
end
