import SwiftUI

// 設定画面（⌘,）の「AI接続」タブ。ChatGPTへのログイン・取消・ログアウト、使うモデルの選択と、
// AIへ送る内容の説明を置く。画面にはtoken・アカウント識別子を出さず、秘密値を含まない状態だけを表示する。
// チャット画面はこのmodelの接続状態と選択中のモデルを見て、実際のAIとデモを切り替える。
// UIテスト用の隔離ストアで起動したときは認証情報の保存先に触れず、操作を無効にする

@MainActor
final class ChatGPTConnectionSettingsModel: ObservableObject {
    enum Activity: Equatable {
        case idle
        case signingIn
        case signingOut
    }

    // nilはまだ読み込んでいない
    @Published private(set) var status: ChatGPTConnectionStatus?
    @Published private(set) var activity: Activity = .idle
    // 直前の操作の結果。値・識別子は含めない固定の文言だけ
    @Published private(set) var message: String?
    // 取得したモデルの選択肢。未取得なら空
    @Published private(set) var modelOptions: [ChatGPTModelOption] = []
    @Published private(set) var isLoadingModels = false
    @Published private(set) var modelMessage: String?
    // 選択中のモデル（slug）。秘密値ではないのでUserDefaultsに保存する。nilなら実際のAIには送らない
    @Published var selectedModelSlug: String? {
        didSet { persistSelectedModel() }
    }

    // AIへ送る内容の今の説明（currentDataSharingConsentVersion版）に同意したか。同意するまでは実際のAIへ送らない。
    // 秘密値ではないのでUserDefaultsに保存する
    @Published private(set) var hasDataSharingConsent: Bool
    // 以前の版の説明にだけ同意している（送る内容が変わったので、もう一度同意が必要）
    @Published private(set) var hasOutdatedDataSharingConsent: Bool
    // 起動時に目標の声かけ（FR-11）を自動で作るか。初期値はオフ。秘密値ではないのでUserDefaultsに保存する
    @Published var autoGoalCoaching: Bool {
        didSet { defaults?.set(autoGoalCoaching, forKey: Self.autoGoalCoachingDefaultsKey) }
    }
    static let autoGoalCoachingDefaultsKey = "MeleteGoalCoachingAutoEnabled"

    static let selectedModelDefaultsKey = "MeleteChatGPTSelectedModelSlug"
    // 同意した説明の版。送る内容を変えたときに版を上げ、同意を取り直す
    static let dataSharingConsentVersionDefaultsKey = "MeleteChatGPTDataSharingConsentVersion"
    // 版を持つ前の同意（版1）。読むのは「以前に同意していたか」の判定だけ
    static let legacyDataSharingConsentDefaultsKey = "MeleteChatGPTDataSharingConsent"
    // 2: 選んだとき・許可したときだけ、直近の運動記録を送るようになった（2026-12-02）
    // 3: AIが求めて利用者が許可したときだけ、目標の一覧を送るようになった（2026-12-04）
    // 4: ホームの「おすすめを作成」で、利用目的・直近の運動記録・目標の一覧を送るようになった（2026-12-04）
    // 5: ホームの「今日の声かけ」で、目標・進み・目標を作った後の関係する記録（体重の目標なら体重）を送るようになった（2026-12-04）
    // 6: おすすめメニュー・今日の声かけで、返答に使う言語（アプリの表示言語）を送るようになった。
    //    チャットでは、入力した言語で返答するよう指示を加えた（送るデータは増えていない）（2026-12-09）
    // 7: メニューバーのパネルからも送れるようになり、パネルと音声入力の説明を足した（2026-12-13）。
    //    送る内容と送信先はチャットと同じだが、説明を確実に読んでもらうため、利用者の判断で同意を取り直す
    static let currentDataSharingConsentVersion = 7
    private let defaults: UserDefaults?

    // nilなら操作できない（disabledReasonを表示する）
    private let service: ChatGPTSignInService?
    let disabledReason: String?
    private var signInTask: Task<Void, Never>?

