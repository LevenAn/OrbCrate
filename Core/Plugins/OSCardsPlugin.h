#import "OSBridgePluginProtocol.h"

@protocol OSCardSharing <NSObject>
- (void)presentCardShareWithCompletion:(OSBridgeCompletion _Nullable)completion;
@end

@interface OSCardsPlugin : NSObject <OSBridgePluginProtocol>
@end
