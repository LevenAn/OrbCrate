#import "OSOrbPackage.h"
#import "OSAppManifest.h"
#include <stdint.h>
#include <zlib.h>

static const NSUInteger ORBLimit = 2 * 1024 * 1024;
static const NSUInteger ORBHTMLLimit = 512 * 1024;

static id ORBFail(NSError **error, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"OrbSpace.Package" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
    return nil;
}

static uint16_t Read16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | (uint16_t)p[1] << 8);
}

static uint32_t Read32(const uint8_t *p) {
    return (uint32_t)Read16(p) | (uint32_t)Read16(p + 2) << 16;
}

static void Put16(NSMutableData *data, uint16_t word) {
    uint8_t bytes[] = {(uint8_t)word, (uint8_t)(word >> 8)};
    [data appendBytes:bytes length:sizeof(bytes)];
}

static void Put32(NSMutableData *data, uint32_t word) {
    Put16(data, (uint16_t)word);
    Put16(data, (uint16_t)(word >> 16));
}

static uint32_t Checksum(NSData *data) {
    return (uint32_t)crc32(0, data.bytes, (uInt)data.length);
}

static NSData *DeflateIfSmaller(NSData *content) {
    if (content.length < 2) return nil;
    z_stream stream = {0};
    // ZIP uses a raw DEFLATE stream. Cap the buffer so compression must save space.
    if (deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) return nil;
    NSMutableData *compressed = [NSMutableData dataWithLength:content.length - 1];
    stream.next_in = (Bytef *)content.bytes;
    stream.avail_in = (uInt)content.length;
    stream.next_out = compressed.mutableBytes;
    stream.avail_out = (uInt)compressed.length;
    BOOL finished = deflate(&stream, Z_FINISH) == Z_STREAM_END;
    NSUInteger size = stream.total_out;
    deflateEnd(&stream);
    if (!finished) return nil;
    compressed.length = size;
    return compressed;
}

static void WriteZIP(NSMutableData *output, NSDictionary<NSString *, NSData *> *files) {
    NSMutableData *central = [NSMutableData data];
    for (NSString *file in [files.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSData *name = [file dataUsingEncoding:NSASCIIStringEncoding];
        NSData *content = files[file];
        NSData *compressed = DeflateIfSmaller(content);
        NSData *payload = compressed ?: content;
        uint16_t method = compressed ? 8 : 0;
        uint32_t offset = (uint32_t)output.length;
        uint32_t size = (uint32_t)content.length;
        uint32_t payloadSize = (uint32_t)payload.length;
        uint32_t crc = Checksum(content);
        Put32(output, 0x04034b50);
        Put16(output, 20); Put16(output, 0); Put16(output, method); Put16(output, 0); Put16(output, 33);
        Put32(output, crc); Put32(output, payloadSize); Put32(output, size);
        Put16(output, (uint16_t)name.length); Put16(output, 0);
        [output appendData:name];
        [output appendData:payload];
        Put32(central, 0x02014b50);
        Put16(central, 20); Put16(central, 20); Put16(central, 0); Put16(central, method);
        Put16(central, 0); Put16(central, 33);
        Put32(central, crc); Put32(central, payloadSize); Put32(central, size);
        Put16(central, (uint16_t)name.length);
        for (NSUInteger index = 0; index < 4; index++) Put16(central, 0);
        Put32(central, 0); Put32(central, offset);
        [central appendData:name];
    }
    uint32_t offset = (uint32_t)output.length;
    [output appendData:central];
    Put32(output, 0x06054b50); Put16(output, 0); Put16(output, 0);
    Put16(output, (uint16_t)files.count); Put16(output, (uint16_t)files.count);
    Put32(output, (uint32_t)central.length); Put32(output, offset); Put16(output, 0);
}

static NSData *Extract(const uint8_t *bytes, NSUInteger compressed, NSUInteger expanded, uint16_t method) {
    if (method == 0) return compressed == expanded ? [NSData dataWithBytes:bytes length:expanded] : nil;
    NSMutableData *data = [NSMutableData dataWithLength:expanded];
    z_stream stream = {0};
    stream.next_in = (Bytef *)bytes;
    stream.avail_in = (uInt)compressed;
    stream.next_out = data.mutableBytes;
    stream.avail_out = (uInt)expanded;
    if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) return nil;
    BOOL valid = inflate(&stream, Z_FINISH) == Z_STREAM_END && stream.total_in == compressed && stream.total_out == expanded;
    inflateEnd(&stream);
    return valid ? data : nil;
}

