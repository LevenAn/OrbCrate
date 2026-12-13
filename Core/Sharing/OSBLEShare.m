#import "OSBLEShare.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonHMAC.h>
#import <Security/Security.h>
#import <stdint.h>

static const NSUInteger OSBLEArchiveLimit = 2 * 1024 * 1024;
static const NSUInteger OSBLENonceLength = 16;
static const NSUInteger OSBLEProofLength = 16;
static const NSUInteger OSBLEMACLength = 32;
static const NSUInteger OSBLEDataHeaderLength = 5;
static const NSTimeInterval OSBLESessionDuration = 300;
static const NSTimeInterval OSBLEIdleDuration = 30;

typedef NS_ENUM(uint8_t, OSBLEFrame) {
    OSBLEFrameHello = 1,
    OSBLEFrameChallenge,
    OSBLEFrameAuthenticate,
    OSBLEFrameLength,
    OSBLEFrameData,
    OSBLEFrameReceived,
};

typedef NS_ENUM(NSUInteger, OSBLETransferState) {
    OSBLETransferIdle,
    OSBLETransferAwaitChallenge,
    OSBLETransferAwaitProof,
    OSBLETransferEncrypting,
    OSBLETransferAwaitLength,
    OSBLETransferBytes,
    OSBLETransferVerifying,
    OSBLETransferAwaitReceipt,
};

