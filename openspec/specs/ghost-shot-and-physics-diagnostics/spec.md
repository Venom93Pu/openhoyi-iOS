# ghost-shot-and-physics-diagnostics Specification

## Purpose
Define live Ghost reference curve overlays on the extraction chart without BLE side effects, denoised software-only puck physics diagnostics (resistance, conductivity, dC/dt, channeling spikes, first drip, and machine-plus-puck retention), and 1:1 read-only projection into HOYI.AI and Open MCP.

## Requirements

### Requirement: Live Ghost Reference Curve Overlay Without BLE Side Effects
`GhostShotProjection` SHALL project a manually pinned historical shot or an auto-matched recent `rating == 5` shot (matching current default bean and active curve) onto `LiveExtractionCanvasChart` as translucent dashed reference tracks aligned by `elapsedSeconds`. The live Ghost toggle MUST have zero BLE side effects, MUST preserve `beverageSegmentId` gaps without cross-segment interpolation, and SHALL maintain smooth rendering and `.hoyiTypeBoundary()` across iPad and iPhone layouts.

#### Scenario: Auto-matched or pinned Ghost shot overlays live extraction cleanly
- **WHEN** a user enables Ghost reference on `ExtractionView` with a pinned shot or a matching 5-star shot for the active bean and curve
- **THEN** `LiveExtractionCanvasChart` SHALL render translucent dashed pressure, flow, and net beverage weight reference tracks aligned by `elapsedSeconds`, break lines across `beverageSegmentId` boundaries, and emit zero BLE commands

### Requirement: Denoised Software-Only Puck Physics Diagnostics
`ShotPhysicsDiagnostics` SHALL analyze `ShotPoint` samples read-only without editing raw TSV files. It MUST apply centered smoothing before computing ratios/derivatives, and MUST evaluate resistance (`P / Q_in`), conductance (`Q_in / P`), `dC/dt`, and `transientChannelSpikeCount` only in `P >= 1.5 bar && Q_in >= 0.3 mL/s` with zero-division clamping. `firstDripSeconds` and `machinePlusPuckRetentionMl` MUST be `nil` when scale net weight is absent.

#### Scenario: Scale-less shot computes resistance without forging first drip or retention
- **WHEN** `ShotPhysicsDiagnostics` analyzes a shot recorded without a connected scale
- **THEN** `firstDripSeconds` and `machinePlusPuckRetentionMl` MUST be `nil`, raw TSV data MUST remain untouched, and valid-region resistance and temperature drift metrics SHALL still be computed safely without NaN or infinity

#### Scenario: Quantized 0.1-step telemetry suppresses noise before detecting channeling spikes
- **WHEN** `0x80` telemetry contains `0.1 bar` / `0.1 mL/s` quantization steps in preinfusion (`P < 1.5 bar`) and a genuine sharp conductance surge during main extraction
- **THEN** preinfusion samples MUST be excluded from resistance and `dC/dt` evaluation, quantization jitter SHALL be smoothed, and `transientChannelSpikeCount` plus `peakChannelSpikeSeconds` SHALL capture the main-phase spike

### Requirement: History Diagnostics Card and 1:1 HOYI.AI / Open MCP Integration
History detail SHALL offer a collapsible physics overlay and `ShotPhysicsSummaryCard` rendering `—` for `nil` scale metrics while retaining UIKit `HorizontalChartScrubOverlay`. `DomainReadOnlyQuery` SHALL serialize `physicsDiagnostics` with exact 1:1 `ShotPhysicsSummary` keys, `AiPromptTemplates` (zh/en) MUST reference identical keys with quantization/retention caveats, and `OpenMcpToolRegistry` SHALL expose the same payload.

#### Scenario: AI prompt keys match DomainReadOnlyQuery and Open MCP output 1:1
- **WHEN** `DomainReadOnlyQuery` and `OpenMcpToolRegistry` serialize a shot detail containing `physicsDiagnostics`
- **THEN** the JSON object SHALL contain exact keys (`firstDripSeconds`, `machinePlusPuckRetentionMl`, `meanPuckResistance`, `resistanceSlopePerSec`, `transientChannelSpikeCount`, `peakChannelSpikeSeconds`, `steadyStateTempMeanC`, `steadyStateTempDriftC`, `estimatedStageTransitions`) matching every key referenced in `AiPromptTemplates`
