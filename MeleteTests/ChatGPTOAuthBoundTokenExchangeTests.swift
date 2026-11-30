import XCTest
@testable import Melete

// 「認可試行 → token exchange → 固定jwks_uriのJWKS → token response検証」が結び付いていることを検証する。
// 2つの試行A・B（nonce・client_idが異なる）を作り、Aのrequestを送った応答はAの照合値でだけ検証されること、
// Bの値で発行されたID tokenはAの応答として受理されないことを確かめる。
// JWKSはtransportの取得経路だけで信頼済みの型になり、redirect・200以外・JSON以外・上限超過は拒否されることも確かめる。
// 送信は独自スキームの合成endpointとtest専用URLProtocolだけで行い、実endpoint・ネットワークには触れない。
// RS256の鍵はSyntheticRS256Fixtureでメモリ上だけに生成し、Keychain・diskには保存しない。値はすべてテスト専用の合成固定値。
@MainActor
final class ChatGPTOAuthBoundTokenExchangeTests: XCTestCase {
    // 試行A・Bの合成固定値（それぞれ43文字のunreserved文字）
    private let stateA = "BoundExchangeStateA0123456789-_abcdefghijkl"
    private let nonceA = "BoundExchangeNonceA0123456789-_mnopqrstuvwx"
    private let verifierA = "BoundExchangeVerifierA0123456789-._~abcdefg"
    private let stateB = "BoundExchangeStateB0123456789-_abcdefghijkl"
    private let nonceB = "BoundExchangeNonceB0123456789-_mnopqrstuvwx"
    private let verifierB = "BoundExchangeVerifierB0123456789-._~abcdefg"
    private let clientIDA = "synthetic_issued_client_bound_A_0123"
    private let clientIDB = "synthetic_issued_client_bound_B_0123"

