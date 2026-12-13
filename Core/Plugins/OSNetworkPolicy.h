#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Parse only public DNS names. The allowlist is app-owned and must use domains controlled by a trusted service.
static inline NSURLComponents * _Nullable OSNetworkURLComponents(id value, NSString *scheme) {
    if (![value isKindOfClass:NSString.class] || [value length] > 2048) return nil;
    NSURLComponents *components = [NSURLComponents componentsWithString:value];
    NSString *host = components.host.lowercaseString;
    if (![components.scheme.lowercaseString isEqualToString:scheme] ||
        ![components.percentEncodedHost.lowercaseString isEqualToString:host] ||
        host.length > 253 || components.user || components.password || components.fragment ||
        (components.port && components.port.integerValue != 443) || !components.URL) return nil;

    NSArray<NSString *> *labels = [host componentsSeparatedByString:@"."];
    NSString *suffix = labels.lastObject;
    if (labels.count < 2 || !suffix.length || [suffix characterAtIndex:0] < 'a' || [suffix characterAtIndex:0] > 'z' ||
        [@[@"localhost", @"local", @"internal", @"test", @"invalid", @"example", @"onion", @"lan", @"home", @"arpa"]
            containsObject:suffix]) return nil;

    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789-"] invertedSet];
    for (NSString *label in labels) {
        if (!label.length || label.length > 63 || [label hasPrefix:@"-"] || [label hasSuffix:@"-"] ||
            [label rangeOfCharacterFromSet:invalid].location != NSNotFound) return nil;
    }
    return components;
}

static inline BOOL OSNetworkOriginIsAllowed(NSURLComponents *candidate, NSString *scheme, NSString *infoKey) {
    if (![candidate.scheme.lowercaseString isEqualToString:scheme]) return NO;
    id allowedOrigins = [NSBundle.mainBundle objectForInfoDictionaryKey:infoKey];
    if (![allowedOrigins isKindOfClass:NSArray.class]) return NO;
    for (id entry in allowedOrigins) {
        NSURLComponents *origin = OSNetworkURLComponents(entry, scheme);
        if (origin && !origin.query && (!origin.percentEncodedPath.length || [origin.percentEncodedPath isEqualToString:@"/"]) &&
            [origin.host.lowercaseString isEqualToString:candidate.host.lowercaseString]) return YES;
    }
    return NO;
}

static inline NSURLSessionConfiguration *OSNetworkEphemeralSession(void) {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.HTTPCookieStorage = nil;
    config.HTTPShouldSetCookies = NO;
    config.URLCredentialStorage = nil;
    config.URLCache = nil;
    return config;
}

static inline void OSNetworkHandleChallenge(NSURLAuthenticationChallenge *challenge,
                                    void (^completion)(NSURLSessionAuthChallengeDisposition, NSURLCredential * _Nullable)) {
    BOOL serverTrust = [challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust];
    completion(serverTrust ? NSURLSessionAuthChallengePerformDefaultHandling : NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}

NS_ASSUME_NONNULL_END