static NSDictionary *ReadZIP(NSData *archive) {
    if (![archive isKindOfClass:NSData.class] || archive.length < 22 || archive.length > ORBLimit) return nil;
    const uint8_t *bytes = archive.bytes;
    NSUInteger eocd = archive.length - 22;
    const uint8_t *end = bytes + eocd;
    uint16_t count = Read16(end + 10);
    NSUInteger directory = Read32(end + 16);
    if (Read32(end) != 0x06054b50 || Read32(end + 4) || Read16(end + 8) != count || count < 2 || count > 3 ||
        Read16(end + 20) || directory > eocd || Read32(end + 12) != eocd - directory) return nil;
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    NSUInteger cursor = directory;
    NSUInteger expandedTotal = 0;
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) {
        if (eocd - cursor < 46) return nil;
        const uint8_t *entry = bytes + cursor;
        uint16_t flags = Read16(entry + 8), method = Read16(entry + 10);
        uint32_t crc = Read32(entry + 16), compressed = Read32(entry + 20), expanded = Read32(entry + 24);
        uint16_t nameLength = Read16(entry + 28), extra = Read16(entry + 30), comment = Read16(entry + 32);
        NSUInteger local = Read32(entry + 42);
        NSUInteger variableSize = (NSUInteger)nameLength + extra + comment;
        if (Read32(entry) != 0x02014b50 || (flags & ~0x0800u) || (method != 0 && method != 8) ||
            Read16(entry + 34) || variableSize > eocd - cursor - 46 || local > directory || directory - local < 30) return nil;
        NSString *name = [[NSString alloc] initWithBytes:entry + 46 length:nameLength encoding:NSASCIIStringEncoding];
        NSDictionary *limits = @{@"manifest.json": @16384, @"view.html": @(ORBHTMLLimit), @"logic.js": @(ORBHTMLLimit)};
        if (!name || !limits[name] || files[name] || !expanded || expanded > [limits[name] unsignedIntegerValue]) return nil;
        expandedTotal += expanded;
        if (expandedTotal > ORBLimit) return nil;
        const uint8_t *header = bytes + local;
        NSUInteger headerSize = 30u + Read16(header + 26) + Read16(header + 28);
        if (Read32(header) != 0x04034b50 || Read16(header + 6) != flags || Read16(header + 8) != method ||
            Read32(header + 14) != crc || Read32(header + 18) != compressed || Read32(header + 22) != expanded ||
            Read16(header + 26) != nameLength || headerSize > directory - local || compressed > directory - local - headerSize ||
            memcmp(header + 30, entry + 46, nameLength)) return nil;
        NSRange range = NSMakeRange(local, headerSize + compressed);
        for (NSValue *previous in ranges) if (NSIntersectionRange(range, previous.rangeValue).length) return nil;
        [ranges addObject:[NSValue valueWithRange:range]];
        NSData *data = Extract(bytes + local + headerSize, compressed, expanded, method);
        if (!data || Checksum(data) != crc) return nil;
        files[name] = data;
        cursor += 46 + variableSize;
    }
    [ranges sortUsingComparator:^NSComparisonResult(NSValue *left, NSValue *right) {
        if (left.rangeValue.location < right.rangeValue.location) return NSOrderedAscending;
        return NSOrderedDescending;
    }];
    NSUInteger complete = 0;
    for (NSValue *item in ranges) {
        if (item.rangeValue.location != complete) return nil;
        complete = NSMaxRange(item.rangeValue);
    }
    return cursor == eocd && complete == directory && files[@"manifest.json"] && files[@"view.html"] ? files : nil;
}

static NSData *TrustedLogic(NSString *name) {
    if (![@[@"trip_planner.logic", @"currency_weather.logic", @"health_pulse.logic"] containsObject:name]) return nil;
    NSURL *url = [NSBundle.mainBundle URLForResource:name withExtension:@"js"];
    return url ? [NSData dataWithContentsOfURL:url] : nil;
}

static BOOL ValidCapabilities(NSArray *modules, NSString *logic, NSData *view) {
    NSSet *allowed = [NSSet setWithArray:@[@"storage", @"net", @"https", @"websocket", @"device", @"health",
        @"photos", @"camera", @"calendar", @"reminders", @"cards", @"mail", @"motion", @"bluetooth", @"alarm"]];
    if (![modules isKindOfClass:NSArray.class] || modules.count > allowed.count) return NO;
    NSMutableSet *seen = [NSMutableSet set];
    for (id module in modules) {
        if (![module isKindOfClass:NSString.class] || ![allowed containsObject:module] || [seen containsObject:module]) return NO;
        [seen addObject:module];
    }
    if (![seen containsObject:@"health"]) return YES;
    [seen removeObject:@"health"];
    [seen removeObject:@"storage"];
    NSURL *url = [NSBundle.mainBundle URLForResource:@"health_pulse" withExtension:@"html"];
    return [logic isEqualToString:@"health_pulse.logic"] && !seen.count && url && [view isEqualToData:[NSData dataWithContentsOfURL:url]];
}

