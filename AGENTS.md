# OpenHOYI iOS / iPadOS 项目协作规则（AGENTS.md）

本仓库为个人私有纯 Swift / SwiftUI 仓库（`openhoyi-ipad`），面向 **iPad（横屏桌面中控主力）+ iPhone（Universal 全适配，主力实机含 iPhone 18 Pro Max）**，采用个人 Apple ID 单 Target 自签安装。

## 1. OpenSpec（SDD）强制规范

- **先写规格再改代码**：本仓库已启用 `openspec/`（`openspec/config.yaml`）。凡涉及新增功能、修改协议/蓝牙/状态机、调整数据存储或备份 Schema、更改 `Info.plist`/权限/端口、修改工程打包签名配置、或较大 UI/布局改造，**必须先在 `openspec/changes/<change-name>/` 创建或更新 OpenSpec 变更（`proposal.md`、`design.md`、`specs/*/spec.md`、`tasks.md`）**；若为事后补录必须如实标注 `as-built`。
- **提交与合入前强门禁**：每次提交功能改动或合并分支前，必须运行：
  ```bash
  openspec validate --all --strict --no-interactive
  ```
  要求本次变更及主规格 **0 报错 0 警告**（每条 Requirement 正文简洁 `<= 500` 字符，保留 English `SHALL`/`MUST` 关键词与至少一个 `#### Scenario:`）。
- **里程碑完成及时归档**：变更验证通过后，使用 `openspec archive <change-name>` 将增量规格同步归档至 `openspec/specs/`，并确保 `openspec validate --archived --strict --no-interactive` 通过。
- **同步文档**：实现、参数、协议边界或实测结论发生变更时，顺手同步更新 `docs/`、`README.md` 与对应 OpenSpec 规格，防止文档漂移。

## 2. 上游与隐私安全红线

- **绝不向外部上游提交或推送**：本地参考仓 `../openhoyi`（`boolean93/openhoyi`）严格只读，本仓库严禁配置指向 `boolean93/openhoyi` 的 push 远端，仅推送到个人私有仓库。
- **零个人敏感信息入库**：Apple 个人 `DEVELOPMENT_TEAM`、`PRODUCT_BUNDLE_IDENTIFIER` 仅存于被 `.gitignore` 排除的 `Config/LocalSigning.xcconfig`（仓内只提交 `.example`）；咖啡机密码、DeepSeek API Key、BeanShelf HMAC 令牌、Open MCP Token 严禁入库、入日志或入备份 ZIP。
- **不接第三方埋点**：个人自用版本严禁引入腾讯云 RUM / TDEM 或其他第三方统计上报 SDK。

## 3. Universal 适配与单 Target 自签边界

- **单 Target 省自签配额**：保持单一主 App Target（`TARGETED_DEVICE_FAMILY = "1,2"`，同时支持 iPad 与 iPhone，只占 1 个免费 Apple ID App ID）；不建 Share Extension / Widget / Live Activity Target，不依赖 Associated Domains / Push / CloudKit。
- **iPad + iPhone（含 iPhone 18 Pro Max）自适应布局**：
  - 宽屏横屏（`!portrait && width >= 600pt`）使用左侧固定导航 Rail（`80..104pt`），双栏阈值 `width >= 840pt && height >= 360pt`。
  - iPhone 竖屏（如 iPhone 18 Pro Max `440×956pt`、标准窄屏 `390×844pt`）及 iPad 窄分屏使用底栏 + 单栏布局；横屏（如 `956×440pt`）遵循同一窗口尺寸策略；必须尊重顶部系统灵动岛/安全区与底部 Home Indicator 安全区，底部固定急停按钮与操作栏绝不被遮挡。
- **Mock 沙盒物理隔离**：内置 Mock 沙盒强制落盘 `Application Support/mock-sandbox/`，开启时强制断开真实 BLE、严禁写入正式目录 `live/`。

## 4. 硬件安全与 UI 不变量

- **协议与安全门禁不可降级**：仅固件 `1.1.3`–`1.1.6` 开放控制，其余只读 `UNSUPPORTED`；告警阻断掩码 `0xBFFF`（仅 `C16` 非阻断）；GATT 写回调成功不等同设备执行成功；未知写结果严禁自动重发（`ExtractionController` 停机补发规则除外）；出队前必须重算 `beforeDispatch` 并过 `OutboundWritePolicy`；持久化恢复屏障必须先落 `marker`（`F_FULLFSYNC`）再写 `record`。
- **Mock 与单测不等于真机硬件验收**：任何真实硬件控制路径必须在文档与提交记录中如实区分「单测 / Mock / 真机已验 / 待真机验收」。
- **视觉与字号底线**：4 阶段曲线色、4 实时指标色、告警红与急停红严禁随品牌色板变化；应用三档字号（`small 0.9x` / `medium 1.0x` / `large 1.1x`）独立于系统 Dynamic Type，字重仅允许 `300 / 400 / 500 / 550 / 700`；所有可点击区域实测 `>= 48×48pt`；跨页预热导航卡保持 `0pt` 几何不变式；首页锅炉调温原位回读无额外确认行/Toast；安全与阻塞提醒禁用瞬态 Toast。
