#!/usr/bin/env python3
# String Catalog（.xcstrings）の英語・日本語の翻訳漏れを探して、警告として一覧に出す。
# 設計（docs/ja/design/localization-design.md）どおり、翻訳リソースの不足・未翻訳だけではCIを失敗させない。
# カタログの構造異常・重複キーなどの検査結果や、入出力エラーは失敗させる。
# 標準ライブラリだけを使い、ネットワークには接続しない。
# 使い方: scripts/check-localizations.py [--sources フォルダ] [カタログのパス ...]（省略時は Melete/Localizable.xcstrings）
# --sources を付けると、そのフォルダの Swift のコードに現れないキーを unused_key として失敗にする
import json
import os
import re
import sys
import unicodedata
from collections import Counter
from pathlib import Path

REQUIRED_LANGUAGES = ("en", "ja")
# 翻訳リソースの欠落だけは方針どおり警告にとどめる。それ以外の検査結果は
# カタログの破損・重複・未使用キーなど、CIで見逃さないため失敗扱いにする。
WARNING_ONLY_KINDS = {"missing_language", "missing_plural", "not_translated"}
# 言語ごとに必要な複数形の分類。英語は単数と複数、日本語は数で形が変わらないので other だけ
REQUIRED_PLURAL_CATEGORIES = {"en": ("one", "other"), "ja": ("other",)}
DEFAULT_CATALOG = Path(__file__).resolve().parent.parent / "Melete" / "Localizable.xcstrings"
# String Catalog の variations の種別。これ以外は中身の読み方が分からないので unknown_structure にする
KNOWN_VARIATION_TYPES = ("plural", "device")
# 文言の中の置き換えの参照 %#@名前@（位置指定つきの %1$#@名前@ も）。
# %% は文字としての % なので、先に %% として読み飛ばし、%%#@名前@ を参照と見なさないようにする
SUBSTITUTION_REFERENCE = re.compile(r"%(?:%|(?:\d+\$)?#@([^@]*)@)")

# 種類ごとの説明（一覧の見出しに使う）。並び順は出力の順番
KINDS = {
    "missing_language": "言語の翻訳がない",
    "missing_plural": "必要な複数形の分類がない",
    "missing_substitution": "文言が参照する置き換え（%#@名前@）が同じ言語の substitutions にない",
    "not_translated": "翻訳済み（translated）になっていない",
    "empty_value": "文言が空",
    "value_equals_key": "文言がキーと同じ（アプリは訳が無いものとして扱う）",
    "unknown_structure": "形式を読み取れない",
    "stale_key": "コードで使われていない（extractionState が stale）",
    "unused_key": "Swiftのコードに現れない（--sources のフォルダで、キーの文字列も、キーを組み立てる接頭辞も見つからない）",
    "duplicate_key": "JSONの同じオブジェクトに同じ名前が複数ある（最後のものだけを検査する）",
    "catalog_error": "カタログを検査できない",
}


class Finding:
    """見つかった漏れ1件。kind は KINDS のキー、key は文言キー、detail は場所と状態の説明"""

    def __init__(self, kind, key, detail):
        self.kind = kind
        self.key = key
        self.detail = detail

    def __eq__(self, other):
        return (self.kind, self.key, self.detail) == (other.kind, other.key, other.detail)

    def __repr__(self):
        return f"Finding({self.kind!r}, {self.key!r}, {self.detail!r})"


def missing_substitution_references(value, substitution_names):
    """文言が参照している置き換えの名前のうち、substitution_names にないものを出てきた順に（重複なしで）返す"""
    missing = []
    for match in SUBSTITUTION_REFERENCE.finditer(value):
        name = match.group(1)
        # group(1) が None なのは %% に一致したとき（参照ではない）
        if name is not None and name not in substitution_names and name not in missing:
            missing.append(name)
    return missing


