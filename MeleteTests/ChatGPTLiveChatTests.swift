import SwiftData
import XCTest
@testable import Melete

// 実際のAI（ChatGPT）へつなぐ部品のうち、ネットワークを使わずに確かめられるものを検証する。
// モデル一覧の解析・固定request、送信ごとのaccess tokenの受け渡しだけを扱い、値はすべて合成固定値
@MainActor
final class ChatGPTLiveChatTests: XCTestCase {
    private let syntheticAccessToken = "synthetic-live-chat-access-token-0123456789"

    // MARK: - モデル一覧

    private func parse(_ object: Any) throws -> [ChatGPTModelOption] {
        try ChatGPTModelListHTTPTransport.parse(try JSONSerialization.data(withJSONObject: object))
    }

    func testModelListKeepsOnlyListedModelsInOrderWithoutDuplicates() throws {
        let options = try parse(["models": [
            ["slug": "model-a", "display_name": "Model A", "visibility": "list"],
            ["slug": "model-hidden", "display_name": "Hidden", "visibility": "hide"],
            ["slug": "model-a", "display_name": "Duplicate", "visibility": "list"],
            ["slug": "model b", "visibility": "list"],
            ["slug": "model-c", "display_name": "  ", "visibility": "list"],
            ["display_name": "No slug", "visibility": "list"],
        ]])
        XCTAssertEqual(options, [ChatGPTModelOption(slug: "model-a", displayName: "Model A"),
                                 ChatGPTModelOption(slug: "model-c", displayName: "model-c")],
                       "空白入りのslugは送らず、表示名が空ならslugを表示する")
    }

