#import "OSLogicRuntime.h"
#import <JavaScriptCore/JavaScriptCore.h>

static const NSUInteger OSLogicMessageLimit = 128 * 1024;
static const NSUInteger OSLogicSnapshotLimit = 512 * 1024;
static const NSUInteger OSLogicEventLimit = 8;
static const NSUInteger OSLogicInvocationLimit = 12;

static NSString *const OSLogicBootstrap =
    @"(function (invokeNative, finishEvent) {"
    "  delete globalThis.__orbInvokeNative;"
    "  delete globalThis.__orbFinishEvent;"
    "  const pending = new Map();"
    "  let nextCall = 0;"
    "  const encode = JSON.stringify;"
    "  function invoke(module, action, params = {}) {"
    "    return new Promise((resolve, reject) => {"
    "      if (typeof module !== 'string' || typeof action !== 'string' || !params || "
    "          typeof params !== 'object' || Array.isArray(params)) {"
    "        throw new Error('原生请求需要模块、动作和参数对象');"
    "      }"
    "      const encoded = encode(params);"
    "      const callId = ++nextCall;"
    "      pending.set(callId, {resolve, reject});"
    "      const error = invokeNative(callId, module, action, encoded);"
    "      if (error) { pending.delete(callId); reject(new Error(error)); }"
    "    });"
    "  }"
    "  const bridge = Object.freeze({"
    "    invoke,"
    "    storage: Object.freeze({"
    "      get: key => invoke('storage', 'get', {key}),"
    "      set: (key, value) => invoke('storage', 'set', {key, value}),"
    "      append: (key, value) => invoke('storage', 'append', {key, value}),"
    "      delete: key => invoke('storage', 'delete', {key})"
    "    }),"
    "    net: Object.freeze({fetch: url => invoke('net', 'fetch', {url})}),"
    "    device: Object.freeze({"
    "      haptic: () => invoke('device', 'haptic'),"
    "      notify: (title, body, seconds) => invoke('device', 'notify', {title, body, seconds}),"
    "      share: text => invoke('device', 'share', {text})"
    "    }),"
    "    health: Object.freeze({getSummary: () => invoke('health', 'getSummary')})"
    "  });"
    "  Object.defineProperty(globalThis, 'OrbBridge', {value: bridge});"
    "  return {"
    "    start(event, payload) {"
    "      Promise.resolve()"
    "        .then(() => {"
    "          const logic = globalThis.OrbLogic;"
    "          if (typeof logic?.handleEvent !== 'function') throw new Error('卡片缺少事件处理函数');"
    "          return logic.handleEvent(event, payload);"
    "        })"
    "        .then(state => {"
    "          const encoded = encode(state ?? null);"
    "          if (typeof encoded !== 'string') throw new Error('卡片状态需要使用 JSON 数据');"
    "          return encoded;"
    "        })"
    "        .then(encoded => finishEvent(encoded, null),"
    "              error => finishEvent(null, (typeof error?.message === 'string' ? error.message : String(error)).slice(0, 400)));"
    "    },"
    "    settle(callId, result, error) {"
    "      const entry = pending.get(callId);"
    "      if (!entry) return;"
    "      pending.delete(callId);"
    "      if (error) entry.reject(new Error(error));"
    "      else entry.resolve(result);"
    "    },"
    "    endEvent() {"
    "      for (const entry of pending.values()) entry.reject(new Error('卡片事件已结束'));"
    "      pending.clear();"
    "    }"
    "  };"
    "})(globalThis.__orbInvokeNative, globalThis.__orbFinishEvent);";

// Check JSON and size before crossing a runtime boundary.
static NSData *OSLogicEncode(id value, NSUInteger limit) {
    if (![value isKindOfClass:NSDictionary.class] && ![value isKindOfClass:NSArray.class] &&
        ![value isKindOfClass:NSString.class] && ![value isKindOfClass:NSNumber.class] && value != NSNull.null) {
        return nil;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingFragmentsAllowed error:NULL];
    return data.length <= limit ? data : nil;
}

static NSData *OSLogicUTF8(NSString *text, NSUInteger limit) {
    if (text.length > limit) return nil;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return data.length <= limit ? data : nil;
}

@interface OSLogicEvent : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSDictionary *payload;
@property (nonatomic, copy) OSLogicCompletion completion;
@end

@implementation OSLogicEvent
@end

