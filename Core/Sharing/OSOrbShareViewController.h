#import <UIKit/UIKit.h>

@class OSAppManifest;

NS_ASSUME_NONNULL_BEGIN
@interface OSOrbShareViewController : UIViewController
- (instancetype)initWithManifest:(OSAppManifest *)manifest;
- (instancetype)initWithReceiveHandler:(void (^)(NSData *package))handler;
@end
NS_ASSUME_NONNULL_END
