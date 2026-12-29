# OpenHOYI iPad 版全功能架构设计文档

> **文档状态**：已过独立构建者评审，待最终批准（批准后进入实施计划，建仓时同步落入新私有仓 `docs/design/ipad-architecture-design.md`）  
> **参考上游基线**：`../openhoyi`（`develop` 分支，只读参考，**严禁向 `boolean93/openhoyi` 提交或推送**）  
> **目标仓库**：独立新建个人私有仓库（建议本地路径 `<repo-root>`，远端为个人 GitHub Private Repo）

---

## 1. 意图与背景（Intent & Why）

在咖啡机旁使用一台 iPad 作为常亮桌面中控屏，完整替代现有 OpenHOYI Android 客户端的日常与进阶能力：连接 HOYI 咖啡机与蓝牙电子秤、执行高精度曲线与多段手冲萃取、管理豆仓与今日豆单、复盘与双杯对比、海报/CSV 分享导出、Supvan BLE 标签打印与 AirPrint 小票导出、使用 HOYI.AI 顾问、并与 BeanShelf 局域网同步及开放 Open MCP 接口。

核心定位：
- **个人自用、个人 iPad 自签安装**：不走 App Store 审核与分发，不引入任何第三方遥测埋点，一切设计以**咖啡机旁稳定好用、安全门禁零缩水、7 天自签续签数据零丢失、长期易维护**为第一原则。
- **独立私有演进、无痛追踪上游**：上游 `boolean93/openhoyi` 更新频繁，iPad 版作为独立纯 Swift 仓库存在，借助自动化只读同步脚本吸收上游协议向量、原厂曲线、音频与双语文案，彻底规避跨仓合并冲突。

---

## 2. 目标、非目标与反目标

### 2.1 目标（Goals）
1. **硬件安全与协议 100% 保真**：逐字节复现 HOYI 咖啡机协议（固件 `1.1.3`–`1.1.6`）、12 类实时蓝牙秤适配器（含只读软件去皮）、所有出队前安全门禁、未知结果持久化屏障、下行失联自愈及多段热力学前馈（`ThermalCommandGovernor`）。
2. **全功能对齐（适配 iPadOS 系统能力）**：完整覆盖首页冲煮、实时萃取与灵动岛、曲线库/编辑/序列/导入分享、历史/复盘/双杯对比、`ShotShare`/`CurveShare` 彩色海报工作台与原始采样 CSV 导出、豆仓/备豆/今日豆单、外设工作台（DeviceHub）、Supvan T50 Pro BLE 标签打印、矢量 AirPrint/PDF/PNG 小票导出、HOYI.AI 对话与单杯点评、BeanShelf 局域网同步、Open MCP 服务端、本地及沙盒外全量备份恢复、诊断日志打包、外观三轴/壁纸/独立三档字号、萃取完成语音反馈与全量双语文案。
3. **iPad 优先的原生交互体验**：围绕 iPad 横屏常亮桌面中控设计（侧边 Rail、双栏工作区、60fps `Canvas` 实时曲线与拖拽对比、自动防熄屏），同时完整兼容 iPad 分屏/Slide Over/Stage Manager 窄窗与竖屏。
4. **与 Android 端备份格式双向兼容**：直接支持导入/导出 Android `openhoyi-app-backup`（`schemaVersion = 1`）标准 ZIP 归档及 `bean_inventory_v1.bin` 二进制账本，方便跨设备迁移。
5. **无硬件可测与黄金向量对拍**：完整移植上游协议黄金字节向量与核心会话状态机测试场景为 Swift 测试套件，并内置物理隔离的 Mock 模拟器支撑 UI 与交互验证。

### 2.2 非目标（Non-Goals）
- **严禁向 `boolean93/openhoyi` 提交或推送**，也不原地改造原仓库目录或 Gradle。
- **不接入腾讯云 RUM / TDEM 或任何第三方统计/崩溃上报 SDK**（原仓 `docs/analytics-rum.md` 相关代码全部排除）。
- **不做经典蓝牙 RFCOMM / SPP、通用 BLE ESC/POS 或局域网 TCP 9100 热敏小票直连**（小票打印锁定为 AirPrint 矢量 PDF + 2× 高分 PNG 导出；Supvan 标签机仅保留首选 BLE GATT 通道）。
- **不做旧版 Android UniApp 魔改包（`LegacyHistory` / `LegacyCurve`）文件导入器与 3 个旧版只读页面**（仅在存储和备份 ZIP 层无损保留透传原文件，确保跨端备份不丢数据）。
- **不做应用内自更新（APK 下载/验签/安装）**，不做 App Store 审核包装或商业化计费。
- **首期不移植 Unicorn STM32F103 固件虚拟机**（`libunicorn.so` / `FirmwareVmActivity`）；无硬件验证使用确定性 Swift `MockDeviceRuntime` + `MockExtractionScenario`。
- **不创建 App Extension Target（Share Extension / Widget / Live Activity）**：避免消耗免费 Apple ID 同时 3 个 App ID 的上限，也不依赖免费自签不支持的 Associated Domains、Push Notifications 或 iCloud CloudKit。

### 2.3 反目标 / 不可突破的安全与体验红线（Anti-Goals）
1. **安全门禁绝不降级**：
   - 严禁把 BLE GATT 写入回调成功等同于咖啡机/电子秤物理执行成功；必须等待回读或新鲜近零确认。
   - 严禁对任何已发出但结果未知的写操作自动重发（除 `ExtractionController` 明确规定的停机 3 次补发外）。
   - 严禁绕过队列出队前的 `beforeDispatch` 复核、固件白名单（`1.1.3`–`1.1.6`）或 `OutboundWritePolicy` 最终字节重建校验。
   - 严禁发送原仓禁发命令组（OTA、改密、拉杆校准、`0x17` 恢复出厂/忽略告警、曲线回读、`0x21` 鼓励灯）。
