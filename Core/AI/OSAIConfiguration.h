#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, OSAIProvider) {
    OSAIProviderOpenAI = 0,
    OSAIProviderAnthropic,
    OSAIProviderDeepSeek,
};

@interface OSAIConfiguration : NSObject
@property (nonatomic) OSAIProvider selectedProvider;
+ (NSString *)displayNameForProvider:(OSAIProvider)provider;
+ (NSString *)defaultModelForProvider:(OSAIProvider)provider;
- (NSString *)modelForProvider:(OSAIProvider)provider;
/// Returns nil without an error if the provider has no saved key.
- (nullable NSString *)APIKeyForProvider:(OSAIProvider)provider error:(NSError * _Nullable * _Nullable)error;
/// A nil key preserves the saved key. An empty key deletes it.
- (BOOL)saveAPIKey:(nullable NSString *)apiKey
             model:(NSString *)model
       forProvider:(OSAIProvider)provider
             error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
