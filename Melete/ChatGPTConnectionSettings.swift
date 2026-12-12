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
    // 6: メニューバーのパネルからも送れるようになり、パネルと音声入力の説明を足した（2026-12-13）。
    //    送る内容と送信先はチャットと同じだが、説明を確実に読んでもらうため、利用者の判断で同意を取り直す
    static let currentDataSharingConsentVersion = 6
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
            return ChatGPTConnectionSettingsModel(disabledReason: "UIテスト用の起動ではAI接続を使えません。")
        }
        if startupFailed {
            return ChatGPTConnectionSettingsModel(disabledReason: "データを開けなかったため、AI接続を使えません。")
        }
        do {
            return ChatGPTConnectionSettingsModel(service: try ChatGPTSignInService.makeProduction(),
                                                  defaults: .standard)
        } catch {
            return ChatGPTConnectionSettingsModel(disabledReason: "認証情報の保存先を準備できませんでした。")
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
    static func modelListMessage(for error: Error) -> String {
        let failure: AIWorkoutChatServiceFailure?
        let reason: String?
        switch error {
        case let error as ChatGPTModelListError:
            reason = error.diagnosticCode
            switch error {
            case .unexpectedStatus(let status?):
                failure = ChatGPTWorkoutChatProvider.classify(error: error, credentialError: nil,
                                                               httpDiagnostic: .httpStatus(status))
            case .timedOut, .transportFailed:
                return "ChatGPTに接続できませんでした。ネットワークを確認し、時間をおいてから「一覧を更新」を押してください（理由: \(error.diagnosticCode)）。"
            case .noSelectableModel:
                return "このChatGPTアカウントで選べるモデルがありませんでした。"
            default:
                failure = nil
            }
        case let error as ChatGPTSignInError:
            reason = nil
            failure = ChatGPTWorkoutChatProvider.classify(error: error, credentialError: error, httpDiagnostic: nil)
            if failure == nil { return error.errorDescription ?? "モデル一覧を取得できませんでした。" }
        default:
            reason = nil
            failure = nil
        }
        let suffix = reason.map { "（理由: \($0)）" } ?? ""
        switch failure {
        case .notSignedIn:
            return "ChatGPTにログインしていません。「ChatGPTでログイン」からログインしてください。" + suffix
        case .signInRequired:
            return "ChatGPTへの接続が無効になっています。ログアウトしてから、ログインし直してください。" + suffix
        case .usageLimitReached:
            return "ChatGPTの利用上限に達しました。ChatGPTの設定の「使用状況」（chatgpt.com/settings/usage）で確認してください。" + suffix
        case .temporarilyUnavailable:
            return "ChatGPTが一時的に利用できません。時間をおいてから「一覧を更新」を押してください。" + suffix
        case .notAvailableForAccount:
            return "このChatGPTアカウントでは、このアプリからChatGPTプランを利用できません。" + suffix
        case .unsupportedRequest, nil:
            return "モデル一覧を取得できませんでした。時間をおいてから「一覧を更新」を押してください。" + suffix
        }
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
                self?.message = error.errorDescription
            } catch {
                self?.message = ChatGPTSignInError.unexpectedFailure.errorDescription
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
                    self?.message = "ログアウトしました。"
                    self?.modelOptions = []
                case .signedOutWithoutServerRevocation:
                    self?.modelOptions = []
                    self?.message = "このMacの認証情報は削除しましたが、サーバー側の失効に失敗しました。"
                        + "ChatGPTの設定から接続を解除してください。"
                }
            } catch let error as ChatGPTSignInError {
                self?.message = error.errorDescription
            } catch {
                self?.message = ChatGPTSignInError.unexpectedFailure.errorDescription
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

    var body: some View {
        TabView {
            UserPurposeSettingsView(model: userPurpose)
                .tabItem { Label("利用目的", systemImage: "flag") }
            ChatGPTConnectionSettingsView(model: aiConnection)
                .tabItem { Label("AI接続", systemImage: "bubble.left.and.text.bubble.right") }
            WorkoutReminderSettingsView(model: workoutReminder)
                .tabItem { Label("通知", systemImage: "bell") }
        }
        .frame(width: 460)
    }
}

struct ChatGPTConnectionSettingsView: View {
    @ObservedObject var model: ChatGPTConnectionSettingsModel