def check_string_unit(key, path, unit, substitution_names):
    """stringUnit 1つを確かめる。path は「ja」「en/plural.one」のような場所の表記。
    substitution_names はこの文言から参照できる置き換えの名前。None のときは参照を検査しない"""
    if not isinstance(unit, dict):
        return [Finding("unknown_structure", key, f"{path}: stringUnit がオブジェクトではない")]
    findings = []
    state = unit.get("state")
    if "state" in unit and not isinstance(state, str):
        findings.append(Finding("unknown_structure", key, f"{path}: state が文字列ではない"))
        state = None
    # 状態がないものは、Xcodeが翻訳済みとして扱う形ではないので漏れとして数える
    if state != "translated":
        findings.append(Finding("not_translated", key, f"{path}: state={state if state is not None else '(なし)'}"))
    value = unit.get("value")
    # 空白だけの文言（区切りの全角空白など）は意図した翻訳のことがあるので、長さ0のときだけ漏れとする
    if not isinstance(value, str):
        findings.append(Finding("unknown_structure", key, f"{path}: value が文字列ではない"))
    elif value == "" and state == "translated":
        findings.append(Finding("empty_value", key, f"{path}: value が空または文字列ではない"))
    elif value == key and state == "translated":
        # ビルドは訳の無い文言（書式指定・複数形のあるもの）を「キー = キー」として出力し、アプリはそれを欠落として扱う。
        # 翻訳済みの訳がキーと同じだと区別できず表示されなくなるので、壊れた訳として失敗にする
        findings.append(Finding("value_equals_key", key, f"{path}: value がキーと同じ"))
    elif substitution_names is not None:
        # 置き換えは言語ごとに持つので、英語の文言は英語の、日本語の文言は日本語の substitutions と照らし合わせる
        for name in missing_substitution_references(value, substitution_names):
            findings.append(Finding("missing_substitution", key, f"{path}: %#@{name}@ が substitutions にない"))
    return findings


def check_variations(key, language, path, variations, substitution_names):
    """variations（plural・device）を確かめる。入れ子になっていてもたどる"""
    if not isinstance(variations, dict) or not variations:
        return [Finding("unknown_structure", key, f"{path}: variations が空または読み取れない")]
    findings = []
    for variation_type, cases in variations.items():
        case_path = f"{path}/{variation_type}"
        # 知らない種別は、どの分類が必要か・中身をどう読むかが分からないので、たどらずに知らせる
        if variation_type not in KNOWN_VARIATION_TYPES:
            findings.append(Finding("unknown_structure", key, f"{case_path}: 未知の variation 種別"))
            continue
        if not isinstance(cases, dict):
            findings.append(Finding("unknown_structure", key, f"{case_path}: 読み取れない"))
            continue
        # plural の空は下で必要な分類の不足として出る。device の空は文言が1つもない形
        if not cases and variation_type != "plural":
            findings.append(Finding("unknown_structure", key, f"{case_path}: 分類が空"))
            continue
        if variation_type == "plural":
            for category in REQUIRED_PLURAL_CATEGORIES.get(language, ("other",)):
                if category not in cases:
                    findings.append(Finding("missing_plural", key, f"{case_path}.{category} がない"))
        # 余分な分類（日本語の one など）は害がないので警告しない。あるものは中身を確かめる
        for case_name, node in cases.items():
            findings.extend(check_node(key, language, f"{case_path}.{case_name}", node, substitution_names))
    return findings