2. **AI 与 MCP 绝不越权控机**：App 内 AI 对话严格零直写、零控机（4 类提案仅落原生编辑草稿）；Open MCP 永不暴露加热、启停萃取、急停或修改机器设置（仅保留原仓已门控的 `disconnect_device` 与 `sleep_coffee_machine`）。
3. **7 天免费自签绝不因忘续签/换号而丢数据**：同一 Bundle ID 与账号覆盖安装完整保留沙盒与 Keychain；且自动备份落盘在沙盒外用户选定目录（支持「我的 iPad」或 iCloud Drive 文件夹），卸载或换签重装可一键无损恢复。
4. **界面可读性与零抖动底线**：曲线/实时指标/告警/急停语义色严禁随品牌色板变色；壁纸模式下读数、图表、输入与告警保留实底保护；独立三档字号切换绝不截断文字或使操作按钮不可达（触控目标 `>= 48×48pt`）；预热状态在导航壳层保持 `0pt` 几何不变式。

---

## 3. 硬约束与个人自签运行边界

| 维度 | 约束与落地规则 |
|---|---|
| **最低系统与语言** | **iPadOS 17.0+**，Swift 6 严格并发模式（`async/await` + `actor`），SwiftUI + `@Observable`（Observation 框架），零臃肿第三方 UI 框架。 |
| **构建与签名隔离** | 签名参数（`DEVELOPMENT_TEAM`、`PRODUCT_BUNDLE_IDENTIFIER`）抽离至被 `.gitignore` 忽略的 `Config/LocalSigning.xcconfig`（仓库内仅存 `LocalSigning.xcconfig.example`），防止个人 Apple ID 信息入库。 |
| **单 Target 与 App ID 配额** | 个人免费 Apple ID 同时最多激活 3 个 App ID。主应用采用**单 Target 架构**（只占 1 个 App ID）。Mock 模式通过 App 内**物理隔离沙盒模式**提供（独立目录 `Application Support/mock-sandbox/`，开启时强制断开真实 BLE、禁用真实存储、顶部/角标明确标识 `MOCK`）；同时在 Xcode 工程保留可选独立的 `OpenHOYI-Mock` Scheme 供付费开发者账号时双包共存。 |
| **外链导入替代方案** | 免费自签不支持 Associated Domains（Universal Links）。改用：① 注册自定义 URL Scheme `openhoyi://`（承接 `openhoyi://curve`）；② 主页与曲线导入页提供「从剪贴板导入 / 粘贴链接或文本」入口，兼容 `https://boolean93.github.io/openhoyi/curve/#...`、`share-h5.xbloom.com`、`share-h5.xbloomcoffee.cn`、`collective.xbloom.com/recipe/...` 及文本分享；③ 内置二维码扫码（`AVCaptureSession` + `Vision` `VNDetectBarcodesRequest`）。 |
| **自动备份沙盒外落盘** *(工程默认决定)* | 通过 `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])` 让用户选定沙盒外目录（支持「我的 iPad」外部目录或 **iCloud Drive 文件夹，无需付费 CloudKit Entitlement**），配合持久化 Security-Scoped Bookmark + `NSFileCoordinator` 写入与轮转最近 5 份，并完整对齐 Android 的目录权限失效检测（`PERMISSION_LOST`）与重新授权引导；另开启 `UIFileSharingEnabled` 与 `LSSupportsOpeningDocumentsInPlace` 方便通过「文件」App 访问手动导出文件。 |
| **Info.plist 权限清单** | 全部在免费自签下完全可用：`NSBluetoothAlwaysUsageDescription`、`NSCameraUsageDescription`、`NSPhotoLibraryAddUsageDescription`、`NSLocalNetworkUsageDescription`、`NSBonjourServices`（`_openhoyi-sync._tcp`、`_openhoyi-mcp._tcp`）、`UIBackgroundModes`（`bluetooth-central`）。 |
| **CoreBluetooth 关键差异** | ① **无蓝牙 MAC 地址**：用 `CBPeripheral.identifier`（标准大写 UUID）替代 Android MAC，`retrievePeripherals(withIdentifiers:)` 实现免扫描直连；② **无主动 `requestMtu`**：通过 `peripheral.maximumWriteValueLength(for:)` 读取系统自动协商长度（咖啡机 `<=20B` 不受影响；Acaia AP / Supvan T50 Pro 动态按协商上限分片，Supvan 上限钳制 `<=128B`）；③ **配对弹窗由系统触发**：不调 `createBond`，TIMEMORE 2025 秤订阅加密特征 `FFF1` 时 iOS 自动弹配对框（保留 35s 订阅超时）。 |
| **前台常亮与后台边界** | 咖啡台桌面使用时默认开启 `UIApplication.shared.isIdleTimerDisabled = true`（设置页可关，萃取/预热/本地服务开启期间保持常亮）。`bluetooth-central` 允许短时锁屏/切后台接收遥测与触发到重停液，但 **BeanShelf HTTP 与 Open MCP HTTP/SSE 服务端切后台约 30s 会被系统挂起**——UI 明确标注“局域网服务仅前台活跃”，返回前台自动检查并恢复 `NWListener`。 |
| **本机开发前提** | 当前 Mac 仅安装 CommandLineTools（含 `/usr/bin/swift`），尚未安装 Xcode。所有纯 Swift 核心包均以 SwiftPM 组织，可先在 macOS 终端 `swift test` 跑通全部单测与黄金向量对拍；编译 iPadOS UI 与向真机 iPad 自签装包时需在 Mac 上安装 Xcode（App Store 免费安装）。 |

