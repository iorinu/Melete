import Foundation

// ChatGPT OAuth token exchange（authorization_code grant）のHTTP transport。
// ChatGPTOAuthTokenRequestBuilderの出力だけを受け付け、固定のtoken endpointへ1回だけPOSTする。
// 同じファイルに、ID token検証用のJWKSを固定のjwks_uriからGETするtransportと、
// ログアウト時にrefresh tokenを固定のrevocation endpointで失効させるtransportも置き、交換処理を共有する。
// access tokenの更新（refresh grant）も同じtoken endpointへ同じ規則で送る。
// 受け取ったbodyは「HTTPで受け取れた」だけの未検証データで、検証はChatGPTOAuthTokenResponseParserが行う。
// アプリ本体からはまだ呼び出さない。Keychain・保存・ログは扱わない。
// エラーには関連値を持たせず、URL・ヘッダー・本文・URLSession由来の詳細を外へ出さない。

// 未検証の応答。bodyにtoken（秘密値）を含み得るため、print・dump・デバッガ表示では伏せ字にする
struct ChatGPTOAuthUnverifiedTokenHTTPResponse {
    let statusCode: Int
    let body: Data

    // このファイルの外からは作れないようにし、transportを通った応答だけがこの型になるようにする
    fileprivate init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

extension ChatGPTOAuthUnverifiedTokenHTTPResponse: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "ChatGPTOAuthUnverifiedTokenHTTPResponse(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

// 1つの認可試行のtoken requestを送って受け取った未検証の応答と、同じ試行の照合文脈（nonce・client ID）。
// `exchange(_:)` だけが作れるので、応答と照合文脈が別の試行のものに入れ替わることはない。
// 「未検証」のままで、認証済みであることは表さない。検証はChatGPTOAuthTokenResponseParserが行う
struct ChatGPTOAuthBoundUnverifiedTokenResponse {
    let response: ChatGPTOAuthUnverifiedTokenHTTPResponse
    // authorization requestで送ったnonce（ID tokenのnonceと照合する）
    let expectedNonce: String
    // callbackで発行されたclient_id（ID tokenのaudと照合し、以後のrefreshでも使う）
    let expectedClientID: String

    // このファイルの外からは作れないようにし、試行と応答の組み合わせを差し替えられないようにする
    fileprivate init(response: ChatGPTOAuthUnverifiedTokenHTTPResponse, bound: ChatGPTOAuthAttempt.BoundTokenRequest) {
        self.response = response
        self.expectedNonce = bound.expectedNonce
        self.expectedClientID = bound.callbackClientID
    }
}

extension ChatGPTOAuthBoundUnverifiedTokenResponse: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "ChatGPTOAuthBoundUnverifiedTokenResponse(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

enum ChatGPTOAuthTokenHTTPTransportError: LocalizedError, Equatable {
    // RED段階のstubで使っていた値。sendからはもう投げないが、既存の列挙と互換を保つため残している
    case notImplemented
    // requestがtoken request builderの出力の形ではない
    case invalidRequest
    // test-only初期化の引数が不正
    case invalidTestingConfiguration
    // redirectを受け取った（追従しない）
    case redirectRejected
    // HTTP 200以外
    case unexpectedStatus
    // Content-Type・Content-Encoding・応答URL・Content-Lengthの形式が想定外
    case invalidResponse
    // 宣言または受信中のbodyが上限を超えた
    case responseTooLarge
    // 交換全体のdeadlineを超えた
    case timedOut
    // 通信エラー（詳細は捨てる）
    case transportFailed

    var errorDescription: String? {
        switch self {
        case .notImplemented:
            return "未実装です。"
        case .invalidRequest:
            return "token requestの形式が無効です。"
        case .invalidTestingConfiguration:
            return "テスト用の設定が無効です。"
        case .redirectRejected:
            return "token endpointからのリダイレクトは許可されていません。"
        case .unexpectedStatus:
            return "token endpointが想定外の状態を返しました。"
        case .invalidResponse:
            return "token endpointの応答形式が無効です。"
        case .responseTooLarge:
            return "token endpointの応答が大きすぎます。"
        case .timedOut:
            return "token endpointとの通信がタイムアウトしました。"
        case .transportFailed:
            return "token endpointとの通信に失敗しました。"
        }
    }
}

struct ChatGPTOAuthTokenHTTPTransport {
    // productionのendpointは固定し、引数や設定から置き換える経路を作らない
    static let productionTokenEndpoint = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    // 送信開始から応答本文の受信完了までの交換全体に掛ける制限時間(秒)
    static let productionDeadline: TimeInterval = 30
    static let maxRequestBodyLength = 8 * 1024
    // parserより大きいbodyは受け取っても検証できないので、受信時点で同じ上限を強制する
    static var maxResponseBodyLength: Int { ChatGPTOAuthTokenResponseParser.maxBodyLength }

    // builderが付けるheaderはこれだけ。完全一致で比べる
    private static let formContentType = "application/x-www-form-urlencoded"
    // builderのbodyは必ずこの項目から始まる
    private static let bodyPrefix = Data("grant_type=authorization_code&".utf8)

    // 実際に送る先。production初期化ではproductionTokenEndpoint、test-only初期化では合成endpointだけ
    private let endpoint: URL
    private let deadline: TimeInterval
    // URLRequest・URLSession側に渡すtimeoutの基準値。production初期化では常にdeadlineと同じ値
    private let urlLoadingTimeout: TimeInterval
    // nilなら既定のプロトコル群を使う。test-only初期化のときだけ、test専用URLProtocolで置き換える
    private let protocolClasses: [AnyClass]?
    #if DEBUG
    // test-only初期化のときだけ値がある。production初期化では常にnil
    private let testingHooks: TestingHooks?
    #endif

