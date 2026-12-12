import AppKit
import Foundation

// Sign in with ChatGPTの初回登録を1本の流れとして実行するサービス。
// flow開始 → ブラウザで認可URLを開く → callback検証 → 同じ試行のtoken exchange → 固定jwks_uriのJWKS取得
// → ID token・scopeの検証 → 保存、の順に進み、どこで失敗しても保存しない（fail closed）。
// - 保存するのはparserが検証に合格させたcandidateだけ。未検証の値を認証済みとして扱わない
// - すでに別のアカウント（sub）のsessionが保存されていれば、置き換えずに拒否する
// - flowは成功・失敗・取消のどれでも最後にcancel()し、listenerを止める
// - 呼び出し側（UI）へはtokenを渡さず、秘密値を含まない状態だけを返す
// ログアウトは公式手順どおりrefresh tokenの失効（revoke）を先に試し、成否にかかわらずこのMacの認証情報を削除する。
// 失効に失敗した場合はその旨を結果で返し、利用者がChatGPTの設定から接続を解除できるようにする。
// access tokenは期限が近いときだけrefresh grantで更新し、置き換え後のrefresh tokenと一緒に保存する。
// 同時に呼ばれても更新は1回にまとめ、更新中にログアウト・別アカウントへの切り替えがあれば結果を保存しない。
// AIへの送信はここでは扱わない

// UIへ出してよい接続状態。tokenや識別子は含めない
enum ChatGPTConnectionStatus: Equatable {
    // 保存されたsessionが無い
    case signedOut
    // 検証済みsessionが保存されている。access tokenの期限だけを持つ
    case signedIn(accessTokenExpiresAt: Date)
    // 保存先を使えない、または保存された値を読めない
    case unavailable(ChatGPTCredentialStoreError)
}

// AIへの送信に使うaccess token。秘密値なので表示では伏せ字にする
struct ChatGPTAccessCredential {
    let accessToken: String
    let expiresAt: Date
}

extension ChatGPTAccessCredential: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "ChatGPTAccessCredential(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

// ログアウトの結果。どちらの場合もこのMacの認証情報は削除済み
enum ChatGPTSignOutResult: Equatable {
    // サーバー側の失効も成功した（または保存されたsessionが無かった）
    case signedOut
    // サーバー側の失効に失敗した、または保存された値を読めず失効を試せなかった
    case signedOutWithoutServerRevocation
}

// エラーには秘密値を含めない。関連値は値を持たない既存のエラー型だけに限る
enum ChatGPTSignInError: LocalizedError, Equatable {
    // 別のsign-in・sign-outが進行中
    case alreadyInProgress
    // 認証情報の保存先の操作に失敗した
    case storage(ChatGPTCredentialStoreError)
    // ブラウザで認可URLを開けなかった
    case browserOpenFailed
    // ログインのflow（listener・callback検証・期限）で失敗した
    case loginFailed(ChatGPTOAuthLoginFlowError)
    // token exchangeの通信で失敗した
    case tokenExchangeFailed(ChatGPTOAuthTokenHTTPTransportError)
    // ID token検証用の公開鍵を取得できなかった
    case signingKeysUnavailable(ChatGPTOAuthJWKSHTTPTransportError)
    // token responseが検証に合格しなかった（ID token・scopeなど）
    case tokenRejected(ChatGPTOAuthTokenResponseError)
    // 保存済みのアカウントと違うアカウントでログインした。置き換えない
    case accountMismatch
    // 取り消された
    case cancelled
    // ログインしていない
    case notSignedIn
    // access tokenの更新の通信で失敗した。保存済みのsessionは変えていない
    case refreshFailed(ChatGPTOAuthTokenHTTPTransportError)
    // access tokenの更新をサーバーが拒否した（refresh tokenが使えない等）。ログインし直しが必要。
    // 公式資料に従い、一時的な失敗と区別する。保存済みのsessionは自動では消さない
    case refreshRequiresSignIn
    // access tokenの更新の応答が検証に合格しなかった。保存済みのsessionは変えていない
    case refreshRejected(ChatGPTOAuthTokenResponseError)
    // 想定外のエラー（詳細は捨てる）
    case unexpectedFailure

