#import "OSSandboxViewController.h"
#import "OSAppManifest.h"
#import "OSBridgeHub.h"
#import "OSLogicRuntime.h"
#import "OSCardsPlugin.h"
#import "OSOrbShareViewController.h"

@interface OSCardDocument : NSObject <WKURLSchemeHandler>
@property (nonatomic, copy) NSData *data;
@property (nonatomic, copy) NSURL *url;
@end

@implementation OSCardDocument
- (void)webView:(WKWebView *)view startURLSchemeTask:(id<WKURLSchemeTask>)task {
    if (![task.request.URL isEqual:self.url]) {
        [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorResourceUnavailable userInfo:nil]];
        return;
    }
    NSURLResponse *response = [[NSURLResponse alloc] initWithURL:self.url MIMEType:@"text/html"
        expectedContentLength:self.data.length textEncodingName:@"UTF-8"];
    [task didReceiveResponse:response];
    [task didReceiveData:self.data];
    [task didFinish];
}
- (void)webView:(WKWebView *)view stopURLSchemeTask:(id<WKURLSchemeTask>)task {}
@end

@interface OSSandboxViewController () <WKNavigationDelegate, WKUIDelegate, OSCardSharing>
@end

@implementation OSSandboxViewController {
    OSAppManifest *_manifest;
    void (^_remix)(OSAppManifest *);
    OSBridgeHub *_hub;
    OSLogicRuntime *_logicRuntime;
    NSString *_logicSource;
    NSString *_scriptHandlerName;
    WKWebView *_web;
    NSURL *_cardURL;
    UILabel *_status;
    NSMutableSet<NSString *> *_grants;
    BOOL _allowInitialNavigation;
    BOOL _stopped;
}

- (instancetype)initWithManifest:(OSAppManifest *)manifest remix:(void (^)(OSAppManifest *))remix {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _manifest = manifest;
        _remix = [remix copy];
    }
    return self;
}

- (NSString *)grantKey {
    return [@"OrbGrants." stringByAppendingString:_manifest.appId];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _manifest.title;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭"
        style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    NSArray *previous = [NSUserDefaults.standardUserDefaults arrayForKey:self.grantKey];
    NSArray *defaults = @[@"storage", @"net"];
    _grants = [NSMutableSet setWithArray:previous ?: defaults];
    [_grants intersectSet:[NSSet setWithArray:_manifest.permissions]];
    [self updateMenu];

    _status = [UILabel new];
    _status.text = @"正在打开卡片";
    _status.textAlignment = NSTextAlignmentCenter;
    _status.numberOfLines = 0;
    _status.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_status];
    [NSLayoutConstraint activateConstraints:@[
        [_status.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [_status.leadingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.leadingAnchor],
        [_status.trailingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.trailingAnchor]
    ]];

    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    config.dataDetectorTypes = WKDataDetectorTypeNone;

    OSCardDocument *document = [OSCardDocument new];
    _cardURL = [NSURL URLWithString:[NSString stringWithFormat:@"orb-card://%@/index.html", _manifest.appId.lowercaseString]];
    document.url = _cardURL;
    NSString *policy = @"<!doctype html><meta charset='utf-8'><meta http-equiv='Content-Security-Policy' "
        "content=\"default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
        "img-src data:; font-src data:; form-action 'none'; base-uri 'none'\">";
    document.data = [[policy stringByAppendingString:_manifest.htmlContent] dataUsingEncoding:NSUTF8StringEncoding];
    [config setURLSchemeHandler:document forURLScheme:@"orb-card"];

    BOOL split = _manifest.logicResource != nil;
    NSURL *sdkURL = [NSBundle.mainBundle URLForResource:split ? @"OSInjectedViewSDK" : @"OSInjectedSDK"
                                         withExtension:@"js"];
    NSString *sdk = sdkURL ? [NSString stringWithContentsOfURL:sdkURL encoding:NSUTF8StringEncoding error:NULL] : nil;
    if (!sdk.length) {
        _status.text = @"应用包缺少 OrbBridge SDK";
        return;
    }
    config.userContentController = [WKUserContentController new];
    OSBridgeContext *context = [[OSBridgeContext alloc] initWithManifest:_manifest presenter:self];
    _hub = [[OSBridgeHub alloc] initWithContext:context documentURL:_cardURL];
    [_hub setGrantedModules:_grants];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(cardDidEnterBackground:)
                                               name:UISceneDidEnterBackgroundNotification object:nil];
    if (split) {
        NSURL *url = [NSBundle.mainBundle URLForResource:_manifest.logicResource withExtension:@"js"];
        _logicSource = url ? [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL] : nil;
        if (!_logicSource.length) {
            _status.text = @"应用包缺少卡片业务脚本";
            return;
        }
        __weak OSBridgeHub *weakHub = _hub;
        _logicRuntime = [[OSLogicRuntime alloc] initWithSource:_logicSource
            invocation:^(NSString *module, NSString *action, NSDictionary *params, OSLogicCompletion completion) {
                OSBridgeHub *hub = weakHub;
                if (hub) [hub invokeModule:module action:action params:params completion:completion];
                else completion(nil, @"卡片已关闭");
            }];
        __weak OSLogicRuntime *weakRuntime = _logicRuntime;
        _hub.viewEventHandler = ^(NSString *event, NSDictionary *payload, OSBridgeCompletion completion) {
            OSLogicRuntime *runtime = weakRuntime;
            if (runtime) [runtime dispatchEvent:event payload:payload completion:completion];
            else completion(nil, @"卡片已关闭");
        };
    }
    _scriptHandlerName = split ? @"orbView" : @"orbBridge";
    [config.userContentController addScriptMessageHandlerWithReply:_hub contentWorld:WKContentWorld.pageWorld name:_scriptHandlerName];
    [config.userContentController addUserScript:[[WKUserScript alloc] initWithSource:sdk
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];

    NSString *rules = @"["
        "{\"trigger\":{\"url-filter\":\"^https?:\"},\"action\":{\"type\":\"block\"}},"
        "{\"trigger\":{\"url-filter\":\"^wss?:\"},\"action\":{\"type\":\"block\"}},"
        "{\"trigger\":{\"url-filter\":\"^file:\"},\"action\":{\"type\":\"block\"}},"
        "{\"trigger\":{\"url-filter\":\"^ftp:\"},\"action\":{\"type\":\"block\"}}"
        "]";
    __weak typeof(self) weakSelf = self;
    [WKContentRuleListStore.defaultStore compileContentRuleListForIdentifier:@"OrbSpace.BlockRemote.v2"
        encodedContentRuleList:rules completionHandler:^(WKContentRuleList *list, __unused NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf loadCardWithConfiguration:config rules:list]; });
    }];
}

