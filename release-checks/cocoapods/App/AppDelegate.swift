import UIKit
import SellwildSDK

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let adViewType: SellwildAdView.Type = SellwildAdView.self
        let configType: SellwildConfig.Type = SellwildConfig.self
        print("SellwildSDK \(SellwildSDK.sdkVersion) \(adViewType) \(configType) \(DualImport.describe())")
        return true
    }
}