    /// - Parameter defaults: 選択中のモデルの保存先。テストでは一時的なsuiteを渡す
    init(service: ChatGPTSignInService, defaults: UserDefaults) {
        self.service = service
        self.disabledReason = nil
        self.defaults = defaults
        self.selectedModelSlug = defaults.string(forKey: Self.selectedModelDefaultsKey)
        let version = defaults.integer(forKey: Self.dataSharingConsentVersionDefaultsKey)
        let consented = version >= Self.currentDataSharingConsentVersion
        self.hasDataSharingConsent = consented
        self.hasOutdatedDataSharingConsent = !consented
            && (version > 0 || defaults.bool(forKey: Self.legacyDataSharingConsentDefaultsKey))
        self.autoGoalCoaching = defaults.bool(forKey: Self.autoGoalCoachingDefaultsKey)
    }

    init(disabledReason: String) {
        self.service = nil
        self.disabledReason = disabledReason
        self.defaults = nil
        self.selectedModelSlug = nil
        self.hasDataSharingConsent = false
        self.hasOutdatedDataSharingConsent = false
        self.autoGoalCoaching = false
    }

    /// 本番の構成。UIテスト用の隔離ストアや起動エラーのときは保存先を作らずに無効にする
    static func makeProduction(isolatedStoreActive: Bool, startupFailed: Bool) -> ChatGPTConnectionSettingsModel {
        if isolatedStoreActive {
            return ChatGPTConnectionSettingsModel(disabledReason: L10n.string("ai.disabled.uiTest"))
        }
        if startupFailed {
            return ChatGPTConnectionSettingsModel(disabledReason: L10n.string("ai.disabled.startupFailed"))
        }
        do {
            return ChatGPTConnectionSettingsModel(service: try ChatGPTSignInService.makeProduction(),
                                                  defaults: .standard)
        } catch {
            return ChatGPTConnectionSettingsModel(disabledReason: L10n.string("ai.disabled.credentialStore"))
        }
    }

    var isEnabled: Bool { service != nil }

    var isSignedIn: Bool {
        if case .signedIn = status { return true }
        return false
    }

    /// 実際のAIで使うサービスとモデル。接続済みでモデルを選び、送る内容に同意しているときだけ返す
    var chatConfiguration: (service: ChatGPTSignInService, model: String)? {
        guard let service, isSignedIn, let selectedModelSlug, hasDataSharingConsent else { return nil }
        return (service, selectedModelSlug)
    }

    /// 接続済みでモデルも選んであり、あとは同意だけが足りない状態か。チャット画面で同意を求めるために使う
    var needsDataSharingConsent: Bool {
        service != nil && isSignedIn && selectedModelSlug != nil && !hasDataSharingConsent
    }

    func grantDataSharingConsent() {
        // 保存先が無い（無効な）ときは同意できない
        guard let defaults else { return }
        defaults.set(Self.currentDataSharingConsentVersion, forKey: Self.dataSharingConsentVersionDefaultsKey)
        defaults.removeObject(forKey: Self.legacyDataSharingConsentDefaultsKey)
        hasDataSharingConsent = true
        hasOutdatedDataSharingConsent = false
    }

    func revokeDataSharingConsent() {
        guard let defaults else { return }
        defaults.removeObject(forKey: Self.dataSharingConsentVersionDefaultsKey)
        defaults.removeObject(forKey: Self.legacyDataSharingConsentDefaultsKey)
        hasDataSharingConsent = false
        hasOutdatedDataSharingConsent = false
    }

    /// モデル一覧を取得する。保存済みの選択が一覧に無ければ選択を外す（使えないモデルへ送らない）
    func loadModels() {
        guard let service, isSignedIn, !isLoadingModels, activity == .idle else { return }
        isLoadingModels = true
        modelMessage = nil
        Task { @MainActor [weak self] in
            do {
                let options = try await service.availableModels()
                self?.modelOptions = options
                if let selected = self?.selectedModelSlug, !options.contains(where: { $0.slug == selected }) {
                    self?.selectedModelSlug = nil
                }
            } catch {
                self?.modelMessage = Self.modelListMessage(for: error)
            }
            self?.isLoadingModels = false
        }
    }

