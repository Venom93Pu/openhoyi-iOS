---
name: openhoyi-ios-verify-release
description: >-
  Use when verifying changes, running fast sharded dual-simulator XCUITests,
  archiving OpenSpec changes, auditing Release arm64 SwiftUI stack depth,
  packaging an unsigned Universal IPA, or publishing a GitHub Release in the
  openhoyi-iOS repository.
---

# OpenHOYI iOS Verification, Packaging & Release Runbook

Use this runbook whenever running end-to-end verification, Release `arm64` builds,
IPA packaging, or GitHub Releases in `openhoyi-iOS`.

## 1. Scheme & Target Reference (Do Not Guess)

- **Unit tests (SwiftPM, 8 targets)**: `swift test`
- **iOS Simulator Compile Check**: `-scheme HoyiApp` (`-destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`)
- **Mock Simulator & XCUITests**: `-scheme OpenHOYI-Mock`
- **Release `arm64` App & IPA**: `-scheme HoyiApp` (`-configuration Release`, `-destination 'generic/platform=iOS'`), product path `build/DerivedDataShared/Build/Products/Release-iphoneos/OpenHOYI.app`
- **Project regeneration**: Run `xcodegen generate` whenever adding/moving `.swift` files under `Sources/HoyiApp/` or `UITests/HoyiAppUITests/`. Never commit `OpenHOYI.xcodeproj`.

## 2. Fast Verification Gate (Targeted First)

1. Regenerate project & validate OpenSpec + SwiftPM unit tests:
   ```bash
   xcodegen generate && openspec validate --all --strict --no-interactive && swift test && node scripts/test_web_curve_v3.mjs
   ```
   - If a timing-sensitive `HoyiNetworkTests` connection-cap/SSE test flakes once under heavy parallel CPU load, verify the failure line is unrelated to the current change and re-run `swift test` until 100% green.
2. Run **targeted** dual-simulator XCUITests first (iPad Pro 11" M5 + iPhone 18 Pro Max, 1–3 min):
   ```bash
   bash scripts/run_dual_sim_uitests.sh --suite <Class1,Class2>
   ```
   Available 11 classes: `CoreBrewFlowUITests`, `VisualResilienceUITests`, `M2CurvesAndSequencesUITests`, `M2BeansAndHistoryUITests`, `M2SettingsAndBackupUITests`, `M5aUpstreamSyncUITests`, `M5bAiWorkbenchUITests`, `M5cDeviceHubLanUITests`, `M6bExperienceUITests`, `M8ShotVideoCaptureUITests`, `M9ExtractionLabUITests`.
   - Default concurrency is `--workers 2` (4 warm simulators). Do **not** raise to `--workers 3` unless benchmarking on higher-core hardware.
   - If `M2SettingsAndBackupUITests/testM2AutoBackupAppDocumentsOneTapAndRealPickerOpen` hits a cold `UIDocumentPickerViewController` 10s timeout under 4-simulator boot load, verify cleanly with `bash scripts/run_dual_sim_uitests.sh --only M2SettingsAndBackupUITests/testM2AutoBackupAppDocumentsOneTapAndRealPickerOpen --workers 2 --skip-build`.
   - Use `--full` only for major milestones or shared test-base refactors.

## 3. Archive OpenSpec & Commit with Personal Git Identity

- Keep `proposal.md`'s `## Why` section `<= 1000` characters to avoid archive warnings.
- When archiving creates a **new** capability under `openspec/specs/<capability>/spec.md`, `openspec archive` writes a `TBD` placeholder in `## Purpose`—replace that placeholder with a real purpose **before** running `openspec validate --all --strict`.

```bash
openspec archive <change-name> --yes
# If a new spec was created under openspec/specs/<cap>/spec.md, replace its `TBD` Purpose first!
openspec validate --all --strict --no-interactive
openspec validate --archived --strict --no-interactive
git config user.name "Venom93Pu"
git config user.email "6291759+Venom93Pu@users.noreply.github.com"
```

## 4. Release `arm64` Build, Stack-Depth Audit & Unsigned Universal IPA

```bash
set -euo pipefail
xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DerivedDataShared \
  CODE_SIGNING_ALLOWED=NO build

APP_PATH="build/DerivedDataShared/Build/Products/Release-iphoneos/OpenHOYI.app"
test -f "$APP_PATH/Assets.car" && plutil -extract CFBundleIcons json -o - "$APP_PATH/Info.plist" >/dev/null
plutil -extract 'CFBundleIcons~ipad' json -o - "$APP_PATH/Info.plist" >/dev/null
python3 scripts/audit_release_stack_depth.py "$APP_PATH/OpenHOYI"
# Gate: DEMANGLE_BAILOUTS == 0 and MAX_DEMANGLED < 12000

REPO_ROOT="$PWD"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$STAGE_DIR/Payload"
cp -R "$APP_PATH" "$STAGE_DIR/Payload/OpenHOYI.app"
rm -f "$REPO_ROOT/build/OpenHOYI-<Tag>-unsigned.ipa"
(cd "$STAGE_DIR" && zip -qry "$REPO_ROOT/build/OpenHOYI-<Tag>-unsigned.ipa" Payload)
(cd build && shasum -a 256 "OpenHOYI-<Tag>-unsigned.ipa") | tee build/SHA256SUMS.txt
```

## 5. Mandatory Release Metadata Check, Public Safety Audit & GitHub Release

Once all verification gates pass, default to merging `--no-ff` into `main`, pushing `origin main`, and publishing a GitHub Release (`Venom93Pu/openhoyi-iOS` only). Before committing and pushing, sync the new version tag, IPA filename, exact measured `arm64` stack-depth numbers (`symbols` / `MAX_DEMANGLED`), IPA size, and SHA-256 in `README.md`, `README_EN.md`, `website/index.html` (`#rel-sha-short`, `#copy-sha-btn[data-sha]`, `bnd_ok_3`), and `website/app.js` (`bnd_ok_3`). Keep `website/` copy human and restrained (zero AI clichés, zero em-dash spam, zero internal jargon stuffed into Hero/feature headlines). Then run config checks plus the **full** (non-`--fast`) safety audit:

```bash
plutil -lint Config/Info.plist && plutil -lint Config/OpenHOYI.entitlements.example \
  && node --check website/app.js && node scripts/test_web_curve_v3.mjs
node -e 'const fs=require("fs"),h=fs.readFileSync("website/index.html","utf8"),j=fs.readFileSync("website/app.js","utf8"),m=[...new Set([...h.matchAll(/data-i18n="([^"]+)"/g)].map(x=>x[1]))].filter(k=>!new RegExp("\\b"+k+"\\s*:").test(j));if(m.length){console.error("MISSING_I18N_EN:",m);process.exit(1)}console.log("I18N_PARITY_OK")'
python3 scripts/audit_public_safety.py   # Must exit 0 with 0 findings
git remote -v                            # Confirm push target is Venom93Pu/openhoyi-iOS only
git push origin main
gh release create <tag> build/OpenHOYI-<Tag>-unsigned.ipa build/SHA256SUMS.txt \
  --repo Venom93Pu/openhoyi-iOS --title "<Title>" --notes "<Notes>"
gh release view <tag> --repo Venom93Pu/openhoyi-iOS --json url,tagName,assets \
  --jq '{url, tagName, assets: [.assets[] | {name, size, digest}]}'
```

Always separate `单测 / Mock / 模拟器已验` from `待真机 / 待付费 Apple Developer 账号验收` in release notes and user summaries, and never reference private companion repo URLs in public `openhoyi-iOS` files.