@implementation OSLogicRuntime {
    dispatch_queue_t _queue;
    OSLogicInvocation _invocation;

    // Main-thread lifecycle and ingress accounting.
    BOOL _invalidated;
    NSUInteger _outstandingEvents;

    // Access JavaScriptCore and event state on _queue only.
    JSContext *_context;
    JSValue *_kernel;
    NSString *_exceptionMessage;
    NSString *_stopReason;
    NSMutableArray<OSLogicEvent *> *_events;
    OSLogicEvent *_activeEvent;
    NSMutableSet<NSNumber *> *_nativeCalls;
    dispatch_source_t _deadline;
}

- (instancetype)initWithSource:(NSString *)source invocation:(OSLogicInvocation)invocation {
    NSAssert(NSThread.isMainThread, @"OSLogicRuntime requires the main thread at its public boundary");
    if ((self = [super init])) {
        _invocation = [invocation copy];
        _queue = dispatch_queue_create("com.orbspace.logic", DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL);
        NSString *script = [source copy];
        dispatch_async(_queue, ^{ [self startWithSource:script]; });
    }
    return self;
}

- (void)dispatchEvent:(NSString *)event payload:(NSDictionary *)payload completion:(OSLogicCompletion)completion {
    NSAssert(NSThread.isMainThread, @"OSLogicRuntime requires the main thread at its public boundary");
    if (_invalidated || _outstandingEvents >= OSLogicEventLimit) {
        completion(nil, _invalidated ? @"卡片已关闭" : @"卡片事件过多，请稍后重试");
        return;
    }
    if (![event isKindOfClass:NSString.class] || !event.length || event.length > 64 ||
        ![payload isKindOfClass:NSDictionary.class]) {
        completion(nil, @"卡片事件参数无效");
        return;
    }
    _outstandingEvents++;
    OSLogicEvent *record = [OSLogicEvent new];
    record.name = event;
    record.payload = payload;
    __weak typeof(self) weakSelf = self;
    record.completion = ^(id result, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) runtime = weakSelf;
            if (runtime) runtime->_outstandingEvents--;
            if (!runtime || runtime->_invalidated) completion(nil, @"卡片已关闭");
            else completion(result, error);
        });
    };
    dispatch_async(_queue, ^{
        if (self->_stopReason) {
            record.completion(nil, self->_stopReason);
            return;
        }
        if (!OSLogicEncode(record.payload, OSLogicMessageLimit)) {
            record.completion(nil, @"卡片事件参数无效或过大");
            return;
        }
        [self->_events addObject:record];
        [self runNextEvent];
    });
}

- (void)invalidate {
    NSAssert(NSThread.isMainThread, @"OSLogicRuntime requires the main thread at its public boundary");
    if (_invalidated) return;
    _invalidated = YES;
    dispatch_async(_queue, ^{ [self stopWithReason:@"卡片已关闭"]; });
}

- (void)startWithSource:(NSString *)source {
    if (!source.length || !OSLogicUTF8(source, OSLogicSnapshotLimit)) {
        [self stopWithReason:@"卡片逻辑为空或超过 512 KB"];
        return;
    }
    _events = [NSMutableArray array];
    _nativeCalls = [NSMutableSet set];
    _context = [[JSContext alloc] initWithVirtualMachine:[JSVirtualMachine new]];
    if (!_context) {
        [self stopWithReason:@"无法初始化卡片逻辑"];
        return;
    }

    __weak typeof(self) weakSelf = self;
    _context.exceptionHandler = ^(__unused JSContext *context, JSValue *exception) {
        typeof(self) runtime = weakSelf;
        if (!runtime) return;
        NSString *message = [exception toString];
        runtime->_exceptionMessage = message.length > 400 ? [message substringToIndex:400] : (message ?: @"未知脚本错误");
    };
    _context[@"__orbInvokeNative"] = ^NSString *(NSNumber *callID, NSString *module, NSString *action, NSString *encoded) {
        return [weakSelf invokeNative:callID module:module action:action encoded:encoded];
    };
    _context[@"__orbFinishEvent"] = ^(JSValue *encodedValue, JSValue *errorValue) {
        typeof(self) runtime = weakSelf;
        if (!runtime) return;
        NSString *encoded = encodedValue.isString ? [encodedValue toString] : nil;
        NSString *error = errorValue.isString ? [errorValue toString] : nil;
        OSLogicEvent *event = runtime->_activeEvent;
        dispatch_async(runtime->_queue, ^{ [runtime finishEvent:event encoded:encoded error:error]; });
    };
    _kernel = [_context evaluateScript:OSLogicBootstrap];
    if (!_exceptionMessage && _kernel.isObject) {
        [_context evaluateScript:source withSourceURL:[NSURL URLWithString:@"orb-logic:///logic.js"]];
    }
    if (_exceptionMessage || !_kernel.isObject) {
        [self stopWithReason:_exceptionMessage ?: @"无法初始化卡片逻辑"];
    }
}

