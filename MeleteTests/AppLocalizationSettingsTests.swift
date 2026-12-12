import XCTest
@testable import Melete

final class AppLanguageResolutionTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "MeleteAppLanguageTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testFirstLaunchAndUnknownStoredValueFallBackToEnglishWithoutRewriting() {
        XCTAssertEqual(AppLanguage.stored(in: defaults), .english)

        defaults.set("xx-unknown", forKey: AppLanguage.defaultsKey)
        XCTAssertEqual(AppLanguage.stored(in: defaults), .english)
        XCTAssertEqual(defaults.string(forKey: AppLanguage.defaultsKey), "xx-unknown")
    }

    func testRequestedTestLanguageRequiresOneValidValue() {
        XCTAssertEqual(AppLanguageLaunch.requestedTestLanguage(arguments: ["app", "--melete-ui-language", "ja"]), .japanese)
        XCTAssertEqual(AppLanguageLaunch.requestedTestLanguage(arguments: ["app", "--melete-ui-language", "en"]), .english)
        for arguments in [
            ["app", "--melete-ui-language"],
            ["app", "--melete-ui-language", "fr"],
            ["app", "--melete-ui-language", "ja", "--melete-ui-language", "en"],
            ["app", "--melete-ui-language", "--melete-ui-test-store", "/synthetic/store"]
        ] {
            XCTAssertNil(AppLanguageLaunch.requestedTestLanguage(arguments: arguments))
        }
    }

    func testIsolatedTestLaunchIgnoresStoredLanguageAndSettingsDoNotPersist() async {
        let sentinel = "preserve-this-value"
        defaults.set(sentinel, forKey: AppLanguage.defaultsKey)
        let resolution = AppLanguageLaunch.resolve(
            arguments: ["app", "--melete-ui-test-store", "/isolated/store", "--melete-ui-language", "en"],
            environment: [:], isDebug: true, xctestLoaded: false, defaults: defaults
        )
        XCTAssertEqual(resolution, .init(language: .english, usesUserDefaults: false))

        await MainActor.run {
            // defaults=nil の単体テスト用モデルは、選択をUserDefaultsへ保存しない。
            let model = AppLanguageSettingsModel(activeLanguage: resolution.language, defaults: nil)
            model.select(.japanese)
            XCTAssertEqual(model.selectedLanguage, .japanese)
            XCTAssertEqual(model.activeLanguage, .english)
            XCTAssertTrue(model.needsRestart)
            XCTAssertFalse(model.persists)
        }
        XCTAssertEqual(defaults.string(forKey: AppLanguage.defaultsKey), sentinel)
    }

    func testProductionSelectionIsForNextLaunchOnly() async {
        await MainActor.run {
            defaults.set("en", forKey: AppLanguage.defaultsKey)
            let model = AppLanguageSettingsModel(activeLanguage: .english, defaults: defaults)
            model.select(.japanese)

            XCTAssertEqual(model.activeLanguage, .english)
            XCTAssertEqual(model.selectedLanguage, .japanese)
            XCTAssertTrue(model.needsRestart)
            XCTAssertEqual(AppLanguage.stored(in: defaults), .japanese)
        }
    }

    func testProductionSelectionResolvesOnNextDebugAndReleaseLaunch() async {
        await MainActor.run {
            defaults.set(AppLanguage.english.rawValue, forKey: AppLanguage.defaultsKey)
            let model = AppLanguageSettingsModel(activeLanguage: .english, defaults: defaults)
            model.select(.japanese)

            for isDebug in [true, false] {
                let nextLaunch = AppLanguageLaunch.resolve(
                    arguments: ["app"], environment: [:], isDebug: isDebug,
                    xctestLoaded: false, defaults: defaults
                )
                XCTAssertEqual(nextLaunch, .init(language: .japanese, usesUserDefaults: true))
            }
        }
    }
}

