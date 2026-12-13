#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface OSAppManifest : NSObject
@property (nonatomic, copy, readonly) NSString *appId;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *icon;
@property (nonatomic, copy, readonly) NSString *htmlContent;
@property (nonatomic, copy, readonly, nullable) NSString *logicResource;
@property (nonatomic, copy, readonly) NSArray<NSString *> *permissions;
@property (nonatomic, strong, readonly) NSDate *createdAt;
- (nullable instancetype)initWithDictionary:(NSDictionary *)dictionary;
- (NSDictionary *)dictionaryRepresentation;
@end
NS_ASSUME_NONNULL_END