@implementation OSOrbPackage
+ (NSUInteger)maximumArchiveBytes { return ORBLimit; }

+ (NSData *)dataForManifest:(OSAppManifest *)manifest error:(NSError **)error {
    NSData *view = [manifest.htmlContent dataUsingEncoding:NSUTF8StringEncoding];
    NSString *logic = manifest.logicResource;
    NSData *script = logic ? TrustedLogic(logic) : nil;
    if (!view.length || view.length > ORBHTMLLimit || manifest.icon.length > 128 ||
        (logic && (!script.length || script.length > ORBHTMLLimit)) ||
        !ValidCapabilities(manifest.permissions, logic, view)) {
        return ORBFail(error, @"此卡片的源码或声明权限无法打包。");
    }
    NSMutableDictionary *description = [@{@"specVersion": @"0.1", @"appVersion": @"1.0.0", @"dataVersion": @1,
        @"profile": logic ? @"bundled-logic" : @"legacy-html", @"title": manifest.title,
        @"icon": manifest.icon, @"permissions": manifest.permissions} mutableCopy];
    if (logic) description[@"logicResource"] = logic;
    NSData *json = [NSJSONSerialization dataWithJSONObject:description options:NSJSONWritingSortedKeys error:error];
    if (!json.length || json.length > 16384) return ORBFail(error, @"应用包清单过大或格式无效。");
    NSMutableDictionary *files = [@{@"manifest.json": json, @"view.html": view} mutableCopy];
    if (script) files[@"logic.js"] = script;
    NSMutableData *data = [NSMutableData data];
    WriteZIP(data, files);
    return data.length <= ORBLimit ? [data copy] : ORBFail(error, @"应用包超过 2 MiB。");
}

+ (OSAppManifest *)importedManifestFromData:(NSData *)data error:(NSError **)error {
    NSDictionary *files = ReadZIP(data);
    if (!files) return ORBFail(error, @"ZIP 文件结构错误、校验失败或超出大小限制。");
    id meta = [NSJSONSerialization JSONObjectWithData:files[@"manifest.json"] options:0 error:NULL];
    NSSet *keys = [NSSet setWithArray:@[@"specVersion", @"appVersion", @"dataVersion", @"profile", @"title", @"icon",
                                        @"permissions", @"logicResource"]];
    if (![meta isKindOfClass:NSDictionary.class] || ![[NSSet setWithArray:[meta allKeys]] isSubsetOfSet:keys] ||
        ![meta[@"specVersion"] isEqual:@"0.1"] || ![meta[@"appVersion"] isEqual:@"1.0.0"] || ![meta[@"dataVersion"] isEqual:@1] ||
        ![meta[@"title"] isKindOfClass:NSString.class] || ![meta[@"icon"] isKindOfClass:NSString.class] ||
        [meta[@"icon"] length] > 128) return ORBFail(error, @"应用包清单或版本不受支持。");
    NSData *script = files[@"logic.js"];
    NSString *logic = meta[@"logicResource"];
    if (script ? (![meta[@"profile"] isEqual:@"bundled-logic"] || !logic || ![script isEqualToData:TrustedLogic(logic)]) :
                 (logic || ![meta[@"profile"] isEqual:@"legacy-html"])) {
        return ORBFail(error, @"当前版本只运行经过核对的内置业务逻辑。");
    }
    NSString *view = [[NSString alloc] initWithData:files[@"view.html"] encoding:NSUTF8StringEncoding];
    if (!view.length || !ValidCapabilities(meta[@"permissions"], logic, files[@"view.html"])) {
        return ORBFail(error, @"应用包视图或能力声明无效。");
    }
    NSMutableDictionary *card = [@{@"appId": NSUUID.UUID.UUIDString, @"createdAt": @(NSDate.date.timeIntervalSince1970),
        @"title": meta[@"title"], @"icon": meta[@"icon"], @"permissions": meta[@"permissions"], @"htmlContent": view} mutableCopy];
    if (logic) card[@"logicResource"] = logic;
    OSAppManifest *result = [[OSAppManifest alloc] initWithDictionary:card];
    return result ?: ORBFail(error, @"应用包内容无效。");
}
@end
