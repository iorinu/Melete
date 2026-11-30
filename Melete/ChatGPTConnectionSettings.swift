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

    static let selectedModelDefaultsKey = "MeleteChatGPTSelectedModelSlug"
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
    }

    init(disabledReason: String) {
        self.service = nil
        self.disabledReason = disabledReason
        self.defaults = nil
        self.selectedModelSlug = nil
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

    /// 実際のAIで使うサービスとモデル。接続済みでモデルを選んでいるときだけ返す
    var chatConfiguration: (service: ChatGPTSignInService, model: String)? {
        guard let service, isSignedIn, let selectedModelSlug else { return nil }
        return (service, selectedModelSlug)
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
            } catch let error as ChatGPTModelListError {
                self?.modelMessage = error.errorDescription
            } catch let error as ChatGPTSignInError {
                self?.modelMessage = error.errorDescription
            } catch {
                self?.modelMessage = ChatGPTModelListError.transportFailed.errorDescription
            }
            self?.isLoadingModels = false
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

    var body: some View {
        TabView {
            ChatGPTConnectionSettingsView(model: aiConnection)
                .tabItem { Label("AI接続", systemImage: "bubble.left.and.text.bubble.right") }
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
                Text("入力文・種目と項目の定義・今日の日付・タイムゾーン・同じ会話の履歴だけを送ります。過去の記録は送りません。")
                    .fixedSize(horizontal: false, vertical: true)
                Text("AIの提案は、内容を確認して承認するまで保存しません。")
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
        case .signedIn(let expiresAt):
            return "接続済み（期限 \(expiresAt.formatted(.dateTime.month().day().hour().minute()))）"
        case .unavailable(let error):
            return error.errorDescription ?? "保存先を使えません"
        }
    }
}
