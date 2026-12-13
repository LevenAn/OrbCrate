#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
typedef void (^OSCardGenerationCompletion)(NSString * _Nullable title, NSString * _Nullable html, NSError * _Nullable error);
typedef void (^OSCardGenerator)(NSString *prompt, OSCardGenerationCompletion completion);

@interface OSWorkspaceViewController : UIViewController
@property (nonatomic, copy, nullable) OSCardGenerator generateCard;
- (void)openOrbPackageAtURL:(NSURL *)url;
@end
NS_ASSUME_NONNULL_END
