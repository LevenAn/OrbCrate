#import "OSCardsPlugin.h"
#import "OSAppManifest.h"

@implementation OSCardsPlugin

- (NSString *)moduleName { return @"cards"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    if ([action isEqualToString:@"getCurrent"]) {
        OSAppManifest *manifest = context.manifest;
        completion(@{@"appId": manifest.appId, @"title": manifest.title, @"icon": manifest.icon,
                     @"createdAtMs": @(manifest.createdAt.timeIntervalSince1970 * 1000)}, nil);
        return;
    }
    UIViewController<OSCardSharing> *presenter = (UIViewController<OSCardSharing> *)context.presenter;
    if (![action isEqualToString:@"share"] || ![presenter conformsToProtocol:@protocol(OSCardSharing)]) {
        completion(nil, @"当前卡片不支持此操作");
        return;
    }
    [presenter presentCardShareWithCompletion:completion];
}
@end
