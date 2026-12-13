#import <WebKit/WebKit.h>
#import "OSBridgePluginProtocol.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^OSBridgeViewEventHandler)(NSString *event, NSDictionary *payload, OSBridgeCompletion completion);

@interface OSBridgeHub : NSObject <WKScriptMessageHandlerWithReply>
@property (nonatomic, copy, nullable) OSBridgeViewEventHandler viewEventHandler;
+ (void)registerPluginClass:(Class<OSBridgePluginProtocol>)pluginClass;
+ (NSDictionary<NSString *, NSString *> *)builtInModuleLabels;
- (instancetype)initWithContext:(OSBridgeContext *)context documentURL:(NSURL *)documentURL;
- (void)registerPlugin:(id<OSBridgePluginProtocol>)plugin;
- (void)setGrantedModules:(NSSet<NSString *> *)modules;
- (void)cancelPendingOperations;
/// Main-thread dispatch for JSON parameters validated by the calling runtime.
- (void)invokeModule:(NSString *)module action:(NSString *)action
              params:(NSDictionary *)params completion:(OSBridgeCompletion)completion;
@end

NS_ASSUME_NONNULL_END