static NSError *OSBLEError(NSString *message) {
    return [NSError errorWithDomain:@"OrbSpace.BLE" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSData *OSBLERandom(NSUInteger count) {
    NSMutableData *data = [NSMutableData dataWithLength:count];
    return SecRandomCopyBytes(kSecRandomDefault, count, data.mutableBytes) == errSecSuccess ? data : nil;
}

static NSData *OSBLEMAC(NSData *key, NSData *body) {
    uint8_t bytes[32];
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, body.bytes, body.length, bytes);
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

static BOOL OSBLEEqual(NSData *left, NSData *right) {
    if (!left || !right || left.length != right.length) return NO;
    const uint8_t *a = left.bytes;
    const uint8_t *b = right.bytes;
    volatile uint8_t difference = 0;
    for (NSUInteger index = 0; index < left.length; index++) difference |= a[index] ^ b[index];
    return difference == 0;
}

static NSData *OSBLEDerive(NSData *secret, NSString *session, NSString *label, NSData *client, NSData *server) {
    NSMutableData *context = [[[NSString stringWithFormat:@"OrbSpace/BLE/1/%@/%@/", session, label]
                               dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [context appendData:client];
    [context appendData:server];
    return OSBLEMAC(secret, context);
}

static NSData *OSBLEProof(NSData *secret, NSString *session, NSString *label, NSData *client, NSData *server) {
    NSData *proof = OSBLEDerive(secret, session, label, client, server);
    return [proof subdataWithRange:NSMakeRange(0, OSBLEProofLength)];
}

static NSData *OSBLECrypt(CCOperation operation, NSData *input, NSData *key, NSData *iv) {
    NSMutableData *output = [NSMutableData dataWithLength:input.length + kCCBlockSizeAES128];
    size_t written = 0;
    CCCryptorStatus status = CCCrypt(operation, kCCAlgorithmAES, kCCOptionPKCS7Padding, key.bytes, key.length,
        iv.bytes, input.bytes, input.length, output.mutableBytes, output.length, &written);
    if (status != kCCSuccess) return nil;
    output.length = written;
    return output;
}

/// AES-256-CBC with Encrypt-then-MAC. Keys and IV are derived for each fresh pair of nonces.
static NSData *OSBLEEnvelope(BOOL encrypt, NSData *input, NSData *secret, NSString *session,
                             NSData *client, NSData *server) {
    NSData *encryptionKey = OSBLEDerive(secret, session, @"encryption", client, server);
    NSData *iv = OSBLEDerive(secret, session, @"iv", client, server);
    NSData *macKey = OSBLEDerive(secret, session, @"file-mac", client, server);
    if (encrypt) {
        NSMutableData *encrypted = [OSBLECrypt(kCCEncrypt, input, encryptionKey, iv) mutableCopy];
        if (!encrypted) return nil;
        [encrypted appendData:OSBLEMAC(macKey, encrypted)];
        return encrypted;
    }

    if (input.length < kCCBlockSizeAES128 + OSBLEMACLength ||
        input.length > OSBLEArchiveLimit + kCCBlockSizeAES128 + OSBLEMACLength) return nil;
    NSUInteger cipherLength = input.length - OSBLEMACLength;
    if (cipherLength % kCCBlockSizeAES128 != 0) return nil;
    NSData *encrypted = [input subdataWithRange:NSMakeRange(0, cipherLength)];
    NSData *tag = [input subdataWithRange:NSMakeRange(cipherLength, OSBLEMACLength)];
    if (!OSBLEEqual(tag, OSBLEMAC(macKey, encrypted))) return nil;
    NSData *plain = OSBLECrypt(kCCDecrypt, encrypted, encryptionKey, iv);
    return plain.length && plain.length <= OSBLEArchiveLimit ? plain : nil;
}

static NSData *OSBLEMakeFrame(OSBLEFrame type, NSData *payload) {
    NSMutableData *frame = [NSMutableData dataWithBytes:&type length:sizeof(type)];
    [frame appendData:payload];
    return frame;
}

static NSData *OSBLENumberFrame(OSBLEFrame type, uint32_t number) {
    uint32_t value = CFSwapInt32HostToBig(number);
    return OSBLEMakeFrame(type, [NSData dataWithBytes:&value length:sizeof(value)]);
}

static uint32_t OSBLEReadNumber(NSData *frame) {
    uint32_t value;
    [frame getBytes:&value range:NSMakeRange(1, sizeof(value))];
    return CFSwapInt32BigToHost(value);
}

static CBUUID *OSBLEControlUUID(void) {
    return [CBUUID UUIDWithString:@"FCA930AB-901F-48B4-9F12-FBC6BF5B1A8E"];
}

static CBUUID *OSBLEOutputUUID(void) {
    return [CBUUID UUIDWithString:@"FCA930AB-901F-48B4-9F12-FBC6BF5B1A8F"];
}

static NSString *OSBLEPairingCode(NSString *session, NSData *secret) {
    NSString *encoded = [[secret base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    encoded = [encoded stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    encoded = [encoded stringByReplacingOccurrencesOfString:@"=" withString:@""];
    return [NSString stringWithFormat:@"orbshare://ble?v=1&s=%@&k=%@", session, encoded];
}

static BOOL OSBLEParseCode(NSString *code, NSString **session, NSData **secret) {
    if (![code isKindOfClass:NSString.class] || code.length > 150) return NO;
    NSURLComponents *parts = [NSURLComponents componentsWithString:code];
    if (![parts.scheme isEqualToString:@"orbshare"] || ![parts.host isEqualToString:@"ble"] ||
        parts.user || parts.password || parts.port || parts.path.length || parts.fragment || parts.queryItems.count != 3) return NO;
    NSMutableDictionary<NSString *, NSString *> *params = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in parts.queryItems) {
        if (!item.value.length || params[item.name]) return NO;
        params[item.name] = item.value;
    }
    NSUUID *identifier = params[@"s"] ? [[NSUUID alloc] initWithUUIDString:params[@"s"]] : nil;
    NSString *key = params[@"k"];
    if (!identifier || ![params[@"v"] isEqualToString:@"1"] || key.length != 43) return NO;
    NSCharacterSet *alphabet = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"];
    if ([key rangeOfCharacterFromSet:alphabet.invertedSet].location != NSNotFound) return NO;
    key = [[key stringByReplacingOccurrencesOfString:@"-" withString:@"+"] stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    NSData *decoded = [[NSData alloc] initWithBase64EncodedString:[key stringByAppendingString:@"="] options:0];
    if (decoded.length != 32) return NO;
    *session = identifier.UUIDString.lowercaseString;
    *secret = decoded;
    return YES;
}

@interface OSBLEShare () <CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate>
@end

@implementation OSBLEShare {
    CBPeripheralManager *_advertiser;
    CBCentralManager *_scanner;
    CBMutableCharacteristic *_sendOutput;
    CBMutableService *_advertisedService;
    CBPeripheral *_remote;
    CBCharacteristic *_receiveControl;
    CBCharacteristic *_receiveOutput;
    CBCentral *_recipient;
    OSBLETransferState _sendState;
    OSBLETransferState _receiveState;
    NSData *_file;
    NSString *_session;
    NSData *_secret;
    NSData *_clientNonce;
    NSData *_serverNonce;
    NSData *_pendingIndication;
    NSData *_sealedFile;
    NSMutableData *_incomingFile;
    NSData *_verifiedFile;
    NSUInteger _sendOffset;
    NSUInteger _expectedBytes;
    uint32_t _sendSequence;
    uint32_t _receiveSequence;
    NSUInteger _generation;
    NSUInteger _attempt;
    BOOL _advertised;
    BOOL _sendPumpScheduled;
    dispatch_source_t _timer;
    NSTimeInterval _sessionDeadline;
    NSTimeInterval _idleDeadline;
    void (^_senderReady)(NSString *, NSError *);
    void (^_receiverDone)(NSData *, NSError *);
}

- (void)dealloc {
    if (_timer) dispatch_source_cancel(_timer);
}

- (void)startSendingData:(NSData *)data completion:(void (^)(NSString *, NSError *))completion {
    [self stop];
    if (!data.length || data.length > OSBLEArchiveLimit) {
        completion(nil, OSBLEError(@"蓝牙分享仅支持不超过 2 MiB 的应用包"));
        return;
    }
    _secret = OSBLERandom(32);
    if (!_secret) {
        completion(nil, OSBLEError(@"无法创建蓝牙配对密钥"));
        return;
    }
    _file = [data copy];
    _session = NSUUID.UUID.UUIDString.lowercaseString;
    _senderReady = [completion copy];
    _advertiser = [[CBPeripheralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()
        options:@{CBPeripheralManagerOptionShowPowerAlertKey: @NO}];
    [self startTimer];
    _idleDeadline = NSProcessInfo.processInfo.systemUptime + OSBLEIdleDuration;
}

- (void)receiveFromQRCode:(NSString *)code completion:(void (^)(NSData *, NSError *))completion {
    [self stop];
    NSString *session;
    NSData *secret;
    if (!OSBLEParseCode(code, &session, &secret)) {
        completion(nil, OSBLEError(@"蓝牙配对二维码无效或版本不受支持"));
        return;
    }

    _session = session;
    _secret = secret;
    _receiverDone = [completion copy];
    _scanner = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()
        options:@{CBCentralManagerOptionShowPowerAlertKey: @NO}];
    [self startTimer];
    [self touchReceiver];
}

- (void)startTimer {
    _sessionDeadline = NSProcessInfo.processInfo.systemUptime + OSBLESessionDuration;
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 4);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{ [weakSelf checkTimeout]; });
    dispatch_resume(_timer);
}

- (void)checkTimeout {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now >= _sessionDeadline) {
        [self fail:@"蓝牙分享已过期，请重新配对"];
    } else if (_idleDeadline > 0 && now >= _idleDeadline) {
        if (!_advertised) [self fail:@"蓝牙连接超时，请保持两台手机在前台且相互靠近"];
        else [self resetSenderAttempt];
    }
}

- (void)touchReceiver {
    _idleDeadline = NSProcessInfo.processInfo.systemUptime + OSBLEIdleDuration;
}

- (void)fail:(NSString *)message {
    NSError *error = OSBLEError(message);
    if (_receiverDone) {
        [self finishReceiving:nil error:error];
        return;
    }
    void (^ready)(NSString *, NSError *) = _senderReady;
    void (^ended)(NSError *) = _advertised ? self.senderEndedHandler : nil;
    [self stop];
    if (ready) ready(nil, error);
    else if (ended) ended(error);
}

- (void)finishReceiving:(NSData *)file error:(NSError *)error {
    void (^completion)(NSData *, NSError *) = _receiverDone;
    [self stop];
    if (completion) completion(file, error);
}

- (void)resetSenderAttempt {
    _attempt++;
    _recipient = nil;
    _pendingIndication = nil;
    _sealedFile = nil;
    _clientNonce = nil;
    _serverNonce = nil;
    _sendState = OSBLETransferIdle;
    _sendOffset = 0;
    _sendSequence = 0;
    _idleDeadline = 0;
    _sendPumpScheduled = NO;
}

- (void)stop {
    _generation++;
    if (_timer) dispatch_source_cancel(_timer);
    _timer = nil;
    _advertiser.delegate = nil;
    [_advertiser stopAdvertising];
    [_advertiser removeAllServices];
    _advertiser = nil;
    _scanner.delegate = nil;
    [_scanner stopScan];
    _remote.delegate = nil;
    if (_remote) [_scanner cancelPeripheralConnection:_remote];
    _scanner = nil;
    _remote = nil;
    _advertisedService = nil;
    _sendOutput = nil;
    _receiveControl = nil;
    _receiveOutput = nil;
    _advertised = NO;
    _senderReady = nil;
    _receiverDone = nil;
    _file = nil;
    _session = nil;
    _secret = nil;
    _incomingFile = nil;
    _verifiedFile = nil;
    _receiveState = OSBLETransferIdle;
    [self resetSenderAttempt];
}

- (NSString *)reasonForState:(CBManagerState)state {
    switch (state) {
        case CBManagerStateUnauthorized: return @"请在系统设置中允许 OrbSpace 使用蓝牙";
        case CBManagerStatePoweredOff: return @"请开启蓝牙后重试";
        case CBManagerStateUnsupported: return @"此设备不支持蓝牙直传";
        default: return nil;
    }
}

#pragma mark - Sending

- (void)peripheralManagerDidUpdateState:(CBPeripheralManager *)manager {
    if (manager != _advertiser) return;
    NSString *reason = [self reasonForState:manager.state];
    if (manager.state == CBManagerStateResetting && _advertisedService) reason = @"系统正在重置蓝牙，请重新发起分享";
    if (reason) { [self fail:reason]; return; }
    if (manager.state != CBManagerStatePoweredOn || _advertisedService) return;

    CBMutableCharacteristic *control = [[CBMutableCharacteristic alloc] initWithType:OSBLEControlUUID()
        properties:CBCharacteristicPropertyWrite value:nil permissions:CBAttributePermissionsWriteable];
    _sendOutput = [[CBMutableCharacteristic alloc] initWithType:OSBLEOutputUUID()
        properties:CBCharacteristicPropertyIndicate value:nil permissions:0];
    _advertisedService = [[CBMutableService alloc] initWithType:[CBUUID UUIDWithString:_session] primary:YES];
    _advertisedService.characteristics = @[control, _sendOutput];
    [manager addService:_advertisedService];
}

- (void)peripheralManager:(CBPeripheralManager *)manager didAddService:(CBService *)service error:(NSError *)error {
    if (manager != _advertiser || service != _advertisedService) return;
    if (error) { [self fail:@"无法建立蓝牙分享服务"]; return; }
    [manager startAdvertising:@{CBAdvertisementDataServiceUUIDsKey: @[service.UUID]}];
}

- (void)peripheralManagerDidStartAdvertising:(CBPeripheralManager *)manager error:(NSError *)error {
    if (manager != _advertiser) return;
    if (error) { [self fail:@"无法发布蓝牙分享服务"]; return; }
    _advertised = YES;
    _idleDeadline = 0;
    void (^ready)(NSString *, NSError *) = _senderReady;
    _senderReady = nil;
    if (ready) ready(OSBLEPairingCode(_session, _secret), nil);
}

- (BOOL)isRecipient:(CBCentral *)central {
    return [_recipient.identifier isEqual:central.identifier];
}

- (void)peripheralManager:(CBPeripheralManager *)manager central:(CBCentral *)central
  didUnsubscribeFromCharacteristic:(CBCharacteristic *)characteristic {
    if (manager == _advertiser && characteristic == _sendOutput && [self isRecipient:central]) {
        [self resetSenderAttempt];
    }
}

- (void)peripheralManager:(CBPeripheralManager *)manager didReceiveWriteRequests:(NSArray<CBATTRequest *> *)requests {
    CBATTRequest *request = requests.firstObject;
    if (manager != _advertiser || !request) return;
    CBATTError result = CBATTErrorRequestNotSupported;
    if (requests.count == 1 && [request.characteristic.UUID isEqual:OSBLEControlUUID()] && request.offset == 0 && request.value.length) {
        result = [self handleSenderFrame:request.value from:request.central];
    }
    [manager respondToRequest:request withResult:result];
    if (result == CBATTErrorSuccess) {
        if (*(const uint8_t *)request.value.bytes == OSBLEFrameReceived && self.progressHandler) self.progressHandler(1.0);
        else [self pumpSender];
    }
}

- (CBATTError)handleSenderFrame:(NSData *)frame from:(CBCentral *)central {
    OSBLEFrame type = *(const uint8_t *)frame.bytes;
    if (type == OSBLEFrameHello && _sendState == OSBLETransferIdle) {
        if (frame.length != OSBLENonceLength + 1 || central.maximumUpdateValueLength < OSBLENonceLength + 1) {
            return CBATTErrorInvalidAttributeValueLength;
        }
        BOOL subscribed = NO;
        for (CBCentral *candidate in _sendOutput.subscribedCentrals) {
            if ([candidate.identifier isEqual:central.identifier]) {
                subscribed = YES;
                break;
            }
        }
        if (!subscribed) return CBATTErrorWriteNotPermitted;
        _serverNonce = OSBLERandom(OSBLENonceLength);
        if (!_serverNonce) return CBATTErrorInsufficientResources;
        _recipient = central;
        _clientNonce = [frame subdataWithRange:NSMakeRange(1, OSBLENonceLength)];
        _pendingIndication = OSBLEMakeFrame(OSBLEFrameChallenge, _serverNonce);
        _sendState = OSBLETransferAwaitProof;
        [self touchReceiver];
        return CBATTErrorSuccess;
    }
    if (![self isRecipient:central]) return CBATTErrorWriteNotPermitted;
    if (frame.length != OSBLEProofLength + 1) return CBATTErrorInvalidAttributeValueLength;
    NSData *given = [frame subdataWithRange:NSMakeRange(1, OSBLEProofLength)];
    if (type == OSBLEFrameAuthenticate && _sendState == OSBLETransferAwaitProof) {
        NSData *needed = OSBLEProof(_secret, _session, @"client-proof", _clientNonce, _serverNonce);
        if (!OSBLEEqual(given, needed)) {
            [self resetSenderAttempt];
            return CBATTErrorWriteNotPermitted;
        }
        _sendState = OSBLETransferEncrypting;
        [self touchReceiver];
        [self sealForSender];
        return CBATTErrorSuccess;
    }
    if (type == OSBLEFrameReceived && _sendState == OSBLETransferAwaitReceipt) {
        NSData *needed = OSBLEProof(_secret, _session, @"received-proof", _clientNonce, _serverNonce);
        if (!OSBLEEqual(given, needed)) return CBATTErrorWriteNotPermitted;
        [self resetSenderAttempt];
        return CBATTErrorSuccess;
    }
    return CBATTErrorRequestNotSupported;
}

- (void)sealForSender {
    NSData *file = _file;
    NSData *secret = _secret;
    NSString *session = _session;
    NSData *client = _clientNonce;
    NSData *server = _serverNonce;
    NSUInteger attempt = _attempt;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *sealed = OSBLEEnvelope(YES, file, secret, session, client, server);
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf sendSealedFile:sealed attempt:attempt]; });
    });
}

