<div align="center">

<img src="website/assets/brand/icon-256.png" width="96" height="96" alt="OpenHOYI App Icon" />

# OpenHOYI for iOS &amp; iPadOS

**面向 iPad 吧台与 iPhone 的原生 HOYI 咖啡机中控应用**

[![Latest Release](https://img.shields.io/badge/Release-v0.15.1-111111?style=flat-square)](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.15.1)
[![License](https://img.shields.io/badge/License-GPL--2.0-2E7D32?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS%2017%2B-0A84FF?style=flat-square)](#3-步免费自签安装)
[![Swift](https://img.shields.io/badge/Built%20with-Swift%206%20%C2%B7%20SwiftUI-F05138?style=flat-square)](#源码编译)
[![Universal](https://img.shields.io/badge/Universal-iPad%20%2B%20iPhone-B87333?style=flat-square)](#3-步免费自签安装)

**简体中文** | [English](README_EN.md) · [项目官网](https://venom93pu.github.io/openhoyi-iOS/) · [下载最新版 IPA](https://github.com/Venom93Pu/openhoyi-iOS/releases/latest) · [安全说明](SECURITY.md) · [参与贡献](CONTRIBUTING.md)

</div>

---

OpenHOYI for iOS &amp; iPadOS 是一款独立开发的纯 Swift / SwiftUI 原生客户端，把 iPad 变成吧台边清晰趁手的桌面控制台，同时也完整适配 iPhone 竖屏与横屏。一个安装包同时支持 iPad 和 iPhone，免费 Apple ID 自签只占 1 个名额；零第三方统计埋点，咖啡机密码与 API 密钥默认仅保存在你的本机。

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
- **清晰好读的吧台控制台**：冲煮与蒸汽锅炉温度采用大尺寸点阵显示，站在吧台旁一眼看清；首页顶部提供轻巧无框的「豆单」快捷入口，也可直接微调当次水温、按粉液比算目标液重、单杯覆写高级曲线末段目标液重或临时关闭到重停机，不必改乱原曲线模板。
- **自学习预热倒计时与后台就绪提醒**：冷机开机后自动学习机器在各温区的升温速率，稳定估算剩余预热时间，并可按需衔接冲煮头热透计时（不把锅炉温度伪装成冲煮头实测温）。首次就绪时前台轻音播报、切到后台或锁屏也会推送本地通知（全程去重，日常 `±1°C` 微调不反复打扰，开启提醒时才询问系统通知权限）。
- **OLED 护眼暗屏与放杯唤醒**：全屏吧台待机看板闲置后可自动切入纯黑 5×7 LED 点阵护眼暗屏（关闭熄灭底点并定时微移防烧屏，退出时安全恢复原屏幕亮度）。轻点屏幕先回明亮看板查看细节；把杯子稳稳放上蓝牙秤则直接退出看板进入备萃，出现机器阻断告警瞬间全亮退出。
- **把硬件安全放第一位**：仅对已核验的 **`1.1.3`–`1.1.6`** 固件开放控机，其他固件强制只读；机器报阻断告警时立刻拦截危险操作；直接拉机身物理左拨杆冲煮时自动切入只读观察，绝不误弹蓝牙停机；内置无秤启动拦截与萃中断秤急停保护，针对真机做了防闪退与防误触保护，放在吧台长时间挂机更踏实。
- **清晰的 5 分组设置中心**：将设置页收敛为「外观与显示 / 吧台与音效 / HOYI.AI 顾问 / 同步与备份 / 系统与诊断」5 个分组（宽屏采用 `268pt` 左侧目录边栏 + 单组详情，窄屏采用分组目录 + 二级导航页），并把预热风铃、听音辨萃与出杯鼓励三路试听统一收口在同一面板。
- **省心的日常照料**：20 秒锅炉温稳提示、蓝牙秤低电提醒、带蒸汽关闭与降温检查的除垢/反冲洗向导，以及基于 Siri / 快捷指令的豆仓查询与安全休眠。

### 1–20 段液重优先高级曲线与更清晰的好用编辑器
- **突破 4 段限制的高级曲线**：支持 1–20 段液重优先编排，在同一条曲线里自由混搭**恒压、跟随、控流与中途停泵闷蒸**，并按实时杯重（g）、时间（s）或水量（mL）自动推进切段；内置 4 套开箱即用的只读高级模板，支持传统曲线无损升级为高级曲线、带差异提示的降级互转，以及曲线库「高级」分类与「仅我的自建」筛选。
- **更自然直观的编辑体验与一键套用模板**：顶栏统一提供 `传统 | 高级` 切换胶囊，编辑器内即可通过「套用模板」一键载入 4 套内置高级模板（带确认防误覆写）与查看「仅 App」说明；2×2 概要格一眼看清温度、段数、切段方式与本杯目标，每个动作自带一句自然释义，明确区分中间段切段与末段停机条件；每段安全超时与水量上限默认收折为单行「安全兜底」（携带末段液重补偿时自动展开），底部提供「保存」与「保存并使用 →」一步启用。
- **像调风味一样写曲线**：无需背参数，打开「语义向导」选好 **经典 9 bar / 模拟拉杆渐降 / 浅烘长焖高流 / 低压柔和** 四种常用风格，调好预浸、峰值与尾段衰减就能搭出可用曲线，也能随时切回专业分段精调每一段。
- **点图直接切段**：顶部平滑曲线预览图支持直接点选，点到哪一段就自动滚动定位到对应参数，改起来更直观；编辑器已禁用误触下拉关窗，横屏上下滚动不再误丢草稿。
- **Share v3 与广泛社区兼容**：工厂曲线、传统自建与 1–20 段高级曲线统一平滑绘制，升级至 **Share v3** 分享码与二维码（内置网页配方解析页可在浏览器本地直接预览 1–20 段高级曲线并一键导入 App），同时支持从 **Decent / GaggiMate / Meticulous** 近似导入曲线。

### 听音辨萃、自适应预测停机与 12 类蓝牙秤
- **听音辨萃（三档纯内存声学与触觉雷达 + 静音键可靠试听）**：拉萃时把目光留给无底手柄液柱，不必一直盯屏幕。内置纯内存合成轻音通过共享音频会话协调器统一以 `.playback` 合法混音/闪避播放（修复静音键下试听无声与旧版鼓励音效 `OSStatus -50` 问题），补齐 `35 ms` DAC 唤醒前导与温润双音预热风铃；支持在「设置 → 吧台与音效」一键试听预热提醒、听音辨萃（首滴 → 换段 → 收尾）与出杯鼓励音效，实时显示播放态、跨路互斥，并在硬件媒体音量 `< 3%` 时温和提示。萃取页顶栏仍可一键切换「关键节点（默认）/ 完整监听 / 关闭」，手冲序列自动静音。
- **5 大品牌 12 类蓝牙秤即连即用**：覆盖 BOOKOO、Felicita、TIMEMORE、Acaia、DiFluid 常见型号，支持硬件去皮、软件去皮与按重停液。
- **越用越准的提前停泵与余滴终重记录**：连上蓝牙秤后，App 会结合实时出液流速预测提前停泵，并在停泵后非阻塞观察余滴滞后，既自动校准后续提前量，也将余滴落定后的真实成杯净重回写到历史曲线与 AI 复盘中（不拉长萃取时长，提前拿杯则保留拿杯前峰值）；高级曲线运行中遇到未连秤自动拦截，电子秤中途断开或心跳超时则立即触发保护停机。

### 硬核萃取实验台（v0.13.0）：神杯克隆、控变量盲测与 P–Q 相平面
- **左拨杆神杯一键拟合克隆为 1–20 段高级曲线**：在历史详情点击「克隆为高级曲线」，可将任意含有效采样的好喝单杯（尤其物理左拨杆手拉杯）确定性拟合为合法的 Schema 4 高级自动曲线；支持「精简（3–4 段）/ 均衡（5–8 段，默认）/ 精细（最多 16 段）」三档实时切换，自动将低流静置识别为停泵闷蒸、同屏叠加对比原始实测与拟合曲线并展示压力偏差 RMSE 与反推水温，无秤历史杯自动诚实降级为注水量/时长切段，确认后一键带入高级曲线编辑器微调保存。
- **控变量防剧透盲测实验台**：从历史顶栏次级入口打开独立全屏实验台（保持 5 分组设置零膨胀、不增第 6 导航栏），支持「现场顺序盲测」与「历史挑杯盲评」双模式，选定单一变量（研磨度 / 冲煮水温 / 曲线配方 / 粉水比）对 2–3 杯进行随机打乱与全程防剧透遮蔽；喝完打分写「个人盲测速记」并勾选最偏好的一杯后揭晓真相，实验档案与各杯指标快照独立隔离落盘（不怕 30 天历史滚动裁剪），可选幂等回写豆单冲煮笔记与各杯品鉴日志，并支持在结果卡一键请 HOYI.AI 深度解读。
- **视频双向联动 P–Q 相平面与 0–100 复现度评分**：历史详情主图新增「时间轴 / P–Q 相平面」极简切换，展示压力–进水流速力学闭环、等阻力参考线与通道尖峰，并与无底手柄录像共享双向游标联动；双杯对比新增全宽 A/B 相平面叠加。复现度评分优先以已钉选的同曲线 Ghost 标杆为基准（其次取同豆同曲线近 5 杯中位基线，冷启动样本不足时诚实提示「待建立基准」绝不编分），输出预浸泡、峰值压力、阻力稳定度与收液流速/耗时 4 项漂移归因，并 1:1 暴露给 HOYI.AI 复盘引用。

### 实时参考曲线、切段竖线与粉饼物理诊断
- **萃中实时对照好杯与切段标记**：开始萃取时，可自动或手动把同豆、同曲线的 5 星记录叠在实时图表底层作半透明参考轨，当下这一杯偏快还是偏慢一眼看清；执行高级曲线时在实时图表、历史回放、双杯对比与分享长图上自动标注每段切段竖线，导出 CSV 自动按需扩展净液重、阶段编号与拨杆开度列。
- **复盘不只看压力和重量**：历史单杯曲线支持直接横滑查看每个实测时刻的压力、注水流速、出液流速、温度与净液重；展开「粉饼物理诊断」即可看到粉饼阻力走势、导流变化、通道尖峰提醒与首滴时间，帮助定位研磨度与布粉问题。

### 无底手柄萃取录拍、无线镜头伴侣与 AI 视觉复盘
- **多来源静默无声录拍（零音频权限、零控机干扰）**：在「设备 → 镜头」里按需开启本机摄像头（支持 iPhone / iPad 内置镜头与 iPadOS 17+ 外接 USB-C UVC 摄像头）、无线镜头伴侣，或接入遵循开放局域网协议（`OpenHOYI Shot Camera v1`）的 ESP32-CAM / 树莓派等开源开发摄像头。萃取开始自动启停无声录拍并覆盖停泵后余滴尾段，任何相机或网络异常绝不阻塞蓝牙控机与急停。
- **iPad 中控 + iPhone 无线镜头伴侣**：另一台 iPhone 进入全屏「镜头伴侣」界面即可自动暂停本机蓝牙防抢连、通过同一 Wi-Fi（6 位配对码或扫码）接受 iPad 触发录拍并分片回传，且仅停留在全屏伴侣页时允许拍摄与抓拍，杜绝后台静默拍摄。
- **历史曲线 ↔ 视频精对齐、点选记忆液柱 ROI 与复盘影像工作室（v0.15.0）**：录制源头保持多样本 `GET /v1/camera/time` 最小 RTT 时钟标定、`/stop` 首帧补传与 `CMSampleBuffer` 硬件 PTS 扣除；纯本地离线视觉自动对齐在 `v0.15.0` 升级为 `48×48` 紧凑 Top-16 延迟基线模式，并支持在免滚屏「同屏校准」工作台轻点粉碗液柱锁定并按镜头来源记忆 `16×16` 局部高精 ROI（经旋转与黑边精确逆映射，机位移动自动回退全帧），已硬件标定片段收紧物理因果窗（`±2.0s` / `[-1.0s, +3.5s]`）与强边缘相关门禁，同时为 DiFluid 等仅报克重蓝牙秤按净液重求导绘制出液迷你曲线。新增纯离线复盘时刻提取器，在历史视频时间轴渲染可点击 AI 锚点图钉与 `±1.2s` 底部实时诊断字幕；HOYI.AI 与历史复盘卡片内嵌无底证据缩略条，点选即原位弹出 `0.5× ±2.0s` 循环慢放复核弹窗，支持 1-tap 可缩放 3×3 关键帧/照片灯箱、一键无损 90° 旋转及防备份滚动缓存（30 段 / 1 GiB，30 天历史期内收藏防淘汰）。
- **全模型通用的 AI 视觉复盘与统一入口**：在「设置 → HOYI.AI 顾问」一站式管理模型视觉能力标识、自动三行点评总开关、视觉快评子开关（保留 Keychain Grant v2 独立隐私确认并在切换模型服务商、接口地址或密钥后自动重置）以及全 App 唯一的深度复盘无底关键帧开关（可一键直达「设备 → 镜头」）。历史详情页收口为唯一动态复盘主按钮与真实数据来源徽章（`曲线 + 无底画面` / `仅曲线`），自动按本杯遥测节点与通道峰值抽帧生成去 EXIF 的 3×3 关键帧时间轴拼图（外加异常特写，未校准片段诚实仅标视频自身秒数），通配 DeepSeek Flash / OpenAI / Claude / Gemini 四协议；手写打星条更名为「个人冲后速记」，与 AI 自动点评彻底区分。

### HOYI.AI 冲煮顾问、Tool Harness 2.0、单杯独立会话与高清长图分享
- **Tool Harness 2.0 与单杯独立加密会话跨端同步（v0.15.0）**：原生支持 **DeepSeek 官方、OpenAI 兼容与原生 Responses API（含本地 Ollama，支持无状态加密推理链同轮回传）、Anthropic Claude、Google Gemini**。`v0.15.0` 新增单次汇总只读工具 `shot_review_dossier`（24 项本地工具 / 25 项 DeepSeek 工具，一次返回单杯元数据、紧凑 8 列遥测 `< 14 KiB`、物理诊断、一致性评分、曲线配方、豆档、机况与已标定视频秒数并自动登记已读 ID）、连续只读工具批量并发执行（提案工具保持严格串行）、`extraction_history` 将 `<= 0` 时间戳过滤归零为 `nil`（修复严格模式填 0 返空）及精简系统提示词；每杯萃取拥有独立加密会话槽（绑定单杯 AAD、删杯级联清理），支持气泡内查看缩放本地与同步图证，并通过局域网 / iCloud Drive / 原生私有 iCloud 同步单杯独立会话（含墓碑与接收端本地重加密）及去 EXIF 有界 JPEG 预览图（受单文件预算严格约束），同时延续关窗后台流式运行、零抖动未读状态点与系统有界后台保活。
- **全模块智能提案卡片，一点生效、随时撤销**：对话里可直接请 AI 帮你盘点校准豆仓余量、标记豆子喝完或恢复、切换默认豆、称豆备粉、调整曲线名称与烘焙分类、绑定快捷槽位（含内置高级模板），或批量清理无效萃取记录与旧曲线（单轮最多 6 张卡片）。常规调整支持卡片内一键生效并原位撤销，删除类操作保留红色二次确认与按条勾选；所有变更均须先查询再建议，绝不静默改写你的数据，也绝不直接控机。
- **历史页内原生 Markdown 报告阅读器与 4 格无底关键帧长图（v0.15.0）**：历史详情页「已保存的 AI 分析报告」升级为页内可展开原生 Markdown 阅读器（支持可选中文字、表格与无底证据缩略条，无 API 密钥亦可离线阅读），清晰分离「展开/收起」「继续本杯对话」「导出长图」三动作；导出 1080px 瓷白或深黑高清长图时，关联萃取具备就绪本地录像时默认勾选附带最多 4 张校准正向无底关键帧，与 6+1 萃取曲线、豆种品鉴、粉饼状态和吧台署名自由组合（总高严格限制 `<= 16000px`），支持保存相册、系统分享或复制纯文本。
- **长对话弹性上下文防死锁与自然语言回复（v0.15.1）**：对齐上游 PR `#389`，长对话触发摘要压缩时放宽输出上限至 `4,096` tokens、读超时 `60s` / 总超时 `90s` 并补齐三阶段渐进瘦身与句/行界安全截断；软阈值摘要偶发失败改为静默跳过加冷却（至少 3 轮或净增 20K tokens）不中断当前问答，超硬上限则静默本地滑窗裁切最早协议轮次并 100% 保留界面可见聊天记录，仅鉴权/额度/密钥变更与单条超大输入原样报错；后台压缩复用正常思考态不再弹出技术提示，中英系统提示词同时禁止在回复中直接露出内部字段名与工具标识。
- **和曲线编辑器双向配合**：在曲线编辑器里可以按当前默认豆一键请 AI 起草推荐曲线，也可以把 AI 提案带进编辑器点图微调，或者把写到一半的草稿发给 AI 复核优化。

### 局域网直连 + 原生私有 iCloud 与 CoffeeHub 生态桥接（v0.15.0 增强）
- **同一 Wi-Fi 一键全量增量同步（免选目录、免费自签零回归）**：在任意一台设备上打开「作为同步主机」，另一台设备在同一 Wi-Fi 下自动发现并输入 6 位配对码（或扫码、或在主机端一键放行）即可完成配对；冲煮记录、原始采样曲线与高级曲线切段标记、传统与 1–20 段自定义曲线、手冲序列、豆仓（含软删除状态与冻结暂停养豆状态）与默认豆、外观主题/壁纸、全局与**单杯独立 AI 会话**、去 EXIF 有界 **AI 图证预览**以及独立保存的 **AI 分析报告**都会按差异自动增量同步——无需系统文件选择器，免费 Apple ID 与第三方重签安装均零回归，且向后兼容旧版设备；原始 MP4 录像（`shot_media/`）、未压缩提示词原图、咖啡机密码与配对令牌永不出本机。
- **原生私有 iCloud 容器与 `coffee-hub/v1/` 生态双向桥接（付费签名自动解锁）**：默认构建零付费 Entitlements、保持与免费自签完全兼容；当使用付费 Apple Developer 账号按 [`Config/OpenHOYI.entitlements.example`](Config/OpenHOYI.entitlements.example) 配置本地签名后，自动启用原生私有隐藏 iCloud 容器（`NSUbiquitousContainerIsDocumentScopePublic = false`，不在系统「文件」App 暴露内部文件），与兼容 `coffee-hub/v1/` 协议的豆仓伴侣应用双向同步豆单、**冻结暂停养豆计时**（按累计冻结天数精确扣除静置天数）、冲煮扣豆账本与评星笔记；豆子详情与 HOYI.AI / Open MCP 只读自动呈现 **RoastSee Fusion** 烘焙分析与 **Kaffelogic Nano 7** 烘焙曲线摘要，并支持闲置安全门禁下的 `openhoyi://brew` ↔ `beanhub://bean` 双向深链跳转（萃取/预热中安全拒绝自动切换）。
- **可选共享 iCloud 钥匙串同步 AI 配置（默认关闭）**：付费签名构建可在「设置 → HOYI.AI 顾问」中按需开启同账号 iPad / iPhone 间的共享 AI 配置与密钥同步（绝不写入明文云盘或 ZIP 备份），更新或合并密钥时自动刷新视觉授权版本（Keychain Grant v2）防静默沿用；咖啡机密码、局域网配对令牌与离线模拟数据始终严格留在本机。
- **保留 iCloud 云盘文件夹同步与 Android 兼容备份**：使用免费 Apple ID 且系统文件选择器可用的设备，仍可选择同一个 iCloud 云盘文件夹自动同步；同时保留完整 ZIP 备份（含切段标记旁路文件），兼容 Android 版 OpenHOYI 双向导入导出。

### 首页豆单、智能研磨度推荐与咖啡生态互联
- **首页无框「豆单」与历史研磨度推荐**：在首页点「豆单」即可浏览今日在喝豆款；App 会按你近期真实冲煮记录与评分衰减加权自动推算每支豆的参考研磨度（意式与手冲各自独立统计、压制低分异常杯，并展示最近一次记下的微调笔记），尚无记录时自动回退建豆页填写的「起始参考研磨度」，也可在豆单管理里自由开关正面卡片的研磨度显示。
- **趁手的豆仓管理**：直观呈现每支豆子的剩余克数、可冲杯数与参考研磨度，不足一杯时暖金提醒，冲煮后自动扣豆；详情页支持手动一键「标记喝完 / 恢复在库」与安全「删除批次」（带 6 秒顶部撤销条），并支持冲完顺手打分记笔记、按关键词与评分快速筛查历史。
- **开放的咖啡生态**：支持导出或直传冲煮记录到 **Visualizer.coffee**；可在「设备」页开启局域网 **BeanShelf** 双向豆仓同步（自动同步软删除状态，不会误复活已删豆子）；也内置前台按需开启的 **Open MCP** 服务（28 项工具，已同步支持 1–20 段高级曲线、内置高级模板与防降级校验），方便 Mac 上的 AI 客户端按最小权限安全查询与管理你的冲煮和豆仓数据。

---

## 3 步免费自签安装

一个安装包同时支持 **iPad 和 iPhone**，使用个人免费 Apple ID 自签仅占 **1 个名额**，无需越狱，也无需付费开发者账号。

1. **下载未签名安装包**
   前往 [GitHub Releases（v0.15.1）](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.15.1) 下载 [`OpenHOYI-v0.15.1-unsigned.ipa`](https://github.com/Venom93Pu/openhoyi-iOS/releases/download/v0.15.1/OpenHOYI-v0.15.1-unsigned.ipa)（可选配合同页 `SHA256SUMS.txt` 校验文件完整性）。
2. **使用任意自签工具安装**
   - **SideStore（推荐，日常免连电脑）**：在 iPad / iPhone 上打开 SideStore，点左上角「+」选中刚下载的 IPA 即可签名安装。
   - **AltStore**：电脑启动 AltServer 并连在同一 Wi-Fi（或 USB），在设备端用 AltStore 导入 IPA 安装。
   - **Sideloadly**：电脑端 USB 连接设备，拖入 IPA，保留默认常规安装模式并用个人 Apple ID 签名写入。
3. **信任证书并开启开发者模式**
   首次安装后，前往设备「设置 → 通用 → VPN 与设备管理」信任你的 Apple ID 证书，并确认系统「开发者模式」已打开。

> **7 天免费续签防丢数据提醒**
> - 到期打不开时，**切勿先卸载 App**（卸载会清空本地数据）；直接用同一个 Apple ID 和包名覆盖重签即可原地恢复。
> - 建议开启「局域网全量同步」或「iCloud 云盘文件夹同步」，或在「设置 → 同步与备份」定期导出 ZIP 到「文件」App 留存。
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

本应用的全部核心逻辑、安全门禁与双端界面已在单元测试、隔离模拟沙盒及 iPad / iPhone 双模拟器上完整跑通（**单测 / Mock / 模拟器已验**）。但**模拟和单元测试绝不等同于真实咖啡机验收**，以下实机场景均为**待真机验收**：

- 连接真实 HOYI 咖啡机（`1.1.3`–`1.1.6`）执行 **1–20 段高级曲线实时控机热切**（含恒压/跟随/控流/停泵闷蒸切换与物理电子秤中途断连急停）、冷机自学习预热斜率收敛与冲煮头热透节奏、蓝牙断线重连恢复、真实蓝牙秤去皮与预测停泵自学习、除垢降温实操；
- 真机音频、通知、亮度与实秤防误触表现：包括真机静音键下三路音效试听与发声、萃取轻音/鼓励语音与手机平板背景音乐的 CoreAudio 混音与闪避、蓝牙扬声器 DAC 起音与触觉反馈、iPhone 锁屏与 Apple Watch 预热就绪本地通知送达、OLED 暗屏自动压暗及退出/告警/退后台后的真实屏幕亮度恢复，以及真实蓝牙秤放杯唤醒对磨豆机与桌面震动的过滤；
- 跨真实 iPad / iPhone 的局域网 Wi-Fi 自动发现、6 位配对码/扫码与全量增量同步、iCloud 云盘长期增量同步、付费开发者账号签名下的原生私有 iCloud 容器（`coffee-hub/v1/`）、可选共享 iCloud 钥匙串跨设备同步与同设备 `beanhub://` ↔ `openhoyi://` 深链往返，以及真实局域网 BeanShelf / Open MCP 跨机发现与连接；
- 真实 iPhone / iPad 相机无底录拍（含对焦锁定与补光灯）、iPadOS 17+ USB-C 外接 UVC 摄像头、跨实机 iPad ↔ iPhone 无线镜头伴侣录拍回传、物理 ESP32-CAM / 树莓派开源开发摄像头，以及使用真实多模态 API Key 的联网视觉复盘；
- 真机 Siri / 快捷指令实测、以及使用真实付费 API Key 联网与 HOYI.AI 对话和 Visualizer.coffee 线上直传；

以上真机与实网场景均建议你在初次使用时留在咖啡机旁逐步确认，发现问题欢迎提交 [Issue](https://github.com/Venom93Pu/openhoyi-iOS/issues)。

<details>
<summary><strong>展开查看工程测试与发布审计详情（面向开发者 · v0.15.1）</strong></summary>

#### 自动测试与发布门禁实测（`v0.15.1` · 单测 / Mock / 模拟器已验）

| 门禁项目 | 实测结果 |
|---|---|
| SwiftPM 全量单元测试（8 个 Target） | **821 / 821 PASS**（48 XCTest + 773 Swift Testing：`HoyiProtocolTests` 72、`HoyiSessionTests` 54、`HoyiDiagnosticsTests` 144、`HoyiBluetoothTests` 76、`HoyiNetworkTests` 18、`HoyiDataTests` 232、`HoyiPresentationTests` 81、`HoyiAITests` 144；`v0.15.1` 新增 9 组 `AiCompactionResilienceTests` 覆盖软失败静默冷却、硬上限本地滑窗裁切、三阶段瘦身、`finishReason == .length` 句界截断、`60s/90s` 独立超时、`reportedInput` 去重叠加、鉴权/限流透传及双语禁露内部字段名，0 告警） |
| Web Share v3 跨端解码测试（Node） | **17 / 17 PASS**（`scripts/test_web_curve_v3.mjs`；`node --check website/curve/curve.js` & `website/app.js` 均 OK，零 RUM/统计代码） |
| 双模拟器分片并行 Mock XCUITest（iPad Pro 11" M5 + iPhone 18 Pro Max） | `v0.15.1` 定向回归 `M5bAiWorkbenchUITests` 双端 **PASS**（iPad 169s / iPhone 177s），延续 `v0.15.0` 3 套件 × 双端 10/10 全绿基线，确认 AI 工作台与侧栏预算卡、双端安全区及交互零回归 |
| Release `arm64` SwiftUI 栈深度审计（`scripts/audit_release_stack_depth.py`） | **`RELEASE_STACK_DEPTH_AUDIT_OK`**：`159,490` 符号，`DEMANGLE_BAILOUTS = 0`，`MAX_DEMANGLED = 10,903`（`OVER_12K = 0`，低于 `< 12,000` 真机栈深红线）；包内 `Assets.car`、`CFBundleIcons` 与 `CFBundleIcons~ipad` 均已核验 |
| OpenSpec 严格校验 & `Info.plist` | Active **37 / 37 PASS** & Archived **37 / 37 PASS**（0 错 0 警）；`plutil -lint Config/Info.plist` 与 `Config/OpenHOYI.entitlements.example` 均 OK（默认免费自签零激活 `.entitlements`、23 组 `PreferenceGroup` 零改动） |
| 公开仓隐私与安全审计（`scripts/audit_public_safety.py`） | **0 findings**（全量提交历史、远端配置与工作树零公司信息、零密钥、零本机绝对路径） |
| Release 未签名 IPA SHA-256 | [`OpenHOYI-v0.15.1-unsigned.ipa`](https://github.com/Venom93Pu/openhoyi-iOS/releases/download/v0.15.1/OpenHOYI-v0.15.1-unsigned.ipa)（约 30.96 MiB）：`2e3758702c7f81381aa11efddda2df1e5ed4f973f058d706f9a518e9697abb09`（[Release v0.15.1](https://github.com/Venom93Pu/openhoyi-iOS/releases/tag/v0.15.1)） |

#### 待真机与付费开发者账号验收明细（真实 HOYI 硬件与实网环境）

- **长对话压缩实网表现与模型输出自然度（`v0.15.1`）**：在真实付费 API Key 联网环境下验证多轮深度复盘跨过软/硬阈值时的 4,096 tokens 摘要耗时、偶发超时静默冷却与恢复、以及四协议模型遵循系统提示词不再外露内部英文字段名的实测表现。
- **复盘影像工作室、Tool Harness 2.0 实网表现与跨端单杯会话/图证同步（`v0.15.0`）**：在真实 iPad / iPhone 上实拍含远距窄液柱、金属反光与 DiFluid 等仅克重蓝牙秤的无底萃取，验证点选记忆 `16×16` 液柱 ROI、物理因果窗与迷你出液曲线；在真实多 Provider API Key 联网环境下验证 `shot_review_dossier` 单次汇总与并发只读工具延迟、长图 4 格无底关键帧保存系统相册权限流程，以及跨实体 iPad ↔ iPhone 经 LAN / iCloud 实时同步单杯独立加密会话与去 EXIF 预览图。

- **真实无底手柄录拍抗震动智能对齐与无线伴侣时钟标定（`v0.14.4`）**：在真实 iPhone（本机录拍与无线镜头伴侣）+ iPad 上实拍含震动泵微震、金属机身反光、偏心或 90° 旋转机位与 20 秒平稳出液的无底浓缩液柱，验证 `4×4` 抗混叠降采样 + Top-48 自锁定 ROI + 震动底噪减除 + 双域导数 NCC 在真实旧片段与新录片段上的实际收敛精度，并在诊断包中核对 `shot_video.auto_align` 事件参数。
- **OpenAI 官方 `/v1/responses` 高推理深度实网复盘（`v0.14.2`）**：在真实 iPad / iPhone 上使用真实 OpenAI API Key 开启思考模式（如 `gpt-6.3-astra` / `高` 推理强度）运行多步工具深度复盘，验证 `reasoning.encrypted_content` 实网同轮回传消除反复查询 `extraction_history` 循环，并在诊断包中核对 `responsesApi=true` 与 `replayedReasoning` 计数正常落盘。
- **真实相机横竖屏录拍、实网 AI 深度复盘与切后台保活（`v0.14.1`）**：在物理 iPhone（无线镜头伴侣横置/竖置）与 iPad 上验证 `AVCaptureDevice.RotationCoordinator` 水平方向实时采集、录制中转动设备不中断、二维码扫码横屏预览方向、相册无损旋转导出；在真实多模型联网环境下验证单杯深度复盘跨杯对比收敛效率，以及 App 切入系统后台或锁屏时的有界后台任务保活边界。

- **付费 Apple Developer 签名下的原生私有 iCloud 与共享 AI 钥匙串（`v0.14.0`）**：使用付费开发者账号配置 `Config/OpenHOYI.entitlements` 后，实机验证原生私有隐藏 iCloud 容器（`coffee-hub/v1/`）在 iPad / iPhone 与兼容豆仓应用间的跨设备双向同步、离线冲突收敛与冷启动 `.icloud` 占位文件拉取，验证 `coffeehub.ai.keys.v1` 共享 iCloud 钥匙串跨应用同步与 Grant v2 版本轮换，以及同设备 `beanhub://bean/<id>` ↔ `openhoyi://brew?beanId=<id>` 深链往返与萃取中拦截提示。
- **左拨杆克隆曲线实机热切与实体盲测连续出杯（`v0.13.0`）**：验证由物理左拨杆神杯拟合生成的 Schema 4 多段曲线在实体 HOYI（`1.1.3`–`1.1.6`）执行 `0x02` 实时切段时的实际压力/流速跟踪误差，以及实体咖啡机与蓝牙秤配对下的现场连续 2–3 杯盲测流程与实网 HOYI.AI 盲测复盘解读。

- **真机静音键发声、CoreAudio 混音/闪避与蓝牙 DAC 听感（`v0.12.1`）**：验证实体 iPhone / iPad 开启静音键时三路音效（预热风铃、听音辨萃、出杯鼓励语音）清晰发声、与后台音乐 App 混音与 `.duckOthers` 柔和闪避恢复、硬件音量 `< 3%` 提示触发，以及蓝牙扬声器在 `35 ms` 前导下的完整起音听感。
- **真实物理镜头、无线伴侣与开源开发摄像头（`v0.12.0`）**：验证真实 iPhone / iPad 相机无底静默录拍（对焦/AE-AF 锁与补光灯）、iPadOS 17+ USB-C 外接 UVC 摄像头、跨实机 iPad ↔ iPhone 局域网 `Shot Camera v1` 配对录拍与分片回传、物理 ESP32-CAM / 树莓派开发摄像头及真实多模态 API Key 视觉复盘。
- **真实 HOYI 冷机预热与后台通知（`v0.11.0`）**：验证真实冷机三温区升温斜率 EMA 收敛与 ETA 准确度、冲煮头热透计时节奏，以及真机锁屏与 Apple Watch 本地通知送达和权限拒绝降级体验。
- **真机声学雷达混音、OLED 亮度恢复与放杯抗误触（`v0.11.0`）**：验证 `BrewAcousticSynthPlayer` 与后台音乐 App 的 CoreAudio 混音及 Taptic 触觉手感、真实 `UIScreen.brightness` 降暗并在点屏/放杯/退后台/告警退出时准确归还，以及真实蓝牙秤放杯唤醒在磨豆机与吧台桌面震动下的抗误触表现。
- **真实 HOYI 咖啡机（`1.1.3`–`1.1.6`）物理 `0x02` 实时热切与断秤急停**：验证 1–20 段高级曲线（恒压 / 跟随 / 控流 / 停泵闷蒸）按液重、时间、水量切段时的真机连续承压与无泄压切换、单杯末段液重覆写、物理蓝牙秤中途关机/断连触发急停，以及 `0x08` 拨杆保护拦截。
- 真实 HOYI 咖啡机（`1.1.3`–`1.1.6`）执行语义向导生成的 4 套风格曲线、单次覆盖水温/目标重、预测到重停机与余滴滞后自学习、被动左拨杆观测、萃取中 BLE 重连帧边界重同步、除垢安全门禁与 20 秒锅炉温稳观察。
- 真实蓝牙秤（5 品牌 12 类）去皮确认、切秤/重连断段净液重落盘与低电提醒。
- 跨真实 iPad / iPhone 同一 Wi-Fi 下的局域网全量同步：iOS 本地网络权限弹窗、Bonjour 自动发现、6 位配对码/扫码/主机手动批准配对、Schema 4 高级曲线与 `stage-markers` 切段标记跨端同步、DHCP 换 IP 自动刷新及大壁纸分片传输；以及真实 iCloud Drive 选目录同步与相册权限流程。
- 真机系统 MetricKit 崩溃/退出异步投递、Siri / 快捷指令 / Action Button 进程内调用（含真机休眠门禁）与真机告警退场吧台看板。
- 真实局域网 BeanShelf / Open MCP 客户端联调、切后台排空停服及回前台重建。
- 真实付费多模型 API Key 联网长推理深度分析（不限工具步数）、豆仓 AI 推荐起草与复核往返、DeepSeek OCR 确认条与 Visualizer.coffee 线上直传。

</details>

---

## 开源协议、致谢与安全免责

- **开源协议**：本项目遵循 **[GNU General Public License v2.0](LICENSE)** 开源，与上游协议保持一致。
- **社区致谢**：再次感谢 [boolean93/openhoyi](https://github.com/boolean93/openhoyi) 及社区贡献者在协议探索、曲线分享格式与交互设计上的开拓。
- **硬件安全提醒**：意式咖啡机为高温高压设备，**请勿在无人看守状态下执行萃取**。使用前请先阅读 [安全说明与硬件免责（SECURITY.md）](SECURITY.md)。
