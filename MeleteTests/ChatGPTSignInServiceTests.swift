import XCTest
@testable import Melete

// Sign in with ChatGPTの初回登録サービスを、合成値だけで端から端まで検証する。
// flow（fake listener）→ 合成ブラウザ → callback → 合成token endpoint → 合成jwks endpoint → 本物のparser・verifier
// → メモリ上の合成store、の経路を通す。ログアウトは合成revocation endpointへの失効とstoreの削除を確かめる。実際のsocket・ブラウザ・ネットワーク・Keychainには触れない。
// ID tokenはSyntheticRS256Fixtureでメモリ上だけに生成した鍵で署名する
@MainActor
final class ChatGPTSignInServiceTests: XCTestCase {
    private let syntheticClientID = "synthetic_issued_client_signin_0123"
    private let syntheticCode = "SyntheticSignInCode0123456789"
    private let syntheticSubject = "synthetic-signin-subject-0001"
    private let otherSubject = "synthetic-signin-subject-0002"
    private let syntheticAccessToken = "synthetic-signin-access-token-0123456789"
    private let syntheticRefreshToken = "synthetic-signin-refresh-token-0123456789"
    private let directScope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    private let syntheticPort = 52345
    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        SignInSyntheticURLProtocol.controller.reset()
    }

    // MARK: - 合成endpoint

    // token・jwks・revokeの合成endpointだけに応答する。それ以外のURLは固定エラーで閉じ、外部へは送らない
    private final class SignInSyntheticURLProtocol: URLProtocol {
        struct Reply {
            var statusCode = 200
            var body = Data()
            // nilならContent-Typeを付けない（revokeの空応答を模す）
            var contentType: String? = "application/json"
        }

        final class Controller: @unchecked Sendable {
            private let lock = NSLock()
            private var token = Reply()
            private var jwks = Reply()
            private var revoke = Reply(contentType: nil)
            private var models = Reply()
            private var modelAuthorizations: [String] = []
            private var tokenRequests = 0
            private var jwksRequests = 0
            private var revokeBodies: [Data] = []
            private var tokenBodies: [Data] = []

            func reset() {
                lock.withLock {
                    token = Reply()
                    jwks = Reply()
                    revoke = Reply(contentType: nil)
                    models = Reply()
                    modelAuthorizations = []
                    tokenRequests = 0
                    jwksRequests = 0
                    revokeBodies = []
                    tokenBodies = []
                }
            }

            func setToken(_ reply: Reply) { lock.withLock { token = reply } }
            func setJWKS(_ reply: Reply) { lock.withLock { jwks = reply } }
            func setRevoke(_ reply: Reply) { lock.withLock { revoke = reply } }
            func setModels(_ reply: Reply) { lock.withLock { models = reply } }

            func beginModels(authorization: String) -> Reply {
                lock.withLock {
                    modelAuthorizations.append(authorization)
                    return models
                }
            }

            var observedModelAuthorizations: [String] { lock.withLock { modelAuthorizations } }

            func begin(host: String, body: Data) -> Reply {
                lock.withLock {
                    if host == "revoke" {
                        revokeBodies.append(body)
                        return revoke
                    }
                    if host == "token" {
                        tokenRequests += 1
                        tokenBodies.append(body)
                        return token
                    }
                    jwksRequests += 1
                    return jwks
                }
            }

            var tokenRequestCount: Int { lock.withLock { tokenRequests } }
            var jwksRequestCount: Int { lock.withLock { jwksRequests } }
            var observedRevokeBodies: [Data] { lock.withLock { revokeBodies } }
            var observedTokenBodies: [Data] { lock.withLock { tokenBodies } }
        }

        static let controller = Controller()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canInit(with task: URLSessionTask) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url,
                  url.scheme == ChatGPTOAuthTokenHTTPTransport.syntheticScheme,
                  let host = url.host, ["token", "jwks", "revoke", "models"].contains(host) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            let reply = host == "models"
                ? Self.controller.beginModels(authorization: request.value(forHTTPHeaderField: "Authorization") ?? "")
                : Self.controller.begin(host: host, body: Self.readBody(of: request))
            let headers = reply.contentType.map { ["Content-Type": $0] } ?? [:]
            let response = HTTPURLResponse(url: url, statusCode: reply.statusCode, httpVersion: "HTTP/1.1",
                                           headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        // URLSessionはhttpBodyをstreamへ移し替えることがあるので、両方から読む
        private static func readBody(of request: URLRequest) -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
            return data
        }
    }

    // MARK: - fake listener

    // flowから受け取ったsinkへ合成callbackを渡すだけのlistener。socketは開かない
    private final class SignInFakeListener: ChatGPTOAuthLoopbackListening, @unchecked Sendable {
        private let lock = NSLock()
        private let port: Int
        private var sink: ChatGPTOAuthLoopbackListener.CallbackSink?
        private var responseCompletion: ChatGPTOAuthLoginFlow.ResponseCompletionHandler?
        private var stops = 0

        init(port: Int) { self.port = port }

        func configure(sink: @escaping ChatGPTOAuthLoopbackListener.CallbackSink,
                       responseCompletion: @escaping ChatGPTOAuthLoginFlow.ResponseCompletionHandler) {
            lock.withLock {
                self.sink = sink
                self.responseCompletion = responseCompletion
            }
        }

        func start() async throws -> Int { port }
        func stop() async { lock.withLock { stops += 1 } }

        var stopCount: Int { lock.withLock { stops } }

        // 本物のlistenerがstate一致を確認した後と同じ形で配送し、応答の書き込み完了も通知する
        func deliver(_ callback: String) {
            let (sink, completion) = lock.withLock { (self.sink, self.responseCompletion) }
            sink?(ChatGPTOAuthLoopbackCallbackRequest(callback: callback))
            completion?(.flushed)
        }
    }

    // MARK: - fixture

    // 合成ブラウザの振る舞い。認可URLを受け取り、token endpointの応答を用意してcallbackを返す
    private enum BrowserBehavior {
        // 認可URLのnonceで署名したID tokenを返す（scope・subjectは差し替え可）
        case approve(scope: String? = nil, subject: String? = nil, nonceOverride: String? = nil)
        // 認可を拒否したcallbackを返す
        case deny
        // ブラウザを開けない
        case failToOpen
        // 何もしない（取消のテスト用）
        case ignore
    }

    // テスト中に手で進めるだけの時計（実時刻は使わない）
    private final class TestClock {
        var now: Date
        init(_ now: Date) { self.now = now }
        func advance(by seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    private struct Harness {
        let service: ChatGPTSignInService
        let store: ChatGPTInMemoryCredentialStore
        let listener: SignInFakeListener
        let browserCalls: () -> Int
    }

    private final class Counter {
        var value = 0
    }

    private func makeHarness(
        browser: BrowserBehavior,
        store: ChatGPTInMemoryCredentialStore = ChatGPTInMemoryCredentialStore(),
        clock: TestClock? = nil,
        fixture: SyntheticRS256Fixture
    ) throws -> Harness {
        let clock = clock ?? TestClock(fixedNow)
        let listener = SignInFakeListener(port: syntheticPort)
        let browserCount = Counter()
        let tokenTransport = try ChatGPTOAuthTokenHTTPTransport(
            testingSyntheticEndpoint: ChatGPTOAuthTokenHTTPTransport.syntheticEndpoint,
            protocolClasses: [SignInSyntheticURLProtocol.self], deadlineForTesting: 3)
        let jwksTransport = try ChatGPTOAuthJWKSHTTPTransport(
            testingSyntheticEndpoint: ChatGPTOAuthJWKSHTTPTransport.syntheticEndpoint,
            protocolClasses: [SignInSyntheticURLProtocol.self], deadlineForTesting: 3)
        let revocationTransport = try ChatGPTOAuthRevocationHTTPTransport(
            testingSyntheticEndpoint: ChatGPTOAuthRevocationHTTPTransport.syntheticEndpoint,
            protocolClasses: [SignInSyntheticURLProtocol.self], deadlineForTesting: 3)
        let modelListTransport = try ChatGPTModelListHTTPTransport(
            testingSyntheticEndpoint: ChatGPTModelListHTTPTransport.syntheticEndpoint,
            protocolClasses: [SignInSyntheticURLProtocol.self], deadlineForTesting: 3)
        SignInSyntheticURLProtocol.controller.setJWKS(.init(body: fixture.jwks))
        let fixedNow = self.fixedNow

        let service = ChatGPTSignInService(
            store: store,
            makeFlow: { hostID in
                ChatGPTOAuthLoginFlow(
                    agentHostID: hostID,
                    lifetime: 300,
                    makeListener: { _, sink, _, responseCompletion in
                        listener.configure(sink: sink, responseCompletion: responseCompletion)
                        return listener
                    },
                    // 期限・応答確定の上限はテスト中に来させない（取消されるまで待つ）
                    waitForDeadline: { _ in try await Task.sleep(for: .seconds(3600)) },
                    waitForResponseCompletion: { _ in try await Task.sleep(for: .seconds(3600)) },
                    now: { fixedNow },
                    uptime: { 1_000 }
                )
            },
            openBrowser: { [unowned self] url in
                browserCount.value += 1
                return self.respond(to: url, behavior: browser, listener: listener, fixture: fixture)
            },
            tokenTransport: tokenTransport,
            jwksTransport: jwksTransport,
            revocationTransport: revocationTransport,
            modelListTransport: modelListTransport,
            now: { clock.now }
        )
        return Harness(service: service, store: store, listener: listener, browserCalls: { browserCount.value })
    }

    private func respond(to url: URL, behavior: BrowserBehavior, listener: SignInFakeListener,
                         fixture: SyntheticRS256Fixture) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
        let state = value("state")
        let redirect = value("redirect_uri")
        switch behavior {
        case .failToOpen:
            return false
        case .ignore:
            return true
        case .deny:
            listener.deliver("\(redirect)?error=access_denied&state=\(state)")
            return true
        case .approve(let scope, let subject, let nonceOverride):
            let claims = SyntheticRS256Fixture.openAIClaims(
                nonce: nonceOverride ?? value("nonce"), audience: syntheticClientID,
                subject: subject ?? syntheticSubject, now: fixedNow)
            guard let idToken = try? fixture.sign(claims: claims) else { return false }
            SignInSyntheticURLProtocol.controller.setToken(.init(body: tokenJSON(idToken: idToken,
                                                                                 scope: scope ?? directScope)))
            listener.deliver("\(redirect)?code=\(syntheticCode)&state=\(state)&client_id=\(syntheticClientID)")
            return true
        }
    }

    private func tokenJSON(idToken: String, scope: String) -> Data {
        let object: [String: Any] = [
            "access_token": syntheticAccessToken, "refresh_token": syntheticRefreshToken, "id_token": idToken,
            "token_type": "Bearer", "expires_in": 3600, "scope": scope,
        ]
        return try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func assertSignInFails(
        _ harness: Harness,
        with expected: ChatGPTSignInError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await harness.service.signIn()
            XCTFail("sign-inが成功してはいけない", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ChatGPTSignInError, expected, file: file, line: line)
        }
    }

    // 保存済みのsessionを合成の検証済みcandidateから作る（subjectだけを指定）
    private func storedSession(subject: String) throws -> ChatGPTStoredSession {
        let body = tokenJSON(idToken: "c3ludGhldGlj.c2Vzc2lvbg.c2ln", scope: directScope)
        let candidate = try ChatGPTOAuthTokenResponseParser.parseUsingSyntheticIDTokenVerifierForTesting(
            statusCode: 200, body: body, expectedClientID: syntheticClientID,
            expectedNonce: "SyntheticStoredNonce0123456789-_abcdefghijk", jwks: Data("{}".utf8), now: fixedNow,
            verifyIDToken: { _, _, _, _, _ in ChatGPTOpenAIIDTokenVerificationResult(subject: subject) })
        return ChatGPTStoredSession(candidate: candidate)
    }

    // MARK: - 成功

    func testSignInStoresOnlyVerifiedSessionAndStopsListener() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        XCTAssertEqual(harness.service.connectionStatus(), .signedOut)

        let status = try await harness.service.signIn()

        XCTAssertEqual(status, .signedIn(accessTokenExpiresAt: fixedNow.addingTimeInterval(3600)))
        XCTAssertEqual(harness.service.connectionStatus(), status)
        let session = try XCTUnwrap(try harness.store.loadSession())
        XCTAssertEqual(session.subject, syntheticSubject)
        XCTAssertEqual(session.clientID, syntheticClientID)
        XCTAssertTrue(session.accessToken == syntheticAccessToken, "検証済み応答のaccess tokenを保存する")
        XCTAssertTrue(session.allowsDirectUse)
        XCTAssertEqual(harness.store.saveCount, 1)
        XCTAssertEqual(harness.browserCalls(), 1)
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.tokenRequestCount, 1)
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.jwksRequestCount, 1)
        XCTAssertEqual(harness.listener.stopCount, 1, "成功後はlistenerを止める")
        XCTAssertNotNil(harness.store.agentHostID, "host IDはinstallationごとに保存する")
    }

    func testSecondSignInWithSameAccountReusesHostIDAndReplacesSession() async throws {
        let store = ChatGPTInMemoryCredentialStore()
        let fixture = try SyntheticRS256Fixture()
        try await makeHarness(browser: .approve(), store: store, fixture: fixture).service.signIn()
        let hostID = store.agentHostID

        try await makeHarness(browser: .approve(), store: store, fixture: fixture).service.signIn()
        XCTAssertEqual(store.agentHostID, hostID, "host IDは作り直さない")
        XCTAssertEqual(store.saveCount, 2)
    }

    // MARK: - 保存しない経路

    func testIDTokenForAnotherNonceIsRejectedAndNothingIsStored() async throws {
        let harness = try makeHarness(
            browser: .approve(nonceOverride: "OtherSignInNonce0123456789-_abcdefghijklmno"),
            fixture: try SyntheticRS256Fixture())
        await assertSignInFails(harness, with: .tokenRejected(.idTokenRejected))
        XCTAssertNil(try harness.store.loadSession())
        XCTAssertEqual(harness.listener.stopCount, 1)
    }

    func testMissingDirectUseScopeIsRejectedAndNothingIsStored() async throws {
        let harness = try makeHarness(browser: .approve(scope: "openid profile email offline_access"),
                                      fixture: try SyntheticRS256Fixture())
        await assertSignInFails(harness, with: .tokenRejected(.directUseNotGranted))
        XCTAssertNil(try harness.store.loadSession())
    }

    func testJWKSWithoutSigningKeyIsRejected() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        // 署名に使った鍵とは別の鍵のJWKSを返す
        SignInSyntheticURLProtocol.controller.setJWKS(.init(body: try SyntheticRS256Fixture().jwks))
        await assertSignInFails(harness, with: .tokenRejected(.idTokenRejected))
        XCTAssertNil(try harness.store.loadSession())
    }

    func testJWKSFetchFailureStoresNothing() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        SignInSyntheticURLProtocol.controller.setJWKS(.init(statusCode: 500, body: Data("{}".utf8)))
        await assertSignInFails(harness, with: .signingKeysUnavailable(.unexpectedStatus))
        XCTAssertNil(try harness.store.loadSession())
    }

    func testDeniedAuthorizationSendsNoTokenRequest() async throws {
        let harness = try makeHarness(browser: .deny, fixture: try SyntheticRS256Fixture())
        await assertSignInFails(harness, with: .loginFailed(.callbackRejected))
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.tokenRequestCount, 0)
        XCTAssertNil(try harness.store.loadSession())
    }

    func testBrowserOpenFailureStopsListenerAndSendsNothing() async throws {
        let harness = try makeHarness(browser: .failToOpen, fixture: try SyntheticRS256Fixture())
        await assertSignInFails(harness, with: .browserOpenFailed)
        // cancel()後の停止は非同期に完了するので、上限つきで待つ
        for _ in 0..<200 where harness.listener.stopCount == 0 {
            await Task.yield()
        }
        XCTAssertEqual(harness.listener.stopCount, 1)
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.tokenRequestCount, 0)
    }

    func testDifferentAccountDoesNotReplaceStoredSession() async throws {
        let store = ChatGPTInMemoryCredentialStore()
        try store.saveSession(try storedSession(subject: otherSubject))
        let before = store.sessionData
        let harness = try makeHarness(browser: .approve(), store: store, fixture: try SyntheticRS256Fixture())

        await assertSignInFails(harness, with: .accountMismatch)
        XCTAssertEqual(store.sessionData, before, "別アカウントのsessionを置き換えない")
    }

    func testUnreadableStoredSessionStopsBeforeStartingFlow() async throws {
        let store = ChatGPTInMemoryCredentialStore()
        store.replaceSessionDataForTesting(Data("not-json".utf8))
        let harness = try makeHarness(browser: .approve(), store: store, fixture: try SyntheticRS256Fixture())

        await assertSignInFails(harness, with: .storage(.corruptedData))
        XCTAssertEqual(harness.browserCalls(), 0, "ブラウザを開かない")
        XCTAssertEqual(harness.service.connectionStatus(), .unavailable(.corruptedData))
    }

    func testSaveFailureReportsStorageErrorAndKeepsNothing() async throws {
        let store = ChatGPTInMemoryCredentialStore()
        store.failSaveWith = .protectedStorageUnavailable
        let harness = try makeHarness(browser: .approve(), store: store, fixture: try SyntheticRS256Fixture())

        await assertSignInFails(harness, with: .storage(.protectedStorageUnavailable))
        XCTAssertNil(try store.loadSession(), "keychainが使えなければ保存しない（別の場所へfallbackしない）")
    }

    // MARK: - 取消・多重実行

    func testCancelWhileWaitingForCallbackStoresNothingAndRejectsConcurrentSignIn() async throws {
        let harness = try makeHarness(browser: .ignore, fixture: try SyntheticRS256Fixture())
        let first = Task { @MainActor in try await harness.service.signIn() }
        // ブラウザが開かれる（=callback待ちに入る）まで上限つきで待つ
        for _ in 0..<500 where harness.browserCalls() == 0 {
            await Task.yield()
        }
        XCTAssertEqual(harness.browserCalls(), 1)

        await assertSignInFails(harness, with: .alreadyInProgress)

        harness.service.cancelSignIn()
        do {
            _ = try await first.value
            XCTFail("取消したsign-inが成功してはいけない")
        } catch {
            XCTAssertEqual(error as? ChatGPTSignInError, .loginFailed(.cancelled))
        }
        XCTAssertNil(try harness.store.loadSession())
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.tokenRequestCount, 0)
    }

    // MARK: - ログアウト

    func testSignOutRevokesRefreshTokenThenDeletesSessionAndKeepsHostID() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        try await harness.service.signIn()
        let hostID = harness.store.agentHostID

        let result = try await harness.service.signOut()

        XCTAssertEqual(result, .signedOut)
        let bodies = SignInSyntheticURLProtocol.controller.observedRevokeBodies
        XCTAssertEqual(bodies.count, 1, "失効は1回だけ送る")
        XCTAssertTrue(bodies.first == Data(
            "token=\(syntheticRefreshToken)&token_type_hint=refresh_token&client_id=\(syntheticClientID)".utf8),
            "保存済みsessionのrefresh tokenと発行済みclient_idだけを送る")
        XCTAssertNil(try harness.store.loadSession())
        XCTAssertEqual(harness.store.agentHostID, hostID, "host IDは消さない")
        XCTAssertEqual(harness.service.connectionStatus(), .signedOut)
    }

    func testSignOutDeletesLocallyEvenWhenRevocationFails() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        try await harness.service.signIn()
        SignInSyntheticURLProtocol.controller.setRevoke(.init(statusCode: 503, contentType: nil))

        let result = try await harness.service.signOut()

        XCTAssertEqual(result, .signedOutWithoutServerRevocation)
        XCTAssertNil(try harness.store.loadSession(), "失効に失敗してもこのMacの認証情報は削除する")
    }

    func testSignOutWithUnreadableSessionDeletesWithoutRevoking() async throws {
        let store = ChatGPTInMemoryCredentialStore()
        store.replaceSessionDataForTesting(Data("not-json".utf8))
        let harness = try makeHarness(browser: .ignore, store: store, fixture: try SyntheticRS256Fixture())

        let result = try await harness.service.signOut()

        XCTAssertEqual(result, .signedOutWithoutServerRevocation)
        XCTAssertNil(store.sessionData)
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.observedRevokeBodies.count, 0)
    }

    func testSignOutWithoutSessionSendsNothing() async throws {
        let harness = try makeHarness(browser: .ignore, fixture: try SyntheticRS256Fixture())
        let result = try await harness.service.signOut()
        XCTAssertEqual(result, .signedOut)
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.observedRevokeBodies.count, 0)
    }

    func testSignOutDeleteFailureIsReported() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        try await harness.service.signIn()
        harness.store.failDeleteWith = .operationFailed
        do {
            _ = try await harness.service.signOut()
            XCTFail("削除に失敗したらログアウト成功としない")
        } catch {
            XCTAssertEqual(error as? ChatGPTSignInError, .storage(.operationFailed))
        }
    }

    func testRevocationProductionRequestIsFixedFormPost() throws {
        let session = try storedSession(subject: syntheticSubject)
        let request = try ChatGPTOAuthRevocationHTTPTransport.makeProductionURLRequest(for: session)
        XCTAssertEqual(request.url?.absoluteString, "https://auth.openai.com/api/accounts/oauth/revoke")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    // MARK: - access tokenの更新

    private let refreshedAccessToken = "synthetic-refreshed-access-token-0123456789"
    private let refreshedRefreshToken = "synthetic-refreshed-refresh-token-0123456789"

    private func refreshJSON(
        scope: String? = nil,
        includeRefreshToken: Bool = true,
        extra: [String: Any] = [:]
    ) -> Data {
        var object: [String: Any] = [
            "access_token": refreshedAccessToken, "token_type": "Bearer", "expires_in": 3600,
            "scope": scope ?? directScope,
        ]
        if includeRefreshToken { object["refresh_token"] = refreshedRefreshToken }
        for (key, value) in extra { object[key] = value }
        return try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    // ログイン済みで、access tokenの期限まで残り200秒（更新の閾値より短い）の状態を作る
    private func signedInNearExpiry() async throws -> (Harness, TestClock) {
        let clock = TestClock(fixedNow)
        let harness = try makeHarness(browser: .approve(), clock: clock, fixture: try SyntheticRS256Fixture())
        try await harness.service.signIn()
        clock.advance(by: 3600 - 200)
        return (harness, clock)
    }

    func testFreshAccessTokenIsReturnedWithoutNetwork() async throws {
        let clock = TestClock(fixedNow)
        let harness = try makeHarness(browser: .approve(), clock: clock, fixture: try SyntheticRS256Fixture())
        try await harness.service.signIn()
        clock.advance(by: 3600 - ChatGPTSignInService.refreshMargin - 1)

        let credential = try await harness.service.currentAccessCredential()

        XCTAssertTrue(credential.accessToken == syntheticAccessToken)
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.tokenRequestCount, 1, "ログイン時の1回だけ")
    }

    func testNearExpiryRefreshesOnceAndStoresRotatedTokens() async throws {
        let (harness, clock) = try await signedInNearExpiry()
        SignInSyntheticURLProtocol.controller.setToken(.init(body: refreshJSON()))

        let credential = try await harness.service.currentAccessCredential()

        XCTAssertTrue(credential.accessToken == refreshedAccessToken)
        XCTAssertEqual(credential.expiresAt, clock.now.addingTimeInterval(3600))
        let bodies = SignInSyntheticURLProtocol.controller.observedTokenBodies
        XCTAssertEqual(bodies.count, 2)
        XCTAssertTrue(bodies.last == Data(("grant_type=refresh_token&client_id=\(syntheticClientID)"
            + "&refresh_token=\(syntheticRefreshToken)&resource=https%3A%2F%2Fapi.openai.com%2Fv1").utf8),
            "公式手順の4項目だけを送り、scopeは送らない")
        let stored = try XCTUnwrap(try harness.store.loadSession())
        XCTAssertTrue(stored.refreshToken == refreshedRefreshToken, "置き換え後のrefresh tokenを保存する")
        XCTAssertEqual(stored.subject, syntheticSubject, "アカウントは更新元のまま")
        XCTAssertEqual(stored.clientID, syntheticClientID)

        // 更新後は期限まで十分あるので、再び送らない
        _ = try await harness.service.currentAccessCredential()
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.tokenRequestCount, 2)
    }

    func testConcurrentCallsShareOneRefresh() async throws {
        let (harness, _) = try await signedInNearExpiry()
        SignInSyntheticURLProtocol.controller.setToken(.init(body: refreshJSON()))

        async let first = harness.service.currentAccessCredential()
        async let second = harness.service.currentAccessCredential()
        let results = try await [first, second]

        XCTAssertTrue(results.allSatisfy { $0.accessToken == refreshedAccessToken })
        XCTAssertEqual(SignInSyntheticURLProtocol.controller.tokenRequestCount, 2, "更新の送信は1回だけ")
    }

    func testRefreshResponseIDTokenIsIgnored() async throws {
        let (harness, _) = try await signedInNearExpiry()
        SignInSyntheticURLProtocol.controller.setToken(.init(body: refreshJSON(extra: ["id_token": "not-a-jwt"])))
        let credential = try await harness.service.currentAccessCredential()
        XCTAssertTrue(credential.accessToken == refreshedAccessToken)
        XCTAssertEqual(try harness.store.loadSession()?.subject, syntheticSubject)
    }

    func testRefreshFailuresKeepStoredSession() async throws {
        let cases: [(String, SignInSyntheticURLProtocol.Reply, ChatGPTSignInError)] = [
            ("direct scopeなし", .init(body: refreshJSON(scope: "openid offline_access")),
             .refreshRejected(.directUseNotGranted)),
            ("refresh_tokenなし", .init(body: refreshJSON(includeRefreshToken: false)), .refreshRejected(.invalidField)),
            ("HTTP 400", .init(statusCode: 400, body: Data("{}".utf8)), .refreshRequiresSignIn),
            ("HTTP 401", .init(statusCode: 401, body: Data("{}".utf8)), .refreshRequiresSignIn),
            ("HTTP 503", .init(statusCode: 503, body: Data("{}".utf8)), .refreshFailed(.unexpectedStatus)),
        ]
        for (label, reply, expected) in cases {
            let (harness, _) = try await signedInNearExpiry()
            let before = harness.store.sessionData
            SignInSyntheticURLProtocol.controller.setToken(reply)
            do {
                _ = try await harness.service.currentAccessCredential()
                XCTFail("\(label): 更新に成功してはいけない")
            } catch {
                XCTAssertEqual(error as? ChatGPTSignInError, expected, label)
            }
            XCTAssertEqual(harness.store.sessionData, before, "\(label): 保存済みのsessionを変えない")
        }
    }

    func testAccessCredentialRequiresSignIn() async throws {
        let harness = try makeHarness(browser: .ignore, fixture: try SyntheticRS256Fixture())
        do {
            _ = try await harness.service.currentAccessCredential()
            XCTFail("ログインしていなければ返さない")
        } catch {
            XCTAssertEqual(error as? ChatGPTSignInError, .notSignedIn)
        }
    }

    func testRefreshProductionRequestIsFixedFormPost() throws {
        let request = try ChatGPTOAuthTokenHTTPTransport.makeProductionRefreshURLRequest(
            for: try storedSession(subject: syntheticSubject))
        XCTAssertEqual(request.url?.absoluteString, "https://auth.openai.com/api/accounts/oauth/token")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    // MARK: - モデル一覧

    private func modelsJSON(_ models: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["models": models], options: [.sortedKeys])
    }

    private let listedModels: [[String: Any]] = [
        ["slug": "synthetic-model-a", "display_name": "Synthetic A", "visibility": "list"],
        ["slug": "synthetic-model-hidden", "display_name": "Hidden", "visibility": "hide"],
        ["slug": "synthetic-model-b", "visibility": "list"],
    ]

    func testAvailableModelsSendsOnlyAccessTokenAndListsVisibleModels() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        try await harness.service.signIn()
        SignInSyntheticURLProtocol.controller.setModels(.init(body: modelsJSON(listedModels)))

        let options = try await harness.service.availableModels()

        XCTAssertEqual(options, [ChatGPTModelOption(slug: "synthetic-model-a", displayName: "Synthetic A"),
                                 ChatGPTModelOption(slug: "synthetic-model-b", displayName: "synthetic-model-b")])
        XCTAssertTrue(SignInSyntheticURLProtocol.controller.observedModelAuthorizations
            == ["Bearer \(syntheticAccessToken)"], "保存済みのaccess tokenだけを送る")
    }

    func testAvailableModelsRequiresSignIn() async throws {
        let harness = try makeHarness(browser: .ignore, fixture: try SyntheticRS256Fixture())
        do {
            _ = try await harness.service.availableModels()
            XCTFail("ログインしていなければ取得しない")
        } catch {
            XCTAssertEqual(error as? ChatGPTSignInError, .notSignedIn)
        }
        XCTAssertTrue(SignInSyntheticURLProtocol.controller.observedModelAuthorizations.isEmpty)
    }

    // MARK: - 設定画面のmodel

    private func waitUntilIdle(_ model: ChatGPTConnectionSettingsModel) async throws {
        for _ in 0..<500 where model.activity != .idle || model.isLoadingModels {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testSettingsModelSelectsModelAndExposesChatConfigurationOnlyWhenReady() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        SignInSyntheticURLProtocol.controller.setModels(.init(body: modelsJSON(listedModels)))
        let suiteName = "MeleteTests.ChatGPTSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = ChatGPTConnectionSettingsModel(service: harness.service, defaults: defaults)
        model.refresh()
        XCTAssertNil(model.chatConfiguration, "未接続ならデモ")

        model.signIn()
        try await waitUntilIdle(model)
        XCTAssertEqual(model.modelOptions.map(\.slug), ["synthetic-model-a", "synthetic-model-b"],
                       "ログイン後に一覧を取得する")
        XCTAssertNil(model.chatConfiguration, "モデルを選ぶまでは実際のAIを使わない")

        model.selectedModelSlug = "synthetic-model-b"
        XCTAssertEqual(defaults.string(forKey: ChatGPTConnectionSettingsModel.selectedModelDefaultsKey),
                       "synthetic-model-b")
        XCTAssertNil(model.chatConfiguration, "送る内容に同意するまでは実際のAIを使わない")
        XCTAssertTrue(model.needsDataSharingConsent)

        model.grantDataSharingConsent()
        XCTAssertEqual(defaults.integer(forKey: ChatGPTConnectionSettingsModel.dataSharingConsentVersionDefaultsKey),
                       ChatGPTConnectionSettingsModel.currentDataSharingConsentVersion, "今の説明の版を保存する")
        XCTAssertFalse(model.needsDataSharingConsent)
        XCTAssertEqual(model.chatConfiguration?.model, "synthetic-model-b")

        // 一覧から消えたモデルの選択は外す
        SignInSyntheticURLProtocol.controller.setModels(.init(body: modelsJSON([listedModels[0]])))
        model.loadModels()
        try await waitUntilIdle(model)
        XCTAssertNil(model.selectedModelSlug)
        XCTAssertNil(defaults.string(forKey: ChatGPTConnectionSettingsModel.selectedModelDefaultsKey))
        XCTAssertNil(model.chatConfiguration)

        // ログアウトしたら実際のAIは使わない
        model.selectedModelSlug = "synthetic-model-a"
        model.signOut()
        try await waitUntilIdle(model)
        XCTAssertNil(model.chatConfiguration)
    }

    func testDataSharingConsentPersistsAndCanBeRevoked() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        SignInSyntheticURLProtocol.controller.setModels(.init(body: modelsJSON(listedModels)))
        let suiteName = "MeleteTests.ChatGPTSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = ChatGPTConnectionSettingsModel(service: harness.service, defaults: defaults)
        model.refresh()
        XCTAssertFalse(model.hasDataSharingConsent, "初期状態は未同意")
        XCTAssertFalse(model.needsDataSharingConsent, "未接続なら同意を求めない（デモを出す）")

        model.signIn()
        try await waitUntilIdle(model)
        model.selectedModelSlug = "synthetic-model-a"
        model.grantDataSharingConsent()
        XCTAssertNotNil(model.chatConfiguration)

        // 保存した同意は、作り直したmodelでも引き継ぐ
        let reloaded = ChatGPTConnectionSettingsModel(service: harness.service, defaults: defaults)
        XCTAssertTrue(reloaded.hasDataSharingConsent)

        model.revokeDataSharingConsent()
        XCTAssertFalse(model.hasDataSharingConsent)
        XCTAssertNil(defaults.object(forKey: ChatGPTConnectionSettingsModel.dataSharingConsentVersionDefaultsKey))
        XCTAssertNil(model.chatConfiguration, "取り消したら実際のAIを使わない")
        XCTAssertTrue(model.needsDataSharingConsent, "取り消したら次はもう一度同意を求める")
        XCTAssertFalse(model.hasOutdatedDataSharingConsent, "取り消した後は「送る内容が変わった」ではない")
    }

    // 送る内容を変える前の同意（版を持たない真偽値、または古い版）では送らず、変わったことを示して同意を取り直す
    func testOutdatedDataSharingConsentRequiresConsentAgain() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        SignInSyntheticURLProtocol.controller.setModels(.init(body: modelsJSON(listedModels)))
        for (label, setOld) in [
            ("版を持たない以前の同意", { (defaults: UserDefaults) in defaults.set(true, forKey: ChatGPTConnectionSettingsModel.legacyDataSharingConsentDefaultsKey) }),
            ("古い版の同意", { (defaults: UserDefaults) in defaults.set(1, forKey: ChatGPTConnectionSettingsModel.dataSharingConsentVersionDefaultsKey) }),
            // 返答の言語（表示言語）を送る前の版。送る内容が変わったので同意を取り直す
            ("返答の言語を送る前の版（5）の同意", { (defaults: UserDefaults) in defaults.set(5, forKey: ChatGPTConnectionSettingsModel.dataSharingConsentVersionDefaultsKey) }),
            // メニューバーのパネルと音声入力の説明を足す前の同意（直前の版）でも、説明を読んでもらうまで送らない
            ("直前の版の同意", { (defaults: UserDefaults) in
                defaults.set(ChatGPTConnectionSettingsModel.currentDataSharingConsentVersion - 1,
                             forKey: ChatGPTConnectionSettingsModel.dataSharingConsentVersionDefaultsKey)
            }),
        ] {
            let suiteName = "MeleteTests.ChatGPTSettings.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            setOld(defaults)
            let model = ChatGPTConnectionSettingsModel(service: harness.service, defaults: defaults)
            XCTAssertFalse(model.hasDataSharingConsent, label)
            XCTAssertTrue(model.hasOutdatedDataSharingConsent, label)

            model.refresh()
            if !model.isSignedIn {
                model.signIn()
                try await waitUntilIdle(model)
            }
            model.selectedModelSlug = "synthetic-model-a"
            XCTAssertNil(model.chatConfiguration, "\(label): 古い同意では実際のAIへ送らない")
            XCTAssertTrue(model.needsDataSharingConsent, label)

            model.grantDataSharingConsent()
            XCTAssertTrue(model.hasDataSharingConsent, label)
            XCTAssertFalse(model.hasOutdatedDataSharingConsent, label)
            XCTAssertNil(defaults.object(forKey: ChatGPTConnectionSettingsModel.legacyDataSharingConsentDefaultsKey), "\(label): 以前の印は消す")
            XCTAssertNotNil(model.chatConfiguration, label)
        }
    }

    func testSettingsModelIsDisabledForIsolatedStoreWithoutTouchingStorage() {
        let model = ChatGPTConnectionSettingsModel.makeProduction(isolatedStoreActive: true, startupFailed: false)
        XCTAssertFalse(model.isEnabled)
        XCTAssertNotNil(model.disabledReason)
        model.refresh()
        model.signIn()
        XCTAssertNil(model.status, "無効なmodelは保存先を読まない")
        XCTAssertEqual(model.activity, .idle)
        model.grantDataSharingConsent()
        XCTAssertFalse(model.hasDataSharingConsent, "無効なmodelでは同意を保存しない")
        XCTAssertFalse(model.needsDataSharingConsent)
    }

    func testSettingsModelSignsInAndOutThroughService() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        let suiteName = "MeleteTests.ChatGPTSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = ChatGPTConnectionSettingsModel(service: harness.service, defaults: defaults)
        model.refresh()
        XCTAssertEqual(model.status, .signedOut)

        model.signIn()
        XCTAssertEqual(model.activity, .signingIn)
        for _ in 0..<500 where model.activity != .idle {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.status, .signedIn(accessTokenExpiresAt: fixedNow.addingTimeInterval(3600)))
        XCTAssertNil(model.message)

        model.signOut()
        for _ in 0..<500 where model.activity != .idle {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.status, .signedOut)
        XCTAssertEqual(model.message, L10n.string("ai.signOut.done"))
    }
}
