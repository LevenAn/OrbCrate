#import "OSAISettingsViewController.h"
#import "OSAIConfiguration.h"

static UILabel *OSAIFormLabel(NSString *text, UIFontTextStyle textStyle, UIColor *color) {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:textStyle];
    label.textColor = color;
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    return label;
}

static UITextField *OSAIFormField(NSString *label) {
    UITextField *field = [UITextField new];
    field.accessibilityLabel = label;
    field.borderStyle = UITextBorderStyleRoundedRect;
    field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    field.adjustsFontForContentSizeCategory = YES;
    field.keyboardType = UIKeyboardTypeASCIICapable;
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.spellCheckingType = UITextSpellCheckingTypeNo;
    return field;
}

@implementation OSAISettingsViewController {
    OSAIConfiguration *_configuration;
    UISegmentedControl *_providers;
    UITextField *_modelField;
    UITextField *_keyField;
    UILabel *_keyStatus;
    UIButton *_removeKeyButton;
}

- (instancetype)initWithConfiguration:(OSAIConfiguration *)configuration {
    self = [super initWithNibName:nil bundle:nil];
    if (self) _configuration = configuration;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"AI 设置";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存"
        style:UIBarButtonItemStyleDone target:self action:@selector(save)];

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:scroll];

    UILabel *providerLabel = OSAIFormLabel(@"服务商", UIFontTextStyleHeadline, UIColor.labelColor);
    _providers = [[UISegmentedControl alloc] initWithItems:@[@"OpenAI", @"Claude", @"DeepSeek"]];
    _providers.accessibilityLabel = @"AI 服务商";
    _providers.selectedSegmentIndex = _configuration.selectedProvider;
    [_providers addTarget:self action:@selector(providerChanged) forControlEvents:UIControlEventValueChanged];

    UILabel *modelLabel = OSAIFormLabel(@"模型 ID", UIFontTextStyleHeadline, UIColor.labelColor);
    _modelField = OSAIFormField(@"模型 ID");
    _modelField.returnKeyType = UIReturnKeyNext;
    [_modelField addTarget:self action:@selector(focusKeyField) forControlEvents:UIControlEventEditingDidEndOnExit];

    UILabel *keyLabel = OSAIFormLabel(@"API Key", UIFontTextStyleHeadline, UIColor.labelColor);
    _keyField = OSAIFormField(@"API Key");
    _keyField.secureTextEntry = YES;
    _keyField.returnKeyType = UIReturnKeyDone;
    [_keyField addTarget:self action:@selector(save) forControlEvents:UIControlEventEditingDidEndOnExit];
    _keyStatus = OSAIFormLabel(nil, UIFontTextStyleFootnote, UIColor.secondaryLabelColor);

    UIButtonConfiguration *remove = [UIButtonConfiguration plainButtonConfiguration];
    remove.title = @"删除此服务商的 API Key";
    remove.baseForegroundColor = UIColor.systemRedColor;
    _removeKeyButton = [UIButton buttonWithConfiguration:remove primaryAction:nil];
    _removeKeyButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [_removeKeyButton addTarget:self action:@selector(confirmRemoveKey) forControlEvents:UIControlEventTouchUpInside];

    UILabel *privacy = OSAIFormLabel(@"密钥保存在本机钥匙串。生成卡片时，你提交的需求和用于认证的密钥会发送到所选服务商的官方 API。",
        UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    UIStackView *form = [[UIStackView alloc] initWithArrangedSubviews:@[
        providerLabel, _providers, modelLabel, _modelField, keyLabel, _keyField, _keyStatus, _removeKeyButton, privacy
    ]];
    form.translatesAutoresizingMaskIntoConstraints = NO;
    form.axis = UILayoutConstraintAxisVertical;
    form.spacing = 8;
    [form setCustomSpacing:22 afterView:_providers];
    [form setCustomSpacing:22 afterView:_modelField];
    [form setCustomSpacing:16 afterView:_removeKeyButton];
    [scroll addSubview:form];

    NSLayoutConstraint *width = [form.widthAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.widthAnchor constant:-40];
    width.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
        [scroll.contentLayoutGuide.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
        [form.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [form.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [form.centerXAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.centerXAnchor],
        [form.widthAnchor constraintLessThanOrEqualToConstant:540],
        width,
        [_modelField.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [_keyField.heightAnchor constraintGreaterThanOrEqualToConstant:44],
        [_removeKeyButton.heightAnchor constraintGreaterThanOrEqualToConstant:44]
    ]];
    [self loadProviderForm];
}

- (OSAIProvider)formProvider {
    return (OSAIProvider)_providers.selectedSegmentIndex;
}

- (void)providerChanged {
    [self.view endEditing:YES];
    [self loadProviderForm];
}

- (void)loadProviderForm {
    OSAIProvider provider = self.formProvider;
    _modelField.text = [_configuration modelForProvider:provider];
    _keyField.text = nil;
    [self refreshKeyStatus];
}

- (void)refreshKeyStatus {
    NSError *error = nil;
    BOOL hasKey = [_configuration APIKeyForProvider:self.formProvider error:&error].length > 0;
    _keyField.placeholder = hasKey ? @"留空以保留当前密钥" : @"输入此服务商的 API Key";
    _keyStatus.text = error ? @"暂时无法读取钥匙串中的密钥。" : (hasKey ? @"此服务商的密钥已保存。" : @"此服务商尚未保存密钥。");
    _removeKeyButton.hidden = !hasKey;
}

- (void)focusKeyField {
    [_keyField becomeFirstResponder];
}

- (void)save {
    NSCharacterSet *whitespace = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *model = [(_modelField.text ?: @"") stringByTrimmingCharactersInSet:whitespace];
    if (!model.length) {
        [self showMessage:@"请输入服务商支持的模型 ID。"];
        return;
    }
    NSString *key = [(_keyField.text ?: @"") stringByTrimmingCharactersInSet:whitespace];
    OSAIProvider provider = self.formProvider;
    NSError *error = nil;
    if (![_configuration saveAPIKey:key.length ? key : nil model:model forProvider:provider error:&error]) {
        [self showMessage:error.localizedDescription ?: @"无法保存 AI 配置。"];
        return;
    }
    _configuration.selectedProvider = provider;
    _keyField.text = nil;
    [self.view endEditing:YES];
    if (self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    } else {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)confirmRemoveKey {
    OSAIProvider provider = self.formProvider;
    NSString *title = [NSString stringWithFormat:@"删除 %@ 的 API Key？", [OSAIConfiguration displayNameForProvider:provider]];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        [weakSelf removeKeyForProvider:provider];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)removeKeyForProvider:(OSAIProvider)provider {
    NSError *error = nil;
    NSString *model = [_configuration modelForProvider:provider];
    if (![_configuration saveAPIKey:@"" model:model forProvider:provider error:&error]) {
        [self showMessage:error.localizedDescription ?: @"无法删除密钥。"];
        return;
    }
    _keyField.text = nil;
    [self refreshKeyStatus];
}

- (void)showMessage:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"AI 设置" message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
