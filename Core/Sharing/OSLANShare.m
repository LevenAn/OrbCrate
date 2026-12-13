#import "OSLANShare.h"
#import <Network/Network.h>
#import <CommonCrypto/CommonHMAC.h>
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>

static const NSUInteger OSLANLimit = 2 * 1024 * 1024;
static const NSUInteger OSLANSealedOverhead = 2 * CC_SHA256_DIGEST_LENGTH + kCCBlockSizeAES128;
static const char *OSLANService = "_orbshare._tcp";

static NSError *LANError(NSString *message) {
    return [NSError errorWithDomain:@"OrbSpace.LAN" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

static BOOL LANPrivateIPv4(const char *text) {
    if (!text) return NO;
    struct in_addr address;
    if (inet_pton(AF_INET, text, &address) != 1) return NO;
    uint32_t a = ntohl(address.s_addr);
    return (a & 0xff000000) == 0x0a000000 || (a & 0xfff00000) == 0xac100000 ||
           (a & 0xffff0000) == 0xc0a80000 || (a & 0xffff0000) == 0xa9fe0000;
}

static NSString *LANLocalIP(void) {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return nil;
    NSString *result;
    for (struct ifaddrs *entry = interfaces; entry; entry = entry->ifa_next) {
        if (!entry->ifa_addr || entry->ifa_addr->sa_family != AF_INET || !(entry->ifa_flags & IFF_UP) ||
            (entry->ifa_flags & (IFF_LOOPBACK | IFF_POINTOPOINT)) || strncmp(entry->ifa_name, "en", 2) != 0) continue;
        char text[INET_ADDRSTRLEN];
        const struct sockaddr_in *address = (const struct sockaddr_in *)entry->ifa_addr;
        if (inet_ntop(AF_INET, &address->sin_addr, text, sizeof(text)) && LANPrivateIPv4(text)) {
            result = @(text);
            if (strcmp(entry->ifa_name, "en0") == 0) break;
        }
    }
    freeifaddrs(interfaces);
    return result;
}

static NSData *LANRandom(NSUInteger count) {
    NSMutableData *data = [NSMutableData dataWithLength:count];
    return SecRandomCopyBytes(kSecRandomDefault, count, data.mutableBytes) == errSecSuccess ? data : nil;
}

static NSData *LANHMAC(NSData *secret, NSData *message) {
    unsigned char bytes[32];
    CCHmac(kCCHmacAlgSHA256, secret.bytes, secret.length, message.bytes, message.length, bytes);
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

static NSData *LANDigest(NSData *file) {
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(file.bytes, (CC_LONG)file.length, bytes);
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

static BOOL LANEqual(NSData *a, NSData *b) {
    if (!a || !b || a.length != b.length) return NO;
    volatile uint8_t comparison = 0;
    const uint8_t *x = a.bytes, *y = b.bytes;
    for (NSUInteger i = 0; i < a.length; i++) comparison |= x[i] ^ y[i];
    return comparison == 0;
}

static NSData *LANKey(NSData *secret, NSString *identifier, NSString *label, NSData *challenge, NSData *nonce) {
    NSString *context = [NSString stringWithFormat:@"OrbSpace/LAN/1/%@/%@/", identifier, label];
    NSMutableData *data = [[context dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [data appendData:challenge];
    [data appendData:nonce];
    return LANHMAC(secret, data);
}

static NSData *LANSeal(BOOL encrypt, NSData *file, NSData *secret, NSString *identifier, NSData *challenge, NSData *nonce) {
    NSData *encryption = LANKey(secret, identifier, @"encryption", challenge, nonce);
    NSData *iv = LANKey(secret, identifier, @"iv", challenge, nonce);
    NSData *mac = LANKey(secret, identifier, @"mac", challenge, nonce);
    NSData *body;
    if (encrypt) {
        if (!file.length || file.length > OSLANLimit) return nil;
        NSMutableData *plain = [LANDigest(file) mutableCopy];
        [plain appendData:file];
        body = plain;
    } else {
        if (file.length < OSLANSealedOverhead || file.length > OSLANLimit + OSLANSealedOverhead ||
            (file.length - CC_SHA256_DIGEST_LENGTH) % kCCBlockSizeAES128 != 0) return nil;
        body = [file subdataWithRange:NSMakeRange(0, file.length - 32)];
        NSData *tag = [file subdataWithRange:NSMakeRange(body.length, 32)];
        if (!LANEqual(LANHMAC(mac, body), tag)) return nil;
    }
    NSMutableData *output = [NSMutableData dataWithLength:body.length + 16];
    size_t bytesWritten = 0;
    CCCryptorStatus status = CCCrypt(encrypt ? kCCEncrypt : kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
        encryption.bytes, encryption.length, iv.bytes, body.bytes, body.length, output.mutableBytes, output.length, &bytesWritten);
    if (status != kCCSuccess || !bytesWritten) return nil;
    output.length = bytesWritten;
    if (encrypt) {
        [output appendData:LANHMAC(mac, output)];
        return output;
    }
    if (output.length <= CC_SHA256_DIGEST_LENGTH || output.length > OSLANLimit + CC_SHA256_DIGEST_LENGTH) return nil;
    NSData *expectedDigest = [output subdataWithRange:NSMakeRange(0, CC_SHA256_DIGEST_LENGTH)];
    NSData *package = [output subdataWithRange:NSMakeRange(CC_SHA256_DIGEST_LENGTH, output.length - CC_SHA256_DIGEST_LENGTH)];
    return LANEqual(expectedDigest, LANDigest(package)) ? package : nil;
}

static NSString *LANCode(NSString *ip, uint16_t port, NSString *identifier, NSData *key) {
    NSString *secret = [[[key base64EncodedStringWithOptions:0] stringByReplacingOccurrencesOfString:@"+" withString:@"-"]
        stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    return [NSString stringWithFormat:@"orbshare://lan?v=1&ip=%@&p=%u&s=%@&k=%@",
        ip, port, identifier, [secret stringByReplacingOccurrencesOfString:@"=" withString:@""]];
}

static NSDictionary *LANParse(NSString *text) {
    if (![text isKindOfClass:NSString.class] || text.length > 256) return nil;
    NSURLComponents *parts = [NSURLComponents componentsWithString:text];
    if (![parts.scheme isEqualToString:@"orbshare"] || ![parts.host isEqualToString:@"lan"] ||
        parts.fragment || parts.user || parts.password || parts.port || parts.path.length || parts.queryItems.count != 5) return nil;
    NSMutableDictionary<NSString *,NSString *> *input = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in parts.queryItems) {
        if (!item.value.length || input[item.name]) return nil;
        input[item.name] = item.value;
    }
    NSUUID *uuid = input[@"s"] ? [[NSUUID alloc] initWithUUIDString:input[@"s"]] : nil;
    NSString *port = input[@"p"], *secret = input[@"k"];
    NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
    NSCharacterSet *alphabet = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"];
    if (!uuid || !LANPrivateIPv4([input[@"ip"] UTF8String]) ||
        ![input[@"v"] isEqualToString:@"1"] || port.length == 0 || port.length > 5 ||
        [port rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound ||
        port.integerValue < 1 || port.integerValue > 65535 || secret.length != 43 ||
        [secret rangeOfCharacterFromSet:alphabet.invertedSet].location != NSNotFound) return nil;
    NSString *encoded = [[secret stringByReplacingOccurrencesOfString:@"-" withString:@"+"] stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    NSData *key = [[NSData alloc] initWithBase64EncodedString:[encoded stringByAppendingString:@"="] options:0];
    return key.length == 32 ? @{@"ip": input[@"ip"], @"port": port, @"id": uuid.UUIDString.lowercaseString, @"key": key} : nil;
}

static void LANSend(nw_connection_t connection, NSData *data, BOOL final, void (^done)(BOOL)) {
    dispatch_data_t bytes = dispatch_data_create(data.bytes, data.length, dispatch_get_main_queue(), ^{ (void)data; });
    // Keep all writes in one TCP context. Only the last write closes the sending side.
    nw_connection_send(connection, bytes, NW_CONNECTION_FINAL_MESSAGE_CONTEXT,
        final, ^(nw_error_t error) { done(error == nil); });
}

static void LANReadMore(nw_connection_t connection, NSUInteger size, NSMutableData *result, void (^done)(NSData *)) {
    uint32_t count = (uint32_t)MIN(size - result.length, 64 * 1024);
    nw_connection_receive(connection, count, count,
        ^(dispatch_data_t data, __unused nw_content_context_t context, bool final, nw_error_t error) {
        if (error || !data || dispatch_data_get_size(data) != count) { done(nil); return; }
        dispatch_data_apply(data, ^bool(__unused dispatch_data_t region, __unused size_t offset, const void *buffer, size_t length) {
            [result appendBytes:buffer length:length];
            return true;
        });
        if (result.length == size) done(result);
        else if (final) done(nil);
        else LANReadMore(connection, size, result, done);
    });
}

static void LANRead(nw_connection_t connection, NSUInteger size, void (^done)(NSData *)) {
    LANReadMore(connection, size, [NSMutableData dataWithCapacity:size], done);
}

static NSString *LANPeerName(nw_endpoint_t endpoint) {
    if (!endpoint || nw_endpoint_get_type(endpoint) != nw_endpoint_type_bonjour_service) return nil;
    const char *name = nw_endpoint_get_bonjour_service_name(endpoint);
    return name && *name ? [NSString stringWithUTF8String:name] : nil;
}

static BOOL LANConnectionIsPrivate(nw_connection_t connection) {
    nw_path_t path = nw_connection_copy_current_path(connection);
    nw_endpoint_t remote = path ? nw_path_copy_effective_remote_endpoint(path) : NULL;
    if (!remote) return NO;
    const struct sockaddr *address = nw_endpoint_get_address(remote);
    if (!address || address->sa_family != AF_INET) return NO;
    char text[INET_ADDRSTRLEN];
    return inet_ntop(AF_INET, &((const struct sockaddr_in *)address)->sin_addr, text, sizeof(text)) && LANPrivateIPv4(text);
}

@implementation OSLANShare {
    nw_listener_t _listener;
    nw_browser_t _browser;
    nw_connection_t _client;
    NSMutableSet *_senders;
    NSMutableDictionary<NSString *, NSObject *> *_names;
    void (^_ready)(NSString *, NSError *);
    void (^_browseUpdate)(NSArray<NSString *> *, NSError *);
    void (^_received)(NSData *, NSError *);
    NSData *_file;
    NSData *_secret;
    NSString *_session;
    NSString *_host;
    NSUInteger _generation;
}

- (void)stop {
    _generation++;
    _ready = nil;
    _browseUpdate = nil;
    _received = nil;
    if (_listener) nw_listener_cancel(_listener);
    if (_browser) nw_browser_cancel(_browser);
    if (_client) {
        nw_connection_set_state_changed_handler(_client, NULL);
        nw_connection_cancel(_client);
    }
    for (id sender in _senders) {
        nw_connection_t connection = (nw_connection_t)sender;
        nw_connection_set_state_changed_handler(connection, NULL);
        nw_connection_cancel(connection);
    }
    _listener = NULL;
    _browser = NULL;
    _client = NULL;
    _senders = nil;
    _names = nil;
    _file = nil;
    _secret = nil;
    _session = nil;
    _host = nil;
}

- (void)startSendingData:(NSData *)data advertiseBonjour:(BOOL)advertise completion:(void (^)(NSString *, NSError *))completion {
    [self stop];
    NSString *ip = LANLocalIP();
    NSData *key = LANRandom(32);
    if (!data.length || data.length > OSLANLimit || !ip || !key) {
        completion(nil, LANError(@"无法开启发送，请连接可互通的 Wi-Fi 并检查应用包大小"));
        return;
    }
    _file = [data copy];
    _secret = key;
    _session = NSUUID.UUID.UUIDString.lowercaseString;
    _host = ip;
    _senders = [NSMutableSet set];
    _ready = [completion copy];
    nw_parameters_t params = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_parameters_set_local_endpoint(params, nw_endpoint_create_host(ip.UTF8String, "0"));
    _listener = nw_listener_create(params);
    if (!_listener) { [self senderFailed]; return; }
    if (advertise) {
        NSString *name = [NSString stringWithFormat:@"OrbSpace %@", [_session substringToIndex:8]];
        nw_listener_set_advertise_descriptor(_listener, nw_advertise_descriptor_create_bonjour_service(name.UTF8String, OSLANService, "local."));
    }
    NSUInteger generation = _generation;
    __weak typeof(self) weakSelf = self;
    nw_listener_set_new_connection_handler(_listener, ^(nw_connection_t connection) {
        typeof(self) share = weakSelf;
        if (!share || share->_generation != generation) { nw_connection_cancel(connection); return; }
        [share serve:connection];
    });
    nw_listener_set_state_changed_handler(_listener, ^(nw_listener_state_t state, __unused nw_error_t error) {
        typeof(self) share = weakSelf;
        if (!share || share->_generation != generation) return;
        if (state == nw_listener_state_ready && share->_ready) {
            uint16_t port = nw_listener_get_port(share->_listener);
            if (!port) { [share senderFailed]; return; }
            void (^ready)(NSString *, NSError *) = share->_ready;
            share->_ready = nil;
            ready(LANCode(share->_host, port, share->_session, share->_secret), nil);
        } else if (state == nw_listener_state_failed) [share senderFailed];
    });
    nw_listener_set_queue(_listener, dispatch_get_main_queue());
    nw_listener_start(_listener);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) share = weakSelf;
        if (share && share->_generation == generation && share->_ready) [share senderFailed];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) share = weakSelf;
        if (share && share->_generation == generation) [share endSender:@"局域网分享码已过期，请重新生成。"];
    });
}

- (void)senderFailed {
    [self endSender:@"无法启动或继续局域网分享，请检查网络和本地网络授权。"];
}

- (void)endSender:(NSString *)message {
    void (^ready)(NSString *, NSError *) = _ready;
    void (^ended)(NSError *) = self.senderEndedHandler;
    [self stop];
    if (ready) ready(nil, LANError(message));
    else if (ended) ended(LANError(message));
}

- (void)serve:(nw_connection_t)connection {
    if (_senders.count >= 8) { nw_connection_cancel(connection); return; }
    [_senders addObject:(id)connection];
    NSUInteger generation = _generation;
    __weak typeof(self) weakSelf = self;
    nw_connection_set_state_changed_handler(connection, ^(nw_connection_state_t state, __unused nw_error_t error) {
        typeof(self) share = weakSelf;
        if (!share || share->_generation != generation) return;
        if (state == nw_connection_state_ready) {
            if (LANConnectionIsPrivate(connection)) [share authenticate:connection generation:generation];
            else [share finishSender:connection generation:generation];
        } else if (state == nw_connection_state_failed || state == nw_connection_state_cancelled) {
            [share finishSender:connection generation:generation];
        }
    });
    nw_connection_set_queue(connection, dispatch_get_main_queue());
    nw_connection_start(connection);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weakSelf finishSender:connection generation:generation];
    });
}

- (void)finishSender:(nw_connection_t)connection generation:(NSUInteger)generation {
    if (_generation != generation || ![_senders containsObject:(id)connection]) return;
    [_senders removeObject:(id)connection];
    nw_connection_set_state_changed_handler(connection, NULL);
    nw_connection_cancel(connection);
}

- (void)authenticate:(nw_connection_t)connection generation:(NSUInteger)generation {
    NSData *challenge = LANRandom(16);
    if (!challenge) { [self finishSender:connection generation:generation]; return; }
    __weak typeof(self) weakSelf = self;
    LANSend(connection, challenge, NO, ^(BOOL sent) {
        typeof(self) share = weakSelf;
        if (!share || share->_generation != generation) return;
        if (!sent) { [share finishSender:connection generation:generation]; return; }
        LANRead(connection, 48, ^(NSData *response) {
            [weakSelf handleProof:response challenge:challenge peer:connection generation:generation];
        });
    });
}

- (void)handleProof:(NSData *)response challenge:(NSData *)challenge peer:(nw_connection_t)connection generation:(NSUInteger)generation {
    if (_generation != generation || ![_senders containsObject:(id)connection]) return;
    if (!response) { [self finishSender:connection generation:generation]; return; }
    NSData *nonce = [response subdataWithRange:NSMakeRange(0, 16)];
    NSData *proof = [response subdataWithRange:NSMakeRange(16, 32)];
    if (!LANEqual(proof, LANKey(_secret, _session, @"client", challenge, nonce))) {
        [self finishSender:connection generation:generation];
        return;
    }
    NSData *file = _file, *secret = _secret;
    NSString *identifier = _session;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *sealed = LANSeal(YES, file, secret, identifier, challenge, nonce);
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf sendSealedData:sealed peer:connection generation:generation]; });
    });
}

