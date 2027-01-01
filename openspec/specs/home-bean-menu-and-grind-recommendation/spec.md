# home-bean-menu-and-grind-recommendation Specification

## Purpose
定义零 Schema 变更的豆仓加权研磨度推荐引擎、今日豆单三态研磨行对齐、建豆/编辑页起始参考研磨度输入，以及首页无框「豆单 / Menu」入口与三端顶部横幅避让规范。

## Requirements

### Requirement: Weighted Bean Grind Recommendation Algorithm Without Schema Changes
`HoyiData` 中的 `BeanGrindRecommendation` SHALL 基于现有 `BrewJournalStore` 与 `BeanMetadataStore` 零 Schema 变更计算推荐研磨度。它 MUST 按意式/手冲隔离样本（`adv-preset-*`、`factory-*`、`draft-*`、`manual`、`lever-auto` 归 `.espresso`，`seq-*` 归 `.filter`，定向空集回退全集），取 14 天/8 杯（`>= 3`）或近 6 杯，全角/空格/大小写归一化并保留最新原拼写，按 `0.82^index * ratingFactor(1.35/1.0/0.25)` 计分（差值 `<= 1e-9` 平票取新），仅从最新有笔记杯提取 `latestNextAdjustment`。

#### Scenario: Frequent liked grind resists outliers and cleared nextAdjustment does not resurrect
- **WHEN** 某款豆近期有 4 条意式日志（2 次 5 星分别为 `" ２２　格 "` 与 `"22  格"`、1 次 2 星 `"18 格"`、最新 1 次 4 星 `"22 格"` 且 `nextAdjustment` 为空，更早一条含 `"细 1 格"`）
- **THEN** 归一化后三条 `"22 格"` 合并计分并以 `.frequent` 胜出（保留最新原拼写 `"22 格"`），2 星离群值（`0.25` 系数）被压制，`latestNextAdjustment` 返回 `nil` 不复活 `"细 1 格"`。

#### Scenario: Bean with no logged grind falls back to initial reference or stays hidden
- **WHEN** 某款豆尚无含研磨度的萃取日志，且 `BeanMetadata.lastGrind` 分别为 `"1.8"` 与空字符串
- **THEN** 有值时返回 `"1.8"` 且出处为 `.initialReference`，为空时返回 `nil` 且零占位文案。

### Requirement: Today Bean Menu Grind Row, Equal-Height Alignment, and Initial Reference Input
`TodayBeanMenuStore` SHALL 持久化 `today_bean_menu/show_card_grind`（默认 `true`）。`CardGrindRowVisibility` MUST 按三态解析：开关关闭或手机竖屏无数据时为 `.gone`，有推荐时为 `.visible`，平板宽屏横排任一卡有研磨度而当前卡无数据时为 `.invisiblePlaceholder`（隐藏无障碍保证 `0pt` 齐底）。豆款详情浮层 SHALL 始终按数据展示「参考研磨」卡不受正面开关影响，建豆/编辑页 MUST 将 `lastGrind` 升级为「起始参考研磨度 / Initial reference grind」（`<= 80` 字）。

#### Scenario: Toggling card grind hides front row while preserving detail Reference Grind card
- **WHEN** 用户在今日豆单管理弹窗关闭「卡片显示研磨度」并查看一条含研磨推荐的豆款详情
- **THEN** 正面豆单卡立即隐藏研磨行（`.gone`）并持久化 `show_card_grind = false`，详情浮层仍完整显示不截断的参考研磨度与 `nextAdjustment`。

### Requirement: Frameless Home Bean Menu Entry and Three-Viewport Banner Avoidance
`HomeView` 与 `HomeTopBannerLayout` SHALL 以极简细线 `"todayMenu"` 豆卡图标呈现无框入口（视觉高 `30pt`、热区 `>= 48×48pt`、`17pt` 图标 + `5pt` 间距 + `12pt` Medium `豆单`/`Menu` + `9pt` 横内边距，Studio/Classic 四套高对比色，仅照片壁纸叠半透圆角护底）。宽屏横屏 MUST 右上悬浮并预留 `124pt`（`todayMenuWidthPt = 96`，`pageSide = 22/12` 时横幅右避让 `102/112pt`）；手机竖屏与紧凑横屏 MUST 停靠机器区右上角，横幅避让 `0pt` 且 `studioBadge` 右内边距为 `96/78pt`。

#### Scenario: Top recovery banner avoids floating Bean Menu on iPad and stays full-width on iPhone
- **WHEN** 在 iPad 宽屏横屏（`pageSide = 22` 与 `12`）及 iPhone 18 Pro Max 竖屏/紧凑横屏计算 `HomeTopBannerLayout.topOverlayEndMarginPt`
- **THEN** iPad 横屏分别返回 `102pt` 与 `112pt` 使阻断告警与恢复横幅不与右上悬浮「豆单 / Menu」重叠，iPhone 竖屏与紧凑横屏返回 `0pt`。
