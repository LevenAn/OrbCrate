#import "OSNetworkPlugin.h"
#import "OSNetworkPolicy.h"

static const NSUInteger OSHTTPSResponseLimit = 256 * 1024;
static const NSUInteger OSHTTPSBodyLimit = 64 * 1024;
static const NSUInteger OSHTTPSTaskLimit = 3;

@interface OSHTTPSOperation : NSObject
@property (nonatomic, copy) OSBridgeCompletion completion;
@property (nonatomic, strong) NSMutableData *data;
@property (nonatomic, strong) NSHTTPURLResponse *response;
@property (nonatomic, copy) NSString *failure;
@property (nonatomic) BOOL legacy;
@property (nonatomic) BOOL textResponse;
@end

@implementation OSHTTPSOperation
@end

@interface OSNetworkPlugin () <NSURLSessionDataDelegate>
@end

@implementation OSNetworkPlugin {
    NSURLSession *_session;
    NSMutableDictionary<NSNumber *, OSHTTPSOperation *> *_operations;
}

- (NSString *)moduleName { return @"net"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    BOOL legacy = [self.moduleName isEqualToString:@"net"];
    if (![action isEqualToString:legacy ? @"fetch" : @"request"]) {
        completion(nil, @"未知网络操作");
        return;
    }
    NSURLComponents *url = OSNetworkURLComponents(params[@"url"], @"https");
    id methodValue = legacy ? nil : params[@"method"];
    NSString *method = [methodValue isKindOfClass:NSString.class] && [methodValue length] <= 6 ?
        [methodValue uppercaseString] : (methodValue ? @"" : @"GET");
    if (![@[@"GET", @"HEAD", @"POST", @"PUT", @"PATCH", @"DELETE"] containsObject:method]) {
        completion(nil, @"不支持该 HTTP 方法");
        return;
    }
    NSDictionary *paths = @{@"api.frankfurter.dev": @"/v2/rates", @"api.open-meteo.com": @"/v1/forecast"};
    NSString *starterPath = url.host ? paths[url.host.lowercaseString] : nil;
    BOOL allowed = legacy ? [starterPath isEqualToString:url.percentEncodedPath] :
        (url && OSNetworkOriginIsAllowed(url, @"https", @"OrbSpaceHTTPSOrigins"));
    if (!url || !allowed) {
        completion(nil, @"HTTPS 请求地址不在应用白名单");
        return;
    }

    id responseType = legacy ? @"json" : (params[@"responseType"] ?: @"json");
    BOOL textResponse = [@"text" isEqual:responseType];
    if (!textResponse && ![@"json" isEqual:responseType]) {
        completion(nil, @"响应类型需要 json 或 text");
        return;
    }
    id body = legacy ? nil : params[@"body"];
    NSData *bodyData;
    if (body) {
        if ([method isEqualToString:@"GET"] || [method isEqualToString:@"HEAD"] ||
            ![NSJSONSerialization isValidJSONObject:body]) {
            completion(nil, @"请求体必须是 JSON 对象或数组，且方法不能是 GET 或 HEAD");
            return;
        }
        bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
        if (!bodyData || bodyData.length > OSHTTPSBodyLimit) {
            completion(nil, @"请求体超过 64 KB");
            return;
        }
    }
    if (_operations.count >= OSHTTPSTaskLimit) {
        completion(nil, @"当前卡片的 HTTPS 请求过多");
        return;
    }

    if (!_session) {
        NSURLSessionConfiguration *config = OSNetworkEphemeralSession();
        config.timeoutIntervalForRequest = 12;
        config.timeoutIntervalForResource = 18;
        _session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
        _operations = [NSMutableDictionary dictionary];
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url.URL];
    request.HTTPMethod = method;
    request.HTTPBody = bodyData;
    [request setValue:textResponse ? @"text/plain, */*;q=0.5" : @"application/json" forHTTPHeaderField:@"Accept"];
    if (bodyData) [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request];
    OSHTTPSOperation *operation = [OSHTTPSOperation new];
    operation.completion = completion;
    operation.data = [NSMutableData data];
    operation.legacy = legacy;
    operation.textResponse = textResponse;
    _operations[@(task.taskIdentifier)] = operation;
    [task resume];
}

