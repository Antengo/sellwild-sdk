#import <React/RCTBridgeModule.h>

// Exposes the Swift SellwildRNModule to React Native. Method signatures must
// match the @objc selectors in SellwildRNModule.swift.
@interface RCT_EXTERN_MODULE(SellwildRNModule, NSObject)

RCT_EXTERN_METHOD(setGeo:(NSDictionary *)geo)
RCT_EXTERN_METHOD(setExternalUserIds:(NSArray *)eids)
RCT_EXTERN_METHOD(prewarm:(NSDictionary *)config)
RCT_EXTERN_METHOD(remoteConfigJson:(NSString *)partnerCode
                  slug:(NSString *)slug
                  timeoutMs:(double)timeoutMs
                  useCachedConfigFirst:(BOOL)useCachedConfigFirst
                  resolver:(RCTPromiseResolveBlock)resolve
                  rejecter:(RCTPromiseRejectBlock)reject)
RCT_EXTERN_METHOD(mayLinkInstallId:(RCTPromiseResolveBlock)resolve
                  rejecter:(RCTPromiseRejectBlock)reject)
RCT_EXTERN_METHOD(clearRemoteConfigCache)

@end