def check_node(key, language, path, node, substitution_names=frozenset()):
    """1言語ぶん（または variations の1分類）の中身を確かめる。
    substitution_names は外側から引き継いだ、参照できる置き換えの名前（言語の直下では空）"""
    if not isinstance(node, dict):
        return [Finding("unknown_structure", key, f"{path}: オブジェクトではない")]
    findings = []
    has_content = False
    substitutions = node.get("substitutions")
    if "substitutions" in node:
        # ここに substitutions があれば、ここから下の文言（置き換えの中の文言も含む）はその名前を参照できる。
        # 読み取れない形のときは下で unknown_structure を出すので、参照の警告は重ねて出さない（None）
        substitution_names = frozenset(substitutions) if isinstance(substitutions, dict) else None
    if "stringUnit" in node:
        has_content = True
        findings.extend(check_string_unit(key, path, node["stringUnit"], substitution_names))
    if "variations" in node:
        has_content = True
        findings.extend(check_variations(key, language, path, node["variations"], substitution_names))
    if "substitutions" in node:
        # 1つの文に複数の数量がある場合の形。置き換え部分ごとに variations を確かめる
        if not isinstance(substitutions, dict):
            findings.append(Finding("unknown_structure", key, f"{path}/substitutions: 読み取れない"))
        else:
            for name, substitution in substitutions.items():
                sub_path = f"{path}/substitutions.{name}"
                if not isinstance(substitution, dict) or "variations" not in substitution:
                    findings.append(Finding("unknown_structure", key, f"{sub_path}: variations がない"))
                else:
                    findings.extend(
                        check_variations(key, language, sub_path, substitution["variations"], substitution_names)
                    )
    if not has_content:
        findings.append(Finding("unknown_structure", key, f"{path}: stringUnit も variations もない"))
    return findings


def check_catalog_data(data):
    """読み込んだカタログ全体を確かめる。戻り値は (漏れの一覧, 翻訳対象外として飛ばしたキー, 検査したキーの数)"""
    if not isinstance(data, dict) or not isinstance(data.get("strings"), dict):
        return [Finding("catalog_error", "(catalog)", "strings がない、または読み取れない")], [], 0
    findings = []
    skipped = []
    checked = 0
    for key, entry in data["strings"].items():
        if not isinstance(entry, dict):
            findings.append(Finding("unknown_structure", key, "項目がオブジェクトではない"))
            continue
        # Xcodeで「翻訳しない」にした文言は、どの言語の翻訳も持たないのが正しい形なので検査しない
        if entry.get("shouldTranslate") is False:
            skipped.append(key)
            continue
        checked += 1
        # stale はXcodeがコードから見つけられなくなった文言。翻訳とは別に、消し忘れの可能性として知らせる
        if entry.get("extractionState") == "stale":
            findings.append(Finding("stale_key", key, "extractionState=stale"))
        localizations = entry.get("localizations", {})
        if not isinstance(localizations, dict):
            findings.append(Finding("unknown_structure", key, "localizations が読み取れない"))
            continue
        for language in REQUIRED_LANGUAGES:
            if language not in localizations:
                # 英語は元の言語だが、このアプリのキーは意味の単位なので英語の文言も必ず要る
                findings.append(Finding("missing_language", key, f"{language} がない"))
                continue
            findings.extend(check_node(key, language, language, localizations[language]))
    return findings, skipped, checked


class JSONObject(dict):
    """読み込んだJSONのオブジェクト。同じ名前が複数あった場合、その名前と回数を duplicates に、
    後の値に上書きされて捨てられた値を discarded に（名前, 何個目か, 値）の並びで残す"""

    duplicates = {}
    discarded = ()


def make_json_object(pairs):
    """json.loads の object_pairs_hook。通常の json.loads と同じく、同じ名前は最後の値になる"""
    obj = JSONObject(pairs)
    counts = Counter(name for name, _ in pairs)
    obj.duplicates = {name: count for name, count in counts.items() if count > 1}
    # 上書きされた値は検査の対象外だが、その中の重複も知らせられるように取っておく
    seen = Counter()
    discarded = []
    for name, value in pairs:
        seen[name] += 1
        if seen[name] < counts[name]:
            discarded.append((name, seen[name], value))
    obj.discarded = discarded
    return obj