    var errorDescription: String? {
        switch self {
        case .alreadyInProgress:
            return "ログインまたはログアウトはすでに進行中です。"
        case .storage(let error):
            return error.errorDescription
        case .browserOpenFailed:
            return "ブラウザでログイン画面を開けませんでした。"
        case .loginFailed(.cancelled), .cancelled:
            return "ログインを取り消しました。"
        case .loginFailed(.expired):
            return "ログインの有効期限が切れました。もう一度お試しください。"
        case .loginFailed:
            return "ログインを完了できませんでした。"
        case .tokenExchangeFailed(let error):
            return error.errorDescription
        case .signingKeysUnavailable(let error):
            return error.errorDescription
        case .tokenRejected(let error):
            return error.errorDescription
        case .accountMismatch:
            return "保存済みのアカウントと異なるアカウントです。先にログアウトしてください。"
        case .notSignedIn:
            return "ChatGPTにログインしていません。設定の「AI接続」からログインしてください。"
        case .refreshRequiresSignIn:
            return "ChatGPTへの接続が無効になっています。ログアウトしてから、ログインし直してください。"
        case .refreshFailed, .refreshRejected:
            return "ChatGPTの接続を更新できませんでした。時間をおいて再度お試しください。続く場合はログインし直してください。"
        case .unexpectedFailure:
            return "ログイン中に想定外のエラーが発生しました。"
        }
    }
}

@MainActor
final class ChatGPTSignInService {
    typealias FlowFactory = @MainActor (_ agentHostID: String) -> ChatGPTOAuthLoginFlow
    // ブラウザで開けたらtrue
    typealias BrowserOpener = @MainActor (URL) -> Bool

    private let store: any ChatGPTCredentialStoring
    private let makeFlow: FlowFactory
    private let openBrowser: BrowserOpener
    private let tokenTransport: ChatGPTOAuthTokenHTTPTransport
    private let jwksTransport: ChatGPTOAuthJWKSHTTPTransport
    private let revocationTransport: ChatGPTOAuthRevocationHTTPTransport
    private let modelListTransport: ChatGPTModelListHTTPTransport
    private let now: @MainActor () -> Date
    // 進行中のflow。同時に1つだけ
    private var currentFlow: ChatGPTOAuthLoginFlow?
    private var inProgress = false
    // 進行中のaccess token更新。同時に呼ばれたら同じ更新の完了を待つ
    private var refreshTask: Task<ChatGPTAccessCredential, Error>?

    // 期限までの残りがこれ以下なら、使う前に更新する（秒）
    static let refreshMargin: TimeInterval = 300

    /// - Parameters:
    ///   - store: 認証情報の保存先。本番はKeychain、テストはメモリ上の合成store
    ///   - makeFlow: host IDからflowを作る。テストではfake listenerを使うflowを注入する
    ///   - openBrowser: 認可URLを既定のブラウザで開く。テストでは合成のcallbackを返す処理を注入する
    ///   - tokenTransport・jwksTransport・revocationTransport・modelListTransport:
    ///     本番は固定endpoint。テストは合成endpointの初期化だけを渡す
    init(
        store: any ChatGPTCredentialStoring,
        makeFlow: @escaping FlowFactory,
        openBrowser: @escaping BrowserOpener,
        tokenTransport: ChatGPTOAuthTokenHTTPTransport,
        jwksTransport: ChatGPTOAuthJWKSHTTPTransport,
        revocationTransport: ChatGPTOAuthRevocationHTTPTransport,
        modelListTransport: ChatGPTModelListHTTPTransport,
        now: @escaping @MainActor () -> Date
    ) {
        self.store = store
        self.makeFlow = makeFlow
        self.openBrowser = openBrowser
        self.tokenTransport = tokenTransport
        self.jwksTransport = jwksTransport
        self.revocationTransport = revocationTransport
        self.modelListTransport = modelListTransport
        self.now = now
    }

