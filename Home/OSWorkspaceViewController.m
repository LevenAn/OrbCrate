#import "OSWorkspaceViewController.h"
#import "OSAICardGenerator.h"
#import "OSAIConfiguration.h"
#import "OSAISettingsViewController.h"
#import "OSAppManifest.h"
#import "OSSandboxViewController.h"
#import "OSBridgeHub.h"
#import "OSOrbPackage.h"
#import "OSOrbShareViewController.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const NSUInteger OSHTMLLimit = 512 * 1024;
static NSString *const OSCardCellIdentifier = @"Card";

static dispatch_queue_t OSOrbImportQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.orbspace.package-import", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSArray<NSDictionary *> *OSStarterDefinitions(void) {
    return @[
        @{@"file": @"trip_planner", @"appId": @"945CF086-3024-42BC-B2F1-BE36EAA47994",
          @"title": @"旅行心愿单", @"icon": @"airplane", @"permissions": @[@"storage"], @"caption": @"收集目的地，投出你的一票"},
        @{@"file": @"currency_weather", @"appId": @"1D7086E4-F2F1-4D04-B329-63161F2040C8",
          @"title": @"汇率与天气", @"icon": @"cloud.sun", @"permissions": @[@"net"], @"caption": @"查看目的地天气与参考汇率"},
        @{@"file": @"health_pulse", @"appId": @"41355240-FE53-49CB-A657-1FD3D7B79DDD",
          @"title": @"每日状态", @"icon": @"heart", @"permissions": @[@"health"], @"caption": @"查看今天的步数与平均心率"}
    ];
}

static UIColor *OSAdaptiveColor(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
    }];
}

static void OSShowMessage(UIViewController *presenter, NSString *title, NSString *message) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleCancel handler:nil]];
    if (!presenter.presentedViewController) [presenter presentViewController:alert animated:YES completion:nil];
}

@interface OSWorkspaceCardCell : UICollectionViewCell
- (void)showCard:(OSAppManifest *)manifest caption:(NSString *)caption index:(NSUInteger)index;
@end

@implementation OSWorkspaceCardCell {
    UIImageView *_icon;
    UIView *_iconBadge;
    UILabel *_titleLabel;
    UILabel *_captionLabel;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.contentView.layer.cornerRadius = 22;
        self.contentView.layer.cornerCurve = kCACornerCurveContinuous;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        _iconBadge = [UIView new];
        _iconBadge.layer.cornerRadius = 13;
        _iconBadge.translatesAutoresizingMaskIntoConstraints = NO;
        _icon = [UIImageView new];
        _icon.contentMode = UIViewContentModeCenter;
        _icon.translatesAutoresizingMaskIntoConstraints = NO;
        [_iconBadge addSubview:_icon];
        [NSLayoutConstraint activateConstraints:@[
            [_icon.centerXAnchor constraintEqualToAnchor:_iconBadge.centerXAnchor],
            [_icon.centerYAnchor constraintEqualToAnchor:_iconBadge.centerYAnchor],
            [_iconBadge.widthAnchor constraintEqualToConstant:40],
            [_iconBadge.heightAnchor constraintEqualToConstant:40]
        ]];
        _titleLabel = [UILabel new];
        _titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.numberOfLines = 2;
        _captionLabel = [UILabel new];
        _captionLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _captionLabel.adjustsFontForContentSizeCategory = YES;
        _captionLabel.textColor = UIColor.secondaryLabelColor;
        _captionLabel.numberOfLines = 2;
        UIStackView *details = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _captionLabel]];
        details.axis = UILayoutConstraintAxisVertical;
        details.spacing = 4;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_iconBadge, details]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentLeading;
        stack.spacing = 12;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:14],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:14],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-14],
            [stack.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-12]
        ]];
    }
    return self;
}

