# OrbCrate

OrbCrate（Xcode 工程名为 OrbSpace）是一个纯 Objective-C 的 iOS 16+ 微应用工作台。原生 UIKit 管理卡片、源码、权限和分享。三张内置卡片采用 JavaScriptCore 业务层与 WKWebView 视图层，已保存或新导入的单文件 HTML 也可以通过兼容入口运行。项目只使用 Apple 系统框架。

## 在 Xcode 中运行

1. 双击 `OrbSpace.xcodeproj`，选中共享 Scheme **OrbSpace**。
2. 选择已安装的 iOS 16 或更新版本的模拟器，按 `⌘R`。默认配置可体验工作台、旅行、天气和健康降级界面。
3. 使用真机时，在 **Signing & Capabilities** 选择自己的 Team，并将 `com.orbspace.mvp` 改为团队可用的 Bundle Identifier。安装并运行后即可使用原生触感反馈和其他系统交互。
4. 若只需检查编译，在与 `OrbSpace/` 同级的目录运行：

```sh
xcodebuild -project OrbSpace/OrbSpace.xcodeproj -scheme OrbSpace \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath work/OrbSpaceDerivedData CODE_SIGNING_ALLOWED=NO build
```

工程已经包含 App 入口、共享 Scheme 和资源配置。如果要在现有 Xcode 工程中重建目标，可创建一个 iOS Application Target，选择 Objective-C 并启用 ARC，最低版本设置为 16.0。将 `App/`、`Core/` 和 `Home/` 下的所有 `.m` 加入 **Compile Sources**，将各对应目录及其模块子目录加入 **Header Search Paths**。用 `Config/Info.plist` 作为目标的 Info.plist，并关闭 **Generate Info.plist File**。使用该 plist 的 Scene 配置，由 `OSSceneDelegate` 安装工作台，移除模板中的主 storyboard 配置以及重复的入口。将 `OSInjectedSDK.js`、`OSInjectedViewSDK.js`、三份 HTML 和三份 `.logic.js` 作为独立文件加入 **Copy Bundle Resources**，放到 App bundle 根目录。链接 Xcode 工程 Frameworks 组所列的系统框架，包括 UIKit、WebKit、JavaScriptCore、PhotosUI、AVFoundation、EventKit、MessageUI、CoreMotion 和 CoreBluetooth。

## 从工作台打开卡片

| 卡片 | 操作 |
| --- | --- |
| 旅行心愿单 | 输入目的地并添加，选择一个选项投票，再关闭并重新打开，验证本地状态。 |
| 汇率与天气 | 选择目的地，查看天气和参考汇率，也可用人民币金额换算。联网读取当前天气和最新发布的参考汇率，两项失败状态独立显示。 |
| 每日状态 | 从右上角胶囊菜单进入「权限」，打开「健康数据」，再点「读取 Apple 健康」。页面可显示未启用、无数据和部分数据状态。 |

