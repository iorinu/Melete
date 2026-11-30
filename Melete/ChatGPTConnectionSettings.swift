import SwiftUI

// 設定画面（⌘,）の「AI接続」タブ。ChatGPTへのログイン・取消・ログアウトと、AIへ送る内容の説明だけを置く。
// 画面にはtoken・アカウント識別子を出さず、ChatGPTSignInServiceが返す秘密値を含まない状態だけを表示する。
// AIへの送信（チャット画面の実接続）はまだ配線していない。UIテスト用の隔離ストアで起動したときは
// 認証情報の保存先に触れず、操作を無効にする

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

    // nilなら操作できない（disabledReasonを表示する）
    private let service: ChatGPTSignInService?
    let disabledReason: String?
    private var signInTask: Task<Void, Never>?

    init(service: ChatGPTSignInService) {
        self.service = service
        self.disabledReason = nil
    }

    init(disabledReason: String) {
        self.service = nil
        self.disabledReason = disabledReason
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
            return ChatGPTConnectionSettingsModel(service: try ChatGPTSignInService.makeProduction())
        } catch {
            return ChatGPTConnectionSettingsModel(disabledReason: "認証情報の保存先を準備できませんでした。")
        }
    }

    var isEnabled: Bool { service != nil }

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
                case .signedOutWithoutServerRevocation:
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
        .onAppear { model.refresh() }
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