- (void)showCard:(OSAppManifest *)manifest caption:(NSString *)caption index:(NSUInteger)index {
    NSArray<UIColor *> *colors = @[UIColor.systemIndigoColor, UIColor.systemTealColor, UIColor.systemPinkColor, UIColor.systemPurpleColor];
    UIColor *accent = colors[index % colors.count];
    self.contentView.backgroundColor = OSAdaptiveColor([accent colorWithAlphaComponent:0.09], [accent colorWithAlphaComponent:0.19]);
    _iconBadge.backgroundColor = [accent colorWithAlphaComponent:0.15];
    _icon.tintColor = accent;
    UIImageSymbolConfiguration *symbol = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    _icon.image = [UIImage systemImageNamed:manifest.icon withConfiguration:symbol] ?: [UIImage systemImageNamed:@"square.grid.2x2" withConfiguration:symbol];
    _titleLabel.text = manifest.title;
    _captionLabel.text = caption;
    self.accessibilityLabel = manifest.title;
    self.accessibilityHint = caption;
}
@end

typedef BOOL (^OSSaveCard)(NSString *title, NSString *html, NSString *icon, NSArray<NSString *> *permissions, NSString **errorMessage);

@interface OSCardEditor : UIViewController
@property (nonatomic, copy) NSString *initialName;
@property (nonatomic, copy) NSString *initialHTML;
@property (nonatomic, copy) NSString *prompt;
@property (nonatomic, copy) NSString *icon;
@property (nonatomic, copy) NSArray<NSString *> *permissions;
@property (nonatomic, copy) OSSaveCard saveCard;
@end

@implementation OSCardEditor {
    UITextField *_nameField;
    UITextView *_source;
    NSMutableSet<NSString *> *_declaredModules;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    _declaredModules = [NSMutableSet setWithArray:self.permissions];
    [self updateEditorMenu];

    UILabel *summary = [UILabel new];
    summary.numberOfLines = 3;
    summary.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    summary.textColor = UIColor.secondaryLabelColor;
    summary.text = self.prompt.length ? [NSString stringWithFormat:@"生成需求：%@", self.prompt] : @"编辑卡片名称和 HTML 源码，然后保存到工作台。";
    summary.accessibilityLabel = summary.text;

    _nameField = [UITextField new];
    _nameField.borderStyle = UITextBorderStyleRoundedRect;
    _nameField.placeholder = @"卡片名称";
    _nameField.accessibilityLabel = @"卡片名称";
    _nameField.text = self.initialName;

    _source = [UITextView new];
    _source.backgroundColor = UIColor.secondarySystemBackgroundColor;
    _source.layer.cornerRadius = 14;
    _source.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular];
    _source.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _source.autocorrectionType = UITextAutocorrectionTypeNo;
    _source.smartQuotesType = UITextSmartQuotesTypeNo;
    _source.smartDashesType = UITextSmartDashesTypeNo;
    _source.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    _source.accessibilityLabel = @"HTML 源码";
    _source.text = self.initialHTML;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[summary, _nameField, _source]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    [summary setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [_nameField setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor constant:-16]
    ]];
}

- (void)updateEditorMenu {
    UIBarButtonItem *save = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    if ([_declaredModules containsObject:@"health"]) {
        self.navigationItem.rightBarButtonItems = @[save];
        return;
    }
    __weak typeof(self) weakSelf = self;
    NSDictionary<NSString *, NSString *> *labels = OSBridgeHub.builtInModuleLabels;
    NSArray<NSString *> *modules = [labels keysSortedByValueUsingSelector:@selector(localizedStandardCompare:)];
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    for (NSString *module in modules) {
        if ([module isEqualToString:@"health"] || [module isEqualToString:@"storage"]) continue;
        UIAction *toggle = [UIAction actionWithTitle:labels[module] image:nil identifier:nil
            handler:^(UIAction *action) { [weakSelf toggleModule:module]; }];
        toggle.state = [_declaredModules containsObject:module] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:toggle];
    }
    UIBarButtonItem *capabilities = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"lock.shield"]
        menu:[UIMenu menuWithTitle:@"声明卡片能力" children:actions]];
    capabilities.accessibilityLabel = @"声明卡片能力";
    self.navigationItem.rightBarButtonItems = @[save, capabilities];
}

- (void)toggleModule:(NSString *)module {
    if ([_declaredModules containsObject:module]) [_declaredModules removeObject:module];
    else [_declaredModules addObject:module];
    [self updateEditorMenu];
}

- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)save {
    NSString *title = [_nameField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (title.length == 0 || title.length > 80 ||
        ![_source.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length ||
        [_source.text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > OSHTMLLimit) {
        OSShowMessage(self, @"请检查卡片内容", @"名称需要 1–80 个字符，UTF-8 HTML 需要有内容且不超过 512 KB。");
        return;
    }
    NSString *errorMessage;
    NSArray *modules = [_declaredModules.allObjects sortedArrayUsingSelector:@selector(compare:)];
    if (!self.saveCard(title, _source.text, self.icon, modules, &errorMessage)) {
        OSShowMessage(self, @"保存失败", errorMessage);
        return;
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

@interface OSWorkspaceViewController () <UICollectionViewDataSource, UICollectionViewDelegate, UITextFieldDelegate, UIDocumentPickerDelegate>
@end

@implementation OSWorkspaceViewController {
    UICollectionView *_grid;
    UITextField *_prompt;
    UIButton *_send;
    UIActivityIndicatorView *_progress;
    NSMutableArray<OSAppManifest *> *_starters;
    NSMutableArray<OSAppManifest *> *_saved;
    NSMutableDictionary<NSString *, NSString *> *_starterCaptions;
    OSAIConfiguration *_aiConfiguration;
    NSUUID *_generationID;
    NSMutableArray *_pendingOrbImports;
    BOOL _orbImportOverflow;
    BOOL _presentingOrbImport;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self presentPendingOrb];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.title = @"OrbSpace";
    self.view.backgroundColor = OSAdaptiveColor([UIColor colorWithRed:0.98 green:0.97 blue:1 alpha:1], UIColor.systemBackgroundColor);
    _aiConfiguration = [OSAIConfiguration new];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
        style:UIBarButtonItemStylePlain target:self action:@selector(showAISettings)];
    self.navigationItem.leftBarButtonItem.accessibilityLabel = @"AI 设置";
    [self loadLibrary];
    [self configureAddMenu];

    UILabel *heading = [UILabel new];
    heading.text = @"工作台";
    heading.font = [UIFont preferredFontForTextStyle:UIFontTextStyleLargeTitle];
    heading.adjustsFontForContentSizeCategory = YES;
    heading.accessibilityTraits = UIAccessibilityTraitHeader;

    UILabel *subheading = [UILabel new];
    subheading.text = @"打开卡片，或从一个新点子开始。";
    subheading.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    subheading.textColor = UIColor.secondaryLabelColor;
    subheading.numberOfLines = 0;
    subheading.adjustsFontForContentSizeCategory = YES;

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[heading, subheading]];
    header.axis = UILayoutConstraintAxisVertical;
    header.spacing = 5;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:header];

    __weak typeof(self) weakSelf = self;
    UICollectionViewCompositionalLayout *layout = [[UICollectionViewCompositionalLayout alloc]
        initWithSectionProvider:^NSCollectionLayoutSection *(NSInteger section, id<NSCollectionLayoutEnvironment> environment) {
        BOOL accessible = UIContentSizeCategoryIsAccessibilityCategory(environment.traitCollection.preferredContentSizeCategory);
        CGFloat width = environment.container.effectiveContentSize.width;
        NSInteger columns = accessible || width < 315 ? 1 : (width >= 700 ? 3 : 2);
        CGFloat height = accessible ? 260 : 152;
        NSCollectionLayoutSize *itemSize = [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1.0 / columns]
            heightDimension:[NSCollectionLayoutDimension fractionalHeightDimension:1]];
        NSCollectionLayoutItem *item = [NSCollectionLayoutItem itemWithLayoutSize:itemSize];
        NSCollectionLayoutSize *groupSize = [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
            heightDimension:[NSCollectionLayoutDimension absoluteDimension:height]];
        NSCollectionLayoutGroup *group = [NSCollectionLayoutGroup horizontalGroupWithLayoutSize:groupSize repeatingSubitem:item count:columns];
        group.interItemSpacing = [NSCollectionLayoutSpacing fixedSpacing:12];
        NSCollectionLayoutSection *definition = [NSCollectionLayoutSection sectionWithGroup:group];
        definition.interGroupSpacing = 12;
        definition.contentInsets = NSDirectionalEdgeInsetsMake(2, 0, 16, 0);
        return definition;
    }];
    _grid = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    _grid.backgroundColor = UIColor.clearColor;
    _grid.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _grid.dataSource = self;
    _grid.delegate = self;
    _grid.translatesAutoresizingMaskIntoConstraints = NO;
    [_grid registerClass:OSWorkspaceCardCell.class forCellWithReuseIdentifier:OSCardCellIdentifier];
    [self.view addSubview:_grid];

    _prompt = [UITextField new];
    _prompt.placeholder = @"告诉 AI 你想做什么工具、计划或小游戏…";
    _prompt.accessibilityLabel = _prompt.placeholder;
    _prompt.returnKeyType = UIReturnKeyGo;
    _prompt.delegate = self;
    _prompt.clearButtonMode = UITextFieldViewModeWhileEditing;
    _prompt.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _prompt.adjustsFontForContentSizeCategory = YES;
    _send = [UIButton buttonWithType:UIButtonTypeSystem primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
        [weakSelf submitPrompt];
    }]];
    UIButtonConfiguration *sendStyle = UIButtonConfiguration.filledButtonConfiguration;
    sendStyle.image = [UIImage systemImageNamed:@"arrow.up"];
    sendStyle.baseBackgroundColor = UIColor.systemIndigoColor;
    sendStyle.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    _send.configuration = sendStyle;
    _send.accessibilityLabel = @"提交生成需求";
    _progress = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _progress.hidden = YES;
    [_send.widthAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [_send.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;

    UIStackView *composer = [[UIStackView alloc] initWithArrangedSubviews:@[_prompt, _progress, _send]];
    composer.alignment = UIStackViewAlignmentCenter;
    composer.spacing = 8;
    composer.layoutMargins = UIEdgeInsetsMake(8, 15, 8, 8);
    composer.layoutMarginsRelativeArrangement = YES;
    composer.layer.cornerRadius = 28;
    composer.layer.cornerCurve = kCACornerCurveContinuous;
    composer.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    composer.layer.shadowColor = UIColor.blackColor.CGColor;
    composer.layer.shadowOpacity = 0.13;
    composer.layer.shadowRadius = 16;
    composer.layer.shadowOffset = CGSizeMake(0, 5);
    composer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:composer];

    UILayoutGuide *margins = self.view.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:18],
        [header.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [_grid.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:18],
        [_grid.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [_grid.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [_grid.bottomAnchor constraintEqualToAnchor:composer.topAnchor constant:-10],
        [composer.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [composer.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [composer.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor constant:-10]
    ]];
}

- (NSURL *)libraryDirectory {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:@"OrbLibrary" isDirectory:YES];
}

- (void)loadLibrary {
    _starters = [NSMutableArray array];
    _saved = [NSMutableArray array];
    _starterCaptions = [NSMutableDictionary dictionary];
    for (NSDictionary *definition in OSStarterDefinitions()) {
        NSURL *url = [NSBundle.mainBundle URLForResource:definition[@"file"] withExtension:@"html"];
        NSString *html = url ? [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL] : nil;
        if (!html.length) continue;
        NSMutableDictionary *metadata = [definition mutableCopy];
        metadata[@"htmlContent"] = html;
        metadata[@"logicResource"] = [definition[@"file"] stringByAppendingString:@".logic"];
        metadata[@"createdAt"] = @0;
        OSAppManifest *card = [[OSAppManifest alloc] initWithDictionary:metadata];
        if (!card) continue;
        [_starters addObject:card];
        _starterCaptions[card.appId] = definition[@"caption"];
    }
    NSArray<NSURL *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:self.libraryDirectory
        includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL];
    for (NSURL *file in files) {
        if (![file.pathExtension isEqualToString:@"json"]) continue;
        NSData *data = [NSData dataWithContentsOfURL:file];
        id decoded = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![decoded isKindOfClass:NSDictionary.class]) continue;
        OSAppManifest *card = [[OSAppManifest alloc] initWithDictionary:decoded];
        if (card && [file.URLByDeletingPathExtension.lastPathComponent isEqualToString:card.appId] &&
            !_starterCaptions[card.appId]) [_saved addObject:card];
    }
    [_saved sortUsingComparator:^NSComparisonResult(OSAppManifest *left, OSAppManifest *right) {
        return [right.createdAt compare:left.createdAt];
    }];
}

