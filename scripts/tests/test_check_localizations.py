# scripts/check-localizations.py のテスト。実際のカタログは使わず、合成したカタログだけで確かめる。
# 実行: python3 -B -m unittest discover -s scripts/tests
import importlib.util
import io
import json
import os
import sys
import tempfile
import unicodedata
import unittest
from pathlib import Path
from unittest import mock

# テストの実行で scripts/ に __pycache__ を作らないようにする
sys.dont_write_bytecode = True

# ファイル名にハイフンがあり普通の import では読めないので、パスを指定して読み込む
_SCRIPT = Path(__file__).resolve().parent.parent / "check-localizations.py"
_spec = importlib.util.spec_from_file_location("check_localizations", _SCRIPT)
checker = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(checker)
Finding = checker.Finding


def unit(value, state="translated"):
    return {"stringUnit": {"state": state, "value": value}}


def plural(**cases):
    return {"variations": {"plural": {name: unit(value) for name, value in cases.items()}}}


def substituted(value, **substitutions):
    """%#@名前@ を使う文言。substitutions には名前ごとに plural(...) の形を渡す"""
    return {
        "stringUnit": {"state": "translated", "value": value},
        "substitutions": {
            name: {"argNum": index, "formatSpecifier": "lld", **variations}
            for index, (name, variations) in enumerate(substitutions.items(), start=1)
        },
    }


def catalog(strings):
    return {"sourceLanguage": "en", "strings": strings, "version": "1.0"}


def complete_entry():
    return {
        "extractionState": "manual",
        "localizations": {"en": unit("Save"), "ja": unit("保存")},
    }