- (void)sendSealedData:(NSData *)sealed peer:(nw_connection_t)connection generation:(NSUInteger)generation {
    if (_generation != generation || ![_senders containsObject:(id)connection]) return;
    if (!sealed) { [self finishSender:connection generation:generation]; return; }
    uint32_t size = htonl((uint32_t)sealed.length);
    NSMutableData *packet = [NSMutableData dataWithBytes:&size length:sizeof(size)];
    [packet appendData:sealed];
    __weak typeof(self) weakSelf = self;
    LANSend(connection, packet, YES, ^(BOOL sent) {
        if (!sent) { [weakSelf finishSender:connection generation:generation]; return; }
        LANRead(connection, 1, ^(__unused NSData *confirmation) { [weakSelf finishSender:connection generation:generation]; });
    });
}

- (void)startBrowsing:(void (^)(NSArray<NSString *> *, NSError *))update {
    [self stop];
    _browseUpdate = [update copy];
    _names = [NSMutableDictionary dictionary];
    nw_browse_descriptor_t descriptor = nw_browse_descriptor_create_bonjour_service(OSLANService, "local.");
    _browser = nw_browser_create(descriptor, nw_parameters_create());
    if (!_browser) { update(@[], LANError(@"无法搜索 Bonjour 设备")); return; }
    NSUInteger generation = _generation;
    __weak typeof(self) weakSelf = self;
    nw_browser_set_state_changed_handler(_browser, ^(nw_browser_state_t state, __unused nw_error_t error) {
        typeof(self) share = weakSelf;
        if (!share || share->_generation != generation || !share->_browseUpdate) return;
        if (state == nw_browser_state_failed || state == nw_browser_state_waiting) {
            share->_browseUpdate(@[], LANError(@"无法搜索 Bonjour，请检查本地网络权限"));
        } else if (state == nw_browser_state_ready) [share emitPeers];
    });
    nw_browser_set_browse_results_changed_handler(_browser, ^(nw_browse_result_t oldResult, nw_browse_result_t result, bool done) {
        typeof(self) share = weakSelf;
        if (!share || share->_generation != generation) return;
        if (oldResult) {
            NSString *name = LANPeerName(nw_browse_result_copy_endpoint(oldResult));
            if (name) [share->_names removeObjectForKey:name];
        }
        if (result) {
            nw_endpoint_t endpoint = nw_browse_result_copy_endpoint(result);
            NSString *name = LANPeerName(endpoint);
            if (name && share->_names.count < 64) share->_names[name] = (id)endpoint;
        }
        if (done) [share emitPeers];
    });
    nw_browser_set_queue(_browser, dispatch_get_main_queue());
    nw_browser_start(_browser);
}