- (void)cancelPendingOperations {
    NSArray<OSHTTPSOperation *> *operations = _operations.allValues;
    [_session invalidateAndCancel];
    _session = nil;
    _operations = nil;
    for (OSHTTPSOperation *operation in operations) operation.completion(nil, @"HTTPS 请求已取消");
}

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))handler {
    OSNetworkHandleChallenge(challenge, handler);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))handler {
    OSNetworkHandleChallenge(challenge, handler);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))handler {
    if (session == _session) _operations[@(task.taskIdentifier)].failure = @"HTTPS 代理不允许重定向";
    handler(nil);
    [task cancel];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    OSHTTPSOperation *operation = session == _session ? _operations[@(task.taskIdentifier)] : nil;
    if (!operation || ![response isKindOfClass:NSHTTPURLResponse.class]) {
        handler(NSURLSessionResponseCancel);
        return;
    }
    operation.response = (NSHTTPURLResponse *)response;
    NSInteger status = operation.response.statusCode;
    if (response.expectedContentLength > (int64_t)OSHTTPSResponseLimit && ![task.originalRequest.HTTPMethod isEqualToString:@"HEAD"]) {
        operation.failure = @"HTTPS 响应超过 256 KB";
    } else if (operation.legacy && (status < 200 || status >= 300)) {
        operation.failure = [NSString stringWithFormat:@"API 返回 HTTP %ld", (long)status];
    }
    handler(operation.failure ? NSURLSessionResponseCancel : NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    OSHTTPSOperation *operation = session == _session ? _operations[@(task.taskIdentifier)] : nil;
    if (!operation) return;
    if (data.length > OSHTTPSResponseLimit - operation.data.length) {
        operation.failure = @"HTTPS 响应超过 256 KB";
        [task cancel];
        return;
    }
    [operation.data appendData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    NSNumber *identifier = @(task.taskIdentifier);
    OSHTTPSOperation *operation = session == _session ? _operations[identifier] : nil;
    if (!operation) return;
    [_operations removeObjectForKey:identifier];
    if (!_operations.count) {
        [_session finishTasksAndInvalidate];
        _session = nil;
    }

    NSString *failure = operation.failure;
    if (error || !operation.response || failure) {
        operation.completion(nil, failure ?: @"HTTPS 请求失败或超时");
        return;
    }
    id data;
    if (!operation.legacy && !operation.data.length) {
        data = NSNull.null;
    } else if (operation.textResponse) {
        data = [[NSString alloc] initWithData:operation.data encoding:NSUTF8StringEncoding];
    } else {
        NSJSONReadingOptions options = operation.legacy ? 0 : NSJSONReadingFragmentsAllowed;
        data = [NSJSONSerialization JSONObjectWithData:operation.data options:options error:NULL];
    }
    if (!data) {
        operation.completion(nil, operation.textResponse ? @"响应不是有效的 UTF-8 文本" : @"响应不是有效的 JSON");
        return;
    }
    if (operation.legacy) {
        operation.completion(data, nil);
        return;
    }
    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"Content-Type", @"ETag", @"Cache-Control", @"Last-Modified", @"Retry-After"]) {
        NSString *value = [operation.response valueForHTTPHeaderField:name];
        if (value.length && value.length <= 1024) headers[name.lowercaseString] = value;
    }
    operation.completion(@{@"statusCode": @(operation.response.statusCode), @"data": data, @"headers": headers}, nil);
}
@end

@implementation OSHTTPSPlugin
- (NSString *)moduleName { return @"https"; }
@end
