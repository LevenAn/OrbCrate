#import "OSBridgePluginProtocol.h"

@interface OSNetworkPlugin : NSObject <OSBridgePluginProtocol>
@end

@interface OSHTTPSPlugin : OSNetworkPlugin
@end
