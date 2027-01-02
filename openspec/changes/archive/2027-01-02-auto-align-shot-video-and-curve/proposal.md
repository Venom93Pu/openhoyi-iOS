# Proposal: 无底萃取视频与曲线三层自动/智能对齐与同屏校准工作台

## Why
用户在 iPhone 与无线镜头伴侣实拍无底萃取视频后，常出现约 `0.2s–1.0s` 的视频与曲线时间轴偏差，且现有历史详情页把视频卡片放在曲线上方，仅提供粗粒度 `±0.5s` 按钮，微调对齐时必须反复上下滚动对照，体验不够友好。根因包括：
1. 无线伴侣时钟校准混在沉重的 `POST /v1/camera/start`（夹带相机初始化与 650ms 等首帧）单次请求里，易受 Wi-Fi 抖动与服务端收发打点边界偏移影响，且冷启动超 650ms 会丢失 `recordingFirstFrameAtMs` 退化为 `offset = 0`；
2. 本地/伴侣录拍以回调线程墙钟 `wallNowMs()` 标定首帧，未用 `CMSampleBuffer` 硬件采集 PTS 扣除管线延迟；
3. 缺少基于无底液柱视觉信号的纯本地自动对齐能力，也缺少免上下滚动的同屏校准工作台与 `±0.1s` / 语义锚点一键校准工具。

## What Changes
- **第一层（录制源头硬校准）**：新增轻量只读时钟探针 `GET /v1/camera/time` 与多样本最小 RTT 选优（兼容旧伴侣与开源相机自动回退），在 `ShotCameraStopResponse` / `ShotCameraClipStatusResponse` 补充可选 `recordingFirstFrameAtMs` 真源兜底，并用 `CMSampleBuffer` 硬件 PTS 扣除采集管线延迟。
- **第二层（纯本地视觉智能自动对齐）**：在 `HoyiData` 新增纯确定性一维归一化互相关对齐引擎 `ShotVideoAutoAligner`（提取液柱运动能量与棕褐变化包络，匹配出液流速/有效压力与停泵沿，内置抖动过滤与高/中/低置信度诚实门禁）；在 `HoyiApp` 新增低清快速 `AVAssetReader` 特征提取器 `ShotVideoActivityExtractor`，支持录拍落盘后高置信静默自动对齐与历史片段一键智能对齐（零网络、零 API 成本）。
- **第三层（免滚屏同屏校准工作台 + 语义锚点 + `±0.1s` 细调）**：升级 `ShotVideoPlaybackPanelView` 入口，新增 `ShotVideoAlignmentSheetView` 同屏校准面板（iPad 左右并排、iPhone 竖屏视频紧贴同步迷你曲线，零上下滚动），集成一键智能对齐、「当前帧 = 首滴 / 停泵」语义锚定及 `±0.1s` / `±0.5s` 精确微调与即时曲线同步预览。

## Non-Goals / Out-of-Scope
- 不引入任何云端视觉 API、第三方 CV 库或额外系统权限（零麦克风权限、零相册读取权限）。
- 不修改 BLE 控机协议、`ShotCaptureCoordinator` 零 BLE 写句柄隔离边界或 23 组 `PreferenceGroup` 集合。
- 不破坏旧版 `.media.json` 持久化兼容与旧版 `Shot Camera v1` 伴侣/开源相机协议兼容。