    init() {
        self.endpoint = Self.productionTokenEndpoint
        self.deadline = Self.productionDeadline
        self.urlLoadingTimeout = Self.productionDeadline
        self.protocolClasses = nil
        #if DEBUG
        self.testingHooks = nil
        #endif
    }

    // URLSessionを使わない純粋なrequest生成。送信先はrequest.urlではなく固定endpointを使う
    static func makeProductionURLRequest(for request: ChatGPTOAuthTokenRequest) throws -> URLRequest {
        try validate(request)
        return makeURLRequest(url: productionTokenEndpoint, body: request.body, timeout: productionDeadline)
    }

    #if DEBUG
    // DEBUG構成（Debug/WindowProbe/ScratchProbe）だけでコンパイルされる。Releaseには含まれない
    static let syntheticScheme = "melete-synthetic-oauth"
    static let syntheticEndpoint = URL(string: "melete-synthetic-oauth://token")!

    // テスト専用の制御点。deadline監視taskと交換の終了の順序を、テストから決定的に作るために使う。
    // 送受信の判定そのものは変えず、決まった位置で呼ばれるだけ
    struct TestingHooks: Sendable {
        // deadline監視taskが期限到来を検知した直後、deadlineReachedを呼ぶ前にawaitされる。
        // 期限前に交換が終わって監視taskが取消された場合は呼ばれない
        var deadlineMonitorDidElapse: (@Sendable () async -> Void)?
        // sendがsession無効化（交換の終了）を確認した直後、監視taskの終了を待つ前に呼ばれる。
        // URLSession側でどう終わったかの事実だけを渡す（本文・ヘッダー・エラー詳細は渡さない）
        var exchangeDidFinish: (@Sendable (TestingExchangeSummary) -> Void)?
    }

    // exchangeDidFinishに渡す、URLSession側の終わり方の要約
    struct TestingExchangeSummary: Sendable, Equatable {
        // acceptResponseが応答を受け入れた
        let responseAccepted: Bool
        // didCompleteWithErrorがエラーなし（正常なHTTP完了）で届いた
        let completedWithoutError: Bool
    }

    // テスト専用の初期化。独自スキームの合成endpoint以外は受け付けない。
    // protocolClassesは既定のプロトコル群に追加せず置き換える（空なら既定のHTTPスタックへ流れるので拒否）。
    // deadlineForTestingはnilなら本番値。値を渡すなら0より大きく本番値以下の有限値だけを受け付け、丸めずに拒否する。
    // urlLoadingTimeoutForTestingはnilならdeadlineと同じ値（productionと同じ関係）。
    // 値を渡すならdeadline以上・本番値以下の有限値だけを受け付ける。URL層のtimeoutを監視deadlineより
    // 長くして、監視taskの期限処理だけを検証するために使う
    init(testingSyntheticEndpoint endpoint: URL, protocolClasses: [AnyClass],
         deadlineForTesting: TimeInterval? = nil, urlLoadingTimeoutForTesting: TimeInterval? = nil,
         testingHooks: TestingHooks? = nil) throws {
        guard endpoint == Self.syntheticEndpoint,
              endpoint.scheme == Self.syntheticScheme,
              !protocolClasses.isEmpty else {
            throw ChatGPTOAuthTokenHTTPTransportError.invalidTestingConfiguration
        }
        if let deadline = deadlineForTesting {
            // isFiniteはNaNと無限大のどちらもfalseになる
            guard deadline.isFinite, deadline > 0, deadline <= Self.productionDeadline else {
                throw ChatGPTOAuthTokenHTTPTransportError.invalidTestingConfiguration
            }
        }
        let deadline = deadlineForTesting ?? Self.productionDeadline
        if let timeout = urlLoadingTimeoutForTesting {
            // URL層のtimeoutは予備なので、監視deadlineより短くはさせない
            guard timeout.isFinite, timeout >= deadline, timeout <= Self.productionDeadline else {
                throw ChatGPTOAuthTokenHTTPTransportError.invalidTestingConfiguration
            }
        }
        self.endpoint = Self.syntheticEndpoint
        self.deadline = deadline
        self.urlLoadingTimeout = urlLoadingTimeoutForTesting ?? deadline
        self.protocolClasses = protocolClasses
        self.testingHooks = testingHooks
    }
    #endif

    // 契約: return/throwは、URLSession taskの完了とsession無効化を待ってから行う。
    // 取消は他の結果より優先してCancellationErrorにする。取消済みならどこにも接続しない
    func send(_ request: ChatGPTOAuthTokenRequest) async throws -> ChatGPTOAuthUnverifiedTokenHTTPResponse {
        // 取消は検証エラーより優先する（取消済みなら不正なrequestでもCancellationError）
        if Task.isCancelled {
            throw CancellationError()
        }
        try Self.validate(request)
        let urlRequest = Self.makeURLRequest(url: endpoint, body: request.body, timeout: urlLoadingTimeout)

        #if DEBUG
        let hooks = testingHooks
        #else
        let hooks: ChatGPTOAuthHTTPExchangeHooks? = nil
        #endif
        let body = try await ChatGPTOAuthHTTPExchange.perform(
            urlRequest, expectedURL: endpoint, maxBodyLength: Self.maxResponseBodyLength,
            deadline: deadline, urlLoadingTimeout: urlLoadingTimeout, protocolClasses: protocolClasses, hooks: hooks)
        return ChatGPTOAuthUnverifiedTokenHTTPResponse(statusCode: 200, body: body)
    }

