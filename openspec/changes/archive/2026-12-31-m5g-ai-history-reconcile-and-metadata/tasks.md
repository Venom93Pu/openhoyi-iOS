# Tasks: M5g AI History Reconciliation & Authoritative Metadata

- [x] 1. Add `BrewJournalObservation.init(shotHistoryEntry:)` in `Sources/HoyiData/BrewJournalStore.swift` and wire reconciliation into `AppShellStore.refreshHistory()` plus read-only merge fallbacks in `AppShellStore+M5bAI.swift` and `OpenMcpToolRegistry.swift`.
- [x] 2. Extend `DomainReadOnlyQuery.extractionHistory` with additive `curveName`, `slot`, `slotLabel`, `stopReason`, `endedAtEpochMs`, and `elapsedMs`, and wire `curveDisplayNames` across `AiReadOnlyDataSource`, `AiToolRegistry`, `AppShellStore+M5bAI`, and `OpenMcpToolRegistry`.
- [x] 3. Update `AiPromptTemplates.swift` and `AiToolRegistry.swift` tool descriptions to align exact JSON field names and end-of-shot / authoritative-slot guidance.
- [x] 4. Add unit tests across `HoyiDataTests`, `HoyiAITests`, and `HoyiNetworkTests`.
- [x] 5. Verify with `openspec validate --all --strict --no-interactive`, `swift test`, targeted dual-simulator XCUITests (`--suite M5bAiWorkbenchUITests,CoreBrewFlowUITests`), Release `arm64` stack-depth audit, full `audit_public_safety.py`, and archive OpenSpec.
