#import "OSOrbShareViewController.h"
#import "OSAppManifest.h"
#import "OSOrbPackage.h"
#import "OSLANShare.h"
#import "OSBLEShare.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>

@interface OSOrbQRScanner : UIViewController <AVCaptureMetadataOutputObjectsDelegate>
@property (nonatomic, copy) void (^receivedCode)(NSString *code);
@end

@implementation OSOrbQRScanner {
    dispatch_queue_t _cameraQueue;
    AVCaptureSession *_session;
    AVCaptureVideoPreviewLayer *_preview;
    UILabel *_hint;
    BOOL _finished;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"扫描分享码";
    self.view.backgroundColor = UIColor.blackColor;
    _cameraQueue = dispatch_queue_create("com.orbspace.share.camera", DISPATCH_QUEUE_SERIAL);
    _hint = [UILabel new];
    _hint.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.7];
    _hint.textColor = UIColor.whiteColor;
    _hint.textAlignment = NSTextAlignmentCenter;
    _hint.numberOfLines = 0;
    _hint.text = @"将发送方的 OrbSpace 二维码放入取景框";
    _hint.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_hint];
    [NSLayoutConstraint activateConstraints:@[
        [_hint.leadingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.leadingAnchor],
        [_hint.trailingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.trailingAnchor],
        [_hint.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-30],
        [_hint.heightAnchor constraintGreaterThanOrEqualToConstant:48]
    ]];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"取消"
        style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"输入码"
        style:UIBarButtonItemStylePlain target:self action:@selector(enterCode)];
    __weak typeof(self) weakSelf = self;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) scanner = weakSelf;
            if (!scanner || scanner->_finished) return;
            if (granted) [scanner configureCamera];
            else scanner->_hint.text = @"相机权限未打开，可选择「输入码」";
        });
    }];
}

- (void)configureCamera {
    __weak typeof(self) weakSelf = self;
    dispatch_async(_cameraQueue, ^{
        AVCaptureDevice *device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
        AVCaptureDeviceInput *input = device ? [AVCaptureDeviceInput deviceInputWithDevice:device error:NULL] : nil;
        AVCaptureSession *session = [AVCaptureSession new];
        AVCaptureMetadataOutput *output = [AVCaptureMetadataOutput new];
        if (!input || ![session canAddInput:input] || ![session canAddOutput:output]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) scanner = weakSelf;
                if (scanner) scanner->_hint.text = @"相机不可用，可选择「输入码」";
            });
            return;
        }
        [session beginConfiguration];
        [session addInput:input];
        [session addOutput:output];
        [output setMetadataObjectsDelegate:weakSelf queue:dispatch_get_main_queue()];
        if ([output.availableMetadataObjectTypes containsObject:AVMetadataObjectTypeQRCode]) {
            output.metadataObjectTypes = @[AVMetadataObjectTypeQRCode];
        }
        [session commitConfiguration];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) scanner = weakSelf;
            if (!scanner || scanner->_finished) return;
            scanner->_session = session;
            scanner->_preview = [AVCaptureVideoPreviewLayer layerWithSession:session];
            scanner->_preview.videoGravity = AVLayerVideoGravityResizeAspectFill;
            scanner->_preview.frame = scanner.view.bounds;
            [scanner.view.layer insertSublayer:scanner->_preview atIndex:0];
            dispatch_async(scanner->_cameraQueue, ^{ [session startRunning]; });
        });
    });
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _preview.frame = self.view.bounds;
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        _finished = YES;
        [self stopCamera];
    }
}

- (void)stopCamera {
    AVCaptureSession *session = _session;
    if (!session) return;
    _session = nil;
    [_preview removeFromSuperlayer];
    _preview = nil;
    dispatch_async(_cameraQueue, ^{ [session stopRunning]; });
}

- (void)cancel {
    _finished = YES;
    [self stopCamera];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)enterCode {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"输入接收码"
        message:@"粘贴发送方分享页复制的配对码。" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"orbshare://…";
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.keyboardType = UIKeyboardTypeURL;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"连接" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *code = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [weakSelf acceptCode:code];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)captureOutput:(AVCaptureOutput *)output didOutputMetadataObjects:(NSArray<__kindof AVMetadataObject *> *)objects
       fromConnection:(AVCaptureConnection *)connection {
    if (_finished || self.presentedViewController) return;
    for (AVMetadataMachineReadableCodeObject *item in objects) {
        if ([item isKindOfClass:AVMetadataMachineReadableCodeObject.class] && [self acceptCode:item.stringValue]) return;
    }
}

