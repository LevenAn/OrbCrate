#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface OSLANShare : NSObject
@property (nonatomic, copy, nullable) void (^senderEndedHandler)(NSError *error);
- (void)startSendingData:(NSData *)data advertiseBonjour:(BOOL)advertise
              completion:(void (^)(NSString * _Nullable code, NSError * _Nullable error))completion;
- (void)startBrowsing:(void (^)(NSArray<NSString *> *names, NSError * _Nullable error))update;
- (void)receiveFromQRCode:(NSString *)code bonjourService:(nullable NSString *)service
               completion:(void (^)(NSData * _Nullable data, NSError * _Nullable error))completion;
- (void)stop;
@end
NS_ASSUME_NONNULL_END
