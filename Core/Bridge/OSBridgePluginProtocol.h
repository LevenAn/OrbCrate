#import <UIKit/UIKit.h>

@class OSAppManifest;

NS_ASSUME_NONNULL_BEGIN
typedef void (^OSBridgeCompletion)(id _Nullable result, NSString * _Nullable errorMessage);

@interface OSBridgeContext : NSObject
@property (nonatomic, strong, readonly) OSAppManifest *manifest;
@property (nonatomic, weak, readonly, nullable) UIViewController *presenter;
- (instancetype)initWithManifest:(OSAppManifest *)manifest presenter:(UIViewController *)presenter;
@end

@protocol OSBridgePluginProtocol <NSObject>
@property (nonatomic, copy, readonly) NSString *moduleName;
- (void)handleAction:(NSString *)action
              params:(NSDictionary *)params
             context:(OSBridgeContext *)context
          completion:(OSBridgeCompletion)completion;
@optional
/// Stops transient work on the main queue. Implementations may accept new work after cancellation.
- (void)cancelPendingOperations;
@end
NS_ASSUME_NONNULL_END