    /// 同じ認可試行のtoken requestを送り、応答をその試行の照合文脈と結び付けて返す。
    /// 送信・取消・エラーの扱いは `send(_:)` と同じ。token response検証へ進む経路ではこちらを使う
    func exchange(_ bound: ChatGPTOAuthAttempt.BoundTokenRequest) async throws -> ChatGPTOAuthBoundUnverifiedTokenResponse {
        let response = try await send(bound.tokenRequest)
        return ChatGPTOAuthBoundUnverifiedTokenResponse(response: response, bound: bound)
    }

    // MARK: - request

    // builderの出力と同じ形のときだけ通す。値はエラーに含めず、固定のcaseだけを返す
    private static func validate(_ request: ChatGPTOAuthTokenRequest) throws {
        guard request.url.baseURL == nil,
              request.url.absoluteString == productionTokenEndpoint.absoluteString,
              request.method == "POST",
              request.headers == ["Content-Type": formContentType],
              isValidFormBody(request.body) else {
            throw ChatGPTOAuthTokenHTTPTransportError.invalidRequest
        }
    }

    // builderは各値をunreserved文字と "%XX" だけにform encodeし、"=" と "&" で区切る。
    // それ以外のバイト（改行・空白・非ASCIIなど）があればbuilderの出力ではないので拒否する
    private static func isValidFormBody(_ body: Data) -> Bool {
        guard (1...maxRequestBodyLength).contains(body.count),
              body.starts(with: bodyPrefix) else {
            return false
        }
        return body.allSatisfy { byte in
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39: return true   // A-Z a-z 0-9
            case 0x2D, 0x2E, 0x5F, 0x7E: return true                  // - . _ ~
            case 0x25, 0x3D, 0x26: return true                        // % = &
            default: return false
            }
        }
    }

    private static func makeURLRequest(url: URL, body: Data, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(formContentType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // 圧縮を要求しない。URLSessionの自動展開に頼らず、圧縮された応答は受信側で拒否する
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        // client secretは使わないのでAuthorizationは付けない。cookieも送らない
        request.httpShouldHandleCookies = false
        // builderのbodyを加工せずにそのまま送る
        request.httpBody = body
        return request
    }

    fileprivate static func makeSessionConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        // ephemeralに加えて、cookie・cache・credentialの保存先を明示的に外す
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.waitsForConnectivity = false
        // 主なdeadlineはsend内の監視taskで掛ける。URLSession側の値は、それが働かなかった時の予備
        configuration.timeoutIntervalForRequest = timeout + 1
        configuration.timeoutIntervalForResource = timeout + 1
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        return configuration
    }
}

#if DEBUG
typealias ChatGPTOAuthHTTPExchangeHooks = ChatGPTOAuthTokenHTTPTransport.TestingHooks
#else
// Releaseにはテスト専用の制御点がない。型だけを用意し、常にnilで渡す
struct ChatGPTOAuthHTTPExchangeHooks: Sendable {
    var deadlineMonitorDidElapse: (@Sendable () async -> Void)? { nil }
}
#endif

// token exchange（POST）とJWKS取得（GET）で共有する1回のHTTP交換。
// 期限・取消・redirect拒否・応答の形式とサイズの検査・cache無効化を同じ規則で行い、200のbodyだけを返す。
// 失敗は ChatGPTOAuthTokenHTTPTransportError の固定値で投げ、JWKS側は自分のエラー型へ置き換える
// モデル一覧の取得（ChatGPTModelList.swift）も同じ規則で使うため、internalにする
enum ChatGPTOAuthHTTPExchange {
    // 契約: return/throwは、URLSession taskの完了とsession無効化を待ってから行う。
    // 取消は他の結果より優先してCancellationErrorにする。取消済みならどこにも接続しない
    static func perform(
        _ urlRequest: URLRequest,
        expectedURL: URL,
        maxBodyLength: Int,
        requiresJSON: Bool = true,
        deadline: TimeInterval,
        urlLoadingTimeout: TimeInterval,
        protocolClasses: [AnyClass]?,
        hooks: ChatGPTOAuthHTTPExchangeHooks?,
        // 受け取ったHTTP status codeを知らせる（診断表示用。本文・ヘッダーは渡さない）
        statusObserver: (@Sendable (Int) -> Void)? = nil
    ) async throws -> Data {
        let configuration = ChatGPTOAuthTokenHTTPTransport.makeSessionConfiguration(timeout: urlLoadingTimeout)
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }
        // deadlineは応答ヘッダーだけでなく交換全体に掛ける。起点はtask開始の直前。
        // 成否は監視taskの処理順ではなく、stateが成功を確定した時点の実際の時刻とこの値を比べて決める
        let deadlineInstant = ContinuousClock.now.advanced(by: .seconds(deadline))
        let state = ChatGPTOAuthTokenHTTPExchangeState(expectedURL: expectedURL, maxBodyLength: maxBodyLength,
                                                       requiresJSON: requiresJSON, deadline: deadlineInstant,
                                                       statusObserver: statusObserver)
        // delegateの呼び出しを直列にするため、同時実行数1の専用queueを使う
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration,
                                 delegate: ChatGPTOAuthTokenHTTPSessionDelegate(state: state),
                                 delegateQueue: delegateQueue)

        let deadlineTask = Task.detached {
            do {
                try await ContinuousClock().sleep(until: deadlineInstant, tolerance: nil)
            } catch {
                // 交換が先に終わってcancelされた
                return
            }
            // テスト専用: 期限到来の検知からdeadlineReachedまでの間に、応答の処理を割り込ませる（本番では常にnil）
            await hooks?.deadlineMonitorDidElapse?()
            state.deadlineReached()
        }

        // 取消ハンドラを開始より前に登録する。登録時点で取消済みならonCancelが先に呼ばれ、startはtaskを作らない。
        // 待機中に取消されても、onCancelがtaskを止め、無効化の合図が届くまでここで待つ
        await withTaskCancellationHandler {
            state.start(session: session, request: urlRequest)
            // task完了後にsessionを無効化し、delegateの無効化通知まで待つ。
            // この通知はURLProtocol.stopLoadingの完了を保証しない（テスト側で別に観測する）。
            session.finishTasksAndInvalidate()
            await state.waitUntilInvalidated()
        } onCancel: {
            state.requestCancel()
        }
        #if DEBUG
        hooks?.exchangeDidFinish?(state.testingSummary)
        #endif
        deadlineTask.cancel()
        await deadlineTask.value

        let outcome = state.outcome
        if outcome.cancellationRequested || Task.isCancelled {
            throw CancellationError()
        }
        if let failure = outcome.failure {
            throw failure
        }
        guard let body = outcome.body else {
            throw ChatGPTOAuthTokenHTTPTransportError.transportFailed
        }
        return body
    }
}