---

## 4. 架构方案与取舍（Approaches）

在明确“个人自用 + 全功能一起做 + 外部高频上游 + 禁止提交上游远端”后，评估了 3 条路线：

1. **方案 1（已选定）：独立纯 Swift / SwiftUI 私有仓库 + SwiftPM 分层 + 上游测试向量对拍**
   - **做法**：新建独立私有仓，全栈纯 Swift；按功能解耦为 SwiftPM 核心包 + iPadOS SwiftUI App Target；用脚本从本地只读上游仓提取黄金协议 TSV、原厂曲线、音频与 3,519 条双语文案；将协议字节向量与核心会话状态机场景翻译为 Swift Testing 套件做 1:1 对拍。
   - **选定理由**：实测上游 15.4 万行代码中能低成本 KMP 共享的仅约 5.7%（`protocol-core` + `device-session` 约 8,800 行），其余 94%（纯 Java 8 同步 SDK、JDK/XZ 打印与 MCP、Android UI）无论如何都要用 Swift 重写。单栈纯 Swift 彻底免除 JDK + Gradle + Kotlin/Native + ObjC ABI 桥接负担，0 冲突随时 `git pull` 参照上游。
2. **方案 2（未选）：独立私有仓 + 零侵入 KMP 旁挂编译 6% 内核为 `XCFramework`**
   - **权衡**：虽可免翻译 8,800 行协议与会话代码，但需长期维护双构建链与 ObjC 桥接（`sealed class`/`Flow` 映射繁琐），且上游 `device-session` 一旦引入新 `java.*` API 就会打断 KMP 编译。对个人自用项目性价比低于方案 1。
3. **方案 3（直接排除）：当前 `openhoyi` 仓原地改造成 KMP**
   - **权衡**：上游近 3 天即合入 10+ PR，原地改目录结构和 Gradle 必然造成持续合并冲突，且违背与上游物理隔离的目标。

---

## 5. 系统架构与模块划分

### 5.1 总体分层架构

```mermaid
flowchart TD
    App["HoyiApp (iPadOS 单 Target SwiftUI 壳层与页面)"]
    App --> Session["HoyiSession (安全状态机 / 萃取 / 预热 / 热力学前馈 / Mock)"]
    App --> BLE["HoyiBluetooth (CoreBluetooth 驱动 / 扫描租约 / Supvan BLE)"]
    App --> Data["HoyiData (曲线 / 豆仓二进制账本 / 历史 / 备份 ZIP / Keychain)"]
    App --> Printer["HoyiPrinter (Supvan 7E5A / 抖动 / AirPrint PDF / 海报渲染)"]
    App --> Net["HoyiNetwork (Network.framework Bonjour + BeanShelf Sync + Open MCP)"]
    App --> AI["HoyiAI (DeepSeek SSE / OCR / 200k 压缩 / 16 工具提案)"]
    App --> Diag["HoyiDiagnostics (有界 JSONL Trace / Crash 脱敏 / 诊断 ZIP)"]

    BLE --> Session
    Session --> Proto["HoyiProtocol (HOYI & 12 秤编解码 / 白名单 / 曲线分享编码)"]
    Data --> Proto
    Printer --> CLzma["CLzma1 (纯 C 8KiB 字典无 EOPM LZMA1)"]
    Net --> Data
    Net --> Session
    AI --> Data
    AI --> Session
```

### 5.2 各 SwiftPM 模块与核心契约

#### 模块 1：`HoyiProtocol`（纯 Swift，零平台依赖）
- **咖啡机编解码**（对齐 `protocol-core`）：
  - 全部允许下行指令：`0x01`（15B 鉴权+校时，脱敏）、`0x02`（20B 启动 / 5B 显式槽位停机）、`0x03` 拨杆模式、`0x04` 冲泡温（75–105°C）、`0x05` 温补（0–5°C ×0.1）、`0x06` 蒸汽温（110–145°C）、`0x08` 持久化右拨杆配方（20B）、`0x09` 周定时休眠（19B 周一~四 + 15B 周五~日）、`0x0A` 清杯数、`0x0C/0x0D/0x0E/0x0F/0x10/0x15` 布尔项、`0x11` Studio 预热/取消（`0 | 75..105`）、`0x14` 待机合帧、`0x20` 立即休眠。
  - 上行遥测：`0x83` 设置（13B XOR，固件版本 `1.1.3`–`1.1.6` 白名单、`filterInstalled >= 0x114`）、`0x83 0x40/0x80` 周计划双片回读（20B+15B XOR，**周日优先**）、`0x40` 待机遥测（19B XOR）、`0x80` 萃取遥测（13B 无 XOR）。
  - 16 位告警表：`C1..C14` + `bit15` 阻断（`BLOCKING_MASK = 0xBFFF`），仅 `bit14 (C16)` 为非阻断预警。
  - `OutboundWritePolicy`：按完整字节重建校验，硬拒绝全部禁发分组（OTA、改密、校准、`0x17`、`0x21` 等）。
- **12 类实时秤 + 3 类离线解码器**：
  - 完整移植 `bookoo`、`bookoo-ultra-legacy`、`felicita-ascii-legacy`、`timemore-dot`、`timemore-basic-link`、`timemore-esp`、`acaia-a-legacy`、`acaia-ap-legacy`、`difluid-ee-legacy`、`difluid-dd-legacy`、`felicita-ascii-read-only`、`timemore-legacy-read-only`，以及 3 类仅作只读解析永不控机的离线解码器。
  - 统一 `ScaleReadingPolicy`（`-500.00g .. +6000.00g`，新鲜度 `<=1500ms`，近零 `±0.50g`，时间单调性校验）与 `ScaleCapabilities`（硬件去皮 vs 只读软件去皮）。