- (BOOL)saveTitle:(NSString *)title html:(NSString *)html icon:(NSString *)icon
      permissions:(NSArray<NSString *> *)permissions logicResource:(NSString *)logicResource
      errorMessage:(NSString **)errorMessage {
    NSMutableDictionary *metadata = [@{
        @"appId": NSUUID.UUID.UUIDString, @"title": title, @"icon": icon, @"htmlContent": html,
        @"permissions": permissions, @"createdAt": @(NSDate.date.timeIntervalSince1970)
    } mutableCopy];
    if (logicResource) metadata[@"logicResource"] = logicResource;
    OSAppManifest *card = [[OSAppManifest alloc] initWithDictionary:metadata];
    if (!card) {
        *errorMessage = @"卡片信息不完整。";
        return NO;
    }
    return [self persistCard:card errorMessage:errorMessage];
}

- (BOOL)persistCard:(OSAppManifest *)card errorMessage:(NSString **)errorMessage {
    NSError *error;
    NSData *data = [NSJSONSerialization dataWithJSONObject:card.dictionaryRepresentation options:0 error:&error];
    NSURL *directory = self.libraryDirectory;
    NSURL *url = [directory URLByAppendingPathComponent:[card.appId stringByAppendingPathExtension:@"json"]];
    if (!data || ![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error] ||
        ![data writeToURL:url options:NSDataWritingAtomic error:&error]) {
        *errorMessage = error.localizedDescription ?: @"无法写入卡片资料库。";
        return NO;
    }
    [_saved insertObject:card atIndex:0];
    [_grid reloadData];
    return YES;
}

