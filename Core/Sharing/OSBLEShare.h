#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Foreground-only .orb file transfer. All methods and callbacks use the main queue.
@interface OSBLEShare : NSObject

@property (nonatomic, copy, nullable) void (^progressHandler)(double fraction);
/// Invoked if an already advertised sender expires or Bluetooth becomes unavailable.
@property (nonatomic, copy, nullable) void (^senderEndedHandler)(NSError *error);

- (void)startSendingData:(NSData *)data
             completion:(void (^)(NSString * _Nullable qrCode, NSError * _Nullable error))completion;
- (void)receiveFromQRCode:(NSString *)code
               completion:(void (^)(NSData * _Nullable data, NSError * _Nullable error))completion;
/// Cancel the current operation and discard its outstanding callbacks.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
