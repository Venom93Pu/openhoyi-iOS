import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from sync_upstream_assets import (  # noqa: E402
    contains_forbidden_chars,
    convert_android_format,
    sync_all,
    unescape_android_string,
    validate_placeholder_parity,
)


UPSTREAM_ROOT = Path(
    os.environ.get("OPENHOYI_UPSTREAM", str(Path(__file__).resolve().parents[2] / "openhoyi"))
)


class SyncUpstreamAssetsTests(unittest.TestCase):
    def test_convert_placeholders_and_reject_bidi(self) -> None:
        self.assertEqual(
            convert_android_format("已选 %1$s（%2$d 克）%%"),
            "已选 %1$@（%2$d 克）%%",
        )
        self.assertEqual(convert_android_format("%%s %s %1$02d"), "%%s %@ %1$02d")
        self.assertTrue(validate_placeholder_parity("%1$@ %2$d", "%2$d %1$@"))
        self.assertFalse(validate_placeholder_parity("%1$@ %2$d", "%1$@"))
        self.assertFalse(validate_placeholder_parity("line1\nline2", "line1 line2"))
        self.assertTrue(validate_placeholder_parity("100%% %1$@", "%1$@ 100%%"))
        self.assertTrue(contains_forbidden_chars("safe\u202Etext"))
        self.assertTrue(contains_forbidden_chars("bad\x00char"))
        self.assertTrue(contains_forbidden_chars("zwsp\u200Bhere"))
        self.assertFalse(contains_forbidden_chars("normal\ntext\twith 中文 & %1$@"))

    def test_unescape_android_string(self) -> None:
        self.assertEqual(unescape_android_string(r'" · 使用 %1$d 次"'), " · 使用 %1$d 次")
        self.assertEqual(unescape_android_string(r"it\'s \"quoted\"\nline2"), 'it\'s "quoted"\nline2')
        self.assertEqual(unescape_android_string(r"unicode \u00B0C \\n"), "unicode °C \\n")
        self.assertEqual(unescape_android_string(r'"\@mentions"'), "@mentions")
        self.assertEqual(unescape_android_string(r'"\?help"'), "?help")
        self.assertEqual(unescape_android_string(r"\@leading"), "@leading")
        self.assertEqual(unescape_android_string(r"\?leading"), "?leading")
        self.assertEqual(unescape_android_string(r'"\\@literal"'), r"\@literal")

    def test_sync_from_upstream_produces_expected_counts(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            summary = sync_all(UPSTREAM_ROOT, tmp_path)

            self.assertGreaterEqual(summary["zh_keys"], 3519)
            self.assertEqual(summary["en_keys"], summary["zh_keys"] - 1)
            self.assertEqual(summary["audio_files"], 14)
            self.assertEqual(summary["golden_files"], 11)
            self.assertEqual(summary["data_files"], 3)
            self.assertEqual(summary["font_files"], 2)

            xcstrings_path = tmp_path / "Sources/HoyiApp/Resources/Localizable.xcstrings"
            self.assertTrue(xcstrings_path.is_file())
            catalog = json.loads(xcstrings_path.read_text(encoding="utf-8"))
            self.assertEqual(catalog["version"], "1.0")
            self.assertEqual(catalog["sourceLanguage"], "zh-Hans")
            self.assertEqual(len(catalog["strings"]), summary["zh_keys"])

            self.assertFalse(catalog["strings"]["app_name"].get("shouldTranslate", True))
            self.assertEqual(
                catalog["strings"]["curve_usage_count"]["localizations"]["zh-Hans"]["stringUnit"]["value"],
                " · 使用 %1$d 次",
            )
            self.assertEqual(
                catalog["strings"]["preheat_info_body_with_curve"]["localizations"]["en"]["stringUnit"]["value"],
                '"%1$@" · Now %2$s°C → Target %3$d°C'.replace("%2$s", "%2$@"),
            )

            self.assertTrue((tmp_path / "Tests/HoyiProtocolTests/Fixtures/notifications.tsv").is_file())
            self.assertTrue((tmp_path / "Tests/HoyiProtocolTests/Fixtures/provenance.json").is_file())
            self.assertTrue((tmp_path / "Tests/HoyiProtocolTests/Fixtures/factory_curves_v3.tsv").is_file())
            self.assertTrue((tmp_path / "Tests/HoyiProtocolTests/Fixtures/factory_wire_v1.tsv").is_file())
            self.assertTrue((tmp_path / "Tests/HoyiProtocolTests/Fixtures/factory_slot_wire_v1.tsv").is_file())
            self.assertTrue((tmp_path / "Tests/HoyiSessionTests/Fixtures/shots.tsv").is_file())
            self.assertTrue((tmp_path / "Sources/HoyiData/Resources/factory_curves_v3.tsv").is_file())
            self.assertTrue((tmp_path / "Sources/HoyiData/Resources/factory_wire_v1.tsv").is_file())
            self.assertTrue((tmp_path / "Sources/HoyiData/Resources/factory_slot_wire_v1.tsv").is_file())
            self.assertTrue((tmp_path / "Sources/HoyiApp/Resources/noto_sans_sc_variable.ttf").is_file())
            self.assertTrue((tmp_path / "Sources/HoyiApp/Resources/NotoSansSC-OFL.txt").is_file())

            audio_dir = tmp_path / "Sources/HoyiApp/Resources/brew-feedback"
            self.assertEqual(len([p for p in audio_dir.iterdir() if p.is_file()]), 14)

            manifest_path = tmp_path / "Sources/HoyiApp/Resources/upstream-assets-manifest.json"
            self.assertTrue(manifest_path.is_file())
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(manifest["schemaVersion"], 1)
            self.assertEqual(manifest["counts"], summary)
            self.assertTrue(len(manifest["files"]) >= 30)
            for item in manifest["files"]:
                for field in ("source", "destination"):
                    value = str(item[field])
                    self.assertFalse(Path(value).is_absolute(), f"Manifest {field} must be relative: {value}")
                    self.assertFalse(value.startswith("/"), f"Manifest {field} must be relative: {value}")

            summary_again = sync_all(UPSTREAM_ROOT, tmp_path)
            self.assertEqual(summary_again, summary)

    def test_rejects_mismatched_placeholders_and_forbidden_chars(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_upstream = Path(tmp) / "upstream"
            out_dir = Path(tmp) / "out"
            _build_minimal_upstream(
                fake_upstream,
                zh_value="你好 %1$s",
                en_value="Hello %1$d",
            )
            with self.assertRaises(ValueError):
                sync_all(fake_upstream, out_dir)

        with tempfile.TemporaryDirectory() as tmp:
            fake_upstream = Path(tmp) / "upstream"
            out_dir = Path(tmp) / "out"
            _build_minimal_upstream(
                fake_upstream,
                zh_value="safe\u202Etext",
                en_value="safe text",
            )
            with self.assertRaises(ValueError):
                sync_all(fake_upstream, out_dir)

    def test_formatted_false_skips_conversion_and_parity_check(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_upstream = Path(tmp) / "upstream"
            out_dir = Path(tmp) / "out"
            _build_minimal_upstream(
                fake_upstream,
                zh_value="字面 %1$s 和 50% 进度",
                en_value="Literal %s only",
                formatted=False,
            )
            summary = sync_all(fake_upstream, out_dir)
            self.assertEqual(summary["zh_keys"], 1)
            self.assertEqual(summary["en_keys"], 1)
            catalog = json.loads(
                (out_dir / "Sources/HoyiApp/Resources/Localizable.xcstrings").read_text(encoding="utf-8")
            )
            locs = catalog["strings"]["k"]["localizations"]
            self.assertEqual(locs["zh-Hans"]["stringUnit"]["value"], "字面 %1$s 和 50% 进度")
            self.assertEqual(locs["en"]["stringUnit"]["value"], "Literal %s only")


def _build_minimal_upstream(
    root: Path,
    zh_value: str,
    en_value: str,
    formatted: bool = True,
) -> None:
    proto = root / "protocol-core/src/test/resources"
    proto.mkdir(parents=True)
    (proto / "golden.tsv").write_text("a\tb\n", encoding="utf-8")
    (proto / "provenance.json").write_text("{}\n", encoding="utf-8")

    session = root / "device-session/src/test/resources"
    session.mkdir(parents=True)
    (session / "shots.tsv").write_text("s\n", encoding="utf-8")

    assets = root / "mobile/src/main/assets"
    (assets / "brew-feedback").mkdir(parents=True)
    (assets / "licenses").mkdir(parents=True)
    for name in ("factory_curves_v3.tsv", "factory_wire_v1.tsv", "factory_slot_wire_v1.tsv"):
        (assets / name).write_text("f\n", encoding="utf-8")
    (assets / "licenses/NotoSansSC-OFL.txt").write_text("OFL\n", encoding="utf-8")
    for idx in range(14):
        (assets / "brew-feedback" / f"{idx}.mp3").write_bytes(b"mp3")

    fonts = root / "mobile/src/main/res/font"
    fonts.mkdir(parents=True)
    (fonts / "noto_sans_sc_variable.ttf").write_bytes(b"ttf")

    zh_dir = root / "mobile/src/main/res/values"
    en_dir = root / "mobile/src/main/res/values-en"
    zh_dir.mkdir(parents=True)
    en_dir.mkdir(parents=True)
    formatted_attr = "" if formatted else ' formatted="false"'
    (zh_dir / "strings.xml").write_text(
        f'<?xml version="1.0" encoding="utf-8"?><resources><string name="k"{formatted_attr}>{zh_value}</string></resources>',
        encoding="utf-8",
    )
    (en_dir / "strings.xml").write_text(
        f'<?xml version="1.0" encoding="utf-8"?><resources><string name="k"{formatted_attr}>{en_value}</string></resources>',
        encoding="utf-8",
    )


if __name__ == "__main__":
    unittest.main()