公共接口见 [Open-Meteo Forecast API](https://open-meteo.com/en/docs) 与 [Frankfurter Exchange Rate API](https://frankfurter.dev/)。天气示例使用 Open-Meteo 的非商用端点。

- **导入**。点工作台右上角 `+` →「导入 .orb 或 HTML」。HTML 继续走原有的源码编辑和保存流程，`.orb` 校验后经确认导入为新卡。
- **Remix**。从卡片胶囊菜单选择 **Remix**，编辑名称与 HTML，保存为有独立 `appId`、权限开关和存储空间的副本。内置卡片的 Remix 继续引用同一份随 App 发布的业务脚本。
- **分享**。胶囊菜单的「分享 HTML」通过系统分享面板导出源码。双运行时卡片导出时会内联业务脚本与兼容适配器。重新导入后通过旧 WebView Bridge 运行，并按导入流程授权。卡片状态与权限配置留在本机。
- **底部 AI 输入框**。在工作台左上角打开「AI 设置」，选择 OpenAI、Claude 或 DeepSeek，填写该服务商的 API Key 和模型 ID，点「保存」。回到工作台提交需求，在源码编辑器检查生成的单文件 HTML，保存后即可运行和导出 `.orb`。未配置密钥时仍可打开本地草稿。

导入和生成的卡片默认声明本地存储。在编辑器的盾牌菜单中可声明其他卡片能力，再从运行页面的胶囊菜单逐项授权。本地存储和固定白名单的公共 API 保留原有默认权限。可配置 HTTPS、WebSocket、照片、相机、日历、提醒事项、卡片、邮件、陀螺仪、蓝牙、定时通知和系统交互需要用户主动开启。健康能力来自内置健康卡片及其 Remix，健康卡片的编辑器不提供额外的能力声明。分享后重新导入的 HTML 使用导入权限规则。

## 使用自己的 AI API Key

- 三家服务商的密钥和模型 ID 独立保存。保存某家配置时，该服务商会成为当前选择。已保存的密钥显示为状态，留空保留，可在同一页单独删除。
- 密钥存于本机 Keychain。生成时，宿主直连所选服务商的官方 HTTPS API，发送需求和认证所需的密钥。卡片 JavaScript、Bridge 和导出的 `.orb` 无法访问密钥。请求使用用户自己的 API 账户额度。
- 当前生成产物走单文件 HTML 兼容入口，默认只声明本地存储。宿主仍可通过 `OSWorkspaceViewController.generateCard` 注入自己的生成器，供现有集成使用。

## 在真机启用 HealthKit

1. 完成真机签名配置后，打开 **Signing & Capabilities**，点 **+ Capability** 并添加 **HealthKit**。确认团队的 App ID 和签名配置支持该能力。
2. 在 **Build Settings** 中确认 **Code Signing Entitlements** 指向 `Config/OrbSpace.entitlements`，或指向包含 `com.apple.developer.healthkit = YES` 的目标 entitlement 文件。若 Xcode 自动生成了一份 entitlement 文件，请以实际签名配置为准。
3. 在同一构建配置中将用户定义设置 `ORBSPACE_HEALTHKIT_ENABLED` 改为 `YES`，重新在真机运行。内置卡片需要先开启 OrbSpace 的卡片级权限，再按系统提示允许读取步数和心率。
4. 默认值为 `NO`，便于无 HealthKit 签名的构建和运行。iOS 对读权限采用隐私保护，未授权与当天无可见样本都可能呈现为空。步数和心率使用设备当前日历的当天范围，返回步数合计、心率平均值和数据状态。

## 双运行时

```text
WKWebView UI → OrbView.dispatch(event, payload)
    → OSLogicRuntime → JSContext 中的 OrbLogic.handleEvent(event, payload)
    → OrbBridge.invoke(module, action, params) → OSBridgeHub → 原生插件
    ← JSON 状态 ← JSContext Promise 聚合插件结果
```

- `OSLogicRuntime` 为每次打开的卡片持有独立的 `JSContext` 与 `JSVirtualMachine`。脚本的初始化、事件执行、异步结果和销毁统一由后台串行 GCD 队列处理。事件按顺序完成，队列空闲时由系统调度，卡片关闭时释放上下文。iOS 对挂起的应用仍适用常规调度限制。
- 视图使用 `OrbView.dispatch` 发送事件并渲染 JSON 状态。旅行卡用同一份存储键读写原有投票数据。天气卡在一次 UI 事件内顺序请求天气和汇率，再返回一次状态，金额输入合并后发送。健康卡在点击读取后调用原生插件。
- 业务层用 Objective-C block 直接绑定到 `JSContext`，在同一宿主进程内桥接插件。插件在主线程分发，可将 I/O 派发至自己的队列。原生 Hub 统一处理权限、超时和限流。业务脚本可在一次事件中聚合多个插件调用，因此中间结果无需在两个运行环境之间来回传输。
- 双运行时使用 App bundle 中的白名单逻辑脚本。导入带双运行时逻辑的 `.orb` 时校验包内脚本和本地白名单资源字节一致。单文件 HTML、AI 草稿和旧卡片继续通过 WebKit 运行，保留原有 `window.OrbBridge`。

仓库参考：[滴滴 Dimina iOS 逻辑引擎](https://github.com/didi/dimina/blob/main/iOS/dimina/DiminaKit/Service/DMPEngine.swift)。Dimina 用常驻线程和 RunLoop 执行逻辑并调度计时器。OrbSpace 当前的逻辑由事件和插件回调驱动，因此用串行 GCD 队列维持执行顺序。

## Bridge 与插件

原生插件通过 Promise SDK 使用。双运行时卡片从 `.logic.js` 调用 `OrbBridge`，单文件卡片从页面调用 `window.OrbBridge`。值使用 JSON 类型，原生错误会拒绝 Promise。

```js
const votes = await OrbBridge.storage.get('votes') ?? [];
await OrbBridge.storage.set('votes', votes);
await OrbBridge.storage.append('votes', {destination: '京都'});
await OrbBridge.storage.delete('draft');
```

| 模块 | Promise 方法 | 约定 |
| --- | --- | --- |
| `storage` | `get(key)`、`set(key, value)`、`append(key, value)`、`delete(key)`；另有 `invoke("storage", "keys", {})` | 缺失键返回 `null`，`append` 创建或追加数组，文档按 `appId` 隔离并原子写入。 |
| `net` | `fetch(url)` | 读取固定白名单的公共 HTTPS JSON，内置卡片按顺序请求天气与汇率。 |
| `device` | `haptic()`、`notify(title, body, seconds)`、`share(text)` | 提醒需系统授权和用户确认，分享打开原生面板。 |
| `health` | `getSummary()` | 返回 `status`，可用时返回 `steps` 和 `averageBPM`，单项可能是 `null`。 |

扩展插件时，在 `Core/Plugins` 新建实现 `OSBridgePluginProtocol` 的类并加入 App Target。为 `moduleName` 提供唯一且稳定的模块名，在 `handleAction:params:context:completion:` 中校验 action 和参数，从 `context` 获取卡片及可选的 UIKit presenter。处理结束时通过 completion 返回 JSON 兼容值或错误消息。每次调用只需完成一次，耗时工作可异步执行。Hub 在主线程分发并回传结果。普通调用最长等待 45 秒，交互型调用最长等待 120 秒。双运行时单次业务事件最多等待 125 秒。持有请求、界面或设备连接的插件可实现 `cancelPendingOperations`，供撤权、离开卡片或 App 进入后台时清理资源。

在 App 启动阶段注册类，例如在 `OSAppDelegate` 导入新插件和 `OSBridgeHub.h`，调用 `[OSBridgeHub registerPluginClass:OSCalendarPlugin.class]`。新卡片的 `OSAppManifest.permissions` 声明相同模块名后，用户可从原生权限菜单开启。JS 可直接调用 `OrbBridge.invoke('calendar', 'listEvents', {})`。快捷方法可按需加到 SDK 中。原生容器无需为新模块增加分发分支。

## 新增原生能力调用约定

通过 `await OrbBridge.invoke(module, action, params)` 调用。双运行时卡片在业务脚本中调用。兼容单文件卡片从页面调用同一 API。

| 模块 / 动作 | 参数与返回 |
| --- | --- |
| `photos.pick`、`camera.capture` | 传 `{}`。用户从系统相册选一张图或使用相机拍照，返回 `{dataURI,width,height,mimeType}`。JPEG 最大边 960 像素，压缩后最多 280 KB。 |
| `calendar.create` | `{title,start,end,notes?}`。时间用 Unix 毫秒。确认后写入系统默认日历，返回 `{saved,id}`。iOS 17+ 使用写入权限。 |
| `reminders.create` | `{title,due?,notes?}`。到期时间用 Unix 毫秒。确认后写入系统默认提醒事项清单，返回 `{saved,id}`。 |
| `cards.getCurrent`、`cards.share` | 传 `{}`。读取当前卡片的 ID、标题、图标与创建时间，或打开当前卡片的 HTML 分享面板。分享返回 `{status:"presented"}`。 |
| `mail.canSend`、`mail.compose` | 前者返回布尔值。后者接受 `{to?,subject?,body?}`，其中 `to` 是地址数组，正文是纯文本。用户在系统界面发送、保存或取消，返回 `{status}`，值为 `sent`、`saved` 或 `cancelled`。 |
| `motion.gyro` | `{durationMs?,intervalMs?}` 默认为 750/50 毫秒。返回 `{samples,unit:"rad/s"}`。样本包含单调时钟毫秒和 x/y/z 三轴角速度。 |
| `bluetooth.scan`、`bluetooth.read` | 扫描传 `{serviceUUID,durationMs?}`，默认 3 秒，返回 `{devices}`。读取传 `{deviceId,serviceUUID,characteristicUUID}`，支持同卡片过去 120 秒扫描到且服务匹配的设备，读取后断开，返回 `{valueBase64}`。 |
| `https.request` | `{url,method?,body?,responseType?}`。方法默认为 GET。也接受 HEAD、POST、PUT、PATCH 和 DELETE。可选请求体是 JSON 对象或数组。响应支持 JSON 或文本，返回 `{statusCode,data,headers}`。 |
| `websocket.connect/send/receive/close/status` | 连接传 `{url}`。发送传 `{text}` 或 `{base64}`。接收传 `{timeout?}`，超时单位为秒，返回带 `type` 的文本或 base64 消息。每卡一个连接，单条消息最大 32 KB，支持当前前台卡片使用。 |
| `alarm.schedule/list/cancel` | 设置传 `{title,body?,timestampMs}`，经用户确认后返回 `{id}`。列表返回 `{alarms}`。取消传 `{id}`，只操作当前卡片的定时通知。此能力使用 iOS 16+ 的 UserNotifications，提醒表现由系统通知设置决定。 |

照片可直接渲染到标准 `<img>`。Bridge 的单次入参上限为 128 KB，若要把照片作为参数再提交给其他插件，可在页面缩小图片后发给插件。

在 `Config/Info.plist` 的 `OrbSpaceHTTPSOrigins` 和 `OrbSpaceWebSocketOrigins` 数组分别登记自己管理的精确 `https://` 和 `wss://` 来源。两份名单初始为空。服务域名、协议和默认 443 端口需要匹配。使用专用的卡片 API 域名，避免将宿主后台或管理接口加入白名单。完成配置并重新构建后，在编辑器声明并启用卡片对应能力。

## 卡片标签与组件

卡片以 HTML Living Standard 为基础，可直接使用语义化标签、CSS 和系统 Web API。业务逻辑通过 OrbView 或 OrbBridge 调用宿主。需要统一的卡片控件时，可按需使用标准 Custom Elements，例如 `<orb-photo-picker>` 搭配语义化的原生按钮。组件通过 Bridge 请求能力，授权仍由宿主执行。这样浏览器预览、无障碍语义和单文件导入继续使用同一套 Web 标准。 [HTML Custom Elements 规范](https://html.spec.whatwg.org/multipage/custom-elements.html)

## 在两台 iPhone 之间分享 .orb

在发送端打开一张卡片，从右上角菜单点「分享 .orb 应用包」。接收端打开工作台的 `+` →「接收应用包」，或直接从系统打开收到的文件。

| 方式 | 操作 |
| --- | --- |
| 局域网扫码 | 两台手机连接同一个允许设备互访的 Wi‑Fi。发送端选「局域网扫码」，接收端选扫码并扫描发送端二维码。 |
| Bonjour | 发送端选「Bonjour 附近发现」。接收端先搜索、选择发现的会话，再扫发送端的码完成配对。Bonjour 负责发现。扫码固定发送方的私有 IPv4 地址和分享会话，随后复用局域网文件传输。 |
| 蓝牙直传 | 双方开启蓝牙。发送端选「蓝牙直传」，接收端扫码。配对码绑定短时会话，文件通过 BLE 分块传输。 |
| AirDrop / 文件 | 发送端选「AirDrop、存储到文件或其他方式」。对方打开收到的 `.orb`，或从工作台用系统文件选择器导入。AirDrop 菜单项由系统按设备状态提供。 |

文件通过验证后，接收者会看到卡片标题和声明的能力。确认导入后，工作台新增一张有独立存储 ID 的卡片。应用包只包含卡片描述、视图和允许的逻辑资源。原设备的报名记录、HealthKit 读数、权限授予状态和应用 ID 留在原设备。接收端的卡片权限从空状态开始。旅行卡需开启「本地存储」后关闭并重新打开，才能录入自己的记录。

`.orb` 使用 ZIP 封装。导出对每个条目尝试标准 Deflate（方法 8），压缩后更小时使用 Deflate，其余使用 Store（方法 0）。导入支持这两种 ZIP 方法。当前编码器支持现有单文件 HTML 卡和受信的内置逻辑卡。导入会检查文件大小、ZIP 结构、CRC、清单和脚本来源。局域网使用 Network.framework TCP、二维码密钥挑战应答、AES 加密和 HMAC-SHA256 认证，接收端还会核对文件的 SHA-256。BLE 同样使用配对密钥、认证加密与分块完整性检查。此版接收动作创建新卡，应用版本更新、数据同步、跨设备迁移与 AI 应用生成工具链属于独立功能。

分享页面关闭后结束传输。首次使用时，请按系统提示允许局域网、蓝牙或相机。访客 Wi‑Fi 若隔离设备，可改用蓝牙或 AirDrop。可直接在两台设备上用「旅行心愿单」验收：发送端先保存一条投票，接收端导入并开启自己的本地存储，打开时应只显示模板的初始数据。

## 本地数据与运行约束

- 已保存卡片和插件文档分别保存在 Application Support 下的 `OrbLibrary` 和 `OrbDocuments`。单个 HTML 和单卡存储文档各限 512 KB，单个 Bridge 请求限 128 KB。
- 每张卡片从宿主自定义 URL 加载，使用非持久 WebKit 数据存储。宿主通过 CSP、WebKit 内容规则、导航策略和主框架 URL 校验限制加载和 Bridge 访问。可用内联脚本、内联样式和 data URI 图片，公共网络数据应通过 `OrbBridge.net` 获取。导入时应先检查源码。
- 公共 API 插件接受两个固定 HTTPS GET 路径。受控 HTTPS 和 WSS 由宿主配置来源白名单。连接使用临时会话，禁用持久 Cookie 和凭据，并拒绝重定向。
- 撤回卡片权限会阻止后续调用和挂起调用的结果交付。已启动的系统操作仍受各系统授权和交互流程控制。
- 卡片源码导入使用系统文件选择器。照片与拍照通过原生插件读取用户选定的图片。网络传输仍受 ATS 约束。

## 验证记录

使用 Xcode 16.2 对通用模拟器目标和通用 iOS 设备目标完成无签名构建。在 macOS 的真实 JavaScriptCore 上验证后台队列中的事件顺序、异步原生 Promise 回调、错误传播和关闭清理，并用模拟原生插件运行 App 实际打包的三份业务脚本。使用 Node 的双环境模拟桥接验证投票保存和旧数据恢复、天气与汇率结果处理，以及健康数据与空状态。新增桥接模块已纳入 iOS 构建，HTTPS 和 WSS 地址校验通过本地 Foundation 检查。当前构建环境无法连接 CoreSimulator。新权限提示、相机、蓝牙、传感器、系统邮件、通知和在线服务仍需在设备上联调。

应用包分享验证覆盖单文件和三张内置卡的打包、导入及新实例 ID，另检查损坏 ZIP、越界路径、嵌入授权字段和伪造业务脚本。同一台 Mac 上已用两个真实 Network.framework 连接完成私有 IPv4 直连传包，并完成 Bonjour 注册、搜索、配对和传包。蓝牙的认证加密、2 MiB 文件及篡改检测已做本地测试。相机扫码界面、iOS 局域网授权、两台 iPhone 的 BLE 连接和 AirDrop 交接仍需真机验收。
