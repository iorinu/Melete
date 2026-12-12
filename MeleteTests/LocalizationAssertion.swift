import XCTest
@testable import Melete

/// 翻訳文言を、独立して書いた期待値と比べる。
/// 設計方針（翻訳の欠落はCIで警告のみ）に合わせ、文言に使うキーのどれかがその言語のカタログに無いときだけ、
/// 比較を警告にしてスキップする。呼び出し側のテストはそのまま続くので、保存・削除などの副作用の確認は必ず実行される。
/// 翻訳リソース（言語のバンドル・文字列テーブル）自体を読めないときは、欠落ではなく構成の異常として失敗させる。
///
/// 欠落の見つけ方：開発用の表示（showsMissingKeys）では、欠落した文言はキーのまま出力に差し込まれる。
/// そこで、テストが宣言したキーに加え、出力に現れたカタログのキーのうち欠落しているものも探す。
/// これにより、複数の文言を組み立てた文で依存キーを書き漏らしても、欠落を比較の失敗と取り違えない。
enum LocalizationAssertion {
    enum Verdict: Equatable {
        /// 使うキーがすべてあり、期待値と一致した
        case match
        /// 使うキーがすべてあるのに、期待値と違う（誤訳・差し込みの誤りなど）
        case mismatch
        /// その言語に無いキーがある。比較はスキップ（警告）
        case skippedMissing([String])
        /// 言語のバンドルまたは文字列テーブルが無い・壊れていて読めない
        case resourceUnavailable(key: String, lookup: Localizer.TranslationLookup)
        /// 宣言したキーが欠落しているのに、実際の文言に現れていない。実装がそのキーを使っていない（キーの誤り）
        case missingKeyNotInOutput(String)
    }