final class LocalizerFallbackTests: XCTestCase {
    // 合成した翻訳リソースだけを使う。実カタログの訳の有無に左右されずに、判定の各分岐を確かめる
    func testTranslationLookupDistinguishesResourceFailuresFromMissingKeysInEachLanguage() throws {
        // 書式指定・複数形のある文言の訳が無いと、ビルドはその言語の表に「キー = キー」を出力する。その形を両言語で再現する
        let fixture = try makeSyntheticBundle(contentsByLanguage: [
            "en": "\"synthetic.present\" = \"Present\"; \"synthetic.english.only\" = \"English only %@\"; \"synthetic.keyEcho.en\" = \"synthetic.keyEcho.en\";",
            "ja": "\"synthetic.present\" = \"表示\"; \"synthetic.empty\" = \"\"; \"synthetic.english.only\" = \"synthetic.english.only\";"
        ])
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let english = Localizer(language: .english, bundle: fixture.bundle, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, bundle: fixture.bundle, showsMissingKeys: true)

        XCTAssertEqual(english.translationLookup("synthetic.present"), .present("Present"))
        XCTAssertEqual(english.translationLookup("synthetic.english.only"), .present("English only %@"))
        XCTAssertEqual(english.translationLookup("synthetic.absent"), .missing)
        XCTAssertEqual(english.translationLookup("synthetic.keyEcho.en"), .missing, "英語でもキーと同じ値は欠落")
        XCTAssertEqual(japanese.translationLookup("synthetic.present"), .present("表示"))
        XCTAssertEqual(japanese.translationLookup("synthetic.english.only"), .missing, "日本語の表のキーと同じ値は欠落")
        XCTAssertFalse(japanese.hasTranslation("synthetic.english.only"))
        // 製品版は英語に、開発中はキーのまま表示する（キーと同じ値を訳として採用しない）
        XCTAssertEqual(japanese.format("synthetic.english.only", "X"), "synthetic.english.only")
        XCTAssertEqual(Localizer(language: .japanese, bundle: fixture.bundle, showsMissingKeys: false).format("synthetic.english.only", "X"),
                       "English only X")
        // 未完了の空の訳（String Catalogは "" として出力する）は欠落として扱い、空の文言を表示しない
        XCTAssertEqual(japanese.translationLookup("synthetic.empty"), .missing)
        XCTAssertFalse(japanese.hasTranslation("synthetic.empty"))
        XCTAssertEqual(japanese.string("synthetic.empty"), "synthetic.empty")
        let releaseJapanese = Localizer(language: .japanese, bundle: fixture.bundle, showsMissingKeys: false)
        XCTAssertEqual(releaseJapanese.string("synthetic.empty"), "synthetic.empty")

        // 言語のバンドル自体が無い
        let englishOnly = try makeSyntheticBundle(contentsByLanguage: ["en": "\"synthetic.present\" = \"Present\";"])
        defer { try? FileManager.default.removeItem(at: englishOnly.root) }
        XCTAssertEqual(Localizer(language: .japanese, bundle: englishOnly.bundle, showsMissingKeys: true).translationLookup("synthetic.present"),
                       .bundleUnavailable)

        // 言語のバンドルはあるが、文字列テーブルが無い
        let noTable = try makeSyntheticBundle(contentsByLanguage: ["en": "\"synthetic.present\" = \"Present\";", "ja": nil])
        defer { try? FileManager.default.removeItem(at: noTable.root) }
        XCTAssertEqual(Localizer(language: .japanese, bundle: noTable.bundle, showsMissingKeys: true).translationLookup("synthetic.present"),
                       .tableUnavailable)
    }

