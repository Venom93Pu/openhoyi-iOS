# OpenHOYI for iOS & iPadOS

独立个人开源/自用的纯 **Swift 6 / SwiftUI** HOYI 咖啡机原生客户端，面向 **iPad（横屏桌面中控主力）+ iPhone（Universal 全适配，含 iPhone 18 Pro Max）**，采用个人免费 Apple ID **单 Target 自签**（`TARGETED_DEVICE_FAMILY = "1,2"`，仅占 1 个 App ID，不依赖 App Extensions / CloudKit / Push / Associated Domains），零第三方埋点。

> 衷心致谢上游 Android 开源项目 [boolean93/openhoyi](https://github.com/boolean93/openhoyi)（GPL v2）在协议解析与产品设计上的开创性贡献。本仓库为独立原生 iOS/iPadOS 实现，非 HOYI 官方应用且未获厂商认证。

---

## 核心能力（M1–M6）

- **逐字节 HOYI 协议、BLE 帧边界重同步与不可降级硬件安全门禁（M1–M5a / M6a）**
  - 仅开放固件 `1.1.3`–`1.1.6` 控制，其余固件强制只读 `UNSUPPORTED`；告警阻断掩码 `0xBFFF`（仅 `C16` 非阻断）。
  - 严格隔离 `0x40`/`0x80` 实时遥测与 `0x83` 设置帧；GATT 写回调成功 ≠ 设备生效；`F_FULLFSYNC` marker-first 持久化恢复屏障；未知写结果严禁盲目重发。
  - **M6a 上游 PR `#381` 帧边界重同步与萃取中重连保活**：新增 `LiveDecodeOutcome` 与 `HoyiCodec.decodeLiveResynchronized(_:)`（保持 `decode`/`decodeLive` 100% 不变），自动跳过首包截断尾字节并记录 `"coffee frame boundary resynchronized"`；萃取中重连收到连续 `>=2` 帧 `0x80` 且满 `1,500ms` 宽限后进入只读上行保活态（`downlinkUnresponsive = true`，持续流式曲线并阻断控制写与远程休眠，迟到 `0x83` 自动恢复；零通知仍于 10 秒超时失败）。
  - **M6a 苹果原生 MetricKit 本地诊断**：零第三方 SDK、零联网上报，纯本地采集系统崩溃/卡顿/CPU/磁盘/启动与 10 类异常退出计数（`MetricKitDiagnostics` + `ExitReasonStore` `0o600` + `F_FULLFSYNC` 原子落盘），严格隔离仅限 `live/` 沙盒并纳入诊断 ZIP 导出。
  - 覆盖 5 大品牌 12 类蓝牙电子秤适配器（BOOKOO / Felicita / TIMEMORE / Acaia / DiFluid），支持硬件去皮、软件去皮与按重停液。
  - 纯物理左拨杆萃取（slot 6/7）自动进入诚实 `observeOnly` 模式并隐藏 BLE 急停按钮。
- **统一平滑 6+1 曲线、单杯无插值探针、可切换 `1€ Filter` 与分段净液重（M2 / M5a / M5f / M6b）**
  - 工厂曲线与自定义曲线共享统一 Fritsch–Carlson 单调三次样条渲染链路；实时/历史/双杯对比支持注水流速 `WATER_FLOW`（mL/s）与出液流速 `FLOW`（g/s）共享右侧 0–5 轴，以及黑白左拨杆开度曲线。
  - 设置页可切换自适应曲线平滑（默认开），严格纯展示层，绝不篡改原始采样、TSV/CSV、12 列 AI/MCP 投影、按重停液或扣豆逻辑。
  - **M5f 出液净重估算器（`BeverageWeightEstimator`）**：严格纯展示/记录零控机，按 `scaleEpoch` 切秤/去皮与确认/2 秒基线估算切换自动断段（不跨段插值），老记录无 sidecar 时不伪造净液重并在历史详情页精准区分状态说明。
  - **M6b 单杯历史曲线无插值拖动探针 & 全局触觉反馈**：历史单杯曲线（`isLiveMode == false`）支持水平拖动吸附至最近实测 `ShotPoint`，展示 100% 原始未平滑数值并明确标注净液重确认/估算/原始秤重来源（实时曲线保持零手势开销）；新增本机非备份全局触觉总开关（`openhoyi_haptics_enabled`，不动 23 组备份）与单/双杯探针离散 `.selection` 触觉。
- **豆仓 3 层 Bento、23 组 Android 双向备份与历史净化/搜索筛选（M2 / M5a / M5d / M5g / M6b）**
  - 3 层 Bento 详情与双 5×7 点阵余量/杯数估算（不足 1 杯暖金高亮）、持久化默认萃取豆与低压防洗头保护。
  - 23 组跨端兼容 ZIP 备份（含 Android 双向互通）；本机 BLE 记忆（`devices`）、`ai/`、`network/`、Keychain 密钥与 `mock-sandbox/` 严格排除不入包。
  - **M5d & M5g 历史净化与权威对账**：门禁零发包拦截统一记为 `.notStarted` 默认隐藏，`<12s` 手动空放水自动过滤与压缩，顶栏支持「隐藏空记录」与「一键安全清理 0 采样点记录」及行级 `.contextMenu` 删除；`ShotHistoryStore` 与 `BrewJournalStore` 双向权威对账并向 HOYI.AI / Open MCP 透出完整 `curveName`/`slot`/`slotLabel`/`stopReason`。
  - **M6b 历史搜索、多维筛选与 Studio 汇总**：在 M5d 空记录隐藏基础上正交叠加关键词搜索（曲线/豆名/烘焙商/笔记）、评分/豆种/曲线/笔记与 AI 点评筛选及单行 Studio 汇总栏（命中杯数、均时、优先净液重均液与好评数）。
- **Studio 工业风吧台待机看板 & 纯进程内原生 `AppIntents`（M6b）**
  - **吧台待机看板（`BarStandbyDashboardView`）**：远距离可读的双 5×7 点阵冲煮/蒸汽锅炉读数（遵守 `0x80` 蒸汽隔离）、机器/电子秤状态与默认豆余量，适配 iPad 11" 横屏与 iPhone 18 Pro Max 安全区并联动常亮防熄屏；触发任意阻断告警（`0xBFFF`）、下行失联、活跃/未结算萃取（含被动拨杆）或未知恢复横幅时由 `BarStandbyPolicy.mustDismiss` 即时强制退场。
  - **单 Target 纯进程内 `AppIntents`**：面向 Siri / 快捷指令 / Action Button 提供查豆仓余量、读最近一杯 AI 点评、直达 HOYI.AI 与 12 门禁保守休眠 4 个安全意图（零 App Extension、零新 Entitlement、严禁暴露加热/启停/急停；Magic Keyboard 快捷键刻意延后）。
- **四协议原生 HOYI.AI 顾问（M5b / M5e / M5f / M5g）**
  - 纯 Swift 6 实现 **DeepSeek Official / OpenAI-Compatible（含局域网 Ollama 与 M5e 原生无状态 `/v1/responses` 自动路由）/ Anthropic Claude Native / Google Gemini Native** 四套协议与 SSRF/禁重定向防火墙，零控机、零静默直写，所有提案经一次性草稿令牌进入原生编辑器手动保存。
  - 双轨文档提取（零费用本地离线 Apple `PDFKit` + `Vision` 与 DeepSeek 付费 OCR 屏障）、EXIF 剥离图片、200k 无损压缩与自动 3 行单杯点评。
  - **M5e–M5g 升级**：OpenAI `gpt-6*`/`gpt-7*`/`*-codex*`/`o3-pro*`/`o4-pro*` 无感路由至无状态（`store: false`）`/v1/responses`；Gemini 3/4 使用 `thinkingLevel`；AI 单杯复盘主动引导交叉查阅 `custom_curve_document`（覆盖工厂与自定义曲线），并以 `extraction_history` 为结束态权威口径；Markdown 宽表与窄屏键值卡全面支持行内富文本渲染（含外链弹窗确认）与 iPad Sheet 宽度防撑爆。
- **局域网 BeanShelf 双向同步 & Open MCP 生态（M5c）**
  - 纯 `Network.framework`（`NWListener` / `NWConnection` + Bonjour `_openhoyi-sync._tcp` & `_openhoyi-mcp._tcp`），**仅前台常亮活跃**，严禁后台保活，区分 `.inactive`（不停服）与 `.background`（`beginBackgroundTask` `<=15s` 排空停服 + SSE 通知 + 回前台重建）。
  - **BeanShelf 9 端点 HMAC-SHA256 双向同步**：6 位 60s PIN + 5 错锁 5m、固定白底静区 QR、本机非备份展示名别名、5 步同步（含 P0 双重防重扣与 `sync-floor-clamp` `>=0g` 保底）。
  - **Open MCP 服务端（MCP `2025-03-26`）**：26 个工具（7 级最小权限默认仅 `read`）、独立 8 路 SSE Hub、12 项保守休眠安全门禁（`sleep_coffee_machine` 与无打印机幂等 `disconnect_device`，严禁加热/启停萃取/急停/改机设）、一次性 `ohmcp_<48hex>` 令牌（仅存 SHA-256 摘要）与零明文审计日志。
  - **无打印机双组 `DeviceHub` 工作台**：`.scale` Tab 升级为「设备（咖啡机 / 电子秤）」+「局域网联动（BeanShelf / Open MCP）」2 组 4 项，内置待审外部提案审批箱（暖金角标 + 左「拒绝」/ 右「审阅并确认」→ 共享原生编辑器手动保存），零方向 4 热敏打印机残留。

---

## 本地编译与个人自签

1. 复制本地签名模板（已由 `.gitignore` 排除，切勿提交个人团队 ID）：
   ```bash
   cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
   ```
   填入你的 `DEVELOPMENT_TEAM` 与 `PRODUCT_BUNDLE_IDENTIFIER`。
2. 生成 Xcode 工程并运行：
   ```bash
   xcodegen generate
   open OpenHOYI.xcodeproj
   ```
   - `HoyiApp` Scheme：连接真实设备（数据存于 `Application Support/OpenHoyi/live/`）。
   - `OpenHOYI-Mock` Scheme：物理隔离离线 Mock 沙盒（数据存于 `mock-sandbox/`，零 BLE 通信、零 API 费用、Mock 局域网默认端口 `:19732` / `:19734`）。
3. 常用验收门禁脚本：
   ```bash
   swift test --no-parallel
   openspec validate --all --strict --no-interactive
   bash scripts/run_dual_sim_uitests.sh --suite CoreBrewFlowUITests,M6bExperienceUITests  # 日常定向（1–3 min）
   bash scripts/run_dual_sim_uitests.sh --full                                            # 9 类分片全量
   python3 scripts/audit_release_stack_depth.py
   python3 scripts/audit_public_safety.py
   ```

---

## 诚实验证边界（单测 / Mock / 模拟器已验 vs 待真机验收）

Mock 与单元测试绝不等同于真实硬件验收。以下如实区分当前已完成验证的范围与仍需真实设备验收的边界：

### ✅ 单测 / Mock / 模拟器已验（M1–M6）

| 验证项 | 实测结果 |
|---|---|
| SwiftPM 全量单元测试（8 个 Test Target） | **495 / 495 PASS**（33 XCTest + 462 Swift Testing，58 个测试套件；覆盖协议、安全 FSM、12 类秤、23 组备份、M5d–M5g 历史净化与对账、OpenAI Responses API、M5f 净液重 + AI 跨工具复盘、BeanShelf 9 端点 & Open MCP 26 工具真实环回 E2E、M6a `#381` BLE 帧边界重同步 + MetricKit 本地脱敏去重与 ZIP 导出、M6b 单杯原始探针 + 历史搜索筛选 + 吧台待机退场与 AppIntents 对话） |
| 双模拟器 9 类分片并行 Mock XCUITest（iPad Pro 11" M5 + iPhone 18 Pro Max） | **9 个独立 XCTestCase 分片类**（持久化热机克隆默认 `--workers 2`，支持 `--suite` / `--only` / `--full`；`v0.6.0-m6` 双端定向 `CoreBrewFlowUITests` + `M2BeansAndHistoryUITests` + `M2SettingsAndBackupUITests` + `M6bExperienceUITests` **4/4 iPad PASS & 4/4 iPhone PASS**，覆盖吧台待机看板横竖屏、历史搜索筛选、全局触觉开关、无打印机双组 DeviceHub 与核心萃取流） |
| Release `arm64` 全符号 SwiftUI 栈深度审计 | **`RELEASE_STACK_DEPTH_AUDIT_OK`**：`92,285` 符号，`DEMANGLE_BAILOUTS = 0`，`MAX_DEMANGLED = 7,881`（`< 12,000` 红线，守护真机 1 MB 主线程栈；含 `Metadata.appintents` 进程内提取） |
| OpenSpec 严格校验 & `Info.plist` | **14 / 14 passed（0 错 0 警）** & 归档校验 **14 / 14 passed**，`plutil -lint Config/Info.plist: OK`，零 `"label printer"` 残留 |
| 公开仓隐私与安全审计 & GitHub Actions CI | `scripts/audit_public_safety.py` **0 findings**（零公司信息/密钥/本机绝对路径），`CI Verification`（Ubuntu 安全/OpenSpec/静态站 + macOS 8 目标 SwiftPM）全绿 |

### ⚠️ 待真机验收（物理硬件 & 实网环境）

- **真实 HOYI 咖啡机与蓝牙电子秤（含 M6a `#381`）**：固件 `1.1.3`–`1.1.6` 实机控制、到重停液、被动左拨杆（`0x80`）、萃取中 BLE 重连截断前缀重同步与上行保活/迟到 `0x83` 恢复、低压防洗头保护、短放水（`<12s`）与空记录清理，以及 M5f 真实蓝牙秤去皮确认/重连断段与 `beverageWeightGrams` 实机落盘。
- **M6a 真机 MetricKit 系统投递**：真机运行 iOS/iPadOS 时系统异步投递真实 `MXDiagnosticPayload` 与 `MXMetricPayload.applicationExitMetrics` 至 `live/` 本地脱敏存储并导出诊断 ZIP。
- **M6b 真机 Siri / 快捷指令 / Action Button 与吧台实操**：真机系统 Siri / 快捷指令 / iPhone Action Button 触发 4 个进程内 `AppIntents`（含真实连接 HOYI 咖啡机时的 12 门禁保守休眠放行与阻断）、真机 Taptic Engine 全局触觉总开关与探针步进手感、以及真实硬件告警触发吧台待机看板即时自动退场。
- **M5c 真实局域网与 iOS 系统权限**：真机首次启用时的 iOS/iPadOS 本地网络权限弹窗与拒绝恢复引导；与真实 BeanShelf 随身端跨设备 Bonjour（`_openhoyi-sync._tcp`）发现、扫码配对与双向同步；Mac MCP 客户端（Claude Desktop / Cursor / `curl`）跨设备 Bonjour（`_openhoyi-mcp._tcp`）发现、Streamable HTTP + SSE 实时遥测与 App 内提案审批；真机锁屏/切后台排空停服及回前台重建。
- **HOYI.AI 真机实网 API**：真实付费多 Provider API Key 联网对话（含 M5e OpenAI `/v1/responses` 多轮工具调用、M5f/M5g 跨工具单杯复盘与权威历史元数据、Gemini 3/4 `thinkingLevel` 适配、DeepSeek 云端 OCR 确认条与后台自动 3 行单杯点评）。

> **安全提醒**：请勿在无人看守状态下执行萃取；初次连接真机请留在机器旁，确认温度/压力读数正常刷新并保持机身物理停水随时可操作。
