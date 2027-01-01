<div align="center">

<img src="website/assets/brand/icon-256.png" width="96" height="96" alt="OpenHOYI App Icon" />

# OpenHOYI for iOS &amp; iPadOS

**面向 iPad 吧台与 iPhone 的原生 HOYI 咖啡机中控应用**

[![Latest Release](https://img.shields.io/badge/Release-v0.9.1-111111?style=flat-square)](https://github.com/Venom93Pu/openhoyi-iOS/releases/latest)
[![License](https://img.shields.io/badge/License-GPL--2.0-2E7D32?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS%2017%2B-0A84FF?style=flat-square)](#3-步免费自签安装)
[![Swift](https://img.shields.io/badge/Built%20with-Swift%206%20%C2%B7%20SwiftUI-F05138?style=flat-square)](#源码编译)
[![Universal](https://img.shields.io/badge/Universal-iPad%20%2B%20iPhone-B87333?style=flat-square)](#3-步免费自签安装)

**简体中文** | [English](README_EN.md) · [项目官网](https://venom93pu.github.io/openhoyi-iOS/) · [下载最新版 IPA](https://github.com/Venom93Pu/openhoyi-iOS/releases/latest) · [安全说明](SECURITY.md) · [参与贡献](CONTRIBUTING.md)

</div>

---

OpenHOYI for iOS &amp; iPadOS 是一款独立开发的纯 Swift / SwiftUI 原生客户端，把 iPad 变成吧台边清晰趁手的桌面控制台，同时也完整适配 iPhone 竖屏与横屏。一个安装包同时支持 iPad 和 iPhone，免费 Apple ID 自签只占 1 个名额；零第三方统计埋点，所有密码与 API 密钥仅保存在你的本机。

> 衷心致谢上游 Android 开源项目 [boolean93/openhoyi](https://github.com/boolean93/openhoyi)（GPL-2.0）在协议解析与产品设计上的开创性贡献。本仓库为独立原生 iOS / iPadOS 实现，**非 HOYI 官方应用，亦未获得厂商认证**。

---

## 界面预览

所有截图均由真实 App 在 iPad 横屏与 iPhone 竖屏下直接截取，完整支持 **Studio 暖白** 与 **OLED 深黑** 两套主题。

<table>
  <tr>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-home-light.webp" alt="iPad 横屏 Studio 暖白首页中控" width="100%" />
      <br />
      <sub><strong>Studio 暖白首页中控</strong> · 双点阵锅炉读数、原地调温与常用槽位</sub>
    </td>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-home-dark.webp" alt="iPad 横屏 OLED 深黑中控" width="100%" />
      <br />
      <sub><strong>OLED 深黑中控</strong> · 暗光吧台高对比仪表与常亮待机体验</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-extraction-light.webp" alt="iPad 实时萃取与参考曲线叠底" width="100%" />
      <br />
      <sub><strong>实时萃取与参考轨叠底</strong> · 压力、注水、出液流速与历史高分杯实时对照</sub>
    </td>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-curve-semantic-light.webp" alt="iPad 曲线语义向导与点图切段" width="100%" />
      <br />
      <sub><strong>曲线语义向导与点图切段</strong> · 像调风味一样搭曲线，点顶部预览图直跳对应段</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-history-physics-light.webp" alt="iPad 单杯复盘与粉饼物理诊断" width="100%" />
      <br />
      <sub><strong>单杯复盘与粉饼物理诊断</strong> · 拖动曲线看实测点位、阻力走势与通道提醒</sub>
    </td>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/ipad-ai-light.webp" alt="iPad HOYI.AI 顾问与曲线推荐" width="100%" />
      <br />
      <sub><strong>HOYI.AI 冲煮顾问与曲线推荐</strong> · 支持四大模型，按豆子起草曲线并人工确认保存</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/iphone-home-light.webp" alt="iPhone 竖屏首页中控" width="260" />
      <br />
      <sub><strong>iPhone 竖屏首页</strong> · 避开灵动岛与底部横条，单手顺手调温选豆</sub>
    </td>
    <td width="50%" align="center">
      <img src="website/assets/screenshots/iphone-extraction-light.webp" alt="iPhone 竖屏实时萃取" width="260" />
      <br />
      <sub><strong>iPhone 竖屏实时萃取</strong> · 随时盯盘看曲线，急停按钮始终固定在底部</sub>
    </td>
  </tr>
</table>

---

## 核心功能

### 顺手又踏实的原生咖啡机中控
- **清晰好读的吧台控制台**：冲煮与蒸汽锅炉温度采用大尺寸点阵显示，站在吧台旁一眼看清；首页可直接微调当次水温、按粉液比算目标液重或临时关闭到重停机，不必改乱原曲线模板。
- **把硬件安全放第一位**：仅对已核验的 **`1.1.3`–`1.1.6`** 固件开放控机，其他固件强制只读；机器报阻断告警时立刻拦截危险操作；直接拉机身物理左拨杆冲煮时自动切入只读观察，绝不误弹蓝牙停机；针对真机做了防闪退与防误触保护，放在吧台长时间挂机更踏实。
- **省心的日常照料**：自带全屏吧台待机看板、20 秒锅炉温稳提示、蓝牙秤低电提醒、带蒸汽关闭与降温检查的除垢/反冲洗向导，以及基于 Siri / 快捷指令的豆仓查询与安全休眠。

### 平滑变压曲线与零门槛向导
- **像调风味一样写曲线**：无需背参数，打开「语义向导」选好 **经典 9 bar / 模拟拉杆渐降 / 浅烘长焖高流 / 低压柔和** 四种常用风格，调好预浸、峰值与尾段衰减就能搭出可用曲线，也能随时切回专业分段精调每一段。
- **点图直接切段**：顶部平滑曲线预览图支持直接点选，点到哪一段就自动滚动定位到对应参数，改起来更直观。
- **广泛兼容社区配方**：工厂曲线与自定义曲线统一平滑绘制，支持从 **Decent / GaggiMate / Meticulous** 导入相近曲线（带明确差异提示），也兼容上游分享链接一键导入。

### 自适应预测停机与 12 类蓝牙秤
- **5 大品牌 12 类蓝牙秤即连即用**：覆盖 BOOKOO、Felicita、TIMEMORE、Acaia、DiFluid 常见型号，支持硬件去皮、软件去皮与按重停液。
- **越用越准的提前停泵与余滴终重记录**：连上蓝牙秤后，App 会结合实时出液流速预测提前停泵，并在停泵后非阻塞观察余滴滞后，既自动校准后续提前量，也将余滴落定后的真实成杯净重回写到历史曲线与 AI 复盘中（不拉长萃取时长，提前拿杯则保留拿杯前峰值）；遇到电子秤中途断开也会按保护规则及时停机。

### 实时参考曲线与粉饼物理诊断
- **萃中实时对照好杯**：开始萃取时，可自动或手动把同豆、同曲线的 5 星记录叠在实时图表底层作半透明参考轨，当下这一杯偏快还是偏慢一眼看清。
- **复盘不只看压力和重量**：历史单杯曲线支持直接横滑查看每个实测时刻的压力、注水流速、出液流速、温度与净液重；展开「粉饼物理诊断」即可看到粉饼阻力走势、导流变化、通道尖峰提醒与首滴时间，帮助定位研磨度与布粉问题。

### HOYI.AI 冲煮顾问、全模块确认卡片与高清长图分享
- **原生接入四大主流模型，深度分析不限步数**：支持 **DeepSeek 官方、OpenAI 兼容接口（含本地 Ollama）、Anthropic Claude、Google Gemini**；取消默认的分析次数和总时长上限，复杂跨杯对比与深度复盘一气呵成（随时可一键停止）；可开启冲后自动三行简评（自动跟随 App 当前中文 / English 界面语言，并在余滴落定后基于真实成杯液重生成），也能发豆袋照片或 PDF 冲煮笔记一起讨论。
- **全模块智能提案卡片，一点生效、随时撤销**：对话里可直接请 AI 帮你盘点校准豆仓余量、标记豆子喝完或恢复、切换默认豆、称豆备粉、调整曲线名称与烘焙分类、绑定快捷槽位，或批量清理无效萃取记录与旧曲线（单轮最多 6 张卡片）。常规调整支持卡片内一键生效并原位撤销，删除类操作保留红色二次确认与按条勾选；所有变更均须先查询再建议，绝不静默改写你的数据，也绝不直接控机。
- **AI 报告导出高清长图，支持与历史曲线自由组合**：每条 AI 分析都能一键排成 1080px 瓷白或深黑高清长图，按需勾选附带 6+1 萃取曲线、豆种品鉴、粉饼状态与吧台署名；在历史曲线分享页里也可以勾选附带该杯的 AI 分析报告，支持保存到相册、系统分享或复制纯文本。
- **和曲线编辑器双向配合**：在曲线编辑器里可以按当前默认豆一键请 AI 起草推荐曲线，也可以把 AI 提案带进编辑器点图微调，或者把写到一半的草稿发给 AI 复核优化。

### 局域网直连 + iCloud 云盘：跨设备无缝同步
- **同一 Wi-Fi 一键全量增量同步（免选目录、免付费账号）**：在任意一台设备上打开「作为同步主机」，另一台设备在同一 Wi-Fi 下自动发现并输入 6 位配对码（或扫码、或在主机端一键放行）即可完成配对；冲煮记录、原始采样曲线、自定义曲线与手冲序列、豆仓（含软删除状态）与默认豆、外观主题/壁纸、去图 AI 对话及独立保存的 **AI 分析报告**都会按差异自动增量同步——无需系统文件选择器，第三方重签安装也能稳定直连。
- **同时保留 iCloud 云盘文件夹同步**：使用 Xcode / AltStore / SideStore 且 iCloud 文件选择器可用的设备，仍可选择同一个 iCloud 云盘文件夹自动同步。
- **敏感信息绝不出本机**：咖啡机密码、AI 密钥、局域网配对令牌与离线模拟数据只留在各自设备的本地钥匙串里，绝不写入同步内容。同时保留完整 ZIP 备份，兼容 Android 版 OpenHOYI 双向导入导出。

### 豆仓全生命周期与咖啡生态互联
- **趁手的豆仓管理**：直观呈现每支豆子的剩余克数、可冲杯数与上次研磨度，不足一杯时暖金提醒，冲煮后自动扣豆；详情页支持手动一键「标记喝完 / 恢复在库」与安全「删除批次」（带 6 秒顶部撤销条），并支持冲完顺手打分记笔记、按关键词与评分快速筛查历史。
- **开放的咖啡生态**：支持导出或直传冲煮记录到 **Visualizer.coffee**；可在「设备」页开启局域网 **BeanShelf** 双向豆仓同步（自动同步软删除状态，不会误复活已删豆子）；也内置前台按需开启的 **Open MCP** 服务（28 项工具），方便 Mac 上的 AI 客户端按最小权限安全查询与管理你的冲煮和豆仓数据。

---

## 3 步免费自签安装

一个安装包同时支持 **iPad 和 iPhone**，使用个人免费 Apple ID 自签仅占 **1 个名额**，无需越狱，也无需付费开发者账号。

1. **下载未签名安装包**
   前往 [GitHub Releases](https://github.com/Venom93Pu/openhoyi-iOS/releases/latest) 下载最新的 `OpenHOYI-v0.9.1-unsigned.ipa`（可选配合同页 `SHA256SUMS.txt` 校验文件完整性）。
2. **使用任意自签工具安装**
   - **SideStore（推荐，日常免连电脑）**：在 iPad / iPhone 上打开 SideStore，点左上角「+」选中刚下载的 IPA 即可签名安装。
   - **AltStore**：电脑启动 AltServer 并连在同一 Wi-Fi（或 USB），在设备端用 AltStore 导入 IPA 安装。
   - **Sideloadly**：电脑端 USB 连接设备，拖入 IPA，保留默认常规安装模式并用个人 Apple ID 签名写入。
3. **信任证书并开启开发者模式**
   首次安装后，前往设备「设置 → 通用 → VPN 与设备管理」信任你的 Apple ID 证书，并确认系统「开发者模式」已打开。

> **7 天免费续签防丢数据提醒**
> - 到期打不开时，**切勿先卸载 App**（卸载会清空本地数据）；直接用同一个 Apple ID 和包名覆盖重签即可原地恢复。
> - 建议开启「局域网全量同步」或「iCloud 云盘文件夹同步」，或在「设置 → 备份与恢复」定期导出 ZIP 到「文件」App 留存。
> - 想在连真机前先试用全部界面？可在 App 内开启内置离线模拟模式，模拟数据与真实设备数据完全隔离。

---

## 源码编译

如果你习惯用 Xcode 自行编译安装：

- **环境要求**：macOS、Xcode 16+（Swift 6.0 / iOS 17+ SDK）、[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

```bash
git clone https://github.com/Venom93Pu/openhoyi-iOS.git
cd openhoyi-iOS
cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
# 在 Config/LocalSigning.xcconfig 中填入你的个人 DEVELOPMENT_TEAM 与 PRODUCT_BUNDLE_IDENTIFIER
xcodegen generate
open OpenHOYI.xcodeproj
```

- 选择 **`HoyiApp`** Scheme：连接真实 HOYI 咖啡机与蓝牙秤。
- 选择 **`OpenHOYI-Mock`** Scheme：进入离线模拟沙盒，无需真机也能完整体验与调试。

更多开发环境说明与 PR 自检命令，请查看 [CONTRIBUTING.md](CONTRIBUTING.md)。

---

## 硬件兼容与诚实验证边界

### HOYI 咖啡机固件支持

| 固件版本 | 支持状态 | 说明 |
|---|---|---|
| **`1.1.3` – `1.1.6`** | 完整控机与实时监控 | 已核验协议范围，支持温度/曲线下发、萃取控制、到重停机与保养向导 |
| 其他版本固件 | 只读观察 | 为防止未知协议差异引发风险，自动锁定只读，不开放控机指令 |

### 蓝牙电子秤兼容表（5 大品牌 12 类）

| 品牌 | 支持型号 / 协议 | 能力说明 |
|---|---|---|
| **BOOKOO** | 标准款、Ultra | 重量、流速、电量、硬件/自动去皮、按重停机 |
| **Felicita** | 标准款、旧款只读模式 | 重量、电量估算、去皮与按重停机（旧款支持软件去皮） |
| **TIMEMORE** | DOT、Basic3 Link、ESP、旧款只读 | 重量、流速、电量、去皮与按重停机（旧款支持软件去皮） |
| **Acaia** | A 系列（PROCHBT）、AP 系列（Lunar / Pearl / Pyxis） | 重量、电量、手动/自动去皮、按重停机 |
| **DiFluid** | Microbalance EE、Microbalance Ti DD | 重量、电量、去皮与按重停机 |

### 坦诚说明：模拟测试不能替代真机验收

本应用的全部核心逻辑、安全门禁与双端界面已在单元测试、隔离模拟沙盒及 iPad / iPhone 双模拟器上完整跑通。但**模拟和单元测试绝不等同于真实咖啡机验收**：

- 连接真实 HOYI 咖啡机（`1.1.3`–`1.1.6`）的实萃控机、蓝牙断线重连恢复、真实蓝牙秤去皮与预测停泵自学习、除垢降温实操；
- 跨真实 iPad / iPhone 的局域网 Wi-Fi 自动发现、6 位配对码/扫码与全量增量同步、iCloud 云盘长期增量同步，以及真实局域网 BeanShelf / Open MCP 跨机发现与连接；
- 真机 Siri / 快捷指令实测、真机震动反馈、以及使用真实付费 API Key 联网与 HOYI.AI 对话和 Visualizer.coffee 线上直传；

以上真机与实网场景均建议你在初次使用时留在咖啡机旁逐步确认，发现问题欢迎提交 [Issue](https://github.com/Venom93Pu/openhoyi-iOS/issues)。

<details>
<summary><strong>展开查看工程测试与发布审计详情（面向开发者 · v0.9.1）</strong></summary>

#### 自动测试与发布门禁实测（`v0.9.1`）

| 门禁项目 | 实测结果 |
|---|---|
| SwiftPM 全量单元测试（8 个 Target） | **607 / 607 PASS**（48 XCTest + 559 Swift Testing；覆盖协议编解码、安全状态机、12 类秤适配器、备份往返、历史净化对账、**预测停机与非阻塞余滴终重回写（含提前拿杯峰值与异常跳变防护）**、粉饼物理诊断、语义向导、**自动 AI 单杯点评与对话随 App 语言（简中/英文）自适应**、HOYI.AI 无上限深度分析与全模块 6 张确认卡片、豆仓 v4 软删除与 `BeanLifecycleOps`、iCloud / 局域网全量增量同步、BeanShelf 软删除隔离及 Open MCP 28 工具环回测试） |
| 双模拟器分片并行 Mock XCUITest（iPad Pro 11" + iPhone 18 Pro Max） | 9 类分片全量基线双端全通过；`v0.9.1` 定向复验 3 类受影响套件双端 **3 / 3 PASS**：`CoreBrewFlowUITests`（iPad 91.3s / iPhone 101.4s）、`M2BeansAndHistoryUITests`（iPad 129.0s / iPhone 101.9s）、`M5bAiWorkbenchUITests`（iPad 250.9s / iPhone 252.1s） |
| Release `arm64` SwiftUI 栈深度审计（`scripts/audit_release_stack_depth.py`） | **`RELEASE_STACK_DEPTH_AUDIT_OK`**：`115,900` 符号，`DEMANGLE_BAILOUTS = 0`，`MAX_DEMANGLED = 9,227`（`OVER_12K = 0`，低于 `< 12,000` 红线，守护真机 1 MB 主线程栈） |
| OpenSpec 严格校验 & `Info.plist` | Active **26 / 26 PASS** & Archived **24 / 24 PASS**（0 错 0 警）；`plutil -lint Config/Info.plist: OK`；零 `.entitlements` 新增 |
| 公开仓隐私与安全审计（`scripts/audit_public_safety.py`） | **0 findings**（零公司信息、零密钥、零本机绝对路径） |
| `v0.9.1` 未签名 IPA SHA-256 | `e0792eafc530fce28f2e8ac2d5702e59008383ac51b518cf06ae4e00cf1a560d` |

#### 待真机硬件与实网验收明细

- 真实 HOYI 咖啡机（`1.1.3`–`1.1.6`）执行语义向导生成的 4 套风格曲线、单次覆盖水温/目标重、预测到重停机与余滴滞后自学习、被动左拨杆观测、萃取中 BLE 重连帧边界重同步、除垢安全门禁与 20 秒锅炉温稳观察。
- 真实蓝牙秤（5 品牌 12 类）去皮确认、切秤/重连断段净液重落盘与低电提醒。
- 跨真实 iPad / iPhone 同一 Wi-Fi 下的局域网全量同步：iOS 本地网络权限弹窗、Bonjour 自动发现、6 位配对码/扫码/主机手动批准配对、DHCP 换 IP 自动刷新、大壁纸分片传输及双端冲煮自动增量同步；以及真实 iCloud Drive 选目录同步与相册权限流程。
- 真机系统 MetricKit 崩溃/退出异步投递、Siri / 快捷指令 / Action Button 进程内调用（含真机休眠门禁）、Taptic Engine 触觉手感与真机告警退场吧台看板。
- 真实局域网 BeanShelf / Open MCP 客户端联调、切后台排空停服及回前台重建。
- 真实付费多模型 API Key 联网长推理深度分析（不限工具步数）、豆仓 AI 推荐起草与复核往返、DeepSeek OCR 确认条与 Visualizer.coffee 线上直传。

</details>

---

## 开源协议、致谢与安全免责

- **开源协议**：本项目遵循 **[GNU General Public License v2.0](LICENSE)** 开源，与上游协议保持一致。
- **社区致谢**：再次感谢 [boolean93/openhoyi](https://github.com/boolean93/openhoyi) 及社区贡献者在协议探索、曲线分享格式与交互设计上的开拓。
- **硬件安全提醒**：意式咖啡机为高温高压设备，**请勿在无人看守状态下执行萃取**。使用前请先阅读 [安全说明与硬件免责（SECURITY.md）](SECURITY.md)。
