# 安全说明与硬件免责 / Security & Hardware Safety

[English](#english) · [简体中文](#简体中文)

---

## 简体中文

### 1. 物理硬件安全提示与免责声明

意式咖啡机属于**高温、高压**电器设备。使用本软件连接真实咖啡机前，请务必知悉以下安全边界：

- **切勿无人看守萃取**：执行预热、冲煮、手动控流或除垢保养时，人必须留在咖啡机旁，并确保机身物理停水开关或拉杆随时触手可及。
- **初次连接确认**：首次连接真机时，请先观察水温与压力读数是否正常刷新，再执行任何操作。
- **固件控制边界**：为降低未知协议变更带来的风险，本应用仅对已核验的 HOYI 固件 **`1.1.3`–`1.1.6`** 开放控制能力；其余版本固件强制保持只读观察模式。
- **安全门禁与被动冲煮保护**：咖啡机上报阻断性告警时，应用会立刻阻止发送控制指令；直接扳动机身物理左拨杆冲煮时，应用会自动进入只读观察状态，避免误触蓝牙停机。
- **非官方软件免责**：OpenHOYI for iOS & iPadOS 是独立开发的个人开源客户端，**非 HOYI 官方应用，亦未获得厂商授权或认证**。软件依据 [GPL-2.0](LICENSE) 协议按「现状（AS IS）」提供，不附带任何明示或默示担保，使用风险由使用者自行承担。

### 2. 隐私与本地凭证边界

- **零第三方埋点**：本应用不集成任何第三方统计分析、广告追踪、行为监控或远程崩溃上报 SDK，所有冲煮记录与配置默认仅保存在你的本机。
- **密钥与密码绝不离开本机**：咖啡机连接密码、AI 模型 API 密钥、BeanShelf 配对密钥、Open MCP 访问令牌及 Visualizer.coffee 凭证均仅存于系统本机钥匙串（Keychain），**严禁**明文写入日志、**严禁**打入 ZIP 备份包，也**严禁**写入可选的 iCloud 云盘同步文件夹。
- **零 iCloud 私有权限**：跨设备同步采用用户主动授权的 iCloud 云盘文件夹实现，不依赖苹果付费开发者账号专属的 iCloud / CloudKit 权限；跨端同步 HOYI.AI 会话时会自动剥离原图与 PDF 文件，仅同步文本与结构化记录。
- **离线模拟沙盒物理隔离**：内置模拟沙盒独立存储在隔离目录中，开启时会自动断开真实蓝牙连接，严禁向正式数据目录写入，且默认阻断外部网络上传。
- **局域网服务与 AI 控机红线**：BeanShelf 同步与 Open MCP 服务默认关闭、仅前台运行，并由一次性配对码或令牌保护；HOYI.AI 与 Open MCP 均遵循只读与人工确认原则，绝不自动启动加热、开始萃取或修改咖啡机硬件参数。

### 3. 负责任地反馈安全问题

如果你发现了潜在的安全漏洞、凭证泄露风险或硬件控制安全缺陷：

- **私密上报（推荐）**：请通过 [GitHub Security Advisories](https://github.com/Venom93Pu/openhoyi-iOS/security/advisories/new) 私下提交报告，避免在公开 Issue 中披露可被利用的细节。
- **一般非敏感问题**：如仅为常规功能异常或使用疑问，请使用 [GitHub Issues](https://github.com/Venom93Pu/openhoyi-iOS/issues) 反馈。
- **建议附带的信息**：App 版本号、iOS / iPadOS 版本、HOYI 固件版本、复现步骤以及脱敏后的日志（提交前请务必确认已移除任何真实的 API Key、访问令牌或咖啡机密码）。

---

## English

### 1. Physical Hardware Safety & Disclaimer

Espresso machines operate under **high temperature and high pressure**. Before connecting this app to a real machine, please read and follow these boundaries:

- **Never brew unattended**: Always stay beside the machine while preheating, pulling shots, or running descaling/backflush routines, and keep the machine's physical stop switch or brew lever within immediate reach.
- **Verify live readings first**: On your first real-machine connection, confirm that boiler temperatures and pressure readings refresh normally before issuing any command.
- **Firmware control boundary**: Machine control is enabled **only** for verified HOYI firmware versions **`1.1.3`–`1.1.6`**. All other firmware versions remain strictly read-only.
- **Built-in safety guards**: Blocking machine alarms immediately halt control commands. Manual brewing initiated via the physical left brew lever switches the app to read-only observation mode so no misleading Bluetooth stop action is shown.
- **Unofficial software disclaimer**: OpenHOYI for iOS & iPadOS is an independent personal open-source project. It is **not an official HOYI application** and is **not certified or endorsed by the manufacturer**. This software is provided **"AS IS"** without warranty of any kind under the [GPL-2.0](LICENSE) license; you assume full responsibility for safe hardware operation.

### 2. Privacy & Credential Boundaries

- **Zero third-party telemetry**: No third-party analytics, ad trackers, or remote crash-reporting SDKs are included. All brewing data stays on your device by default.
- **Credentials never leave your device**: Machine passwords, AI provider API keys, BeanShelf pairing secrets, Open MCP access tokens, and Visualizer.coffee credentials are stored strictly in the local iOS/iPadOS Keychain. They are **never** logged in plaintext, **never** exported into backup ZIPs, and **never** written to optional iCloud Drive sync folders.
- **No iCloud / CloudKit entitlements**: Optional multi-device sync works through a user-selected iCloud Drive folder with no paid developer entitlements required. Raw images and PDF attachments in HOYI.AI chats are stripped before syncing across devices.
- **Isolated offline Mock sandbox**: The built-in Mock mode uses a physically separate local directory, disconnects real Bluetooth peripherals, never writes to live user data, and blocks external uploads.
- **LAN services & AI boundaries**: Local network features (BeanShelf sync and Open MCP) are opt-in, foreground-only, and gated by pairing PINs or one-time tokens. Neither HOYI.AI nor Open MCP can silently heat the machine, start/stop brewing, or overwrite saved recipes without explicit user confirmation.

### 3. Reporting a Vulnerability

If you discover a security vulnerability, credential exposure, or hardware-safety bug:

- **Private disclosure (preferred)**: Report it privately via [GitHub Security Advisories](https://github.com/Venom93Pu/openhoyi-iOS/security/advisories/new). Please do not post exploit details or sensitive tokens in public Issues.
- **Non-sensitive bugs & feedback**: Open a standard [GitHub Issue](https://github.com/Venom93Pu/openhoyi-iOS/issues).
- **Helpful details to include**: App version, iOS/iPadOS version, HOYI firmware version, clear reproduction steps, and redacted logs (always double-check that no API keys, tokens, or machine passwords are included).