- (BOOL)acceptCode:(NSString *)code {
    if (_finished) return NO;
    if (![code.lowercaseString hasPrefix:@"orbshare://"] || code.length > 2048) {
        _hint.text = @"请使用 OrbSpace 生成的分享码";
        return NO;
    }
    _finished = YES;
    [self stopCamera];
    void (^handler)(NSString *) = self.receivedCode;
    UIViewController *presenter = self.navigationController.presentingViewController;
    [presenter dismissViewControllerAnimated:YES completion:^{ if (handler) handler(code); }];
    return YES;
}
@end

@implementation OSOrbShareViewController {
    OSAppManifest *_manifest;
    void (^_received)(NSData *);
    NSData *_archive;
    OSLANShare *_lan;
    OSBLEShare *_ble;
    UIStackView *_stack;
    UILabel *_transferStatus;
    UIProgressView *_progress;
    NSArray<NSString *> *_peers;
    NSUUID *_operation;
    __weak UIWindowScene *_scene;
}

- (instancetype)initWithManifest:(OSAppManifest *)manifest {
    if ((self = [super initWithNibName:nil bundle:nil])) _manifest = manifest;
    return self;
}

- (instancetype)initWithReceiveHandler:(void (^)(NSData *))handler {
    if ((self = [super initWithNibName:nil bundle:nil])) _received = [handler copy];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _manifest ? @"分享应用包" : @"接收应用包";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭"
        style:UIBarButtonItemStyleDone target:self action:@selector(close)];
    _lan = [OSLANShare new];
    _ble = [OSBLEShare new];
    _stack = [UIStackView new];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 14;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    [scroll addSubview:_stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:28],
        [_stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:20],
        [_stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-20],
        [_stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [_stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40]
    ]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(enteredBackground:)
                                               name:UISceneDidEnterBackgroundNotification object:nil];
    [self showChoices];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) [self stopTransfers];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    _scene = self.view.window.windowScene;
}

- (void)enteredBackground:(NSNotification *)notification {
    if (notification.object == _scene && _operation) [self showChoices];
}

- (void)stopTransfers {
    _operation = nil;
    _ble.progressHandler = nil;
    _ble.senderEndedHandler = nil;
    _lan.senderEndedHandler = nil;
    [_ble stop];
    [_lan stop];
}