    /// モデル一覧の取得に失敗したときの表示。チャットと同じ分類（ChatGPTWorkoutChatProvider.classify）を使い、
    /// 利用者が次にすることを示す。原因の切り分けのため、最後に種類（HTTPのstatus codeなど）を添える。
    /// 応答本文・トークン・ヘッダーは含めない
    static func modelListMessage(for error: Error, localizer: Localizer = L10n.current) -> String {
        let failure: AIWorkoutChatServiceFailure?
        let reason: String?
        switch error {
        case let error as ChatGPTModelListError:
            reason = error.diagnosticCode
            switch error {
            case .unexpectedStatus(let status?):
                failure = ChatGPTWorkoutChatProvider.classify(error: error, credentialError: nil,
                                                               httpDiagnostic: .httpStatus(status))
            case .noSelectableModel:
                return localizer.string("ai.modelList.noSelectableModel")
            case .timedOut, .transportFailed:
                return localizer.format("ai.modelList.networkFailure", error.diagnosticCode)
            default:
                failure = nil
            }
        case let error as ChatGPTSignInError:
            reason = nil
            failure = ChatGPTWorkoutChatProvider.classify(error: error, credentialError: error, httpDiagnostic: nil)
            if failure == nil { return ChatGPTSignInErrorText.message(for: error, localizer: localizer) }
        default:
            reason = nil
            failure = nil
        }
        let key: String
        switch failure {
        case .notSignedIn: key = "ai.modelList.notSignedIn"
        case .signInRequired: key = "ai.modelList.signInRequired"
        case .usageLimitReached: key = "ai.modelList.usageLimit"
        case .temporarilyUnavailable: key = "ai.modelList.temporarilyUnavailable"
        case .notAvailableForAccount: key = "ai.modelList.notAvailableForAccount"
        case .unsupportedRequest, nil: key = "ai.modelList.genericRetry"
        }
        let message = localizer.string(key)
        guard let reason else { return message }
        return localizer.format("ai.modelList.withDiagnostic", message, reason)
    }

    private func persistSelectedModel() {
        guard let defaults else { return }
        if let selectedModelSlug {
            defaults.set(selectedModelSlug, forKey: Self.selectedModelDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.selectedModelDefaultsKey)
        }
    }

    func refresh() {
        guard let service, activity == .idle else { return }
        status = service.connectionStatus()
    }

    func signIn() {
        guard let service, activity == .idle else { return }
        activity = .signingIn
        message = nil
        signInTask = Task { @MainActor [weak self] in
            do {
                try await service.signIn()
                self?.message = nil
            } catch let error as ChatGPTSignInError {
                self?.message = ChatGPTSignInErrorText.message(for: error)
            } catch {
                self?.message = L10n.string("ai.signInError.unexpected")
            }
            self?.activity = .idle
            self?.signInTask = nil
            self?.refresh()
            // ログインできたら、続けてモデル一覧を取得する
            if self?.isSignedIn == true { self?.loadModels() }
        }
    }

    func cancelSignIn() {
        guard activity == .signingIn else { return }
        service?.cancelSignIn()
    }

    func signOut() {
        guard let service, activity == .idle else { return }
        activity = .signingOut
        message = nil
        Task { @MainActor [weak self] in
            do {
                switch try await service.signOut() {
                case .signedOut:
                    self?.message = L10n.string("ai.signOut.done")
                    self?.modelOptions = []
                case .signedOutWithoutServerRevocation:
                    self?.modelOptions = []
                    self?.message = L10n.string("ai.signOut.revocationFailed")
                }
            } catch let error as ChatGPTSignInError {
                self?.message = ChatGPTSignInErrorText.message(for: error)
            } catch {
                self?.message = L10n.string("ai.signInError.unexpected")
            }
            self?.activity = .idle
            self?.refresh()
        }
    }
}

struct MeleteSettingsView: View {
    @ObservedObject var aiConnection: ChatGPTConnectionSettingsModel
    @ObservedObject var workoutReminder: WorkoutReminderModel
    @ObservedObject var userPurpose: UserPurposeModel
    @ObservedObject var appLanguage: AppLanguageSettingsModel

    var body: some View {
        TabView {
            UserPurposeSettingsView(model: userPurpose)
                .tabItem { Label(L10n.string("settings.tab.purpose"), systemImage: "flag") }
            ChatGPTConnectionSettingsView(model: aiConnection)
                .tabItem { Label(L10n.string("settings.tab.ai"), systemImage: "bubble.left.and.text.bubble.right") }
            WorkoutReminderSettingsView(model: workoutReminder)
                .tabItem { Label(L10n.string("settings.tab.notifications"), systemImage: "bell") }
            // 表示言語が読めない利用者にも見つけられるよう、タブ名は英語と日本語を並べる
            AppLanguageSettingsView(model: appLanguage)
                .tabItem { Label(L10n.string("settings.tab.language"), systemImage: "globe") }
        }
        .frame(width: 460)
    }
}

