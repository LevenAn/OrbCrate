#import "OSWebSocketPlugin.h"
#import "OSNetworkPolicy.h"
#include <math.h>

static const NSUInteger OSWebSocketMessageLimit = 32 * 1024;
static const NSUInteger OSWebSocketInboxLimit = 8;

@interface OSWebSocketPlugin () <NSURLSessionWebSocketDelegate>
@end

@implementation OSWebSocketPlugin {
    NSURLSession *_session;
    NSURLSessionWebSocketTask *_task;
    NSUUID *_socketID;
    NSMutableArray<NSDictionary *> *_inbox;
    dispatch_source_t _idleTimer;
    OSBridgeCompletion _onConnect;
    OSBridgeCompletion _onSend;
    OSBridgeCompletion _onReceive;
    NSUUID *_sendID;
    NSUUID *_receiveID;
    BOOL _open;
}

- (NSString *)moduleName { return @"websocket"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    if ([action isEqualToString:@"connect"]) {
        [self connect:params[@"url"] completion:completion];
    } else if ([action isEqualToString:@"status"]) {
        completion(@{@"state": _open ? @"open" : (_task ? @"connecting" : @"closed")}, nil);
    } else if ([action isEqualToString:@"close"]) {
        [self closeWithError:@"WebSocket 已关闭"];
        completion(@YES, nil);
    } else if (!_open) {
        completion(nil, @"WebSocket 尚未连接");
    } else if ([action isEqualToString:@"send"]) {
        [self send:params completion:completion];
    } else if ([action isEqualToString:@"receive"]) {
        [self receive:params[@"timeout"] completion:completion];
    } else {
        completion(nil, @"未知 WebSocket 操作");
    }
}

- (void)connect:(id)address completion:(OSBridgeCompletion)completion {
    if (_task) {
        completion(nil, @"每张卡片最多开启一个 WebSocket");
        return;
    }
    NSURLComponents *url = OSNetworkURLComponents(address, @"wss");
    if (!url || !OSNetworkOriginIsAllowed(url, @"wss", @"OrbSpaceWebSocketOrigins")) {
        completion(nil, @"WSS 连接地址不在应用白名单");
        return;
    }

    NSURLSessionConfiguration *config = OSNetworkEphemeralSession();
    config.timeoutIntervalForRequest = 15;
    _session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:NSOperationQueue.mainQueue];
    _task = [_session webSocketTaskWithURL:url.URL];
    _task.maximumMessageSize = OSWebSocketMessageLimit;
    _inbox = [NSMutableArray array];
    NSUUID *socketID = NSUUID.UUID;
    _socketID = socketID;
    _onConnect = [completion copy];
    [_task resume];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) socket = weakSelf;
        if (socket && socket->_socketID == socketID && socket->_onConnect) {
            [socket closeWithError:@"WebSocket 连接超时"];
        }
    });
}

- (void)send:(NSDictionary *)params completion:(OSBridgeCompletion)completion {
    if (_onSend) {
        completion(nil, @"请等待上一条消息发送完成");
        return;
    }
    id text = params[@"text"];
    id base64 = params[@"base64"];
    NSURLSessionWebSocketMessage *message;
    if ([text isKindOfClass:NSString.class] && !base64 &&
        [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= OSWebSocketMessageLimit) {
        message = [[NSURLSessionWebSocketMessage alloc] initWithString:text];
    } else if ([base64 isKindOfClass:NSString.class] && !text && [base64 length] <= ((OSWebSocketMessageLimit + 2) / 3) * 4) {
        NSData *binary = [[NSData alloc] initWithBase64EncodedString:base64 options:0];
        if (binary && binary.length <= OSWebSocketMessageLimit) {
            message = [[NSURLSessionWebSocketMessage alloc] initWithData:binary];
        }
    }
    if (!message) {
        completion(nil, @"请传入 text 或 base64，单条消息上限 32 KB");
        return;
    }

    _onSend = [completion copy];
    NSUUID *sendID = NSUUID.UUID;
    _sendID = sendID;
    [self refreshIdleTimer];
    NSUUID *socketID = _socketID;
    __weak typeof(self) weakSelf = self;
    [_task sendMessage:message completionHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) socket = weakSelf;
            if (!socket || socket->_socketID != socketID || socket->_sendID != sendID) return;
            if (error) {
                [socket closeWithError:@"WebSocket 发送失败"];
                return;
            }
            OSBridgeCompletion done = socket->_onSend;
            socket->_onSend = nil;
            socket->_sendID = nil;
            done(@YES, nil);
        });
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) socket = weakSelf;
        if (socket && socket->_socketID == socketID && socket->_sendID == sendID) {
            [socket closeWithError:@"WebSocket 发送超时"];
        }
    });
}

