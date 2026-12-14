#import "OSAICardGenerator.h"

NS_ASSUME_NONNULL_BEGIN

static const NSUInteger OSAIResponseLimit = 1024 * 1024;
static const NSUInteger OSAIHTMLLimit = 512 * 1024;
static const NSTimeInterval OSAIRequestTimeout = 80;

static NSString * const OSAIInstructions =
    @"你为 OrbCrate 生成一个由用户审阅后在手机运行的微应用。"
    @"只返回 JSON 对象，例如 {\"title\":\"计数器\",\"html\":\"<!doctype html><html><head>"
    "<meta name='viewport' content='width=device-width, initial-scale=1'></head><body>"
    "<button onclick='this.textContent=Number(this.textContent)+1'>0</button></body></html>\"}。"
    @"title 使用用户的语言，总共不超过 80 个字符。html 是完整可运行的单文件 HTML，"
    @"从 <!doctype html> 开始，以 </html> 结束。使用标准 HTML、内联 CSS 与 JavaScript，"
    @"实现请求的实际交互。页面需支持窄屏与深浅外观。使用明文标签和键盘可用的原生表单控件。"
    @"只使用页面内资源及 data URI 图片，无外链、网络请求、嵌入框架和第三方依赖。"
    @"需要持久化时使用 await window.OrbBridge.storage.get(key) 和 "
    @"await window.OrbBridge.storage.set(key, value)，value 必须能转换为 JSON。"
    @"捕获存储错误并显示状态。等待 DOM 就绪再操作页面内容。"
    @"除 storage 以外不调用其他 OrbBridge 接口。保持代码精简。";

