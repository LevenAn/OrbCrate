#import "OSAppManifest.h"
#include <math.h>

@implementation OSAppManifest
- (instancetype)initWithDictionary:(NSDictionary *)dictionary {
    if (![dictionary isKindOfClass:NSDictionary.class]) return nil;
    NSString *identifier = dictionary[@"appId"];
    NSString *title = dictionary[@"title"];
    NSString *html = dictionary[@"htmlContent"];
    NSString *logicResource = dictionary[@"logicResource"];
    NSArray *permissions = dictionary[@"permissions"];
    NSNumber *createdAt = dictionary[@"createdAt"];
    NSUUID *uuid = [identifier isKindOfClass:NSString.class] ? [[NSUUID alloc] initWithUUIDString:identifier] : nil;
    if (!uuid ||
        ![title isKindOfClass:NSString.class] || !title.length || title.length > 80 ||
        ![html isKindOfClass:NSString.class] || !html.length || [html lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 512 * 1024 ||
        ![permissions isKindOfClass:NSArray.class] || ![createdAt isKindOfClass:NSNumber.class] || !isfinite(createdAt.doubleValue)) {
        return nil;
    }
    for (id permission in permissions) {
        if (![permission isKindOfClass:NSString.class] || ![permission length]) return nil;
    }
    NSArray *bundledLogic = @[@"trip_planner.logic", @"currency_weather.logic", @"health_pulse.logic"];
    if (logicResource && ![bundledLogic containsObject:logicResource]) return nil;
    if ((self = [super init])) {
        _appId = uuid.UUIDString;
        _title = [title copy];
        NSString *icon = dictionary[@"icon"];
        _icon = [icon isKindOfClass:NSString.class] ? [icon copy] : @"◈";
        _htmlContent = [html copy];
        _logicResource = [logicResource copy];
        _permissions = [[NSOrderedSet orderedSetWithArray:permissions].array copy];
        _createdAt = [NSDate dateWithTimeIntervalSince1970:createdAt.doubleValue];
    }
    return self;
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *dictionary = [@{@"appId": self.appId, @"title": self.title, @"icon": self.icon,
             @"htmlContent": self.htmlContent, @"permissions": self.permissions,
             @"createdAt": @(self.createdAt.timeIntervalSince1970)} mutableCopy];
    if (self.logicResource) dictionary[@"logicResource"] = self.logicResource;
    return [dictionary copy];
}
@end