// URLSession delegate(専用queue)・deadline監視task・send(呼び出し側)の間で共有する状態。
// すべての状態はlockで守り、continuationはlockの外で一度だけresumeする。
// 失敗の理由は最初に確定したものを使う（後から届く取消由来のエラー等で上書きしない）
private final class ChatGPTOAuthTokenHTTPExchangeState: @unchecked Sendable {
    struct Outcome {
        let cancellationRequested: Bool
        let failure: ChatGPTOAuthTokenHTTPTransportError?
        // 成功したときだけ値がある
        let body: Data?
    }

    private let lock = NSLock()
    private let expectedURL: URL
    private let maxBodyLength: Int
    // trueならContent-Typeがapplication/jsonの応答だけを受け入れる。
    // falseはbodyを使わない交換（revoke）だけで使い、media typeは問わない（形式・サイズの他の検査は同じ）
    private let requiresJSON: Bool
    // 交換全体の期限（monotonic時刻）。成功の確定がこれ以降ならtimedOutにする
    private let deadline: ContinuousClock.Instant
    private var task: URLSessionDataTask?
    private var body = Data()
    private var cancellationRequested = false
    private var failure: ChatGPTOAuthTokenHTTPTransportError?
    private var responseAccepted = false
    // didCompleteWithErrorが届いた（成否は問わない）
    private var completed = false
    private var completedWithoutError = false
    private var sessionInvalidated = false
    private var waiter: CheckedContinuation<Void, Never>?

    private let statusObserver: (@Sendable (Int) -> Void)?

    init(expectedURL: URL, maxBodyLength: Int, requiresJSON: Bool, deadline: ContinuousClock.Instant,
         statusObserver: (@Sendable (Int) -> Void)? = nil) {
        self.statusObserver = statusObserver
        self.expectedURL = expectedURL
        self.maxBodyLength = maxBodyLength
        self.requiresJSON = requiresJSON
        self.deadline = deadline
    }

    // 取消・失敗（deadline超過）が先に来ていたらtaskを作らず、I/Oを始めない
    func start(session: URLSession, request: URLRequest) {
        lock.withLock {
            guard !cancellationRequested, failure == nil else {
                return
            }
            let task = session.dataTask(with: request)
            self.task = task
            task.resume()
        }
    }

    func requestCancel() {
        lock.withLock {
            cancellationRequested = true
            body = Data()
            task?.cancel()
        }
    }

    // 交換がすでに終わっていれば何もしない
    func deadlineReached() {
        lock.withLock {
            guard !completed, !sessionInvalidated else {
                return
            }
            failLocked(.timedOut)
        }
    }

    // HTTP 200・application/json・非圧縮・想定URL・宣言サイズが上限以内のときだけ受け入れる
    func acceptResponse(_ response: URLResponse) -> Bool {
        if let http = response as? HTTPURLResponse {
            statusObserver?(http.statusCode)
        }
        let rejection = Self.rejection(for: response, expectedURL: expectedURL, maxBodyLength: maxBodyLength,
                                       requiresJSON: requiresJSON)
        return lock.withLock {
            guard !cancellationRequested, failure == nil, !completed else {
                return false
            }
            if let rejection {
                failLocked(rejection)
                return false
            }
            responseAccepted = true
            return true
        }
    }

    // redirectには追従せず、そのまま交換を失敗で終える
    func rejectRedirect() {
        lock.withLock {
            failLocked(.redirectRejected)
        }
    }

    // 受信中に上限を強制する。完了を待たず、超えた時点でtaskを止める
    func append(_ data: Data) {
        guard !data.isEmpty else {
            return
        }
        lock.withLock {
            guard responseAccepted, !cancellationRequested, failure == nil else {
                // 停止後・拒否後に届いたデータは捨てる
                return
            }
            guard body.count + data.count <= maxBodyLength else {
                failLocked(.responseTooLarge)
                return
            }
            body.append(data)
        }
    }