def find_duplicate_keys(node, location=(), notes=()):
    """JSONを全部たどって、同じオブジェクト内の重複した名前を漏れとして返す。location は親からの名前の並び。
    notes は、上書きされて捨てられた値の中をたどっているときに、その場所を説明に添えるための文"""
    findings = []
    if isinstance(node, dict):
        for name, count in getattr(node, "duplicates", {}).items():
            if location == ("strings",):
                # 文言キーそのものが重複している
                key, where = name, "strings"
            elif location[:1] == ("strings",):
                # 文言キーの中で重複している。どのキーの問題かが分かるように key に文言キーを入れる
                key, where = location[1], "/".join(location[2:]) or "(項目の直下)"
            else:
                key, where = "(catalog)", "/".join(location) or "(最上位)"
            findings.append(Finding("duplicate_key", key, f"{where}: 名前 {name} が {count} 回ある" + "".join(notes)))
        for name, child in node.items():
            findings.extend(find_duplicate_keys(child, location + (name,), notes))
        # 捨てられた値の中も、残った値と同じ場所の表記でたどり、どの値の中かを notes で区別する
        for name, occurrence, child in getattr(node, "discarded", ()):
            note = f"（上書きされた {name} の {occurrence} 個目の中）"
            findings.extend(find_duplicate_keys(child, location + (name,), notes + (note,)))
    elif isinstance(node, list):
        for index, child in enumerate(node):
            findings.extend(find_duplicate_keys(child, location + (f"[{index}]",), notes))
    return findings


# コードの中で、キーを補間で組み立てている文字列の始まり（"purpose.\(rawValue)" の "purpose." など）。
# この接頭辞で始まるキーは、どの値で組み立てられるかを静的には決められないので、使われているものとして扱う
DYNAMIC_KEY_PREFIX = re.compile(r'"((?:[A-Za-z][A-Za-z0-9_]*\.)+)\\\(')


def find_unused_keys(keys, source_texts):
    """keys のうち、source_texts（Swiftのコードの中身）のどこにも現れないものを返す。
    「"キー"」の形でそのまま書かれているか、キーを組み立てる接頭辞（DYNAMIC_KEY_PREFIX）で始まれば使われているとみなす。
    補間の中の文字列（"\\(L10n.string("a.b"))" など）も見つけられるよう、構文は解析せず文字列として探す"""
    text = "\n".join(source_texts)
    prefixes = {match.group(1) for match in DYNAMIC_KEY_PREFIX.finditer(text)}
    return [key for key in keys
            if f'"{key}"' not in text and not any(key.startswith(prefix) for prefix in prefixes)]


def check_unused_keys(path, source_dir):
    """カタログのキーのうち、source_dir の Swift のコードで使われていないものを漏れとして返す。
    カタログ自体を読めないときは check_catalog_file が知らせるので、ここでは何も返さない"""
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
        keys = list(data["strings"])
    except Exception:
        return []
    sources = sorted(Path(source_dir).rglob("*.swift"))
    if not sources:
        # コードが1つも無いと全キーが未使用になり、原因が分からなくなるので、場所の誤りとして知らせる
        return [Finding("catalog_error", "(catalog)", f"--sources に Swift のファイルがない: {source_dir}")]
    texts = [source.read_text(encoding="utf-8") for source in sources]
    return [Finding("unused_key", key, f"{source_dir} のコードに現れない") for key in find_unused_keys(keys, texts)]


def check_catalog_file(path):
    """ファイルを読んで確かめる。読めない・JSONが壊れている場合も例外にせず、漏れの1件として返す"""
    try:
        text = Path(path).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as error:
        return [Finding("catalog_error", "(catalog)", f"読み込めない: {error}")], [], 0
    try:
        data = json.loads(text, object_pairs_hook=make_json_object)
    except json.JSONDecodeError as error:
        return [Finding("catalog_error", "(catalog)", f"JSONが壊れている: {error}")], [], 0
    findings, skipped, checked = check_catalog_data(data)
    return find_duplicate_keys(data) + findings, skipped, checked