    // 文字列テーブルのファイルはあるが壊れているときは、Bundle が何も返さないので欠落と見分けがつかない。
    // 欠落（警告してスキップ）ではなく、読めない（失敗）にすること
    func testMalformedExistingTableIsUnreadableRatherThanMissing() throws {
        let fixture = try makeSyntheticBundle(contentsByLanguage: [
            "en": "\"synthetic.message\" = \"Delete %@?\";",
            "ja": "\"synthetic.message\" = \"%@を削除しますか？\"; \"synthetic.broken\" = ;"
        ])
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let japanese = Localizer(language: .japanese, bundle: fixture.bundle, showsMissingKeys: true)
        XCTAssertEqual(japanese.translationLookup("synthetic.message"), .tableUnreadable)
        XCTAssertEqual(japanese.translationLookup("synthetic.absent"), .tableUnreadable)
        // テストの判定も、欠落のスキップではなく翻訳リソースを読めない失敗になる
        XCTAssertEqual(LocalizationAssertion.verdict(actual: "synthetic.message", expected: "Xを削除しますか？", keys: ["synthetic.message"],
                                                     localizer: japanese, knownKeys: ["synthetic.message"]),
                       .resourceUnavailable(key: "synthetic.message", lookup: .tableUnreadable))
        XCTExpectFailure("壊れた文字列テーブルは、欠落の警告ではなく失敗として報告する") {
            LocalizationAssertion.warnIfMissing(key: "synthetic.message", language: .japanese, localizer: japanese)
        }

        // 中身が空の表は、訳が1つも無い正しい表なので、読めない扱いにせず欠落にする（欠落は警告のみの方針を保つ）
        let empty = try makeSyntheticBundle(contentsByLanguage: ["en": "\"synthetic.message\" = \"Delete %@?\";", "ja": " \n"])
        defer { try? FileManager.default.removeItem(at: empty.root) }
        XCTAssertEqual(Localizer(language: .japanese, bundle: empty.bundle, showsMissingKeys: true).translationLookup("synthetic.message"), .missing)
    }

    func testAssertionVerdictComparesPresentTranslationsStrictlyAndSkipsOnlyMissingOnes() throws {
        let fixture = try makeSyntheticBundle(contentsByLanguage: [
            "en": "\"synthetic.message\" = \"Delete %@?\"; \"synthetic.value\" = \"Not entered\";",
            "ja": "\"synthetic.message\" = \"%@を削除しますか？\"; \"synthetic.wrong\" = \"誤った訳\";"
        ])
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let english = Localizer(language: .english, bundle: fixture.bundle, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, bundle: fixture.bundle, showsMissingKeys: true)
        let known = ["synthetic.message", "synthetic.value", "synthetic.wrong", "synthetic.absent.outer", "synthetic.absent.inner"]
        let keys = ["synthetic.message", "synthetic.value"]
        func verdict(_ actual: String, _ expected: String, _ keys: [String], _ localizer: Localizer, known: [String] = known) -> LocalizationAssertion.Verdict {
            LocalizationAssertion.verdict(actual: actual, expected: expected, keys: keys, localizer: localizer, knownKeys: known)
        }

        // すべてのキーがある：期待値と厳密に比べる（誤訳は失敗）
        let englishMessage = english.format("synthetic.message", english.string("synthetic.value"))
        XCTAssertEqual(verdict(englishMessage, "Delete Not entered?", keys, english), .match)
        XCTAssertEqual(verdict(englishMessage, "Delete unentered?", keys, english), .mismatch)
        XCTAssertEqual(verdict(englishMessage, "Delete unentered?", [], english), .mismatch)
        XCTAssertEqual(verdict(japanese.string("synthetic.wrong"), "正しい訳", ["synthetic.wrong"], japanese), .mismatch)

        // 差し込む側のキーだけが欠落：比較はスキップ（警告）
        let japaneseMessage = japanese.format("synthetic.message", japanese.string("synthetic.value"))
        XCTAssertEqual(japaneseMessage, "synthetic.valueを削除しますか？")
        XCTAssertEqual(verdict(japaneseMessage, "未入力を削除しますか？", keys, japanese), .skippedMissing(["synthetic.value"]))
        // 依存キーを宣言しなくても、出力に現れた欠落キーから見つけてスキップする
        XCTAssertEqual(verdict(japaneseMessage, "未入力を削除しますか？", ["synthetic.message"], japanese), .skippedMissing(["synthetic.value"]))
        XCTAssertEqual(verdict(japaneseMessage, "未入力を削除しますか？", [], japanese), .skippedMissing(["synthetic.value"]))
        // キーの一覧に無い（出力から見つけられない）欠落は、比較の失敗になる
        XCTAssertEqual(verdict(japaneseMessage, "未入力を削除しますか？", ["synthetic.message"], japanese, known: []), .mismatch)
        // 外側と内側の両方が欠落：外側のキーだけが文言に現れる
        let bothMissing = japanese.format("synthetic.absent.outer", japanese.string("synthetic.absent.inner"))
        XCTAssertEqual(verdict(bothMissing, "期待値", ["synthetic.absent.outer", "synthetic.absent.inner"], japanese),
                       .skippedMissing(["synthetic.absent.outer", "synthetic.absent.inner"]))
        // 実装が使っていないキー（書き間違い）を宣言すると、欠落していても失敗にする
        XCTAssertEqual(verdict(japaneseMessage, "未入力を削除しますか？", ["synthetic.message", "synthetic.typo"], japanese),
                       .missingKeyNotInOutput("synthetic.typo"))

        // 翻訳リソースを読めない：欠落ではなく失敗
        let englishOnly = try makeSyntheticBundle(contentsByLanguage: ["en": "\"synthetic.message\" = \"Delete %@?\";"])
        defer { try? FileManager.default.removeItem(at: englishOnly.root) }
        let noJapanese = Localizer(language: .japanese, bundle: englishOnly.bundle, showsMissingKeys: true)
        XCTAssertEqual(verdict("synthetic.message", "期待値", ["synthetic.message"], noJapanese),
                       .resourceUnavailable(key: "synthetic.message", lookup: .bundleUnavailable))
        XCTAssertEqual(verdict("synthetic.message", "期待値", [], noJapanese),
                       .resourceUnavailable(key: "synthetic.message", lookup: .bundleUnavailable))
    }