- (void)loadCardWithConfiguration:(WKWebViewConfiguration *)config rules:(WKContentRuleList *)rules {
    if (_stopped) return;
    if (!rules) {
        [self stopCard];
        _status.text = @"卡片内容隔离初始化失败";
        return;
    }
    [config.userContentController addContentRuleList:rules];
    _web = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    _web.navigationDelegate = self;
    _web.UIDelegate = self;
    _web.hidden = YES;
    _web.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_web];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_web.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_web.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_web.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_web.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor]
    ]];
    _allowInitialNavigation = YES;
    [_web loadRequest:[NSURLRequest requestWithURL:_cardURL]];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    BOOL allowed = _allowInitialNavigation && action.targetFrame.isMainFrame && [action.request.URL isEqual:_cardURL];
    if (allowed) _allowInitialNavigation = NO;
    decisionHandler(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    _status.hidden = YES;
    _web.hidden = NO;
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (error.code != NSURLErrorCancelled) _status.text = @"卡片加载失败，请关闭后重新打开";
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self webView:webView didFailProvisionalNavigation:navigation withError:error];
}

- (void)webView:(WKWebView *)webView requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
  initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type decisionHandler:(void (^)(WKPermissionDecision))decisionHandler {
    decisionHandler(WKPermissionDecisionDeny);
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    [self stopCard];
    _web.hidden = YES;
    _status.hidden = NO;
    _status.text = @"卡片已停止运行，请关闭后重新打开";
}

- (void)updateMenu {
    __weak typeof(self) weakSelf = self;
    UIAction *remix = [UIAction actionWithTitle:@"Remix" image:[UIImage systemImageNamed:@"square.and.pencil"]
        identifier:nil handler:^(__unused UIAction *action) { [weakSelf remixCard]; }];
    UIAction *share = [UIAction actionWithTitle:@"分享 HTML" image:[UIImage systemImageNamed:@"square.and.arrow.up"]
        identifier:nil handler:^(__unused UIAction *action) { [weakSelf shareCard]; }];
    UIAction *shareOrb = [UIAction actionWithTitle:@"分享 .orb 应用包" image:[UIImage systemImageNamed:@"shippingbox"]
        identifier:nil handler:^(__unused UIAction *action) { [weakSelf shareOrbPackage]; }];
    NSMutableArray *permissions = [NSMutableArray array];
    NSDictionary *labels = OSBridgeHub.builtInModuleLabels;
    for (NSString *module in _manifest.permissions) {
        UIAction *toggle = [UIAction actionWithTitle:labels[module] ?: module image:nil identifier:nil
            handler:^(__unused UIAction *action) { [weakSelf togglePermission:module]; }];
        toggle.state = [_grants containsObject:module] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [permissions addObject:toggle];
    }
    UIMenu *access = [UIMenu menuWithTitle:@"权限" image:[UIImage systemImageNamed:@"lock.shield"]
        identifier:nil options:0 children:permissions];
    UIAction *close = [UIAction actionWithTitle:@"关闭" image:[UIImage systemImageNamed:@"xmark"]
        identifier:nil handler:^(__unused UIAction *action) { [weakSelf close]; }];
    UIMenu *menu = [UIMenu menuWithChildren:@[remix, shareOrb, share, access, close]];
    UIButtonConfiguration *style = UIButtonConfiguration.tintedButtonConfiguration;
    style.image = [UIImage systemImageNamed:@"ellipsis"];
    style.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *capsule = [UIButton buttonWithConfiguration:style primaryAction:nil];
    capsule.showsMenuAsPrimaryAction = YES;
    capsule.menu = menu;
    capsule.accessibilityLabel = @"卡片菜单";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:capsule];
}