def safe_text(text):
    """カタログ由来の文字列（キー・場所・状態・エラー文）を、ログに出しても安全な1行にする。
    改行などの制御文字が残ると、GitHub Actions が次の行の「::error::」「::stop-commands::」などを
    コマンドとして実行してしまう。そこで制御文字・改行の仲間・書式文字を \\n や \\x1b の形の見える表記にする。
    元の \\ も \\\\ にして、置き換えた結果と区別できるようにする。
    旧形式のコマンド「##[」は行の途中でも解釈されるおそれがあるので、これも崩しておく"""
    parts = []
    for char in str(text):
        if char == "\\":
            parts.append("\\\\")
        elif char in "\n\r\t":
            parts.append({"\n": "\\n", "\r": "\\r", "\t": "\\t"}[char])
        # Cc: 制御文字、Cf: 書式文字（文字の向きの制御など）、Zl・Zp: 行・段落の区切り、
        # Cs: 対になっていないサロゲート（JSONの "\ud800" などで入り、そのままでは出力時にエラーになる）
        elif unicodedata.category(char) in ("Cc", "Cf", "Cs", "Zl", "Zp"):
            code = ord(char)
            parts.append(f"\\x{code:02x}" if code <= 0xFF else f"\\u{code:04x}" if code <= 0xFFFF else f"\\U{code:08x}")
        else:
            parts.append(char)
    # Actions の issue/stop-commands 制御文字列は、行頭以外でも出力に
    # 含めないよう区切りを可視エスケープする。通常のコロンは保持する。
    return "".join(parts).replace("##[", "#\\x23[").replace("::", ":\\x3a")


def escape_annotation(text):
    """GitHub Actions の警告コマンドで特別な意味を持つ文字を置き換える。
    改行は safe_text で見える表記になっているので、残る特別な文字は %（%0A などの始まり）だけ"""
    return safe_text(text).replace("%", "%25")


def escape_annotation_property(text):
    """警告コマンドの file= などの値では、さらに : と , も置き換える"""
    return escape_annotation(text).replace(":", "%3A").replace(",", "%2C")


def markdown_code(text):
    """キー名をMarkdownのコード表記にする。バッククォートや改行で表が崩れないようにする"""
    return "`" + safe_text(text).replace("`", "'") + "`"


def render_report(path, findings, skipped, checked):
    """ログ用の一覧（文字列）を作る。種類ごとの件数と、キー名・場所を全部出す"""
    lines = [f"翻訳漏れの確認: {safe_text(path)}（検査 {checked} キー、翻訳対象外 {len(skipped)} キー）"]
    if not findings:
        lines.append("  漏れは見つかりませんでした。")
    for kind, label in KINDS.items():
        items = [f for f in findings if f.kind == kind]
        if not items:
            continue
        lines.append(f"  [{kind}] {label}: {len(items)} 件")
        for finding in items:
            lines.append(f"    - {safe_text(finding.key)}: {safe_text(finding.detail)}")
    if skipped:
        lines.append("  翻訳対象外（shouldTranslate=false）: " + ", ".join(safe_text(key) for key in skipped))
    return "\n".join(lines)


def render_annotations(path, findings):
    """GitHub Actions の注釈を作る。画面に出る件数には上限があるので、種類ごとに1行にまとめる。
    翻訳の欠落（WARNING_ONLY_KINDS）は警告（::warning）、CIを失敗させる種類はエラー（::error）にして、
    どれが失敗の原因かを画面で見分けられるようにする"""
    annotations = []
    for kind, label in KINDS.items():
        keys = sorted({f.key for f in findings if f.kind == kind})
        if not keys:
            continue
        count = sum(1 for f in findings if f.kind == kind)
        if kind == "catalog_error":
            # カタログ全体の問題はキー名では原因が分からないので、説明をそのまま出す
            message = f"{label}: " + "; ".join(f.detail for f in findings if f.kind == kind)
        else:
            message = f"{label}: {count} 件（{len(keys)} キー）: " + ", ".join(keys)
        level, title = ("warning", "翻訳漏れ ") if kind in WARNING_ONLY_KINDS else ("error", "翻訳カタログの異常 ")
        annotations.append(
            f"::{level} file={escape_annotation_property(str(path))},"
            f"title={escape_annotation_property(title + kind)}::{escape_annotation(message)}"
        )
    return annotations


