#import "OSHealthPlugin.h"
#import <HealthKit/HealthKit.h>

@implementation OSHealthPlugin {
    HKHealthStore *_store;
    BOOL _requestInProgress;
}

- (NSString *)moduleName { return @"health"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    if (![action isEqualToString:@"getSummary"]) {
        completion(nil, @"未知健康操作");
        return;
    }
    id enabled = [NSBundle.mainBundle objectForInfoDictionaryKey:@"OrbSpaceHealthKitEnabled"];
    if (![enabled respondsToSelector:@selector(boolValue)] || ![enabled boolValue] ||
        ![HKHealthStore isHealthDataAvailable]) {
        completion(@{@"status": @"unavailable"}, nil);
        return;
    }
    if (_requestInProgress) {
        completion(nil, @"正在读取健康数据");
        return;
    }
    _requestInProgress = YES;
    OSBridgeCompletion finish = ^(id result, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_requestInProgress = NO;
            completion(result, error);
        });
    };
    if (!_store) _store = [HKHealthStore new];
    HKQuantityType *steps = [HKQuantityType quantityTypeForIdentifier:HKQuantityTypeIdentifierStepCount];
    HKQuantityType *heart = [HKQuantityType quantityTypeForIdentifier:HKQuantityTypeIdentifierHeartRate];
    NSSet *readTypes = [NSSet setWithObjects:steps, heart, nil];
    [_store requestAuthorizationToShareTypes:nil readTypes:readTypes completion:^(BOOL success, __unused NSError *error) {
        if (!success) {
            finish(@{@"status": @"unavailable"}, nil);
            return;
        }
        NSDate *now = NSDate.date;
        NSDate *start = [NSCalendar.currentCalendar startOfDayForDate:now];
        NSPredicate *today = [HKQuery predicateForSamplesWithStartDate:start endDate:now options:HKQueryOptionStrictStartDate];
        dispatch_group_t group = dispatch_group_create();
        __block NSNumber *stepCount;
        __block NSNumber *averageBPM;
        dispatch_group_enter(group);
        HKStatisticsQuery *stepQuery = [[HKStatisticsQuery alloc] initWithQuantityType:steps quantitySamplePredicate:today
            options:HKStatisticsOptionCumulativeSum completionHandler:^(__unused HKStatisticsQuery *query, HKStatistics *result, __unused NSError *queryError) {
                HKQuantity *quantity = result.sumQuantity;
                if (quantity) stepCount = @([quantity doubleValueForUnit:HKUnit.countUnit]);
                dispatch_group_leave(group);
            }];
        dispatch_group_enter(group);
        HKStatisticsQuery *heartQuery = [[HKStatisticsQuery alloc] initWithQuantityType:heart quantitySamplePredicate:today
            options:HKStatisticsOptionDiscreteAverage completionHandler:^(__unused HKStatisticsQuery *query, HKStatistics *result, __unused NSError *queryError) {
                HKQuantity *quantity = result.averageQuantity;
                HKUnit *bpm = [HKUnit.countUnit unitDividedByUnit:HKUnit.minuteUnit];
                if (quantity) averageBPM = @([quantity doubleValueForUnit:bpm]);
                dispatch_group_leave(group);
            }];
        [self->_store executeQuery:stepQuery];
        [self->_store executeQuery:heartQuery];
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            finish(@{@"status": stepCount || averageBPM ? @"ok" : @"noData",
                     @"steps": stepCount ?: (id)NSNull.null,
                     @"averageBPM": averageBPM ?: (id)NSNull.null}, nil);
        });
    }];
}
@end
