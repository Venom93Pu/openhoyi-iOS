# Change Proposal: m7-icloud-sync-and-brew-intelligence

## Why
当前 OpenHOYI iOS 已完成 iPad/iPhone 通用控制、离线备份、HOYI.AI 与 Open MCP，但在多设备日常吧台使用与深度萃取闭环上仍有四项关键痛点：
1. **iPad 与 iPhone 间数据割裂**：自签免费 Apple ID 无法使用 CloudKit/iCloud Entitlement，每次跨端同步需手动导入导出全量 ZIP。
2. **临时调参与到重停机精度受限**：日常换豆微调水温/粉液比须反复改曲线，静态重量补偿在不同流速曲线下仍有明显过冲。
3. **萃中缺少标杆参照与物理解析**：实时界面无历史标杆叠底，复盘与 AI/MCP 缺少粉饼阻力、导流度变化率、首滴与滞留等量化指标。
4. **社区互通与日常维护摩擦高**：尚不支持 Visualizer.coffee 上传、主流社区曲线导入、保养周期向导、秤低电/锅炉温稳提示及冲后快评。

## What Changes
- **模块 A（`icloud-drive-incremental-sync`）**：基于方案 A 零 Entitlement 授权目录（Security-Scoped Bookmark + `NSFileCoordinator` + `.icloud` 按需下载），实现按设备隔离写入（`devices/<deviceId>/` + `shots/<shotId>` 不可变分片 + `assets/bg-<sha256>`）的明文结构化 JSON 自动增量同步；支持 AI 纯文本与结构化提案跨设备脱敏重加密同步，严格排除全部密钥/密码/Token/本地 `devices` UUID 与 `mock-sandbox/`，并在萃中暂停写盘。
- **模块 B（`adaptive-bbw-and-oneshot-override`）**：新增首页「仅本次生效 / 同步写回模板」原地微调与默认豆粉重×粉液比算重，联动安全放宽本次 `maximumWaterMl` 上限并遵守 `1.1.4` 预热 `96°C` 上限；在 `ExtractionPolicy` 引入 `1.5–2.0s` 最小二乘流速斜率预测停机（去皮清窗、`<=6.0g` 前瞻硬钳位、保留 7s/1.5s 保护且仅限 App 与右拨杆 `slot 9`）及停泵后非阻塞只读 `3.5s` 余滴观测自学习。
- **模块 C（`ghost-shot-and-physics-diagnostics`）**：实时萃取图表新增可钉选/自动推荐的半透明 Ghost 参考曲线叠底；新增纯软件 `ShotPhysicsDiagnostics`（平滑降噪后在 `P>=1.5 bar && Q_in>=0.3 mL/s` 计算粉饼阻力、导流度、瞬态通道尖峰、连秤首滴与机+粉滞留趋势，无秤严禁伪造），并以 1:1 字段名接入历史复盘、`DomainReadOnlyQuery`、`AiPromptTemplates` 与 `OpenMcpToolRegistry`。
- **模块 D（`community-interop-and-care-guidance`）**：新增 Visualizer.coffee Shot JSON 导出与 Basic Auth 直传（凭证仅存 Keychain，Mock 零外网）；新增 Decent `.tcl`/JSON、GaggiMate JSON、Meticulous JSON 近似导入器与强制有损警告预览；新增保养周期计数与带蒸汽降温前置检查的半自动安全向导；新增秤低电（`<=20%`）、`20s` 锅炉温稳指示与冲后 3 秒快评条。

## Non-Goals / Out-of-Scope
- 不引入任何 iCloud/CloudKit Entitlement、第三方云后端、账号体系或额外同步口令加密，保持单 Target 免费个人 Apple ID 自签兼容。
- 不对左拨杆手动萃取（`slot 6/7`）下发任何停机指令，不新增未授权 BLE opcode，不绕过 `OutboundWritePolicy` 或伪造物理阀控制。
- 不在无秤记录中伪造首滴或净液重，不跨 `beverageSegmentId` 插值，不将「锅炉温稳」冒充冲煮头热透，不引入实体打印机或第三方埋点。

## Impact
- 受影响模块：`HoyiProtocol`、`HoyiSession`、`HoyiData`、`HoyiPresentation`、`HoyiBluetooth`、`HoyiAI`、`HoyiNetwork`、`HoyiApp` 及对应 SwiftPM 测试目标。
- 验证边界：核心算法、合并逻辑、安全红线与 Mock 流程由 `swift test` 与双模拟器 XCUITest 覆盖；真实 HOYI 固件 `1.1.3`–`1.1.6` 控机、自适应停机实测滞后收敛与真机 iCloud Drive 文件协调标注为「待真机验收」。
