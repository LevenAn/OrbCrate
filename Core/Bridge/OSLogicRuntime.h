#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
typedef void (^OSLogicCompletion)(id _Nullable result, NSString * _Nullable errorMessage);
typedef void (^OSLogicInvocation)(NSString *module, NSString *action, NSDictionary *params, OSLogicCompletion completion);

/// Main-thread lifecycle API. JavaScriptCore runs on its own serial queue.
@interface OSLogicRuntime : NSObject
- (instancetype)initWithSource:(NSString *)source invocation:(OSLogicInvocation)invocation;
- (void)dispatchEvent:(NSString *)event payload:(NSDictionary *)payload completion:(OSLogicCompletion)completion;
- (void)invalidate;
@end
NS_ASSUME_NONNULL_END