static NSError *OSAIGenerationError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"OrbCrate.AICardGeneration" code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSDictionary * _Nullable OSAIDictionary(id _Nullable value) {
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSArray *OSAIArray(id _Nullable value) {
    return [value isKindOfClass:NSArray.class] ? value : @[];
}

static NSString * _Nullable OSAIString(id _Nullable value) {
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static NSDictionary *OSAICardSchema(void) {
    return @{
        @"type": @"object",
        @"properties": @{@"title": @{@"type": @"string"}, @"html": @{@"type": @"string"}},
        @"required": @[@"title", @"html"],
        @"additionalProperties": @NO
    };
}

static NSError * _Nullable OSAIHTTPError(NSInteger status) {
    if (status >= 200 && status <= 299) return nil;
    NSString *message;
    switch (status) {
        case 301: case 302: case 303: case 307: case 308:
            message = @"模型服务请求发生跳转，连接已停止。"; break;
        case 400: case 404: case 422:
            message = @"模型服务不支持该请求。请在 AI 设置中检查模型 ID。"; break;
        case 401: case 403:
            message = @"模型服务拒绝了认证。请在 AI 设置中检查 API Key 与模型访问权限。"; break;
        case 402:
            message = @"模型服务账户额度不足。请检查对应平台的 API 余额。"; break;
        case 429:
            message = @"模型服务请求过多或可用额度不足。请稍后重试或查看额度。"; break;
        default:
            message = status >= 500 ? @"模型服务暂时不可用，请稍后重试。"
                                    : @"模型服务未能完成请求。";
    }
    return OSAIGenerationError(status, message);
}

static NSString *OSAIBlockText(id _Nullable blocks, NSString *textType, BOOL *refused) {
    NSMutableString *text = [NSMutableString string];
    for (id candidate in OSAIArray(blocks)) {
        NSDictionary *block = OSAIDictionary(candidate);
        NSString *type = OSAIString(block[@"type"]);
        if ([type isEqualToString:@"refusal"]) {
            *refused = YES;
        } else if ([type isEqualToString:textType]) {
            NSString *part = OSAIString(block[@"text"]);
            if (part) [text appendString:part];
        }
    }
    return text;
}

static NSString * _Nullable OSAIResponseText(OSAIProvider provider, NSDictionary * _Nullable body,
                                            NSError * _Nullable __autoreleasing *error) {
    NSString *text = nil;
    BOOL refused = NO;
    BOOL truncated = NO;
    switch (provider) {
        case OSAIProviderOpenAI: {
            NSString *status = OSAIString(body[@"status"]);
            if ([status isEqualToString:@"incomplete"]) {
                NSString *reason = OSAIString(OSAIDictionary(body[@"incomplete_details"])[@"reason"]);
                refused = [reason isEqualToString:@"content_filter"];
                truncated = !refused;
            } else if ([status isEqualToString:@"completed"]) {
                for (id candidate in OSAIArray(body[@"output"])) {
                    NSDictionary *item = OSAIDictionary(candidate);
                    if (![OSAIString(item[@"type"]) isEqualToString:@"message"] ||
                        [OSAIString(item[@"phase"]) isEqualToString:@"commentary"]) continue;
                    NSString *part = OSAIBlockText(item[@"content"], @"output_text", &refused);
                    if (part.length) text = part;
                }
            }
            break;
        }
        case OSAIProviderAnthropic: {
            NSString *stop = OSAIString(body[@"stop_reason"]);
            refused = [stop isEqualToString:@"refusal"];
            truncated = [stop isEqualToString:@"max_tokens"] || [stop isEqualToString:@"model_context_window_exceeded"];
            if ([stop isEqualToString:@"end_turn"]) text = OSAIBlockText(body[@"content"], @"text", &refused);
            break;
        }
        case OSAIProviderDeepSeek: {
            NSDictionary *choice = OSAIDictionary(OSAIArray(body[@"choices"]).firstObject);
            NSString *stop = OSAIString(choice[@"finish_reason"]);
            refused = [stop isEqualToString:@"content_filter"];
            truncated = [stop isEqualToString:@"length"];
            if ([stop isEqualToString:@"stop"]) text = OSAIString(OSAIDictionary(choice[@"message"])[@"content"]);
            break;
        }
    }
    if (refused) {
        *error = OSAIGenerationError(1, @"模型拒绝生成此内容，请重新描述需求。");
    } else if (truncated) {
        *error = OSAIGenerationError(2, @"生成内容没有完成，请缩小应用需求后重试。");
    } else if (!text.length) {
        *error = OSAIGenerationError(3, @"模型没有返回完整的卡片内容，请重试。");
    }
    return *error ? nil : text;
}

@interface OSAICardRequest : NSObject <NSURLSessionDataDelegate>
- (instancetype)initWithProvider:(OSAIProvider)provider completion:(OSAICardGenerationCompletion)completion;
@end

@implementation OSAICardRequest {
    OSAIProvider _provider;
    OSAICardGenerationCompletion _completion;
    NSMutableData *_data;
    NSError *_responseError;
}

- (instancetype)initWithProvider:(OSAIProvider)provider completion:(OSAICardGenerationCompletion)completion {
    if ((self = [super init])) {
        _provider = provider;
        _completion = [completion copy];
        _data = [NSMutableData data];
    }
    return self;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    _responseError = OSAIGenerationError(4, @"模型服务请求发生跳转，连接已停止。");
    completionHandler(nil);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if (!_responseError) {
        if ([response isKindOfClass:NSHTTPURLResponse.class]) {
            _responseError = OSAIHTTPError(((NSHTTPURLResponse *)response).statusCode);
        } else {
            _responseError = OSAIGenerationError(5, @"模型服务返回了无法识别的响应。");
        }
    }
    if (!_responseError && response.expectedContentLength > (int64_t)OSAIResponseLimit) {
        _responseError = OSAIGenerationError(6, @"模型服务响应超过大小上限，请缩小应用需求后重试。");
    }
    completionHandler(_responseError ? NSURLSessionResponseCancel : NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (_responseError) return;
    if (data.length > OSAIResponseLimit - _data.length) {
        _responseError = OSAIGenerationError(6, @"模型服务响应超过大小上限，请缩小应用需求后重试。");
        [task cancel];
        return;
    }
    [_data appendData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError * _Nullable)networkError {
    [session finishTasksAndInvalidate];
    NSError *error = _responseError;
    if (!error && networkError) {
        NSString *message = networkError.code == NSURLErrorTimedOut
            ? @"模型服务请求超时，请稍后重试或缩小应用需求。" : @"无法连接模型服务，请检查网络后重试。";
        error = OSAIGenerationError(7, message);
    }
    if (error) {
        _completion(nil, nil, error);
        return;
    }

    NSDictionary *body = OSAIDictionary([NSJSONSerialization JSONObjectWithData:_data options:0 error:NULL]);
    NSString *text = OSAIResponseText(_provider, body, &error);
    if (!text) {
        _completion(nil, nil, error);
        return;
    }

    NSData *json = [text dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *card = json ? OSAIDictionary([NSJSONSerialization JSONObjectWithData:json options:0 error:NULL]) : nil;
    NSCharacterSet *whitespace = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *title = [OSAIString(card[@"title"]) stringByTrimmingCharactersInSet:whitespace];
    NSString *html = [OSAIString(card[@"html"]) stringByTrimmingCharactersInSet:whitespace];
    NSString *markup = html.lowercaseString;
    if (card.count != 2 || !title.length || title.length > 80 ||
        [title rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
        !html.length || [html lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > OSAIHTMLLimit ||
        ![markup hasPrefix:@"<!doctype html>"] || ![markup hasSuffix:@"</html>"] ||
        [markup rangeOfString:@"<body"].location == NSNotFound) {
        _completion(nil, nil, OSAIGenerationError(8, @"模型返回的卡片格式不完整，请重试或简化需求。"));
        return;
    }
    _completion(title, html, nil);
}
@end

@implementation OSAICardGenerator

+ (void)generateCardForPrompt:(NSString *)prompt provider:(OSAIProvider)provider model:(NSString *)model
                       APIKey:(NSString *)apiKey completion:(OSAICardGenerationCompletion)completion {
    NSMutableCharacterSet *invalidKeyCharacters = [NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy];
    [invalidKeyCharacters formUnionWithCharacterSet:NSCharacterSet.controlCharacterSet];
    if (!prompt.length || prompt.length > 2000 || !model.length || model.length > 200 ||
        !apiKey.length || apiKey.length > 2048 || [apiKey rangeOfCharacterFromSet:invalidKeyCharacters].location != NSNotFound) {
        completion(nil, nil, OSAIGenerationError(9, @"请检查 AI 设置中的模型 ID、API Key 和当前需求。"));
        return;
    }
    NSString *endpoint = nil;
    NSDictionary *payload = nil;
    NSDictionary *user = @{@"role": @"user", @"content": prompt};
    switch (provider) {
        case OSAIProviderOpenAI:
            endpoint = @"https://api.openai.com/v1/responses";
            payload = @{
                @"model": model, @"instructions": OSAIInstructions, @"input": prompt,
                @"store": @NO, @"max_output_tokens": @8192,
                @"text": @{@"format": @{@"type": @"json_schema", @"name": @"orbcrate_card",
                                         @"schema": OSAICardSchema(), @"strict": @YES}}
            };
            break;
        case OSAIProviderAnthropic:
            endpoint = @"https://api.anthropic.com/v1/messages";
            payload = @{
                @"model": model, @"system": OSAIInstructions, @"messages": @[user], @"max_tokens": @8192,
                @"output_config": @{@"format": @{@"type": @"json_schema", @"schema": OSAICardSchema()}}
            };
            break;
        case OSAIProviderDeepSeek:
            endpoint = @"https://api.deepseek.com/chat/completions";
            payload = @{
                @"model": model, @"messages": @[@{@"role": @"system", @"content": OSAIInstructions}, user],
                @"max_tokens": @8192, @"response_format": @{@"type": @"json_object"},
                @"thinking": @{@"type": @"disabled"}
            };
            break;
    }
    NSData *data = payload ? [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL] : nil;
    if (!endpoint || !data.length) {
        completion(nil, nil, OSAIGenerationError(10, @"无法创建模型服务请求，请检查 AI 设置。"));
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:endpoint]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:OSAIRequestTimeout];
    request.HTTPMethod = @"POST";
    request.HTTPBody = data;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (provider == OSAIProviderAnthropic) {
        [request setValue:apiKey forHTTPHeaderField:@"x-api-key"];
        [request setValue:@"2026-10-21" forHTTPHeaderField:@"anthropic-version"];
    } else {
        [request setValue:[@"Bearer " stringByAppendingString:apiKey] forHTTPHeaderField:@"Authorization"];
    }

    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.URLCache = nil;
    configuration.HTTPCookieStorage = nil;
    configuration.HTTPShouldSetCookies = NO;
    configuration.URLCredentialStorage = nil;
    configuration.timeoutIntervalForRequest = OSAIRequestTimeout;
    configuration.timeoutIntervalForResource = OSAIRequestTimeout;
    OSAICardRequest *delegate = [[OSAICardRequest alloc] initWithProvider:provider completion:completion];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration delegate:delegate delegateQueue:nil];
    [[session dataTaskWithRequest:request] resume];
}
@end

NS_ASSUME_NONNULL_END