    /// 本番の構成。Keychain・本物のloopback listener・既定のブラウザ・固定endpointだけを使う
    static func makeProduction() throws -> ChatGPTSignInService {
        let store = try ChatGPTKeychainCredentialStore()
        return ChatGPTSignInService(
            store: store,
            makeFlow: makeProductionFlow,
            openBrowser: { NSWorkspace.shared.open($0) },
            tokenTransport: ChatGPTOAuthTokenHTTPTransport(),
            jwksTransport: ChatGPTOAuthJWKSHTTPTransport(),
            revocationTransport: ChatGPTOAuthRevocationHTTPTransport(),
            modelListTransport: ChatGPTModelListHTTPTransport(),
            now: { Date() }
        )
    }

    static func makeProductionFlow(agentHostID: String) -> ChatGPTOAuthLoginFlow {
        // 認証フロー開始時のアプリ表示言語を捕捉し、ブラウザ応答の全状態で使う。
        let responseLanguage = L10n.language
        return ChatGPTOAuthLoginFlow(
            agentHostID: agentHostID,
            lifetime: ChatGPTOAuthAttempt.maxLifetime,
            makeListener: { expectedState, sink, failureHandler, responseCompletionHandler in
                ChatGPTOAuthLoopbackListener(
                    expectedState: expectedState,
                    language: responseLanguage,
                    callbackSink: sink,
                    failureHandler: failureHandler,
                    responseCompletionHandler: responseCompletionHandler
                )
            },
            waitForDeadline: { seconds in try await Task.sleep(for: .seconds(seconds)) },
            waitForResponseCompletion: { seconds in try await Task.sleep(for: .seconds(seconds)) },
            now: { Date() }
        )
    }

    /// 保存済みsessionの状態を、秘密値を含まない形で返す
    func connectionStatus() -> ChatGPTConnectionStatus {
        do {
            guard let session = try store.loadSession() else { return .signedOut }
            return .signedIn(accessTokenExpiresAt: session.expiresAt)
        } catch let error as ChatGPTCredentialStoreError {
            return .unavailable(error)
        } catch {
            return .unavailable(.operationFailed)
        }
    }

    /// 初回登録を最後まで実行し、検証済みのsessionを保存したときだけ成功する。
    /// 失敗・取消のときは何も保存しない
    @discardableResult
    func signIn() async throws -> ChatGPTConnectionStatus {
        guard !inProgress, refreshTask == nil else { throw ChatGPTSignInError.alreadyInProgress }
        inProgress = true
        defer { inProgress = false }

        // 既存のsessionが読めない場合は、置き換えてよいか判断できないので先へ進まない
        let existing = try storageStep { try store.loadSession() }
        let agentHostID = try storageStep { try store.loadOrCreateAgentHostID() }

        let flow = makeFlow(agentHostID)
        currentFlow = flow
        // 成功・失敗・取消のどれでもlistenerを止める。終了済みのflowへのcancel()は何もしない
        defer {
            flow.cancel()
            if currentFlow === flow { currentFlow = nil }
        }

        let authorizationURL: URL
        do {
            authorizationURL = try await flow.start()
        } catch {
            throw Self.mapped(error)
        }
        guard openBrowser(authorizationURL) else { throw ChatGPTSignInError.browserOpenFailed }

        let candidate: ChatGPTOAuthAuthorizedTokenCandidate
        do {
            let bound = try await flow.waitForBoundTokenRequest()
            try Task.checkCancellation()
            let exchanged = try await tokenTransport.exchange(bound)
            let jwks = try await jwksTransport.fetch()
            try Task.checkCancellation()
            // 応答と照合値は同じ試行に結び付いた値、公開鍵は固定のjwks_uriから取得した値だけを使う
            candidate = try ChatGPTOAuthTokenResponseParser.parse(exchanged, jwks: jwks, now: now())
        } catch {
            throw Self.mapped(error)
        }

        // 別アカウントのsessionを黙って置き換えない
        if let existing, existing.subject != candidate.subject {
            throw ChatGPTSignInError.accountMismatch
        }
        let session = ChatGPTStoredSession(candidate: candidate)
        try storageStep { try store.saveSession(session) }
        return .signedIn(accessTokenExpiresAt: session.expiresAt)
    }