- **曲线分享编解码**：大端二进制 + Base64URL 无 padding + CRC-16/CCITT-FALSE（`v1` 单曲线 / `v2` 序列）与 `FactoryWireProof` 逐字节证明校验。

#### 模块 2：`HoyiSession`（纯 Swift，核心状态机采用 `actor` + 可注入单调时钟）
- **统一设备身份抽象（关键 iPad 适配）**：
  - 定义 `DeviceIdentity` 替代 Android 强校验 MAC 字符串：原生 CoreBluetooth 连接与持久恢复记录统一使用规范化大写 UUID（如 `550E8400-E29B-41D4-A716-446655440000`）；同时允许只读解析从 Android 备份导入的 `AA:BB:CC:DD:EE:FF` MAC 历史记录。
- **串行传输与安全门禁**（对齐 `device-session` 全部 110 份单测覆盖的规则）：
  - `GattQueue`（单在途操作、容量 64、`urgent` 停机插队、绝不自动重试写、出队前重算 `beforeDispatch`）+ `GuardedGattDriver`。
  - `DeviceSession`（9 态，严格连接代次 `generation` 与 `coffeeAuthenticationHandoffAt`，认证写后必收新 `0x83` 才 `READY`；超时期限与 Android 完全一致，含 Timemore 35s 订阅超时）。
  - 萃取与预热：`ExtractionController`（5s 预去皮、7s 最小萃取时长、1.5s 秤断流保护停机、停机 200ms/2s 内最多 3 次补发、>2.8s 连续待机确认 `ENDED_OBSERVED`）、`ExtractionStartGate`（12 项阻塞预检）、`BrewPreparation` + `BrewPreparationWatchdog`（10 分钟）+ `PreheatGate`（工作室 `±1.0°C`）。
  - 被动与右拨杆：`PassiveShotDetector`（连续 2 帧递进开阀识别、`>=12s` 才入历史过滤空放）、`PassiveScaleTareController`（6s 内 `>=30g` 放杯稳定 `300ms` 补去皮 1 次）、`RightLeverAutoController`。
  - 下行失联自愈：`CoffeeDownlinkRecovery`（5 态：7s 无 `0x80` → 3s 只读 `0x01` 探针 → 最多 1 次只重连咖啡机不碰秤不重发启动 → `CONTROL_UNRESPONSIVE` 保留被动记杯）。
  - 多段编排与热力学前馈：`ThermalCommandGovernor`（完整复刻 600ms `FirmwareHeaterPiModel` + 0.2s RK2 `GreyBoxThermalObserver` 2 节点卡尔曼热观测器与 0%-PWM 主动刹车）+ `SequenceExecutionController`（多段合为单杯时间线、段间上限 90s、任何 `UNKNOWN`/断连终止后续段）。
  - 四类普通写入与恢复：`SettingsWriteTracker`、`CupResetTracker`（双通道水位序号）、`SleepNowTracker`、`SleepScheduleWriteTracker`、`OrdinaryWriteReadback`、`CupResetReadback`、`StandaloneTare`、`DeviceConnectionGate`、`SplitMachineWriteJournal`（CAS 语义）。
  - **两阶段持久化屏障**：`RecoveryPersistenceBarrier` 与 `TarePersistenceBarrier` 在 iPadOS 使用原子落盘 + `fcntl(F_FULLFSYNC)` 确保 marker 先于 record 落盘、清除时先确认非 pending 且 record 成功后才删 marker，读时 marker 优先；`ShotRecoveryState` / `MachineWriteRecoveryState` 保留内存 `Ownership` 令牌防止旧回调误清重建后的新记录。
- **确定性 Mock 运行时**：完整移植 `MockDeviceRuntime`（5s 线性预热、5 态单曲线固件仿真、多段序列、清杯/休眠、称重/流速/去皮/电量注入）与 `MockExtractionScenario`（受控故障/未知结果注入，供单测与无真机 UI 验收）。

#### 模块 3：`HoyiBluetooth`（iPadOS `CoreBluetooth`）
- `CentralManagerCoordinator`（单槽位咖啡机 owner + 单槽位电子秤 owner + `ScanCoordinator` 租约，打印扫描与秤自动重连互斥，萃取未结期间硬拒绝任何新扫描与外设切换）。
- `CoreBluetoothGattDriver`：实现 `HoyiSession` 传输协议，维护 `CBPeripheral` 连接代次、严格 UUID 唯一匹配（含 Acaia A/AP 与 DiFluid EE/DD 动态绑定规则，重复 UUID 或多服务直接失败，不做盲目探测）、按协议强制 `withResponse` / `withoutResponse`。
- `ScaleAdvertisementClassifier`：MAC-free 广播名 + Service UUID + `kCBAdvDataManufacturerData`（`0xFFFF` TIMEMORE 2025 型号识别），完整保留诊断摘要。
- `BleLabelPrinterTransport`：独立于机器/秤队列的按需 BLE 传输，按优先级匹配 Supvan 5 组 GATT Profile（`E0FF` 首选、`A002`、`FF00`、`18F0`、`FEE7`），按 `min(maximumWriteValueLength, 128)` 分片、片间 10ms、不等待数据帧回包。

