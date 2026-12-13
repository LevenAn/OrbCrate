#import "OSDevicePlugin.h"
#import "OSAppManifest.h"
#import <UserNotifications/UserNotifications.h>

@implementation OSDevicePlugin
- (NSString *)moduleName { return @"device"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    if ([action isEqualToString:@"haptic"]) {
        UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [feedback impactOccurred];
        completion(@YES, nil);
        return;
    }
    UIViewController *presenter = context.presenter;
    if (!presenter.viewIfLoaded.window || presenter.presentedViewController) {
        completion(nil, @"请先关闭当前弹窗");
        return;
    }
    if ([action isEqualToString:@"share"]) {
        NSString *text = params[@"text"];
        if (![text isKindOfClass:NSString.class] || !text.length || text.length > 4096) {
            completion(nil, @"分享文字长度需为 1–4096 个字符");
            return;
        }
        UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[text] applicationActivities:nil];
        sheet.popoverPresentationController.sourceView = presenter.view;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds), 20, 1, 1);
        [presenter presentViewController:sheet animated:YES completion:^{ completion(@YES, nil); }];
        return;
    }
    NSString *title = params[@"title"];
    NSString *body = params[@"body"];
    NSNumber *seconds = params[@"seconds"];
    if (![action isEqualToString:@"notify"] || ![title isKindOfClass:NSString.class] || !title.length ||
        title.length > 80 || ![body isKindOfClass:NSString.class] || body.length > 240 ||
        ![seconds isKindOfClass:NSNumber.class] || seconds.doubleValue < 1 || seconds.doubleValue > 604800) {
        completion(nil, @"提醒需要标题、正文和 1–604800 秒的延时");
        return;
    }
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"添加本地提醒"
        message:[NSString stringWithFormat:@"%@\n%@\n%.0f 秒后提醒", title, body, seconds.doubleValue]
        preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *item) {
        completion(nil, @"已取消提醒");
    }]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"添加" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *item) {
        UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
        [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
            completionHandler:^(BOOL granted, __unused NSError *error) {
                if (!granted) {
                    completion(nil, @"系统通知权限未开启");
                    return;
                }
                UNMutableNotificationContent *content = [UNMutableNotificationContent new];
                content.title = title;
                content.body = body;
                content.sound = UNNotificationSound.defaultSound;
                UNTimeIntervalNotificationTrigger *trigger = [UNTimeIntervalNotificationTrigger triggerWithTimeInterval:seconds.doubleValue repeats:NO];
                NSString *identifier = [context.manifest.appId stringByAppendingString:NSUUID.UUID.UUIDString];
                UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:identifier content:content trigger:trigger];
                [center addNotificationRequest:request withCompletionHandler:^(NSError *scheduleError) {
                    completion(scheduleError ? nil : identifier, scheduleError ? @"无法添加提醒" : nil);
                }];
            }];
    }]];
    [presenter presentViewController:confirm animated:YES completion:nil];
}
@end