    func complete(with error: (any Error)?) {
        // エラーの中身（userInfo等）は保持せず、種類だけを見る
        let timedOut = (error as? URLError)?.code == .timedOut
        lock.withLock {
            completed = true
            task = nil
            if error != nil {
                if failure == nil, !cancellationRequested {
                    failure = timedOut ? .timedOut : .transportFailed
                }
                // 途中までのbodyは返さない
                body = Data()
            } else if !responseAccepted {
                if failure == nil, !cancellationRequested {
                    failure = .transportFailed
                }
                body = Data()
            } else {
                // HTTPとしては正常に完了した（事実として記録する。成否の判定は下で行う）
                completedWithoutError = true
                // 成功を確定するのはこの時点。監視taskがまだdeadlineReachedを呼んでいなくても、
                // 実際の時刻が期限以降なら成功にしない。session無効化の遅れはここに影響しない
                if failure == nil, !cancellationRequested, ContinuousClock.now >= deadline {
                    failure = .timedOut
                    body = Data()
                }
            }
        }
    }

    // didBecomeInvalidWithError。delegateの無効化通知を記録する。
    // URLProtocol.stopLoadingの完了通知ではない。
    func invalidated() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            sessionInvalidated = true
            task = nil
            let waiter = self.waiter
            self.waiter = nil
            return waiter
        }
        continuation?.resume()
    }

    func waitUntilInvalidated() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let alreadyInvalidated: Bool = lock.withLock {
                if sessionInvalidated {
                    return true
                }
                precondition(waiter == nil, "waitUntilInvalidatedを並行して呼ばない")
                waiter = continuation
                return false
            }
            if alreadyInvalidated {
                continuation.resume()
            }
        }
    }

    var outcome: Outcome {
        lock.withLock {
            let succeeded = sessionInvalidated && completedWithoutError && responseAccepted
                && failure == nil && !cancellationRequested
            return Outcome(cancellationRequested: cancellationRequested,
                           failure: failure,
                           body: succeeded ? body : nil)
        }
    }

    #if DEBUG
    // テスト専用: URLSession側の終わり方だけを返す。判定（outcome）には使わない
    var testingSummary: ChatGPTOAuthTokenHTTPTransport.TestingExchangeSummary {
        lock.withLock {
            .init(responseAccepted: responseAccepted, completedWithoutError: completedWithoutError)
        }
    }
    #endif

    private func failLocked(_ reason: ChatGPTOAuthTokenHTTPTransportError) {
        if failure == nil {
            failure = reason
        }
        body = Data()
        task?.cancel()
    }

    // 受け入れられない理由を返す。受け入れられるならnil
    private static func rejection(for response: URLResponse, expectedURL: URL, maxBodyLength: Int,
                                  requiresJSON: Bool) -> ChatGPTOAuthTokenHTTPTransportError? {
        guard let http = response as? HTTPURLResponse, http.url == expectedURL else {
            return .invalidResponse
        }
        // redirect応答がdelegateを経由せずに届いた場合も追従しない
        if [301, 302, 303, 307, 308].contains(http.statusCode) {
            return .redirectRejected
        }
        guard http.statusCode == 200 else {
            // error bodyは受け取らない（エラー文言に紛れ込ませない）
            return .unexpectedStatus
        }
        // charset等のパラメータは許し、media typeだけを大文字小文字を区別せずに比べる
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let mediaType = contentType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard mediaType == "application/json" || !requiresJSON else {
            return .invalidResponse
        }
        // Accept-Encoding: identity を送っているので、圧縮された応答は想定外として拒否する
        if let encoding = http.value(forHTTPHeaderField: "Content-Encoding") {
            guard encoding.trimmingCharacters(in: .whitespaces).lowercased() == "identity" else {
                return .invalidResponse
            }
        }
        // 宣言された長さが上限を超えるなら本文を待たずに拒否する
        if let declared = http.value(forHTTPHeaderField: "Content-Length") {
            let digits = declared.trimmingCharacters(in: .whitespaces)
            guard !digits.isEmpty, digits.unicodeScalars.allSatisfy({ (0x30...0x39).contains($0.value) }) else {
                return .invalidResponse
            }
            // 桁が多すぎてIntに収まらない値も上限超過として扱う
            guard let length = Int(digits), length <= maxBodyLength else {
                return .responseTooLarge
            }
        }
        return nil
    }
}

// URLSessionのdelegate。sessionが無効化されるまでsessionに強参照される。
// 内容（ヘッダー・本文・エラー詳細）はログせず、stateへ必要な事実だけを伝える
private final class ChatGPTOAuthTokenHTTPSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let state: ChatGPTOAuthTokenHTTPExchangeState

    init(state: ChatGPTOAuthTokenHTTPExchangeState) {
        self.state = state
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        state.acceptResponse(response) ? .allow : .cancel
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        state.append(data)
    }

    // redirectは必ず拒否する。code・code_verifierを含むbodyを別URLへ送らない
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        state.rejectRedirect()
        return nil
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        Self.disposition(for: challenge)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        Self.disposition(for: challenge)
    }

    // tokenを含む応答をcacheに保存しない
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    willCacheResponse proposedResponse: CachedURLResponse) async -> CachedURLResponse? {
        nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        state.complete(with: error)
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: (any Error)?) {
        state.invalidated()
    }

    // TLSのサーバー検証はOS標準に任せ、それ以外の認証要求(Basic等)には資格情報を出さず中止する
    private static func disposition(for challenge: URLAuthenticationChallenge)
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            return (.performDefaultHandling, nil)
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}

// MARK: - JWKS