#### 模块 4：`CLzma1` + `HoyiPrinter`
- **`CLzma1` C Target**：引入公有领域 LZMA SDK 核心编码/解码文件（`LzmaEnc.c`、`LzmaDec.c`、`LzFind.c`），封装为 Swift 安全 API：强制输出 **13 字节 LZMA1 "alone" 头**（`0x5D`：`lc=3, lp=0, pb=2`；`dictSize = 8192` u32LE；精确 `uncompressedSize` u64LE）且 **`writeEndMark = 0`（严禁 EOPM）**，满足 T50 Pro MCU 8 KiB RAM 硬件约束。
- **`HoyiPrinter`（标签打印 + 小票导出 + 海报离屏渲染）**：
  - **Supvan T50 Pro 标签打印**：`Supvan7E5ACodec` + `SupvanT50Protocol` + `SupvanMediaCatalog`（7 预设纸型 + 自定义 20..50 × 15..150mm + 4 档浓度 + 动态进纸速度表 + 无芯片第三方纸 80B 合成 RFID `0x5D` 注入 + 取消时强制 `0x14` 停印）；`DitherEngine`（硬阈值 `180` + 蛇形 Floyd-Steinberg `128` + `ditherMask` 二维码保护区）与 `MonoBitmap`（203 DPI `8 dots/mm`，384 dots 列主序 LSB-first 居中/镜像打包）。
  - **萃取小票导出（CoreGraphics 固定 203 DPI 物理画布，不受 App 字号影响）**：
    - ① **AirPrint 矢量 PDF**（`UIPrintInteractionController` + `UIGraphicsPDFRenderer`，支持 Wi-Fi 打印与存 PDF）；
    - ② **2× 高分 PNG 导出**（`UIActivityViewController` 存相册或文件）；
    - 不实现 Classic SPP、通用 BLE ESC/POS 或 LAN TCP 9100 驱动，`shot_print_preferences` 保持与 Android 100% 字段兼容。
  - **全彩海报分享离屏渲染（`ShotShare` / `CurveShare`）**：独立于 203 DPI 热敏画布，使用 CoreGraphics 渲染瓷白（Porcelain）/ 曜黑（Obsidian）全彩所见即所得海报卡片，支持自定义展示项开关、结构化品鉴笔记文本复制与高分 PNG 分享。

#### 模块 5：`HoyiData`（存储、模型、全量备份与 Keychain）
- **沙盒目录布局（严格对齐 Android 逻辑文件集，方便双向 ZIP 备份）**：
  - `Application Support/live/`（正式数据）与 `Application Support/mock-sandbox/`（Mock 隔离沙盒），互不串写。
  - `files/`：11 个核心文件完全沿用 Android 同名与同 Schema：
    - `custom_curves_v1.json`（canonical JSON + SHA-256 校验，软删撤销）
    - `curve_sequences_v1.json`（含 10 条只读预设 + `AUTO_POUR`/`CUSTOM_GROUP`）
    - `curve_usage_v1.tsv`
    - `bean_inventory_v1.bin`（**100% 字节级兼容**大端追加日志，Magic `0x484F5949` v1/v2 + 尾部 SHA-256，毫克精度 + 幂等 `eventId`）
    - `bean_metadata_v1.json`（v3 侧车档案 + 字段级 `updatedAt` + 赏味阶段与单杯成本）
    - `bean_preparation_v1.json`（延迟扣减 + 2 小时被动萃取自动认领）
    - `beanshelf_sync_links_v1.json`
    - `brew_journal_v1.json`
    - `legacy_history.json` / `legacy_curves.json`（**无损透传保存**，不建独立旧版 UI 与导入器，跨端备份导出完整保留）
    - `shot_review_attempts_v1.json`
    - `shot_samples/`（`samples-<id>.tsv`、`beverage-samples-<id>.tsv`、`compensation-samples-<id>.tsv`）+ **原始采样 CSV 导出器**（支持单杯导出 UTF-8 带表头 CSV）。
  - `prefs/`：以类型化 JSON 文件存储 22 组偏好（4 组核心 `presets`/`curves`/`shot_history`/`machine_lever_recipes` + 18 组应用偏好，含 `shot_share_workbench` / `curve_share_workbench`），与 Android `AppBackupPreferencesCodec` 一一映射。
  - `page-backgrounds/`：导入壁纸规范化去 EXIF JPEG（`<= 2048px`、`<= 4MP`、`image-<uuid>.jpg`）。
  - `recovery/`：持久化安全恢复 marker 与 record（排除于备份外）。
- **双向全量备份引擎（`AppBackupEngine`）**：
  - 标准 ZIP（`format = "openhoyi-app-backup"`, `schemaVersion = 1`, `manifest.json` 含 SHA-256 校验，上限 10,000 项 / 单文件 32 MB / 解压 256 MB）。
  - **沙盒外自动备份轮转（最近 5 份）**：经 `UIDocumentPickerViewController` 授权外部目录（可指向「我的 iPad」持久目录或 iCloud Drive 文件夹，无需付费 CloudKit），通过 Security-Scoped Bookmark + `NSFileCoordinator` 原子写入与轮转，权限丢失标记 `PERMISSION_LOST` 并引导重选。
  - **跨平台规则**：Android 导出的备份可直接导入 iPad，反之亦然；敏感凭证与 BLE 绑定不入备份；`machine_lever_recipes` 中的旧 MAC 地址在 iPad 保留只读展示，连接真实机器后自动以新 UUID 建账。