- (void)sendSealedFile:(NSData *)sealed attempt:(NSUInteger)attempt {
    if (attempt != _attempt || _sendState != OSBLETransferEncrypting) return;
    if (!sealed) {
        [self resetSenderAttempt];
        return;
    }
    _sealedFile = sealed;
    _pendingIndication = OSBLENumberFrame(OSBLEFrameLength, (uint32_t)sealed.length);
    _sendState = OSBLETransferBytes;
    [self pumpSender];
}

- (void)peripheralManagerIsReadyToUpdateSubscribers:(CBPeripheralManager *)manager {
    if (manager == _advertiser) [self pumpSender];
}

- (void)pumpSender {
    if (!_recipient) return;
    NSArray<CBCentral *> *recipients = @[_recipient];
    if (_pendingIndication) {
        if (![_advertiser updateValue:_pendingIndication forCharacteristic:_sendOutput onSubscribedCentrals:recipients]) return;
        _pendingIndication = nil;
        [self touchReceiver];
    }
    if (_sendState != OSBLETransferBytes) return;
    if (_recipient.maximumUpdateValueLength <= OSBLEDataHeaderLength) {
        [self resetSenderAttempt];
        return;
    }
    NSUInteger blockLength = _recipient.maximumUpdateValueLength - OSBLEDataHeaderLength;
    NSUInteger sentThisPass = 0;
    while (_sendOffset < _sealedFile.length && sentThisPass < 24) {
        NSUInteger length = MIN(blockLength, _sealedFile.length - _sendOffset);
        NSMutableData *frame = [OSBLENumberFrame(OSBLEFrameData, _sendSequence) mutableCopy];
        const uint8_t *bytes = _sealedFile.bytes;
        [frame appendBytes:bytes + _sendOffset length:length];
        if (![_advertiser updateValue:frame forCharacteristic:_sendOutput onSubscribedCentrals:recipients]) break;
        _sendOffset += length;
        _sendSequence++;
        sentThisPass++;
    }
    if (sentThisPass) {
        [self touchReceiver];
        if (self.progressHandler) self.progressHandler(MIN(0.99, (double)_sendOffset / _sealedFile.length));
    }
    if (_sendOffset == _sealedFile.length && _sendState == OSBLETransferBytes) {
        _sendState = OSBLETransferAwaitReceipt;
    } else if (sentThisPass == 24 && !_sendPumpScheduled && _sendState == OSBLETransferBytes) {
        _sendPumpScheduled = YES;
        NSUInteger attempt = _attempt;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf continueSenderAttempt:attempt]; });
    }
}

