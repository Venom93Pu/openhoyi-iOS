## ADDED Requirements

### Requirement: Calibrated Review Moment Extraction and Visual Timestamp Prompt Guidance
`ShotReviewMomentExtractor`（纯 Swift 位于 `HoyiData`）SHALL 从中英文 AI 点评、报告与对话提取按时间排序的 `ShotReviewVideoMoment`（`highlight`/`deviation`/`neutral`），识别 `s`/`sec`/`秒`/`M:SS` 与区间格式并严格剔除 `°C`/`bar`/`g`/`g/s`/`ml/s`/`%`/`1:2`/`ms`/`RPM`/`格` 等非时间单位，按 `1,200ms` 去重（`deviation > highlight > neutral`）且越界严格跳过不 `clamp`；AI 文本少于 2 个有效点时回退补足最多 4 个物理/阶段锚点。未标定或时长无效 MUST 返回 `[]`；视觉提示词 SHALL 仅在 `timelineCalibrated == true` 时要求引用精确 `#1..#9` 秒数。

#### Scenario: Extractor parses bilingual timestamps, rejects non-time units, deduplicates, and never clamps
- **GIVEN** 一段已标定录像（`clipDurationMs = 24000`, `effectiveVideoStartOffsetMs = 2000`）与包含 `7.4s 首滴`、`14.2秒出现通道喷射`、`0:14 通道波动`、`12.5-15.0s`、`93.5°C`、`9.0 bar`、`2.1 g/s`、`38.0 g`、`1:2` 及越界 `1.0s`/`29.5s` 的中英复盘文本
- **WHEN** 调用 `ShotReviewMomentExtractor.extractMoments`
- **THEN** 结果 SHALL 准确提取落于 `[0, clipDurationMs]` 内的有效秒数与对应 `tone`/短摘录，完全过滤所有非时间单位，将 `14.2s` 与 `0:14` 在 `1,200ms` 内合并保留高优先级 `.deviation`，并严格跳过越界时间绝不 `clamp`

#### Scenario: Uncalibrated clip returns empty moments and prompt forbids fabricated shot-second alignment
- **GIVEN** 一段 `isTimelineCalibrated == false` 或 `clipDurationMs <= 0` 的录像及对应 `AiShotVideoReviewMetadata`
- **WHEN** 调用 `ShotReviewMomentExtractor.extractMoments` 并检查视觉复盘系统提示词
- **THEN** 提取器 MUST 返回空数组 `[]` 杜绝错误帧映射，且提示词与 `shot_review_dossier` 明确禁止模型对未标定视频臆造萃取秒数对应关系

#### Scenario: Physics fallback backfills bounded calibrated milestones when AI text omits timestamps
- **GIVEN** 一段已标定录像与不含任何时间戳的纯文字 AI 摘要，但具备有效 `ShotPhysicsSummary`（含首滴与通道尖峰）及 `ShotStageMarker`
- **WHEN** 调用 `ShotReviewMomentExtractor.extractMoments`
- **THEN** 提取器 SHALL 回退生成 `isFromAiText == false`、上限 4 个且严格位于有效重叠窗内的物理里程碑时刻并按时间升序返回

### Requirement: Video Timeline AI Moment Pins, Live Diagnosis Caption, and In-Place Clip/Keyframe Inspection
`ShotVideoPlaybackPanelView` SHALL 在已标定视频时间轴渲染可点击 AI 锚点图钉，并于播放或横滑处于锚点 `±1.2s` 内时在底部呈现单行实时诊断字幕（保留 `HorizontalChartScrubOverlay` 纵滑让渡与零 BLE 控制）。HOYI.AI 复盘证据条与气泡 MUST 提供原位 `0.5× ±2.0s` 局部慢放弹窗（自动应用 `displayRotationDegrees`）与 1-tap 可缩放关键帧/照片灯箱，本地视频缺失或未标定时诚实降级；新增视图 MUST 满足 `>= 48×48pt`、`Text(verbatim:)`、`.hoyiTypeBoundary()`、无 `LazyVGrid` 与 iPad 11"/iPhone 18 Pro Max 安全区。

#### Scenario: History video player displays clickable AI moment pins and live ±1.2s bottom diagnosis caption
- **GIVEN** 在 iPad 11" 横屏或 iPhone 18 Pro Max 竖屏打开含已标定录像与 AI 复盘锚点的历史详情页
- **WHEN** 用户点击时间轴上的某个 AI 锚点图钉，或播放/横滑进入某锚点 `±1.2s` 窗口内后离开该窗口
- **THEN** 视频与同步曲线游标 SHALL 精准跳至该锚点时刻并在底部展示对应短诊断字幕，离开 `±1.2s` 后自动隐藏，页面纵滑手势不受阻塞且零硬件副作用

#### Scenario: HOYI.AI evidence strip opens in-place 0.5x ±2.0s clip-review sheet and 1-tap keyframe lightbox
- **GIVEN** 用户在 HOYI.AI 单杯复盘气泡中查看已标定录像证据条及附带的 3×3 无底关键帧拼图
- **WHEN** 用户点击任一证据时刻标签或点击消息内的关键帧拼图缩略图
- **THEN** 时刻标签 SHALL 原位弹出聚焦 `[t-2.0s, t+2.0s]` 的 `0.5×` 慢放复核弹窗并正向旋转画面，关键帧缩略图 SHALL 打开 1-tap 可缩放灯箱；全部控件满足 `>= 48×48pt` 与安全区要求（Mock 双模拟器验证，实机相机实录标为待真机验收）

#### Scenario: Missing or uncalibrated local clip degrades honestly without broken controls or stack depth regression
- **GIVEN** 某杯历史记录的本地录像已被滚动淘汰、属于无视频对端同步记录或处于未标定状态
- **WHEN** 渲染历史播放器、HOYI.AI 复盘证据条并执行 Release `arm64` 栈深度审计
- **THEN** 界面 MUST 诚实隐藏或禁用依赖已标定视频的锚点与原位慢放入口而不报错崩溃，且全部新增视图经 `.hoyiTypeBoundary()` 后保持 `DEMANGLE_BAILOUTS = 0` 与 `MAX_DEMANGLED < 12,000`