- (void)emitPeers {
    if (_browseUpdate) _browseUpdate([_names.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)], nil);
}

- (void)receiveFromQRCode:(NSString *)code bonjourService:(NSString *)service completion:(void (^)(NSData *, NSError *))completion {
    NSDictionary *parameters = LANParse(code);
    NSString *servicePrefix = [NSString stringWithFormat:@"OrbSpace %@", [parameters[@"id"] substringToIndex:8]];
    BOOL matchesBonjour = !service || (_names[service] &&
        ([service isEqualToString:servicePrefix] || [service hasPrefix:[servicePrefix stringByAppendingString:@" ("]]));
    [self stop];
    if (!parameters || !matchesBonjour) { completion(nil, LANError(@"分享码无效或与所选 Bonjour 设备不一致")); return; }
    // Bonjour discovers the sender; the scanned code pins the actual private address and session.
    nw_endpoint_t endpoint = nw_endpoint_create_host([parameters[@"ip"] UTF8String], [parameters[@"port"] UTF8String]);
    nw_parameters_t params = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    _client = nw_connection_create(endpoint, params);
    if (!_client) { completion(nil, LANError(@"无法创建局域网连接")); return; }
    _received = [completion copy];
    NSUInteger generation = _generation;
    __weak typeof(self) weakSelf = self;
    nw_connection_set_state_changed_handler(_client, ^(nw_connection_state_t state, __unused nw_error_t error) {
        typeof(self) share = weakSelf;
        if (!share || share->_generation != generation) return;
        if (state == nw_connection_state_ready) {
            if (LANConnectionIsPrivate(share->_client)) [share requestFile:parameters generation:generation];
            else [share finishReceiving:nil generation:generation];
        } else if (state == nw_connection_state_failed || state == nw_connection_state_cancelled) {
            [share finishReceiving:nil generation:generation];
        }
    });
    nw_connection_set_queue(_client, dispatch_get_main_queue());
    nw_connection_start(_client);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weakSelf finishReceiving:nil generation:generation];
    });
}

