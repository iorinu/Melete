import Foundation
import SwiftData

// チャットの送信ごとに、ChatGPTSignInServiceから有効なaccess token（必要なら更新済み）を取り出し、
// 固定endpointのResponses transportへ渡す。tokenはこの送信の間だけ使い、保持しない。
// 送る本文はAIResponsesRequestBuilderが作ったものだけで、ここでは中身を読まない・加えない
// 直近の送信が失敗したときの原因の種類を、値を含まない短い文字列で公開する（診断表示用）
@MainActor final class ChatGPTCredentialedResponsesTransport: AIResponsesChunkTransport, ObservableObject {
    typealias CredentialSource = @MainActor () async throws -> ChatGPTAccessCredential
    // access tokenからResponses transportを作る。本番は固定endpointのAIResponsesHTTPTransportだけ
    typealias TransportFactory = @MainActor (_ accessToken: String) -> any AIResponsesChunkTransport

    private let credentialSource: CredentialSource
    private let makeTransport: TransportFactory
    // 直近の送信の失敗の種類。成功・送信開始時はnil。トークン・本文・ヘッダーは含めない
    @Published private(set) var lastFailureDiagnostic: String?

    init(credentialSource: @escaping CredentialSource,
         makeTransport: @escaping TransportFactory = { AIResponsesHTTPTransport(credential: $0) }) {
        self.credentialSource = credentialSource
        self.makeTransport = makeTransport
    }

    func receive(body: Data, onChunk: @MainActor (Data) throws -> Void) async throws {
        lastFailureDiagnostic = nil
        let credential: ChatGPTAccessCredential
        do {
            credential = try await credentialSource()
        } catch {
            lastFailureDiagnostic = "認証: " + Self.caseName(of: error)
            throw error
        }
        // tokenの取得中に取り消されたら送らない
        try Task.checkCancellation()
        let transport = makeTransport(credential.accessToken)
        do {
            try await transport.receive(body: body, onChunk: onChunk)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let http = transport as? AIResponsesHTTPTransport, let diagnostic = http.lastDiagnostic {
                lastFailureDiagnostic = "通信: " + diagnostic.code
            } else {
                // onChunk（ストリームの解析）が止めた場合など。enumのcase名だけを使う
                lastFailureDiagnostic = "応答: " + Self.caseName(of: error)
            }
            throw error
        }
    }

    // エラーの型とcase名だけを返す（関連値は捨てる）。ここで扱うエラーは秘密値を持たない固定のenum
    private static func caseName(of error: Error) -> String {
        let described = String(describing: error)
        let name = described.split(separator: "(", maxSplits: 1).first.map(String.init) ?? described
        return "\(type(of: error)).\(name)"
    }
}

// 通常ストアのcontextで、実際のAI（ChatGPT）を使うチャットを組み立てる。
// 承認したときだけ既存の保存境界（AIWorkoutProposalReviewFormAction.approve）で通常の記録に保存する
enum ChatGPTWorkoutChatSession {
    @MainActor
    static func make(
        service: ChatGPTSignInService,
        model: String,
        context: ModelContext
    ) -> (presentation: AIWorkoutChatPresentation, transport: ChatGPTCredentialedResponsesTransport) {
        let transport = ChatGPTCredentialedResponsesTransport(credentialSource: {
            try await service.currentAccessCredential()
        })
        let provider = AIResponsesChatProvider(model: model, transport: transport)
        let presentation = AIWorkoutChatPresentation(coordinator: AIWorkoutChatCoordinator(provider: provider),
                                                     context: context)
        return (presentation, transport)
    }
}
