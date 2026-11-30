import Security
import XCTest
@testable import Melete

// 認証情報の保存境界を検証する。本物のKeychainには触れない:
// Keychain storeは「組み立てるqueryの内容」と「テスト中は操作前に拒否すること」だけを確かめ、
// 保存・読み戻しの検査はメモリ上の合成storeと保存形式（codec）で確かめる。値はすべて合成固定値
final class ChatGPTCredentialStoreTests: XCTestCase {
    private let syntheticClientID = "synthetic_issued_client_store_0123"
    private let syntheticSubject = "synthetic-store-subject-0001"
    private let syntheticAccessToken = "synthetic-store-access-token-0123456789"
    private let syntheticRefreshToken = "synthetic-store-refresh-token-0123456789"
    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
    private let syntheticBundleID = "jp.iorinu.Melete.synthetic-tests"

    // 合成の検証済みcandidateからsessionを作る（ID token検証は合成closure）
    private func makeSession(scope: String = "openid offline_access chatgpt.tokens.use.direct") throws -> ChatGPTStoredSession {
        let object: [String: Any] = [
            "access_token": syntheticAccessToken, "refresh_token": syntheticRefreshToken,
            "id_token": "c3ludGhldGlj.c3RvcmU.c2ln", "token_type": "Bearer", "expires_in": 3600, "scope": scope,
        ]
        let body = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let candidate = try ChatGPTOAuthTokenResponseParser.parseUsingSyntheticIDTokenVerifierForTesting(
            statusCode: 200, body: body, expectedClientID: syntheticClientID,
            expectedNonce: "SyntheticStoreNonce0123456789-_abcdefghijkl", jwks: Data("{}".utf8), now: fixedNow,
            verifyIDToken: { [syntheticSubject] _, _, _, _, _ in
                ChatGPTOpenAIIDTokenVerificationResult(subject: syntheticSubject)
            })
        return ChatGPTStoredSession(candidate: candidate)
    }

