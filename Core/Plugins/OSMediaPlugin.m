#import "OSMediaPlugin.h"
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const NSUInteger OSPhotoMaxDimension = 960;
static const NSUInteger OSPhotoMaxJPEGBytes = 280 * 1024;

static NSDictionary *OSPhotoResult(UIImage *image) {
    if (!image || image.size.width <= 0 || image.size.height <= 0) return nil;
    CGFloat shrink = MIN(1.0, OSPhotoMaxDimension / MAX(image.size.width, image.size.height));
    CGSize size = CGSizeMake(MAX(1, floor(image.size.width * shrink)), MAX(1, floor(image.size.height * shrink)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    UIImage *thumbnail = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect bounds = (CGRect){CGPointZero, size};
        [UIColor.whiteColor setFill];
        UIRectFill(bounds);
        [image drawInRect:bounds];
    }];
    NSData *data = UIImageJPEGRepresentation(thumbnail, 0.65);
    if (data.length > OSPhotoMaxJPEGBytes) data = UIImageJPEGRepresentation(thumbnail, 0.35);
    if (!data.length || data.length > OSPhotoMaxJPEGBytes) return nil;
    return @{@"dataURI": [@"data:image/jpeg;base64," stringByAppendingString:[data base64EncodedStringWithOptions:0]],
             @"width": @((NSUInteger)size.width), @"height": @((NSUInteger)size.height), @"mimeType": @"image/jpeg"};
}

static NSDictionary *OSPhotoResultFromFile(NSURL *url) {
    if (!url) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                              (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
                              (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(OSPhotoMaxDimension)};
    CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumbnail) return nil;
    NSDictionary *result = OSPhotoResult([UIImage imageWithCGImage:thumbnail scale:1 orientation:UIImageOrientationUp]);
    CGImageRelease(thumbnail);
    return result;
}

@interface OSMediaPicker : NSObject <PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate>
- (void)pickFrom:(UIViewController *)presenter camera:(BOOL)camera completion:(OSBridgeCompletion)completion;
- (void)cancel;
@end

@implementation OSMediaPicker {
    UIViewController *_presentedPicker;
    NSProgress *_load;
    NSUUID *_operation;
    OSBridgeCompletion _completion;
}

- (void)pickFrom:(UIViewController *)presenter camera:(BOOL)camera completion:(OSBridgeCompletion)completion {
    if (_operation || !presenter.viewIfLoaded.window || presenter.presentedViewController) {
        completion(nil, @"当前无法打开照片选择界面");
        return;
    }
    if (camera && ![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypeCamera]) {
        completion(nil, @"本设备没有可用相机");
        return;
    }
    _operation = NSUUID.UUID;
    _completion = [completion copy];
    if (!camera) {
        [self presentPickerFrom:presenter camera:NO operation:_operation];
        return;
    }
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusAuthorized) {
        [self presentPickerFrom:presenter camera:YES operation:_operation];
    } else if (status == AVAuthorizationStatusNotDetermined) {
        NSUUID *operation = _operation;
        __weak typeof(self) weakSelf = self;
        __weak UIViewController *weakPresenter = presenter;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (granted) [weakSelf presentPickerFrom:weakPresenter camera:YES operation:operation];
                else [weakSelf finish:operation result:nil error:@"系统未授予相机权限"];
            });
        }];
    } else {
        [self finish:_operation result:nil error:@"系统未授予相机权限"];
    }
}

- (void)presentPickerFrom:(UIViewController *)presenter camera:(BOOL)camera operation:(NSUUID *)operation {
    if (![_operation isEqual:operation]) return;
    if (!presenter.viewIfLoaded.window || presenter.presentedViewController) {
        [self finish:operation result:nil error:@"当前无法打开照片选择界面"];
        return;
    }
    UIViewController *picker;
    if (camera) {
        UIImagePickerController *controller = [UIImagePickerController new];
        controller.sourceType = UIImagePickerControllerSourceTypeCamera;
        controller.mediaTypes = @[UTTypeImage.identifier];
        controller.delegate = self;
        picker = controller;
    } else {
        PHPickerConfiguration *configuration = [PHPickerConfiguration new];
        configuration.selectionLimit = 1;
        configuration.filter = [PHPickerFilter imagesFilter];
        PHPickerViewController *controller = [[PHPickerViewController alloc] initWithConfiguration:configuration];
        controller.delegate = self;
        picker = controller;
    }
    picker.modalPresentationStyle = UIModalPresentationFullScreen;
    _presentedPicker = picker;
    [presenter presentViewController:picker animated:YES completion:nil];
}

- (void)finish:(NSUUID *)operation result:(NSDictionary *)result error:(NSString *)error {
    if (!operation || ![_operation isEqual:operation]) return;
    OSBridgeCompletion completion = _completion;
    _operation = nil;
    _completion = nil;
    _load = nil;
    completion(result, error);
}

- (void)cancel {
    [_load cancel];
    [_presentedPicker dismissViewControllerAnimated:YES completion:nil];
    _presentedPicker = nil;
    [self finish:_operation result:nil error:@"照片操作已取消"];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    if (picker != _presentedPicker) return;
    NSUUID *operation = _operation;
    [picker dismissViewControllerAnimated:YES completion:nil];
    _presentedPicker = nil;
    NSItemProvider *item = results.firstObject.itemProvider;
    if (!item) {
        [self finish:operation result:nil error:@"已取消选取照片"];
        return;
    }
    NSString *imageType = UTTypeImage.identifier;
    for (NSString *identifier in item.registeredTypeIdentifiers) {
        if ([[UTType typeWithIdentifier:identifier] conformsToType:UTTypeImage]) {
            imageType = identifier;
            break;
        }
    }
    __weak typeof(self) weakSelf = self;
    _load = [item loadFileRepresentationForTypeIdentifier:imageType completionHandler:^(NSURL *url, NSError *error) {
        // The provider's temporary file is only available during this callback.
        NSDictionary *photo = error ? nil : OSPhotoResultFromFile(url);
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finish:operation result:photo error:photo ? nil : @"无法读取或压缩这张照片"];
        });
    }];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    if (picker == _presentedPicker) [self cancel];
}

- (void)imagePickerController:(UIImagePickerController *)picker
    didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    if (picker != _presentedPicker) return;
    NSUUID *operation = _operation;
    [picker dismissViewControllerAnimated:YES completion:nil];
    _presentedPicker = nil;
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *photo = OSPhotoResult(image);
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finish:operation result:photo error:photo ? nil : @"无法读取或压缩拍摄结果"];
        });
    });
}

@end

@implementation OSPhotosPlugin {
    OSMediaPicker *_picker;
}
- (NSString *)moduleName { return @"photos"; }
- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    if (![action isEqualToString:@"pick"]) {
        completion(nil, @"未知相册操作");
        return;
    }
    if (!_picker) _picker = [OSMediaPicker new];
    [_picker pickFrom:context.presenter camera:NO completion:completion];
}
- (void)cancelPendingOperations { [_picker cancel]; }
@end

@implementation OSCameraPlugin {
    OSMediaPicker *_picker;
}
- (NSString *)moduleName { return @"camera"; }
- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    if (![action isEqualToString:@"capture"]) {
        completion(nil, @"未知相机操作");
        return;
    }
    if (!_picker) _picker = [OSMediaPicker new];
    [_picker pickFrom:context.presenter camera:YES completion:completion];
}
- (void)cancelPendingOperations { [_picker cancel]; }
@end
