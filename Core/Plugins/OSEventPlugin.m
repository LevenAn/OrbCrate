#import "OSEventPlugin.h"
#import "OSAppManifest.h"
#import <EventKit/EventKit.h>
#import <math.h>

static NSDate *OSDateFromEpochMilliseconds(id value) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return nil;
    double milliseconds = [value doubleValue];
    if (!isfinite(milliseconds) || fabs(milliseconds) > 8.64e15) return nil;
    return [NSDate dateWithTimeIntervalSince1970:milliseconds / 1000.0];
}

typedef NSString *(^OSEventSave)(EKEventStore *store, NSError **error);

@interface OSEventWriter : NSObject
- (void)confirmAndSave:(OSEventSave)save entity:(EKEntityType)entity
              context:(OSBridgeContext *)context summary:(NSString *)summary completion:(OSBridgeCompletion)completion;
- (void)cancel;
@end

@implementation OSEventWriter {
    EKEventStore *_store;
    __weak UIAlertController *_notice;
    NSUUID *_operation;
    OSBridgeCompletion _completion;
}

- (void)confirmAndSave:(OSEventSave)save entity:(EKEntityType)entity
              context:(OSBridgeContext *)context summary:(NSString *)summary completion:(OSBridgeCompletion)completion {
    UIViewController *presenter = context.presenter;
    if (_operation || !presenter.viewIfLoaded.window || presenter.presentedViewController) {
        completion(nil, @"当前无法打开确认界面");
        return;
    }
    NSUUID *operation = NSUUID.UUID;
    _operation = operation;
    _completion = [completion copy];
    NSString *heading = entity == EKEntityTypeEvent ? @"添加到日历" : @"添加到提醒事项";
    NSString *message = [NSString stringWithFormat:@"%@\n\n%@", context.manifest.title, summary];
    UIAlertController *notice = [UIAlertController alertControllerWithTitle:heading message:message preferredStyle:UIAlertControllerStyleAlert];
    _notice = notice;
    __weak typeof(self) weakSelf = self;
    __weak UIViewController *weakPresenter = presenter;
    [notice addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        [weakSelf finish:operation result:nil error:@"用户取消了添加"];
    }]];
    [notice addAction:[UIAlertAction actionWithTitle:@"添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [weakSelf requestAccessFor:entity operation:operation presenter:weakPresenter save:save];
    }]];
    [presenter presentViewController:notice animated:YES completion:nil];
}

- (void)requestAccessFor:(EKEntityType)entity operation:(NSUUID *)operation
              presenter:(UIViewController *)presenter save:(OSEventSave)save {
    if (![_operation isEqual:operation]) return;
    _notice = nil;
    if (!_store) _store = [EKEventStore new];
    __weak typeof(self) weakSelf = self;
    __weak UIViewController *weakPresenter = presenter;
    EKEventStoreRequestAccessCompletionHandler access = ^(BOOL granted, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) writer = weakSelf;
            if (!writer || ![writer->_operation isEqual:operation]) return;
            if (!granted || error) {
                [writer finish:operation result:nil error:@"系统未授予日历或提醒事项权限"];
                return;
            }
            if (!weakPresenter.viewIfLoaded.window) {
                [writer finish:operation result:nil error:@"卡片已关闭"];
                return;
            }
            NSError *saveError;
            NSString *identifier = save(writer->_store, &saveError);
            if (saveError) {
                [writer finish:operation result:nil error:@"系统未能保存该项目，请检查默认日历或提醒列表"];
                return;
            }
            [writer finish:operation result:@{@"saved": @YES, @"id": identifier ?: (id)NSNull.null} error:nil];
        });
    };
    if (@available(iOS 17.0, *)) {
        if (entity == EKEntityTypeEvent) [_store requestWriteOnlyAccessToEventsWithCompletion:access];
        else [_store requestFullAccessToRemindersWithCompletion:access];
    } else {
        [_store requestAccessToEntityType:entity completion:access];
    }
}

- (void)finish:(NSUUID *)operation result:(NSDictionary *)result error:(NSString *)error {
    if (!operation || ![_operation isEqual:operation]) return;
    OSBridgeCompletion completion = _completion;
    _operation = nil;
    _completion = nil;
    _notice = nil;
    completion(result, error);
}