- (void)configureAddMenu {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    for (OSAppManifest *card in _starters) {
        [items addObject:[UIAction actionWithTitle:card.title image:[UIImage systemImageNamed:card.icon] identifier:nil
            handler:^(UIAction *action) { [weakSelf openCard:card]; }]];
    }
    UIMenu *starters = [UIMenu menuWithTitle:@"运行内置卡片" image:[UIImage systemImageNamed:@"square.grid.2x2"]
        identifier:nil options:UIMenuOptionsDisplayInline children:items];
    UIAction *import = [UIAction actionWithTitle:@"导入 .orb 或 HTML" image:[UIImage systemImageNamed:@"doc.badge.plus"] identifier:nil
        handler:^(UIAction *action) { [weakSelf importHTML]; }];
    UIAction *receive = [UIAction actionWithTitle:@"接收应用包" image:[UIImage systemImageNamed:@"tray.and.arrow.down"] identifier:nil
        handler:^(UIAction *action) { [weakSelf receiveOrbPackage]; }];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus.circle.fill"]
        menu:[UIMenu menuWithChildren:@[import, receive, starters]]];
    self.navigationItem.rightBarButtonItem.accessibilityLabel = @"添加卡片";
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return _saved.count + _starters.count;
}

- (OSAppManifest *)cardAtIndex:(NSUInteger)index {
    return index < _saved.count ? _saved[index] : _starters[index - _saved.count];
}

- (__kindof UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    OSWorkspaceCardCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:OSCardCellIdentifier forIndexPath:indexPath];
    OSAppManifest *card = [self cardAtIndex:indexPath.item];
    [cell showCard:card caption:_starterCaptions[card.appId] ?: @"保存在此设备" index:indexPath.item];
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:NO];
    [self openCard:[self cardAtIndex:indexPath.item]];
}

