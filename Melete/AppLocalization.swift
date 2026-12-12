import Foundation

// アプリの表示言語（英語・日本語）と、翻訳リソース（Localizable.xcstrings）からの文言の取り出し。
// 設計（docs/ja/design/localization-design.md）で決めた方針:
// - 初回（保存済みの選択が無い）は、macOSの言語設定にかかわらず英語
// - 言語の選択はアプリ専用の設定（UserDefaults）に保存し、反映は再起動後（起動時に一度だけ決め、動作中は変えない）
// - UIテスト・単体テストの起動では利用者の設定を読み書きせず、テストが指定した言語（無ければ英語）を使う
// - 開発中（DEBUG）は未翻訳の文言をキーのまま表示し、製品版は英語で表示する
// - macOSが出すメニューなどの言語はmacOSの設定に任せる（AppleLanguagesは書き換えない）

enum AppLanguage: String, CaseIterable, Identifiable, Equatable, Hashable {
    case english = "en"
    case japanese = "ja"

    var id: String { rawValue }

    /// 言語の名前は、どの表示言語でも選べるよう、その言語自身の表記にする
    var nativeName: String {
        switch self {
        case .english: "English"
        case .japanese: "日本語"
        }
    }

    /// 選択を保存するUserDefaultsのキー
    static let defaultsKey = "MeleteAppLanguage"
    /// 保存済みの選択が無い・読めないときの言語（初回・既存利用者のアップデート直後）
    static let fallback: AppLanguage = .english

    /// 保存済みの選択。未保存・知らない値は英語にする（保存値は書き換えない）
    static func stored(in defaults: UserDefaults) -> AppLanguage {
        guard let raw = defaults.string(forKey: defaultsKey), let language = AppLanguage(rawValue: raw) else { return fallback }
        return language
    }
}

/// 起動時に表示言語を一度だけ決める。ProcessInfo・UserDefaultsを引数で受け取り、単体テストで固定できるようにする
enum AppLanguageLaunch {
    /// UIテストが言語を指定する起動引数（例: `--melete-ui-language ja`）。テスト用の起動でだけ読む
    static let uiTestLanguageArgument = "--melete-ui-language"

    struct Resolution: Equatable {
        let language: AppLanguage
        /// 利用者の設定を読み書きしてよいか（UIテスト・単体テストの起動ではfalse）
        let usesUserDefaults: Bool
    }

    /// - Parameters:
    ///   - isDebug: DEBUG構成か。製品版ではテスト用の引数を読まない
    ///   - xctestLoaded: XCTestが読み込まれているか（単体テストのホストとして起動したか）
    ///   - defaults: 通常の起動で読む設定。テスト用の起動では読まない
    static func resolve(arguments: [String], environment: [String: String], isDebug: Bool, xctestLoaded: Bool,
                        defaults: UserDefaults) -> Resolution {
        if isDebug, isTestLaunch(arguments: arguments, environment: environment, xctestLoaded: xctestLoaded) {
            return Resolution(language: requestedTestLanguage(arguments: arguments) ?? AppLanguage.fallback, usesUserDefaults: false)
        }
        return Resolution(language: AppLanguage.stored(in: defaults), usesUserDefaults: true)
    }

    /// UIテスト（隔離ストアの起動引数）または単体テストのホストとしての起動か。
    /// MeleteAppの隔離ストアの判定と同じ印を見るが、こちらは言語の決定にだけ使い、ストアの安全条件は変えない
    static func isTestLaunch(arguments: [String], environment: [String: String], xctestLoaded: Bool) -> Bool {
        let flags = ["--melete-ui-test-root", "--melete-ui-test-store", "--melete-v2-experimental"]
        if arguments.contains(where: flags.contains) { return true }
#if DEBUG && MELETE_SCRATCH_ISOLATION
        if arguments.contains(uiTestLanguageArgument) { return true }
#endif
        if environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil { return true }
        return xctestLoaded
    }

    /// テストが指定した言語。引数が無い・値が欠けている・知らない値ならnil（英語にする）
    static func requestedTestLanguage(arguments: [String]) -> AppLanguage? {
        let indices = arguments.indices.filter { arguments[$0] == uiTestLanguageArgument }
        guard indices.count == 1, let index = indices.first,
              arguments.indices.contains(index + 1),
              !arguments[index + 1].hasPrefix("--melete-") else { return nil }
        return AppLanguage(rawValue: arguments[index + 1])
    }

    /// このプロセスの起動時の決定。最初に使われたときに一度だけ計算し、以後は変えない（切替は再起動後に反映）
    static let current: Resolution = {
        let processInfo = ProcessInfo.processInfo
#if DEBUG
        let isDebug = true
#else
        let isDebug = false
#endif
        return resolve(arguments: processInfo.arguments, environment: processInfo.environment, isDebug: isDebug,
                       xctestLoaded: NSClassFromString("XCTestCase") != nil, defaults: .standard)
    }()
}

/// 翻訳リソースから文言を取り出す。言語ごとの .lproj を直接開き、Bundle.main の言語の自動選択（macOSの言語設定）に頼らない
struct Localizer {
    let language: AppLanguage
    private let primary: Bundle?
    private let english: Bundle?
    /// trueなら未翻訳の文言をキーのまま返す（開発中）
    let showsMissingKeys: Bool

    enum TranslationLookup: Equatable {
        case bundleUnavailable
        case tableUnavailable
        // 文字列テーブルのファイルはあるが、壊れていて読めない
        case tableUnreadable
        case missing
        case present(String)
    }