// 固定のOpenAI jwks_uriからTLSで取得したJWKS。`ChatGPTOAuthJWKSHTTPTransport.fetch()` だけが作れる。
// 表すのは「取得元が固定のjwks_uriで、redirectなし・200・JSON・上限以内で受け取った」ことだけで、
// 鍵の形式・用途・強度の検査はID token verifierが行う。取得のたびに新しく作り、cacheはしない
struct ChatGPTOAuthTrustedJWKS {
    let data: Data

    // このファイルの外（テストを含む）からは作れないようにし、任意のJWKSを信頼済みとして渡せないようにする
    fileprivate init(data: Data) {
        self.data = data
    }
}

// エラーには関連値を持たせず、URL・ヘッダー・本文・URLSession由来の詳細を外へ出さない
enum ChatGPTOAuthJWKSHTTPTransportError: LocalizedError, Equatable {
    // test-only初期化の引数が不正
    case invalidTestingConfiguration
    // redirectを受け取った（追従しない）
    case redirectRejected
    // HTTP 200以外
    case unexpectedStatus
    // Content-Type・Content-Encoding・応答URL・Content-Lengthの形式が想定外
    case invalidResponse
    // 宣言または受信中のbodyが上限を超えた
    case responseTooLarge
    // 取得全体のdeadlineを超えた
    case timedOut
    // 通信エラー（詳細は捨てる）
    case transportFailed

    var errorDescription: String? {
        switch self {
        case .invalidTestingConfiguration:
            return "テスト用の設定が無効です。"
        case .redirectRejected:
            return "公開鍵の取得先からのリダイレクトは許可されていません。"
        case .unexpectedStatus:
            return "公開鍵の取得先が想定外の状態を返しました。"
        case .invalidResponse:
            return "公開鍵の取得先の応答形式が無効です。"
        case .responseTooLarge:
            return "公開鍵の取得先の応答が大きすぎます。"
        case .timedOut:
            return "公開鍵の取得がタイムアウトしました。"
        case .transportFailed:
            return "公開鍵の取得に失敗しました。"
        }
    }
}

// ID token検証用のJWKSを、固定のjwks_uriから1回だけGETで取得するtransport。
// 取得先はOpenAIのdiscovery（https://auth.openai.com/.well-known/openid-configuration）が示すjwks_uriに固定し、
// 引数・設定・ID tokenのheader（jku・x5uなど）から置き換える経路を作らない。
// アプリ本体からはまだ呼び出さない。Keychain・保存・ログは扱わない
struct ChatGPTOAuthJWKSHTTPTransport {
    static let productionJWKSEndpoint = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    // 送信開始から応答本文の受信完了までの取得全体に掛ける制限時間(秒)
    static let productionDeadline: TimeInterval = 30
    // verifierが受け付けない大きさのJWKSは受け取っても使えないので、受信時点で同じ上限を強制する
    static var maxResponseBodyLength: Int { ChatGPTOpenAIIDTokenVerifier.maxJWKSLength }

    private let endpoint: URL
    private let deadline: TimeInterval
    // nilなら既定のプロトコル群を使う。test-only初期化のときだけ、test専用URLProtocolで置き換える
    private let protocolClasses: [AnyClass]?

    init() {
        self.endpoint = Self.productionJWKSEndpoint
        self.deadline = Self.productionDeadline
        self.protocolClasses = nil
    }

    // URLSessionを使わない純粋なrequest生成。送信先は常に固定のjwks_uri
    static func makeProductionURLRequest() -> URLRequest {
        makeURLRequest(url: productionJWKSEndpoint, timeout: productionDeadline)
    }

    #if DEBUG
    // DEBUG構成だけでコンパイルされる。token用の合成endpointとはhostで区別する
    static let syntheticEndpoint = URL(string: "melete-synthetic-oauth://jwks")!

    // テスト専用の初期化。独自スキームの合成endpoint以外は受け付けない。
    // protocolClassesは既定のプロトコル群に追加せず置き換える（空なら既定のHTTPスタックへ流れるので拒否）
    init(testingSyntheticEndpoint endpoint: URL, protocolClasses: [AnyClass],
         deadlineForTesting: TimeInterval? = nil) throws {
        guard endpoint == Self.syntheticEndpoint,
              endpoint.scheme == ChatGPTOAuthTokenHTTPTransport.syntheticScheme,
              !protocolClasses.isEmpty else {
            throw ChatGPTOAuthJWKSHTTPTransportError.invalidTestingConfiguration
        }
        if let deadline = deadlineForTesting {
            guard deadline.isFinite, deadline > 0, deadline <= Self.productionDeadline else {
                throw ChatGPTOAuthJWKSHTTPTransportError.invalidTestingConfiguration
            }
        }
        self.endpoint = Self.syntheticEndpoint
        self.deadline = deadlineForTesting ?? Self.productionDeadline
        self.protocolClasses = protocolClasses
    }
    #endif

    /// 固定のjwks_uriからJWKSを1回取得する。取消は他の結果より優先してCancellationErrorにする
    func fetch() async throws -> ChatGPTOAuthTrustedJWKS {
        if Task.isCancelled {
            throw CancellationError()
        }
        let urlRequest = Self.makeURLRequest(url: endpoint, timeout: deadline)
        do {
            let body = try await ChatGPTOAuthHTTPExchange.perform(
                urlRequest, expectedURL: endpoint, maxBodyLength: Self.maxResponseBodyLength,
                deadline: deadline, urlLoadingTimeout: deadline, protocolClasses: protocolClasses, hooks: nil)
            return ChatGPTOAuthTrustedJWKS(data: body)
        } catch let error as ChatGPTOAuthTokenHTTPTransportError {
            throw Self.jwksError(for: error)
        }
    }

