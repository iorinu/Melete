import SwiftUI

// 設定画面（⌘,）の「Language / 言語」タブ。選んだ言語を保存し、反映は再起動後（アプリに再起動のボタンは置かない）。
// 言語の切替では、記録・目標・通知の予約・AI接続・同意を変えない（このモデルは言語の保存先のキーにしか触れない）

@MainActor final class AppLanguageSettingsModel: ObservableObject {
    /// 起動時に決めた、いま表示中の言語。動作中は変わらない
    let activeLanguage: AppLanguage
    /// 次の起動で使う言語（保存済みの選択）
    @Published private(set) var selectedLanguage: AppLanguage

    // nilなら保存しない（UIテスト・単体テストの起動）
    private let defaults: UserDefaults?

    init(activeLanguage: AppLanguage, defaults: UserDefaults?) {
        self.activeLanguage = activeLanguage
        self.defaults = defaults
        // 保存先があれば保存済みの選択を読む（動作中に別の言語を選んだあと、設定を開き直した場合も含めて表示を合わせる）
        if let defaults {
            selectedLanguage = AppLanguage.stored(in: defaults)
        } else {
            selectedLanguage = activeLanguage
        }
    }

    /// 本番の構成。テスト用の起動では保存先を持たない
    static func makeProduction() -> AppLanguageSettingsModel {
        let launch = AppLanguageLaunch.current
        return AppLanguageSettingsModel(activeLanguage: launch.language, defaults: launch.usesUserDefaults ? .standard : nil)
    }

    var persists: Bool { defaults != nil }

    /// 選んだ言語が、いま表示中の言語と違う（反映には再起動が必要）
    var needsRestart: Bool { selectedLanguage != activeLanguage }

    func select(_ language: AppLanguage) {
        selectedLanguage = language
        defaults?.set(language.rawValue, forKey: AppLanguage.defaultsKey)
    }
}

struct AppLanguageSettingsView: View {
    @ObservedObject var model: AppLanguageSettingsModel

    var body: some View {
        Form {
            Section(L10n.string("settings.language.section")) {
                Picker(L10n.string("settings.language.picker"), selection: Binding(
                    get: { model.selectedLanguage },
                    set: { model.select($0) }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(verbatim: language.nativeName).tag(language)
                    }
                }
                .accessibilityIdentifier("melete-app-language-picker")
            }
            Section {
                if model.needsRestart {
                    // 案内は、いま表示中の言語と切替先の言語の両方で出す（切替先の言語しか読めない利用者にも伝わるように）
                    VStack(alignment: .leading, spacing: 6) {
                        Label(L10n.string("settings.language.restartNotice"), systemImage: "arrow.clockwise.circle")
                        Text(verbatim: L10n.localizer(for: model.selectedLanguage).string("settings.language.restartNotice"))
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("melete-app-language-restart-notice")
                }
                Text(L10n.string("settings.language.description"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.persists {
                    Text(L10n.string("settings.language.notSavedInTests"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
