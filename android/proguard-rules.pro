# The rules for the SDK's own release build (build.gradle.kts, isMinifyEnabled): what R8 may not
# remove or rename in the AAR. An app that shrinks its code gets consumer-rules.pro instead.
#
# Every other class, and every private member, gets a short made-up name. To read a stack trace
# from a released SDK: release/README.md.

# Compilers read these: Kotlin's notes (suspend, default values, null safety), generic types,
# nested classes, annotations and thrown exceptions.
-keepattributes RuntimeVisibleAnnotations,RuntimeInvisibleAnnotations,RuntimeVisibleParameterAnnotations,RuntimeInvisibleParameterAnnotations,RuntimeVisibleTypeAnnotations,RuntimeInvisibleTypeAnnotations,AnnotationDefault,Signature,InnerClasses,EnclosingMethod,Exceptions
-keep class kotlin.Metadata { *; }

# Line numbers for our failure reports, without our file names.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SDK

# Reports know our code by its package (ExitReasons), and name an error by its class.
-keeppackagenames com.sellwild.sdk.**
-keepnames class com.sellwild.sdk.** extends java.lang.Throwable

# No two names that differ only in case: tools that unzip the library on a Mac would lose one.
-dontusemixedcaseclassnames

# What an app can call: each public class, and nothing else. PublicApiRulesTest holds this list to
# the source and prints the right one when it is not.
-keep class com.sellwild.sdk.AdSize { public protected *; }
-keep class com.sellwild.sdk.AppnexusConfig { public protected *; }
-keep class com.sellwild.sdk.IxConfig { public protected *; }
-keep class com.sellwild.sdk.OpenxConfig { public protected *; }
-keep class com.sellwild.sdk.PrebidServerConfig { public protected *; }
-keep class com.sellwild.sdk.PubmaticConfig { public protected *; }
-keep class com.sellwild.sdk.SellwildAPIClient { public protected *; }
-keep class com.sellwild.sdk.SellwildAdSizes { public protected *; }
-keep class com.sellwild.sdk.SellwildAdSizes$Size { public protected *; }
-keep class com.sellwild.sdk.SellwildAdStack { public protected *; }
-keep class com.sellwild.sdk.SellwildAdStack$Companion { public protected *; }
-keep class com.sellwild.sdk.SellwildAdView { public protected *; }
-keep class com.sellwild.sdk.SellwildAdView$Companion { public protected *; }
-keep class com.sellwild.sdk.SellwildAdView$Listener { public protected *; }
-keep class com.sellwild.sdk.SellwildAdView$Listener$DefaultImpls { public protected *; }
-keep class com.sellwild.sdk.SellwildColorMode { public protected *; }
-keep class com.sellwild.sdk.SellwildConfig { public protected *; }
-keep class com.sellwild.sdk.SellwildConfig$Companion { public protected *; }
-keep class com.sellwild.sdk.SellwildEid { public protected *; }
-keep class com.sellwild.sdk.SellwildEidUid { public protected *; }
-keep class com.sellwild.sdk.SellwildEvent { public protected *; }
-keep class com.sellwild.sdk.SellwildEventQueue { public protected *; }
-keep class com.sellwild.sdk.SellwildEventQueue$Companion { public protected *; }
-keep class com.sellwild.sdk.SellwildEvents { public protected *; }
-keep class com.sellwild.sdk.SellwildException { public protected *; }
-keep class com.sellwild.sdk.SellwildFeedKt { public protected *; }
-keep class com.sellwild.sdk.SellwildFeedView { public protected *; }
-keep class com.sellwild.sdk.SellwildFeedView$Companion { public protected *; }
-keep class com.sellwild.sdk.SellwildFeedView$Listener { public protected *; }
-keep class com.sellwild.sdk.SellwildFeedView$Listener$DefaultImpls { public protected *; }
-keep class com.sellwild.sdk.SellwildFirstAdViewedGuard { public protected *; }
-keep class com.sellwild.sdk.SellwildGeo { public protected *; }
-keep class com.sellwild.sdk.SellwildGeo$Companion { public protected *; }
-keep class com.sellwild.sdk.SellwildGeoStore { public protected *; }
-keep class com.sellwild.sdk.SellwildGpid { public protected *; }
-keep class com.sellwild.sdk.SellwildGrowthCode { public protected *; }
-keep class com.sellwild.sdk.SellwildGrowthCode$Settings { public protected *; }
-keep class com.sellwild.sdk.SellwildGrowthCodeConfig { public protected *; }
-keep class com.sellwild.sdk.SellwildListing { public protected *; }
-keep class com.sellwild.sdk.SellwildListingsResponse { public protected *; }
-keep class com.sellwild.sdk.SellwildLocalizedListings { public protected *; }
-keep class com.sellwild.sdk.SellwildLocalizedListings$Integration { public protected *; }
-keep class com.sellwild.sdk.SellwildLocalizedListingsConfig { public protected *; }
-keep class com.sellwild.sdk.SellwildNativeAdView { public protected *; }
-keep class com.sellwild.sdk.SellwildPhoto { public protected *; }
-keep class com.sellwild.sdk.SellwildPrebidMobile { public protected *; }
-keep class com.sellwild.sdk.SellwildSDK { public protected *; }
-keep class com.sellwild.sdk.SellwildUser { public protected *; }
-keep class com.sellwild.sdk.SellwildWebViewCompat { public protected *; }
-keep class com.sellwild.sdk.WaterfallPartnerConfig { public protected *; }
-keep class com.sellwild.sdk.failures.SellwildFailureCode { public protected *; }
-keep class com.sellwild.sdk.failures.SellwildFailureComponent { public protected *; }
-keep class com.sellwild.sdk.failures.SellwildFailureContext { public protected *; }
-keep class com.sellwild.sdk.failures.SellwildFailureSeverity { public protected *; }
-keep class com.sellwild.sdk.failures.SellwildFailures { public protected *; }
-keep class com.sellwild.sdk.failures.SellwildLog { public protected *; }
