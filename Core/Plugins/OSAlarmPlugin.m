#import "OSAlarmPlugin.h"
#import "OSAppManifest.h"
#import <UserNotifications/UserNotifications.h>
#include <math.h>

@implementation OSAlarmPlugin {
    NSUUID *_scheduleToken;
    OSBridgeCompletion _scheduleCompletion;
    __weak UIAlertController *_confirmation;
}

- (NSString *)moduleName { return @"alarm"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    NSString *prefix = [NSString stringWithFormat:@"orb-alarm.%@.", context.manifest.appId];
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    if ([action isEqualToString:@"list"]) {
        [center getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest *> *requests) {
            NSMutableArray *alarms = [NSMutableArray array];
            for (UNNotificationRequest *request in requests) {
                if (![request.identifier hasPrefix:prefix]) continue;
                NSNumber *timestamp = request.content.userInfo[@"timestampMs"];
                if (timestamp) [alarms addObject:@{@"id": request.identifier, @"title": request.content.title, @"timestampMs": timestamp}];
            }
            [alarms sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"timestampMs" ascending:YES]]];
            completion(@{@"alarms": alarms}, nil);
        }];
        return;
    }
    if ([action isEqualToString:@"cancel"]) {
        NSString *identifier = params[@"id"];
        if (![identifier isKindOfClass:NSString.class] || ![identifier hasPrefix:prefix] ||
            ![[NSUUID alloc] initWithUUIDString:[identifier substringFromIndex:prefix.length]]) {
            completion(nil, @"闹钟 ID 无效");
            return;
        }
        [center removePendingNotificationRequestsWithIdentifiers:@[identifier]];
        completion(@YES, nil);
        return;
    }

    NSString *title = params[@"title"];
    NSString *body = params[@"body"] ?: @"";
    NSNumber *timestamp = params[@"timestampMs"];
    if (![action isEqualToString:@"schedule"] || ![title isKindOfClass:NSString.class] || !title.length || title.length > 80 ||
        ![body isKindOfClass:NSString.class] || body.length > 240 || ![timestamp isKindOfClass:NSNumber.class] ||
        !isfinite(timestamp.doubleValue)) {
        completion(nil, @"请提供标题和有效的闹钟时间");
        return;
    }
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:timestamp.doubleValue / 1000];
    if (date.timeIntervalSinceNow < 1 || date.timeIntervalSinceNow > 30 * 86400) {
        completion(nil, @"请选择未来 30 天内的时间");
        return;
    }
    UIViewController *presenter = context.presenter;
    if (_scheduleCompletion || !presenter.viewIfLoaded.window || presenter.presentedViewController) {
        completion(nil, @"请先关闭当前弹窗");
        return;
    }

    NSUUID *token = NSUUID.UUID;
    _scheduleToken = token;
    _scheduleCompletion = [completion copy];
    NSString *when = [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterMediumStyle];
    NSString *prompt = [NSString stringWithFormat:@"%@\n%@\n%@", title, body, when];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"添加定时通知" message:prompt preferredStyle:UIAlertControllerStyleAlert];
    _confirmation = alert;
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *item) {
        [weakSelf completeSchedule:token result:nil error:@"已取消定时通知"];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *item) {
        [weakSelf authorizeSchedule:token prefix:prefix date:date title:title body:body];
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)authorizeSchedule:(NSUUID *)token prefix:(NSString *)prefix date:(NSDate *)date
                   title:(NSString *)title body:(NSString *)body {
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    __weak typeof(self) weakSelf = self;
    [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
        completionHandler:^(BOOL granted, NSError *error) {
        if (!granted || error) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf completeSchedule:token result:nil error:@"系统通知权限未开启"]; });
            return;
        }
        [center getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest *> *requests) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf addSchedule:token prefix:prefix date:date title:title body:body requests:requests];
            });
        }];
    }];
}

- (void)addSchedule:(NSUUID *)token prefix:(NSString *)prefix date:(NSDate *)date title:(NSString *)title
               body:(NSString *)body requests:(NSArray<UNNotificationRequest *> *)requests {
    if (_scheduleToken != token) return;
    NSUInteger count = 0;
    for (UNNotificationRequest *request in requests) {
        if ([request.identifier hasPrefix:prefix]) count++;
    }
    if (count >= 12 || requests.count >= 48 || date.timeIntervalSinceNow < 1) {
        [self completeSchedule:token result:nil error:@"时间已过或待触发通知已达上限"];
        return;
    }
    NSString *identifier = [prefix stringByAppendingString:token.UUIDString];
    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.title = title;
    content.body = body;
    content.sound = UNNotificationSound.defaultSound;
    content.userInfo = @{@"timestampMs": @(date.timeIntervalSince1970 * 1000)};
    UNTimeIntervalNotificationTrigger *trigger = [UNTimeIntervalNotificationTrigger
        triggerWithTimeInterval:MAX(1.0, date.timeIntervalSinceNow) repeats:NO];
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:identifier content:content trigger:trigger];
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    __weak typeof(self) weakSelf = self;
    [center addNotificationRequest:request withCompletionHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) plugin = weakSelf;
            if (!plugin || plugin->_scheduleToken != token) {
                if (!error) [UNUserNotificationCenter.currentNotificationCenter removePendingNotificationRequestsWithIdentifiers:@[identifier]];
                return;
            }
            [plugin completeSchedule:token result:error ? nil : @{@"id": identifier} error:error ? @"无法添加定时通知" : nil];
        });
    }];
}

- (void)completeSchedule:(NSUUID *)token result:(id)result error:(NSString *)error {
    if (!_scheduleCompletion || _scheduleToken != token) return;
    OSBridgeCompletion completion = _scheduleCompletion;
    _scheduleCompletion = nil;
    _scheduleToken = nil;
    _confirmation = nil;
    completion(result, error);
}

- (void)cancelPendingOperations {
    [_confirmation dismissViewControllerAnimated:NO completion:nil];
    [self completeSchedule:_scheduleToken result:nil error:@"定时通知操作已取消"];
}
@end
