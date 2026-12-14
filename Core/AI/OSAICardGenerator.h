#import <Foundation/Foundation.h>
#import "OSAIConfiguration.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^OSAICardGenerationCompletion)(NSString * _Nullable title,
                                             NSString * _Nullable html,
                                             NSError * _Nullable error);

@interface OSAICardGenerator : NSObject
+ (void)generateCardForPrompt:(NSString *)prompt
                     provider:(OSAIProvider)provider
                        model:(NSString *)model
                       APIKey:(NSString *)apiKey
                   completion:(OSAICardGenerationCompletion)completion;
@end

NS_ASSUME_NONNULL_END