    var body: some View {
        Form {
            Section("ChatGPTに接続") {
                LabeledContent("状態") {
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
            Section("AIに送る内容") {
                ChatGPTDataSharingDisclosure()
                LabeledContent("同意") {
                    Text(model.hasDataSharingConsent ? "同意済み" : "未同意")
                        .accessibilityIdentifier("melete-ai-consent-status")
                }
                if model.hasDataSharingConsent {
                    Button("同意を取り消す") { model.revokeDataSharingConsent() }
                        .disabled(!model.isEnabled)
                        .accessibilityIdentifier("melete-ai-revoke-consent")
                    Text("取り消すと、次に「チャットで記録」を開いたときにもう一度確認します。進行中の会話は破棄します。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("同意するまでAIへは送信しません。同意は「チャットで記録」の画面で行います。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("目標の声かけ") {
                Toggle("起動時に目標の声かけを作る", isOn: $model.autoGoalCoaching)
                    .disabled(!model.isEnabled)
                    .accessibilityIdentifier("melete-ai-auto-goal-coaching")
                Text("オンにすると、起動して最初にホームを開いたときに、目標と関係する記録をAIに送って「今日の声かけ」を作ります。目標が無いときは送りません。同じ日で目標や記録が変わっていなければ、その日に作った声かけを使い回します。オフでも、ホームのボタンから作れます。")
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
        LabeledContent("モデル") {
            HStack {
                if model.isLoadingModels {
                    ProgressView().controlSize(.small)
                } else if model.modelOptions.isEmpty {
                    Text(model.selectedModelSlug ?? "未選択")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("モデル", selection: $model.selectedModelSlug) {
                        Text("未選択").tag(String?.none)
                        ForEach(model.modelOptions) { option in
                            Text(option.displayName).tag(Optional(option.slug))
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("melete-ai-model-picker")
                }
                Button("一覧を更新") { model.loadModels() }
                    .disabled(model.isLoadingModels)
            }
        }
        if let modelMessage = model.modelMessage {
            Text(modelMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        if model.selectedModelSlug == nil {
            Text("モデルを選ぶと、「チャットで記録」で実際のAIを使えます。")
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
                Text("ブラウザでログインを完了してください。")
                Spacer()
                Button("取消") { model.cancelSignIn() }
            }
        case .signingOut:
            HStack {
                ProgressView().controlSize(.small)
                Text("ログアウトしています…")
            }
        case .idle:
            // 保存された値が壊れている場合も、削除して復旧できるようにログアウトを出す
            if showsSignOut {
                Button("ログアウト") { model.signOut() }
                    .disabled(!model.isEnabled)
            } else {
                Button("ChatGPTでログイン") { model.signIn() }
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
            return model.isEnabled ? "確認中…" : "無効"
        case .signedOut:
            return "未接続"
        case .signedIn:
            // access tokenは使うときに自動で更新するので、期限の時刻は表示しない（利用者と合意）
            return "接続済み"
        case .unavailable(let error):
            return error.errorDescription ?? "保存先を使えません"
        }
    }
}

// AIへ送る内容の説明。チャット画面の同意確認と設定画面の両方で同じ文面を使う。
// 文面は実際に送っている内容（AIWorkoutChatのリクエスト）と一致させること
struct ChatGPTDataSharingDisclosure: View {
    private let items: [(title: String, body: String)] = [
        ("送信先", "OpenAI（api.openai.com）。ログインしたChatGPTアカウントのプランの利用枠を使います。"),
        ("目的", "入力した文章から、運動記録の候補や、直近の記録の修正・削除の提案、体重の記録・修正・削除の提案、目標の作成・修正・削除の提案、おすすめメニュー、目標の声かけと見通し（推定）を作るためです。"),
        ("送るもの", "送信のたびに、入力した文章、アーカイブしていない種目とその記録項目の定義（名前・単位・ID・小数を使うか・必須か）、今日の日付、タイムゾーン、同じ会話のそれまでのやりとりを送ります。"),
        ("直近の記録", "チャットの入力欄で「直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の記録を送る」をオンにして送ったとき、またはAIが求めて「記録を送る」を選んだときだけ、今日を含む直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の運動記録（日付・種目名・セットごとの値と単位・記録のID）を送ります。"),
        ("メニューバー", "メニューバーのパネルから送るときも、送るものと送信先はチャット画面と同じです。パネルとチャット画面は同じ会話を使います。チャット画面で「直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の記録を送る」をオンにしているときは、パネルにもそのことを表示し、パネルからの次の送信にも記録を付けます。送信に成功するとオフに戻ります。"),
        ("音声入力（macOS）", "音声を文字にする処理は、macOSの音声入力の設定と仕様に従います。macOSが音声をどこで処理するか（Mac内だけで処理するかを含む）は、Meleteでは確かめていません。"),
        ("音声入力（Melete）", "Meleteのアプリ自身は音声を受け取らず、音声を保存したり、AIへ送ったりしません。文字にした文章は入力欄に入るだけで、送信を押したときに、入力した文章としてAIへ送ります。"),
        ("目標", "AIが目標の修正・削除のために求めて「目標を送る」を選んだときだけ、目標の一覧（種類・種目名・項目・目標の値と単位・期限・週の日数・月数・作成日・ID）を送ります。達成の状況は送りません。"),
        ("おすすめメニュー", "ホームの「おすすめを作成」を押したときに、利用目的、入力した条件、種目の一覧、今日を含む直近\(AIWorkoutProposalLimits.recentWorkoutDays)日の運動記録、目標の一覧（達成の状況は除く）、今日の日付、タイムゾーンを送ります。"),
        ("目標の声かけ", "ホームの「今日の声かけ」を作るとき（設定でオンにした起動時、またはボタンを押したとき）に、利用目的、目標の一覧、アプリが計算した進み（状態・最高値・今週の日数など）、目標を作った後の関係する記録（種目の目標ならその項目の日ごとの最高値、頻度・継続の目標なら運動した日、体重の目標なら体重の記録）を送ります。目標が無いときは送りません。"),
        ("送らないもの", "上の場合以外は、記録・目標を送りません。おすすめメニューと声かけ以外では直近\(AIWorkoutProposalLimits.recentWorkoutDays)日より前の記録は送りません。体重の記録は、体重の目標の声かけ以外では送りません（入力した文章に書いた値は、文章として送ります）。"),
        ("OpenAIでの保存", "応答を保存しないよう指定して送ります（store: false）。OpenAIでの扱いはOpenAIのポリシーに従います。"),
        ("記録の保存", "AIはデータの書き込み、コマンドの実行、ファイルへのアクセスができません。記録の作成・修正・削除の提案は、確認画面で承認したときだけ保存します。"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items, id: \.title) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.callout.weight(.semibold))
                    Text(item.body).font(.callout)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("melete-ai-data-sharing-disclosure")
    }
}
