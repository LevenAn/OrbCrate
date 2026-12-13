#import "OSStoragePlugin.h"
#import "OSAppManifest.h"

@implementation OSStoragePlugin
- (NSString *)moduleName { return @"storage"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    NSString *key = params[@"key"];
    BOOL listing = [action isEqualToString:@"keys"];
    if (!listing && (![key isKindOfClass:NSString.class] || !key.length || key.length > 128)) {
        completion(nil, @"存储键长度需为 1–128 个字符");
        return;
    }
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ queue = dispatch_queue_create("com.orbspace.storage", DISPATCH_QUEUE_SERIAL); });
    NSString *appId = context.manifest.appId;
    dispatch_async(queue, ^{
        NSFileManager *files = NSFileManager.defaultManager;
        NSURL *support = [files URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        NSURL *directory = [support URLByAppendingPathComponent:@"OrbDocuments" isDirectory:YES];
        NSURL *url = [directory URLByAppendingPathComponent:[appId stringByAppendingPathExtension:@"json"]];
        NSError *error;
        NSData *existing = [NSData dataWithContentsOfURL:url options:0 error:&error];
        if (!existing && !([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError)) {
            completion(nil, @"读取卡片存储失败");
            return;
        }
        id decoded = existing ? [NSJSONSerialization JSONObjectWithData:existing options:NSJSONReadingMutableContainers error:NULL] : [NSMutableDictionary dictionary];
        if (![decoded isKindOfClass:NSMutableDictionary.class]) {
            completion(nil, @"卡片存储格式无效");
            return;
        }
        NSMutableDictionary *document = decoded;
        if (listing) {
            completion([document.allKeys sortedArrayUsingSelector:@selector(compare:)], nil);
            return;
        }
        if ([action isEqualToString:@"get"]) {
            completion(document[key], nil);
            return;
        }
        id value = params[@"value"];
        if ([action isEqualToString:@"delete"]) {
            [document removeObjectForKey:key];
        } else if ([action isEqualToString:@"set"] && value) {
            document[key] = value;
        } else if ([action isEqualToString:@"append"] && value) {
            id current = document[key] ?: @[];
            if (![current isKindOfClass:NSArray.class]) {
                completion(nil, @"只有数组支持追加");
                return;
            }
            document[key] = [current arrayByAddingObject:value];
        } else {
            completion(nil, @"未知存储操作或缺少值");
            return;
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:document options:0 error:NULL];
        if (!data || data.length > 512 * 1024) {
            completion(nil, @"卡片存储上限为 512 KB");
            return;
        }
        BOOL saved = [files createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:NULL] &&
                     [data writeToURL:url options:NSDataWritingAtomic error:NULL];
        completion(saved ? @YES : nil, saved ? nil : @"写入卡片存储失败");
    });
}
@end