    /// ソースの String Catalog にあるすべてのキー。テストのソースの場所（#filePath）からたどって読む。
    /// 読めなければ nil（判定は構成の異常として失敗にする）
    static let catalogKeys: [String]? = {
        let catalog = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Melete/Localizable.xcstrings")
        guard let data = try? Data(contentsOf: catalog),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: Any], !strings.isEmpty else { return nil }
        return Array(strings.keys)
    }()

    /// 欠落の判定だけを行う。すべてのキーがあれば nil（呼び出し側で中身を比べる）
    /// - Parameters:
    ///   - keys: テストが宣言した、文言に使うキー
    ///   - knownKeys: 出力に現れた欠落キーを探すためのキーの一覧（通常は catalogKeys）
    static func missingVerdict(actual: String, keys: [String], localizer: Localizer, knownKeys: [String]) -> Verdict? {
        var declaredMissing: [String] = []
        for key in keys {
            let lookup = localizer.translationLookup(key)
            switch lookup {
            case .bundleUnavailable, .tableUnavailable, .tableUnreadable:
                return .resourceUnavailable(key: key, lookup: lookup)
            case .missing:
                declaredMissing.append(key)
            case .present:
                break
            }
        }
        // 宣言していない差し込み部分（未入力の表示など）の欠落も、出力に現れたキーから見つける
        var foundMissing: [String] = []
        for key in knownKeys where actual.contains(key) && !declaredMissing.contains(key) {
            let lookup = localizer.translationLookup(key)
            switch lookup {
            case .bundleUnavailable, .tableUnavailable, .tableUnreadable:
                return .resourceUnavailable(key: key, lookup: lookup)
            case .missing:
                foundMissing.append(key)
            case .present:
                break
            }
        }
        // 欠落したキーの中で一番外側のものは必ず文言に現れる（内側のキーは外側のキーに置き換わって消えるので、全部は求めない）。
        // 宣言したキーが欠落しているのに1つも現れなければ、そのキーは実際には使われていない
        if localizer.showsMissingKeys, !declaredMissing.isEmpty, !declaredMissing.contains(where: { actual.contains($0) }) {
            return .missingKeyNotInOutput(declaredMissing.joined(separator: ", "))
        }
        let missing = declaredMissing + foundMissing.sorted()
        return missing.isEmpty ? nil : .skippedMissing(missing)
    }

    /// 期待値と完全に一致するかの判定（失敗の報告はしない）。合成データのテストから直接確かめられるよう分けている
    static func verdict(actual: String, expected: String, keys: [String], localizer: Localizer,
                        knownKeys: [String]) -> Verdict {
        if let verdict = missingVerdict(actual: actual, keys: keys, localizer: localizer, knownKeys: knownKeys) { return verdict }
        return actual == expected ? .match : .mismatch
    }

    /// 文言を期待値と比べる。
    /// - Parameters:
    ///   - key: 文言の元になるキー（実装がこのキーを使っていることも確かめる）
    ///   - requiredKeys: 文言の組み立てに使う、ほかのキー（宣言すると、使っていることも確かめる）
    static func equal(_ actual: String, _ expected: String, key: String, language: AppLanguage,
                      localizer: Localizer, alsoUsing requiredKeys: [String] = [],
                      file: StaticString = #filePath, line: UInt = #line) {
        check(actual, keys: [key] + requiredKeys, language: language, localizer: localizer,
              comparison: { XCTAssertEqual($0, expected, "\(language.rawValue): \(key)", file: file, line: line) },
              file: file, line: line)
    }

    /// キーを宣言せずに比べる。使うキーは出力から見つける（欠落のときだけスキップ）。
    /// actual が nil（文言が作られない）のは欠落ではないので失敗にする
    static func equal(_ actual: String?, _ expected: String, localizer: Localizer, _ message: String = "",
                      file: StaticString = #filePath, line: UInt = #line) {
        guard let actual = XCTAssertNotNilValue(actual, message, file: file, line: line) else { return }
        if isComparable(actual, localizer: localizer, file: file, line: line) {
            XCTAssertEqual(actual, expected, "\(localizer.language.rawValue): \(message)", file: file, line: line)
        }
    }

    /// 複数の文言の並び（詳細の行など）を比べる。どれかの訳が欠落していれば全体をスキップする
    static func equal(_ actual: [String], _ expected: [String], localizer: Localizer, _ message: String = "",
                      file: StaticString = #filePath, line: UInt = #line) {
        if isComparable(actual.joined(separator: "\n"), localizer: localizer, file: file, line: line) {
            XCTAssertEqual(actual, expected, "\(localizer.language.rawValue): \(message)", file: file, line: line)
        }
    }

    /// 文言が、その言語の決まった語句（「何も保存していません」など、利用者への安全上の案内）を含むかを確かめる
    static func contains(_ actual: String?, _ fragment: String, localizer: Localizer, _ message: String = "",
                         file: StaticString = #filePath, line: UInt = #line) {
        guard let actual = XCTAssertNotNilValue(actual, message, file: file, line: line) else { return }
        if isComparable(actual, localizer: localizer, file: file, line: line) {
            XCTAssertTrue(actual.contains(fragment), "\(localizer.language.rawValue): expected \(fragment) in \(actual) \(message)", file: file, line: line)
        }
    }

    /// 使った文言の訳がすべてあり、中身を比べてよいか。欠落なら警告して false、翻訳リソースを読めなければ失敗にして false。
    /// 語順の確認など、equal・contains で書けない確認を囲むのに使う（false でもテストの残りは続ける）
    static func isComparable(_ actual: String, keys: [String] = [], localizer: Localizer,
                             file: StaticString = #filePath, line: UInt = #line) -> Bool {
        var comparable = false
        check(actual, keys: keys, language: localizer.language, localizer: localizer,
              comparison: { _ in comparable = true }, file: file, line: line)
        return comparable
    }

    private static func XCTAssertNotNilValue(_ actual: String?, _ message: String, file: StaticString, line: UInt) -> String? {
        if actual == nil { XCTFail("localized text is nil \(message)", file: file, line: line) }
        return actual
    }

    /// 翻訳があるかだけを確かめる。欠落は警告、翻訳リソースを読めないときは失敗
    static func warnIfMissing(key: String, language: AppLanguage, localizer: Localizer,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(localizer.language, language, "Localizer language mismatch for \(key)", file: file, line: line)
        let lookup = localizer.translationLookup(key)
        switch lookup {
        case .present:
            break
        case .missing:
            NSLog("WARNING: missing %@ translation for %@; presence check skipped", language.rawValue, key)
        case .bundleUnavailable, .tableUnavailable, .tableUnreadable:
            XCTFail("\(language.rawValue): localization resource unavailable (\(lookup)) while looking up \(key)", file: file, line: line)
        }
    }

    private static func check(_ actual: String, keys: [String], language: AppLanguage, localizer: Localizer,
                              comparison: (String) -> Void, file: StaticString, line: UInt) {
        // 別の言語の Localizer を渡す書き間違いを防ぐ
        XCTAssertEqual(localizer.language, language, "Localizer language mismatch", file: file, line: line)
        guard let knownKeys = catalogKeys else {
            XCTFail("Melete/Localizable.xcstrings could not be read from the test source location", file: file, line: line)
            return
        }
        switch missingVerdict(actual: actual, keys: keys, localizer: localizer, knownKeys: knownKeys) {
        case nil:
            comparison(actual)
        case .skippedMissing(let missing):
            for missingKey in missing {
                NSLog("WARNING: missing %@ translation for %@; comparison skipped: %@", language.rawValue, missingKey, actual)
            }
        case .resourceUnavailable(let failedKey, let lookup):
            XCTFail("\(language.rawValue): localization resource unavailable (\(lookup)) while looking up \(failedKey)", file: file, line: line)
        case .missingKeyNotInOutput(let missingKeys):
            XCTFail("\(language.rawValue): \(missingKeys) is missing but does not appear in the output; the test's key list does not match the implementation: \(actual)",
                    file: file, line: line)
        case .match, .mismatch:
            // missingVerdict はこの2つを返さない
            XCTFail("unexpected verdict", file: file, line: line)
        }
    }
}