    private static func makeURLRequest(url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // 圧縮を要求しない。圧縮された応答は受信側で拒否する
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        // 公開情報の取得なので認証情報・cookieは一切付けない
        request.httpShouldHandleCookies = false
        return request
    }

    // 共有の交換処理が投げた固定エラーを、JWKS取得のエラーへ置き換える
    private static func jwksError(for error: ChatGPTOAuthTokenHTTPTransportError) -> ChatGPTOAuthJWKSHTTPTransportError {
        switch error {
        case .redirectRejected: return .redirectRejected
        case .unexpectedStatus: return .unexpectedStatus
        case .invalidResponse: return .invalidResponse
        case .responseTooLarge: return .responseTooLarge
        case .timedOut: return .timedOut
        case .notImplemented, .invalidRequest, .invalidTestingConfiguration, .transportFailed: return .transportFailed
        }
    }
}

// MARK: - refresh

// refresh grantで受け取った未検証の応答と、更新元のsession。`refresh(_:)` だけが作れるので、
// 応答と更新元（sub・client_id）が別のsessionのものに入れ替わることはない
struct ChatGPTOAuthRefreshUnverifiedResponse {
    let response: ChatGPTOAuthUnverifiedTokenHTTPResponse
    let previous: ChatGPTStoredSession

    fileprivate init(response: ChatGPTOAuthUnverifiedTokenHTTPResponse, previous: ChatGPTStoredSession) {
        self.response = response
        self.previous = previous
    }
}

extension ChatGPTOAuthRefreshUnverifiedResponse: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "ChatGPTOAuthRefreshUnverifiedResponse(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

// refresh grantをtoken endpointが400・401で拒否した（invalid_grant・invalid_client等。本文は読まない）。
// 一時的な失敗（5xx・通信エラー）と区別し、ログインし直しの案内に使う
struct ChatGPTOAuthRefreshRejectedByServer: Error, Equatable {}

extension ChatGPTOAuthTokenHTTPTransport {
    // 公式手順（Profiles and sessions）: grant_type=refresh_token, 発行済みのclient_id, refresh_token,
    // resource=https://api.openai.com/v1。scopeは送らない（付与済みの範囲を保つ）
    private static let refreshResource = "https://api.openai.com/v1"

    // URLSessionを使わない純粋なrequest生成。送信先は固定のtoken endpoint
    static func makeProductionRefreshURLRequest(for session: ChatGPTStoredSession) throws -> URLRequest {
        makeURLRequest(url: productionTokenEndpoint, body: try refreshBody(for: session), timeout: productionDeadline)
    }

    /// 保存済みsessionのrefresh tokenで、新しいaccess token・refresh tokenを1回だけ要求する。
    /// 送信・取消・エラーの扱いは `send(_:)` と同じ。応答は未検証で、検証はparserが行う
    func refresh(_ session: ChatGPTStoredSession) async throws -> ChatGPTOAuthRefreshUnverifiedResponse {
        if Task.isCancelled {
            throw CancellationError()
        }
        let urlRequest = Self.makeURLRequest(url: endpoint, body: try Self.refreshBody(for: session),
                                             timeout: urlLoadingTimeout)
        #if DEBUG
        let hooks = testingHooks
        #else
        let hooks: ChatGPTOAuthHTTPExchangeHooks? = nil
        #endif
        let status = RefreshStatusBox()
        let body: Data
        do {
            body = try await ChatGPTOAuthHTTPExchange.perform(
                urlRequest, expectedURL: endpoint, maxBodyLength: Self.maxResponseBodyLength,
                deadline: deadline, urlLoadingTimeout: urlLoadingTimeout, protocolClasses: protocolClasses, hooks: hooks,
                statusObserver: { status.set($0) })
        } catch ChatGPTOAuthTokenHTTPTransportError.unexpectedStatus where [400, 401].contains(status.value) {
            throw ChatGPTOAuthRefreshRejectedByServer()
        }
        return ChatGPTOAuthRefreshUnverifiedResponse(
            response: ChatGPTOAuthUnverifiedTokenHTTPResponse(statusCode: 200, body: body), previous: session)
    }

    // URLSessionのdelegate queueから書かれるので、lockで守る
    private final class RefreshStatusBox: @unchecked Sendable {
        private let lock = NSLock()
        private var status: Int?
        func set(_ value: Int) { lock.withLock { status = value } }
        var value: Int? { lock.withLock { status } }
    }

    private static func refreshBody(for session: ChatGPTStoredSession) throws -> Data {
        guard let clientID = chatGPTOAuthFormEncoded(session.clientID),
              let refreshToken = chatGPTOAuthFormEncoded(session.refreshToken),
              let resource = chatGPTOAuthFormEncoded(refreshResource) else {
            throw ChatGPTOAuthTokenHTTPTransportError.invalidRequest
        }
        let body = Data("grant_type=refresh_token&client_id=\(clientID)&refresh_token=\(refreshToken)&resource=\(resource)".utf8)
        guard body.count <= maxRequestBodyLength else { throw ChatGPTOAuthTokenHTTPTransportError.invalidRequest }
        return body
    }
}

// MARK: - revoke

// エラーには関連値を持たせず、URL・ヘッダー・本文・URLSession由来の詳細を外へ出さない
enum ChatGPTOAuthRevocationError: LocalizedError, Equatable {
    // 送る値が無効（空・上限超過・可視ASCII以外）
    case invalidRequest
    // test-only初期化の引数が不正
    case invalidTestingConfiguration
    case redirectRejected
    case unexpectedStatus
    case invalidResponse
    case responseTooLarge
    case timedOut
    case transportFailed