- (void)close {
    [self stopTransfers];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)clearStack {
    for (UIView *view in _stack.arrangedSubviews) {
        [_stack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    _transferStatus = nil;
    _progress = nil;
}

- (UILabel *)addText:(NSString *)text style:(UIFontTextStyle)style {
    UILabel *label = [UILabel new];
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    label.text = text;
    [_stack addArrangedSubview:label];
    return label;
}

- (void)addButton:(NSString *)title icon:(NSString *)name action:(void (^)(OSOrbShareViewController *screen))action {
    __weak typeof(self) weakSelf = self;
    UIButtonConfiguration *config = UIButtonConfiguration.tintedButtonConfiguration;
    config.title = title;
    config.image = [UIImage systemImageNamed:name];
    config.imagePadding = 10;
    config.buttonSize = UIButtonConfigurationSizeLarge;
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:[UIAction actionWithHandler:^(UIAction *item) {
        typeof(self) screen = weakSelf;
        if (screen) action(screen);
    }]];
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [_stack addArrangedSubview:button];
}

- (void)showChoices {
    [self stopTransfers];
    [self clearStack];
    if (_manifest) {
        [self addText:_manifest.title style:UIFontTextStyleTitle2];
        [self addText:@"发送应用文件。卡片记录和授权保存在这台设备。" style:UIFontTextStyleBody];
        [self addButton:@"AirDrop、存储到文件或其他方式" icon:@"square.and.arrow.up" action:^(OSOrbShareViewController *screen) {
            [screen shareThroughSystem];
        }];
        [self addButton:@"局域网扫码" icon:@"qrcode" action:^(OSOrbShareViewController *screen) {
            [screen startSenderWithBonjour:NO bluetooth:NO];
        }];
        [self addButton:@"Bonjour 附近发现" icon:@"dot.radiowaves.left.and.right" action:^(OSOrbShareViewController *screen) {
            [screen startSenderWithBonjour:YES bluetooth:NO];
        }];
        [self addButton:@"蓝牙直传" icon:@"bolt.horizontal.circle" action:^(OSOrbShareViewController *screen) {
            [screen startSenderWithBonjour:NO bluetooth:YES];
        }];
    } else {
        [self addText:@"用另一台 iPhone 发送的分享码接收卡片。" style:UIFontTextStyleBody];
        [self addButton:@"扫描局域网或蓝牙分享码" icon:@"qrcode.viewfinder" action:^(OSOrbShareViewController *screen) {
            [screen scanCodeForService:nil];
        }];
        [self addButton:@"搜索 Bonjour 附近设备" icon:@"dot.radiowaves.left.and.right" action:^(OSOrbShareViewController *screen) {
            [screen browse];
        }];
    }
}

- (BOOL)prepareArchive {
    if (_archive) return YES;
    NSError *error = nil;
    _archive = [OSOrbPackage dataForManifest:_manifest error:&error];
    if (!_archive) [self showError:error.localizedDescription ?: @"无法打包这张卡片。"];
    return _archive != nil;
}

- (void)shareThroughSystem {
    if (![self prepareArchive]) return;
    NSURL *directory = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
    NSURL *url = [directory URLByAppendingPathComponent:[NSString stringWithFormat:@"OrbSpace-%@.orb", NSUUID.UUID.UUIDString]];
    if (![_archive writeToURL:url options:NSDataWritingAtomic error:NULL]) {
        [self showError:@"无法临时写入应用包。"];
        return;
    }
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), 40, 1, 1);
    sheet.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *error) {
        [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
    };
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)startSenderWithBonjour:(BOOL)bonjour bluetooth:(BOOL)bluetooth {
    if (![self prepareArchive]) return;
    [self stopTransfers];
    [self clearStack];
    _transferStatus = [self addText:@"正在创建分享会话…" style:UIFontTextStyleBody];
    [self addBackButton];
    NSUUID *operation = NSUUID.UUID;
    _operation = operation;
    __weak typeof(self) weakSelf = self;
    void (^ready)(NSString *, NSError *) = ^(NSString *code, NSError *error) {
        typeof(self) screen = weakSelf;
        if (!screen || screen->_operation != operation) return;
        if (code.length) [screen showCode:code bluetooth:bluetooth bonjour:bonjour];
        else {
            [screen showChoices];
            [screen showError:error.localizedDescription ?: @"无法创建分享会话。"];
        }
    };
    void (^ended)(NSError *) = ^(NSError *error) {
        typeof(self) screen = weakSelf;
        if (!screen || screen->_operation != operation) return;
        [screen showChoices];
        [screen showError:error.localizedDescription];
    };
    if (bluetooth) {
        _ble.senderEndedHandler = ended;
        [_ble startSendingData:_archive completion:ready];
    } else {
        _lan.senderEndedHandler = ended;
        [_lan startSendingData:_archive advertiseBonjour:bonjour completion:ready];
    }
}