    private func payload(_ overrides: [String: Any] = [:], removing: [String] = []) throws -> Data {
        var object: [String: Any] = [
            "version": 1, "accessToken": syntheticAccessToken, "refreshToken": syntheticRefreshToken,
            "subject": syntheticSubject, "clientID": syntheticClientID, "expiresAt": 1_800_003_600.0,
            "grantedScopes": ["openid", "chatgpt.tokens.use.direct"],
        ]
        for (key, value) in overrides { object[key] = value }
        for key in removing { object.removeValue(forKey: key) }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    // MARK: - Keychain query

    func testKeychainQueriesUseLoginKeychainWithoutSync() {
        let service = ChatGPTKeychainCredentialStore.serviceName(bundleIdentifier: syntheticBundleID)
        XCTAssertEqual(service, "\(syntheticBundleID).chatgpt-oauth", "bundle IDごとに項目を分ける")

        let queries = [
            ChatGPTKeychainCredentialStore.baseQuery(service: service, account: "a"),
            ChatGPTKeychainCredentialStore.loadQuery(service: service, account: "a"),
            ChatGPTKeychainCredentialStore.addAttributes(service: service, account: "a", data: Data("x".utf8)),
        ]
        for query in queries {
            XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String)
            XCTAssertEqual(query[kSecAttrService as String] as? String, service)
            XCTAssertEqual(query[kSecUseDataProtectionKeychain as String] as? Bool, false,
                           "署名・entitlementの要らないログインkeychainを使う")
            XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false, "iCloud同期しない")
        }
        let add = queries[2]
        XCTAssertNil(add[kSecAttrAccessible as String], "ログインkeychainでは効かない属性を付けない")
        XCTAssertEqual(add[kSecValueData as String] as? Data, Data("x".utf8))
        XCTAssertEqual(queries[1][kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
    }

    func testUIProbeBundleUsesSeparateService() {
        XCTAssertNotEqual(ChatGPTKeychainCredentialStore.serviceName(bundleIdentifier: "jp.iorinu.Melete"),
                          ChatGPTKeychainCredentialStore.serviceName(bundleIdentifier: "jp.iorinu.Melete.UITesting"))
    }

    // テスト中は本物のKeychainに触れる前に固定のエラーで止まる
    func testKeychainStoreRefusesAllOperationsDuringUnitTests() throws {
        let store = try ChatGPTKeychainCredentialStore(bundleIdentifier: syntheticBundleID)
        let session = try makeSession()
        let operations: [(String, () throws -> Void)] = [
            ("load", { _ = try store.loadSession() }),
            ("save", { try store.saveSession(session) }),
            ("delete", { try store.deleteSession() }),
            ("hostID", { _ = try store.loadOrCreateAgentHostID() }),
        ]
        for (label, operation) in operations {
            XCTAssertThrowsError(try operation(), label) { error in
                XCTAssertEqual(error as? ChatGPTCredentialStoreError, .unavailableInTests, label)
            }
        }
    }

    func testKeychainStoreRequiresBundleIdentifier() {
        for identifier in [nil, ""] as [String?] {
            XCTAssertThrowsError(try ChatGPTKeychainCredentialStore(bundleIdentifier: identifier)) { error in
                XCTAssertEqual(error as? ChatGPTCredentialStoreError, .missingBundleIdentifier)
            }
        }
    }

    // MARK: - 保存形式

    func testCodecRoundTripsVerifiedSession() throws {
        let session = try makeSession()
        let decoded = try ChatGPTCredentialCodec.decode(try ChatGPTCredentialCodec.encode(session))
        XCTAssertTrue(decoded == session, "読み戻した値が保存した値と一致する")
        XCTAssertEqual(decoded.clientID, syntheticClientID)
        XCTAssertTrue(decoded.allowsDirectUse)
    }

    func testCodecRejectsSessionWithoutDirectUseScope() throws {
        // parserはdirect scopeが無いとcandidateを作らないので、保存形式側の検査は読み戻しで確かめる
        XCTAssertThrowsError(try ChatGPTCredentialCodec.decode(try payload(["grantedScopes": ["openid"]]))) { error in
            XCTAssertEqual(error as? ChatGPTCredentialStoreError, .corruptedData)
        }
    }

    func testCodecRejectsTamperedOrUnknownPayloads() throws {
        let cases: [(String, Data)] = [
            ("JSONでない", Data("not-json".utf8)),
            ("未知のversion", try payload(["version": 2])),
            ("access_token欠落", try payload(removing: ["accessToken"])),
            ("空のrefresh_token", try payload(["refreshToken": ""])),
            ("空のclient_id", try payload(["clientID": ""])),
            ("空のsubject", try payload(["subject": ""])),
            ("上限超過", Data(repeating: 0x20, count: 64 * 1024 + 1)),
        ]
        for (label, data) in cases {
            XCTAssertThrowsError(try ChatGPTCredentialCodec.decode(data), label) { error in
                XCTAssertEqual(error as? ChatGPTCredentialStoreError, .corruptedData, label)
            }
        }
    }

    func testSessionDescriptionsRedactSecrets() throws {
        let session = try makeSession()
        var dumped = ""
        dump(session, to: &dumped)
        for text in [String(describing: session), String(reflecting: session), dumped] {
            for secret in [syntheticAccessToken, syntheticRefreshToken, syntheticSubject, syntheticClientID] {
                XCTAssertFalse(text.contains(secret), "sessionの表示に秘密値・識別子が含まれている")
            }
        }
    }

    // MARK: - host ID

    func testGeneratedHostIDIsAcceptedByAuthorizationBuilder() {
        for _ in 0..<32 {
            XCTAssertTrue(ChatGPTOAuthAuthorizationRequestBuilder.isValidAgentHostID(ChatGPTAgentHostID.generate()))
        }
    }

    func testInMemoryStoreKeepsHostIDAcrossSessionDeletion() throws {
        let store = ChatGPTInMemoryCredentialStore()
        let hostID = try store.loadOrCreateAgentHostID()
        try store.saveSession(try makeSession())
        try store.deleteSession()
        XCTAssertNil(try store.loadSession())
        XCTAssertEqual(try store.loadOrCreateAgentHostID(), hostID, "ログアウトしてもinstallationのhost IDは変えない")
    }
}
