# OpenHOYI iOS / iPadOS M5b（HOYI.AI 四协议原生多 Provider 顾问与自动单杯点评）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` (recommended) or `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Milestone **M5b** (`m5b-hoyi-ai-advisor`) of the standalone private Universal Swift 6 / SwiftUI app (`openhoyi-iOS`) under approved **Option 3 (Four-Protocol Native Multi-Provider Architecture)** — adding a zero-third-party-SDK pure Swift 6 `HoyiAI` module implementing a canonical turn/stream/tool layer with 4 native wire-protocol adapters (`deepseekOfficial` [default, 100% upstream parity], `openAICompatible` [OpenAI / OpenRouter / SiliconFlow / DashScope / Kimi / Zhipu / LAN Ollama-LM Studio + custom], `anthropicNative` [Claude Messages SSE], and `geminiNative` [GenerateContent SSE with header-only `x-goog-api-key`]), strict SSRF & no-redirect ephemeral transport, per-profile Keychain + `epoch`/`revision` instant cancellation without adding a 24th backup preference group, lossless 200k compaction, 15/16 zero-write/zero-control tools reusing M5a `HoyiData/DomainBridge/`, EXIF-stripped image pipeline, dual-track document text extraction (DeepSeek paid `/v1/tools/ocr` vs Apple-native offline `LocalDocumentTextExtractor`), multi-provider automatic 3-line shot review over `ShotReviewAttemptsStore`, backup-restore concurrency barriers, and 4-protocol offline `AiMockDemoEngine`, plus the Universal 6-Tab-preserving HOYI.AI workbench, multi-profile manager, and History 3-line review UI.

**Architecture:** All storage exclusion (`StorageSandbox.aiDirectory`, `AppBackupSpec.excludedArtifacts`) and pure Swift 6 multi-provider protocol, SSRF/security, per-profile Keychain/vault, canonical agent compaction, 15/16-tool registry, EXIF image & dual-track document/OCR extraction, automatic shot review, and 4-protocol offline Mock demo logic live in zero-UI SwiftPM modules (`HoyiData`, `HoyiAI`) verified offline on macOS/iOS via `swift test` (**Wave 1–Wave 2: Tasks 1–7**). `HoyiAI` depends strictly on `HoyiProtocol`, `HoyiSession`, `HoyiData`, and `HoyiDiagnostics` — zero dependency on `HoyiBluetooth`, zero dependency on future M5c `HoyiNetwork`, and zero writable store or BLE control authority. App-lifecycle wiring (`AppShellStore`, backup-restore concurrency barriers, post-shot automatic review trigger) and flat Universal SwiftUI views with `.hoyiTypeBoundary()` (`Sources/HoyiApp/AI/` + entry points) layer on top (**Wave 3: Tasks 8–10**), verified via `xcodegen generate`, dual-device iPad 11" & iPhone 18 Pro Max simulator XCUITests, Release `arm64` symbol stack-depth audit, OpenSpec strict validation, and public-safety audit (**Wave 4: Tasks 11–12**).

**Tech Stack:** Swift 6 (`actor`, `async/await`, `Swift Testing`), SwiftPM, `Foundation` (`URLSessionConfiguration.ephemeral`, `URLProtocol` test stubs, `XMLParser`), `CryptoKit` (`AES.GCM`, `SHA256`), `Security` (`KeychainCredentialVault`), `ImageIO` / `CoreGraphics`, `PDFKit` / `Vision` (`VNRecognizeTextRequest`), `zlib`, `UniformTypeIdentifiers`, `PhotosUI`, SwiftUI + `@Observable` (iOS / iPadOS 17.0+), XcodeGen (`project.yml`), XCUITest (`HoyiAppUITests`).

**Spec:** Master design [2026-12-30-m5-ecosystem-and-sync-design.md](../specs/2026-12-30-m5-ecosystem-and-sync-design.md) & OpenSpec [m5b-hoyi-ai-advisor](../../../openspec/changes/m5b-hoyi-ai-advisor/specs/m5b-hoyi-ai-advisor/spec.md).

---

## Global Constraints