- (void)openCard:(OSAppManifest *)card {
    [self.view endEditing:YES];
    __weak typeof(self) weakSelf = self;
    OSSandboxViewController *sandbox = [[OSSandboxViewController alloc] initWithManifest:card remix:^(OSAppManifest *source) {
        NSMutableOrderedSet *allowed = [NSMutableOrderedSet orderedSetWithArray:source.permissions];
        [allowed addObject:@"storage"];
        [weakSelf editTitle:@"Remix" name:[source.title stringByAppendingString:@" · Remix"] html:source.htmlContent
            prompt:nil icon:source.icon permissions:allowed.array logicResource:source.logicResource];
    }];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:sandbox];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)editTitle:(NSString *)title name:(NSString *)name html:(NSString *)html
           prompt:(NSString *)prompt icon:(NSString *)icon permissions:(NSArray<NSString *> *)permissions
    logicResource:(NSString *)logicResource {
    OSCardEditor *editor = [OSCardEditor new];
    editor.title = title;
    editor.initialName = name.length > 80 ? @"" : name;
    editor.initialHTML = html;
    editor.prompt = prompt;
    editor.icon = icon;
    editor.permissions = permissions;
    __weak typeof(self) weakSelf = self;
    editor.saveCard = ^BOOL(NSString *cardTitle, NSString *source, NSString *symbol, NSArray<NSString *> *modules, NSString **errorMessage) {
        return [weakSelf saveTitle:cardTitle html:source icon:symbol permissions:modules
                      logicResource:logicResource errorMessage:errorMessage];
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:editor];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)importHTML {
    UTType *orb = [UTType exportedTypeWithIdentifier:@"com.orbspace.orb-package" conformingToType:UTTypeData];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[orb, UTTypeHTML] asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    if ([url.pathExtension.lowercaseString isEqualToString:@"orb"]) {
        [self afterDismissController:controller perform:^{ [self openOrbPackageAtURL:url]; }];
        return;
    }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:url error:NULL];
    NSData *data = [file readDataUpToLength:OSHTMLLimit + 1 error:NULL];
    [file closeAndReturnError:NULL];
    if (scoped) [url stopAccessingSecurityScopedResource];
    NSString *html = data.length && data.length <= OSHTMLLimit ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    void (^showResult)(void) = ^{
        if (!html.length) {
            OSShowMessage(self, @"无法读取 HTML", @"请选择有内容且不超过 512 KB 的 UTF-8 HTML 文件。");
            return;
        }
        [self editTitle:@"导入 HTML" name:url.URLByDeletingPathExtension.lastPathComponent html:html
            prompt:nil icon:@"doc.text" permissions:@[@"storage"] logicResource:nil];
    };
    [self afterDismissController:controller perform:showResult];
}

- (void)afterDismissController:(UIViewController *)controller perform:(void (^)(void))showResult {
    id<UIViewControllerTransitionCoordinator> transition = controller.transitionCoordinator;
    if (controller.isBeingDismissed && transition &&
        [transition animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
            showResult();
        }]) {
        return;
    }
    if (controller && self.presentedViewController == controller) [controller dismissViewControllerAnimated:YES completion:showResult];
    else dispatch_async(dispatch_get_main_queue(), showResult);
}

- (void)receiveOrbPackage {
    [self.view endEditing:YES];
    __weak typeof(self) weakSelf = self;
    OSOrbShareViewController *transfer = [[OSOrbShareViewController alloc] initWithReceiveHandler:^(NSData *data) {
        [weakSelf verifyOrbPackage:data];
    }];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:transfer];
    navigation.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)openOrbPackageAtURL:(NSURL *)url {
    if (!url.isFileURL || ![url.pathExtension.lowercaseString isEqualToString:@"orb"]) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(OSOrbImportQueue(), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        __block NSData *package;
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        [coordinator coordinateReadingItemAtURL:url options:0 error:NULL byAccessor:^(NSURL *readingURL) {
            NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:readingURL error:NULL];
            package = [file readDataUpToLength:OSOrbPackage.maximumArchiveBytes + 1 error:NULL];
            [file closeAndReturnError:NULL];
        }];
        if (scoped) [url stopAccessingSecurityScopedResource];
        [weakSelf decodeOrbPackage:package];
    });
}

- (void)verifyOrbPackage:(NSData *)package {
    __weak typeof(self) weakSelf = self;
    dispatch_async(OSOrbImportQueue(), ^{ [weakSelf decodeOrbPackage:package]; });
}