    func testAssertionReportsFailuresForWrongTranslationsAndResourceErrorsButContinuesAfterMissing() throws {
        let fixture = try makeSyntheticBundle(contentsByLanguage: [
            "en": "\"synthetic.present\" = \"Present\";", "ja": "\"synthetic.present\" = \"誤訳\";"
        ])
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let japanese = Localizer(language: .japanese, bundle: fixture.bundle, showsMissingKeys: true)

        // 訳がある誤訳は失敗として報告される（XCTExpectFailure は、失敗が起きなければこのテスト自体を失敗にする）
        XCTExpectFailure("存在する誤訳は失敗にする") {
            LocalizationAssertion.equal(japanese.string("synthetic.present"), "表示", key: "synthetic.present", language: .japanese, localizer: japanese)
        }
        XCTExpectFailure("キーを宣言しない比較でも、存在する誤訳は失敗にする") {
            LocalizationAssertion.equal(japanese.string("synthetic.present"), "表示", localizer: japanese)
        }
        XCTExpectFailure("訳がある文言に安全上の語句が無ければ失敗にする") {
            LocalizationAssertion.contains(japanese.string("synthetic.present"), "保存していません", localizer: japanese)
        }
        let englishOnly = try makeSyntheticBundle(contentsByLanguage: ["en": "\"synthetic.present\" = \"Present\";"])
        defer { try? FileManager.default.removeItem(at: englishOnly.root) }
        let noJapanese = Localizer(language: .japanese, bundle: englishOnly.bundle, showsMissingKeys: true)
        XCTExpectFailure("翻訳リソースを読めないときは失敗にする") {
            LocalizationAssertion.equal(noJapanese.string("synthetic.present"), "表示", key: "synthetic.present", language: .japanese, localizer: noJapanese)
        }
        XCTExpectFailure("翻訳リソースを読めないときは、存在確認も失敗にする") {
            LocalizationAssertion.warnIfMissing(key: "synthetic.present", language: .japanese, localizer: noJapanese)
        }

        // 欠落は失敗にせず、続く処理（副作用の確認など）はそのまま実行される
        var continued = false
        LocalizationAssertion.equal(japanese.string("synthetic.missing"), "期待値", key: "synthetic.missing", language: .japanese, localizer: japanese)
        LocalizationAssertion.warnIfMissing(key: "synthetic.missing", language: .japanese, localizer: japanese)
        continued = true
        XCTAssertTrue(continued, "欠落による比較のスキップ後も、テストの残りは実行される")
    }

