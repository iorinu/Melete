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

    private func makeSyntheticBundle() throws -> (bundle: Bundle, root: URL) {
        guard let tmp = ProcessInfo.processInfo.environment["TMPDIR"], !tmp.isEmpty else {
            throw XCTSkip("TMPDIR is unavailable")
        }
        let tmpRoot = URL(fileURLWithPath: tmp, isDirectory: true).standardizedFileURL
        let root = tmpRoot
            .appendingPathComponent("MeleteLocalizationFixture-\(UUID().uuidString).bundle", isDirectory: true)
        guard root.deletingLastPathComponent().standardizedFileURL == tmpRoot else {
            throw XCTSkip("TMPDIR is not a direct fixture location")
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

        for (language, contents) in [("en", "\"synthetic.english.only\" = \"English fallback\";"), ("ja", "")] {
            let directory = root.appendingPathComponent("\(language).lproj", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try contents.write(to: directory.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        let bundle = try XCTUnwrap(Bundle(url: root))
        constructionSucceeded = true
        return (bundle, root)
    }
}
