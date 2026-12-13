#import "OSBridgeHub.h"
#import "OSAppManifest.h"
#import "OSDevicePlugin.h"
#import "OSHealthPlugin.h"
#import "OSNetworkPlugin.h"
#import "OSStoragePlugin.h"
#import "OSAlarmPlugin.h"
#import "OSBluetoothPlugin.h"
#import "OSCardsPlugin.h"
#import "OSEventPlugin.h"
#import "OSMailPlugin.h"
#import "OSMediaPlugin.h"
#import "OSMotionPlugin.h"
#import "OSWebSocketPlugin.h"

static NSMutableOrderedSet<Class> *OSPluginClasses(void) {
    static NSMutableOrderedSet<Class> *classes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        classes = [NSMutableOrderedSet orderedSetWithArray:
            @[OSStoragePlugin.class, OSNetworkPlugin.class, OSHTTPSPlugin.class, OSDevicePlugin.class, OSHealthPlugin.class,
              OSAlarmPlugin.class, OSBluetoothPlugin.class, OSCardsPlugin.class, OSCalendarPlugin.class,
              OSRemindersPlugin.class, OSMailPlugin.class, OSPhotosPlugin.class, OSCameraPlugin.class,
              OSMotionPlugin.class, OSWebSocketPlugin.class]];
    });
    return classes;
}

@implementation OSBridgeContext
- (instancetype)initWithManifest:(OSAppManifest *)manifest presenter:(UIViewController *)presenter {
    if ((self = [super init])) {
        _manifest = manifest;
        _presenter = presenter;
    }
    return self;
}
@end

@implementation OSBridgeHub {
    OSBridgeContext *_context;
    NSURL *_documentURL;
    NSMutableDictionary<NSString *, id<OSBridgePluginProtocol>> *_plugins;
    NSSet<NSString *> *_grantedModules;
    NSMutableDictionary<NSString *, NSNumber *> *_permissionVersions;
    NSUInteger _inFlight;
}

+ (void)registerPluginClass:(Class<OSBridgePluginProtocol>)pluginClass {
    NSMutableOrderedSet<Class> *classes = OSPluginClasses();
    @synchronized (classes) {
        [classes addObject:pluginClass];
    }
}

+ (NSDictionary<NSString *, NSString *> *)builtInModuleLabels {
    return @{@"storage": @"本地存储", @"net": @"公共 API", @"https": @"受控 HTTPS", @"device": @"系统交互",
             @"health": @"健康数据", @"photos": @"选择照片", @"camera": @"拍照",
             @"calendar": @"添加日历事项", @"reminders": @"添加提醒事项", @"cards": @"卡片与分享",
             @"mail": @"撰写邮件", @"motion": @"陀螺仪", @"bluetooth": @"蓝牙设备",
             @"websocket": @"WebSocket", @"alarm": @"定时通知"};
}

- (instancetype)initWithContext:(OSBridgeContext *)context documentURL:(NSURL *)documentURL {
    if ((self = [super init])) {
        _context = context;
        _documentURL = [documentURL copy];
        _plugins = [NSMutableDictionary dictionary];
        _grantedModules = [NSSet set];
        _permissionVersions = [NSMutableDictionary dictionary];
        NSArray<Class> *snapshot;
        NSMutableOrderedSet<Class> *classes = OSPluginClasses();
        @synchronized (classes) {
            snapshot = [classes.array copy];
        }
        for (Class pluginClass in snapshot) {
            [self registerPlugin:[[pluginClass alloc] init]];
        }
    }
    return self;
}

- (void)registerPlugin:(id<OSBridgePluginProtocol>)plugin {
    _plugins[plugin.moduleName] = plugin;
}

- (void)setGrantedModules:(NSSet<NSString *> *)modules {
    NSMutableSet *revoked = [_grantedModules mutableCopy];
    [revoked minusSet:modules];
    _grantedModules = [modules copy];
    for (NSString *module in revoked) {
        _permissionVersions[module] = @(_permissionVersions[module].unsignedIntegerValue + 1);
        id<OSBridgePluginProtocol> plugin = _plugins[module];
        if ([plugin respondsToSelector:@selector(cancelPendingOperations)]) [plugin cancelPendingOperations];
    }
}