    // 見つからなかったことを見分けるための値。翻訳文に現れない文字列にする
    private static let missingMarker = "\u{0}melete-missing-translation"
    static let tableName = "Localizable"

    /// - Parameters:
    ///   - bundle: 翻訳リソースを含むバンドル（アプリ本体）
    ///   - showsMissingKeys: trueなら未翻訳の文言をキーのまま返す（開発中）。falseなら英語で返す（製品版）
    init(language: AppLanguage, bundle: Bundle = .main, showsMissingKeys: Bool) {
        self.language = language
        self.primary = Self.languageBundle(language, in: bundle)
        self.english = language == .english ? primary : Self.languageBundle(.english, in: bundle)
        self.showsMissingKeys = showsMissingKeys
    }

    private static func languageBundle(_ language: AppLanguage, in bundle: Bundle) -> Bundle? {
        bundle.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
    }

    /// その言語に翻訳があるか（テスト・欠落の確認用）
    func hasTranslation(_ key: String) -> Bool {
        lookup(key, in: primary) != nil
    }

    /// テスト用。言語のバンドル・文字列テーブルを読めないこと（構成の異常）と、読めたうえでのキーの欠落を区別する。
    /// 欠落には、空の訳とキーと同じ値（ビルドが訳の無い文言に出力する形）も含める
    func translationLookup(_ key: String) -> TranslationLookup {
        guard let primary else { return .bundleUnavailable }
        let tables = ["strings", "stringsdict"].compactMap { primary.path(forResource: Self.tableName, ofType: $0) }
        guard !tables.isEmpty else { return .tableUnavailable }
        // 壊れた表からは Bundle が黙って何も返さないため、そのままでは欠落と区別できない。表として読めるかを先に確かめる
        guard tables.allSatisfy(Self.isReadableTable) else { return .tableUnreadable }
        guard let value = lookup(key, in: primary) else { return .missing }
        return .present(value)
    }

    // 表を読めるかの結果。テストでは同じ表を何度も確かめるので、ファイルの場所ごとに1度だけ読む
    private static var readableTables: [String: Bool] = [:]
    private static let readableTablesLock = NSLock()

    /// .strings・.stringsdict を、プロパティリストの辞書として読めるか。中身が空（空白だけ）の表は、訳が1つも無い正しい表として扱う
    private static func isReadableTable(at path: String) -> Bool {
        readableTablesLock.lock()
        defer { readableTablesLock.unlock() }
        if let cached = readableTables[path] { return cached }
        let readable: Bool
        if let data = FileManager.default.contents(atPath: path) {
            if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                readable = true
            } else {
                readable = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) is [String: Any]
            }
        } else {
            readable = false
        }
        readableTables[path] = readable
        return readable
    }

    /// 文言を返す。選択言語に無ければ、開発中はキー、製品版は英語（英語にも無ければキー）
    func string(_ key: String) -> String {
        if let value = lookup(key, in: primary) { return value }
        if !showsMissingKeys, let value = lookup(key, in: english) { return value }
        return key
    }

    /// 値を差し込む文言。数量の複数形（String Catalogのplural）も、この形式で取り出す
    func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: formattingLocale, arguments: arguments)
    }

    /// 差し込む値の書式に使う言語（数値の小数点などは呼び出し側で文字列にしてから渡し、現行の表示を変えない）
    var formattingLocale: Locale { Locale(identifier: language.rawValue) }

    /// 日付の表示に使うロケール。語（月名など）は表示言語、並びや書式はmacOSの地域設定に合わせる
    func dateLocale(base: Locale = .current) -> Locale {
        var components = Locale.Components(locale: base)
        components.languageComponents = Locale.Language.Components(languageCode: Locale.LanguageCode(language.rawValue))
        return Locale(components: components)
    }

    private func lookup(_ key: String, in bundle: Bundle?) -> String? {
        guard let bundle else { return nil }
        let value = bundle.localizedString(forKey: key, value: Self.missingMarker, table: Self.tableName)
        // 次の2つもビルド後の翻訳リソースでは「値がある」形になるが、実際には訳が無いので欠落と同じに扱う。
        // ・未完了（state が new など）の空の訳は "" として出力される
        // ・英語に書式指定（%@ など）や複数形がある文言は、その言語の訳が無いと「キー = キー」として出力される
        // 正しい訳が空やキーと同じ文字列になることはない（翻訳済みの空・キーと同じ訳はCIの検査で失敗にする）
        return value == Self.missingMarker || value.isEmpty || value == key ? nil : value
    }
}

/// アプリ全体で使う、起動時に決めた言語の Localizer
enum L10n {
    static let current: Localizer = {
#if DEBUG
        Localizer(language: AppLanguageLaunch.current.language, showsMissingKeys: true)
#else
        Localizer(language: AppLanguageLaunch.current.language, showsMissingKeys: false)
#endif
    }()

    static var language: AppLanguage { current.language }

    /// 表示中とは別の言語の文言が要るとき（言語の切替の案内など）。未翻訳の扱いは現在の構成と同じ
    static func localizer(for language: AppLanguage) -> Localizer {
        if language == current.language { return current }
#if DEBUG
        return Localizer(language: language, showsMissingKeys: true)
#else
        return Localizer(language: language, showsMissingKeys: false)
#endif
    }

    static func string(_ key: String) -> String { current.string(key) }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: current.string(key), locale: current.formattingLocale, arguments: arguments)
    }

    /// 日付の表示用ロケール（表示言語＋macOSの地域設定）。表示言語は起動中に変わらないので1度だけ作る
    static let dateLocale: Locale = current.dateLocale()
}
