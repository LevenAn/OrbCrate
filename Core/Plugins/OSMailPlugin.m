#import "OSMailPlugin.h"
#import <MessageUI/MessageUI.h>

@interface OSMailPlugin () <MFMailComposeViewControllerDelegate>
@end

@implementation OSMailPlugin {
    __weak MFMailComposeViewController *_composer;
    OSBridgeCompletion _completion;
}

- (NSString *)moduleName { return @"mail"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    if ([action isEqualToString:@"canSend"]) {
        completion(@([MFMailComposeViewController canSendMail]), nil);
        return;
    }
    NSArray *recipients = params[@"to"] ?: @[];
    NSString *subject = params[@"subject"] ?: @"";
    NSString *body = params[@"body"] ?: @"";
    if (![action isEqualToString:@"compose"] || ![recipients isKindOfClass:NSArray.class] ||
        recipients.count > 10 || ![subject isKindOfClass:NSString.class] || subject.length > 160 ||
        ![body isKindOfClass:NSString.class] || body.length > 8192) {
        completion(nil, @"邮件参数无效");
        return;
    }
    NSCharacterSet *invalidAddressCharacters = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (id address in recipients) {
        if (![address isKindOfClass:NSString.class] || [address length] > 254 ||
            ![address containsString:@"@"] || [address rangeOfCharacterFromSet:invalidAddressCharacters].location != NSNotFound) {
            completion(nil, @"请提供有效的收件人地址");
            return;
        }
    }
    UIViewController *presenter = context.presenter;
    if (_completion || !presenter.viewIfLoaded.window || presenter.presentedViewController) {
        completion(nil, @"请先关闭当前弹窗");
        return;
    }
    if (![MFMailComposeViewController canSendMail]) {
        completion(nil, @"此设备没有配置可发送邮件的系统账户");
        return;
    }
    MFMailComposeViewController *composer = [MFMailComposeViewController new];
    composer.mailComposeDelegate = self;
    composer.modalInPresentation = YES;
    [composer setToRecipients:recipients];
    [composer setSubject:subject];
    [composer setMessageBody:body isHTML:NO];
    _composer = composer;
    _completion = [completion copy];
    [presenter presentViewController:composer animated:YES completion:nil];
}

- (void)mailComposeController:(MFMailComposeViewController *)controller
           didFinishWithResult:(MFMailComposeResult)result error:(NSError *)error {
    if (controller != _composer) return;
    NSString *status = nil;
    switch (result) {
        case MFMailComposeResultCancelled: status = @"cancelled"; break;
        case MFMailComposeResultSaved: status = @"saved"; break;
        case MFMailComposeResultSent: status = @"sent"; break;
        case MFMailComposeResultFailed: status = nil; break;
    }
    OSBridgeCompletion completion = _completion;
    _completion = nil;
    _composer = nil;
    [controller dismissViewControllerAnimated:YES completion:^{
        completion(status && !error ? @{@"status": status} : nil, status && !error ? nil : @"系统邮件操作失败");
    }];
}

- (void)cancelPendingOperations {
    MFMailComposeViewController *composer = _composer;
    OSBridgeCompletion completion = _completion;
    _completion = nil;
    _composer = nil;
    [composer dismissViewControllerAnimated:NO completion:nil];
    if (completion) completion(nil, @"邮件操作已取消");
}
@end