- (void)decodeOrbPackage:(NSData *)package {
    NSError *error = nil;
    OSAppManifest *card = package ? [OSOrbPackage importedManifestFromData:package error:&error] : nil;
    id entry = card ?: error ?: [NSError errorWithDomain:@"OrbSpace.Import" code:1
        userInfo:@{NSLocalizedDescriptionKey: @"无法读取 .orb 应用包。"}];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) screen = weakSelf;
        if (!screen) return;
        if (!screen->_pendingOrbImports) screen->_pendingOrbImports = [NSMutableArray array];
        if (screen->_pendingOrbImports.count < 8) [screen->_pendingOrbImports addObject:entry];
        else screen->_orbImportOverflow = YES;
        [screen presentPendingOrb];
    });
}

- (void)presentPendingOrb {
    if (!self.viewIfLoaded.window || (self.navigationController && self.navigationController.topViewController != self) ||
        self.presentedViewController || _presentingOrbImport || _generationID) return;
    id entry = _pendingOrbImports.firstObject;
    if (entry) [_pendingOrbImports removeObjectAtIndex:0];
    else if (_orbImportOverflow) {
        _orbImportOverflow = NO;
        entry = [NSError errorWithDomain:@"OrbSpace.Import" code:2
            userInfo:@{NSLocalizedDescriptionKey: @"待确认的应用包过多，部分文件需要重新打开。"}];
    }
    if (!entry) return;
    _presentingOrbImport = YES;
    OSAppManifest *card = [entry isKindOfClass:OSAppManifest.class] ? entry : nil;
    NSString *message;
    if (card) {
        NSDictionary<NSString *, NSString *> *labels = OSBridgeHub.builtInModuleLabels;
        NSMutableArray<NSString *> *requested = [NSMutableArray array];
        for (NSString *module in card.permissions) [requested addObject:labels[module] ?: module];
        NSString *description = requested.count ? [requested componentsJoinedByString:@"、"] : @"无";
        message = [NSString stringWithFormat:@"声明的能力：%@\n将保存为独立卡片。授权可在卡片内开启。", description];
    } else {
        message = [entry localizedDescription];
    }
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:card.title ?: @"无法导入应用包"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakConfirm = confirm;
    [confirm addAction:[UIAlertAction actionWithTitle:card ? @"取消" : @"确定" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        [weakSelf finishOrbAlert:weakConfirm];
    }]];
    if (card) [confirm addAction:[UIAlertAction actionWithTitle:@"导入为新卡片" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        typeof(self) screen = weakSelf;
        if (!screen) return;
        // Assign this instance its own empty authorization set before it can be opened.
        NSString *grantKey = [@"OrbGrants." stringByAppendingString:card.appId];
        [NSUserDefaults.standardUserDefaults setObject:@[] forKey:grantKey];
        NSString *failure = nil;
        if (![screen persistCard:card errorMessage:&failure]) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:grantKey];
            NSError *error = [NSError errorWithDomain:@"OrbSpace.Import" code:3
                userInfo:@{NSLocalizedDescriptionKey: failure ?: @"无法保存应用包。"}];
            [screen->_pendingOrbImports insertObject:error atIndex:0];
        }
        [screen finishOrbAlert:weakConfirm];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)finishOrbAlert:(UIAlertController *)alert {
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^finished)(void) = ^{
            self->_presentingOrbImport = NO;
            [self presentPendingOrb];
        };
        id<UIViewControllerTransitionCoordinator> transition = alert.transitionCoordinator;
        if (alert.isBeingDismissed && transition &&
            [transition animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                finished();
            }]) return;
        if (alert && self.presentedViewController == alert) [alert dismissViewControllerAnimated:YES completion:finished];
        else finished();
    });
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self submitPrompt];
    return NO;
}

- (void)showAISettings {
    if (_generationID) return;
    [_prompt resignFirstResponder];
    OSAISettingsViewController *settings = [[OSAISettingsViewController alloc] initWithConfiguration:_aiConfiguration];
    [self.navigationController pushViewController:settings animated:YES];
}

