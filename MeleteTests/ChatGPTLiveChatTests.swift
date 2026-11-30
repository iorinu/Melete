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
        XCTAssertEqual(failing.lastFailureDiagnostic, "応答: SyntheticStreamError.SyntheticStreamError")

        let unauthenticated = ChatGPTCredentialedResponsesTransport(
            credentialSource: { throw ChatGPTSignInError.notSignedIn },
            makeTransport: { _ in RecordingTransport() })
        try? await unauthenticated.receive(body: Data("{}".utf8)) { _ in }
        XCTAssertEqual(unauthenticated.lastFailureDiagnostic, "認証: ChatGPTSignInError.notSignedIn")
        XCTAssertFalse(unauthenticated.lastFailureDiagnostic?.contains(syntheticAccessToken) ?? true)
    }
}
