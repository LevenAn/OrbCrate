#import "OSAIConfiguration.h"
#import <Security/Security.h>

static NSString *const OSAIKeychainService = @"com.orbspace.ai-credentials";
static NSString *const OSAISelectedProviderKey = @"OrbSpace.AI.SelectedProvider";
static NSString *const OSAIConfigurationErrorDomain = @"com.orbspace.ai-configuration";

static NSString *OSAIProviderIdentifier(OSAIProvider provider) {
    switch (provider) {
        case OSAIProviderOpenAI: return @"openai";
        case OSAIProviderAnthropic: return @"anthropic";
        case OSAIProviderDeepSeek: return @"deepseek";
    }
    return @"openai";
}

static NSString *OSAIModelKey(OSAIProvider provider) {
    return [@"OrbSpace.AI.Model." stringByAppendingString:OSAIProviderIdentifier(provider)];
}

static NSMutableDictionary *OSAIKeychainQuery(OSAIProvider provider) {
    return [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: OSAIKeychainService,
        (__bridge id)kSecAttrAccount: OSAIProviderIdentifier(provider),
    } mutableCopy];
}

static NSError *OSAIConfigurationError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:OSAIConfigurationErrorDomain code:code
        userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSError *OSAIKeychainError(OSStatus status) {
    NSString *message = status == errSecInteractionNotAllowed
        ? @"请解锁设备后重试。"
        : [NSString stringWithFormat:@"无法访问系统钥匙串（%d）。", (int)status];
    return OSAIConfigurationError(status, message);
}

@implementation OSAIConfiguration

+ (NSString *)displayNameForProvider:(OSAIProvider)provider {
    switch (provider) {
        case OSAIProviderOpenAI: return @"OpenAI";
        case OSAIProviderAnthropic: return @"Claude";
        case OSAIProviderDeepSeek: return @"DeepSeek";
    }
    return @"OpenAI";
}

+ (NSString *)defaultModelForProvider:(OSAIProvider)provider {
    switch (provider) {
        case OSAIProviderOpenAI: return @"gpt-5-mini";
        case OSAIProviderAnthropic: return @"claude-haiku-5-5";
        case OSAIProviderDeepSeek: return @"deepseek-flash";
    }
    return @"gpt-5-mini";
}

- (OSAIProvider)selectedProvider {
    NSInteger provider = [NSUserDefaults.standardUserDefaults integerForKey:OSAISelectedProviderKey];
    return provider >= OSAIProviderOpenAI && provider <= OSAIProviderDeepSeek ? provider : OSAIProviderOpenAI;
}

- (void)setSelectedProvider:(OSAIProvider)selectedProvider {
    [NSUserDefaults.standardUserDefaults setInteger:selectedProvider forKey:OSAISelectedProviderKey];
}

- (NSString *)modelForProvider:(OSAIProvider)provider {
    NSString *model = [NSUserDefaults.standardUserDefaults stringForKey:OSAIModelKey(provider)];
    return model.length ? model : [OSAIConfiguration defaultModelForProvider:provider];
}

- (NSString *)APIKeyForProvider:(OSAIProvider)provider error:(NSError **)error {
    NSMutableDictionary *query = OSAIKeychainQuery(provider);
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef item = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &item);
    if (status == errSecItemNotFound) return nil;
    if (status != errSecSuccess) {
        if (error) *error = OSAIKeychainError(status);
        return nil;
    }
    NSData *data = CFBridgingRelease(item);
    NSString *key = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (key.length) return key;
    if (error) *error = OSAIConfigurationError(1, @"无法读取已保存的 API Key，请重新填写。");
    return nil;
}

- (BOOL)saveAPIKey:(NSString *)apiKey model:(NSString *)model forProvider:(OSAIProvider)provider error:(NSError **)error {
    NSCharacterSet *whitespace = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    model = [model stringByTrimmingCharactersInSet:whitespace];
    if (!model.length || model.length > 160 || [model rangeOfCharacterFromSet:whitespace].location != NSNotFound) {
        if (error) *error = OSAIConfigurationError(2, @"请输入有效的模型 ID。");
        return NO;
    }
    if (apiKey != nil) {
        NSString *key = [apiKey stringByTrimmingCharactersInSet:whitespace];
        if (apiKey.length && !key.length) {
            if (error) *error = OSAIConfigurationError(3, @"请输入有效的 API Key。");
            return NO;
        }
        NSCharacterSet *headerCharacters = [NSCharacterSet characterSetWithRange:NSMakeRange(33, 94)];
        if (key.length > 2048 || [key rangeOfCharacterFromSet:headerCharacters.invertedSet].location != NSNotFound) {
            if (error) *error = OSAIConfigurationError(3, @"请输入有效的 API Key。");
            return NO;
        }
        NSMutableDictionary *query = OSAIKeychainQuery(provider);
        OSStatus status;
        if (key.length) {
            NSData *value = [key dataUsingEncoding:NSUTF8StringEncoding];
            NSMutableDictionary *item = [query mutableCopy];
            item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
            item[(__bridge id)kSecValueData] = value;
            status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
            if (status == errSecDuplicateItem) {
                NSDictionary *attributes = @{(__bridge id)kSecValueData: value,
                    (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly};
                status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
            }
        } else {
            status = SecItemDelete((__bridge CFDictionaryRef)query);
            if (status == errSecItemNotFound) status = errSecSuccess;
        }
        if (status != errSecSuccess) {
            if (error) *error = OSAIKeychainError(status);
            return NO;
        }
    }
    [NSUserDefaults.standardUserDefaults setObject:model forKey:OSAIModelKey(provider)];
    return YES;
}

@end