- **凭证隔离（`CredentialVault`）**：
  - 使用 iOS Keychain（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`，严禁 iCloud 同步与进入备份）：
    - 咖啡机 6 位密码（按外设 UUID 索引）
    - DeepSeek API Key + 非敏感 `epoch` UUID（隔离附件缓存、变更即中止在途请求）
    - BeanShelf HMAC 令牌（`beanshelf_sync_secrets`）
    - Open MCP 客户端 Bearer Token 的 SHA-256 哈希。

#### 模块 6：`HoyiNetwork`（基于 Apple `Network.framework`）
- **线协议身份与自签 Bundle ID 解耦** *(工程默认决定)*：
  - 绝不将个人自签 `Bundle.main.bundleIdentifier` 透传到 Bonjour TXT、`/v1/hello` 或配对二维码中，防止外部 BeanShelf / Open MCP 客户端因不识别私有 Bundle ID 而拒连。
  - **Live 模式**固定对外声明：`serverAppId = "io.openhoyi.mobile"`、`serverBuildType = "release"`（端口 `19731` / `19733`）。
  - **Mock 沙盒模式**固定对外声明：`serverAppId = "io.openhoyi.mobile.mock"`、`serverBuildType = "mock"`（端口 `19732` / `19734`）。
  - 每台 iPad 拥有独立持久随机 `serverId` 与真实 `deviceName`（如 `iPad Pro`），确保局域网内与 Android 平板版 OpenHOYI **同时在线互不冲突**。
- 零第三方 HTTP Server 依赖，使用 `NWListener`（原生 HTTP/1.1 + SSE 解析器，严格校验头/体上限与超时）+ Bonjour 广播（`NWListener.Service`）：
  1. **BeanShelf 局域网同步服务端**：`_openhoyi-sync._tcp`，端口 `19731`/`19732`，完整实现 9 个 HTTP 端点、6 位 PIN（60s TTL / 5 错锁 5m）、`openhoyi://sync-pair?...` 二维码、HMAC-SHA256 签名（±300s 时钟偏移 + 4096 条 5m Nonce 防重放）与写事务串行锁，**直接兼容现有 Android / iOS BeanShelf 客户端**。
  2. **Open MCP 服务端**：`_openhoyi-mcp._tcp`，端口 `19733`/`19734`，协议 `2025-03-26`（兼容 `2025-06-18` / `2024-11-05`），完整实现 Streamable HTTP + SSE（最多 16 会话 / 8 SSE / 25s 心跳 / 200 条持久化事件日志断点续传）、`openhoyi://mcp-pair?...` 二维码、Bearer Token `ohmcp_<48hex>` SHA-256 常量时间校验、2 个订阅资源（`openhoyi://events`、`openhoyi://telemetry/live`）、**全部 26 个工具 + 7 级 Scope + App 内提案审批箱**（注：`disconnect_device` 对小票机维持无常驻连接空操作语义）。
- **前台生命周期**：切后台被系统挂起时优雅标记状态，回到前台自动按用户开关状态重建 `NWListener` 与 Bonjour 广播，设备工作台清晰提示“局域网服务在前台常亮期间活跃”。

#### 模块 7：`HoyiAI`（`URLSession` 流式 SSE）
- 仅连接 4 个硬编码 DeepSeek 官方端点（对话 `/chat/completions`、联网搜索 `/v1/tools/search`、OCR `/v1/tools/ocr`、文件上传 `/files`），绝不支持随意重定向或泄露 Key。
- 模型与思考档位：`deepseek-flash`（支持图片，1M 上下文）与 `deepseek-v4-pro`（纯文本，各自独立对话历史槽位）；`reasoning_effort` 三档（`low/high/max`）+ `thinking: enabled` + `safety_check: high`。
- 完整有界控制：单轮最多 16 次工具调用、4 次搜索、50 次请求、120s 超时、16 MB 流字节 / 1 MB 响应 / 8,192 输出 token；SSE 必须收到 `[DONE]` 才成功；200k token 自动单次无工具摘要压缩（压缩失败绝不静默丢历史）。
- 多模态附件：最多 3 个 / 总计 20 MB；相册/拍照图片去 EXIF 规范化 JPEG（`<=1MB`, `<=3200px`）；文档（PDF/DOCX/PPTX `<=10MB`）付费确认后才 OCR/上传。
- **全部 16 个对话工具**：12 个只读查询 + 4 个草稿提案（自定义曲线含 HOYI 截图识图、豆子录入、曲线序列、冲煮复盘），提案绑定 store revision 防 ABA 覆盖，用户点击卡片打开原生编辑器手动保存。
- **自动单杯点评（`AutomaticShotReview`）**：单次无工具 `deepseek-flash` 生成 3 行结构化 JSON 点评（`good`/`deviation`/`nextCup` `<=360` 字符）。

#### 模块 8：`HoyiDiagnostics`
- 移植 `TraceStore`（JSONL、后台 `actor`/串行队列容量 512 满则丢弃计数零阻塞、单段 256 KiB、总量 8 MiB、7 天保留、原子 gzip + 解压回验轮转）与 `CrashReportStore`（上限 20 份 / 512 KiB、6 规则正则脱敏 + 接入 `MetricKit` `MXMetricManagerSubscriber` 收集系统崩溃与终止诊断）。
- 导出 `openhoyi-diagnostics-<epochMs>.zip`（`metadata.json` + 解压后的纯 `.jsonl` + `crashes/*.json` + `exit-reasons.json`），通过系统分享面板发送。

#### 模块 9：`HoyiApp`（iPadOS 原生 SwiftUI 界面与体验）
1. **单窗口常驻壳层与导航**：
   - 顶层 6 项分 2 组：`primary`（冲煮 `BREW` / 曲线 `CURVES` / 历史 `HISTORY` / 豆仓 `BEANS`）+ `tools`（电子秤 `SCALE` / 设置 `SETTINGS`）；仅 `BEANS` 和 `SCALE` 可在设置隐藏。
   - **状态保活**：切 Tab 不销毁页面状态与草稿输入；萃取活跃或秤预检期间 `ExtractionNavigationLock` 锁定顶层导航禁止离页。
   - **iPad 横竖屏与分屏自适应**：
     - 非竖屏且窗口宽 `>= 600pt` → 左侧固定导航 Rail（`80~104pt`，底部含设备状态与预热状态卡）；否则切底部 Tab 栏。
     - 工作区双栏阈值 `>= 840pt` 且高 `>= 360pt`：首页左主区（锅炉拨盘 + 快捷曲线 + 实时遥测）+ 右辅助区（`280..320pt`）；曲线/历史/豆仓采用左列表（40%，`>=320pt`）+ 右详情（`>=304pt`），软键盘弹出保留双栏。
     - `DeviceHub` 工作台 `>= 800pt`（宽屏 `>=900pt` 侧栏扩至 `304pt`）左双组 6 项导航（`设备`：咖啡机/电子秤/标签机/小票导出；`局域网联动`：BeanShelf/Open MCP）+ 右详情；`<800pt` 自动降级 2 列总览磁贴钻取。