    func testModelListRejectsUnexpectedShapes() {
        let cases: [(String, Data)] = [
            ("JSONでない", Data("not-json".utf8)),
            ("modelsが無い", Data(#"{"data":[]}"#.utf8)),
            ("modelsが配列でない", Data(#"{"models":{}}"#.utf8)),
        ]
        for (label, data) in cases {
            XCTAssertThrowsError(try ChatGPTModelListHTTPTransport.parse(data), label) { error in
                XCTAssertEqual(error as? ChatGPTModelListError, .malformedBody, label)
            }
        }
        XCTAssertThrowsError(try parse(["models": [["slug": "hidden", "visibility": "hide"]]])) { error in
            XCTAssertEqual(error as? ChatGPTModelListError, .noSelectableModel)
        }
    }

    func testModelListProductionRequestIsFixedGETWithBearerOnly() throws {
        let request = try ChatGPTModelListHTTPTransport.makeProductionURLRequest(accessToken: syntheticAccessToken)
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/models")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(syntheticAccessToken)")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertThrowsError(try ChatGPTModelListHTTPTransport.makeProductionURLRequest(accessToken: "has space"))
    }

    // MARK: - 送信ごとのaccess token

    // 受け取ったbodyとchunkの受け渡しだけを記録する合成transport
    private final class RecordingTransport: AIResponsesChunkTransport {
        var bodies: [Data] = []
        func receive(body: Data, onChunk: @MainActor (Data) throws -> Void) async throws {
            bodies.append(body)
            try onChunk(Data("chunk".utf8))
        }
    }

    private struct SyntheticCredentialError: Error {}

    func testCredentialedTransportUsesFreshTokenForEachSendWithoutChangingBody() async throws {
        var issued = 0
        var factoryTokens: [String] = []
        let recorder = RecordingTransport()
        let transport = ChatGPTCredentialedResponsesTransport(
            credentialSource: {
                issued += 1
                return ChatGPTAccessCredential(accessToken: "\(self.syntheticAccessToken)-\(issued)",
                                               expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
            },
            makeTransport: { token in
                factoryTokens.append(token)
                return recorder
            })
        let body = Data(#"{"synthetic":true}"#.utf8)
        var chunks: [Data] = []

        try await transport.receive(body: body) { chunks.append($0) }
        try await transport.receive(body: body) { chunks.append($0) }

        XCTAssertTrue(factoryTokens == ["\(syntheticAccessToken)-1", "\(syntheticAccessToken)-2"],
                      "送信ごとにtokenを取り出し直す")
        XCTAssertEqual(recorder.bodies, [body, body], "本文は加工しない")
        XCTAssertEqual(chunks.count, 2)
    }

    func testCredentialedTransportDoesNotSendWhenCredentialIsUnavailable() async {
        var factoryCalls = 0
        let transport = ChatGPTCredentialedResponsesTransport(
            credentialSource: { throw SyntheticCredentialError() },
            makeTransport: { _ in
                factoryCalls += 1
                return RecordingTransport()
            })
        do {
            try await transport.receive(body: Data("{}".utf8)) { _ in }
            XCTFail("tokenが無ければ送らない")
        } catch {
            XCTAssertTrue(error is SyntheticCredentialError)
        }
        XCTAssertEqual(factoryCalls, 0)
    }

    func testCredentialedTransportRecordsFailureKindsWithoutValues() async {
        struct SyntheticStreamError: Error {}
        final class FailingTransport: AIResponsesChunkTransport {
            func receive(body: Data, onChunk: @MainActor (Data) throws -> Void) async throws {
                throw SyntheticStreamError()
            }
        }
        let failing = ChatGPTCredentialedResponsesTransport(
            credentialSource: {
                ChatGPTAccessCredential(accessToken: self.syntheticAccessToken,
                                        expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
            },
            makeTransport: { _ in FailingTransport() })
        try? await failing.receive(body: Data("{}".utf8)) { _ in }
        XCTAssertEqual(failing.lastFailureDiagnostic, ChatGPTFailureDiagnostic(category: .response, detail: "SyntheticStreamError.SyntheticStreamError"))

        let unauthenticated = ChatGPTCredentialedResponsesTransport(
            credentialSource: { throw ChatGPTSignInError.notSignedIn },
            makeTransport: { _ in RecordingTransport() })
        try? await unauthenticated.receive(body: Data("{}".utf8)) { _ in }
        XCTAssertEqual(unauthenticated.lastFailureDiagnostic, ChatGPTFailureDiagnostic(category: .authentication, detail: "ChatGPTSignInError.notSignedIn"))
        XCTAssertFalse(unauthenticated.lastFailureDiagnostic?.detail.contains(syntheticAccessToken) ?? true)
    }

    // MARK: - 失敗の分類（公式資料 Errors and recovery に基づく）

    func testHTTPStatusesAreClassifiedForUsers() {
        struct Other: Error {}
        let cases: [(Int, AIWorkoutChatServiceFailure?)] = [
            (400, .unsupportedRequest), (401, .signInRequired), (403, .notAvailableForAccount),
            (429, .usageLimitReached), (500, .temporarilyUnavailable), (503, .temporarilyUnavailable), (404, nil),
        ]
        for (status, expected) in cases {
            XCTAssertEqual(ChatGPTWorkoutChatProvider.classify(
                error: Other(), credentialError: nil, httpDiagnostic: .httpStatus(status)), expected, "HTTP \(status)")
        }
        XCTAssertNil(ChatGPTWorkoutChatProvider.classify(
            error: Other(), credentialError: nil, httpDiagnostic: .unexpectedContentType(nil)))
    }

    func testCredentialErrorsAreClassifiedForUsers() {
        struct Other: Error {}
        let cases: [(ChatGPTSignInError, AIWorkoutChatServiceFailure?)] = [
            (.notSignedIn, .notSignedIn),
            (.refreshRequiresSignIn, .signInRequired),
            (.refreshFailed(.timedOut), .temporarilyUnavailable),
            (.refreshRejected(.directUseNotGranted), .notAvailableForAccount),
            (.storage(.operationFailed), nil),
        ]
        for (credentialError, expected) in cases {
            XCTAssertEqual(ChatGPTWorkoutChatProvider.classify(
                error: Other(), credentialError: credentialError, httpDiagnostic: nil), expected, "\(credentialError)")
        }
    }

    func testResponseFailedCodesFromOfficialTableAreClassified() {
        let cases: [(String, AIWorkoutChatServiceFailure?)] = [
            ("subscription_sharing_usage_limit_exceeded", .usageLimitReached),
            ("subscription_sharing_usage_unavailable", .temporarilyUnavailable),
            ("subscription_sharing_user_unavailable", .temporarilyUnavailable),
            ("subscription_sharing_user_not_eligible", .notAvailableForAccount),
            ("subscription_sharing_unsupported_capability", .unsupportedRequest),
            ("subscription_sharing_invalid_user", .signInRequired),
            ("subscription_sharing_route_not_supported", nil),
            ("unknown_code", nil),
        ]
        for (code, expected) in cases {
            XCTAssertEqual(ChatGPTWorkoutChatProvider.classify(
                error: AIResponsesFailedWithCode(code: code), credentialError: nil, httpDiagnostic: nil),
                expected, code)
        }
    }

    // response.failedのコードがproviderから分類まで届き、画面用の種類になる
    func testResponseFailedEventCodeReachesServiceFailure() async throws {
        final class ScriptedTransport: AIResponsesChunkTransport {
            let chunks: [Data]
            init(_ chunks: [Data]) { self.chunks = chunks }
            func receive(body: Data, onChunk: @MainActor (Data) throws -> Void) async throws {
                for chunk in chunks { try onChunk(chunk) }
            }
        }
        let failed = Data(("event: response.failed\ndata: {\"type\":\"response.failed\",\"response\":"
            + "{\"status\":\"failed\",\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\","
            + "\"message\":\"synthetic message\"}}}\n\n").utf8)
        let transport = ChatGPTCredentialedResponsesTransport(
            credentialSource: {
                ChatGPTAccessCredential(accessToken: self.syntheticAccessToken,
                                        expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
            },
            makeTransport: { _ in ScriptedTransport([failed]) })
        let provider = ChatGPTWorkoutChatProvider(
            base: AIResponsesChatProvider(model: "synthetic-model", transport: transport), transport: transport)
        // memory-onlyの合成storeで実coordinatorを通し、画面用のエラーになることまで確かめる
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("ChatGPTLiveChatTest-\(UUID())", schema: schema,
                                               isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
        let coordinator = AIWorkoutChatCoordinator(provider: provider)
        do {
            _ = try await coordinator.send("合成依頼", in: context, calendar: Calendar(identifier: .gregorian))
            XCTFail("失敗するべき")
        } catch {
            XCTAssertEqual(error as? AIWorkoutChatError, .service(.usageLimitReached))
        }
        XCTAssertEqual(transport.lastFailureDiagnostic,
                       ChatGPTFailureDiagnostic(category: .response, detail: "response.failed(subscription_sharing_usage_limit_exceeded)"))
        XCTAssertFalse(transport.lastFailureDiagnostic?.detail.contains("synthetic message") ?? true, "本文は表示しない")
    }

    func testServiceFailureMessagesTellUsersWhatToDoWithoutSaving() {
        // 期待値はカタログから読まず、英日それぞれ独立に固定する。
        // どの文も「次に何をすればよいか」と「何も保存していない」ことを含む
        let expected: [(failure: AIWorkoutChatServiceFailure, key: String, english: String, japanese: String)] = [
            (.notSignedIn, "chat.error.service.notSignedIn",
             "You are not signed in to ChatGPT. Sign in from AI Connection in Settings (⌘,). Nothing has been saved.",
             "ChatGPTにログインしていません。設定（⌘,）の「AI接続」からログインしてください。何も保存していません。"),
            (.signInRequired, "chat.error.service.signInRequired",
             "The ChatGPT connection is no longer valid. Sign out and sign in again from AI Connection in Settings (⌘,). Nothing has been saved.",
             "ChatGPTへの接続が無効になっています。設定（⌘,）の「AI接続」でログアウトしてから、ログインし直してください。何も保存していません。"),
            (.usageLimitReached, "chat.error.service.usageLimitReached",
             "You have reached the ChatGPT usage limit. Check Usage in ChatGPT settings (chatgpt.com/settings/usage). Nothing has been saved.",
             "ChatGPTの利用上限に達しました。ChatGPTの設定の「使用状況」（chatgpt.com/settings/usage）で確認してください。何も保存していません。"),
            (.temporarilyUnavailable, "chat.error.service.temporarilyUnavailable",
             "ChatGPT is temporarily unavailable. Try again later. Nothing has been saved.",
             "ChatGPTが一時的に利用できません。時間をおいてから、もう一度依頼してください。何も保存していません。"),
            (.notAvailableForAccount, "chat.error.service.notAvailableForAccount",
             "This ChatGPT account cannot use a ChatGPT plan from this app. Nothing has been saved.",
             "このChatGPTアカウントでは、このアプリからChatGPTプランを利用できません。何も保存していません。"),
            (.unsupportedRequest, "chat.error.service.unsupportedRequest",
             "The selected model or request is not supported by this connection. Choose another model in AI Connection in Settings (⌘,). Nothing has been saved.",
             "選んだモデルまたは依頼の内容は、この接続では使えません。設定（⌘,）の「AI接続」で別のモデルを選んでください。何も保存していません。"),
        ]
        // 期待値の表そのものが、種類ごとに違い、未保存の意味を必ず含むことを先に確かめる
        XCTAssertEqual(Set(expected.map(\.english)).count, expected.count, "種類ごとに違う英語の文言にする")
        XCTAssertEqual(Set(expected.map(\.japanese)).count, expected.count, "種類ごとに違う日本語の文言にする")
        for entry in expected {
            XCTAssertTrue(entry.english.hasSuffix(" Nothing has been saved."), entry.english)
            XCTAssertTrue(entry.japanese.hasSuffix("何も保存していません。"), entry.japanese)
        }

        // 画面に出る文（errorDescription）は、起動時の表示言語の期待値と完全一致する
        for entry in expected {
            let shown = AIWorkoutChatError.service(entry.failure).errorDescription
            let wanted = L10n.language == .japanese ? entry.japanese : entry.english
            LocalizationAssertion.equal(shown, wanted, localizer: L10n.current, "\(entry.failure)")
        }

        // 表示中でない言語も含め、英日両方の翻訳が期待値どおりかをカタログから確かめる
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        for entry in expected {
            LocalizationAssertion.equal(english.string(entry.key), entry.english, localizer: english, entry.key)
            LocalizationAssertion.equal(japanese.string(entry.key), entry.japanese, localizer: japanese, entry.key)
        }
    }
}