- (void)togglePermission:(NSString *)module {
    if ([_grants containsObject:module]) [_grants removeObject:module];
    else [_grants addObject:module];
    [_hub setGrantedModules:_grants];
    [NSUserDefaults.standardUserDefaults setObject:_grants.allObjects forKey:self.grantKey];
    [self updateMenu];
}

- (void)close {
    [self stopCard];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) [self stopCard];
}

- (void)stopCard {
    if (_stopped) return;
    _stopped = YES;
    _allowInitialNavigation = NO;
    [NSNotificationCenter.defaultCenter removeObserver:self name:UISceneDidEnterBackgroundNotification object:nil];
    [_hub setGrantedModules:[NSSet set]];
    [_logicRuntime invalidate];
    _logicRuntime = nil;
    if (_scriptHandlerName) {
        [_web.configuration.userContentController removeScriptMessageHandlerForName:_scriptHandlerName
                                                                       contentWorld:WKContentWorld.pageWorld];
    }
    [_web stopLoading];
}

- (void)cardDidEnterBackground:(NSNotification *)notification {
    if (notification.object == self.viewIfLoaded.window.windowScene) [_hub cancelPendingOperations];
}

- (void)remixCard {
    [self stopCard];
    void (^remix)(OSAppManifest *) = _remix;
    OSAppManifest *manifest = _manifest;
    [self dismissViewControllerAnimated:YES completion:^{ if (remix) remix(manifest); }];
}

- (void)shareCard {
    [self presentCardShareWithCompletion:nil];
}

- (void)shareOrbPackage {
    if (_stopped || self.presentedViewController) return;
    OSOrbShareViewController *transfer = [[OSOrbShareViewController alloc] initWithManifest:_manifest];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:transfer];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)presentCardShareWithCompletion:(OSBridgeCompletion)completion {
    if (_stopped || !self.viewIfLoaded.window || self.presentedViewController) {
        if (completion) completion(nil, @"卡片当前无法打开分享面板");
        return;
    }
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"OrbSpace-%@.html", NSUUID.UUID.UUIDString]]];
    NSString *html = [self exportHTML];
    if (![html writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:NULL]) {
        if (completion) {
            completion(nil, @"无法导出卡片");
            return;
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法导出卡片" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    sheet.completionWithItemsHandler = ^(__unused UIActivityType type, __unused BOOL completed, __unused NSArray *items, __unused NSError *error) {
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    };
    [self presentViewController:sheet animated:YES completion:^{
        if (completion) completion(@{@"status": @"presented"}, nil);
    }];
}

- (NSString *)exportHTML {
    NSString *html = _manifest.htmlContent;
    if (!_manifest.logicResource) return html;
    if (!_logicSource.length) return nil;

    // A shared single-file card uses the legacy WebView bridge when reimported.
    NSString *source = [_logicSource stringByReplacingOccurrencesOfString:@"</script" withString:@"<\\/script"
                                                                 options:NSCaseInsensitiveSearch range:NSMakeRange(0, _logicSource.length)];
    NSString *script = [NSString stringWithFormat:
        @"<meta charset=\"utf-8\"><script>\n%@\nObject.defineProperty(globalThis,'OrbView',{value:Object.freeze({"
        "dispatch:(event,payload={})=>Promise.resolve().then(()=>OrbLogic.handleEvent(event,payload))"
        "})});\n</script>\n", source];
    NSRegularExpression *start = [NSRegularExpression regularExpressionWithPattern:@"^\\s*<!doctype\\s+html[^>]*>"
                                                                           options:NSRegularExpressionCaseInsensitive error:NULL];
    NSTextCheckingResult *doctype = [start firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
    NSUInteger offset = doctype ? NSMaxRange(doctype.range) : 0;
    NSString *portable = [html stringByReplacingCharactersInRange:NSMakeRange(offset, 0) withString:script];
    return [portable lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 512 * 1024 ? portable : nil;
}
@end
