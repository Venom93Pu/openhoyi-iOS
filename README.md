# OpenHOYI for iOS & iPadOS

独立个人开源/自用的纯 **Swift 6 / SwiftUI** HOYI 咖啡机原生客户端，面向 **iPad（横屏桌面中控主力）+ iPhone（Universal 全适配，含 iPhone 18 Pro Max）**，采用个人免费 Apple ID **单 Target 自签**（`TARGETED_DEVICE_FAMILY = "1,2"`，仅占 1 个 App ID，不依赖 App Extensions / CloudKit / Push / Associated Domains），零第三方埋点。

> 衷心致谢上游 Android 开源项目 [boolean93/openhoyi](https://github.com/boolean93/openhoyi)（GPL v2）在协议解析与产品设计上的开创性贡献。本仓库为独立原生 iOS/iPadOS 实现，非 HOYI 官方应用且未获厂商认证。

---

## 核心能力（M1–M7）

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
- **M7 零权限 iCloud Drive 增量同步与冲煮智能升级（M7）**
  - **零 Entitlement iCloud Drive 自动增量同步**：通过 `UIDocumentPickerViewController`（`.folder`）+ 本机 Security-Scoped Bookmark + `NSFileCoordinator` 在个人免费 Apple ID 单 Target 自签包上实现 iPad/iPhone 自动同步（零 iCloud/CloudKit Entitlement）；按设备目录防冲突写入、不可变 `shots/` 分片、去重壁纸资产与豆仓按 `eventId` 防重扣；同步前对 HOYI.AI 会话剥离原图/PDF 二进制并以对端本机主密钥 + `credentialEpoch` 重加密，严禁同步 BLE 密码、API Key、BeanShelf HMAC、Open MCP Token 与 Visualizer 凭证；萃中与模拟沙盒严格暂停。
  - **首页原地微调、粉液比算重与自适应预测停机**：支持不修改曲线模板的临时调温、按默认豆粉重×粉液比算目标重或临时关闭到重停机（仅自定义曲线允许显式写回模板，完整保留固件 `1.1.4` `0x11` `96°C` 上限与安全放宽最大水量）；预测停机采用 1.5–2.0s OLS 流速斜率与 `<=6.0g` 前瞻硬钳位，保留 7s 防误停、1.5s 断秤停机与左拨杆纯观测保护，并在停泵后以非阻塞只读 3.5s 余滴窗口自学习按曲线分桶的滞后时间。
  - **实时参考轨（Ghost）与粉饼物理诊断**：萃取实时图表支持自动匹配同豆/同曲线 5★ 记录或手动钉选作为虚线参考轨（按 `beverageSegmentId` 断段、零 BLE 副作用）；历史复盘、HOYI.AI 与 Open MCP 1:1 透出经居中平滑降噪与有效主萃取区门禁（`P>=1.5 bar && Q_in>=0.3 mL/s`）计算的粉饼阻力、导流度、`dC/dt` 通道尖峰、连秤首滴与机+粉滞留（无秤严格 `nil` 不伪造）。
  - **社区生态互通、设备保养向导与界面文案净化**：支持 Visualizer.coffee Shot JSON 导出与 Keychain 隔离直传（模拟沙盒零外网）、Decent `.tcl`/JSON / GaggiMate / Meticulous 曲线近似导入（强制勾选确认有损提示后保存）、带蒸汽关闭与 `<=60°C` 强门禁校验的半自动除垢/反冲洗保养向导、20s 锅炉温稳状态、蓝牙秤 `<=20%` 低电提醒、冲后快评条，并完成全仓日常界面文案去 debug 化与自然双语净化。
- **M7b 曲线语义向导、预览图点选切段与 HOYI.AI 三向联动（`v0.7.1`）**
  - **四风格确定性语义编译与诚实反解（`CurveSemanticProfile`）**：内置「经典 9 bar」「模拟拉杆渐降」「浅烘长焖高流」「低压柔和」4 套风格，支持预浸时长/强度、主萃峰值、尾段衰减（`0–60%`）、水温、目标液重/可选粉液比联动与总水量上限确定性编译为 3–4 段合法 Schema 3 曲线（100% 通过 `validate()`、`CustomCurveAdapter` 双态校验与 `OutboundWritePolicy`）；反向解析既有曲线或 AI 草稿时诚实标记 `isApproximate`，未主动调整语义控件前绝不覆写原精确 4 段数值。
  - **预览图点选切段（`CurveStageSparklineView` + `ScrollViewReader`）**：在统一平滑样条预览图上新增可选高亮区间与 `SpatialTapGesture` 点击切段（严禁 `DragGesture` 避免抢占外层 `ScrollView` 纵滑），点击任一段自动高亮并滚动定位下方对应阶段或语义参数区，所有既有只读预览图调用零破坏。
  - **HOYI.AI 曲线三向联动（零静默写盘、零自动启萃）**：支持在编辑器内一键带默认豆背景请 AI 推荐并起草曲线、从 AI 提案进入编辑器后点预览图或切语义模式微调确认保存、以及将当前草稿发往 HOYI.AI 复核优化；未配置 AI 密钥时友好引导前往配置，离线语义编辑与点图切段零阻塞。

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

### ✅ 单测 / Mock / 模拟器已验（M1–M7b / `v0.7.1`）

| 验证项 | 实测结果 |
|---|---|
| SwiftPM 全量单元测试（8 个 Test Target） | **571 / 571 PASS**（39 XCTest + 532 Swift Testing，73 个 Swift Testing 套件；在 M1–M7 全量基础上新增 M7b `CurveSemanticProfileTests` 4 风格编译/边界钳位/协议双态与 `OutboundWritePolicy` 校验/无损与近似反解/阶段映射、`CurveAiHandoffPromptTests` 双语豆仓推荐与草稿复核提示词净化、以及 `CurveStageSplinePlannerTests` 归一化点选命中单测） |
| 双模拟器分片并行 Mock XCUITest（iPad Pro 11" M5 + iPhone 18 Pro Max） | M1–M7 基线 **9 / 9 类双端全通过**；`v0.7.1` 定向复验受影响 2 套套件（含新增 `testM7bSemanticWizardSparklineTapAndAiCurveHandoff`）：`M2CurvesAndSequencesUITests`（iPad `140.3s` PASS / iPhone `204.6s` PASS）与 `M5bAiWorkbenchUITests`（iPad `181.1s` PASS / iPhone `185.2s` PASS）双端 **2 / 2 PASS** |
| Release `arm64` 全符号 SwiftUI 栈深度审计 | **`RELEASE_STACK_DEPTH_AUDIT_OK`**：`106,168` 符号，`DEMANGLE_BAILOUTS = 0`，`MAX_DEMANGLED = 9,227`（`OVER_12K = 0`，远低于 `< 12,000` 红线，守护真机 1 MB 主线程栈；含 `Metadata.appintents` 进程内提取） |
| OpenSpec 严格校验 & `Info.plist` | **21 / 21 passed（0 错 0 警）** & 归档校验 **18 / 18 passed**（含 `curve-semantic-wizard-and-ai-handoff` 主规格），`plutil -lint Config/Info.plist: OK`，零 `.entitlements` 或 iCloud 权限新增 |
| 公开仓隐私与安全审计 & GitHub Actions CI | `scripts/audit_public_safety.py` 全量扫描 **0 findings**（零公司信息/密钥/本机绝对路径） |

### ⚠️ 待真机验收（物理硬件 & 实网环境）

- **M7b 真机实萃与实网 AI 曲线联动（`v0.7.1`）**：真机连接真实 HOYI 咖啡机运行语义向导编译生成的 4 套风格曲线（含拉杆 4 段渐降与浅烘长焖高流），以及真实付费 LLM API 下的「按当前豆子推荐起草 → 编辑器语义微调 → 复核优化」实网往返与未配置密钥真机切换引导。

- **M7 真机硬件与实网协同**：跨真实 iPad / iPhone 的 iCloud Drive 物理目录增量同步、`.icloud` 占位文件拉取与 Security-Scoped Bookmark 长期授权刷新；真实 HOYI 咖啡机与蓝牙秤组合下的预测到重停机、`3.5s` 余滴滞后自学习收敛、单次覆盖启动、`0x40` 20s 锅炉温稳观察、除垢蒸汽关闭/降温门禁实操与低电蓝牙秤实测；真实 Visualizer.coffee 线上账号直传。

- **真实 HOYI 咖啡机与蓝牙电子秤（含 M6a `#381`）**：固件 `1.1.3`–`1.1.6` 实机控制、到重停液、被动左拨杆（`0x80`）、萃取中 BLE 重连截断前缀重同步与上行保活/迟到 `0x83` 恢复、低压防洗头保护、短放水（`<12s`）与空记录清理，以及 M5f 真实蓝牙秤去皮确认/重连断段与 `beverageWeightGrams` 实机落盘。
- **M6a 真机 MetricKit 系统投递**：真机运行 iOS/iPadOS 时系统异步投递真实 `MXDiagnosticPayload` 与 `MXMetricPayload.applicationExitMetrics` 至 `live/` 本地脱敏存储并导出诊断 ZIP。
- **M6b 真机 Siri / 快捷指令 / Action Button 与吧台实操**：真机系统 Siri / 快捷指令 / iPhone Action Button 触发 4 个进程内 `AppIntents`（含真实连接 HOYI 咖啡机时的 12 门禁保守休眠放行与阻断）、真机 Taptic Engine 全局触觉总开关与探针步进手感、以及真实硬件告警触发吧台待机看板即时自动退场。
- **M5c 真实局域网与 iOS 系统权限**：真机首次启用时的 iOS/iPadOS 本地网络权限弹窗与拒绝恢复引导；与真实 BeanShelf 随身端跨设备 Bonjour（`_openhoyi-sync._tcp`）发现、扫码配对与双向同步；Mac MCP 客户端（Claude Desktop / Cursor / `curl`）跨设备 Bonjour（`_openhoyi-mcp._tcp`）发现、Streamable HTTP + SSE 实时遥测与 App 内提案审批；真机锁屏/切后台排空停服及回前台重建。
- **HOYI.AI 真机实网 API**：真实付费多 Provider API Key 联网对话（含 M5e OpenAI `/v1/responses` 多轮工具调用、M5f/M5g 跨工具单杯复盘与权威历史元数据、Gemini 3/4 `thinkingLevel` 适配、DeepSeek 云端 OCR 确认条与后台自动 3 行单杯点评）。

> **安全提醒**：请勿在无人看守状态下执行萃取；初次连接真机请留在机器旁，确认温度/压力读数正常刷新并保持机身物理停水随时可操作。