class CheckCatalogDataTests(unittest.TestCase):
    def check(self, strings):
        findings, skipped, checked = checker.check_catalog_data(catalog(strings))
        return findings, skipped, checked

    def test_complete_catalog_has_no_findings(self):
        findings, skipped, checked = self.check({
            "action.save": complete_entry(),
            "days": {
                "extractionState": "manual",
                "localizations": {
                    "en": plural(one="%lld day", other="%lld days"),
                    "ja": plural(other="%lld日"),
                },
            },
        })
        self.assertEqual(findings, [])
        self.assertEqual(skipped, [])
        self.assertEqual(checked, 2)

    def test_missing_language_is_reported_for_each_side(self):
        findings, _, _ = self.check({
            "only.en": {"localizations": {"en": unit("Only English")}},
            "only.ja": {"localizations": {"ja": unit("日本語だけ")}},
            "none": {"extractionState": "manual"},
        })
        self.assertEqual(findings, [
            Finding("missing_language", "only.en", "ja がない"),
            Finding("missing_language", "only.ja", "en がない"),
            Finding("missing_language", "none", "en がない"),
            Finding("missing_language", "none", "ja がない"),
        ])

    def test_untranslated_states_are_reported_with_state_name(self):
        findings, _, _ = self.check({
            "review": {"localizations": {"en": unit("Review"), "ja": unit("確認", state="needs_review")}},
            "new": {"localizations": {"en": unit("New", state="new"), "ja": unit("新規")}},
            "stale.unit": {"localizations": {"en": unit("Old"), "ja": unit("古い", state="stale")}},
            "no.state": {"localizations": {"en": unit("X"), "ja": {"stringUnit": {"value": "エックス"}}}},
        })
        self.assertEqual(findings, [
            Finding("not_translated", "review", "ja: state=needs_review"),
            Finding("not_translated", "new", "en: state=new"),
            Finding("not_translated", "stale.unit", "ja: state=stale"),
            Finding("not_translated", "no.state", "ja: state=(なし)"),
        ])

    def test_empty_value_is_reported(self):
        findings, _, _ = self.check({
            "blank": {"localizations": {"en": unit("Blank"), "ja": unit("")}},
            "not.string": {"localizations": {"en": unit(None), "ja": unit("文字列")}},
        })
        self.assertEqual(findings, [
            Finding("empty_value", "blank", "ja: value が空または文字列ではない"),
            Finding("unknown_structure", "not.string", "en: value が文字列ではない"),
        ])

    def test_translated_value_equal_to_key_is_an_error(self):
        # アプリは「キー = キー」を訳の欠落として扱うので、翻訳済みの訳がキーと同じなら失敗にする
        findings, _, _ = self.check({
            "same.key": {"localizations": {"en": unit("same.key"), "ja": unit("同じではない")}},
            "same.plural": {"localizations": {
                "en": plural(one="same.plural", other="%lld items"), "ja": plural(other="%lld件"),
            }},
            # 未完了なら not_translated の警告だけにする（空の未完了訳と同じ扱い）
            "same.new": {"localizations": {"en": unit("Same"), "ja": unit("same.new", state="new")}},
        })
        self.assertEqual(findings, [
            Finding("value_equals_key", "same.key", "en: value がキーと同じ"),
            Finding("value_equals_key", "same.plural", "en/plural.one: value がキーと同じ"),
            Finding("not_translated", "same.new", "ja: state=new"),
        ])
        self.assertNotIn("value_equals_key", checker.WARNING_ONLY_KINDS)

    def test_whitespace_only_value_is_allowed(self):
        # 実カタログの区切り文字（日本語は全角空白1つ）のように、空白だけの文言は意図した翻訳として扱う
        findings, _, _ = self.check({
            "separator": {"localizations": {"en": unit("; "), "ja": unit("　")}},
            "space": {"localizations": {"en": unit(" "), "ja": unit("  ")}},
        })
        self.assertEqual(findings, [])

    def test_english_plural_requires_one_and_other(self):
        findings, _, _ = self.check({
            "sets": {"localizations": {"en": plural(other="%lld sets"), "ja": plural(other="%lldセット")}},
        })
        self.assertEqual(findings, [Finding("missing_plural", "sets", "en/plural.one がない")])

    def test_japanese_plural_requires_other_only(self):
        findings, _, _ = self.check({
            "weeks": {
                "localizations": {
                    "en": plural(one="%lld week", other="%lld weeks"),
                    # 日本語に one だけあって other がない場合は漏れ。余分な one 自体は警告しない
                    "ja": plural(one="%lld週"),
                },
            },
        })
        self.assertEqual(findings, [Finding("missing_plural", "weeks", "ja/plural.other がない")])

    def test_untranslated_plural_case_is_reported_with_its_path(self):
        entry = {"localizations": {"en": plural(one="%lld day", other="%lld days"), "ja": plural(other="%lld日")}}
        entry["localizations"]["ja"]["variations"]["plural"]["other"]["stringUnit"]["state"] = "needs_review"
        findings, _, _ = self.check({"days": entry})
        self.assertEqual(findings, [Finding("not_translated", "days", "ja/plural.other: state=needs_review")])

    def test_substitution_plurals_are_checked(self):
        findings, _, _ = self.check({
            "summary": {
                "localizations": {
                    "en": {
                        "stringUnit": {"state": "translated", "value": "%#@sets@"},
                        "substitutions": {
                            "sets": {"argNum": 1, "formatSpecifier": "lld", "variations": {"plural": {"other": unit("%arg sets")}}},
                        },
                    },
                    "ja": unit("%lldセット"),
                },
            },
        })
        self.assertEqual(findings, [Finding("missing_plural", "summary", "en/substitutions.sets/plural.one がない")])

    def test_substitution_reference_without_definition_is_reported_per_language(self):
        # 置き換えは言語ごとに持つので、英語にだけ定義があっても日本語の参照は漏れとして出す（逆も同じ）
        findings, _, _ = self.check({
            "ja.missing": {
                "localizations": {
                    "en": substituted("%#@sets@", sets=plural(one="%arg set", other="%arg sets")),
                    "ja": unit("%#@sets@"),
                },
            },
            "en.missing": {
                "localizations": {
                    "en": substituted("%#@sets@ in %#@days@", sets=plural(one="%arg set", other="%arg sets")),
                    "ja": substituted("%#@days@で%#@sets@", sets=plural(other="%argセット"), days=plural(other="%arg日")),
                },
            },
        })
        self.assertEqual(findings, [
            Finding("missing_substitution", "ja.missing", "ja: %#@sets@ が substitutions にない"),
            Finding("missing_substitution", "en.missing", "en: %#@days@ が substitutions にない"),
        ])

    def test_valid_substitution_references_and_plain_strings_are_not_reported(self):
        findings, _, _ = self.check({
            # 複数の参照、日本語での順序の入れ替え、位置指定つきの参照
            "multi": {
                "localizations": {
                    "en": substituted(
                        "%#@sets@ in %#@days@",
                        sets=plural(one="%arg set", other="%arg sets"),
                        days=plural(one="%arg day", other="%arg days"),
                    ),
                    "ja": substituted("%2$#@days@で%1$#@sets@", sets=plural(other="%argセット"), days=plural(other="%arg日")),
                },
            },
            # 参照のない通常の書式・文字としての %（%% の直後の #@...@ は参照ではない）
            "plain": {"localizations": {"en": unit("%lld kg %@ 100%%"), "ja": unit("%lld kg %@ 100%%")}},
            "escaped": {"localizations": {"en": unit("%%#@sets@"), "ja": unit("%%%%#@sets@ %d%%")}},
        })
        self.assertEqual(findings, [])

    def test_substitution_references_inside_nested_units_are_checked(self):
        # 置き換えの中の文言も、同じ言語の substitutions と照らし合わせる。同じ名前の不足は1回だけ出す
        findings, _, _ = self.check({
            "nested": {
                "localizations": {
                    "en": substituted("%#@sets@", sets=plural(one="%arg set", other="%arg sets %#@extra@ %#@extra@")),
                    "ja": substituted("%#@sets@", sets=plural(other="%argセット")),
                },
            },
        })
        self.assertEqual(findings, [
            Finding("missing_substitution", "nested", "en/substitutions.sets/plural.other: %#@extra@ が substitutions にない"),
        ])

    def test_unreadable_substitutions_do_not_add_reference_warnings(self):
        findings, _, _ = self.check({
            "bad": {
                "localizations": {
                    "en": {"stringUnit": {"state": "translated", "value": "%#@sets@"}, "substitutions": []},
                    "ja": unit("ok"),
                },
            },
        })
        self.assertEqual(findings, [Finding("unknown_structure", "bad", "en/substitutions: 読み取れない")])

    def test_unknown_variation_types_are_unknown_structure(self):
        findings, _, _ = self.check({
            "width": {
                "localizations": {
                    "en": {"variations": {"width": {"short": unit("S")}}},
                    # 既知の plural は今までどおり検査し、未知の種別だけを知らせる
                    "ja": {"variations": {"plural": {"other": unit("%lld件")}, "gender": "text"}},
                },
            },
        })
        self.assertEqual(findings, [
            Finding("unknown_structure", "width", "en/width: 未知の variation 種別"),
            Finding("unknown_structure", "width", "ja/gender: 未知の variation 種別"),
        ])

    def test_device_variations_are_followed(self):
        findings, _, _ = self.check({
            "device": {
                "localizations": {
                    "en": {"variations": {"device": {"mac": unit("Mac"), "other": unit("Other")}}},
                    "ja": {"variations": {"device": {"mac": unit("", state="new")}}},
                },
            },
        })
        self.assertEqual(findings, [
            Finding("not_translated", "device", "ja/device.mac: state=new"),
        ])

    def test_new_empty_translation_is_only_an_incomplete_translation_warning(self):
        findings, _, _ = self.check({
            "new.empty": {"localizations": {"en": unit("Text"), "ja": unit("", state="new")}},
        })
        self.assertEqual(findings, [Finding("not_translated", "new.empty", "ja: state=new")])

    def test_review_pending_empty_translation_is_only_a_warning(self):
        findings, _, _ = self.check({
            "review.empty": {"localizations": {"en": unit("Text"), "ja": unit("", state="needs_review")}},
        })
        self.assertEqual(findings, [Finding("not_translated", "review.empty", "ja: state=needs_review")])

    def test_invalid_state_and_value_types_are_structural_failures(self):
        findings, _, _ = self.check({
            "bad.state": {"localizations": {"en": unit("Text"), "ja": unit("訳", state=7)}},
            "bad.value": {"localizations": {"en": unit("Text"), "ja": unit(None)}},
        })
        self.assertEqual(findings, [
            Finding("unknown_structure", "bad.state", "ja: state が文字列ではない"),
            Finding("not_translated", "bad.state", "ja: state=(なし)"),
            Finding("unknown_structure", "bad.value", "ja: value が文字列ではない"),
        ])

    def test_empty_non_plural_variations_are_unknown_structure(self):
        findings, _, _ = self.check({
            "device": {
                "localizations": {
                    "en": unit("Device"),
                    "ja": {"variations": {"device": {}}},
                },
            },
        })
        self.assertEqual(findings, [Finding("unknown_structure", "device", "ja/device: 分類が空")])

    def test_empty_plural_is_reported_as_missing_categories_only(self):
        # plural の空は必要な分類の不足として出し、unknown_structure を重ねて出さない
        findings, _, _ = self.check({
            "days": {"localizations": {"en": {"variations": {"plural": {}}}, "ja": plural(other="%lld日")}},
        })
        self.assertEqual(findings, [
            Finding("missing_plural", "days", "en/plural.one がない"),
            Finding("missing_plural", "days", "en/plural.other がない"),
        ])

    def test_should_not_translate_entries_are_skipped(self):
        findings, skipped, checked = self.check({
            "Melete": {"shouldTranslate": False},
            "action.save": complete_entry(),
        })
        self.assertEqual(findings, [])
        self.assertEqual(skipped, ["Melete"])
        self.assertEqual(checked, 1)

    def test_stale_extraction_state_is_reported_separately(self):
        entry = complete_entry()
        entry["extractionState"] = "stale"
        findings, _, _ = self.check({"old.key": entry})
        self.assertEqual(findings, [Finding("stale_key", "old.key", "extractionState=stale")])

    def test_other_extraction_states_are_checked_normally(self):
        strings = {}
        for state in ("manual", "extracted_with_value", "migrated", None):
            entry = complete_entry()
            if state is None:
                del entry["extractionState"]
            else:
                entry["extractionState"] = state
            strings[f"key.{state}"] = entry
        findings, _, checked = self.check(strings)
        self.assertEqual(findings, [])
        self.assertEqual(checked, 4)

    def test_extra_languages_are_ignored(self):
        entry = complete_entry()
        entry["localizations"]["fr"] = unit("", state="new")
        findings, _, _ = self.check({"action.save": entry})
        self.assertEqual(findings, [])

    def test_unexpected_shapes_become_findings_instead_of_errors(self):
        findings, _, _ = self.check({
            "not.object": "text",
            "bad.localizations": {"localizations": []},
            "bad.language": {"localizations": {"en": "Save", "ja": {}}},
        })
        self.assertEqual(findings, [
            Finding("unknown_structure", "not.object", "項目がオブジェクトではない"),
            Finding("unknown_structure", "bad.localizations", "localizations が読み取れない"),
            Finding("unknown_structure", "bad.language", "en: オブジェクトではない"),
            Finding("unknown_structure", "bad.language", "ja: stringUnit も variations もない"),
        ])

    def test_catalog_without_strings_is_reported(self):
        findings, _, checked = checker.check_catalog_data({"sourceLanguage": "en"})
        self.assertEqual([f.kind for f in findings], ["catalog_error"])
        self.assertEqual(checked, 0)


