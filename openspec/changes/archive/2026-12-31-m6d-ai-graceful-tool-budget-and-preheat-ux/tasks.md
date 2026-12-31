# Tasks: m6d-ai-graceful-tool-budget-and-preheat-ux

- [x] Author OpenSpec proposal, design, spec, and task checklist for AI graceful tool-budget finalization and Preheat readback decoupling.
- [x] Update `AiChatPolicy`, `AiRequestBudget`, `AiDiagnostics`, `AiToolRegistry`, `AiPromptTemplates`, and `AiChatEngine` for raised budget (`32` tools, `240s` wall / `60s` read), graceful `tools: []` synthesis pass, pagination guidance, and sanitized tool diagnostics.
- [x] Update `LiveRuntimeBridge` (`isAnyImmediateWriteInFlight` vs `isAnyControlWriteInFlight`, `.brewWait` recovery check, `startPreheat` idempotent/clear copy) and `ExtractionView` preheat-warming status card copy/button state.
- [x] Add SwiftPM regression unit tests in `HoyiAITests` and `HoyiBluetoothTests` covering graceful tool-budget synthesis, hard `.toolLimit` fuse on empty-tools violation, and `.waitingTemp` preheat `machineWritePendingBusy == false` + safety gates.
- [x] Validate OpenSpec (`--all --strict` & archive + `--archived --strict`), run SwiftPM full suite, targeted dual-simulator XCUITests, and public safety audit.