    func testAssertionReadsKeysFromTheSourceCatalog() throws {
        let keys = try XCTUnwrap(LocalizationAssertion.catalogKeys, "Melete/Localizable.xcstrings must be readable")
        XCTAssertTrue(keys.contains("common.save"))
        XCTAssertTrue(keys.contains("history.value.unentered"))
    }

    func testSyntheticMissingTranslationsFollowDebugAndReleaseFallbackRules() throws {
        let fixture = try makeSyntheticBundle()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundle = fixture.bundle
        let key = "synthetic.missing.in.both"
        let japaneseOnlyMissing = "synthetic.english.only"

        let debugJapanese = Localizer(language: .japanese, bundle: bundle, showsMissingKeys: true)
        XCTAssertFalse(debugJapanese.hasTranslation(japaneseOnlyMissing))
        XCTAssertEqual(debugJapanese.string(japaneseOnlyMissing), japaneseOnlyMissing)
        XCTAssertEqual(debugJapanese.string(key), key)

        let releaseJapanese = Localizer(language: .japanese, bundle: bundle, showsMissingKeys: false)
        XCTAssertEqual(releaseJapanese.string(japaneseOnlyMissing), "English fallback")
        XCTAssertEqual(releaseJapanese.string(key), key)

        let debugEnglish = Localizer(language: .english, bundle: bundle, showsMissingKeys: true)
        XCTAssertEqual(debugEnglish.string(key), key)
        let releaseEnglish = Localizer(language: .english, bundle: bundle, showsMissingKeys: false)
        XCTAssertEqual(releaseEnglish.string(key), key)
    }

    /// contentsByLanguage の値が nil の言語は、.lproj だけを作り文字列テーブルを置かない
    private func makeSyntheticBundle(contentsByLanguage: [String: String?] = [
        "en": "\"synthetic.english.only\" = \"English fallback\";", "ja": ""
    ]) throws -> (bundle: Bundle, root: URL) {
        // fixtureを作れないときはskipせず失敗にする（翻訳の判定のテストが黙って実行されなくなるのを防ぐ）
        let tmp = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 }, "TMPDIR is unavailable")
        let tmpRoot = URL(fileURLWithPath: tmp, isDirectory: true).standardizedFileURL
        let root = tmpRoot
            .appendingPathComponent("MeleteLocalizationFixture-\(UUID().uuidString).bundle", isDirectory: true)
        guard root.deletingLastPathComponent().standardizedFileURL == tmpRoot else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var constructionSucceeded = false
        defer {
            if !constructionSucceeded { try? FileManager.default.removeItem(at: root) }
        }
        let plist: [String: Any] = ["CFBundleIdentifier": "jp.iorinu.Melete.LocalizationFixture.\(UUID().uuidString)", "CFBundlePackageType": "BNDL"]
        let info = root.appendingPathComponent("Info.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: info)

        for (language, contents) in contentsByLanguage {
            let directory = root.appendingPathComponent("\(language).lproj", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let contents else { continue }
            try contents.write(to: directory.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        let bundle = try XCTUnwrap(Bundle(url: root))
        constructionSucceeded = true
        return (bundle, root)
    }
}
