#import <UIKit/UIKit.h>

@class OSAIConfiguration;

NS_ASSUME_NONNULL_BEGIN

@interface OSAISettingsViewController : UIViewController
- (instancetype)initWithConfiguration:(OSAIConfiguration *)configuration NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