struct ChatGPTConnectionSettingsView: View {
    @ObservedObject var model: ChatGPTConnectionSettingsModel

    var body: some View {
        Form {
            Section(L10n.string("ai.settings.connect.section")) {
                LabeledContent(L10n.string("ai.settings.status")) {
                    Text(statusText)
                        .accessibilityIdentifier("melete-ai-connection-status")
                }
                actions
                if model.isSignedIn && model.activity == .idle {
                    modelPicker
                }
                if let message = model.message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let reason = model.disabledReason {
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Section(L10n.string("ai.settings.sharing.section")) {
                ChatGPTDataSharingDisclosure()
                LabeledContent(L10n.string("ai.settings.consent")) {
                    Text(model.hasDataSharingConsent ? L10n.string("ai.settings.consent.granted") : L10n.string("ai.settings.consent.notGranted"))
                        .accessibilityIdentifier("melete-ai-consent-status")
                }
                if model.hasDataSharingConsent {
                    Button(L10n.string("ai.settings.consent.revoke")) { model.revokeDataSharingConsent() }
                        .disabled(!model.isEnabled)
                        .accessibilityIdentifier("melete-ai-revoke-consent")
                    Text(L10n.string("ai.settings.consent.revokeNote"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(L10n.string("ai.settings.consent.pendingNote"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section(L10n.string("ai.settings.coaching.section")) {
                Toggle(L10n.string("ai.settings.coaching.toggle"), isOn: $model.autoGoalCoaching)
                    .disabled(!model.isEnabled)
                    .accessibilityIdentifier("melete-ai-auto-goal-coaching")
                Text(L10n.string("ai.settings.coaching.description"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.refresh()
            // 接続済みで一覧が未取得なら取得する（送るのはaccess tokenだけ）
            if model.isSignedIn && model.modelOptions.isEmpty { model.loadModels() }
        }
    }

    @ViewBuilder
    private var modelPicker: some View {
        LabeledContent(L10n.string("ai.settings.model")) {
            HStack {
                if model.isLoadingModels {
                    ProgressView().controlSize(.small)
                } else if model.modelOptions.isEmpty {
                    // モデル名（slug）は翻訳しない
                    Text(verbatim: model.selectedModelSlug ?? L10n.string("ai.settings.model.none"))
                        .foregroundStyle(.secondary)
                } else {
                    Picker(L10n.string("ai.settings.model"), selection: $model.selectedModelSlug) {
                        Text(L10n.string("ai.settings.model.none")).tag(String?.none)
                        ForEach(model.modelOptions) { option in
                            Text(verbatim: option.displayName).tag(Optional(option.slug))
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("melete-ai-model-picker")
                }
                Button(L10n.string("ai.settings.model.refresh")) { model.loadModels() }
                    .disabled(model.isLoadingModels)
            }
        }
        if let modelMessage = model.modelMessage {
            Text(modelMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        if model.selectedModelSlug == nil {
            Text(L10n.string("ai.settings.model.hint"))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch model.activity {
        case .signingIn:
            HStack {
                ProgressView().controlSize(.small)
                Text(L10n.string("ai.settings.signingIn"))
                Spacer()
                Button(L10n.string("common.cancel")) { model.cancelSignIn() }
            }
        case .signingOut:
            HStack {
                ProgressView().controlSize(.small)
                Text(L10n.string("ai.settings.signingOut"))
            }
        case .idle:
            // 保存された値が壊れている場合も、削除して復旧できるようにログアウトを出す
            if showsSignOut {
                Button(L10n.string("ai.settings.signOut")) { model.signOut() }
                    .disabled(!model.isEnabled)
            } else {
                Button(L10n.string("ai.settings.signIn")) { model.signIn() }
                    .disabled(!model.isEnabled || isUnavailable)
            }
        }
    }

    private var showsSignOut: Bool {
        switch model.status {
        case .signedIn, .unavailable(.corruptedData):
            return true
        default:
            return false
        }
    }

    private var isUnavailable: Bool {
        if case .unavailable = model.status { return true }
        return false
    }

    private var statusText: String {
        switch model.status {
        case nil:
            return model.isEnabled ? L10n.string("common.checking") : L10n.string("ai.settings.status.disabled")
        case .signedOut:
            return L10n.string("ai.settings.status.signedOut")
        case .signedIn:
            // access tokenは使うときに自動で更新するので、期限の時刻は表示しない（利用者と合意）
            return L10n.string("ai.settings.status.signedIn")
        case .unavailable(let error):
            return ChatGPTSignInErrorText.message(for: .storage(error))
        }
    }
}

/// 設定画面の表示境界で、秘密値を持たない既知の認証エラーだけを分類する。
enum ChatGPTSignInErrorText {
    static func message(for error: ChatGPTSignInError, localizer: Localizer = L10n.current) -> String {
        let key: String
        switch error {
        case .alreadyInProgress: key = "ai.signInError.inProgress"
        case .storage(let nested):
            switch nested {
            case .protectedStorageUnavailable: key = "ai.signInError.storageUnavailable"
            case .accessDenied: key = "ai.signInError.storageDenied"
            case .unavailableInTests: key = "ai.signInError.storageUnavailable"
            case .missingBundleIdentifier, .operationFailed, .invalidValue: key = "ai.signInError.storageFailure"
            case .corruptedData: key = "ai.signInError.storageCorrupted"
            }
        case .browserOpenFailed: key = "ai.signInError.browser"
        case .loginFailed(.cancelled), .cancelled: key = "ai.signInError.cancelled"
        case .loginFailed(.expired): key = "ai.signInError.expired"
        case .loginFailed: key = "ai.signInError.loginFailed"
        case .tokenExchangeFailed(let nested): key = transportKey(nested)
        case .signingKeysUnavailable(let nested): key = jwksKey(nested)
        case .tokenRejected(let nested):
            key = nested == .expired ? "ai.signInError.expired" : "ai.signInError.responseRejected"
        case .accountMismatch: key = "ai.signInError.accountMismatch"
        case .notSignedIn: key = "ai.signInError.notSignedIn"
        case .refreshFailed(let nested): key = transportKey(nested, refresh: true)
        case .refreshRequiresSignIn: key = "ai.signInError.refreshRequiresSignIn"
        case .refreshRejected: key = "ai.signInError.refreshRejected"
        case .unexpectedFailure: key = "ai.signInError.unexpected"
        }
        return localizer.string(key)
    }

    private static func transportKey(_ error: ChatGPTOAuthTokenHTTPTransportError, refresh: Bool = false) -> String {
        switch error {
        case .timedOut, .transportFailed:
            return refresh ? "ai.signInError.refreshTemporary" : "ai.signInError.temporary"
        default: return "ai.signInError.responseRejected"
        }
    }

    private static func jwksKey(_ error: ChatGPTOAuthJWKSHTTPTransportError) -> String {
        switch error {
        case .timedOut, .transportFailed: return "ai.signInError.temporary"
        default: return "ai.signInError.loginFailed"
        }
    }
}

// AIへ送る内容の説明。チャット画面の同意確認と設定画面の両方で同じ文面を使う。
// 文面は実際に送っている内容（AIWorkoutChatのリクエスト）と一致させること。
// 文面を変えるときは、送る内容が変わったか確かめ、変わったならcurrentDataSharingConsentVersionを上げる
struct ChatGPTDataSharingDisclosure: View {
    /// 説明の項目（キーの接頭辞）。並び順のとおりに表示する
    static let itemKeys = ["destination", "purpose", "sent", "recentWorkouts", "menuBar", "dictationMacOS", "dictationMelete",
                           "goals", "menu", "coaching", "responseLanguage", "notSent", "openAIStorage", "recordSaving"]

    /// 表示する見出しと本文。日数を含む項目は、送る範囲の日数を差し込む
    static func items(localizer: Localizer = L10n.current) -> [(title: String, body: String)] {
        itemKeys.map { key in
            (localizer.string("ai.disclosure.\(key).title"),
             localizer.format("ai.disclosure.\(key).body", AIWorkoutProposalLimits.recentWorkoutDays))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Self.items(), id: \.title) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.title).font(.callout.weight(.semibold))
                    Text(verbatim: item.body).font(.callout)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("melete-ai-data-sharing-disclosure")
    }
}