    private let syntheticHostID = "urn:uuid:11111111-2222-4333-8444-555555555555"
    private let syntheticRedirect = "http://127.0.0.1:49152/auth/callback"
    private let syntheticCode = "SyntheticBoundExchangeCode0123456789"
    private let syntheticAccessToken = "synthetic-bound-access-token-0123456789"
    private let syntheticRefreshToken = "synthetic-bound-refresh-token-0123456789"
    private let syntheticIDToken = "c3ludGhldGlj.Ym91bmQ.c2lnbmF0dXJl"
    private let syntheticSubject = "synthetic-bound-subject-0001"
    private let syntheticScope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    private let keyID = "synthetic-bound-kid-0001"
    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        BoundSyntheticTokenURLProtocol.controller.reset(body: Data())
        BoundSyntheticTokenURLProtocol.controller.resetJWKS(.init())
    }

    // MARK: - test専用URLProtocol

    // 合成endpoint（melete-synthetic-oauth://token と ://jwks）だけに応答するtest専用URLProtocol。
    // tokenは決めたbodyを200で返し、jwksはscriptどおりに返す。
    // それ以外のURLは応答を作らず固定エラーで閉じ、通常のHTTPスタックへは流さない
    private final class BoundSyntheticTokenURLProtocol: URLProtocol {
        struct JWKSScript {
            var statusCode = 200
            var headerFields: [String: String] = ["Content-Type": "application/json"]
            var body = Data()
            // 値があればbodyの代わりにこのLocationへのredirectを返す
            var redirectLocation: String?
        }

        struct ObservedJWKSRequest {
            let method: String?
            let headers: [String: String]
            let body: Data
        }

        final class Controller: @unchecked Sendable {
            private let lock = NSLock()
            private var body = Data()
            private var sentBodies: [Data] = []
            private var jwksScript = JWKSScript()
            private var jwksRequests: [ObservedJWKSRequest] = []

            func reset(body: Data) {
                lock.withLock {
                    self.body = body
                    sentBodies = []
                }
            }

            func resetJWKS(_ script: JWKSScript) {
                lock.withLock {
                    jwksScript = script
                    jwksRequests = []
                }
            }

            func beginJWKS(_ observed: ObservedJWKSRequest) -> JWKSScript {
                lock.withLock {
                    jwksRequests.append(observed)
                    return jwksScript
                }
            }

            var observedJWKSRequests: [ObservedJWKSRequest] { lock.withLock { jwksRequests } }

            func begin(sentBody: Data) -> Data {
                lock.withLock {
                    sentBodies.append(sentBody)
                    return body
                }
            }

            var observedBodies: [Data] { lock.withLock { sentBodies } }
        }

        static let controller = Controller()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canInit(with task: URLSessionTask) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url,
                  url.scheme == ChatGPTOAuthTokenHTTPTransport.syntheticScheme,
                  url.host == "token" || url.host == "jwks" else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            if url.host == "jwks" {
                respondJWKS(url: url)
                return
            }
            let body = Self.controller.begin(sentBody: Self.readBody(of: request))
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        private func respondJWKS(url: URL) {
            let script = Self.controller.beginJWKS(ObservedJWKSRequest(
                method: request.httpMethod,
                headers: request.allHTTPHeaderFields ?? [:],
                body: Self.readBody(of: request)))
            if let location = script.redirectLocation {
                let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                               headerFields: ["Location": location])!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: location)!),
                                    redirectResponse: response)
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: script.statusCode, httpVersion: "HTTP/1.1",
                                           headerFields: script.headerFields)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: script.body)
            client?.urlProtocolDidFinishLoading(self)
        }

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

    // MARK: - fixture

    // 合成の乱数で試行を作り、合成callbackを1回渡してbound valueを得る（本物の試行の経路を通す）
    private func makeBound(state: String, nonce: String, verifier: String, clientID: String) throws
        -> ChatGPTOAuthAttempt.BoundTokenRequest {
        let secrets = ChatGPTOAuthAuthorizationSecrets(state: state, nonce: nonce, codeVerifier: verifier)
        let attempt = try ChatGPTOAuthAttempt(
            agentHostID: syntheticHostID,
            redirectURI: URL(string: syntheticRedirect)!,
            lifetime: 300,
            authorizationBuilder: ChatGPTOAuthAuthorizationRequestBuilder(makeSecrets: { secrets }),
            now: { [fixedNow] in fixedNow }
        )
        return try attempt.consumeBoundCallback(
            "\(syntheticRedirect)?code=\(syntheticCode)&state=\(state)&client_id=\(clientID)")
    }

    private func makeBoundA() throws -> ChatGPTOAuthAttempt.BoundTokenRequest {
        try makeBound(state: stateA, nonce: nonceA, verifier: verifierA, clientID: clientIDA)
    }

    private func makeBoundB() throws -> ChatGPTOAuthAttempt.BoundTokenRequest {
        try makeBound(state: stateB, nonce: nonceB, verifier: verifierB, clientID: clientIDB)
    }

    private func makeTransport() throws -> ChatGPTOAuthTokenHTTPTransport {
        try ChatGPTOAuthTokenHTTPTransport(
            testingSyntheticEndpoint: ChatGPTOAuthTokenHTTPTransport.syntheticEndpoint,
            protocolClasses: [BoundSyntheticTokenURLProtocol.self],
            deadlineForTesting: 3
        )
    }

    private func makeJWKSTransport() throws -> ChatGPTOAuthJWKSHTTPTransport {
        try ChatGPTOAuthJWKSHTTPTransport(
            testingSyntheticEndpoint: ChatGPTOAuthJWKSHTTPTransport.syntheticEndpoint,
            protocolClasses: [BoundSyntheticTokenURLProtocol.self],
            deadlineForTesting: 3
        )
    }

    // 合成のjwks endpointから、transportの取得経路でだけ信頼済みJWKSを得る
    private func fetchTrustedJWKS(_ jwks: Data) async throws -> ChatGPTOAuthTrustedJWKS {
        BoundSyntheticTokenURLProtocol.controller.resetJWKS(.init(body: jwks))
        return try await makeJWKSTransport().fetch()
    }

    private func tokenJSON(idToken: String) -> Data {
        let object: [String: Any] = [
            "access_token": syntheticAccessToken,
            "refresh_token": syntheticRefreshToken,
            "id_token": idToken,
            "token_type": "Bearer",
            "expires_in": 3600,
            "scope": syntheticScope,
        ]
        return try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    // 合成endpointへAのrequestを送り、Aの照合文脈と結び付いた応答を受け取る
    private func exchange(
        _ bound: ChatGPTOAuthAttempt.BoundTokenRequest,
        respondingWith body: Data
    ) async throws -> ChatGPTOAuthBoundUnverifiedTokenResponse {
        BoundSyntheticTokenURLProtocol.controller.reset(body: body)
        return try await makeTransport().exchange(bound)
    }

    // 合成closureへ渡った照合値を記録する
    private final class Recorder {
        var clientIDs: [String] = []
        var nonces: [String] = []
    }

    // MARK: - 合成verifier: 照合値の受け渡し

    func testExchangeSendsBoundRequestAndCarriesSameAttemptContextIntoVerification() async throws {
        let boundA = try makeBoundA()
        _ = try makeBoundB()  // 別の試行が並んで存在しても影響しないこと
        let exchanged = try await exchange(boundA, respondingWith: tokenJSON(idToken: syntheticIDToken))

        XCTAssertEqual(BoundSyntheticTokenURLProtocol.controller.observedBodies, [boundA.tokenRequest.body],
                       "Aのrequestだけを1回送る")

        let recorder = Recorder()
        let candidate = try ChatGPTOAuthTokenResponseParser.parseUsingSyntheticIDTokenVerifierForTesting(
            exchanged, jwks: Data("{}".utf8), now: fixedNow,
            verifyIDToken: { _, _, clientID, nonce, _ in
                recorder.clientIDs.append(clientID)
                recorder.nonces.append(nonce)
                return ChatGPTOpenAIIDTokenVerificationResult(subject: self.syntheticSubject)
            })

        XCTAssertEqual(recorder.clientIDs, [clientIDA], "audの照合にはAのclient_idだけを使う")
        XCTAssertEqual(recorder.nonces, [nonceA], "nonceの照合にはAのnonceだけを使う")
        XCTAssertEqual(candidate.clientID, clientIDA, "candidateのclient_idも同じ試行の値")
        XCTAssertEqual(candidate.subject, syntheticSubject)
    }

    func testBoundResponseDescriptionsRedactContextAndBody() async throws {
        let exchanged = try await exchange(try makeBoundA(), respondingWith: tokenJSON(idToken: syntheticIDToken))
        var dumped = ""
        dump(exchanged, to: &dumped)
        let rendered = [String(describing: exchanged), String(reflecting: exchanged), dumped]
        for text in rendered {
            for secret in [nonceA, clientIDA, syntheticAccessToken, syntheticRefreshToken] {
                XCTAssertFalse(text.contains(secret), "bound responseの表示に秘密値・識別子が含まれている")
            }
        }
    }

    // MARK: - 本番の入口 + 実RS256署名

    func testProductionEntryAcceptsIDTokenIssuedForTheSameAttempt() async throws {
        let fixture = try makeRS256Fixture()
        let idToken = try signIDToken(claims: claims(nonce: nonceA, audience: clientIDA), fixture: fixture)
        let exchanged = try await exchange(try makeBoundA(), respondingWith: tokenJSON(idToken: idToken))

        let jwks = try await fetchTrustedJWKS(fixture.jwks)
        let candidate = try ChatGPTOAuthTokenResponseParser.parse(exchanged, jwks: jwks, now: fixedNow)
        XCTAssertEqual(candidate.clientID, clientIDA)
        XCTAssertEqual(candidate.subject, syntheticSubject)
        XCTAssertTrue(candidate.grantedScopes.contains(ChatGPTOAuthTokenResponseParser.directUseScope))
    }

    func testProductionEntryRejectsIDTokenIssuedForAnotherAttempt() async throws {
        let fixture = try makeRS256Fixture()
        let jwks = try await fetchTrustedJWKS(fixture.jwks)
        let cases: [(String, [String: Any])] = [
            ("Bのnonce", claims(nonce: nonceB, audience: clientIDA)),
            ("Bのclient_id", claims(nonce: nonceA, audience: clientIDB)),
            ("Bのnonceとclient_id", claims(nonce: nonceB, audience: clientIDB)),
        ]
        for (label, claims) in cases {
            let idToken = try signIDToken(claims: claims, fixture: fixture)
            // Aのrequestを送った応答に、Bの値で発行されたID tokenが入っている
            let exchanged = try await exchange(try makeBoundA(), respondingWith: tokenJSON(idToken: idToken))
            XCTAssertThrowsError(try ChatGPTOAuthTokenResponseParser.parse(exchanged, jwks: jwks, now: fixedNow),
                                 label) { error in
                XCTAssertEqual(error as? ChatGPTOAuthTokenResponseError, .idTokenRejected, label)
            }
        }
    }

    // 同じ試行の応答でも、署名鍵を含まない（別の鍵の）JWKSでは受理しない
    func testProductionEntryRejectsWhenFetchedJWKSDoesNotContainSigningKey() async throws {
        let signing = try makeRS256Fixture()
        let unrelated = try makeRS256Fixture()
        let idToken = try signIDToken(claims: claims(nonce: nonceA, audience: clientIDA), fixture: signing)
        let exchanged = try await exchange(try makeBoundA(), respondingWith: tokenJSON(idToken: idToken))
        let jwks = try await fetchTrustedJWKS(unrelated.jwks)
        XCTAssertThrowsError(try ChatGPTOAuthTokenResponseParser.parse(exchanged, jwks: jwks, now: fixedNow)) { error in
            XCTAssertEqual(error as? ChatGPTOAuthTokenResponseError, .idTokenRejected)
        }
    }

    // MARK: - JWKS取得

    func testJWKSProductionRequestIsFixedGETWithoutCredentials() {
        let request = ChatGPTOAuthJWKSHTTPTransport.makeProductionURLRequest()
        XCTAssertEqual(request.url?.absoluteString, "https://auth.openai.com/.well-known/jwks.json")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
    }

    func testJWKSFetchSendsOneGETAndReturnsBodyUnchanged() async throws {
        let body = Data(#"{"keys":[]}"#.utf8)
        let jwks = try await fetchTrustedJWKS(body)
        XCTAssertEqual(jwks.data, body)
        let observed = BoundSyntheticTokenURLProtocol.controller.observedJWKSRequests
        XCTAssertEqual(observed.count, 1)
        XCTAssertEqual(observed.first?.method, "GET")
        XCTAssertEqual(observed.first?.body, Data())
        let headers = Dictionary(uniqueKeysWithValues: (observed.first?.headers ?? [:]).map { ($0.key.lowercased(), $0.value) })
        XCTAssertNil(headers["authorization"])
        XCTAssertNil(headers["cookie"])
    }

    func testJWKSFetchRejectsUnexpectedResponses() async throws {
        let oversized = Data(repeating: 0x20, count: ChatGPTOAuthJWKSHTTPTransport.maxResponseBodyLength + 1)
        let cases: [(String, BoundSyntheticTokenURLProtocol.JWKSScript, ChatGPTOAuthJWKSHTTPTransportError)] = [
            ("redirect", .init(redirectLocation: "melete-synthetic-oauth://elsewhere"), .redirectRejected),
            ("200以外", .init(statusCode: 500, body: Data("{}".utf8)), .unexpectedStatus),
            ("JSON以外", .init(headerFields: ["Content-Type": "text/html"], body: Data("{}".utf8)), .invalidResponse),
            ("圧縮", .init(headerFields: ["Content-Type": "application/json", "Content-Encoding": "gzip"],
                         body: Data("{}".utf8)), .invalidResponse),
            ("上限超過", .init(body: oversized), .responseTooLarge),
        ]
        for (label, script, expected) in cases {
            BoundSyntheticTokenURLProtocol.controller.resetJWKS(script)
            do {
                _ = try await makeJWKSTransport().fetch()
                XCTFail("\(label): 信頼済みJWKSを作ってはいけない")
            } catch {
                XCTAssertEqual(error as? ChatGPTOAuthJWKSHTTPTransportError, expected, label)
            }
        }
    }

    func testJWKSTestingInitializerAcceptsOnlySyntheticEndpoint() {
        let rejected = [ChatGPTOAuthJWKSHTTPTransport.productionJWKSEndpoint,
                        ChatGPTOAuthTokenHTTPTransport.syntheticEndpoint]
        for endpoint in rejected {
            XCTAssertThrowsError(try ChatGPTOAuthJWKSHTTPTransport(
                testingSyntheticEndpoint: endpoint, protocolClasses: [BoundSyntheticTokenURLProtocol.self])) { error in
                XCTAssertEqual(error as? ChatGPTOAuthJWKSHTTPTransportError, .invalidTestingConfiguration)
            }
        }
        XCTAssertThrowsError(try ChatGPTOAuthJWKSHTTPTransport(
            testingSyntheticEndpoint: ChatGPTOAuthJWKSHTTPTransport.syntheticEndpoint, protocolClasses: [])) { error in
            XCTAssertEqual(error as? ChatGPTOAuthJWKSHTTPTransportError, .invalidTestingConfiguration)
        }
    }

    func testJWKSFetchIsNotStartedWhenAlreadyCancelled() async throws {
        let transport = try makeJWKSTransport()
        let task = Task { () -> Error? in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await transport.fetch()
                return nil
            } catch {
                return error
            }
        }
        let error = await task.value
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(BoundSyntheticTokenURLProtocol.controller.observedJWKSRequests.count, 0, "取消済みなら接続しない")
    }

    // MARK: - RS256 fixture（メモリ上だけ）

    private func makeRS256Fixture() throws -> SyntheticRS256Fixture {
        try SyntheticRS256Fixture(keyID: keyID)
    }

    private func claims(nonce: String, audience: String) -> [String: Any] {
        SyntheticRS256Fixture.openAIClaims(nonce: nonce, audience: audience, subject: syntheticSubject, now: fixedNow)
    }

    private func signIDToken(claims: [String: Any], fixture: SyntheticRS256Fixture) throws -> String {
        try fixture.sign(claims: claims)
    }
}