- (void)requestFile:(NSDictionary *)parameters generation:(NSUInteger)generation {
    __weak typeof(self) weakSelf = self;
    nw_connection_t connection = _client;
    LANRead(connection, 16, ^(NSData *challenge) {
        typeof(self) share = weakSelf;
        if (!share || share->_generation != generation) return;
        NSData *nonce = LANRandom(16);
        if (!challenge || !nonce) { [share finishReceiving:nil generation:generation]; return; }
        NSMutableData *proof = [nonce mutableCopy];
        [proof appendData:LANKey(parameters[@"key"], parameters[@"id"], @"client", challenge, nonce)];
        LANSend(connection, proof, NO, ^(BOOL sent) {
            if (!sent) { [weakSelf finishReceiving:nil generation:generation]; return; }
            LANRead(connection, 4, ^(NSData *lengthData) {
                [weakSelf readFileLength:lengthData parameters:parameters challenge:challenge nonce:nonce generation:generation];
            });
        });
    });
}

- (void)readFileLength:(NSData *)lengthData parameters:(NSDictionary *)parameters
            challenge:(NSData *)challenge nonce:(NSData *)nonce generation:(NSUInteger)generation {
    if (_generation != generation) return;
    uint32_t size = 0;
    [lengthData getBytes:&size length:sizeof(size)];
    size = ntohl(size);
    if (size < OSLANSealedOverhead || size > OSLANLimit + OSLANSealedOverhead ||
        (size - CC_SHA256_DIGEST_LENGTH) % kCCBlockSizeAES128 != 0) {
        [self finishReceiving:nil generation:generation];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LANRead(_client, size, ^(NSData *sealed) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSData *file = sealed ? LANSeal(NO, sealed, parameters[@"key"], parameters[@"id"], challenge, nonce) : nil;
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf acknowledgeFile:file generation:generation]; });
        });
    });
}

- (void)acknowledgeFile:(NSData *)file generation:(NSUInteger)generation {
    if (_generation != generation) return;
    if (!file) { [self finishReceiving:nil generation:generation]; return; }
    const uint8_t complete = 1;
    __weak typeof(self) weakSelf = self;
    LANSend(_client, [NSData dataWithBytes:&complete length:1], YES, ^(__unused BOOL sent) {
        [weakSelf finishReceiving:file generation:generation];
    });
}

- (void)finishReceiving:(NSData *)data generation:(NSUInteger)generation {
    if (_generation != generation) return;
    void (^received)(NSData *, NSError *) = _received;
    [self stop];
    if (received) received(data, data ? nil : LANError(@"连接、配对或应用包认证失败，请确认同一局域网并重新扫码"));
}
@end
