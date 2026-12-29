#!/usr/bin/env python3
"""Read-only upstream asset and localization sync for openhoyi-ipad."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path
from typing import Dict, List, Tuple

_ESCAPE_RE = re.compile(r"\\(u[0-9a-fA-F]{4}|n|t|r|\\|\"|')")
_ANDROID_STRING_FMT_RE = re.compile(r"%%|%(?:(\d+)\$)?([-+# 0]*\d*(?:\.\d+)?)s")
_PLACEHOLDER_RE = re.compile(r"%%|%(?:(\d+)\$)?([-+# 0]*\d*(?:\.\d+)?)([a-zA-Z@])")

_FACTORY_ASSET_NAMES: Tuple[str, ...] = (
    "factory_curves_v3.tsv",
    "factory_wire_v1.tsv",
    "factory_slot_wire_v1.tsv",
)

_FORBIDDEN_CODEPOINTS = frozenset(
    {
        0x061C,  # Arabic letter mark
        0xFEFF,  # BOM / zero-width no-break space
        *range(0x200B, 0x2010),  # ZWSP..RLM
        *range(0x202A, 0x202F),  # LRE..RLO
        *range(0x2066, 0x206A),  # LRI..PDI
    }
)


def contains_forbidden_chars(text: str) -> bool:
    """Return True if text contains BiDi overrides/isolates or disallowed control chars."""
    for ch in text:
        cp = ord(ch)
        if cp in _FORBIDDEN_CODEPOINTS:
            return True
        if cp < 0x20 and ch not in ("\n", "\t"):
            return True
        if 0x7F <= cp <= 0x9F:
            return True
    return False


def _has_unescaped_trailing_quote(raw: str) -> bool:
    if len(raw) < 2 or not raw.startswith('"') or not raw.endswith('"'):
        return False
    backslashes = 0
    idx = len(raw) - 2
    while idx >= 0 and raw[idx] == "\\":
        backslashes += 1
        idx -= 1
    return (backslashes % 2) == 0


def unescape_android_string(raw: str) -> str:
    """Strip Android outer delimiter quotes and unescape Android XML string escapes."""
    text = raw[1:-1] if _has_unescaped_trailing_quote(raw) else raw
    # Mirror upstream localization/android_resources.py: leading \@ and \? prevent resource refs.
    if text.startswith((r"\@", r"\?")):
        text = text[1:]

    def _replace(match: re.Match[str]) -> str:
        token = match.group(1)
        if token == "n":
            return "\n"
        if token == "t":
            return "\t"
        if token == "r":
            return "\r"
        if token == "\\":
            return "\\"
        if token == '"':
            return '"'
        if token == "'":
            return "'"
        if token.startswith("u"):
            return chr(int(token[1:], 16))
        raise ValueError(f"Unsupported escape sequence: \\{token}")

    return _ESCAPE_RE.sub(_replace, text)


def convert_android_format(text: str) -> str:
    """Convert Android string format specifiers (%s, %N$s) to Apple format (%@, %N$@)."""

    def _replace(match: re.Match[str]) -> str:
        if match.group(0) == "%%":
            return "%%"
        position = f"{match.group(1)}$" if match.group(1) else ""
        flags = match.group(2)
        return f"%{position}{flags}@"

    return _ANDROID_STRING_FMT_RE.sub(_replace, text)


def _extract_placeholders(text: str) -> Counter[Tuple[str, str, str]]:
    counts: Counter[Tuple[str, str, str]] = Counter()
    for match in _PLACEHOLDER_RE.finditer(text):
        if match.group(0) == "%%":
            continue
        counts[(match.group(1) or "", match.group(2), match.group(3))] += 1
    return counts


def validate_placeholder_parity(source: str, translation: str) -> bool:
    """Verify placeholder multiset and newline count match between source and translation."""
    return (
        _extract_placeholders(source) == _extract_placeholders(translation)
        and source.count("\n") == translation.count("\n")
    )


def _assert_no_stray_percent(text: str, key: str, locale: str) -> None:
    stripped = _PLACEHOLDER_RE.sub("", text)
    if "%" in stripped:
        raise ValueError(f"Unrecognized percent sequence in {locale} key '{key}': {text!r}")


def _load_android_strings(values_dir: Path, locale: str) -> Tuple[Dict[str, str], set[str], set[str]]:
    if not values_dir.is_dir():
        raise FileNotFoundError(f"Missing Android values directory: {values_dir}")

    entries: Dict[str, str] = {}
    non_translatable: set[str] = set()
    unformatted: set[str] = set()

    for xml_path in sorted(values_dir.glob("*.xml")):
        root = ET.parse(xml_path).getroot()
        for elem in root:
            if elem.tag != "string":
                continue
            name = elem.attrib.get("name")
            if not name:
                raise ValueError(f"Missing name attribute in {xml_path}")
            if name in entries:
                raise ValueError(f"Duplicate string key '{name}' in {xml_path}")
            if len(elem) > 0:
                raise ValueError(f"Nested XML markup unsupported for key '{name}' in {xml_path}")

            raw = elem.text or ""
            unescaped = unescape_android_string(raw)
            is_formatted = elem.attrib.get("formatted") != "false"
            processed = convert_android_format(unescaped) if is_formatted else unescaped
            if contains_forbidden_chars(processed):
                raise ValueError(f"Forbidden BiDi/control character in {locale} key '{name}' ({xml_path.name})")
            if is_formatted:
                _assert_no_stray_percent(processed, name, locale)

            entries[name] = processed
            if elem.attrib.get("translatable") == "false":
                non_translatable.add(name)
            if not is_formatted:
                unformatted.add(name)

    return entries, non_translatable, unformatted


def _build_xcstrings(
    zh_strings: Dict[str, str],
    en_strings: Dict[str, str],
    non_translatable: set[str],
    unformatted: set[str] | None = None,
) -> Dict[str, object]:
    extra_en = sorted(set(en_strings) - set(zh_strings))
    if extra_en:
        raise ValueError(f"English keys missing in zh-Hans: {extra_en[:10]}")

    unformatted_keys = unformatted or set()
    catalog_strings: Dict[str, object] = {}
    for key in sorted(zh_strings):
        zh_val = zh_strings[key]
        entry: Dict[str, object] = {}
        localizations: Dict[str, object] = {
            "zh-Hans": {"stringUnit": {"state": "translated", "value": zh_val}}
        }

        if key in non_translatable:
            entry["shouldTranslate"] = False

        if key in en_strings:
            en_val = en_strings[key]
            if key not in unformatted_keys and not validate_placeholder_parity(zh_val, en_val):
                raise ValueError(
                    f"Placeholder or newline mismatch for key '{key}': zh={zh_val!r} en={en_val!r}"
                )
            localizations["en"] = {"stringUnit": {"state": "translated", "value": en_val}}
        elif key not in non_translatable:
            raise ValueError(f"Translatable key '{key}' missing English localization")

        entry["localizations"] = localizations
        catalog_strings[key] = entry

    return {
        "sourceLanguage": "zh-Hans",
        "strings": catalog_strings,
        "version": "1.0",
    }


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _copy_and_record(
    src: Path,
    dst: Path,
    upstream_root: Path,
    out_root: Path,
    records: List[Dict[str, object]],
) -> None:
    if not src.is_file():
        raise FileNotFoundError(f"Missing required upstream file: {src}")
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, dst)
    records.append(
        {
            "source": src.relative_to(upstream_root).as_posix(),
            "destination": dst.relative_to(out_root).as_posix(),
            "sizeBytes": dst.stat().st_size,
            "sha256": _sha256_file(dst),
        }
    )


def sync_all(upstream: Path, out: Path) -> Dict[str, int]:
    """Sync read-only upstream fixtures, factory TSVs, audio, font, and strings into out."""
    upstream_root = upstream.resolve()
    out_root = out.resolve()

    if out_root == upstream_root or upstream_root in out_root.parents:
        raise ValueError(f"Output directory {out_root} must be outside upstream {upstream_root}")

    records: List[Dict[str, object]] = []

    # 1. Golden test vectors -> Tests/HoyiProtocolTests/Fixtures/ and Tests/HoyiSessionTests/Fixtures/
    proto_res_dir = upstream_root / "protocol-core/src/test/resources"
    if not proto_res_dir.is_dir():
        raise FileNotFoundError(f"Missing upstream directory: {proto_res_dir}")
    proto_fixtures_out = out_root / "Tests/HoyiProtocolTests/Fixtures"
    golden_count = 0

    for tsv_path in sorted(proto_res_dir.glob("*.tsv")):
        _copy_and_record(tsv_path, proto_fixtures_out / tsv_path.name, upstream_root, out_root, records)
        golden_count += 1

    _copy_and_record(
        proto_res_dir / "provenance.json",
        proto_fixtures_out / "provenance.json",
        upstream_root,
        out_root,
        records,
    )
    golden_count += 1

    assets_dir = upstream_root / "mobile/src/main/assets"
    data_resources_out = out_root / "Sources/HoyiData/Resources"
    data_count = 0
    for asset_name in _FACTORY_ASSET_NAMES:
        src = assets_dir / asset_name
        _copy_and_record(src, proto_fixtures_out / asset_name, upstream_root, out_root, records)
        golden_count += 1
        _copy_and_record(src, data_resources_out / asset_name, upstream_root, out_root, records)
        data_count += 1

    shots_src = upstream_root / "device-session/src/test/resources/shots.tsv"
    _copy_and_record(
        shots_src,
        out_root / "Tests/HoyiSessionTests/Fixtures/shots.tsv",
        upstream_root,
        out_root,
        records,
    )
    golden_count += 1

    # 2. Brew feedback audio -> Sources/HoyiApp/Resources/brew-feedback/
    audio_src_dir = assets_dir / "brew-feedback"
    if not audio_src_dir.is_dir():
        raise FileNotFoundError(f"Missing upstream audio directory: {audio_src_dir}")
    audio_out_dir = out_root / "Sources/HoyiApp/Resources/brew-feedback"
    audio_files = sorted(p for p in audio_src_dir.iterdir() if p.is_file())
    if not audio_files:
        raise ValueError(f"No audio files found in {audio_src_dir}")
    for audio_path in audio_files:
        _copy_and_record(audio_path, audio_out_dir / audio_path.name, upstream_root, out_root, records)

    # 3. Variable font + OFL license -> Sources/HoyiApp/Resources/
    app_res_out = out_root / "Sources/HoyiApp/Resources"
    _copy_and_record(
        upstream_root / "mobile/src/main/res/font/noto_sans_sc_variable.ttf",
        app_res_out / "noto_sans_sc_variable.ttf",
        upstream_root,
        out_root,
        records,
    )
    _copy_and_record(
        assets_dir / "licenses/NotoSansSC-OFL.txt",
        app_res_out / "NotoSansSC-OFL.txt",
        upstream_root,
        out_root,
        records,
    )
    font_count = 2

    # 4. Localization XML -> Sources/HoyiApp/Resources/Localizable.xcstrings
    zh_strings, non_translatable, zh_unformatted = _load_android_strings(
        upstream_root / "mobile/src/main/res/values",
        "zh-Hans",
    )
    en_strings, _, en_unformatted = _load_android_strings(
        upstream_root / "mobile/src/main/res/values-en",
        "en",
    )
    catalog = _build_xcstrings(
        zh_strings,
        en_strings,
        non_translatable,
        unformatted=zh_unformatted | en_unformatted,
    )
    xcstrings_out = app_res_out / "Localizable.xcstrings"
    xcstrings_out.parent.mkdir(parents=True, exist_ok=True)
    xcstrings_bytes = (json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
    xcstrings_out.write_bytes(xcstrings_bytes)
    records.append(
        {
            "source": "mobile/src/main/res/values*/*.xml",
            "destination": xcstrings_out.relative_to(out_root).as_posix(),
            "sizeBytes": len(xcstrings_bytes),
            "sha256": hashlib.sha256(xcstrings_bytes).hexdigest(),
        }
    )

    summary = {
        "zh_keys": len(zh_strings),
        "en_keys": len(en_strings),
        "audio_files": len(audio_files),
        "golden_files": golden_count,
        "data_files": data_count,
        "font_files": font_count,
    }

    # 5. Deterministic SHA-256 manifest
    manifest = {
        "schemaVersion": 1,
        "counts": summary,
        "files": sorted(records, key=lambda item: str(item["destination"])),
    }
    manifest_out = app_res_out / "upstream-assets-manifest.json"
    manifest_bytes = (json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
    manifest_out.write_bytes(manifest_bytes)

    return summary


def main(argv: List[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path, help="Read-only path to openhoyi repo")
    parser.add_argument("--out", required=True, type=Path, help="Destination openhoyi-ipad repo path")
    args = parser.parse_args(argv)
    summary = sync_all(args.upstream, args.out)
    print(json.dumps(summary, ensure_ascii=False, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