2. **核心特色交互完整复刻**：
   - **首页锅炉调温**：沿用“无操作回执行、无 Toast、原位呈现设备回读”原则，不挤动表盘。
   - **跨页预热 0pt 几何不变式**：导航栏设备卡预热时尺寸与底色不变，仅状态点转琥珀（`● 预热`）且按钮切为 `取消预热`；`holdingReady` 点休眠自动串行 `brewWait(0) -> sleepNow()`；二级页顶栏显示中性 `● 预热中` 胶囊。
   - **萃取页 7 级优先级灵动岛**：空闲 `0pt` 高度，任一时刻至多 1 枚主胶囊 + `+N ▾` 折叠弹层，严格执行 `P1_CRITICAL_ALARM > P1_CONTROL_UNRESPONSIVE > P1_START_UNRESPONSIVE > P2_UNKNOWN_WRITE > P3_UNCONFIRMED_DOSE > P4_COOLING_GUIDE > P5_RECONNECTED_NOTICE`。
   - **60fps 实时四指标曲线 & 双杯五指标对比**：使用 SwiftUI `Canvas` 自绘（对齐 `>=320pt` 全刻度 vs 窄窗聚焦刻度），双杯对比严格基于实测点拒绝插值与跨段净液重差值；所有安全/配方/阻塞提醒使用常驻胶囊/横幅/弹窗，**绝不用瞬态 Toast**。
   - **海报分享工作台（`ShotShare` / `CurveShare`）**：支持瓷白/曜黑两套全彩主题、字段开关实时预览、复制结构化品鉴笔记、保存/分享海报图片及单杯原始采样 CSV 导出。
3. **视觉三轴、壁纸、独立字号、音频与双语**：
   - 外观三轴：`dark (Bool)` × `palette (classic / sea-salt / coffee / graphite)` × `interfaceStyle (studio 默认 / classic)`，先预览后应用；4 阶段曲线色、实时指标色、告警与急停红严格固定不变。
   - 壁纸系统：`solid / mist / slate / photo:<uuid>` + 强度 `10..32%`；基于窗口 `GeometryReader` 坐标空间（`named("AppWindowFrame")`）让侧栏与主区无缝拼合同一张背景图；关键读数/图表/输入/告警加实底保护。
   - 独立三档字号：`small (0.9x) / medium (1.0x) / large (1.1x)` 经 SwiftUI `EnvironmentValues` 注入，关闭系统 Dynamic Type 叠加（`.dynamicTypeSize(.medium)` 锁定基线后乘应用倍率），严格限定字重 `300/400/500/550/700`（内嵌 `NotoSansSC` 可变字体），所有触控区域实测 `>= 48×48pt`。
   - 音频反馈：导入原仓 14 个 `brew-feedback` 音频（`AVAudioPlayer`，默认关闭，复现流速启发式分级）。
   - 全量双语文案：自动化脚本合并原仓 `strings.xml` + 88 个拆分 XML（中文 3,519 键 / 英文 3,518 键），将 `%N$s` 转为 `%N$@` 并校验占位符多重集一致性，生成 `Localizable.xcstrings`，支持 App 内即时切换中/英文（独立于 iPadOS 系统语言）。

---

## 6. 已定决策 vs 留给构建者的实现自由度

### 已由用户确认的决策
- 独立纯 Swift / SwiftUI 私有仓库（绝不推送到 `boolean93/openhoyi`）。
- 个人 iPad 免费自签，单 Target 主 App（不建 App Extension，不接 RUM，不做应用内更新）。
- 全功能纳入同一总体架构，按 3 个可运行里程碑切片交付。
- 小票打印锁定为 **AirPrint 矢量 PDF + 2× 高分 PNG 导出**（不做 Classic SPP / BLE / TCP 9100 ESC/POS）。
- `ShotShare` / `CurveShare` 彩色海报分享工作台与原始采样 CSV 导出纳入 M2 完整移植；`LegacyHistory` / `LegacyCurve`（旧版 UniApp 魔改包数据）仅在存储与备份 ZIP 层无损保留透传，不做导入器与旧版页面。

### 已由本次设计代定的工程默认项（供审阅核对）
- **BeanShelf / Open MCP 线协议身份解耦**：Live 模式固定声明 `io.openhoyi.mobile` / `release`，Mock 模式固定声明 `io.openhoyi.mobile.mock` / `mock`，与个人自签 `PRODUCT_BUNDLE_IDENTIFIER` 隔离，确保兼容现有生态客户端且支持多平板同网共存。
- **沙盒外自动备份（抵御 7 天自签误删/换号）**：采用「文件」选择器授权沙盒外目录（支持「我的 iPad」或 iCloud Drive 文件夹）+ Security-Scoped Bookmark + `NSFileCoordinator` 轮转 5 份，不依赖付费 CloudKit。
- **单 Target 内置物理隔离 Mock 沙盒**：默认通过应用内隔离目录 `mock-sandbox/` 提供完整 Mock 体验以节省免费自签 3 App ID 额度，同时保留独立 `OpenHOYI-Mock` Scheme 备选。
- **Supvan T50 Pro 纯 C LZMA1 内嵌**：引入公有领域 LZMA SDK 核心 C 文件编译为 `CLzma1` SwiftPM Target，严格产出 8 KiB 字典、无 EOPM 的 13B-header LZMA1 流（规避 Apple `Compression` 生成不兼容 LZMA2 `.xz` 的陷阱）。

