# OpenHOYI for iOS & iPadOS

独立个人开源/自用的纯 **Swift 6 / SwiftUI** HOYI 咖啡机原生客户端，面向 **iPad（横屏桌面中控主力）+ iPhone（Universal 全适配，含 iPhone 18 Pro Max）**，采用个人免费 Apple ID **单 Target 自签**（`TARGETED_DEVICE_FAMILY = "1,2"`，仅占 1 个 App ID，不依赖 App Extensions / CloudKit / Push / Associated Domains），零第三方埋点。

> 衷心致谢上游 Android 开源项目 [boolean93/openhoyi](https://github.com/boolean93/openhoyi)（GPL v2）在协议解析与产品设计上的开创性贡献。本仓库为独立原生 iOS/iPadOS 实现，非 HOYI 官方应用且未获厂商认证。

---

## 核心能力（M1–M5d）

- **逐字节 HOYI 协议与不可降级硬件安全门禁（M1–M5a）**
  - 仅开放固件 `1.1.3`–`1.1.6` 控制，其余固件强制只读 `UNSUPPORTED`；告警阻断掩码 `0xBFFF`（仅 `C16` 非阻断）。
  - 严格隔离 `0x40`/`0x80` 实时遥测与 `0x83` 设置帧；GATT 写回调成功 ≠ 设备生效；`F_FULLFSYNC` marker-first 持久化恢复屏障；未知写结果严禁盲目重发。
  - 覆盖 5 大品牌 12 类蓝牙电子秤适配器（BOOKOO / Felicita / TIMEMORE / Acaia / DiFluid），支持硬件去皮、软件去皮与按重停液。
  - 纯物理左拨杆萃取（slot 6/7）自动进入诚实 `observeOnly` 模式并隐藏 BLE 急停按钮。
- **统一平滑 6+1 曲线与可切换 `1€ Filter`（M2–M5a）**
  - 工厂曲线与自定义曲线共享统一 Fritsch–Carlson 单调三次样条渲染链路；实时/历史/双杯对比支持注水流速 `WATER_FLOW`（mL/s）与出液流速 `FLOW`（g/s）共享右侧 0–5 轴，以及黑白左拨杆开度曲线。
  - 设置页可切换自适应曲线平滑（默认开），严格纯展示层，绝不篡改原始采样、TSV/CSV、12 列 AI/MCP 投影、按重停液或扣豆逻辑。
- **豆仓 3 层 Bento、23 组 Android 双向备份与历史净化（M2 / M5a / M5d）**
  - 3 层 Bento 详情与双 5×7 点阵余量/杯数估算（不足 1 杯暖金高亮）、持久化默认萃取豆与低压防洗头保护。
  - 23 组跨端兼容 ZIP 备份（含 Android 双向互通）；本机 BLE 记忆（`devices`）、`ai/`、`network/`、Keychain 密钥与 `mock-sandbox/` 严格排除不入包。
  - **M5d 历史记录净化**：门禁零发包拦截统一记为 `.notStarted` 默认隐藏，`<12s` 手动空放水自动过滤与压缩，修复常规曲线误标 `[拨杆]` 徽章，顶栏新增「隐藏空记录」与「一键安全清理 0 采样点记录」（自动保护进行中/有品鉴笔记/未撤销扣豆记录）及行级 `.contextMenu` 删除。
- **四协议原生 HOYI.AI 顾问（M5b + 实机热修）**
  - 纯 Swift 6 实现 **DeepSeek Official / OpenAI-Compatible（含局域网 Ollama）/ Anthropic Claude Native / Google Gemini Native** 四套协议与 SSRF/禁重定向防火墙，零控机、零静默直写，所有提案经一次性草稿令牌进入原生编辑器手动保存。
  - 双轨文档提取（零费用本地离线 Apple `PDFKit` + `Vision` 与 DeepSeek 付费 OCR 屏障）、EXIF 剥离图片、200k 无损压缩与自动 3 行单杯点评。
  - 实机热修补齐 OpenAI `max_completion_tokens` 与 `reasoning_content` 隔离、`testConnection` 256 token 预算与安全 HTTP 400/404 诊断、Gemini 3/4（含 `gemini-4-neon` / `gemini-helium`）`thinkingLevel` 适配，以及 iPad HOYI.AI Sheet 输入框 `UITextView` 水平防撑宽与右侧边栏防裁切修复。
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
   swift test
   openspec validate --all --strict --no-interactive
   scripts/run_dual_sim_uitests.sh --full
   python3 scripts/audit_release_stack_depth.py
   python3 scripts/audit_public_safety.py
   ```

---

## 诚实验证边界（单测 / Mock / 模拟器已验 vs 待真机验收）

Mock 与单元测试绝不等同于真实硬件验收。以下如实区分当前已完成验证的范围与仍需真实设备验收的边界：

### ✅ 单测 / Mock / 模拟器已验（M1–M5d）

| 验证项 | 实测结果 |
|---|---|
| SwiftPM 全量单元测试（8 个 Test Target） | **424 / 424 PASS**（33 XCTest + 391 Swift Testing，含协议、安全 FSM、12 类秤、23 组备份、M5d 历史短放水与清理、HOYI.AI 四协议 + OpenAI/Gemini 热修、BeanShelf 9 端点 & Open MCP 26 工具真实 `NWListener` 环回 E2E、备份恢复并发屏障） |
| 双模拟器并行 Mock XCUITest（iPad Pro 11" M5 + iPhone 18 Pro Max） | **6 / 6 用例双端 PASS**（含无打印机双组 DeviceHub、BeanShelf & Open MCP 开关/PIN/QR/别名/手动客户端、真实环回 HTTP `propose_custom_curve` → 暖金角标 → 左拒绝/右审阅 → 原生编辑器保存、零明文审计、M5d 历史工具条与非拨杆校验、iPad HOYI.AI Sheet 预填长提示词防撑宽与侧栏防裁切、iPhone 竖横屏安全区） |
| Release `arm64` 全符号 SwiftUI 栈深度审计 | **`RELEASE_STACK_DEPTH_AUDIT_OK`**：`89,409` 符号，`DEMANGLE_BAILOUTS = 0`，`MAX_DEMANGLED = 7,616`（`< 12,000` 红线，守护真机 1 MB 主线程栈） |
| OpenSpec 严格校验 & `Info.plist` | **9 / 9 passed（0 错 0 警）**，`plutil -lint Config/Info.plist: OK`，零 `"label printer"` 残留 |
| 公开仓隐私与安全审计 | `scripts/audit_public_safety.py` **0 findings**（零公司信息/密钥/本机绝对路径） |

### ⚠️ 待真机验收（物理硬件 & 实网环境）

- **真实 HOYI 咖啡机与蓝牙电子秤**：固件 `1.1.3`–`1.1.6` 实机控制、到重停液、被动左拨杆（`0x80`）、低压防洗头保护，以及真实机短放水（`<12s`）与空记录清理实机验证。
- **M5c 真实局域网与 iOS 系统权限**：真机首次启用时的 iOS/iPadOS 本地网络权限弹窗与拒绝恢复引导；与真实 BeanShelf 随身端跨设备 Bonjour（`_openhoyi-sync._tcp`）发现、扫码配对与双向同步；Mac MCP 客户端（Claude Desktop / Cursor / `curl`）跨设备 Bonjour（`_openhoyi-mcp._tcp`）发现、Streamable HTTP + SSE 实时遥测与 App 内提案审批。
- **M5c 真机前后台切换与远程控制**：真机锁屏/切后台时 `beginBackgroundTask` 排空停服及回前台重建监听/Bonjour；真机 HOYI 咖啡机 `sleep_coffee_machine`（空闲放行 vs 预热/萃取/告警/未确认恢复阻断）与 `disconnect_device("coffee")` 5 分钟自动重连暂停。
- **HOYI.AI 真机实网 API**：真实付费多 Provider API Key 联网对话（含 OpenAI `max_completion_tokens` 推理模型、Gemini 3/4 `thinkingLevel` 适配、DeepSeek 云端 OCR 确认条与后台自动 3 行单杯点评）。

> **安全提醒**：请勿在无人看守状态下执行萃取；初次连接真机请留在机器旁，确认温度/压力读数正常刷新并保持机身物理停水随时可操作。
