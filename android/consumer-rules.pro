# Consumer ProGuard rules — these are bundled into the AAR and applied automatically
# to any app that depends on the Sellwild SDK.

# Keep @JavascriptInterface methods app-wide. Not widget-only: the ad SDKs'
# creative WebViews (e.g. Prebid's MRAID bridge, com.sellwild.prebid...
# BaseJSInterface) are called only from JS, and R8 would strip them.
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}

# Keep the public model classes used in listener callbacks
-keep public class com.sellwild.sdk.SellwildListing { *; }
-keep public class com.sellwild.sdk.SellwildPhoto { *; }
-keep public class com.sellwild.sdk.SellwildConfig { *; }
-keep public enum com.sellwild.sdk.AdSize { *; }

# Boltive ad-quality SDK ships no consumer rules and is already obfuscated;
# keep it intact so app-level R8 can't strip or rename what it reflects on.
-keep class com.boltive.** { *; }
-dontwarn com.boltive.**

# Failure reports name the SDK's own classes and methods, and a renamed frame names
# nobody (contracts/FAILURES.md 18.2). Names only: R8 still removes what the app does not use.
-keepnames class com.sellwild.** { *; }
