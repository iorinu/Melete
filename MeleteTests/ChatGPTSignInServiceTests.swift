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
            private var tokenRequests = 0
            private var jwksRequests = 0
            private var revokeBodies: [Data] = []

            func reset() {
                lock.withLock {
                    token = Reply()
                    jwks = Reply()
                    revoke = Reply(contentType: nil)
                    tokenRequests = 0
                    jwksRequests = 0
                    revokeBodies = []
                }
            }

            func setToken(_ reply: Reply) { lock.withLock { token = reply } }
            func setJWKS(_ reply: Reply) { lock.withLock { jwks = reply } }
            func setRevoke(_ reply: Reply) { lock.withLock { revoke = reply } }

            func begin(host: String, body: Data) -> Reply {
                lock.withLock {
                    if host == "revoke" {
                        revokeBodies.append(body)
                        return revoke
                    }
                    if host == "token" {
                        tokenRequests += 1
                        return token
                    }
                    jwksRequests += 1
                    return jwks
                }
            }

            var tokenRequestCount: Int { lock.withLock { tokenRequests } }
            var jwksRequestCount: Int { lock.withLock { jwksRequests } }
            var observedRevokeBodies: [Data] { lock.withLock { revokeBodies } }
        }

        static let controller = Controller()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canInit(with task: URLSessionTask) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url,
                  url.scheme == ChatGPTOAuthTokenHTTPTransport.syntheticScheme,
                  let host = url.host, ["token", "jwks", "revoke"].contains(host) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            let reply = Self.controller.begin(host: host, body: Self.readBody(of: request))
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
        fixture: SyntheticRS256Fixture
    ) throws -> Harness {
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
            now: { fixedNow }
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

    // MARK: - 設定画面のmodel

    func testSettingsModelIsDisabledForIsolatedStoreWithoutTouchingStorage() {
        let model = ChatGPTConnectionSettingsModel.makeProduction(isolatedStoreActive: true, startupFailed: false)
        XCTAssertFalse(model.isEnabled)
        XCTAssertNotNil(model.disabledReason)
        model.refresh()
        model.signIn()
        XCTAssertNil(model.status, "無効なmodelは保存先を読まない")
        XCTAssertEqual(model.activity, .idle)
    }

    func testSettingsModelSignsInAndOutThroughService() async throws {
        let harness = try makeHarness(browser: .approve(), fixture: try SyntheticRS256Fixture())
        let model = ChatGPTConnectionSettingsModel(service: harness.service)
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
        XCTAssertEqual(model.message, "ログアウトしました。")
    }
}