    /// refresh tokenの失効を試してから、このMacの認証情報を削除する。
    /// 失効の成否にかかわらず削除し、削除できなかったときだけ投げる。host IDは消さない
    func signOut() async throws -> ChatGPTSignOutResult {
        guard !inProgress, refreshTask == nil else { throw ChatGPTSignInError.alreadyInProgress }
        inProgress = true
        defer { inProgress = false }

        let result: ChatGPTSignOutResult
        do {
            if let session = try store.loadSession() {
                do {
                    try await revocationTransport.revoke(session)
                    result = .signedOut
                } catch {
                    result = .signedOutWithoutServerRevocation
                }
            } else {
                result = .signedOut
            }
        } catch {
            // 保存された値を読めないので失効は試せない。ローカルの削除だけ行う
            result = .signedOutWithoutServerRevocation
        }
        try storageStep { try store.deleteSession() }
        return result
    }

    /// AIへの送信に使えるaccess tokenを返す。期限が近ければ先に更新して保存する。
    /// 更新に失敗したときは保存済みのsessionを変えずに投げる
    func currentAccessCredential() async throws -> ChatGPTAccessCredential {
        guard !inProgress else { throw ChatGPTSignInError.alreadyInProgress }
        if let refreshTask {
            return try await refreshTask.value
        }
        guard let session = try storageStep({ try store.loadSession() }) else {
            throw ChatGPTSignInError.notSignedIn
        }
        if session.expiresAt.timeIntervalSince(now()) > Self.refreshMargin {
            return ChatGPTAccessCredential(accessToken: session.accessToken, expiresAt: session.expiresAt)
        }
        let task = Task { @MainActor in try await self.refresh(session) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    /// ChatGPTプランで使えるモデルの一覧を取得する。送るのはaccess tokenだけ
    func availableModels() async throws -> [ChatGPTModelOption] {
        let credential = try await currentAccessCredential()
        return try await modelListTransport.fetch(accessToken: credential.accessToken)
    }

    private func refresh(_ session: ChatGPTStoredSession) async throws -> ChatGPTAccessCredential {
        let candidate: ChatGPTOAuthRefreshedTokenCandidate
        do {
            let refreshed = try await tokenTransport.refresh(session)
            candidate = try ChatGPTOAuthTokenResponseParser.parseRefresh(refreshed, now: now())
        } catch is CancellationError {
            throw ChatGPTSignInError.cancelled
        } catch is ChatGPTOAuthRefreshRejectedByServer {
            throw ChatGPTSignInError.refreshRequiresSignIn
        } catch let error as ChatGPTOAuthTokenHTTPTransportError {
            throw ChatGPTSignInError.refreshFailed(error)
        } catch let error as ChatGPTOAuthTokenResponseError {
            throw ChatGPTSignInError.refreshRejected(error)
        } catch {
            throw ChatGPTSignInError.unexpectedFailure
        }
        // 更新中にログアウト・別アカウントへの切り替えがあれば、その状態を尊重して保存しない
        guard let stored = try storageStep({ try store.loadSession() }), stored.subject == session.subject else {
            throw ChatGPTSignInError.notSignedIn
        }
        let updated = ChatGPTStoredSession(refreshed: candidate)
        try storageStep { try store.saveSession(updated) }
        return ChatGPTAccessCredential(accessToken: updated.accessToken, expiresAt: updated.expiresAt)
    }

    /// 進行中のsign-inを取り消す。flowを止め、待っているsignIn()はcancelledで終わる
    func cancelSignIn() {
        currentFlow?.cancel()
    }

    // MARK: - エラーの置き換え

    private func storageStep<T>(_ operation: () throws -> T) throws -> T {
        do {
            return try operation()
        } catch let error as ChatGPTCredentialStoreError {
            throw ChatGPTSignInError.storage(error)
        } catch {
            throw ChatGPTSignInError.storage(.operationFailed)
        }
    }

    private static func mapped(_ error: Error) -> ChatGPTSignInError {
        switch error {
        case let error as ChatGPTSignInError:
            return error
        case is CancellationError:
            return .cancelled
        case let error as ChatGPTOAuthLoginFlowError:
            return .loginFailed(error)
        case let error as ChatGPTOAuthTokenHTTPTransportError:
            return .tokenExchangeFailed(error)
        case let error as ChatGPTOAuthJWKSHTTPTransportError:
            return .signingKeysUnavailable(error)
        case let error as ChatGPTOAuthTokenResponseError:
            return .tokenRejected(error)
        default:
            return .unexpectedFailure
        }
    }
}