- (void)cancelPendingOperations {
    for (id<OSBridgePluginProtocol> plugin in _plugins.allValues) {
        if ([plugin respondsToSelector:@selector(cancelPendingOperations)]) [plugin cancelPendingOperations];
    }
}

- (void)userContentController:(WKUserContentController *)controller
     didReceiveScriptMessage:(WKScriptMessage *)message
                replyHandler:(void (^)(id, NSString *))replyHandler {
    // The app-owned scheme handler only serves this URL. A custom scheme can have an opaque security origin.
    if (!message.frameInfo.isMainFrame || ![message.frameInfo.request.URL isEqual:_documentURL]) {
        replyHandler(nil, @"来源无效");
        return;
    }
    NSDictionary *body = [message.body isKindOfClass:NSDictionary.class] ? message.body : nil;
    if ([message.name isEqualToString:@"orbView"]) {
        NSString *event = body[@"event"];
        NSDictionary *payload = body[@"payload"];
        if (!self.viewEventHandler || ![event isKindOfClass:NSString.class] ||
            ![payload isKindOfClass:NSDictionary.class]) {
            replyHandler(nil, @"页面事件无效");
            return;
        }
        self.viewEventHandler(event, payload, replyHandler);
        return;
    }
    if (![message.name isEqualToString:@"orbBridge"] || self.viewEventHandler) {
        replyHandler(nil, @"此页面没有原生插件入口");
        return;
    }
    if (!body || ![NSJSONSerialization isValidJSONObject:body] ||
        [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL].length > 128 * 1024) {
        replyHandler(nil, @"请求参数无效或超出大小限制");
        return;
    }
    [self invokeModule:body[@"module"] action:body[@"action"] params:body[@"params"] completion:replyHandler];
}

- (void)invokeModule:(NSString *)module action:(NSString *)action
              params:(NSDictionary *)params completion:(OSBridgeCompletion)completion {
    if (![module isKindOfClass:NSString.class] || ![action isKindOfClass:NSString.class] ||
        !module.length || module.length > 80 || !action.length || action.length > 80 ||
        ![params isKindOfClass:NSDictionary.class]) {
        completion(nil, @"请求参数无效");
        return;
    }
    id<OSBridgePluginProtocol> plugin = _plugins[module];
    if (!plugin || ![_context.manifest.permissions containsObject:module] || ![_grantedModules containsObject:module]) {
        completion(nil, @"请从原生菜单检查此卡片的能力权限");
        return;
    }
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        completion(nil, @"卡片回到前台后才能调用原生能力");
        return;
    }
    if (_inFlight >= 12) {
        completion(nil, @"请求过多，请稍后重试");
        return;
    }
    _inFlight++;
    NSUInteger permissionVersion = _permissionVersions[module].unsignedIntegerValue;
    __weak typeof(self) weakSelf = self;
    __block OSBridgeCompletion pendingReply = [completion copy];
    OSBridgeCompletion finish = ^(id result, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            void (^reply)(id, NSString *) = pendingReply;
            if (!reply) return;
            pendingReply = nil;
            typeof(self) hub = weakSelf;
            if (!hub) {
                reply(nil, @"卡片已关闭");
                return;
            }
            hub->_inFlight--;
            if (hub->_permissionVersions[module].unsignedIntegerValue != permissionVersion) {
                reply(nil, @"权限已关闭");
                return;
            }
            reply(error ? nil : (result ?: NSNull.null), error);
        });
    };
    [plugin handleAction:action params:params context:_context completion:finish];
    static NSSet<NSString *> *interactiveModules;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        interactiveModules = [NSSet setWithArray:@[@"photos", @"camera", @"calendar", @"reminders", @"mail", @"alarm", @"device", @"health"]];
    });
    int64_t timeout = [interactiveModules containsObject:module] ? 120 : 45;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, timeout * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!pendingReply) return;
        finish(nil, @"原生请求超时，请重试");
        typeof(self) hub = weakSelf;
        if (!hub || hub->_permissionVersions[module].unsignedIntegerValue != permissionVersion) return;
        id<OSBridgePluginProtocol> current = hub->_plugins[module];
        if ([current respondsToSelector:@selector(cancelPendingOperations)]) [current cancelPendingOperations];
    });
}
@end