- (void)openDraftForPrompt:(NSString *)prompt {
    NSString *html = @"<!doctype html>\n<html lang=\"zh-CN\">\n<head>\n"
        "<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n"
        "<style>body{font:1rem system-ui;margin:2rem;color-scheme:light dark}</style>\n"
        "</head>\n<body><h1>我的微应用</h1></body>\n</html>";
    [self editTitle:@"新建卡片草稿" name:@"我的微应用" html:html prompt:prompt icon:@"sparkles"
        permissions:@[@"storage"] logicResource:nil];
}

- (void)submitPrompt {
    NSString *prompt = [_prompt.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (_generationID || !prompt.length) return;
    if (prompt.length > 2000) {
        OSShowMessage(self, @"需求过长", @"请将生成需求控制在 2000 个字符内。");
        return;
    }
    [_prompt resignFirstResponder];
    OSCardGenerator generator = self.generateCard;
    NSTimeInterval timeout = generator ? 45 : 90;
    if (!generator) {
        OSAIProvider provider = _aiConfiguration.selectedProvider;
        NSError *keychainError = nil;
        NSString *apiKey = [_aiConfiguration APIKeyForProvider:provider error:&keychainError];
        if (keychainError) {
            OSShowMessage(self, @"无法读取 API Key", keychainError.localizedDescription);
            return;
        }
        if (!apiKey) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"尚未配置 API Key"
                message:@"在 AI 设置中选择服务商并保存自己的 API Key，即可生成卡片。"
                preferredStyle:UIAlertControllerStyleAlert];
            __weak typeof(self) weakSelf = self;
            __weak UIAlertController *weakAlert = alert;
            [alert addAction:[UIAlertAction actionWithTitle:@"打开 AI 设置" style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *action) {
                    [weakSelf afterDismissController:weakAlert perform:^{ [weakSelf showAISettings]; }];
                }]];
            [alert addAction:[UIAlertAction actionWithTitle:@"打开本地草稿" style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *action) {
                    [weakSelf afterDismissController:weakAlert perform:^{ [weakSelf openDraftForPrompt:prompt]; }];
                }]];
            [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel
                handler:^(UIAlertAction *action) { [weakSelf finishOrbAlert:weakAlert]; }]];
            [self presentViewController:alert animated:YES completion:nil];
            return;
        }
        NSString *model = [_aiConfiguration modelForProvider:provider];
        generator = ^(NSString *request, OSCardGenerationCompletion completion) {
            [OSAICardGenerator generateCardForPrompt:request provider:provider model:model APIKey:apiKey completion:completion];
        };
    }
    NSUUID *requestID = NSUUID.UUID;
    _generationID = requestID;
    _send.enabled = NO;
    self.navigationItem.leftBarButtonItem.enabled = NO;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    _grid.userInteractionEnabled = NO;
    _progress.hidden = NO;
    [_progress startAnimating];
    __weak typeof(self) weakSelf = self;
    void (^finish)(NSString *, NSString *, NSError *) = ^(NSString *title, NSString *html, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finishGeneration:requestID title:title html:html prompt:prompt error:error]; });
    };
    generator(prompt, finish);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{ finish(nil, nil, nil); });
}

- (void)finishGeneration:(NSUUID *)requestID title:(NSString *)title html:(NSString *)html
                   prompt:(NSString *)prompt error:(NSError *)error {
    if (![_generationID isEqual:requestID]) return;
    _generationID = nil;
    _send.enabled = YES;
    self.navigationItem.leftBarButtonItem.enabled = YES;
    self.navigationItem.rightBarButtonItem.enabled = YES;
    _grid.userInteractionEnabled = YES;
    [_progress stopAnimating];
    _progress.hidden = YES;
    if (error || !html.length || [html lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > OSHTMLLimit) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"生成失败"
            message:error.localizedDescription ?: @"生成超时，或返回的 HTML 为空或超出 512 KB。"
            preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        __weak UIAlertController *weakAlert = alert;
        [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleCancel
            handler:^(UIAlertAction *action) { [weakSelf finishOrbAlert:weakAlert]; }]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self editTitle:@"检查生成结果" name:title ?: @"我的微应用" html:html prompt:prompt icon:@"sparkles"
        permissions:@[@"storage"] logicResource:nil];
}
@end
