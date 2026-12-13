#import "OSBluetoothPlugin.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <math.h>

static const NSUInteger OSBluetoothDeviceLimit = 32;
static const NSUInteger OSBluetoothValueLimit = 32 * 1024;
static const NSTimeInterval OSBluetoothScanLifetime = 120;

static CBUUID *OSBluetoothUUID(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *text = value;
    if (text.length == 36 && [[NSUUID alloc] initWithUUIDString:text]) return [CBUUID UUIDWithString:text];
    if (text.length != 4 && text.length != 8) return nil;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
    return [text rangeOfCharacterFromSet:invalid].location == NSNotFound ? [CBUUID UUIDWithString:text] : nil;
}

typedef NS_ENUM(NSUInteger, OSBluetoothAction) {
    OSBluetoothActionScan,
    OSBluetoothActionRead
};

@interface OSBluetoothRequest : NSObject
@property (nonatomic) OSBluetoothAction action;
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic, strong) CBUUID *serviceUUID;
@property (nonatomic, strong) CBUUID *characteristicUUID;
@property (nonatomic, strong) NSUUID *deviceID;
@property (nonatomic, copy) OSBridgeCompletion completion;
@property (nonatomic, strong) NSMutableDictionary<NSUUID *, NSDictionary *> *devices;
@property (nonatomic) BOOL started;
@end

@implementation OSBluetoothRequest
@end

@interface OSBluetoothPlugin () <CBCentralManagerDelegate, CBPeripheralDelegate>
@end

@implementation OSBluetoothPlugin {
    CBCentralManager *_central;
    CBPeripheral *_peripheral;
    OSBluetoothRequest *_request;
    CBUUID *_scannedService;
    NSSet<NSUUID *> *_scannedDevices;
    NSTimeInterval _scanExpiresAt;
}

- (NSString *)moduleName { return @"bluetooth"; }

- (void)handleAction:(NSString *)action params:(NSDictionary *)params
             context:(OSBridgeContext *)context completion:(OSBridgeCompletion)completion {
    BOOL scan = [action isEqualToString:@"scan"];
    if (!scan && ![action isEqualToString:@"read"]) {
        completion(nil, @"未知蓝牙操作");
        return;
    }
    if (_request) {
        completion(nil, @"卡片已有蓝牙操作正在执行");
        return;
    }
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !context.presenter.viewIfLoaded.window) {
        completion(nil, @"请在前台打开卡片后使用蓝牙");
        return;
    }
    CBManagerAuthorization authorization = CBManager.authorization;
    if (authorization == CBManagerAuthorizationDenied || authorization == CBManagerAuthorizationRestricted) {
        completion(nil, @"系统蓝牙权限未开启");
        return;
    }
    CBUUID *service = OSBluetoothUUID(params[@"serviceUUID"]);
    if (!service) {
        completion(nil, @"请提供有效的 BLE 服务 UUID");
        return;
    }
    OSBluetoothRequest *request = [OSBluetoothRequest new];
    request.serviceUUID = service;
    request.completion = completion;
    if (scan) {
        NSNumber *duration = params[@"durationMs"];
        if (duration && (![duration isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)duration) == CFBooleanGetTypeID() ||
            !isfinite(duration.doubleValue) || duration.doubleValue < 1000 || duration.doubleValue > 10000)) {
            completion(nil, @"蓝牙扫描时长须为 1000–10000 毫秒");
            return;
        }
        request.action = OSBluetoothActionScan;
        request.duration = duration ? duration.doubleValue / 1000 : 3;
        request.devices = [NSMutableDictionary dictionary];
        [self clearScan];
    } else {
        NSString *device = params[@"deviceId"];
        NSUUID *identifier = [device isKindOfClass:NSString.class] ? [[NSUUID alloc] initWithUUIDString:device] : nil;
        CBUUID *characteristic = OSBluetoothUUID(params[@"characteristicUUID"]);
        if (!identifier || !characteristic) {
            completion(nil, @"请提供扫描设备的 ID 和有效的特征值 UUID");
            return;
        }
        if (![_scannedService isEqual:service] || ![_scannedDevices containsObject:identifier] ||
            NSProcessInfo.processInfo.systemUptime >= _scanExpiresAt) {
            completion(nil, @"请先重新扫描该 BLE 服务和设备");
            return;
        }
        request.action = OSBluetoothActionRead;
        request.deviceID = identifier;
        request.characteristicUUID = characteristic;
    }
    _request = request;
    _central = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()
                                                options:@{CBCentralManagerOptionShowPowerAlertKey: @NO}];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        if (owner && owner->_request == request && !request.started) {
            [owner finish:nil error:@"蓝牙初始化超时"];
        }
    });
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    OSBluetoothRequest *request = _request;
    if (central != _central || !request) return;
    switch (central.state) {
        case CBManagerStateUnknown:
        case CBManagerStateResetting:
            if (request.started) [self finish:nil error:@"蓝牙连接已重置"];
            return;
        case CBManagerStateUnsupported:
            [self finish:nil error:@"此设备不支持低功耗蓝牙"];
            return;
        case CBManagerStateUnauthorized:
            [self finish:nil error:@"系统蓝牙权限未开启"];
            return;
        case CBManagerStatePoweredOff:
            [self finish:nil error:@"请在系统设置中开启蓝牙"];
            return;
        case CBManagerStatePoweredOn:
            break;
    }
    if (request.started) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        [self finish:nil error:@"卡片已离开前台"];
        return;
    }
    request.started = YES;
    if (request.action == OSBluetoothActionScan) {
        [central scanForPeripheralsWithServices:@[request.serviceUUID] options:nil];
    } else {
        _peripheral = [central retrievePeripheralsWithIdentifiers:@[request.deviceID]].firstObject;
        if (!_peripheral) {
            [self finish:nil error:@"未找到该 BLE 设备，请重新扫描"];
            return;
        }
        _peripheral.delegate = self;
        [central connectPeripheral:_peripheral options:nil];
    }

    NSTimeInterval duration = request.action == OSBluetoothActionScan ? request.duration : 12;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(duration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        if (!owner || owner->_request != request) return;
        if (request.action == OSBluetoothActionScan) [owner finishScan];
        else [owner finish:nil error:@"读取 BLE 特征值超时"];
    });
}

- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)peripheral
     advertisementData:(NSDictionary<NSString *, id> *)advertisementData RSSI:(NSNumber *)RSSI {
    OSBluetoothRequest *request = _request;
    if (central != _central || !request.started || request.action != OSBluetoothActionScan ||
        UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    NSString *name = advertisementData[CBAdvertisementDataLocalNameKey] ?: peripheral.name ?: @"";
    if (name.length > 80) {
        NSUInteger end = [name rangeOfComposedCharacterSequenceAtIndex:79].location;
        name = [name substringToIndex:end];
    }
    NSUUID *identifier = peripheral.identifier;
    request.devices[identifier] = @{@"deviceId": identifier.UUIDString, @"name": name, @"rssi": RSSI};
    if (request.devices.count >= OSBluetoothDeviceLimit) [self finishScan];
}

- (void)finishScan {
    OSBluetoothRequest *request = _request;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        [self finish:nil error:@"卡片已离开前台"];
        return;
    }
    NSArray<NSDictionary *> *devices = [request.devices.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *first, NSDictionary *second) {
        NSComparisonResult signal = [second[@"rssi"] compare:first[@"rssi"]];
        return signal == NSOrderedSame ? [first[@"deviceId"] compare:second[@"deviceId"]] : signal;
    }];
    _scannedService = request.serviceUUID;
    _scannedDevices = [NSSet setWithArray:request.devices.allKeys];
    _scanExpiresAt = NSProcessInfo.processInfo.systemUptime + OSBluetoothScanLifetime;
    [self finish:@{@"devices": devices} error:nil];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if (central == _central && peripheral == _peripheral && _request) {
        [peripheral discoverServices:@[_request.serviceUUID]];
    }
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (central == _central && peripheral == _peripheral) [self finish:nil error:@"无法连接 BLE 设备"];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (central == _central && peripheral == _peripheral) [self finish:nil error:@"BLE 设备已断开连接"];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (peripheral != _peripheral || !_request) return;
    if (!error) {
        for (CBService *service in peripheral.services) {
            if ([service.UUID isEqual:_request.serviceUUID]) {
                [peripheral discoverCharacteristics:@[_request.characteristicUUID] forService:service];
                return;
            }
        }
    }
    [self finish:nil error:@"BLE 设备未提供该服务"];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (peripheral != _peripheral || !_request || ![service.UUID isEqual:_request.serviceUUID]) return;
    if (!error) {
        for (CBCharacteristic *characteristic in service.characteristics) {
            if ([characteristic.UUID isEqual:_request.characteristicUUID] &&
                (characteristic.properties & CBCharacteristicPropertyRead)) {
                [peripheral readValueForCharacteristic:characteristic];
                return;
            }
        }
    }
    [self finish:nil error:@"BLE 特征值不存在或不可读取"];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral != _peripheral || !_request || ![characteristic.UUID isEqual:_request.characteristicUUID] ||
        ![characteristic.service.UUID isEqual:_request.serviceUUID]) return;
    NSData *value = characteristic.value;
    if (error || !value || value.length > OSBluetoothValueLimit ||
        UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        [self finish:nil error:@"无法读取 BLE 特征值"];
        return;
    }
    [self finish:@{@"valueBase64": [value base64EncodedStringWithOptions:0]} error:nil];
}

- (void)clearScan {
    _scannedDevices = nil;
    _scannedService = nil;
    _scanExpiresAt = 0;
}

- (void)finish:(id)result error:(NSString *)error {
    OSBridgeCompletion completion = _request.completion;
    _request.completion = nil;
    _request.devices = nil;
    _request = nil;
    [self stopCentral];
    if (completion) completion(result, error);
}

- (void)stopCentral {
    _central.delegate = nil;
    _peripheral.delegate = nil;
    if (_central.isScanning) [_central stopScan];
    if (_peripheral) [_central cancelPeripheralConnection:_peripheral];
    _peripheral = nil;
    _central = nil;
}

- (void)cancelPendingOperations {
    [self clearScan];
    [self finish:nil error:@"蓝牙操作已取消"];
}

- (void)dealloc {
    [self stopCentral];
}
@end
