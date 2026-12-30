#import "PatanBridge.h"
#import <dlfcn.h>

// 試験モード（assessment mode）のための非公開 API。macOS の更新でなくなっても起動できるよう、
// リンクせずに実行時に探す。
@protocol PTNConfiguration
- (instancetype)initWithAllowedSystemItems:(NSArray *)items allowedBundleIdentifiers:(NSArray *)bundleIDs;
@end

@protocol PTNAssertion
- (void)activateWithConfiguration:(id)configuration completionHandler:(void (^)(NSError *))handler;
- (void)invalidate;
@end

static Class configurationClass, assertionClass;

BOOL PTNRestrictionIsAvailable(void) {
    static BOOL available;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_LAZY | RTLD_LOCAL);
        configurationClass = NSClassFromString(@"MBAssessmentModeConfiguration");
        assertionClass = NSClassFromString(@"MBAssessmentModeAssertion");
        available = [configurationClass instancesRespondToSelector:@selector(initWithAllowedSystemItems:allowedBundleIdentifiers:)]
            && [assertionClass instancesRespondToSelector:@selector(activateWithConfiguration:completionHandler:)]
            && [assertionClass instancesRespondToSelector:@selector(invalidate)];
    });
    return available;
}

id PTNRestrictionBegin(NSArray<NSNumber *> *systemItems, NSArray<NSString *> *bundleIDs,
                       void (^completion)(NSError *_Nullable)) {
    if (!PTNRestrictionIsAvailable()) return nil;
    @try {
        id configuration = [(id<PTNConfiguration>)[configurationClass alloc]
            initWithAllowedSystemItems:systemItems allowedBundleIdentifiers:bundleIDs];
        id<PTNAssertion> assertion = [[assertionClass alloc] init];
        if (!configuration || !assertion) return nil;
        [assertion activateWithConfiguration:configuration completionHandler:completion];
        return assertion;
    } @catch (NSException *exception) {
        NSLog(@"Patan: メニューバーの表示制限を始められません: %@", exception);
        return nil;
    }
}

void PTNRestrictionEnd(id restriction) {
    @try {
        [(id<PTNAssertion>)restriction invalidate];
    } @catch (NSException *exception) {
        NSLog(@"Patan: メニューバーの表示制限を解除できません: %@", exception);
    }
}