- **Upstream boundary:** `../openhoyi` (`$OPENHOYI_UPSTREAM`) is strictly read-only; NEVER modify, commit, branch, or push to `boolean93/openhoyi`.
- **Public safety & privacy:** Personal GitHub identity only (`Venom93Pu <6291759+Venom93Pu@users.noreply.github.com>`); zero employer/company assets, internal domains, corporate emails, local host home-directory absolute paths, or signing secrets in code, tests, docs, or commits; run `python3 scripts/audit_public_safety.py` (0 findings) before every push.
- **Zero machine control & zero direct write (hard red line):** NEVER pass `LiveRuntimeBridge`, `CentralManagerCoordinator`, `GattQueue`, `ExtractionController`, or any writable Store handle into `HoyiAI`. Across all 4 protocols, every domain mutation MUST go through `HoyiData/DomainBridge/` anti-ABA proposal validators and `DomainEditorDraftTokens` into a prefilled native SwiftUI editor where the user explicitly taps Save.
- **Explicit exclusions:** Strictly EXCLUDE M5c `HoyiNetwork` (BeanShelf LAN sync & Open MCP server), Direction 4 (Supvan label printer / AirPrint receipt), any third-party analytics/RUM SDK, and any third-party HTTP/LLM SDK. Keep DeepSeek `/files` (`AiDocumentUploadClient`) as a hardened isolated client NOT mounted in default chat uploads. NEVER add a 24th `PreferenceGroup` (store non-sensitive multi-provider profiles strictly under non-backed-up `<root>/ai/provider_profiles_v1.json`).
- **OpenSpec SDD gate:** Maintain full alignment with `openspec/changes/m5b-hoyi-ai-advisor/` and pass `openspec validate --all --strict --no-interactive` with 0 errors and 0 warnings before commit.
- **Single-target Universal & 1 MB stack safety:** Preserve 1 Application Target (`HoyiApp`, `TARGETED_DEVICE_FAMILY: "1,2"` for iPad 11" landscape + iPhone 18 Pro Max portrait/landscape), zero App Extensions/Widgets/CloudKit/new restricted entitlements, and 6 top-level navigation destinations; add ONLY `NSAppTransportSecurity -> NSAllowsLocalNetworking = true` in `Config/Info.plist` (NEVER `NSAllowsArbitraryLoads`, keeping public plaintext HTTP doubly blocked by iOS ATS + `AiEndpointPolicy` and 100% compatible with free personal self-signing); run `xcodegen generate` after adding/moving any Swift file under `Sources/HoyiApp/`; keep all new SwiftUI views flat with `.hoyiTypeBoundary()`, bind explicit `.id(...)` on `LazyVStack`, and verify Release `arm64` symbol depth (`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`).
- **Hardware safety & verification boundary:** Firmware `1.1.3`–`1.1.6` whitelist, `0xBFFF` alarm mask, GATT write ≠ execution, `UNKNOWN` no-auto-retry, `F_FULLFSYNC` barriers, and `live/` vs `mock-sandbox/` physical isolation stay 100% intact. Unit tests, offline 4-protocol `AiMockDemoEngine`, offline `LocalDocumentTextExtractor` tests, and dual-device simulator XCUITests are `单测 / Mock / 模拟器已验`; real DeepSeek / OpenAI-compatible / Claude / Gemini API Key end-to-end streaming, live camera/photo recognition, real cloud `/v1/tools/ocr`, real LAN Ollama/LM Studio connectivity, and physical-machine automatic 3-line shot review MUST be labeled **`待真机/真实 Key 验收`**.

## Review Focus

1. **Four Native Wire-Protocol Adapters, ATS Local Networking, Gemini Header-Only Key, Empty-Key LAN Ollama & Strict Terminal SSE:** `Config/Info.plist` MUST add ONLY `NSAppTransportSecurity -> NSAllowsLocalNetworking = true` (NEVER `NSAllowsArbitraryLoads`); `deepseekOfficial` MUST enforce exact string equality against the 4 hardcoded DeepSeek HTTPS URLs; `geminiNative` MUST send API keys STRICTLY via `x-goog-api-key` header (NEVER in URL query strings), enforce no-`[DONE]` completion strictly requiring a valid `candidates[0].finishReason` before clean HTTP EOF, support `functionCall` with or without `id` pairing `functionResponse` cleanly, and preserve Gemini `thoughtSignature` verbatim in `AiProtocolHistory`; `openAICompatible && allowLocalNetworkHTTP` with empty Keychain slot MUST omit `Authorization` completely (never failing `AiKeyCodec` or sending empty `Bearer `, while still checking `revision` + `sendPermit()`), whereas all HTTPS cloud profiles enforce `8...512` visible ASCII keys; `AiEndpointPolicy` MUST allow `http://` ONLY on opt-in LAN `openAICompatible` loopback/RFC1918/`.local` and unconditionally block public plaintext HTTP and `169.254.0.0/16` (`169.254.169.254`) / `fe80::/10` / `0.0.0.0` / `::`; all 4 adapters MUST use `URLSessionConfiguration.ephemeral`, block every `3xx` redirect (`willPerformHTTPRedirection -> nil`), read `0` bytes on HTTP `!= 400`, classify HTTP `400` (`<= 2s`, `<= 4,096 B`, depth `<= 16`) into closed-set enums, scrub credentials via `memset_s`, retry ONLY on pre-write connect failures (`<= 5`, `1..16s`), and execute zero partial tools on length truncation → pinned in **Task 1 & Task 3**.
2. **Per-Profile Keychain Isolation, Decoupled `revision` vs Per-Profile `credentialEpoch`, `ai/` Exclusion & 23-Group Backup:** `StorageSandbox.aiDirectory` (`<root>/ai/`, `0o700` + `isExcludedFromBackup = true`) MUST be in `allSubdirectories` and `"ai/"` in `AppBackupSpec.excludedArtifacts`; multi-provider non-sensitive metadata MUST live ONLY in `<root>/ai/provider_profiles_v1.json` (zero API keys on disk, zero 24th `PreferenceGroup`), preserving 100% Android 23-group ZIP roundtrip for `files/ai_automatic_shot_review_attempts_v1.json` and `prefs/ai_reasoning.json`; Live MUST isolate each Profile's API key in its own Keychain slot (`AfterFirstUnlockThisDeviceOnly`, `Synchronizable = false`) while Mock uses `InMemoryCredentialVault`; switching Provider/Model, editing Base URL, or saving/deleting any Key MUST increment process-monotonic `revision` (aborting all in-flight tasks & pending proposals/tickets immediately), while per-profile `credentialEpoch` UUID (in non-backup `ai_credentials_v1`) rotates **ONLY when saving/deleting that Profile's API Key or changing its `baseURL`** so normal model/provider switches preserve encrypted sessions, attachments, and automatic shot-review grants; ciphertext with missing master key MUST fail closed until explicit `preserveUnreadable()` byte-readback verification → pinned in **Task 1 & Task 2**.
3. **Capability Matrix Degradation, Lossless 200k Compaction & 15/16 Zero-Write Tools via `DomainBridge`:** `web_search` MUST be declared and callable ONLY on `deepseekOfficial` (`<= 4`/turn, public `http/https` filter, recoverable `search_budget_exhausted`), while `openAICompatible`, `anthropicNative`, and `geminiNative` declare the exact 15 local tools; `supportsVision == false` (including `deepseek-v4-pro`) MUST block image attachments in both UI and send boundary with zero `GET /models` probes or silent fallback; 200k compaction (`>= min(200_000, profileWorkingBudget)`, `>= 75%` protocol, `>= 6 MiB` inline images) MUST run single toolless compaction on the active Provider/Model, keep latest turn when feasible, omit `> 2,048`-char tool outputs on overflow, persist atomic checkpoint before resuming, and NEVER drop history or auto-retry on `.compactFailed`; all 4 draft proposals MUST route through `HoyiData/DomainBridge/` (`transcribe_screenshot` duplicate-key scan + `sourceAttachmentId` check + schema-3 mapping + dual-scale `StartPolicy`, 25-field bean baseline, `> 2.0 bar` sequence warning, `selectedHistoryId` isolation) and `DomainEditorDraftTokens` → pinned in **Task 4 & Task 5**.
4. **EXIF-Stripped Images, Dual-Track Document Extraction (`LocalDocumentTextExtractor` vs DeepSeek Paid OCR) & Multi-Provider Auto Shot Review Restore Concurrency:** `AiAttachmentImages` MUST strip 100% EXIF/GPS/IPTC/XMP across JPEG/PNG/WebP/HEIC (`<= 3,200 px / 6 MP`, `<= 1 MiB`) and reject animated APNG/WebP/GIF; `AiAttachmentDocuments` MUST reject `.doc/.ppt` and ZIP bombs (`<= 512` entries, `<= 32 MiB`, `<= 200x`) with zero network before confirmation, persist `AiOcrRecord(.inFlight)` BEFORE DeepSeek `/v1/tools/ocr` (converging interrupts/restarts to `.unknown` with zero retry and blocking `.incomplete`), and run zero-cost offline `LocalDocumentTextExtractor` (`PDFKit` + `Vision` zh/en + pure Swift ZIP/XML DOCX/PPTX) for non-DeepSeek providers & local-free mode; `AutomaticShotReviewController` MUST use active/designated Provider with dual grant (`revocationUnconfirmed` red alert on dual revoke failure), `<= 96` measured-only points (zero PII/notes/bean/curve/ID), `PENDING` persisted via `ShotReviewAttemptsStore.reserve(shotId)` BEFORE network (never replayed), strict 3-slot single-line JSON (`1..115`, total `<= 360`, zero truncation); `AppShellStore.restoreBackup` MUST call `prepareForBackupRestore()` before disk swap and `reloadAfterBackupRestore()` after → pinned in **Task 6, Task 7 & Task 8**.
5. **Four-Protocol Offline `AiMockDemoEngine`, Multi-Provider 6-Tab Universal UI, Settings Two-Pane UITest Zero-Regression & 1 MB Stack Safety:** Mock mode MUST run 100% offline via `AiMockDemoEngine` supporting switching across all 4 demo Provider Profiles (0 network, 0 Live Keychain, 4 proposals opening Mock native editors and saving only into `mock-sandbox/`); 6 top-level tabs remain unchanged; `AiTopControlBarView` compactly switches Provider+Model and opens `AiProviderManagerView` (add/edit/test connection/delete, write-only `SecureField`); `AiSettingsSectionCard` sits at the bottom of `AppSettingsM1View` left column (right after `chartDisplayCard`) preserving 0pt displacement for all existing Settings UITests; `ExtractionView` 6pt dot keeps 0pt layout shift; `AiCurveProposalCardView` reuses pressure-blue/flow-cyan `CurveStageSparklineView`; user-facing copy exposes zero internal enum strings (`IN_FLIGHT`/`UNKNOWN`/`READY`/`revision`); `AiTranscriptListView` binds explicit `.id(...)` on `LazyVStack`; all new views apply `.hoyiTypeBoundary()` passing Release `arm64` audit (`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`) → pinned in **Task 9, Task 10, Task 11 & Task 12**.

---

## File Structure

```text
Package.swift                                            # Modify: add HoyiAI library/target & HoyiAITests testTarget
project.yml                                              # Modify: add HoyiAI product dependency to single HoyiApp target
Config/Info.plist                                        # Modify: add NSAppTransportSecurity -> NSAllowsLocalNetworking = true (strictly NO NSAllowsArbitraryLoads)
Sources/
├── HoyiData/
│   ├── StorageSandbox.swift                             # Modify: add aiDirectory (<root>/ai/, 0o700 + isExcludedFromBackup = true) into allSubdirectories
│   ├── AppBackupSpec.swift                              # Modify: append "ai/" to excludedArtifacts (keeping 23-group PreferenceGroup unchanged)
│   └── PreferencesStore.swift                           # Modify: add typed readAiReasoningEffortRaw / writeAiReasoningEffortRaw helpers on PreferenceGroup.aiReasoning
├── HoyiAI/                                              # Create: pure Swift 6 SwiftPM module (deps: HoyiProtocol, HoyiSession, HoyiData, HoyiDiagnostics)
│   ├── HoyiAIModule.swift                               # Create: module anchor
│   ├── Core/
│   │   ├── AiProviderProtocol.swift                     # Create: deepseekOfficial | openAICompatible | anthropicNative | geminiNative + AiProviderCapabilities
│   │   ├── AiProviderProfile.swift                      # Create: AiProviderProfile, AiDocumentExtractionMode, AiProviderPresetCatalog (DeepSeek/OpenAI/OpenRouter/SiliconFlow/DashScope/Kimi/Zhipu/Ollama-LM Studio/Claude/Gemini)
│   │   ├── AiModelPolicy.swift                          # Create: DeepSeek curated catalog (deepseek-flash / deepseek-v4-pro) + vision/context policy helpers
│   │   ├── AiReasoningEffort.swift                      # Create: low / high / max enum mapped to PreferenceGroup.aiReasoning ("effort")
│   │   ├── AiChatPolicy.swift                           # Create: exact bounded constants (512 KiB input, 64k output, 16 tools, 4 searches, 50 reqs, 120s, 16 MiB)
│   │   ├── AiContextPolicy.swift                        # Create: 262,144 working / 249,856 input / 200,000 compact / 6 MiB compact-image / 8 MiB hard-image
│   │   ├── AiConsentPolicy.swift                        # Create: provider consent versioning in non-backed-up "ai_consent" group
│   │   ├── AiDiagnostics.swift                          # Create: closed-set AiDiagnosticRecorder writing sanitized events to TraceStore
│   │   └── AiErrorPresentation.swift                    # Create: closed-set AiFailure / AiFailureKind (zero raw body/key/URL leakage, redacted descriptions)
│   ├── Security/
│   │   ├── AiProviderProfileStore.swift                 # Create: actor storing non-sensitive profiles in <root>/ai/provider_profiles_v1.json (0700, zero keys, atomic F_FULLFSYNC)
│   │   ├── AiKeyStore.swift                             # Create: AiKeyCodec (8..512 visible ASCII), per-profile Keychain/InMemory slots, monotonic revision, epoch UUID, observers, memset_s
│   │   ├── AiSessionStore.swift                         # Create: AES-256-GCM + epoch AAD, <=32 MiB, per-profile/model slots, fail-closed + verified preserveUnreadable()
│   │   ├── AiAttachmentVault.swift                      # Create: AES-256-GCM + epoch AAD encrypted vault (ai/attachments/v1/), <=128 items / <=64 MiB, F_FULLFSYNC
│   │   ├── AiPrivateImageVault.swift                    # Create: Magic 0x484F5932 + epoch + SHA-256 private image vault (ai/attachments/images_v2/), <=128 items / <=64 MiB
│   │   └── AiUsageStore.swift                           # Create: non-sensitive ai/ai-usage-v1.json counters (<=64 KiB) per profile/model
│   ├── Transport/
│   │   ├── AiCanonicalWire.swift                        # Create: AiCanonicalTurnRequest, AiStreamEvent, AiToolCall, AiToolResult, AiCanonicalCompletion, AiProviderWireAdapter protocol
│   │   ├── AiEndpointPolicy.swift                       # Create: 4 hardcoded DeepSeek HTTPS URLs + HTTPS-only custom Base URL validator + SSRF firewall (blocks 169.254.0.0/16, fe80::/10, public HTTP; opt-in LAN HTTP strictly for openAICompatible loopback/RFC1918/.local)
│   │   ├── AiSafeTransport.swift                        # Create: URLSessionConfiguration.ephemeral, willPerformHTTPRedirection -> nil, credential injection + memset_s, connection test ping
│   │   ├── AiHttpErrorPolicy.swift                      # Create: zero-byte read on != 400; <=2s / <=4096B / depth <=16 closed-set 400 classifier across all 4 protocols
│   │   ├── AiRetryPolicy.swift                          # Create: pre-write connect-only <=5 retries (1/2/4/8/16s) sharing 120s budget, cancellable on key/profile mutation
│   │   ├── AiSseLineReader.swift                        # Create: shared bounded streaming SSE line/event framer (\r\n/\n/\r, strict UTF-8, wire byte cap)
│   │   ├── DeepSeekOfficialAdapter.swift                # Create: DeepSeek native SSE ([DONE], single choice[0], thinking/reasoning_effort/safety_check, content_filter/refusal, length AiPartialCompletion)
│   │   ├── OpenAICompatibleAdapter.swift                # Create: OpenAI Chat Completions SSE (tool_calls delta reassembly, reasoning_content/reasoning, image_url, [DONE] check)
│   │   ├── AnthropicNativeAdapter.swift                 # Create: Claude /v1/messages SSE (x-api-key, anthropic-version: 2023-06-01, message_start/content_block_*/message_delta/message_stop, thinking budget + signature, base64 image, tool_use/tool_result)
│   │   ├── GeminiNativeAdapter.swift                    # Create: Gemini :streamGenerateContent?alt=sse (x-goog-api-key header ONLY, zero URL query key, parts text/thought/functionCall/inlineData, thinkingConfig, safety & finishReason check)
│   │   ├── AiWebSearch.swift                            # Create: DeepSeek-only POST /v1/tools/search + public http/https URL filter (rejects IP/local/userinfo/non-80·443)
│   │   ├── AiDocumentOcrClient.swift                    # Create: DeepSeek-only POST /v1/tools/ocr multipart (purpose=text_recognition, generic document.<ext>, 185s/195s, strict JSON)
│   │   └── AiDocumentUploadClient.swift                 # Create: isolated DeepSeek POST /files multipart (purpose=rich_layout_recognition, 86400s, 150s/255s; NOT mounted in default chat)
│   ├── Agent/
│   │   ├── AiProtocolHistory.swift                      # Create: <=3 MiB / <=32,768 messages, 3-state reasoning_content & Anthropic thinking signature preservation, redacted CustomStringConvertible
│   │   ├── AiRequestBudget.swift                        # Create: per-turn tool/search/model-request/tool-output-bytes/wall-timeout guard
│   │   ├── AiContextCompactor.swift                     # Create: 32+(ascii+1)/2+nonAscii estimator, 200k/75%/6 MiB trigger, >2048 tool omission, active-provider single toolless summary, lossless failure
│   │   ├── AiStreamPreview.swift                        # Create: in-memory redacted streaming reasoning/content/tool-step snapshot
│   │   ├── AiMarkdown.swift                             # Create: bounded 64k-char / 2,048-token AST, safeHttpUrl check, plain-text image links, narrow-screen key-value table model
│   │   ├── AiPromptTemplates.swift                      # Create: system prompts (untrusted dataOnly/web/summary boundaries) + 7 quick prompt templates
│   │   └── AiChatEngine.swift                           # Create: actor routing active profile -> wire adapter with headroom check, 200k compaction, bounded tool loop & atomic session commit
│   ├── Tools/
│   │   ├── AiReadOnlyDataSource.swift                   # Create: read-only protocol backed by HoyiData/DomainBridge (DomainReadOnlyQuery & ExtractionSamplesProjection)
│   │   ├── AiCurveCard.swift                            # Create: present_curve_cards collector (<=100 candidates, <=10 displayed, fingerprint verification, writes: false)
│   │   ├── AiCurveDetail.swift                          # Create: custom_curve_document / factory copyTemplate helper
│   │   ├── AiHoyiScreenshotProposal.swift               # Create: transcribe_screenshot envelope guard delegating to DomainCurveProposalValidator.transcribeScreenshot
│   │   ├── AiProposalSessionCoordinators.swift          # Create: per-turn caps (<=1 curve + <=2 action, <=1 per domain, <=2 total pending), cancelAll(), DomainEditorDraftTokens bridge
│   │   └── AiToolRegistry.swift                         # Create: capability-gated 15 local tools + DeepSeek-only web_search (total 16), JSON schema normalizer & dispatcher
│   ├── Attachments/
│   │   ├── AiAttachment.swift                           # Create: AiAttachmentKind (.image/.text/.document/.ocrText), AiPreparedAttachment, AiOcrRecord, draft cap (<=3 / <=20 MiB)
│   │   ├── AiAttachmentImages.swift                     # Create: ImageIO/CoreGraphics JPEG/PNG/WebP/HEIC -> EXIF-stripped JPEG <=1 MiB (<=3200px / 6 MP), reject APNG/WebP/GIF animations
│   │   ├── LocalDocumentTextExtractor.swift             # Create: Apple-native offline PDFKit + Vision (VNRecognizeTextRequest zh-Hans/en-US) + pure Swift zlib/XMLParser DOCX/PPTX extractor (<=1 MiB, zero network)
│   │   ├── AiAttachmentDocuments.swift                  # Create: UTF-8 text <=128 KiB BiDi/control check; PDF/DOCX/PPTX <=10 MiB ZIP-bomb guard; dual-track DeepSeek paid OCR (.inFlight -> /v1/tools/ocr -> .unknown/.incomplete) vs LocalDocumentTextExtractor
│   │   └── AiAttachmentConversation.swift               # Create: draft attachment lifecycle, supportsVision blocking, OCR confirm/local-extract/cancel/cleanup orchestration
│   ├── ShotReview/
│   │   ├── ShotReviewPreferences.swift                  # Create: dual-gate authorization (ai_automatic_shot_review_setting_v1 + Keychain grant), optional reviewProfileId, revocationUnconfirmed state
│   │   ├── ShotReviewWire.swift                         # Create: ShotReviewWire.eligible, <=96 measured-only point thinning (zero PII/notes/IDs), strict 3-slot JSON parser
│   │   ├── AutomaticShotReviewController.swift          # Create: app-lifecycle actor reserving PENDING via ShotReviewAttemptsStore before active/designated provider toolless call, backup-restore cancellation
│   │   └── CompletionShotReview.swift                   # Create: one-shot exact completionShotId ticket (invalidated on profile/key change / backup restore)
│   └── Mock/
│       └── AiMockDemoEngine.swift                       # Create: 100% offline 4-protocol Mock advisor reading mock-sandbox/, preset profiles for DeepSeek/OpenAI/Claude/Gemini, simulated SSE/15·16 tools/4 real DomainBridge proposals/OCR & local extract/3-line synthetic review
└── HoyiApp/
    ├── Shell/
    │   ├── AppShellStore.swift                          # Modify: own AppAiCoordinator, post-shot automatic review trigger, mode-switch teardown
    │   ├── AppShellStore+M2.swift                       # Modify: call prepareForBackupRestore() before restoreBackup & reloadAfterBackupRestore() after
    │   ├── AppShellStore+M5bAI.swift                    # Create: read-only DomainBridge adapter, AI sheet routing, reasoning effort sync, completion review ticket
    │   └── AdaptiveRootShell.swift                      # Modify: host root HOYI.AI Sheet presentation & 4-domain draft editor handoff without altering 6-Tab shell
    ├── AI/                                              # Create: flat Universal SwiftUI views with .hoyiTypeBoundary()
    │   ├── AppAiCoordinator.swift                       # Create: @MainActor coordinator bridging Live 4-protocol HoyiAI / Mock 4-protocol AiMockDemoEngine to SwiftUI
    │   ├── AiChatViewModel.swift                        # Create: @MainActor @Observable workbench view model (stream state, multi-profile switch, reasoning effort, dual-track OCR strip, proposals)
    │   ├── AiWorkbenchView.swift                        # Create: iPad landscape dual-pane Sheet (<=760pt + collapsible 288pt sidebar) & iPhone 18 Pro Max full-screen Sheet
    │   ├── AiTopControlBarView.swift                    # Create: single top bar with compact Provider+Model switcher capsule, reasoning capsule, MOCK pill, overflow menu
    │   ├── AiTranscriptListView.swift                   # Create: LazyVStack bound to explicit theme|profile|model|session .id(...), empty-state cards, auto-scroll
    │   ├── AiMessageBubbleViews.swift                   # Create: user/assistant bubbles, bounded AiMarkdown renderer, external link confirmation alert
    │   ├── AiStreamProgressView.swift                   # Create: collapsible reasoning & read-only tool-step progress strip + retry countdown
    │   ├── AiCurveProposalCardView.swift                # Create: curve proposal & recommendation cards reusing pressure-blue/flow-cyan CurveStageSparklineView
    │   ├── AiActionProposalCardView.swift               # Create: bean v3 diff card, sequence card (SequenceTimelinePreviewView + >2.0 bar alarm-red warning), review diff card
    │   ├── AiComposerDockView.swift                     # Create: .safeAreaInset(edge: .bottom) composer, keyboard-hiding template strip, supportsVision-gated + menu, IME-safe Enter
    │   ├── AiOcrConfirmStripView.swift                  # Create: DeepSeek paid OCR confirmation strip vs offline local extraction status strip (zero internal enum strings)
    │   ├── AiProviderManagerView.swift                  # Create: multi-profile list/active switch, Add/Edit/Test Connection/Delete profiles across 4 protocols + presets, write-only SecureField (clear on background/disappear + explicit paste), auto shot review Profile & dual-gated toggle + revocationUnconfirmed red alert
    │   ├── AiUsageSheetView.swift                       # Create: session & device usage counters sheet with non-billing disclaimer
    │   ├── AiAutoShotReviewCardView.swift               # Create: 3-line structured History detail card (good/deviation/nextCup) + "AI 深入分析本杯"
    │   ├── AiSettingsSectionCard.swift                  # Create: Settings left-column bottom AI section card (open chat / Provider & Key manager / active model / effort / auto-review / usage)
    │   ├── AiPickerBridges.swift                        # Create: PHPickerViewController, UIImagePickerController (.camera), UIDocumentPickerViewController wrappers
    │   └── AiEditorHandoffSheets.swift                  # Create: DomainEditorDraftTokens prefill handoff to CustomCurveEditorView / Bean sheets / CurveSequenceEditorView / BrewReviewDraftSheet
    ├── Curves/
    │   ├── CustomCurveEditorView.swift                  # Modify: accept optional draftToken save closure calling DomainEditorDraftTokens.shared.saveCurve
    │   └── CurveSequenceEditorView.swift                # Modify: accept optional draftToken prefill & save closure calling DomainEditorDraftTokens.shared.saveSequence
    ├── Beans/
    │   ├── BeanEditorSheets.swift                       # Modify: accept optional DomainBeanProposal prefill & commitBean callback on Add/Edit sheets
    │   └── BeansWorkbenchView.swift                     # Modify: add header "问 HOYI.AI" trigger
    ├── Home/
    │   ├── HomeView.swift                               # Modify: add primary toolbar "HOYI.AI" trigger (preserving 6-Tab shell & 0pt boiler/preheat invariants)
    │   └── CurvesM1PickerView.swift                     # Modify: add header "问 HOYI.AI" trigger
    ├── History/
    │   └── HistoryListAndDetailView.swift               # Modify: embed AiAutoShotReviewCardView + "AI 深入分析本杯" (exact shotId) between chart & personal review
    ├── Extraction/
    │   └── ExtractionView.swift                         # Modify: add 6pt status dot (0pt layout shift) on tools button & post-shot auto-review sheet/deep-analysis button
    └── Devices/
        └── AppSettingsM1View.swift                      # Modify: append AiSettingsSectionCard at bottom of left column (after chartDisplayCard) for 0 UITest regression
Tests/
├── HoyiDataTests/
│   └── M5bSandboxAndBackupIsolationTests.swift          # Create: aiDirectory 0o700 + isExcludedFromBackup, "ai/" backup exclusion, 23-group + review ledger roundtrip
├── HoyiAITests/
│   ├── Support/AiTestStubs.swift                        # Create: thread-safe URLProtocol stub, synthetic JPEG/HEIC/APNG/ZIP/PDF/DOCX/PPTX builders, ReadOnly fixture source
│   ├── M5bSecurityAndSessionTests.swift                 # Create: per-profile Keychain/InMemory isolation, provider_profiles_v1 zero-key persistence, epoch/revision instant cancel, AES-GCM AAD, fail-closed + preserveUnreadable
│   ├── M5bTransportAndFourProtocolsTests.swift          # Create: all 4 native SSE adapters (DeepSeek/OpenAI/Anthropic/Gemini), Gemini header-only key assertion, SSRF firewall (169.254.169.254/public HTTP/LAN HTTP opt-in), redirect block, zero-byte !=400, closed-set 400, pre-write 5x retry
│   ├── M5bAgentAndCompactionTests.swift                 # Create: multi-profile/model slots, supportsVision image blocking, 200k compaction keep-last-turn & >2048 tool omission, lossless .compactFailed across providers
│   ├── M5bToolsAndProposalsTests.swift                  # Create: capability-gated 15 vs 16 tools (web_search DeepSeek-only), <=16 tool / <=4 search caps, public URL filter, screenshot duplicate-key + schema 3, anti-ABA proposals
│   ├── M5bAttachmentsAndDualOcrTests.swift              # Create: EXIF/GPS 0-byte strip, <=1 MiB JPEG, animation rejection, BiDi text guard, ZIP bomb, DeepSeek inFlight-before-network OCR + offline LocalDocumentTextExtractor (PDFKit/Vision/DOCX/PPTX)
│   ├── M5bShotReviewAndMockTests.swift                  # Create: dual grant + revocationUnconfirmed, <=96 thinning, PENDING-before-network, strict 3-slot parser across providers, 4-protocol offline AiMockDemoEngine
│   └── M5bRestoreConcurrencyTests.swift                 # Create: prepareForBackupRestore() cancelling in-flight review/chat/OCR & invalidating tokens + reloadAfterBackupRestore()
└── UITests/HoyiAppUITests/
    └── HoyiAppSimulatorSmokeTests.swift                 # Modify: add M5b dual-device 4-protocol Mock E2E regression assertions
```

---

## Wave 1: Data Sandbox Isolation, SwiftPM Wiring & Per-Profile Security / 4-Protocol Transport Foundations

> **Parallelism:** Complete **Task 1** first so `Package.swift`, `StorageSandbox.aiDirectory`, and `AppBackupSpec.excludedArtifacts` are in place. Once Task 1 lands, **Task 2** (`HoyiAI/Core` + `Security`) and **Task 3** (`HoyiAI/Transport` — all 4 native protocol adapters + SSRF firewall) own strictly disjoint files and run in parallel.

### Task 1: `StorageSandbox.aiDirectory`, ATS `NSAllowsLocalNetworking`, 23-Group Backup Exclusion & `HoyiAI` SwiftPM/XcodeGen Scaffolding (`HoyiData`, `Config/Info.plist`, `Package.swift`, `project.yml`)

**Files:**
- Modify: `Sources/HoyiData/StorageSandbox.swift`
- Modify: `Sources/HoyiData/AppBackupSpec.swift`
- Modify: `Sources/HoyiData/PreferencesStore.swift`
- Modify: `Config/Info.plist`
- Modify: `Package.swift`
- Modify: `project.yml`
- Create: `Sources/HoyiAI/HoyiAIModule.swift`
- Test: `Tests/HoyiDataTests/M5bSandboxAndBackupIsolationTests.swift`

**Interfaces:**
- Consumes: `StorageSandbox`, `AppBackupEngine`, `AppBackupSpec`, `PreferencesStore`, `ShotReviewAttemptsStore`, `PassthroughDocumentValidator`.
- Produces:
  - `StorageSandbox.aiDirectory: URL { rootDirectory.appendingPathComponent("ai", isDirectory: true) }` included in `StorageSandbox.allSubdirectories`; `prepareDirectories(fileManager:)` ensures `0o700` permissions AND sets `URLResourceValues.isExcludedFromBackup = true` on `aiDirectory`.
  - `AppBackupSpec.excludedArtifacts` appends `"ai/"` while keeping `PreferenceGroup.allCases.count == 23` (NEVER adding a 24th group).
  - `PreferencesStore`:
    - `public static let aiReasoningEffortKey = "effort"`
    - `public func readAiReasoningEffortRaw() throws -> String?` (`PreferenceGroup.aiReasoning`)
    - `public func writeAiReasoningEffortRaw(_ raw: String) throws` (`PreferenceGroup.aiReasoning`)
  - `Config/Info.plist`: adds `NSAppTransportSecurity` dictionary with ONLY `NSAllowsLocalNetworking = true` (strictly NO `NSAllowsArbitraryLoads` key) so iOS 17+ ATS allows opt-in LAN HTTP Ollama/LM Studio (`http://192.168.x.x:11434/v1` / `.local`) while public HTTP remains blocked at OS level.
  - `Package.swift`: `.library(name: "HoyiAI", targets: ["HoyiAI"])`, `.target(name: "HoyiAI", dependencies: ["HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"])`, `.testTarget(name: "HoyiAITests", dependencies: ["HoyiAI", "HoyiProtocol", "HoyiSession", "HoyiData", "HoyiDiagnostics"])`.
  - `project.yml`: adds `package: OpenHoyiIpad, product: HoyiAI` under single `HoyiApp` target.

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/M5bSandboxAndBackupIsolationTests.swift`**
  - Pin **Review Focus #2**: verify `StorageSandbox.prepareDirectories()` creates `aiDirectory` (`<root>/ai/`) with `0o700` POSIX mode and `resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true`, rejects symlinks at `ai/`, and keeps `.live` vs `.mock` physically disjoint.
  - Verify `PreferenceGroup.allCases.count == 23`, `AppBackupSpec.excludedArtifacts.contains("ai/")`, and `AppBackupSpec.isAllowedArchivePath("ai/provider_profiles_v1.json") == false`.
  - Verify `AppBackupEngine` export/restore roundtrips `files/ai_automatic_shot_review_attempts_v1.json` and `prefs/ai_reasoning.json` (`effort: "high"`), while NEVER exporting any file placed under `ai/` (`provider_profiles_v1.json`, `session/ai_current_session_v1`, `ai-usage-v1.json`) or `prefs/ai_credentials_v1.json` / `ai_automatic_shot_review_setting_v1.json` / `ai_consent.json`.
- [ ] **Step 2: Run `swift test --filter M5bSandboxAndBackupIsolationTests` and confirm failure**
- [ ] **Step 3: Implement `StorageSandbox.swift`, `AppBackupSpec.swift`, `PreferencesStore.swift`, `Config/Info.plist`, `Package.swift`, `project.yml`, and `Sources/HoyiAI/HoyiAIModule.swift`**
- [ ] **Step 4: Run `swift test --filter HoyiDataTests && swift build --target HoyiAI && plutil -lint Config/Info.plist` and confirm 100% PASS (also assert `NSAllowsLocalNetworking == true` and `NSAllowsArbitraryLoads` absent)**
- [ ] **Step 5: Commit `feat(data): isolate StorageSandbox.aiDirectory, add ATS NSAllowsLocalNetworking, and scaffold HoyiAI target`**

---

### Task 2: Core Multi-Provider Models, Per-Profile Keychain + `epoch`/`revision` Instant Abort & Encrypted Vaults (`HoyiAI/Core` & `HoyiAI/Security`)

> *Parallelizable with Task 3 after Task 1.*

**Files:**
- Create: `Sources/HoyiAI/Core/AiProviderProtocol.swift`
- Create: `Sources/HoyiAI/Core/AiProviderProfile.swift`
- Create: `Sources/HoyiAI/Core/AiModelPolicy.swift`
- Create: `Sources/HoyiAI/Core/AiReasoningEffort.swift`
- Create: `Sources/HoyiAI/Core/AiChatPolicy.swift`
- Create: `Sources/HoyiAI/Core/AiContextPolicy.swift`
- Create: `Sources/HoyiAI/Core/AiConsentPolicy.swift`
- Create: `Sources/HoyiAI/Core/AiDiagnostics.swift`
- Create: `Sources/HoyiAI/Core/AiErrorPresentation.swift`
- Create: `Sources/HoyiAI/Security/AiProviderProfileStore.swift`
- Create: `Sources/HoyiAI/Security/AiKeyStore.swift`
- Create: `Sources/HoyiAI/Security/AiSessionStore.swift`
- Create: `Sources/HoyiAI/Security/AiAttachmentVault.swift`
- Create: `Sources/HoyiAI/Security/AiPrivateImageVault.swift`
- Create: `Sources/HoyiAI/Security/AiUsageStore.swift`
- Test: `Tests/HoyiAITests/M5bSecurityAndSessionTests.swift`

**Interfaces:**
- Consumes: `CredentialVault`, `KeychainCredentialVault`, `InMemoryCredentialVault`, `PreferencesStore`, `StorageSandbox`, `DurableFileStore` (`HoyiData`/`HoyiSession`), `TraceStore` (`HoyiDiagnostics`).
- Produces:
  - `public enum AiProviderProtocol: String, Codable, CaseIterable, Equatable, Sendable`: `.deepseekOfficial`, `.openAICompatible`, `.anthropicNative`, `.geminiNative`.
  - `public struct AiProviderCapabilities: Equatable, Sendable`: `supportsVision: Bool`, `supportsReasoningEffort: Bool`, `supportsWebSearch: Bool` (`true` ONLY for `.deepseekOfficial`), `supportsCloudOcr: Bool` (`true` ONLY for `.deepseekOfficial`), `contextWindowTokens: Int`.
  - `public struct AiProviderProfile: Codable, Equatable, Identifiable, Sendable`: `id`, `name`, `protocolKind`, `baseURL` (`nil` / ignored for `.deepseekOfficial`), `modelId`, `supportsVision`, `supportsReasoningEffort`, `allowLocalNetworkHTTP`, `contextWindowTokens`, `documentExtractionMode` (`.deepSeekCloudOcr` vs `.localOffline`), `isBuiltInDefault` — **strictly zero API Key fields**!
  - `public enum AiProviderPresetCatalog`: built-in presets for DeepSeek Official (`deepseek-flash` / `deepseek-v4-pro`), OpenAI Official, OpenRouter, SiliconFlow, DashScope, Kimi, Zhipu, LAN Ollama/LM Studio (`allowLocalNetworkHTTP: true`), Anthropic Claude Native, Google Gemini Native.
  - `public actor AiProviderProfileStore`: persists `<root>/ai/provider_profiles_v1.json` (`0o600` inside `0o700` `aiDirectory`, `F_FULLFSYNC`, default built-in `deepseekOfficial` profile, `activeProfileId`, optional `shotReviewProfileId`; calls `keyStore.notifyActiveSelectionChanged()` on normal active profile/model switches [increments `revision` ONLY] and `keyStore.rotateCredentialEpoch(forProfileId:)` ONLY when a profile's `baseURL` changes).
  - `public enum AiKeyCodec`: `isValid(_ raw: String) -> Bool` (`8...512` visible ASCII `33...126`), `scrub(_ bytes: inout [UInt8])` using `memset_s`.
  - `public final class AiKeyStore: @unchecked Sendable`:
    - Per-profile Keychain account key: `deepseek.api_key.v1` (built-in DeepSeek profile) and `ai.provider.<profileId>.api_key.v1` (all other profiles); plus `ai.session.master_key.v1`, `ai.attachments.master_key.v1`, `ai.auto_shot_review.grant.v1`.
    - Non-backup prefs group `"ai_credentials_v1"` storing per-profile random lowercase UUID `credentialEpoch` (`"epoch"` for built-in DeepSeek, `"epoch_<profileId>"` for all other profiles).
    - **Decoupled mutation API**:
      - `notifyActiveSelectionChanged() -> UInt64`: increments process-monotonic `revision` and fires `observeMutation` immediately (cancelling all in-flight tasks & pending proposals) **WITHOUT rotating any profile's `credentialEpoch`** so normal model/provider switches preserve encrypted sessions, attachments, and automatic shot-review grants.
      - `save(apiKey:forProfileId:)`, `delete(forProfileId:)`, `rotateCredentialEpoch(forProfileId:)` (called on Key save/delete or `baseURL` edit): atomically increments `revision` AND rotates **only that profile's** `credentialEpoch`, fires `observeMutation` outside lock immediately, and fails closed (`failedWrite`) on write error.
    - `withCredentialBytes(forProfileId:expectedRevision:_:)` scrubs temporary byte copy via `memset_s`.
  - `public actor AiSessionStore`: AES-256-GCM + per-profile `credentialEpoch` AAD (`"openhoyi:ai-session:v1:\(profileId):\(credentialEpoch)"`), `<root>/ai/session/`, `<= 32 MiB`, per-profile/model slots preserved across normal switches, `hasTurnHeadroom`, fail-closed on missing master key, verified `preserveUnreadable()`.
  - `public actor AiAttachmentVault`, `public actor AiPrivateImageVault` (`<= 128` items / `<= 64 MiB`), `public actor AiUsageStore` (`ai/ai-usage-v1.json`, `<= 64 KiB`), `public struct AiDiagnosticRecorder`.

- [ ] **Step 1: Write failing tests in `Tests/HoyiAITests/M5bSecurityAndSessionTests.swift`**
  - Pin **Review Focus #2**: `AiProviderProfileStore` writes `<root>/ai/provider_profiles_v1.json` containing ZERO API key strings, defaults to `deepseekOfficial`, and preserves all preset templates; `AiKeyStore` isolates each profile's Keychain key; normal provider/model switch (`notifyActiveSelectionChanged`) increments `revision` and fires `observeMutation` **while keeping every profile's `credentialEpoch`, encrypted sessions, attachments, and automatic shot-review grant intact**; saving/deleting Profile A's key OR changing Profile A's `baseURL` rotates ONLY Profile A's `credentialEpoch` without invalidating Profile B's sessions or grant; Mock `InMemoryCredentialVault` stays 100% isolated from Live Keychain.
  - Pin **Review Focus #2**: `AiSessionStore` encrypts with AES-256-GCM + epoch AAD, rejects cross-epoch decryption, enforces `32 MiB` & `hasTurnHeadroom`, fails closed when ciphertext exists without master key, and allows fresh session only after verified `preserveUnreadable()`.
  - Verify `AiAttachmentVault` / `AiPrivateImageVault` quotas (`128` / `64 MiB`), tampered tag/SHA-256 rejection, and redacted `CustomStringConvertible` on all sensitive structs.
- [ ] **Step 2: Run `swift test --filter M5bSecurityAndSessionTests` and confirm failure**
- [ ] **Step 3: Implement all files under `Sources/HoyiAI/Core/` and `Sources/HoyiAI/Security/`**
- [ ] **Step 4: Run `swift test --filter M5bSecurityAndSessionTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(ai): implement multi-provider profile store, per-profile Keychain epoch/revision store, and encrypted vaults`**

---

### Task 3: Four Native Wire-Protocol Adapters, SSRF Firewall, No-Redirect Transport & Strict SSE (`HoyiAI/Transport`)

> *Parallelizable with Task 2 after Task 1.*

**Files:**
- Create: `Sources/HoyiAI/Transport/AiCanonicalWire.swift`
- Create: `Sources/HoyiAI/Transport/AiEndpointPolicy.swift`
- Create: `Sources/HoyiAI/Transport/AiSafeTransport.swift`
- Create: `Sources/HoyiAI/Transport/AiHttpErrorPolicy.swift`
- Create: `Sources/HoyiAI/Transport/AiRetryPolicy.swift`
- Create: `Sources/HoyiAI/Transport/AiSseLineReader.swift`
- Create: `Sources/HoyiAI/Transport/DeepSeekOfficialAdapter.swift`
- Create: `Sources/HoyiAI/Transport/OpenAICompatibleAdapter.swift`
- Create: `Sources/HoyiAI/Transport/AnthropicNativeAdapter.swift`
- Create: `Sources/HoyiAI/Transport/GeminiNativeAdapter.swift`
- Create: `Sources/HoyiAI/Transport/AiWebSearch.swift`
- Create: `Sources/HoyiAI/Transport/AiDocumentOcrClient.swift`
- Create: `Sources/HoyiAI/Transport/AiDocumentUploadClient.swift`
- Create: `Tests/HoyiAITests/Support/AiTestStubs.swift`
- Test: `Tests/HoyiAITests/M5bTransportAndFourProtocolsTests.swift`

**Interfaces:**
- Consumes: `AiProviderProtocol`, `AiProviderProfile`, `AiKeyStore`, `AiKeyCodec`, `AiFailure`, `AiChatPolicy`, `AiDiagnosticRecorder`.
- Produces:
  - `public enum AiEndpointPolicy`:
    - Hardcoded 4 DeepSeek official URLs (`https://api.deepseek.com/chat/completions`, `/v1/tools/search`, `/v1/tools/ocr`, `/files`) — exact string match, non-editable.
    - `resolveChatURL(for profile: AiProviderProfile) throws -> URL`:
      - Rejects userinfo (`user:pass@`), query, or fragment in custom `baseURL`.
      - Enforces `https://` for `anthropicNative`, `geminiNative`, and `openAICompatible` by default.
      - Strictly blocks link-local & cloud metadata addresses (`169.254.0.0/16`, `169.254.169.254`, `fe80::/10`, `0.0.0.0`, `::`) across ALL protocols and ALL flags.
      - Permits `http://` ONLY when `profile.protocolKind == .openAICompatible && profile.allowLocalNetworkHTTP == true` AND host is strictly loopback (`localhost`, `127.0.0.1`, `::1`), RFC 1918 private IPv4 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`), or `.local` mDNS — NEVER public plaintext HTTP!
      - For `geminiNative`, validates `modelId` matches `\A[A-Za-z0-9._-]{1,128}\z` and builds `<baseURL>/v1beta/models/<modelId>:streamGenerateContent?alt=sse` (ZERO `key=` query parameter!).
  - `public final class AiSafeTransport: Sendable`:
    - `URLSessionConfiguration.ephemeral` (nil cache/cookie/credentialStorage, TLS 1.2+, `httpAdditionalHeaders = nil`; injectable `protocolClasses` for `swift test`).
    - Delegate unconditionally calls `completionHandler(nil)` on `willPerformHTTPRedirection`.
    - Injects credential header (`Authorization: Bearer` / `x-api-key` / `x-goog-api-key`) ONLY after `keyStillCurrent()` + `sendPermit()`, scrubs temp buffer with `memset_s`, and calls `session.invalidateAndCancel()` on completion or key/profile mutation. **Empty-key LAN Ollama/LM Studio rule**: ONLY when `profile.protocolKind == .openAICompatible && profile.allowLocalNetworkHTTP == true` and its Keychain slot is empty, `AiSafeTransport` omits the `Authorization` header cleanly (never throwing `AiKeyCodec` error and never emitting an empty `Bearer `), while STILL enforcing `keyStillCurrent()` (`revision`) and `sendPermit()`; all HTTPS cloud profiles strictly require a valid `8...512` visible ASCII API key.
    - `testConnection(profile:)` executes minimal bounded non-redirect ping without mutating user session.
  - `public enum AiHttpErrorPolicy`: HTTP `!= 400` reads **0 bytes** (`401/403 -> .auth`, `402/429 -> .rateLimit`, others `-> .network`); HTTP `400` reads `<= 4,096 B` under `2s` watchdog with JSON nesting `<= 16` into closed-set `AiProviderReason`/`AiProviderParameter` across DeepSeek, OpenAI, Anthropic, and Gemini error shapes (never exposes raw provider text).
  - `public actor AiRetryState`: pre-write connect-only `<= 5` retries (`1, 2, 4, 8, 16s`), sharing `120s` total window, zero retry after write-start or any HTTP status; zero retry for OCR/upload/auto-shot-review.
  - Four native `AiProviderWireAdapter` implementations mapping to/from `AiCanonicalTurnRequest` / `AiStreamEvent` / `AiToolCall` / `AiToolResult`:
    1. `DeepSeekOfficialAdapter`: `thinking: enabled/disabled`, `reasoning_effort`, `safety_check: high`, single `choice[0]`, strict `[DONE]`, `content_filter`/`refusal` preempt, `length -> AiPartialCompletion` zero tool execution; paired with `AiWebSearch` (`/v1/tools/search`), `AiDocumentOcrClient` (`/v1/tools/ocr`), and isolated `AiDocumentUploadClient` (`/files`).
    2. `OpenAICompatibleAdapter`: standard Chat Completions SSE, `tool_calls` delta reassembly (`0..<count < 16`, JSON object validation), optional `delta.reasoning_content` / `delta.reasoning`, `image_url` base64 data URI when `supportsVision`, strict `finish_reason` + `[DONE]`.
    3. `AnthropicNativeAdapter`: `x-api-key` + `anthropic-version: 2023-06-01`, top-level `system`, `thinking.budget_tokens` mapped from `AiReasoningEffort` (`max_tokens > budget_tokens`), `base64` image block, `tool_use`/`tool_result` + thinking `signature` preservation, strict SSE state machine (`message_start` -> `content_block_start` [`text`/`thinking`/`tool_use`] -> `content_block_delta` [`text_delta`/`thinking_delta`/`signature_delta`/`input_json_delta`] -> `content_block_stop` -> `message_delta` -> mandatory `message_stop`; `max_tokens` -> `AiPartialCompletion` zero tool execution).
    4. `GeminiNativeAdapter`: **`x-goog-api-key` header ONLY (NEVER URL query)**, `systemInstruction`, `contents` (`text`, `inlineData`, `functionCall`, `functionResponse`), `tools.functionDeclarations`, `generationConfig.thinkingConfig` mapped from `AiReasoningEffort`, SSE `candidates[0].content.parts` (`text`, `thought: true`, `functionCall`). **No `[DONE]` sentinel**: terminal completion strictly requires observing a valid `candidates[0].finishReason` followed by clean HTTP EOF (premature EOF without valid `finishReason` fails closed as `.protocol`); `promptFeedback.blockReason`/`SAFETY`/`RECITATION` -> `.refused`; `MAX_TOKENS` -> `AiPartialCompletion` zero tool execution; handles `functionCall` both WITH and WITHOUT `id` (pairing `functionResponse` accurately by `name` + optional `id`) and preserves Gemini `thoughtSignature` verbatim in `AiProtocolHistory`.

- [ ] **Step 1: Create `Tests/HoyiAITests/Support/AiTestStubs.swift` and failing tests in `Tests/HoyiAITests/M5bTransportAndFourProtocolsTests.swift`**
  - Pin **Review Focus #1** — SSRF, empty-key LAN Ollama, redirect & zero-leak matrix:
    - Reject custom Base URL on `deepseekOfficial`; reject `http://example.com/v1` even when `allowLocalNetworkHTTP == true`; reject `http://169.254.169.254/v1`, `https://169.254.169.254/v1`, `http://[fe80::1]/v1`, `http://0.0.0.0:11434/v1`, and `http://localhost:11434/v1` on `anthropicNative`/`geminiNative` or when `allowLocalNetworkHTTP == false`; accept `http://localhost:11434/v1`, `http://192.168.1.50:1234/v1`, and `http://mac-studio.local:11434/v1` ONLY on `openAICompatible` with `allowLocalNetworkHTTP == true`.
    - Assert `openAICompatible && allowLocalNetworkHTTP == true` with empty Keychain slot sends ZERO `Authorization` header (never fails `AiKeyCodec`, never sends `Bearer `), while still cancelling on `revision` bump or denied `sendPermit()`; assert HTTPS cloud profiles with empty Key fail immediately with `.key`.
    - Assert `301`/`302`/`307` redirect returns `nil` and second host NEVER receives `Authorization` / `x-api-key` / `x-goog-api-key`; HTTP `401`/`402`/`429`/`500` reads `0` bytes; HTTP `400` classifies closed-set reasons and never leaks raw text; pre-write connect failure retries `<= 5` (`1..16s`) and aborts on key/profile mutation; write-started/HTTP `500` executes `0` retries.
  - Pin **Review Focus #1** — all 4 native SSE protocol adapters:
    - **DeepSeek**: reasoning + content + tool_calls + `[DONE]`; EOF without `[DONE]` fails; `content_filter`/`refusal` preempts; `length` -> `AiPartialCompletion` zero tool exec; `AiWebSearch.safeUrl` rejects IP/local/userinfo; `AiDocumentOcrClient` uses `document.<ext>`; isolated `AiDocumentUploadClient` enforces `/files`.
    - **OpenAI-compatible**: `tool_calls` multi-chunk reassembly, both `reasoning_content` and `reasoning`, `image_url` data URI, EOF without `[DONE]` fails, `length` -> `AiPartialCompletion`.
    - **Anthropic Native**: verifies `x-api-key` & `anthropic-version: 2023-06-01`, parses full `message_start` -> `thinking_delta`/`signature_delta` -> `text_delta` -> `tool_use`/`input_json_delta` -> `content_block_stop` -> `message_delta` -> `message_stop`; EOF before `message_stop` fails; `stop_reason == "max_tokens"` returns `AiPartialCompletion` zero tool exec; `tool_result` roundtrip matches `tool_use_id`.
    - **Gemini Native**: asserts `request.url?.query` NEVER contains `key=` or secret bytes and `request.value(forHTTPHeaderField: "x-goog-api-key") == secret`; verifies NO `[DONE]` sentinel is expected — valid `candidates[0].finishReason == "STOP"` followed by clean EOF succeeds while premature EOF without `finishReason` fails closed as `.protocol`; parses `thought: true`, `text`, `functionCall` (both WITH and WITHOUT `id`, accurately pairing `functionResponse` by `name` + optional `id`), preserves `thoughtSignature` across turns in `AiProtocolHistory`, `inlineData`, `usageMetadata`, `thinkingConfig`; rejects `promptFeedback.blockReason`/`SAFETY` as `.refused`; `MAX_TOKENS` -> `AiPartialCompletion` zero tool exec; rejects path-traversal `modelId`.
- [ ] **Step 2: Run `swift test --filter M5bTransportAndFourProtocolsTests` and confirm failure**
- [ ] **Step 3: Implement all files under `Sources/HoyiAI/Transport/`**
- [ ] **Step 4: Run `swift test --filter M5bTransportAndFourProtocolsTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(ai): implement 4 native wire-protocol adapters, SSRF firewall, no-redirect transport, and strict SSE`**

---

## Wave 2: Canonical Agent Compaction, 15/16 Zero-Write Tools, Dual-Track Attachments/OCR, Multi-Provider Shot Review & 4-Protocol Mock

> **Parallelism:** After Wave 1 lands, **Tasks 4, 5, 6, and 7** own strictly disjoint directories (`Agent/`, `Tools/`, `Attachments/`, `ShotReview/` + `Mock/`) and can run in parallel.

### Task 4: Canonical Protocol History, Lossless 200k Compaction, Bounded Markdown & Multi-Provider `AiChatEngine` (`HoyiAI/Agent`)

**Files:**
- Create: `Sources/HoyiAI/Agent/AiProtocolHistory.swift`
- Create: `Sources/HoyiAI/Agent/AiRequestBudget.swift`
- Create: `Sources/HoyiAI/Agent/AiContextCompactor.swift`
- Create: `Sources/HoyiAI/Agent/AiStreamPreview.swift`
- Create: `Sources/HoyiAI/Agent/AiMarkdown.swift`
- Create: `Sources/HoyiAI/Agent/AiPromptTemplates.swift`
- Create: `Sources/HoyiAI/Agent/AiChatEngine.swift`
- Test: `Tests/HoyiAITests/M5bAgentAndCompactionTests.swift`

**Interfaces:**
- Consumes: `AiProviderProfile`, `AiProviderProfileStore`, `AiProviderCapabilities`, `AiReasoningEffort`, `AiSessionStore`, `AiUsageStore`, `AiKeyStore`, `AiProviderWireAdapter` (all 4 adapters), `AiRetryState`, `AiToolExecutor`.
- Produces:
  - `public struct AiProtocolHistory: Codable, Equatable, Sendable, CustomStringConvertible`: `<= 3 MiB` UTF-8, `<= 32,768` messages, 3-state `reasoningContent` + optional Anthropic thinking `signature` / Gemini `thoughtSignature` preservation for multi-turn consistency.
  - `public enum AiContextCompactor`: conservative `32 + (ascii + 1) / 2 + nonAscii` estimator (`1,024` per image, `utf8Bytes + 512` per text/OCR, `max(local, reportedIn + reportedOut)`); triggers at `>= min(200_000, profileWorkingBudget)`, protocol `>= 75%`, or inline images `>= 6 MiB`; keeps latest full turn when feasible; replaces `> 2,048`-char historical tool JSON with omission placeholder on overflow; executes single toolless compaction via the **active Provider/Model** (`thinkingEnabled = false`, `max_tokens: 2048`, `60s`); verifies `1...12_000` chars & commits atomic checkpoint before continuing; throws `.compactFailed` on any failure without dropping history or auto-retrying.
  - `public actor AiChatEngine`: resolves active `AiProviderProfile` -> matching wire adapter; enforces `supportsVision` (blocking image attachments when `false`, e.g., `deepseek-v4-pro` or text-only custom profiles, never silently falling back), `hasTurnHeadroom`, `512 KiB` input, `64,000` output, `16` tool calls, `4` searches (DeepSeek only), `50` model requests (`104` steps), `16 MiB` cumulative tool bytes, `120s` wall timeout; atomic profile/model switch cancelling pending proposals first; `cancelActiveTurn()`.
  - `public enum AiMarkdown`: bounded `64,000`-char / `2,048`-token parser, `<= 24,000`-char table expansion, plain-text image syntax `![alt](url)`, `AiWebSearch.safeUrl` link verification.

- [ ] **Step 1: Write failing tests in `Tests/HoyiAITests/M5bAgentAndCompactionTests.swift`**
  - Pin **Review Focus #3**: 200k compaction triggers at `200,000` tokens (and smaller profile context windows cleanly), `75%` protocol size, and `6 MiB` inline images; preserves latest full turn; applies `> 2,048`-char historical tool omission fallback; runs through active adapter (verified on DeepSeek + Anthropic + Gemini stubs); commits atomic checkpoint before main reply; throws `.compactFailed` on timeout/`> 12,000` chars/persist failure leaving 100% of original history untouched with 0 auto-retries.
  - Pin **Review Focus #3**: `deepseek-v4-pro` and custom `supportsVision == false` profiles block image attachments at send boundary without silently falling back to Flash; switching profiles/models cancels proposals and commits atomically before switching UI state.
  - Verify `AiChatEngine` hard-stops at `16` tool calls (`.toolLimit`), `50` model requests, `16 MiB` tool bytes (`.requestLimit`), and `120s` timeout; verify `AiMarkdown` keeps image syntax plain-text and rejects unsafe URLs.
- [ ] **Step 2: Run `swift test --filter M5bAgentAndCompactionTests` and confirm failure**
- [ ] **Step 3: Implement all files under `Sources/HoyiAI/Agent/`**
- [ ] **Step 4: Run `swift test --filter M5bAgentAndCompactionTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(ai): implement multi-provider AiChatEngine, lossless 200k compactor, and bounded Markdown`**

---

### Task 5: Capability-Gated 15/16 Zero-Write Tools & 4 Anti-ABA Draft Proposals over `DomainBridge` (`HoyiAI/Tools`)

**Files:**
- Create: `Sources/HoyiAI/Tools/AiReadOnlyDataSource.swift`
- Create: `Sources/HoyiAI/Tools/AiCurveCard.swift`
- Create: `Sources/HoyiAI/Tools/AiCurveDetail.swift`
- Create: `Sources/HoyiAI/Tools/AiHoyiScreenshotProposal.swift`
- Create: `Sources/HoyiAI/Tools/AiProposalSessionCoordinators.swift`
- Create: `Sources/HoyiAI/Tools/AiToolRegistry.swift`
- Test: `Tests/HoyiAITests/M5bToolsAndProposalsTests.swift`

**Interfaces:**
- Consumes (from M5a `Sources/HoyiData/DomainBridge/`): `DomainReadOnlyQuery`, `ExtractionSamplesProjection`, `DomainProposalModels`, `DomainCurveProposalValidator`, `DomainActionProposalValidator`, `DomainEditorDraftTokens`.
- Produces:
  - `public protocol AiReadOnlyDataSource: Sendable`: strictly read-only snapshots & `DomainBridge` validation/token hooks (zero BLE / zero writable store handles).
  - `public actor AiProposalSessionCoordinators`: enforces `<= 1` curve + `<= 2` action proposals per turn (`<= 1` per domain, `<= 2` total pending -> `{"status":"requires_cancel","saved":false}`), `cancelAll()` on profile/key change & backup restore.
  - `public actor AiCurveCardCollector`: candidate pool `<= 100`, `present_curve_cards` (`<= 10`, `<= 12 KiB`, `writes: false`, fingerprint re-check, atomic replace, `[]` clear).
  - `public struct AiToolRegistry`:
    - `toolDeclarations(for capabilities: AiProviderCapabilities) -> [AiCanonicalToolDeclaration]`: returns **16 tools** when `capabilities.supportsWebSearch == true` (`deepseekOfficial`), and **exact 15 local tools** (omitting `web_search`) for `openAICompatible`, `anthropicNative`, and `geminiNative`.
    - Dispatch rejects `web_search` if called when `capabilities.supportsWebSearch == false` (`unavailable`), enforces `<= 4` searches with recoverable `search_budget_exhausted` on `deepseekOfficial`, and routes all 4 draft proposals (`propose_custom_curve` including `transcribe_screenshot`, `propose_bean_entry`, `propose_curve_sequence`, `propose_brew_review`) through `HoyiData/DomainBridge/` validators returning `{"status":"awaiting_editor","saved":false}`.

- [ ] **Step 1: Write failing tests in `Tests/HoyiAITests/M5bToolsAndProposalsTests.swift`**
  - Pin **Review Focus #3**: assert `toolDeclarations` exposes exact 16 tools for `deepseekOfficial` and exact 15 tools (zero `web_search`) for `openAICompatible`, `anthropicNative`, and `geminiNative`, with zero write/BLE tools anywhere; verify direct invocation of `web_search` under non-DeepSeek profile is refused cleanly.
  - Pin **Review Focus #3**: verify `curves` + `present_curve_cards` atomic fingerprint verification; `extraction_samples` stays strictly 12 columns on `v5` lever shots and enforces `selectedHistoryId`/`authorizedShotId`; `web_search` stops at 4 calls returning recoverable `search_budget_exhausted`.
  - Pin **Review Focus #3**: verify all 4 proposal tools across any provider return `awaiting_editor`/`saved:false`, enforce `<= 1` curve + `<= 2` action / `requires_cancel`, reject duplicate JSON keys & untrusted `sourceAttachmentId` in `transcribe_screenshot`, map valid screenshot into schema-3 validated under both scale modes, reject invalid `defaultCurveId`, flag `> 2.0 bar` sequence channeling risk, and reject stale `revision` / modified 25-field bean baseline / modified review notes on editor commit.
- [ ] **Step 2: Run `swift test --filter M5bToolsAndProposalsTests` and confirm failure**
- [ ] **Step 3: Implement all files under `Sources/HoyiAI/Tools/`**
- [ ] **Step 4: Run `swift test --filter M5bToolsAndProposalsTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(ai): implement capability-gated 15/16 zero-write tools and anti-ABA proposals over DomainBridge`**

---

### Task 6: EXIF-Stripped Image Pipeline & Dual-Track Document Text Extraction (DeepSeek Cloud OCR vs Apple-Native Offline `LocalDocumentTextExtractor`) (`HoyiAI/Attachments`)

**Files:**
- Create: `Sources/HoyiAI/Attachments/AiAttachment.swift`
- Create: `Sources/HoyiAI/Attachments/AiAttachmentImages.swift`
- Create: `Sources/HoyiAI/Attachments/LocalDocumentTextExtractor.swift`
- Create: `Sources/HoyiAI/Attachments/AiAttachmentDocuments.swift`
- Create: `Sources/HoyiAI/Attachments/AiAttachmentConversation.swift`
- Test: `Tests/HoyiAITests/M5bAttachmentsAndDualOcrTests.swift`

**Interfaces:**
- Consumes: `AiAttachmentVault`, `AiPrivateImageVault`, `AiDocumentOcrClient`, `AiSessionStore`, `AiProviderProfile`, `PDFKit`, `Vision`, `zlib`.
- Produces:
  - `public enum AiAttachmentImages`: JPEG/PNG/WebP + HEIC/HEIF -> `ImageIO`/`CoreGraphics` downsample `<= 3,200 px / 6 MP`, reject animated APNG/WebP/GIF, **0-byte EXIF/GPS/IPTC/XMP strip**, binary-search JPEG `<= 1 MiB`.
  - `public actor LocalDocumentTextExtractor`:
    - Pure Apple-native, 100% offline, zero-cost extraction after container & ZIP-bomb validation:
      - **PDF**: `PDFKit.PDFDocument` text layer extraction per page; when a page has sparse/empty text layer (scanned PDF), rasterizes page with bounded pixel cap and runs `Vision.VNRecognizeTextRequest` (`recognitionLanguages = ["zh-Hans", "en-US"]`, `recognitionLevel = .accurate`, cooperative `Task.checkCancellation()`).
      - **DOCX**: pure Swift `zlib` ZIP reader + `XMLParser` over `word/document.xml` extracting paragraph/table text.
      - **PPTX**: pure Swift `zlib` ZIP reader + `XMLParser` over sorted `ppt/slides/slide*.xml` extracting slide text.
    - Formats `[Page N]` / `[Slide N]` headers, enforces `<= 1 MiB` UTF-8 text output, returns `.ready(pages:text:)` or `.incomplete` (never silently truncates without flagging).
  - `public enum AiAttachmentDocuments`:
    - `validateTextAttachment(_:)` (`<= 128 KiB`, strict UTF-8, strip BOM, reject control & BiDi override chars).
    - `validateDocumentContainer(_:fileExtension:)` (PDF/DOCX/PPTX `<= 10 MiB`, reject `.doc/.ppt`, ZIP-bomb guard: `<= 512` entries, filename `<= 256` without `../`/control chars, uncompressed `<= 32 MiB` and `<= max(1 MiB, sourceBytes * 200)`).
  - `public actor AiAttachmentConversation`:
    - Stages encrypted document in `AiAttachmentVault` with **0 network calls**.
    - Routes extraction by active profile capabilities & user mode:
      - `deepseekOfficial` + `.deepSeekCloudOcr`: awaits explicit paid confirmation -> synchronously persists `AiOcrRecord(.inFlight)` BEFORE `/v1/tools/ocr` -> writes `.ocrText` -> converges cancel/restart/timeout to `.unknown` (zero retry) and blocks `.incomplete`.
      - Non-DeepSeek (`openAICompatible` / `anthropicNative` / `geminiNative`) OR `.localOffline`: executes `LocalDocumentTextExtractor` offline (0 network, 0 OCR fee) -> encrypts `.ocrText` in `AiAttachmentVault` -> feeds into 200k budget for the active provider.

- [ ] **Step 1: Write failing tests in `Tests/HoyiAITests/M5bAttachmentsAndDualOcrTests.swift`**
  - Pin **Review Focus #4**: JPEG/PNG/HEIC with embedded EXIF GPS & orientation outputs valid `<= 1 MiB` / `<= 3,200 px` JPEG with 0 EXIF/GPS/IPTC/XMP dictionaries; animated APNG/WebP/GIF rejected; `> 3` attachments or `> 20 MiB` rejected; BiDi text rejected; `.doc/.ppt` & forged ZIP bombs rejected with 0 network calls.
  - Pin **Review Focus #4**: DeepSeek cloud OCR stages with 0 HTTP calls, persists `.inFlight` BEFORE opening `/v1/tools/ocr`, converges interrupt/restart to `.unknown` with 0 retries, and blocks `.incomplete`.
  - Pin **Review Focus #4**: `LocalDocumentTextExtractor` extracts text offline (0 HTTP calls) from synthetic text PDF (via `PDFKit`), synthetic minimal DOCX (`word/document.xml` in ZIP), and synthetic minimal PPTX (`ppt/slides/slide1.xml` in ZIP), rejects ZIP bombs before parsing XML, and encrypts `.ocrText` into `AiAttachmentVault` ready for Claude/Gemini/OpenAI-compatible turns.
- [ ] **Step 2: Run `swift test --filter M5bAttachmentsAndDualOcrTests` and confirm failure**
- [ ] **Step 3: Implement all files under `Sources/HoyiAI/Attachments/`**
- [ ] **Step 4: Run `swift test --filter M5bAttachmentsAndDualOcrTests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(ai): implement EXIF-stripped image pipeline, DeepSeek paid OCR barrier, and native offline LocalDocumentTextExtractor`**

---

### Task 7: Multi-Provider Automatic 3-Line Shot Review & Four-Protocol Offline `AiMockDemoEngine` (`HoyiAI/ShotReview` & `HoyiAI/Mock`)

**Files:**
- Create: `Sources/HoyiAI/ShotReview/ShotReviewPreferences.swift`
- Create: `Sources/HoyiAI/ShotReview/ShotReviewWire.swift`
- Create: `Sources/HoyiAI/ShotReview/AutomaticShotReviewController.swift`
- Create: `Sources/HoyiAI/ShotReview/CompletionShotReview.swift`
- Create: `Sources/HoyiAI/Mock/AiMockDemoEngine.swift`
- Test: `Tests/HoyiAITests/M5bShotReviewAndMockTests.swift`

**Interfaces:**
- Consumes: `ShotReviewAttemptsStore` (`HoyiData/DomainBridge/`), `ShotPoint`, `ShotStatus`, `PreferencesStore`, `CredentialVault`, `AiProviderProfileStore`, `AiKeyStore`, all 4 `AiProviderWireAdapter`s, `AiReadOnlyDataSource`.
- Produces:
  - `public actor ShotReviewPreferences`: default OFF; dual grant (`prefs/ai_automatic_shot_review_setting_v1.json` bound to target review Profile's `credentialEpoch` + Keychain `ai.auto_shot_review.grant.v1`), optional `reviewProfileId` (defaults to active profile, or `deepseek-flash` when DeepSeek official), `revocationUnconfirmed == true` alarm-red gate on dual revocation failure, `consentRevision: UInt64`.
  - `public enum ShotReviewWire`: `eligible(...)`, `buildPayload(points:beverageWeightAvailable:estimatedScaleFlowAvailable:)` (`<= 96` equidistant measured points, zero notes/bean/dose/curve/shotId/lever leaks), `parseThreeSlotJSON(_:)` (strict `{"good", "deviation", "nextCup"}` single-line `1...115`, joined `<= 360`, zero truncation).
  - `public actor AutomaticShotReviewController`: resolves active/designated `AiProviderProfile` (using `deepseek-flash` when active profile is `deepseekOfficial`), synchronously reserves `PENDING` in `ShotReviewAttemptsStore` BEFORE network, sends single toolless `AiCanonicalTurnRequest` (`thinkingEnabled = false`, `maxTokens = 350`, `timeoutSeconds = 45`, `maxResponseBytes = 32 KiB`, zero retry) through the profile's native adapter, re-verifies `keyRevision` & `consentRevision` & `!cancelledForRestore` before `finish(shotId:result:)`.
  - `public actor CompletionShotReview`: exact `completionShotId` one-shot ticket + `invalidate()`.
  - `public actor AiMockDemoEngine`: 100% offline (zero `URLSession`), ships 4 built-in Mock demo profiles (`DeepSeek Flash`, `OpenAI 兼容演示`, `Claude 原生演示`, `Gemini 原生演示`), supports switching profiles & demonstrating 15 vs 16 tools (`web_search` badge only on DeepSeek), `supportsVision` image blocking, DeepSeek OCR paid confirmation vs local offline extraction, all 4 real `DomainBridge` proposals opening Mock native editors, and synthetic 3-line shot reviews persisted into `mock-sandbox/files/ai_automatic_shot_review_attempts_v1.json`.

- [ ] **Step 1: Write failing tests in `Tests/HoyiAITests/M5bShotReviewAndMockTests.swift`**
  - Pin **Review Focus #4**: `ShotReviewPreferences` dual grant survives normal active chat model/provider switches (`revision` bump ONLY) and invalidates ONLY when the bound review Profile's API Key or `baseURL` rotates its `credentialEpoch`, plus `revocationUnconfirmed` red state; `ShotReviewWire` eligibility, `<= 96` non-interpolated thinning, zero PII/note/bean/curve/ID in wire payload, strict 3-slot rejection of newlines/`>115`/`>360` without truncation; `AutomaticShotReviewController` persists `PENDING` BEFORE network across DeepSeek, OpenAI-compatible, Anthropic, and Gemini stubs, never replays `PENDING`, converts mid-flight key mutation to `UNKNOWN`, and never writes back after `cancelAllForBackupRestore()`.
  - Pin **Review Focus #5**: `AiMockDemoEngine` runs offline across all 4 demo profiles, exposes `web_search` only on DeepSeek demo, produces real validated proposals across all 4 domains from `mock-sandbox/`, simulates both DeepSeek OCR strip & local offline extraction, and writes valid 3-line synthetic review passing `PassthroughDocumentValidator.validateShotReviewAttempts`.
- [ ] **Step 2: Run `swift test --filter M5bShotReviewAndMockTests` and confirm failure**
- [ ] **Step 3: Implement all files under `Sources/HoyiAI/ShotReview/` and `Sources/HoyiAI/Mock/`**
- [ ] **Step 4: Run `swift test --filter HoyiAITests` and confirm 100% PASS**
- [ ] **Step 5: Commit `feat(ai): implement multi-provider AutomaticShotReviewController and 4-protocol offline AiMockDemoEngine`**

---

## Wave 3: `AppShellStore` Integration, Restore Concurrency Barrier & Universal SwiftUI Workbench

> **Parallelism:** Complete **Task 8** first so `AppAiCoordinator` and `AppShellStore` AI hooks are compiled and restore-concurrency tested. Once Task 8 lands, **Task 9** (Workbench core chat/stream/composer/OCR views) and **Task 10** (Multi-Provider Manager, Proposal cards, Editor handoff, Usage/Auto-Review views & 6-Tab entry points) own disjoint files and can proceed in parallel before running `xcodegen generate`.

### Task 8: `AppShellStore` Multi-Provider AI Lifecycle, Read-Only `DomainBridge` Adapter & Backup-Restore Barrier (`HoyiApp/Shell` & `HoyiApp/AI/AppAiCoordinator.swift`)

**Files:**
- Create: `Sources/HoyiApp/AI/AppAiCoordinator.swift`
- Create: `Sources/HoyiApp/Shell/AppShellStore+M5bAI.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore+M2.swift`
- Test: `Tests/HoyiAITests/M5bRestoreConcurrencyTests.swift`

**Interfaces:**
- Consumes: `HoyiAI` (`AiProviderProfileStore`, `AiKeyStore`, `AiSessionStore`, `AiAttachmentVault`, `AiPrivateImageVault`, `AiUsageStore`, `AiChatEngine`, `AiMockDemoEngine`, `AiToolRegistry`, `AiProposalSessionCoordinators`, `AutomaticShotReviewController`, `ShotReviewPreferences`, `CompletionShotReview`), `HoyiData/DomainBridge/`, `AppBackupEngine`.
- Produces:
  - `AppAiCoordinator` (`@MainActor @Observable`):
    - Instantiated per sandbox in `activateSandbox(for:)` (Live: `KeychainCredentialVault(service: "io.openhoyi.ipad.live")` + 4-protocol `AiChatEngine` + `AutomaticShotReviewController`; Mock: `InMemoryCredentialVault()` + 4-protocol offline `AiMockDemoEngine`, zero Live Keychain access).
    - `prepareForBackupRestore() async`: synchronously cancels all active Chat/Compaction/OCR/AutoShotReview tasks, invokes `await DomainEditorDraftTokens.shared.invalidateAll()`, `await proposalCoordinators.cancelAll()`, and `await completionTicket.invalidate()`.
    - `reloadAfterBackupRestore(retainedShotIds: Set<String>) async`: reloads `ShotReviewAttemptsStore.reloadFromDisk()`, `publishRetained(retainedShotIds)`, and `AiReasoningEffort` from `PreferenceGroup.aiReasoning`.
    - `teardownForSandboxSwitch() async`: cancels all tasks and releases previous sandbox handles before switching `.live <-> .mock`.
    - Read-only `AppReadOnlyAiDataSource: AiReadOnlyDataSource` backed purely by snapshots of `AppShellStore` telemetry/settings + `DomainReadOnlyQuery` + `ExtractionSamplesProjection` (zero `LiveRuntimeBridge` / zero BLE write references).
  - `AppShellStore` hooks:
    - `finalizeActiveShotIfNeeded` triggers `aiCoordinator?.handleShotPersisted(...)` after `ShotHistoryStore` + `saveSamples` + `refreshHistory()` complete.
    - `restoreBackup(from:)` calls `await aiCoordinator?.prepareForBackupRestore()` BEFORE `engine.restoreBackup(...)` and `await aiCoordinator?.reloadAfterBackupRestore(...)` in `reloadAllM2StoresAfterRestore()`.
    - `openAiWorkbench(contextShotId: String? = nil, completionShotId: String? = nil)` and `activeAiWorkbenchRequest` for single-point Sheet presentation in `AdaptiveRootShell`.

- [ ] **Step 1: Write failing concurrency test in `Tests/HoyiAITests/M5bRestoreConcurrencyTests.swift`**
  - Pin **Review Focus #4**: launch an in-flight `AutomaticShotReviewController` request (blocked on a controlled `URLProtocol` gate), stage a `DomainEditorDraftTokens` curve token & `CompletionShotReview` ticket, invoke the restore barrier (`cancelAllForBackupRestore` + `DomainEditorDraftTokens.invalidateAll` + `proposalCoordinators.cancelAll` + `CompletionShotReview.invalidate`), execute `AppBackupEngine.restoreBackup` swapping in a different ledger & `ai_reasoning = "max"`, unblock the cancelled network gate, reload `ShotReviewAttemptsStore.reloadFromDisk()` + `AiReasoningEffort.load`, and assert: (a) old in-flight review NEVER overwrites restored ledger, (b) pre-restore draft token fails with `.draftExpired`, (c) `provider_profiles_v1.json` in `ai/` stays untouched by backup restore, and (d) restored ledger entries & `ai_reasoning == .max` are cleanly visible.
- [ ] **Step 2: Run `swift test --filter M5bRestoreConcurrencyTests` and confirm failure**
- [ ] **Step 3: Implement `AppAiCoordinator.swift`, `AppShellStore+M5bAI.swift`, and wire hooks in `AppShellStore.swift` & `AppShellStore+M2.swift`**
- [ ] **Step 4: Run `swift test` (all SwiftPM targets green) and verify `xcodegen generate && xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -destination 'generic/platform=iOS Simulator' build`**
- [ ] **Step 5: Commit `feat(app): wire multi-provider AppAiCoordinator, post-shot review trigger, and backup-restore barrier`**

---

### Task 9: HOYI.AI Workbench Core Views (Dual-Pane iPad / Safe-Area iPhone, Top Provider+Model Bar, Streaming, Composer, Dual-Track OCR Strip & Pickers) (`HoyiApp/AI`)

> *Parallelizable with Task 10 after Task 8.*

**Files:**
- Create: `Sources/HoyiApp/AI/AiChatViewModel.swift`
- Create: `Sources/HoyiApp/AI/AiWorkbenchView.swift`
- Create: `Sources/HoyiApp/AI/AiTopControlBarView.swift`
- Create: `Sources/HoyiApp/AI/AiTranscriptListView.swift`
- Create: `Sources/HoyiApp/AI/AiMessageBubbleViews.swift`
- Create: `Sources/HoyiApp/AI/AiStreamProgressView.swift`
- Create: `Sources/HoyiApp/AI/AiComposerDockView.swift`
- Create: `Sources/HoyiApp/AI/AiOcrConfirmStripView.swift`
- Create: `Sources/HoyiApp/AI/AiPickerBridges.swift`

**Interfaces:**
- Flat SwiftUI architecture with `.hoyiTypeBoundary()` at every section & row boundary (protecting the 1 MB iOS main-thread stack):
  - `AiWorkbenchView`: iPad wide-landscape (`width >= 840pt`, `.presentationSizing(.page)` on iOS 18+) dual-pane Sheet (`<= 760pt` centered transcript column + collapsible `288pt` context/200k-budget/active-capabilities/drafts sidebar at `width >= 1024pt`); iPhone 18 Pro Max (`440×956pt` / `956×440pt`) & narrow screens full-screen Sheet respecting Dynamic Island & Home Indicator safe areas.
  - `AiTopControlBarView`: single clean top bar with close button (`>= 48×48pt`), `HOYI.AI` title + `MOCK · 离线演示` pill in Mock mode, **compact Provider + Model switcher capsule** (quick-switching across configured Profiles + DeepSeek Flash/Pro + shortcut to Manage Providers), reasoning effort capsule (`思考：低/高/最高`), and overflow menu (`模型与供应商管理` / `用量统计` / `新建对话`).
  - `AiTranscriptListView`: `LazyVStack` bound to explicit `.id("\(theme.appearanceKey)|\(viewModel.activeProfileId)|\(viewModel.activeModelId)|\(viewModel.sessionGeneration)")` (preventing iOS 26 theme-switch cache freeze); renders `AiUserMessageRow`, `AiAssistantMessageRow`, `AiStreamingBubbleView`, inline proposal/recommendation card slots, and fail-closed session-recovery prompt (`preserveUnreadable()`).
  - `AiMessageBubbleViews`: renders bounded `AiMarkdown` (key-value cards for tables on narrow screens, plain-text image links, external URL confirmation alert before `openURL`).
  - `AiStreamProgressView`: Level-2 `innerCell` collapsible strip showing live thinking duration, read-only tool steps (`3/15` or `3/16`), 200k compaction status, and pre-write retry countdown.
  - `AiComposerDockView`: anchored via `.safeAreaInset(edge: .bottom)` so software keyboard smoothly lifts input/send/stop/OCR strip with zero occlusion; hides horizontal quick-template chip strip when keyboard is visible; hardware keyboard `Enter` sends / `Shift+Enter` inserts newline while respecting IME `markedTextRange != nil`; `+` menu offers Camera / Photo Library / Document (disabling Photo/Camera items with clear explanation whenever active profile has `supportsVision == false`); all buttons & attachment remove badges `>= 48×48pt`.
  - `AiOcrConfirmStripView`: persistent natural-Chinese/English strip above composer (ZERO `IN_FLIGHT`/`UNKNOWN`/`READY` enum leakage): on `deepseekOfficial` cloud mode displays paid confirmation strip (`待确认文字提取 · 调用 DeepSeek OCR 按页计费` + `确认提取文字` + optional `改用本机离线提取`); on non-DeepSeek profiles / local mode shows zero-cost offline `本机离线提取中…` / `本机已提取 N 页（免费离线）` status.
  - `AiPickerBridges`: `PHPickerViewController`, `UIImagePickerController` (`.camera`, immediate in-memory transcode), `UIDocumentPickerViewController` (`.pdf`, `.plainText`, `.commaSeparatedText`, `.json`, markdown, `.docx`, `.pptx`).
  - Accessibility IDs: `ai_workbench_root`, `ai_workbench_close`, `ai_provider_model_switcher`, `ai_reasoning_switcher`, `ai_mock_demo_pill`, `ai_composer_input`, `ai_composer_send_button`, `ai_composer_attach_button`, `ai_ocr_confirm_strip`, `ai_ocr_confirm_button`, `ai_template_chip_<key>`.

- [ ] **Step 1: Implement all 9 core workbench SwiftUI files under `Sources/HoyiApp/AI/`**
- [ ] **Step 2: Run `xcodegen generate` and build `OpenHOYI-Mock` for iOS Simulator via `xcodebuild` (0 warnings/errors)**
- [ ] **Step 3: Commit `feat(app): build Universal multi-provider HOYI.AI workbench, streaming transcript, and dual-track OCR strip`**

---

### Task 10: Multi-Provider Manager, 4-Domain Proposal Cards, Editor Handoff, Usage/Auto-Review & 6-Tab Entry Wiring (`HoyiApp`)

> *Parallelizable with Task 9 for new files in `Sources/HoyiApp/AI/`; integrate shared entry points after Task 9.*

**Files:**
- Create: `Sources/HoyiApp/AI/AiProviderManagerView.swift`
- Create: `Sources/HoyiApp/AI/AiUsageSheetView.swift`
- Create: `Sources/HoyiApp/AI/AiCurveProposalCardView.swift`
- Create: `Sources/HoyiApp/AI/AiActionProposalCardView.swift`
- Create: `Sources/HoyiApp/AI/AiEditorHandoffSheets.swift`
- Create: `Sources/HoyiApp/AI/AiAutoShotReviewCardView.swift`
- Create: `Sources/HoyiApp/AI/AiSettingsSectionCard.swift`
- Modify: `Sources/HoyiApp/Curves/CustomCurveEditorView.swift`
- Modify: `Sources/HoyiApp/Curves/CurveSequenceEditorView.swift`
- Modify: `Sources/HoyiApp/Beans/BeanEditorSheets.swift`
- Modify: `Sources/HoyiApp/Shell/AdaptiveRootShell.swift`
- Modify: `Sources/HoyiApp/Home/HomeView.swift`
- Modify: `Sources/HoyiApp/Home/CurvesM1PickerView.swift`
- Modify: `Sources/HoyiApp/Beans/BeansWorkbenchView.swift`
- Modify: `Sources/HoyiApp/History/HistoryListAndDetailView.swift`
- Modify: `Sources/HoyiApp/Extraction/ExtractionView.swift`
- Modify: `Sources/HoyiApp/Devices/AppSettingsM1View.swift`

**Interfaces:**
- All flat structs with `.hoyiTypeBoundary()`, `VStack` for short profile/card lists, `>= 48×48pt` hit targets, zero internal enum jargon:
  - `AiProviderManagerView` (+ flat `AiProviderEditorSheet`):
    - Lists all saved Provider Profiles with protocol badge (`DeepSeek 官方` / `OpenAI 兼容` / `Claude 原生` / `Gemini 原生`), capability tags (`视觉` / `思考` / `联网搜索` / `云端 OCR` or `本机离线提取`), active check, Add Profile (with preset templates: OpenAI / OpenRouter / 硅基流动 / 阿里百炼 / Kimi / 智谱 / 局域网 Ollama-LM Studio / Claude / Gemini), Edit, **Test Connection** (bounded non-redirect check; instant simulated response in Mock), and Delete (built-in DeepSeek can clear Key without losing default slot).
    - Editor sheet enforces `AiEndpointPolicy` inline validation (explicit toggle `允许局域网 HTTP（Ollama/LM Studio）` visible ONLY for `openAICompatible`; clear privacy notice that Gemini Key stays header-only); write-only `SecureField` (`.textContentType(nil)`, `.autocorrectionDisabled(true)`, `.textInputAutocapitalization(.never)`) wiped on `onDisappear` & `scenePhase != .active` + explicit `从剪贴板粘贴` button.
    - Houses independent `自动单杯点评` toggle (default OFF, measured-curve-only disclosure), optional review Profile selector, and persistent alarm-red banner when `revocationUnconfirmed == true`.
  - `AiCurveProposalCardView`: reuses unified pressure-blue / flow-cyan `CustomCurveSparklineView` / `CurveStageSparklineView` + C¹ bridge, `不直写 · 不控机` note, primary CTA (`在曲线编辑器中打开确认`, or `进入萃取页（不自动启动）` for recommendation cards), plus saved/stale states.
  - `AiActionProposalCardView`: bean v3 old→new diffs, sequence card reusing `SequenceTimelinePreviewView` + fixed alarm-red `#D9413C/#CF403D` warning when `hasHighPressureChannelingRisk == true`, brew review diffs.
  - `AiEditorHandoffSheets`: resolves one-shot `DomainEditorDraftTokens.shared` token and presents prefilled `CustomCurveEditorView` / `AddBeanBatchSheet` / `EditBeanMetadataSheet` / `CurveSequenceEditorView` / `BrewReviewDraftSheet` with manual Save and stale-revision banner on ABA mismatch.
  - `AiUsageSheetView`: session vs device totals per profile/model + non-billing disclaimer.
  - `AiAutoShotReviewCardView`: embedded in `HistoryListAndDetailView` between sample chart and personal tasting review, rendering 4 natural-language states (3-line `READY` with `#0B9D70` 亮点 / `#E58517` 偏差 / `#2B62D6` 下一杯建议 + `AI 深入分析本杯` button bound to exact `shotId`; `PENDING`; `FAILED`; `UNKNOWN`).
  - `AiSettingsSectionCard`: appended at bottom of `AppSettingsM1View` **left column (after `chartDisplayCard`)** with accessibility IDs `settings_ai_section` & `settings_ai_open_button`, keeping 0pt displacement on all existing Settings UITest controls.
  - Multi-screen entry points (6-Tab shell invariant untouched): `HomeView` (`home_open_ai_button`), `CurvesM1PickerView` (`curves_open_ai_button`), `BeansWorkbenchView` (`beans_open_ai_button`), `ExtractionView` (`0pt`-invariant 6pt status dot on tools button + review sheet), `AdaptiveRootShell` (single `.sheet(item: $store.activeAiWorkbenchRequest)`).

- [ ] **Step 1: Implement all 7 remaining SwiftUI views under `Sources/HoyiApp/AI/`**
- [ ] **Step 2: Wire minimal draft-token callbacks in `CustomCurveEditorView`, `CurveSequenceEditorView`, `BeanEditorSheets`, and mount entry points in `AdaptiveRootShell`, `HomeView`, `CurvesM1PickerView`, `BeansWorkbenchView`, `HistoryListAndDetailView`, `ExtractionView`, and `AppSettingsM1View`**
- [ ] **Step 3: Run `xcodegen generate` and verify both `HoyiApp` Debug and `OpenHOYI-Mock` Debug builds succeed via `xcodebuild` with 0 errors**
- [ ] **Step 4: Commit `feat(app): add multi-provider manager, 4-domain proposal handoff, History 3-line review, and 6-Tab entry points`**

---

## Wave 4: Dual-Device Simulator XCUITest, Release `arm64` Stack Audit, OpenSpec & Safety Gates

### Task 11: Dual-Device Simulator 4-Protocol Mock XCUITest Regression (`UITests/HoyiAppUITests`)

**Files:**
- Modify: `UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift`

**Test Coverage (iPad Pro 11" Landscape + iPhone 18 Pro Max Portrait & Landscape, Mock Scheme):**
1. Open HOYI.AI from `HomeView` (`home_open_ai_button`); assert `ai_workbench_root` & `ai_mock_demo_pill` (`MOCK · 离线演示`), zero external network requests.
2. Switch across all 4 demo Provider Profiles (`DeepSeek Flash` -> `DeepSeek V4 Pro` [verify photo disabled] -> `OpenAI 兼容演示` -> `Claude 原生演示` -> `Gemini 原生演示`) via `ai_provider_model_switcher` and `AiProviderManagerView`; verify reasoning effort capsule persists.
3. Trigger offline demo curve, bean, sequence, and brew review proposals; verify `不直写` guidance, tap card CTA to open native Mock editor, tap Save, confirm card updates to saved badge and data persists ONLY in `mock-sandbox/` (`live/` untouched).
4. Verify DeepSeek OCR paid confirmation strip states AND non-DeepSeek offline local document extraction status strip, confirming zero internal enum strings (`IN_FLIGHT`/`UNKNOWN`/`READY`) appear on screen.
5. Complete a Mock extraction -> navigate to `HistoryListAndDetailView` -> verify inline 3-line `AiAutoShotReviewCardView` (`history_ai_review_card`) and tap `AI 深入分析本杯` opening `AiWorkbenchView` scoped to that exact `shotId`.
6. Navigate to `AppSettingsM1View` -> verify all existing left/right Settings UITest controls keep 0 regression AND `settings_ai_section` / `settings_ai_open_button` + `AiProviderManagerView` render cleanly (`>= 48×48pt` touch targets, zero Dynamic Island / Home Indicator overlap).

- [ ] **Step 1: Add M5b 4-protocol Mock E2E test methods to `UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift`**
- [ ] **Step 2: Run `xcodebuild test -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock` on iPad Pro 11" simulator AND iPhone 18 Pro Max simulator and confirm 100% PASS**
- [ ] **Step 3: Commit `test(m5b): add dual-device iPad and iPhone 18 Pro Max 4-protocol Mock XCUITests for HOYI.AI`**

---

### Task 12: Full Quality Gates, Release `arm64` Stack Audit, OpenSpec Strict Validation & Real-Key Acceptance Boundary

**Files:**
- Update: `openspec/changes/m5b-hoyi-ai-advisor/tasks.md` (check off completed items)
- Update: `README.md` / `docs/` (record M5b verification status and `待真机/真实 Key 验收` boundary)

- [ ] **Step 1: Run full SwiftPM test suite across all modules**
  ```bash
  swift test
  ```
  Confirm 100% PASS across `HoyiProtocolTests`, `HoyiSessionTests`, `HoyiDiagnosticsTests`, `HoyiDataTests`, `HoyiPresentationTests`, `HoyiBluetoothTests`, and `HoyiAITests`.
- [ ] **Step 2: Run OpenSpec strict validation & `Config/Info.plist` ATS check**
  ```bash
  openspec validate --all --strict --no-interactive && plutil -lint Config/Info.plist
  ```
  Confirm 0 errors, 0 warnings, `NSAllowsLocalNetworking == true`, and NO `NSAllowsArbitraryLoads` key.
- [ ] **Step 3: Build Release `arm64` binary and run full-symbol SwiftUI type-depth audit**
  ```bash
  xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO ARCHS=arm64 build
  ```
  Run `nm -U <Release-arm64-binary> | xcrun swift-demangle` audit confirming `DEMANGLE_BAILOUTS = 0` and `MAX_DEMANGLED < 12,000`.
- [ ] **Step 4: Run public-safety audit**
  ```bash
  python3 scripts/audit_public_safety.py
  ```
  Confirm `PUBLIC_SAFETY_AUDIT_OK: 0 findings`.
- [ ] **Step 5: Verify `待真机/真实 Key 验收` checklist is accurately documented**
  Explicitly mark the following as **`待真机/真实 Key 验收`** (never claimed verified by unit tests or Mock):
  - Real DeepSeek API Key live streaming (`deepseek-flash` & `deepseek-v4-pro`, `reasoning_content`, `safety_check: high`, `web_search`, paid `/v1/tools/ocr`)
  - Real OpenAI-compatible API Key (OpenAI / OpenRouter / SiliconFlow / DashScope / Kimi / Zhipu) & real LAN Ollama/LM Studio streaming + tool calling
  - Real Anthropic Claude API Key Messages SSE (`thinking` + `signature` + `tool_use`/`tool_result` + base64 vision)
  - Real Google Gemini API Key GenerateContent SSE (`x-goog-api-key` header + `thought` + `functionCall` + `inlineData` vision)
  - Real iPhone 18 Pro Max / iPad camera & photo capture for bean-bag entry and HOYI curve screenshot transcription (`transcribe_screenshot`)
  - Real physical HOYI machine confirmed `ENDED` shot triggering automatic 3-line review & Keychain persistence across app relaunches
- [ ] **Step 6: Commit final docs/checklist update (`docs(m5b): finalize M5b multi-provider verification report and real-key acceptance boundary`)**