def render_summary(path, findings, skipped, checked):
    """ジョブの概要（GITHUB_STEP_SUMMARY）に書くMarkdownを作る"""
    lines = [f"### 翻訳漏れの確認: {markdown_code(str(path))}", ""]
    lines.append(
        f"検査 {checked} キー、翻訳対象外 {len(skipped)} キー。"
        "翻訳リソースの不足・未翻訳は警告のみですが、カタログの構造異常や入出力エラーなどはCIを失敗させます。"
    )
    lines.append("")
    if not findings:
        lines.append("漏れは見つかりませんでした。")
        return "\n".join(lines) + "\n"
    lines.append("| 種類 | 説明 | 件数 |")
    lines.append("| --- | --- | ---: |")
    for kind, label in KINDS.items():
        count = sum(1 for f in findings if f.kind == kind)
        if count:
            lines.append(f"| {kind} | {label} | {count} |")
    lines.append("")
    for kind, label in KINDS.items():
        items = [f for f in findings if f.kind == kind]
        if not items:
            continue
        lines.append(f"<details><summary>{kind}（{len(items)} 件）</summary>")
        lines.append("")
        for finding in items:
            lines.append(f"- {markdown_code(finding.key)}: {markdown_code(finding.detail)}")
        lines.append("")
        lines.append("</details>")
        lines.append("")
    return "\n".join(lines) + "\n"


def run(paths, out=None, summary_path=None, outcomes=None, source_dir=None):
    """カタログを順に確かめて出力する。戻り値は見つかった漏れの合計件数。
    source_dir を渡すと、そのフォルダの Swift のコードで使われていないキーも確かめる"""
    # 既定値に sys.stdout を直接書くと定義時の値で固定されるので、呼ばれたときに決める
    out = out if out is not None else sys.stdout
    total = 0
    for path in paths:
        outcome_index = len(outcomes) if outcomes is not None else 0
        try:
            findings, skipped, checked = check_catalog_file(path)
            if source_dir is not None:
                findings = findings + check_unused_keys(path, source_dir)
            if outcomes is not None:
                outcomes.append((findings, False))
            print(render_report(path, findings, skipped, checked), file=out)
            for annotation in render_annotations(path, findings):
                print(annotation, file=out)
            if summary_path:
                with open(summary_path, "a", encoding="utf-8") as summary:
                    summary.write(render_summary(path, findings, skipped, checked))
            total += len(findings)
        except Exception as error:  # 検査・出力の失敗はmainで失敗扱いにする
            if outcomes is not None:
                if len(outcomes) == outcome_index:
                    outcomes.append(([], True))
                else:
                    outcomes[outcome_index] = (outcomes[outcome_index][0], True)
            try:
                print(f"::error title=翻訳漏れの確認に失敗::{escape_annotation(f'{path}: {type(error).__name__}: {error}')}", file=out)
            except Exception:
                pass
            total += 1
    return total


def main(argv):
    arguments = argv[1:]
    source_dir = None
    if "--sources" in arguments:
        index = arguments.index("--sources")
        if index + 1 >= len(arguments):
            print("::error title=翻訳漏れの確認に失敗::--sources にフォルダを指定してください", file=sys.stdout)
            return 1
        source_dir = arguments[index + 1]
        del arguments[index:index + 2]
    paths = arguments or [str(DEFAULT_CATALOG)]
    outcomes = []
    run(paths, summary_path=os.environ.get("GITHUB_STEP_SUMMARY"), outcomes=outcomes, source_dir=source_dir)
    blocking_findings = any(
        failed or any(finding.kind not in WARNING_ONLY_KINDS for finding in findings)
        for findings, failed in outcomes
    )
    return 1 if blocking_findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
