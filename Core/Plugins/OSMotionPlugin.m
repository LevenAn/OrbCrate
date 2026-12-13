#import "OSMotionPlugin.h"
#import <CoreMotion/CoreMotion.h>
#import <math.h>

static const NSUInteger OSGyroSampleLimit = 192;
static __weak OSMotionPlugin *OSGyroOwner;

static double OSMotionMilliseconds(id value, double fallback, double lower, double upper) {
    if (!value) return fallback;
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NAN;
    double number = [value doubleValue];
    return isfinite(number) && number >= lower && number <= upper ? number : NAN;
}

@interface OSGyroCapture : NSObject
@property (nonatomic, copy) OSBridgeCompletion completion;
@property (nonatomic, readonly) NSMutableArray<NSDictionary *> *samples;
@end

@implementation OSGyroCapture
- (instancetype)init {
    if ((self = [super init])) _samples = [NSMutableArray array];
    return self;
}
@end

@implementation OSMotionPlugin {
    CMMotionManager *_manager;
    OSGyroCapture *_capture;
}

- (NSString *)moduleName { return @"motion"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    if (![action isEqualToString:@"gyro"]) {
        completion(nil, @"未知传感器操作");
        return;
    }
    double duration = OSMotionMilliseconds(params[@"durationMs"], 750, 100, 3000);
    double interval = OSMotionMilliseconds(params[@"intervalMs"], 50, 16, 250);
    if (!isfinite(duration) || !isfinite(interval) || interval > duration) {
        completion(nil, @"陀螺仪时长须为 100–3000 毫秒，间隔须为 16–250 毫秒且不超过时长");
        return;
    }
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !context.presenter.viewIfLoaded.window) {
        completion(nil, @"请在前台打开卡片后读取陀螺仪");
        return;
    }
    if (OSGyroOwner) {
        completion(nil, @"陀螺仪正在采样");
        return;
    }
    static CMMotionManager *motionManager;
    static NSOperationQueue *sensorQueue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        motionManager = [CMMotionManager new];
        sensorQueue = [NSOperationQueue new];
        sensorQueue.name = @"com.orbspace.gyroscope";
        sensorQueue.maxConcurrentOperationCount = 1;
        sensorQueue.qualityOfService = NSQualityOfServiceUserInitiated;
    });
    if (!motionManager.isGyroAvailable) {
        completion(nil, @"此设备无可用陀螺仪");
        return;
    }

    _manager = motionManager;
    OSGyroOwner = self;
    OSGyroCapture *capture = [OSGyroCapture new];
    capture.completion = completion;
    _capture = capture;
    _manager.gyroUpdateInterval = interval / 1000;
    __weak typeof(self) weakSelf = self;
    [_manager startGyroUpdatesToQueue:sensorQueue withHandler:^(CMGyroData *sample, NSError *error) {
        if (error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishCapture:capture samples:nil error:@"无法读取陀螺仪数据"];
            });
            return;
        }
        if (!sample || capture.samples.count >= OSGyroSampleLimit) return;
        CMRotationRate rate = sample.rotationRate;
        if (!isfinite(sample.timestamp) || !isfinite(rate.x) || !isfinite(rate.y) || !isfinite(rate.z)) return;
        [capture.samples addObject:@{
            @"timestampMs": @(sample.timestamp * 1000), @"x": @(rate.x), @"y": @(rate.y), @"z": @(rate.z)
        }];
    }];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(duration * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        if (!owner || owner->_capture != capture) return;
        [owner->_manager stopGyroUpdates];
        [sensorQueue addOperationWithBlock:^{
            NSArray<NSDictionary *> *samples = [capture.samples copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishCapture:capture samples:samples error:samples.count ? nil : @"这次采样未收到数据"];
            });
        }];
    });
}

- (void)finishCapture:(OSGyroCapture *)capture samples:(NSArray<NSDictionary *> *)samples error:(NSString *)error {
    if (!capture || capture != _capture) return;
    [_manager stopGyroUpdates];
    _manager = nil;
    if (OSGyroOwner == self) OSGyroOwner = nil;
    _capture = nil;
    OSBridgeCompletion completion = capture.completion;
    capture.completion = nil;
    completion(error ? nil : @{@"samples": samples, @"unit": @"rad/s"}, error);
}

- (void)cancelPendingOperations {
    [self finishCapture:_capture samples:nil error:@"陀螺仪采样已取消"];
}

- (void)dealloc {
    [_manager stopGyroUpdates];
}
@end