### 留给构建者（实施阶段）自行决定的细节
- 具体 Xcode 工程生成方式（`XcodeGen` `project.yml` vs 原生 `.xcodeproj`）及 SwiftPM 本地包目录组织方式。
- SwiftUI 内部 ViewModel / Store 拆分粒度与动画曲线微调（需遵守 0pt 几何不变式与 48pt 触控约束）。
- `HoyiData` 底层文件读写锁实现（`actor` 串行队列 + 原子临时文件替换）。
- 非关键弹窗的 iPadOS 原生表单/Sheet 样式微调（在保留所有安全确认与草稿恢复前提下）。

---

## 7. 验证策略与里程碑交付切片

### 7.1 四层独立验证门禁（Mock 永不代替真机硬件验收）
1. **协议与黄金向量逐字节对拍（`swift test`）**：
   - 导入原仓 `golden.tsv`、`notifications.tsv`（32,856 帧真机录包）、`brew_wait_wire.tsv`、`cup_reset_wire.tsv`、`machine_settings_wire.tsv`、`sleep_schedule_wire.tsv`、`factory_wire_v1.tsv`、`factory_slot_wire_v1.tsv`、`shots.tsv` 及 Supvan 7E5A / LZMA1 黄金字节，要求 **0 字节差异**。
2. **核心状态机与安全门禁测试（`swift test`）**：
   - 覆盖 `device-session` 关键安全场景（队列代次、出队前复核、未知结果持久化屏障、断流自愈、12 类秤适配器、自动去皮与软件去皮、热力学前馈、多段序列中断）、`AppBackupEngine` Android 真实备份 ZIP 互导测试、BeanShelf 与 Open MCP 环回 E2E 测试。
3. **iPadOS Mock 端到端界面验证（Xcode 模拟器 + 真机 Mock 模式）**：
   - 覆盖横屏（如 11"/12.9" iPad）、竖屏与分屏窄窗（`~360pt`），以及深/浅色 × 4 色板 × 照片壁纸 × 小/中/大三档字号 × 中/英文代表组合。
4. **真机硬件分阶验收（实机 HOYI 咖啡机 + 蓝牙秤 + Supvan 打印机）**：
   - 严格先低风险（连接、认证、`0x83`/`0x40` 只读回读、秤称重与去皮、Supvan BLE 打印）→ 再高风险（预热、单曲线启停、到重停液、断连与未知恢复、多段手冲）。未经过实机验收的硬件写入能力在文档与测试记录中明确标注为**待真机验收**。

### 7.2 三个可运行交付里程碑

| 里程碑 | 交付范围 | 验收标准 |
|---|---|---|
| **M1：咖啡台核心中控（先跑起来）** | 私有仓脚手架 + 上游资产同步脚本 + `HoyiProtocol` + `HoyiSession`（含 Mock 运行时、安全屏障、热力学前馈）+ `HoyiBluetooth`（HOYI 机 + 12 秤）+ `HoyiDiagnostics` + iPad 主壳层（首页锅炉/快捷曲线、实时萃取四指标曲线与灵动岛、基础历史列表/详情、设备连接与机器设置、主题/三档字号/双语基础、Mock 沙盒模式） | ① 全部协议黄金向量与核心安全状态机 `swift test` 全绿；② Xcode 编出 iPad 包在 Mock 模式下跑通完整预热/选曲线/萃取/停机/历史/异常恢复；③ 真机可连 HOYI 咖啡机与蓝牙秤完成读数与受控萃取验收。 |
| **M2：完整日常主力（曲线、豆仓、海报、备份）** | 曲线编辑器 + 多段序列编辑/编排 + 二维码/剪贴板/xBloom 导入分享 + 豆仓二进制账本（`bean_inventory_v1.bin`）+ 豆子档案/备豆/今日豆单/台账 + 历史复盘与双杯五指标无插值对比 + `ShotShare`/`CurveShare` 瓷白/曜黑全彩海报工作台与采样 CSV 导出 + 4 色板/`studio` 风格/照片壁纸跨栏对齐 + 萃取完成语音反馈 + Android 双向全量 ZIP 备份与沙盒外 5 份自动轮转（`LegacyHistory`/`LegacyCurve` 无损透传） | ① `bean_inventory_v1.bin` 与 Android 备份 ZIP 双向互导测试全绿；② iPad 横竖屏/分屏 + 壁纸 + 三档字号视觉验收无截断无遮挡；③ 多段手冲、海报/CSV 导出、沙盒外自动备份轮转与双杯对比在 Mock 下端到端通过。 |
| **M3：外设与 AI / 局域网生态** | `CLzma1` + `HoyiPrinter`（Supvan T50 Pro BLE 标签打印、无芯片 RFID 注入、矢量 AirPrint PDF 与 2× 高分 PNG 小票导出）+ `DeviceHub` 双组工作台 + `HoyiAI`（DeepSeek SSE、多模态/OCR、200k 压缩、16 工具提案、单杯自动点评）+ `HoyiNetwork`（BeanShelf Bonjour 9 端点同步 + Open MCP 26 工具/SSE/审批箱，线协议身份解耦） | ① LZMA1 8 KiB 无 EOPM 黄金测试 & Supvan 状态机测试全绿；② BeanShelf 与 Open MCP 环回 E2E 与真实跨设备局域网发现配对通过；③ AI 16 工具与 4 类草稿提案不越权直写、API Key 零泄露；④ 最终全量回归与 7 天自签续签/沙盒外恢复核验。 |
