#import <UIKit/UIKit.h>
@class OSAppManifest;

@interface OSSandboxViewController : UIViewController
- (instancetype)initWithManifest:(OSAppManifest *)manifest remix:(void (^)(OSAppManifest *))remix;
@end
