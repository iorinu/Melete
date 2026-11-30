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
// AIへの送信・refreshはここでは扱わない

// UIへ出してよい接続状態。tokenや識別子は含めない
enum ChatGPTConnectionStatus: Equatable {
    // 保存されたsessionが無い
    case signedOut
    // 検証済みsessionが保存されている。access tokenの期限だけを持つ
    case signedIn(accessTokenExpiresAt: Date)
    // 保存先を使えない、または保存された値を読めない
    case unavailable(ChatGPTCredentialStoreError)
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
    private let now: @MainActor () -> Date
    // 進行中のflow。同時に1つだけ
    private var currentFlow: ChatGPTOAuthLoginFlow?
    private var inProgress = false

    /// - Parameters:
    ///   - store: 認証情報の保存先。本番はKeychain、テストはメモリ上の合成store
    ///   - makeFlow: host IDからflowを作る。テストではfake listenerを使うflowを注入する
    ///   - openBrowser: 認可URLを既定のブラウザで開く。テストでは合成のcallbackを返す処理を注入する
    ///   - tokenTransport・jwksTransport・revocationTransport: 本番は固定endpoint。テストは合成endpointの初期化だけを渡す
    init(
        store: any ChatGPTCredentialStoring,
        makeFlow: @escaping FlowFactory,
        openBrowser: @escaping BrowserOpener,
        tokenTransport: ChatGPTOAuthTokenHTTPTransport,
        jwksTransport: ChatGPTOAuthJWKSHTTPTransport,
        revocationTransport: ChatGPTOAuthRevocationHTTPTransport,
        now: @escaping @MainActor () -> Date
    ) {
        self.store = store
        self.makeFlow = makeFlow
        self.openBrowser = openBrowser
        self.tokenTransport = tokenTransport
        self.jwksTransport = jwksTransport
        self.revocationTransport = revocationTransport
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
            now: { Date() }
        )
    }

    static func makeProductionFlow(agentHostID: String) -> ChatGPTOAuthLoginFlow {
        ChatGPTOAuthLoginFlow(
            agentHostID: agentHostID,
            lifetime: ChatGPTOAuthAttempt.maxLifetime,
            makeListener: { expectedState, sink, failureHandler, responseCompletionHandler in
                ChatGPTOAuthLoopbackListener(
                    expectedState: expectedState,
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
        guard !inProgress else { throw ChatGPTSignInError.alreadyInProgress }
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
        guard !inProgress else { throw ChatGPTSignInError.alreadyInProgress }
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
