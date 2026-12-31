# 贡献指南 / Contributing Guide

[English](#english) · [简体中文](#简体中文)

---

## 简体中文

感谢你关注并参与 OpenHOYI for iOS & iPadOS！本仓库是一个独立维护的原生 Swift / SwiftUI 开源客户端，采用 [GPL-2.0](LICENSE) 协议，衷心致谢上游 Android 项目 [boolean93/openhoyi](https://github.com/boolean93/openhoyi)。

### 1. 贡献边界与基本原则

- **只接受面向本独立原生 Swift 实现的贡献**：本仓库不代理上游 Android 仓库的改动，也严禁向 `boolean93/openhoyi` 推送代码或配置指向它的 push remote。
- **硬件安全底线不可降级**：严禁放宽固件 `1.1.3`–`1.1.6` 控制门禁、机器告警阻断、被动左拨杆只读保护或无确认静默写盘限制。
- **严禁提交任何敏感信息**：切勿提交 `Config/LocalSigning.xcconfig`、个人 Apple Team ID、证书/描述文件、API 密钥、密码、公司内部信息、本机绝对路径、`build/` 或生成的 `OpenHOYI.xcodeproj`。
- **使用干净的个人 Git 身份**：本仓库安全审计脚本要求本地提交使用 GitHub noreply 邮箱，建议在克隆后先执行：
  ```bash
  git config --local user.name "<你的 GitHub 用户名>"
  git config --local user.email "<你的 GitHub 用户名>@users.noreply.github.com"
  ```
- **诚实标注验证范围**：Mock 沙盒与单元测试不能替代真实咖啡机验收，PR 说明中请如实写明哪些已通过单测/模拟器验证、哪些仍需真机验证。

### 2. 开发环境要求

- macOS 与 **Xcode 16+**（含 Swift 6.0 工具链与 iOS / iPadOS 17.0+ SDK）
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)**（`>= 2.38.0`，可通过 `brew install xcodegen` 安装）
- **Node.js 22+** 与 **[OpenSpec CLI](https://github.com/Fission-AI/OpenSpec)**（用于规格校验，支持 `npx -y @fission-ai/openspec@1.11.0`）
- **Python 3**（用于运行安全审计与真机栈深度审计脚本）

### 3. 本地配置与离线 Mock 调试

1. **复制个人签名配置**（该文件已被 `.gitignore` 忽略，不会被提交）：
   ```bash
   cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
   ```
   编辑 `Config/LocalSigning.xcconfig`，填入你自己的 `DEVELOPMENT_TEAM` 和 `PRODUCT_BUNDLE_IDENTIFIER`。

2. **生成 Xcode 工程**：
   ```bash
   xcodegen generate
   open OpenHOYI.xcodeproj
   ```
   > 每次在 `Sources/HoyiApp/` 或 `UITests/HoyiAppUITests/` 中新增、删除或移动 `.swift` 文件后，都需要重新运行 `xcodegen generate`。

3. **使用 `OpenHOYI-Mock` 离线沙盒调试**：
   - 在 Xcode 顶部 Scheme 选择 **`OpenHOYI-Mock`**，无需真实咖啡机或蓝牙秤即可完整调试 UI、变压曲线、复盘与 AI 交互。
   - 模拟数据物理隔离保存在 `mock-sandbox/`，零真实蓝牙通信，零付费 API 请求，不会影响 `live/` 正式数据。
   - 需要连接真机调试时，切换回 **`HoyiApp`** Scheme。

### 4. 规格先行（OpenSpec）与代码约定

- 凡涉及新增功能、协议/状态机调整、数据结构变更或较大布局改动，请先在 `openspec/changes/<change-name>/` 编写变更规格再修改代码，详见仓库内 `AGENTS.md`。
- 保持单 Target Universal 架构（`iPad + iPhone` 共占 1 个免费 App ID），不引入第三方埋点 SDK，不新增付费开发者专属的 iCloud / Extension 权限。
- 面向用户的界面文案与文档请保持自然、简短、对人友好，避免暴露协议字节码或内部工程代号。

### 5. 提交 PR 前必跑的自检命令

在发起 Pull Request 前，请在仓库根目录依次执行以下检查并确保全部通过：

```bash
# 1. 同步 Xcode 工程配置（若改动了 App / UITest 文件结构）
xcodegen generate

# 2. 运行全部 SwiftPM 单元测试
swift test --no-parallel

# 3. 校验 OpenSpec 规格（要求 0 报错 0 警告）
openspec validate --all --strict --no-interactive

# 4. 改动 SwiftUI 视图结构或准备发布包时，验证 Release arm64 栈深度（防真机 1 MB 主线程栈闪退）
python3 scripts/audit_release_stack_depth.py

# 5. 运行公开仓安全与隐私审计（要求 0 findings）
python3 scripts/audit_public_safety.py
```

如改动了核心界面交互，建议额外运行定向双模拟器 UI 测试（1–3 分钟即可完成，无需每次跑全量）：

```bash
bash scripts/run_dual_sim_uitests.sh --suite CoreBrewFlowUITests
```

---

## English

Thank you for contributing to OpenHOYI for iOS & iPadOS! This repository is an independently maintained native Swift / SwiftUI client licensed under [GPL-2.0](LICENSE), building with gratitude on the protocol research and design pioneer work of upstream [boolean93/openhoyi](https://github.com/boolean93/openhoyi).

### 1. Scope & Ground Rules

- **Native Swift implementation only**: Contributions should target this independent iOS / iPadOS codebase. Never configure push remotes targeting upstream `boolean93/openhoyi`.
- **Hardware safety is non-negotiable**: Never weaken the `1.1.3`–`1.1.6` firmware control gate, alarm blocking, read-only passive physical lever protection, or explicit-confirmation rules for AI/MCP proposals.
- **No secrets or generated build artifacts**: Never commit `Config/LocalSigning.xcconfig`, Apple Team IDs, provisioning profiles, API keys, passwords, proprietary/employer data, local absolute paths, `build/`, or `OpenHOYI.xcodeproj`.
- **Clean local Git identity**: The repository safety audit checks commit author/committer emails for clean GitHub noreply addresses. Configure them locally after cloning:
  ```bash
  git config --local user.name "<your-github-username>"
  git config --local user.email "<your-github-username>@users.noreply.github.com"
  ```
- **Be honest about verification boundaries**: Unit tests and Mock runs do not replace physical machine testing. Clearly note in your PR what was verified in tests/simulators versus on real hardware.

### 2. Prerequisites

- macOS with **Xcode 16+** (Swift 6.0 toolchain, iOS / iPadOS 17.0+ SDK)
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`>= 2.38.0`, e.g. `brew install xcodegen`)
- **Node.js 22+** and **[OpenSpec CLI](https://github.com/Fission-AI/OpenSpec)** (or `npx -y @fission-ai/openspec@1.11.0`)
- **Python 3** (for public safety and Release stack-depth audit scripts)

### 3. Local Setup & Offline Mock Debugging

1. **Create your local signing config** (gitignored):
   ```bash
   cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
   ```
   Fill in your personal `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER`.

2. **Generate and open the Xcode project**:
   ```bash
   xcodegen generate
   open OpenHOYI.xcodeproj
   ```
   > Re-run `xcodegen generate` whenever you add, remove, or move `.swift` files under `Sources/HoyiApp/` or `UITests/HoyiAppUITests/`.

3. **Develop offline with `OpenHOYI-Mock`**:
   - Select the **`OpenHOYI-Mock`** scheme in Xcode to test UI flows, curves, review charts, and AI handoffs without physical hardware.
   - Mock data lives in a physically isolated `mock-sandbox/` folder with zero real Bluetooth traffic and zero live API calls.
   - Switch to the **`HoyiApp`** scheme when testing against a physical HOYI machine.

### 4. Spec-Driven Workflow & Architecture Boundaries

- For new features, protocol/state-machine changes, schema changes, or major UI refactors, author or update a change under `openspec/changes/<change-name>/` first (see `AGENTS.md`).
- Keep the app Universal inside a single app target (consuming only 1 free Apple ID App ID), with zero third-party telemetry SDKs and no paid-only iCloud/Extension entitlements.
- Keep user-facing copy clear, warm, and jargon-free in both Simplified Chinese and English.

### 5. Pre-PR Checklist

Run these checks from the repository root before opening a Pull Request:

```bash
# 1. Regenerate Xcode project if Swift files were added or moved
xcodegen generate

# 2. Run all SwiftPM unit tests
swift test --no-parallel

# 3. Validate OpenSpec specifications (must pass with 0 errors and 0 warnings)
openspec validate --all --strict --no-interactive

# 4. Audit Release arm64 SwiftUI stack depth (required for SwiftUI view/layout changes)
python3 scripts/audit_release_stack_depth.py

# 5. Run public safety & privacy audit (must report 0 findings)
python3 scripts/audit_public_safety.py
```

For UI flow changes, also run targeted dual-simulator UI tests (typically 1–3 minutes):

```bash
bash scripts/run_dual_sim_uitests.sh --suite CoreBrewFlowUITests
```