- (void)showCode:(NSString *)code bluetooth:(BOOL)bluetooth bonjour:(BOOL)bonjour {
    [self clearStack];
    NSString *instructions = bluetooth ? @"接收方选择「扫描局域网或蓝牙分享码」，扫码后通过蓝牙接收。"
        : bonjour ? @"让接收方搜索 Bonjour 设备，选中本机后扫此码配对。扫码直连也可使用。"
        : @"让接收方连到同一个可互通的 Wi‑Fi，然后扫描此码。";
    [self addText:instructions style:UIFontTextStyleBody];
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:[code dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    CIImage *qr = [filter.outputImage imageByApplyingTransform:CGAffineTransformMakeScale(8, 8)];
    CGImageRef image = qr ? [[CIContext context] createCGImage:qr fromRect:qr.extent] : NULL;
    if (image) {
        UIImageView *imageView = [[UIImageView alloc] initWithImage:[UIImage imageWithCGImage:image]];
        CGImageRelease(image);
        imageView.contentMode = UIViewContentModeScaleAspectFit;
        imageView.isAccessibilityElement = YES;
        imageView.accessibilityLabel = @"应用包分享二维码";
        imageView.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *paper = [UIView new];
        paper.backgroundColor = UIColor.whiteColor;
        [paper addSubview:imageView];
        [NSLayoutConstraint activateConstraints:@[
            [paper.heightAnchor constraintEqualToConstant:260],
            [imageView.leadingAnchor constraintEqualToAnchor:paper.leadingAnchor constant:16],
            [imageView.trailingAnchor constraintEqualToAnchor:paper.trailingAnchor constant:-16],
            [imageView.topAnchor constraintEqualToAnchor:paper.topAnchor constant:16],
            [imageView.bottomAnchor constraintEqualToAnchor:paper.bottomAnchor constant:-16]
        ]];
        [_stack addArrangedSubview:paper];
    }
    _transferStatus = [self addText:@"保持此页打开，完成后关闭分享。" style:UIFontTextStyleFootnote];
    if (bluetooth) [self trackBLEProgress];
    [self addButton:@"复制配对码" icon:@"doc.on.doc" action:^(OSOrbShareViewController *screen) {
        [UIPasteboard.generalPasteboard setItems:@[@{@"public.utf8-plain-text": code}]
            options:@{UIPasteboardOptionLocalOnly: @YES, UIPasteboardOptionExpirationDate: [NSDate dateWithTimeIntervalSinceNow:300]}];
        screen->_transferStatus.text = @"已复制到本机剪贴板";
    }];
    [self addBackButton];
}

- (void)addBackButton {
    [self addButton:@"返回方式选择" icon:@"arrow.uturn.backward" action:^(OSOrbShareViewController *screen) { [screen showChoices]; }];
}

- (void)browse {
    [self stopTransfers];
    NSUUID *operation = NSUUID.UUID;
    _operation = operation;
    _peers = @[];
    [self showPeers:nil];
    __weak typeof(self) weakSelf = self;
    [_lan startBrowsing:^(NSArray<NSString *> *names, NSError *error) {
        typeof(self) screen = weakSelf;
        if (!screen || screen->_operation != operation) return;
        screen->_peers = names ?: @[];
        [screen showPeers:error];
    }];
}

- (void)showPeers:(NSError *)error {
    [self clearStack];
    [self addText:error.localizedDescription ?: (_peers.count ? @"选择发送设备，扫描它的配对码。" : @"正在搜索同一局域网内的 OrbSpace 设备…")
             style:UIFontTextStyleBody];
    for (NSString *peer in [_peers subarrayWithRange:NSMakeRange(0, MIN(_peers.count, 20))]) {
        [self addButton:peer icon:@"iphone" action:^(OSOrbShareViewController *screen) { [screen scanCodeForService:peer]; }];
    }
    [self addBackButton];
}

- (void)scanCodeForService:(NSString *)service {
    if (self.presentedViewController) return;
    OSOrbQRScanner *scanner = [OSOrbQRScanner new];
    __weak typeof(self) weakSelf = self;
    NSUUID *operation = _operation;
    scanner.receivedCode = ^(NSString *code) {
        typeof(self) screen = weakSelf;
        if (!screen) return;
        if (service && screen->_operation != operation) {
            [screen showError:@"附近搜索已停止，请重新搜索或直接扫描分享码。"];
            return;
        }
        [screen receiveCode:code service:service];
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:scanner];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)receiveCode:(NSString *)code service:(NSString *)service {
    NSURLComponents *parts = [NSURLComponents componentsWithString:code];
    NSString *method = parts.host.lowercaseString;
    if (![parts.scheme.lowercaseString isEqualToString:@"orbshare"] ||
        (![method isEqualToString:@"lan"] && ![method isEqualToString:@"ble"]) ||
        (service && ![method isEqualToString:@"lan"])) {
        [self showError:@"分享码与所选接收方式不匹配。"];
        return;
    }
    if (!service) [self stopTransfers];
    [self clearStack];
    NSUUID *operation = NSUUID.UUID;
    _operation = operation;
    BOOL bluetooth = [method isEqualToString:@"ble"];
    _transferStatus = [self addText:bluetooth ? @"正在连接蓝牙并接收应用包…" : @"正在接收局域网应用包…" style:UIFontTextStyleBody];
    if (bluetooth) [self trackBLEProgress];
    [self addBackButton];
    __weak typeof(self) weakSelf = self;
    void (^done)(NSData *, NSError *) = ^(NSData *data, NSError *error) {
        typeof(self) screen = weakSelf;
        if (!screen || screen->_operation != operation) return;
        if (!data) {
            [screen showChoices];
            [screen showError:error.localizedDescription ?: @"传输中断，请重试。"];
            return;
        }
        void (^handler)(NSData *) = screen->_received;
        [screen stopTransfers];
        [screen dismissViewControllerAnimated:YES completion:^{ if (handler) handler(data); }];
    };
    if (bluetooth) [_ble receiveFromQRCode:code completion:done];
    else [_lan receiveFromQRCode:code bonjourService:service completion:done];
}

- (void)trackBLEProgress {
    _progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _progress.accessibilityLabel = @"蓝牙传输进度";
    [_stack addArrangedSubview:_progress];
    __weak typeof(self) weakSelf = self;
    _ble.progressHandler = ^(double fraction) {
        typeof(self) screen = weakSelf;
        if (!screen) return;
        UIProgressView *progress = screen->_progress;
        if (fraction == 1 || fraction < progress.progress || fraction - progress.progress >= 0.01) {
            [progress setProgress:(float)fraction animated:NO];
        }
    };
}

- (void)showError:(NSString *)message {
    if (self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"应用包传输" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end