- (void)cancel {
    [_notice dismissViewControllerAnimated:YES completion:nil];
    [self finish:_operation result:nil error:@"系统写入已取消"];
}

@end

static NSString *OSValidatedTitle(NSDictionary *params) {
    NSString *title = params[@"title"];
    if (![title isKindOfClass:NSString.class] || title.length > 100) return nil;
    return [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSString *OSValidatedNotes(NSDictionary *params) {
    id notes = params[@"notes"];
    if (!notes || notes == NSNull.null) return @"";
    return [notes isKindOfClass:NSString.class] && [notes length] <= 500 ? notes : nil;
}

static NSString *OSDateLabel(NSDate *date) {
    return [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
}

static NSError *OSEventWriteError(void) {
    return [NSError errorWithDomain:@"com.orbspace.eventkit" code:1 userInfo:nil];
}

@implementation OSCalendarPlugin {
    OSEventWriter *_writer;
}
- (NSString *)moduleName { return @"calendar"; }
- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    NSString *title = OSValidatedTitle(params);
    NSString *notes = OSValidatedNotes(params);
    NSDate *start = OSDateFromEpochMilliseconds(params[@"start"]);
    NSDate *end = OSDateFromEpochMilliseconds(params[@"end"]);
    if (![action isEqualToString:@"create"] || !title.length || !notes || !start || !end || [end compare:start] != NSOrderedDescending) {
        completion(nil, @"需要有效的标题、开始时间和结束时间，时间使用 Unix 毫秒");
        return;
    }
    NSString *summary = [NSString stringWithFormat:@"%@\n%@ – %@\n%@", title, OSDateLabel(start), OSDateLabel(end), notes];
    if (!_writer) _writer = [OSEventWriter new];
    [_writer confirmAndSave:^NSString *(EKEventStore *store, NSError **error) {
        EKEvent *event = [EKEvent eventWithEventStore:store];
        event.calendar = store.defaultCalendarForNewEvents;
        event.title = title;
        event.notes = notes;
        event.startDate = start;
        event.endDate = end;
        if (!event.calendar || ![store saveEvent:event span:EKSpanThisEvent commit:YES error:error]) {
            if (!*error) *error = OSEventWriteError();
            return nil;
        }
        return event.eventIdentifier;
    } entity:EKEntityTypeEvent context:context summary:summary completion:completion];
}
- (void)cancelPendingOperations { [_writer cancel]; }
@end

@implementation OSRemindersPlugin {
    OSEventWriter *_writer;
}
- (NSString *)moduleName { return @"reminders"; }
- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    NSString *title = OSValidatedTitle(params);
    NSString *notes = OSValidatedNotes(params);
    id requestedDue = params[@"due"];
    NSDate *due = OSDateFromEpochMilliseconds(requestedDue);
    if (![action isEqualToString:@"create"] || !title.length || !notes || (requestedDue && requestedDue != NSNull.null && !due)) {
        completion(nil, @"需要有效的标题，到期时间可选并使用 Unix 毫秒");
        return;
    }
    NSString *summary = [NSString stringWithFormat:@"%@\n%@\n%@", title, due ? OSDateLabel(due) : @"无到期时间", notes];
    if (!_writer) _writer = [OSEventWriter new];
    [_writer confirmAndSave:^NSString *(EKEventStore *store, NSError **error) {
        EKReminder *reminder = [EKReminder reminderWithEventStore:store];
        reminder.calendar = store.defaultCalendarForNewReminders;
        reminder.title = title;
        reminder.notes = notes;
        if (due) {
            NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
            reminder.dueDateComponents = [calendar components:NSCalendarUnitYear | NSCalendarUnitMonth |
                NSCalendarUnitDay | NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitCalendar |
                NSCalendarUnitTimeZone fromDate:due];
        }
        if (!reminder.calendar || ![store saveReminder:reminder commit:YES error:error]) {
            if (!*error) *error = OSEventWriteError();
            return nil;
        }
        return reminder.calendarItemIdentifier;
    } entity:EKEntityTypeReminder context:context summary:summary completion:completion];
}
- (void)cancelPendingOperations { [_writer cancel]; }
@end