- (void)runNextEvent {
    if (_activeEvent || !_events.count || _stopReason) return;
    _activeEvent = _events.firstObject;
    [_events removeObjectAtIndex:0];
    _deadline = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_deadline, dispatch_time(DISPATCH_TIME_NOW, 125 * NSEC_PER_SEC),
                              DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
    __weak typeof(self) weakSelf = self;
    OSLogicEvent *event = _activeEvent;
    dispatch_source_set_event_handler(_deadline, ^{
        typeof(self) runtime = weakSelf;
        if (runtime && runtime->_activeEvent == event) [runtime stopWithReason:@"卡片逻辑超时，请重新打开"];
    });
    dispatch_resume(_deadline);
    _exceptionMessage = nil;
    [_kernel[@"start"] callWithArguments:@[_activeEvent.name, _activeEvent.payload]];
    if (_exceptionMessage) [self stopWithReason:_exceptionMessage];
}

- (void)finishEvent:(OSLogicEvent *)event encoded:(NSString *)encoded error:(NSString *)error {
    if (!event || _activeEvent != event) return;
    [self clearActiveEvent];
    NSData *data = error ? nil : OSLogicUTF8(encoded, OSLogicSnapshotLimit);
    id state = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:NULL] : nil;
    if (!error && ![state isKindOfClass:NSDictionary.class] && state != NSNull.null) {
        error = @"卡片状态需要是 JSON 对象且不超过 512 KB";
    }
    event.completion(error ? nil : state, error);
    [self runNextEvent];
}

- (NSString *)invokeNative:(NSNumber *)callID module:(NSString *)module action:(NSString *)action encoded:(NSString *)encoded {
    if (!_activeEvent || _nativeCalls.count >= OSLogicInvocationLimit) return @"卡片原生请求暂不可用";
    if (!module.length || module.length > 64 || !action.length || action.length > 64) return @"原生请求模块或动作无效";
    NSData *data = OSLogicUTF8(encoded, OSLogicMessageLimit);
    id params = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![params isKindOfClass:NSDictionary.class]) return @"原生请求参数无效或过大";

    [_nativeCalls addObject:callID];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) runtime = weakSelf;
        if (!runtime || runtime->_invalidated) return;
        runtime->_invocation(module, action, params, ^(id result, NSString *error) {
            typeof(self) current = weakSelf;
            if (!current) return;
            dispatch_async(current->_queue, ^{ [current settleNativeCall:callID result:result error:error]; });
        });
    });
    return nil;
}

- (void)settleNativeCall:(NSNumber *)callID result:(id)result error:(NSString *)error {
    if (![_nativeCalls containsObject:callID]) return;
    [_nativeCalls removeObject:callID];
    id value = result ?: NSNull.null;
    if (!error && !OSLogicEncode(value, OSLogicSnapshotLimit)) error = @"原生结果无效或过大";
    _exceptionMessage = nil;
    [_kernel[@"settle"] callWithArguments:@[callID, error ? NSNull.null : value, error ?: (id)NSNull.null]];
    if (_exceptionMessage) [self stopWithReason:_exceptionMessage];
}

- (void)clearActiveEvent {
    if (_deadline) {
        dispatch_source_cancel(_deadline);
        _deadline = nil;
    }
    _activeEvent = nil;
    [_nativeCalls removeAllObjects];
    [_kernel[@"endEvent"] callWithArguments:@[]];
}

- (void)stopWithReason:(NSString *)reason {
    if (_stopReason) return;
    _stopReason = [reason copy];
    OSLogicEvent *active = _activeEvent;
    [self clearActiveEvent];
    _kernel = nil;
    _context = nil;
    if (active) active.completion(nil, reason);
    for (OSLogicEvent *event in _events) event.completion(nil, reason);
    [_events removeAllObjects];
}
@end