- (void)receive:(id)value completion:(OSBridgeCompletion)completion {
    if (_onReceive) {
        completion(nil, @"已有正在等待的 WebSocket 接收操作");
        return;
    }
    NSTimeInterval timeout = 15;
    if (value) {
        timeout = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : NAN;
        if (!isfinite(timeout) || timeout < 1 || timeout > 20) {
            completion(nil, @"接收超时需要为 1–20 秒");
            return;
        }
    }
    [self refreshIdleTimer];
    NSDictionary *next = _inbox.firstObject;
    if (next) {
        [_inbox removeObjectAtIndex:0];
        completion(next, nil);
        return;
    }
    _onReceive = [completion copy];
    NSUUID *receiveID = NSUUID.UUID;
    _receiveID = receiveID;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) socket = weakSelf;
        if (!socket || socket->_receiveID != receiveID) return;
        OSBridgeCompletion done = socket->_onReceive;
        socket->_onReceive = nil;
        socket->_receiveID = nil;
        done(nil, @"WebSocket 接收超时");
    });
}

- (void)refreshIdleTimer {
    if (!_idleTimer) {
        _idleTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(_idleTimer, ^{
            [weakSelf closeWithError:@"WebSocket 空闲连接已关闭"];
        });
        dispatch_resume(_idleTimer);
    }
    dispatch_source_set_timer(_idleTimer, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC),
                              DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
}

- (void)readNextMessage {
    NSUUID *socketID = _socketID;
    __weak typeof(self) weakSelf = self;
    [_task receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *message, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) socket = weakSelf;
            if (!socket || !socket->_open || socket->_socketID != socketID) return;
            if (error || !message) {
                [socket closeWithError:@"WebSocket 接收失败或连接已关闭"];
                return;
            }
            NSDictionary *result = message.type == NSURLSessionWebSocketMessageTypeString ?
                @{@"type": @"text", @"text": message.string ?: @""} :
                @{@"type": @"binary", @"base64": [message.data base64EncodedStringWithOptions:0] ?: @""};
            if (socket->_onReceive) {
                OSBridgeCompletion done = socket->_onReceive;
                socket->_onReceive = nil;
                socket->_receiveID = nil;
                done(result, nil);
            } else if (socket->_inbox.count < OSWebSocketInboxLimit) {
                [socket->_inbox addObject:result];
            } else {
                [socket closeWithError:@"WebSocket 待收消息超过 8 条，连接已关闭"];
                return;
            }
            if (socket->_socketID == socketID) [socket readNextMessage];
        });
    }];
}

- (void)closeWithError:(NSString *)message {
    if (!_task) return;
    _open = NO;
    _socketID = nil;
    _sendID = nil;
    _receiveID = nil;
    if (_idleTimer) {
        dispatch_source_cancel(_idleTimer);
        _idleTimer = nil;
    }
    [_task cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    [_session invalidateAndCancel];
    _task = nil;
    _session = nil;
    _inbox = nil;
    OSBridgeCompletion connect = _onConnect;
    OSBridgeCompletion send = _onSend;
    OSBridgeCompletion receive = _onReceive;
    _onConnect = nil;
    _onSend = nil;
    _onReceive = nil;
    if (connect) connect(nil, message);
    if (send) send(nil, message);
    if (receive) receive(nil, message);
}

- (void)cancelPendingOperations {
    [self closeWithError:@"WebSocket 连接已取消"];
}

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)task
    didOpenWithProtocol:(NSString *)protocol {
    if (session != _session || task != _task || !_onConnect) return;
    _open = YES;
    OSBridgeCompletion connected = _onConnect;
    _onConnect = nil;
    [self refreshIdleTimer];
    [self readNextMessage];
    connected(@{@"state": @"open"}, nil);
}

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)task
    didCloseWithCode:(NSURLSessionWebSocketCloseCode)code reason:(NSData *)reason {
    if (session == _session && task == _task) [self closeWithError:@"WebSocket 已断开"];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (session == _session && task == _task) [self closeWithError:@"WebSocket 连接已结束"];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))handler {
    handler(nil);
    if (session == _session && task == _task) [self closeWithError:@"WebSocket 不允许重定向"];
}

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))handler {
    OSNetworkHandleChallenge(challenge, handler);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))handler {
    OSNetworkHandleChallenge(challenge, handler);
}
@end
