#import <Foundation/Foundation.h>
@class OSAppManifest;

NS_ASSUME_NONNULL_BEGIN
@interface OSOrbPackage : NSObject
+ (NSUInteger)maximumArchiveBytes;
+ (nullable NSData *)dataForManifest:(OSAppManifest *)manifest error:(NSError **)error;
+ (nullable OSAppManifest *)importedManifestFromData:(NSData *)data error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