    var errorDescription: String? {
        switch self {
        case .invalidRequest:
            return "失効させる認証情報が無効です。"
        case .invalidTestingConfiguration:
            return "テスト用の設定が無効です。"
        case .redirectRejected, .unexpectedStatus, .invalidResponse, .responseTooLarge:
            return "認証情報の失効の応答が想定外でした。"
        case .timedOut:
            return "認証情報の失効がタイムアウトしました。"
        case .transportFailed:
            return "認証情報の失効の通信に失敗しました。"
        }
    }
}

// 可視ASCII（0x21-0x7E）だけの値を、unreserved文字以外を "%XX" にしてform encodeする。
// それ以外の値（空・上限超過・空白や非ASCIIを含む）はnil。refresh・revokeのbodyで共有する
private func chatGPTOAuthFormEncoded(_ value: String) -> String? {
    guard (1...(16 * 1024)).contains(value.utf8.count),
          value.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
        return nil
    }
    var result = ""
    for byte in value.utf8 {
        switch byte {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:  // A-Z a-z 0-9 - . _ ~
            result.unicodeScalars.append(Unicode.Scalar(byte))
        default:
            result += String(format: "%%%02X", byte)
        }
    }
    return result
}

// ログアウト時に、保存済みsessionのrefresh tokenを固定のrevocation endpointで失効させるtransport。
// 公式手順（token=<refresh_token>, token_type_hint=refresh_token, client_id）どおりにform encodeして1回だけPOSTし、
// 空のHTTP 200を成功とする。bodyは使わない。再試行はせず、失敗は呼び出し側が表示する
struct ChatGPTOAuthRevocationHTTPTransport {
    // OpenAIのdiscoveryが示すrevocation_endpoint。引数や設定から置き換える経路を作らない
    static let productionRevocationEndpoint = URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!
    static let productionDeadline: TimeInterval = 30
    // 成功応答は空のはずなので、小さい上限で受信を打ち切る
    static let maxResponseBodyLength = 4 * 1024

    private let endpoint: URL
    private let deadline: TimeInterval
    private let protocolClasses: [AnyClass]?

    init() {
        self.endpoint = Self.productionRevocationEndpoint
        self.deadline = Self.productionDeadline
        self.protocolClasses = nil
    }

    // URLSessionを使わない純粋なrequest生成。送信先は常に固定のrevocation endpoint
    static func makeProductionURLRequest(for session: ChatGPTStoredSession) throws -> URLRequest {
        try makeURLRequest(url: productionRevocationEndpoint, session: session, timeout: productionDeadline)
    }

    #if DEBUG
    static let syntheticEndpoint = URL(string: "melete-synthetic-oauth://revoke")!

    // テスト専用の初期化。独自スキームの合成endpoint以外は受け付けない
    init(testingSyntheticEndpoint endpoint: URL, protocolClasses: [AnyClass],
         deadlineForTesting: TimeInterval? = nil) throws {
        guard endpoint == Self.syntheticEndpoint,
              endpoint.scheme == ChatGPTOAuthTokenHTTPTransport.syntheticScheme,
              !protocolClasses.isEmpty else {
            throw ChatGPTOAuthRevocationError.invalidTestingConfiguration
        }
        if let deadline = deadlineForTesting {
            guard deadline.isFinite, deadline > 0, deadline <= Self.productionDeadline else {
                throw ChatGPTOAuthRevocationError.invalidTestingConfiguration
            }
        }
        self.endpoint = Self.syntheticEndpoint
        self.deadline = deadlineForTesting ?? Self.productionDeadline
        self.protocolClasses = protocolClasses
    }
    #endif

    /// 保存済みsessionのrefresh tokenを失効させる。取消は他の結果より優先してCancellationErrorにする
    func revoke(_ session: ChatGPTStoredSession) async throws {
        if Task.isCancelled {
            throw CancellationError()
        }
        let urlRequest = try Self.makeURLRequest(url: endpoint, session: session, timeout: deadline)
        do {
            _ = try await ChatGPTOAuthHTTPExchange.perform(
                urlRequest, expectedURL: endpoint, maxBodyLength: Self.maxResponseBodyLength, requiresJSON: false,
                deadline: deadline, urlLoadingTimeout: deadline, protocolClasses: protocolClasses, hooks: nil)
        } catch let error as ChatGPTOAuthTokenHTTPTransportError {
            throw Self.revocationError(for: error)
        }
    }

    private static func makeURLRequest(url: URL, session: ChatGPTStoredSession,
                                       timeout: TimeInterval) throws -> URLRequest {
        guard let token = chatGPTOAuthFormEncoded(session.refreshToken),
              let clientID = chatGPTOAuthFormEncoded(session.clientID) else {
            throw ChatGPTOAuthRevocationError.invalidRequest
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.httpShouldHandleCookies = false
        request.httpBody = Data("token=\(token)&token_type_hint=refresh_token&client_id=\(clientID)".utf8)
        return request
    }

    private static func revocationError(for error: ChatGPTOAuthTokenHTTPTransportError) -> ChatGPTOAuthRevocationError {
        switch error {
        case .redirectRejected: return .redirectRejected
        case .unexpectedStatus: return .unexpectedStatus
        case .invalidResponse: return .invalidResponse
        case .responseTooLarge: return .responseTooLarge
        case .timedOut: return .timedOut
        case .notImplemented, .invalidRequest, .invalidTestingConfiguration, .transportFailed: return .transportFailed
        }
    }
}