- (void)continueSenderAttempt:(NSUInteger)attempt {
    if (_attempt != attempt) return;
    _sendPumpScheduled = NO;
    [self pumpSender];
}

#pragma mark - Receiving

- (void)centralManagerDidUpdateState:(CBCentralManager *)manager {
    if (manager != _scanner) return;
    NSString *reason = [self reasonForState:manager.state];
    if (manager.state == CBManagerStateResetting && _remote) reason = @"系统正在重置蓝牙，请重新扫描发送方二维码";
    if (reason) { [self fail:reason]; return; }
    if (manager.state == CBManagerStatePoweredOn && !_remote && !manager.isScanning) {
        [manager scanForPeripheralsWithServices:@[[CBUUID UUIDWithString:_session]] options:nil];
    }
}

- (void)centralManager:(CBCentralManager *)manager didDiscoverPeripheral:(CBPeripheral *)peripheral
       advertisementData:(__unused NSDictionary<NSString *, id> *)advertisementData RSSI:(__unused NSNumber *)RSSI {
    if (manager != _scanner || _remote) return;
    [manager stopScan];
    _remote = peripheral;
    _remote.delegate = self;
    [self touchReceiver];
    [manager connectPeripheral:peripheral options:nil];
}

- (void)centralManager:(CBCentralManager *)manager didConnectPeripheral:(CBPeripheral *)peripheral {
    if (manager != _scanner || peripheral != _remote) return;
    [self touchReceiver];
    [peripheral discoverServices:@[[CBUUID UUIDWithString:_session]]];
}

