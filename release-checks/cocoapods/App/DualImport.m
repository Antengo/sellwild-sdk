#import "DualImport.h"
@import CoreGraphics;
@import PrebidMobile;
@import SellwildPrebidSDK;

@implementation DualImport
+ (NSString *)describe {
    // Upstream PrebidMobile types
    Targeting *upTargeting = [Targeting shared];
    BannerAdUnit *upUnit = [[BannerAdUnit alloc] initWithConfigId:@"up" size:CGSizeMake(320, 50)];
    Class upPrebid = [Prebid class];
    // Sellwild namespace-shaded fork types
    SWPBTargeting *swTargeting = [SWPBTargeting shared];
    SWPBBannerAdUnit *swUnit = [[SWPBBannerAdUnit alloc] initWithConfigId:@"sw" size:CGSizeMake(320, 50)];
    Class swPrebid = [SellwildPrebid class];
    return [NSString stringWithFormat:@"%@ %@ %@ | %@ %@ %@",
            NSStringFromClass([upTargeting class]), NSStringFromClass([upUnit class]), NSStringFromClass(upPrebid),
            NSStringFromClass([swTargeting class]), NSStringFromClass([swUnit class]), NSStringFromClass(swPrebid)];
}
@end
