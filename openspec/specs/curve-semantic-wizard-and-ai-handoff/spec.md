# curve-semantic-wizard-and-ai-handoff Specification

## Purpose
Define deterministic semantic curve compilation and honest reverse extraction (`CurveSemanticProfile`), non-scrolling `SpatialTapGesture` sparkline stage navigation (`CurveStageSparklineView`), and three-way HOYI.AI curve recommendation and draft review handoff while strictly preserving hardware safety gates, zero direct writes, and offline usability.

## Requirements

### Requirement: Deterministic Semantic Curve Compilation and Wire Safety
`CurveSemanticProfile` SHALL support four built-in `CurveSemanticStyle` presets (`classicNineBar`, `leverDecline`, `lightRoastBloomFlow`, `gentleLowPressure`) with bounded `CurveSemanticParameters` (`preinfusionSeconds` `0...127`, `tailDeclinePercent` `0...60`, `temperatureC` `75...105`, `targetWeightTenthsG` `0...2000`, optional dose/ratio linkage, and `totalWaterLimitMl`). Every compiled `CustomCurveDocument` MUST pass `validate()`, `CustomCurveAdapter` for both scale states, and `OutboundWritePolicy`.

#### Scenario: All four semantic styles compile into wire-valid Schema 3 curves
- **WHEN** `CurveSemanticProfile.compile` runs on default and extreme boundary parameters across all four styles
- **THEN** each compiled document SHALL have 3 or 4 valid stages, MUST pass `document.validate()`, MUST produce a non-nil `CurveProfile` via `CustomCurveAdapter.profile` with both `scaleConnected == false` and `scaleConnected == true`, and MUST pass `OutboundWritePolicy.authorizeCoffeeWrite`

#### Scenario: Powder-to-liquid ratio linkage updates target yield safely
- **WHEN** a user links dose `18.0 g` with ratio `1:2.5` in semantic parameters
- **THEN** `targetWeightTenthsG` SHALL update to `45.0 g` (`450`) and `totalWaterLimitMl` SHALL remain sufficient and clamped within supported policy limits so the compiled document stays wire-valid

### Requirement: Honest Reverse Extraction and Non-Destructive Semantic Editing
`CurveSemanticProfile.extract(from:)` SHALL reverse-parse any editable `CustomCurveDocument` into `CurveSemanticExtraction` with `isApproximate: Bool` and `stageIndices(for:stageCount:)` mapping. Compiled semantic curves MUST round-trip with `isApproximate == false`, whereas arbitrary multi-stage or AI drafts MUST set `isApproximate == true`. Switching into semantic view MUST NOT overwrite existing exact stage values until the user actively edits a semantic control.

#### Scenario: Arbitrary AI draft reports approximate status and stays intact until edited
- **WHEN** a user opens an AI-proposed 3-stage curve with custom stage water splits and toggles from Pro Stages to Semantic Wizard without touching any semantic control
- **THEN** `extract(from:)` SHALL report `isApproximate == true`, the editor SHALL display a clear natural-language notice, and switching back or tapping Save MUST preserve the original exact stage parameters unchanged

### Requirement: Tap-to-Select Sparkline Navigation Without Blocking Vertical Scroll
`CurveStageSparklineView` and `CustomCurveSparklineView` SHALL add optional `selectedStageIndex`, `highlightedStageIndices`, and `onSelectStage` parameters defaulting to `nil`/empty so read-only callers remain unaffected. Interactive selection MUST use `SpatialTapGesture` (NEVER `DragGesture`) to map taps along `CurveStageSplinePlanner` stage intervals, render soft highlight bands and indicators, and scroll `CustomCurveEditorView` via `ScrollViewReader` to the matching stage or semantic section.

#### Scenario: Tapping a preview stage highlights and scrolls to the target card without hijacking scroll
- **WHEN** a user taps the second segment on the editor preview sparkline in either Pro Stages or Semantic Wizard mode
- **THEN** the sparkline SHALL highlight the matching segment interval via `SpatialTapGesture`, `ScrollViewReader` SHALL scroll to Stage 2 or Main Extraction, and vertical scrolling of the enclosing `ScrollView` MUST remain fluid

### Requirement: Three-Way HOYI.AI Curve Handoff With Zero Direct Writes and Offline Resilience
`CustomCurveEditorView` SHALL support requesting bean-aware AI curve recommendations, tuning AI-proposed drafts via sparkline tap or semantic mode before manual Save, and sending the current draft plus default bean context to HOYI.AI for optimization review. All handoffs MUST preserve `propose_custom_curve` `awaiting_editor` manual-save boundaries with zero direct writes and zero auto-start; missing AI API keys MUST guide users to provider settings without blocking offline editing.

#### Scenario: Unconfigured AI key guides gracefully while keeping offline semantic editing unobstructed
- **WHEN** no AI API key is configured in Live mode and the user opens the curve editor
- **THEN** semantic style selection, `HoyiNumericStepperRow` adjustments, sparkline stage selection, and local curve saving SHALL remain 100% functional, and tapping AI recommendation or review SHALL guide the user to HOYI.AI provider settings

#### Scenario: Responsive ergonomics, safe areas, and verification boundaries are enforced
- **WHEN** the dual-mode curve editor is rendered on iPad landscape and iPhone 18 Pro Max portrait/landscape
- **THEN** all interactive controls SHALL maintain `>= 48x48pt` hit targets without `LazyVGrid`, numbers SHALL use `Text(verbatim:)`, UI copy SHALL stay natural bilingual without debug tokens, and verification results SHALL explicitly separate unit/Mock/simulator checks from pending real-hardware acceptance