class FileAndOutputTests(unittest.TestCase):
    def setUp(self):
        tmpdir = os.environ.get("TMPDIR")
        if not tmpdir or not os.path.isdir(tmpdir):
            self.skipTest("TMPDIR が設定されていないか、実在するディレクトリではありません")
        self.temp = tempfile.TemporaryDirectory(dir=tmpdir)
        self.dir = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def write(self, name, text):
        path = self.dir / name
        path.write_text(text, encoding="utf-8")
        return path

    def test_broken_json_is_reported_as_an_error_annotation(self):
        path = self.write("Broken.xcstrings", '{"strings": {')
        out = io.StringIO()
        total = checker.run([str(path)], out=out)
        self.assertEqual(total, 1)
        self.assertIn("JSONが壊れている", out.getvalue())
        # CIを失敗させる種類は、警告ではなくエラーの注釈にする
        self.assertIn("::error ", out.getvalue())
        self.assertNotIn("::warning ", out.getvalue())

    def test_missing_file_is_a_warning(self):
        out = io.StringIO()
        total = checker.run([str(self.dir / "Missing.xcstrings")], out=out)
        self.assertEqual(total, 1)
        self.assertIn("読み込めない", out.getvalue())

    def test_main_allows_missing_translation_but_fails_on_broken_catalog(self):
        missing = self.write("MissingTranslation.xcstrings", json.dumps(catalog({
            "action.save": {"localizations": {"en": unit("Save")}},
        })))
        out = io.StringIO()
        with mock.patch.dict(os.environ, clear=False), mock.patch.object(sys, "stdout", out):
            os.environ.pop("GITHUB_STEP_SUMMARY", None)
            self.assertEqual(checker.main(["check-localizations.py", str(missing)]), 0)
        self.assertIn("[missing_language]", out.getvalue())
        self.assertIn("::warning ", out.getvalue())

        path = self.write("Broken.xcstrings", "not json")
        out = io.StringIO()
        with mock.patch.dict(os.environ, clear=False), mock.patch.object(sys, "stdout", out):
            os.environ.pop("GITHUB_STEP_SUMMARY", None)
            self.assertEqual(checker.main(["check-localizations.py", str(path)]), 1)
        self.assertIn("JSONが壊れている", out.getvalue())

    def test_main_treats_structural_findings_as_failures_but_not_translation_gaps(self):
        fixtures = {
            "MissingPlural.xcstrings": catalog({"days": {"localizations": {
                "en": plural(other="%lld days"), "ja": plural(other="%lld日")
            }}}),
            "ValueEqualsKey.xcstrings": catalog({"same.key": {"localizations": {
                "en": unit("same.key"), "ja": unit("同じではない")
            }}}),
            "Untranslated.xcstrings": catalog({"review": {"localizations": {
                "en": unit("Review"), "ja": unit("確認", state="needs_review")
            }}}),
            "Empty.xcstrings": catalog({"empty": {"localizations": {
                "en": unit("Text"), "ja": unit("")
            }}}),
            "MissingSubstitution.xcstrings": catalog({"bad": {"localizations": {
                "en": unit("%#@sets@"), "ja": unit("OK")
            }}}),
        }
        for name, data in fixtures.items():
            path = self.write(name, json.dumps(data))
            out = io.StringIO()
            with mock.patch.dict(os.environ, clear=False), mock.patch.object(sys, "stdout", out):
                os.environ.pop("GITHUB_STEP_SUMMARY", None)
                status = checker.main(["check-localizations.py", str(path)])
            self.assertEqual(status, 1 if name.startswith(("Empty", "MissingSubstitution", "ValueEqualsKey")) else 0, name)

    def test_main_fails_for_duplicate_and_missing_file(self):
        duplicate = self.write("Duplicate.xcstrings", '{"strings":{},"strings":{}}')
        missing = self.dir / "DoesNotExist.xcstrings"
        for path in (duplicate, missing):
            with mock.patch.dict(os.environ, clear=False), mock.patch("sys.stdout", io.StringIO()):
                os.environ.pop("GITHUB_STEP_SUMMARY", None)
                self.assertEqual(checker.main(["check-localizations.py", str(path)]), 1)

    def test_main_fails_when_summary_output_fails_without_rechecking(self):
        path = self.write("Ok.xcstrings", json.dumps(catalog({"action.save": complete_entry()})))
        with mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(self.dir)}), \
                mock.patch("sys.stdout", io.StringIO()), \
                mock.patch.object(checker, "check_catalog_file", wraps=checker.check_catalog_file) as check:
            self.assertEqual(checker.main(["check-localizations.py", str(path)]), 1)
        check.assert_called_once_with(str(path))

    def test_main_fails_when_report_output_fails(self):
        class BrokenOutput:
            def write(self, _text):
                raise OSError("output failed")

        path = self.write("Ok.xcstrings", json.dumps(catalog({"action.save": complete_entry()})))
        with mock.patch.dict(os.environ, clear=False), mock.patch.object(sys, "stdout", BrokenOutput()):
            os.environ.pop("GITHUB_STEP_SUMMARY", None)
            self.assertEqual(checker.main(["check-localizations.py", str(path)]), 1)

    def test_unexpected_exception_is_a_warning(self):
        path = self.write("Ok.xcstrings", json.dumps(catalog({"action.save": complete_entry()})))
        out = io.StringIO()
        # 概要の書き出し先がフォルダだと open が失敗する。それでも例外を外へ出さない
        total = checker.run([str(path)], out=out, summary_path=str(self.dir))
        self.assertEqual(total, 1)
        self.assertIn("翻訳漏れの確認に失敗", out.getvalue())

    def test_report_lists_breakdown_and_key_names(self):
        path = self.write("Localizable.xcstrings", json.dumps(catalog({
            "action.save": complete_entry(),
            "goal.title": {"localizations": {"en": unit("Goal")}},
            "goal.review": {"localizations": {"en": unit("Review"), "ja": unit("確認", state="needs_review")}},
        })))
        out = io.StringIO()
        summary = self.dir / "summary.md"
        total = checker.run([str(path)], out=out, summary_path=str(summary))
        text = out.getvalue()
        self.assertEqual(total, 2)
        self.assertIn("[missing_language] 言語の翻訳がない: 1 件", text)
        self.assertIn("- goal.title: ja がない", text)
        self.assertIn("[not_translated]", text)
        self.assertIn("- goal.review: ja: state=needs_review", text)
        # 警告は種類ごとに1行にまとめ、キー名を含める
        warnings = [line for line in text.splitlines() if line.startswith("::warning ")]
        self.assertEqual(len(warnings), 2)
        self.assertTrue(any("goal.title" in line for line in warnings))
        markdown = summary.read_text(encoding="utf-8")
        self.assertIn("| missing_language |", markdown)
        self.assertIn("`goal.title`", markdown)
        self.assertIn("翻訳リソースの不足・未翻訳は警告のみ", markdown)
        self.assertIn("カタログの構造異常や入出力エラーなどはCIを失敗させます", markdown)

    def test_annotation_level_follows_whether_the_kind_fails_ci(self):
        findings = [
            Finding("missing_language", "goal.title", "ja がない"),
            Finding("not_translated", "goal.review", "ja: state=new"),
            Finding("empty_value", "goal.empty", "ja: value が空"),
            Finding("unused_key", "goal.old", "Melete のコードに現れない"),
        ]
        annotations = checker.render_annotations("Localizable.xcstrings", findings)
        levels = {line.split("title=", 1)[1].split("::", 1)[0]: line.split(" ", 1)[0] for line in annotations}
        self.assertEqual(levels, {
            "翻訳漏れ missing_language": "::warning",
            "翻訳漏れ not_translated": "::warning",
            "翻訳カタログの異常 empty_value": "::error",
            "翻訳カタログの異常 unused_key": "::error",
        })

    def test_unused_keys_are_found_from_literals_interpolations_and_dynamic_prefixes(self):
        sources = [
            'Text(L10n.string("action.save"))',
            # 補間の中に書いたキーも見つける
            'Text("\\(L10n.string("calendar.logged")), \\(L10n.string(flag ? "calendar.selected" : "calendar.notSelected"))")',
            # 補間で組み立てるキーは、その接頭辞で始まるものを使われているとみなす
            'localizer.string("purpose.\\(rawValue)")',
            'localizer.string("ai.disclosure.\\(key).title")',
        ]
        keys = ["action.save", "calendar.logged", "calendar.selected", "calendar.notSelected",
                "purpose.strength", "ai.disclosure.sent.title", "ai.disclosure.sent.body",
                "action.saveAll", "calendar", "old.key"]
        # "action.saveAll" は "action.save" を含むが、キーの文字列全体（引用符つき）が無いので未使用
        self.assertEqual(checker.find_unused_keys(keys, sources), ["action.saveAll", "calendar", "old.key"])

    def test_main_with_sources_fails_only_on_unused_keys(self):
        sources = self.dir / "Sources"
        sources.mkdir()
        (sources / "View.swift").write_text('Text(L10n.string("action.save"))\n', encoding="utf-8")
        used = self.write("Used.xcstrings", json.dumps(catalog({"action.save": complete_entry()})))
        unused = self.write("Unused.xcstrings", json.dumps(catalog({
            "action.save": complete_entry(), "old.key": complete_entry(),
        })))
        for path, expected in ((used, 0), (unused, 1)):
            out = io.StringIO()
            with mock.patch.dict(os.environ, clear=False), mock.patch.object(sys, "stdout", out):
                os.environ.pop("GITHUB_STEP_SUMMARY", None)
                self.assertEqual(checker.main(["check-localizations.py", "--sources", str(sources), str(path)]), expected, path.name)
        self.assertIn("[unused_key]", out.getvalue())
        self.assertIn("- old.key:", out.getvalue())
        # --sources を付けなければ、コードとの照合はしない（合成カタログの検査など）
        with mock.patch.dict(os.environ, clear=False), mock.patch("sys.stdout", io.StringIO()):
            os.environ.pop("GITHUB_STEP_SUMMARY", None)
            self.assertEqual(checker.main(["check-localizations.py", str(unused)]), 0)

    def test_sources_without_swift_files_or_value_fail(self):
        empty = self.dir / "Empty"
        empty.mkdir()
        path = self.write("Ok.xcstrings", json.dumps(catalog({"action.save": complete_entry()})))
        for argv in (["--sources", str(empty), str(path)], [str(path), "--sources"]):
            out = io.StringIO()
            with mock.patch.dict(os.environ, clear=False), mock.patch.object(sys, "stdout", out):
                os.environ.pop("GITHUB_STEP_SUMMARY", None)
                self.assertEqual(checker.main(["check-localizations.py", *argv]), 1, argv)
            self.assertIn("::error ", out.getvalue())

    def test_clean_catalog_reports_no_warnings(self):
        path = self.write("Localizable.xcstrings", json.dumps(catalog({"action.save": complete_entry()})))
        out = io.StringIO()
        self.assertEqual(checker.run([str(path)], out=out), 0)
        self.assertNotIn("::warning", out.getvalue())
        self.assertIn("漏れは見つかりませんでした", out.getvalue())

    def test_annotation_special_characters_are_escaped(self):
        findings = [Finding("missing_language", "100%\nnext", "ja がない")]
        [line] = checker.render_annotations("a,b:c.xcstrings", findings)
        self.assertIn("file=a%2Cb%3Ac.xcstrings", line)
        # 改行は %0A（GitHub上で改行に戻る）ではなく、見える表記 \n にする
        self.assertIn("100%25\\nnext", line)
        self.assertNotIn("\n", line)

    def test_actions_control_sequences_inside_catalog_strings_are_escaped_everywhere(self):
        payload = "prefix ::error:: injected ::stop-commands::token suffix"
        path = self.write("Actions.xcstrings", json.dumps(catalog({
            payload: {"localizations": {"en": unit("Text")}},
        })))
        findings, _, _ = checker.check_catalog_file(path)
        report = checker.render_report(path, findings, [], 1)
        annotations = "\n".join(checker.render_annotations(path, findings))
        summary = checker.render_summary(path, findings, [], 1)
        expected = r"prefix :\x3aerror:\x3a injected :\x3astop-commands:\x3atoken suffix"
        for output in (report, annotations, summary):
            self.assertIn(expected, output)
            self.assertNotIn("::error::", output)
            self.assertNotIn("::stop-commands::", output)

    def assert_no_injected_commands(self, text):
        """出力のどの行も、こちらが出した ::warning・::error（後ろに空白と属性が続く形）以外のコマンドとして解釈されないことを確かめる"""
        for line in text.split("\n"):
            # GitHub Actions は行頭の空白を除いてから :: で始まるかを見る
            stripped = line.lstrip()
            if stripped.startswith("::"):
                self.assertTrue(stripped.startswith(("::warning ", "::error ")), line)
            self.assertNotIn("##[", line)
            for char in line:
                self.assertNotIn(unicodedata.category(char), ("Cc", "Cf", "Cs", "Zl", "Zp"), repr(line))

    def test_control_characters_in_catalog_cannot_inject_commands(self):
        evil_key = "evil\n::error::injected\r::stop-commands::token x\x1b[31m‮##[error]legacy"
        evil_state = "new\n::error::from-state"
        path = self.write("bad\n::error::path.xcstrings", json.dumps(catalog({
            evil_key: {"localizations": {"en": unit("Evil")}},
            "state.key": {"localizations": {"en": unit("S", state=evil_state), "ja": unit("エス")}},
            "device.key": {"localizations": {
                "en": unit("D"),
                "ja": {"variations": {"device": {"mac\n::error::case": unit("", state="new")}}},
            }},
            "skip\n::error::skipped": {"shouldTranslate": False},
        })))
        out = io.StringIO()
        summary = self.dir / "summary.md"
        total = checker.run([str(path)], out=out, summary_path=str(summary))
        text = out.getvalue()
        # state=new の空訳は empty_value を重ねず not_translated の1件だけ
        self.assertEqual(total, 3)
        self.assert_no_injected_commands(text)
        # 消さずに見える表記で残すので、どのキーかは分かる
        self.assertIn(r"evil\n:\x3aerror:\x3ainjected\r:\x3astop-commands:\x3atoken\u2028x\x1b[31m\u202e#\x23[error]legacy", text)
        self.assertIn(r"state=new\n:\x3aerror:\x3afrom-state", text)
        self.assertIn(r"ja/device.mac\n:\x3aerror:\x3acase", text)
        self.assertIn(r"skip\n:\x3aerror:\x3askipped", text)
        self.assertIn(r"bad\n:\x3aerror:\x3apath.xcstrings", text)
        # catalog 由来の危険なコマンドは実コマンドとして出力せず、意図した warning 境界だけを許す
        for dangerous in ("::error::", "::stop-commands::"):
            self.assertNotIn(dangerous, text)
        markdown = summary.read_text(encoding="utf-8")
        self.assert_no_injected_commands(markdown)
        self.assertIn(r"`evil\n:\x3aerror:\x3ainjected", markdown)
        for dangerous in ("::error::", "::stop-commands::"):
            self.assertNotIn(dangerous, markdown)

    def test_backslash_is_kept_distinguishable_from_escapes(self):
        self.assertEqual(checker.safe_text("a\\nb"), "a\\\\nb")
        self.assertEqual(checker.safe_text("a\nb"), "a\\nb")
        self.assertEqual(checker.safe_text("\x00\x7f\U000E0001"), "\\x00\\x7f\\U000e0001")
        self.assertEqual(checker.safe_text("\ud800"), "\\ud800")
        # 「##[」は「###[」の中にあっても崩す
        self.assertNotIn("##[", checker.safe_text("###[error]"))

    def test_unreadable_file_message_is_sanitized(self):
        out = io.StringIO()
        checker.run([str(self.dir / "missing\n::error::x.xcstrings")], out=out)
        self.assert_no_injected_commands(out.getvalue())

    def test_duplicate_json_keys_are_reported_with_location(self):
        en = '{"stringUnit":{"state":"translated","value":"A"}}'
        ja = '{"stringUnit":{"state":"translated","value":"あ"}}'
        path = self.write("Dup.xcstrings", (
            '{"sourceLanguage":"en","version":"1.0","version":"1.0","strings":{'
            f'"a":{{"localizations":{{"en":{en},"en":{en},"ja":{ja}}}}},'
            f'"b":{{"localizations":{{"en":{en},"ja":{ja}}}}},'
            f'"b":{{"localizations":{{"en":{en}}}}}'
            '}}'
        ))
        findings, _, checked = checker.check_catalog_file(path)
        self.assertEqual(checked, 2)
        self.assertEqual(findings, [
            Finding("duplicate_key", "(catalog)", "(最上位): 名前 version が 2 回ある"),
            Finding("duplicate_key", "b", "strings: 名前 b が 2 回ある"),
            Finding("duplicate_key", "a", "localizations: 名前 en が 2 回ある"),
            # 重複したキーは、通常の json.loads と同じく最後のものを検査する
            Finding("missing_language", "b", "ja がない"),
        ])
        out = io.StringIO()
        checker.run([str(path)], out=out)
        self.assertIn("[duplicate_key]", out.getvalue())

    def test_duplicates_inside_overwritten_values_are_reported(self):
        # 先に出てきて後の値に上書きされた（検査されない）オブジェクトの中の重複も知らせる
        en = '{"stringUnit":{"state":"translated","value":"A"}}'
        ja = '{"stringUnit":{"state":"translated","value":"あ"}}'
        path = self.write("DupDiscarded.xcstrings", (
            '{"sourceLanguage":"en","version":"1.0","strings":{'
            f'"a":{{"localizations":{{"en":{en},"en":{en},"ja":{ja}}}}},'
            f'"a":{{"localizations":{{"en":{{"stringUnit":{{"state":"new","state":"translated","value":"A"}}}},"ja":{ja}}}}},'
            f'"a":{{"localizations":{{"en":{en},"ja":{ja}}}}}'
            '},"strings":{}}'
        ))
        findings, _, checked = checker.check_catalog_file(path)
        # 最後の "strings" は空なので、検査するキーはない
        self.assertEqual(checked, 0)
        self.assertEqual(findings, [
            Finding("duplicate_key", "(catalog)", "(最上位): 名前 strings が 2 回ある"),
            Finding("duplicate_key", "a", "strings: 名前 a が 3 回ある（上書きされた strings の 1 個目の中）"),
            Finding(
                "duplicate_key", "a",
                "localizations: 名前 en が 2 回ある（上書きされた strings の 1 個目の中）（上書きされた a の 1 個目の中）",
            ),
            Finding(
                "duplicate_key", "a",
                "localizations/en/stringUnit: 名前 state が 2 回ある（上書きされた strings の 1 個目の中）（上書きされた a の 2 個目の中）",
            ),
        ])

    def test_catalog_without_duplicates_has_no_duplicate_findings(self):
        path = self.write("Ok.xcstrings", json.dumps(catalog({"action.save": complete_entry()})))
        findings, _, _ = checker.check_catalog_file(path)
        self.assertEqual(findings, [])


if __name__ == "__main__":
    unittest.main()