- (void)centralManager:(CBCentralManager *)manager didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(__unused NSError *)error {
    if (manager == _scanner && peripheral == _remote) [self fail:@"无法连接发送手机，请重试"];
}

- (void)centralManager:(CBCentralManager *)manager didDisconnectPeripheral:(CBPeripheral *)peripheral error:(__unused NSError *)error {
    if (manager != _scanner || peripheral != _remote) return;
    if (_verifiedFile) [self finishReceiving:_verifiedFile error:nil];
    else [self fail:@"蓝牙传输中断，请重新扫描发送方二维码"];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (peripheral != _remote) return;
    CBService *service = peripheral.services.firstObject;
    if (error || ![service.UUID isEqual:[CBUUID UUIDWithString:_session]]) {
        [self fail:@"发送手机没有可用的应用包分享服务"];
        return;
    }
    [self touchReceiver];
    [peripheral discoverCharacteristics:@[OSBLEControlUUID(), OSBLEOutputUUID()] forService:service];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (peripheral != _remote) return;
    for (CBCharacteristic *characteristic in service.characteristics) {
        if ([characteristic.UUID isEqual:OSBLEControlUUID()]) _receiveControl = characteristic;
        if ([characteristic.UUID isEqual:OSBLEOutputUUID()]) _receiveOutput = characteristic;
    }
    if (error || !(_receiveControl.properties & CBCharacteristicPropertyWrite) ||
        !(_receiveOutput.properties & CBCharacteristicPropertyIndicate) ||
        [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithResponse] < OSBLENonceLength + 1) {
        [self fail:@"发送手机的蓝牙分享协议不兼容"];
        return;
    }
    [self touchReceiver];
    [peripheral setNotifyValue:YES forCharacteristic:_receiveOutput];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic
              error:(NSError *)error {
    if (peripheral != _remote || characteristic != _receiveOutput) return;
    if (error || !characteristic.isNotifying) { [self fail:@"无法订阅应用包传输通道"]; return; }
    if (_receiveState != OSBLETransferIdle) return;
    _clientNonce = OSBLERandom(OSBLENonceLength);
    if (!_clientNonce) { [self fail:@"无法创建蓝牙配对挑战"]; return; }
    _receiveState = OSBLETransferAwaitChallenge;
    [self touchReceiver];
    [peripheral writeValue:OSBLEMakeFrame(OSBLEFrameHello, _clientNonce) forCharacteristic:_receiveControl
                      type:CBCharacteristicWriteWithResponse];
}

- (void)peripheral:(CBPeripheral *)peripheral didWriteValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral != _remote || characteristic != _receiveControl) return;
    if (_verifiedFile) {
        [self finishReceiving:_verifiedFile error:nil];
    } else if (error) {
        [self fail:@"蓝牙配对未获发送方确认，请重新扫描二维码"];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral != _remote || characteristic != _receiveOutput) return;
    NSData *frame = characteristic.value;
    if (error || !frame.length) { [self fail:@"蓝牙收包失败"]; return; }
    OSBLEFrame type = *(const uint8_t *)frame.bytes;
    if (type == OSBLEFrameChallenge && _receiveState == OSBLETransferAwaitChallenge && frame.length == OSBLENonceLength + 1) {
        _serverNonce = [frame subdataWithRange:NSMakeRange(1, OSBLENonceLength)];
        NSData *proof = OSBLEProof(_secret, _session, @"client-proof", _clientNonce, _serverNonce);
        _receiveState = OSBLETransferAwaitLength;
        [self touchReceiver];
        [peripheral writeValue:OSBLEMakeFrame(OSBLEFrameAuthenticate, proof) forCharacteristic:_receiveControl
                          type:CBCharacteristicWriteWithResponse];
        return;
    }
    if (type == OSBLEFrameLength && _receiveState == OSBLETransferAwaitLength && frame.length == OSBLEDataHeaderLength) {
        NSUInteger bytes = OSBLEReadNumber(frame);
        if (bytes < kCCBlockSizeAES128 + OSBLEMACLength || bytes > OSBLEArchiveLimit + kCCBlockSizeAES128 + OSBLEMACLength ||
            (bytes - OSBLEMACLength) % kCCBlockSizeAES128 != 0) {
            [self fail:@"蓝牙应用包大小无效"];
            return;
        }
        _expectedBytes = bytes;
        _incomingFile = [NSMutableData dataWithCapacity:bytes];
        _receiveSequence = 0;
        _receiveState = OSBLETransferBytes;
        [self touchReceiver];
        return;
    }
    if (type == OSBLEFrameData && _receiveState == OSBLETransferBytes && frame.length > OSBLEDataHeaderLength &&
        OSBLEReadNumber(frame) == _receiveSequence &&
        frame.length - OSBLEDataHeaderLength <= _expectedBytes - _incomingFile.length) {
        const uint8_t *bytes = frame.bytes;
        [_incomingFile appendBytes:bytes + OSBLEDataHeaderLength length:frame.length - OSBLEDataHeaderLength];
        _receiveSequence++;
        [self touchReceiver];
        if (self.progressHandler) self.progressHandler(MIN(0.99, (double)_incomingFile.length / _expectedBytes));
        if (_receiveState == OSBLETransferBytes && _incomingFile.length == _expectedBytes) [self verifyReceivedFile];
        return;
    }
    [self fail:@"蓝牙数据帧顺序或格式无效"];
}

- (void)verifyReceivedFile {
    _receiveState = OSBLETransferVerifying;
    NSData *incoming = _incomingFile;
    _incomingFile = nil;
    NSData *secret = _secret;
    NSString *session = _session;
    NSData *client = _clientNonce;
    NSData *server = _serverNonce;
    NSUInteger generation = _generation;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *file = OSBLEEnvelope(NO, incoming, secret, session, client, server);
        NSData *receipt = OSBLEProof(secret, session, @"received-proof", client, server);
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf acknowledgeFile:file receipt:receipt generation:generation]; });
    });
}

- (void)acknowledgeFile:(NSData *)file receipt:(NSData *)receipt generation:(NSUInteger)generation {
    if (generation != _generation || _receiveState != OSBLETransferVerifying) return;
    if (!file) { [self fail:@"蓝牙应用包认证失败"]; return; }
    _verifiedFile = file;
    _receiveState = OSBLETransferAwaitReceipt;
    [self touchReceiver];
    [_remote writeValue:OSBLEMakeFrame(OSBLEFrameReceived, receipt) forCharacteristic:_receiveControl
                   type:CBCharacteristicWriteWithResponse];
}
@end
