import Foundation
import SwiftData

// チャットの送信ごとに、ChatGPTSignInServiceから有効なaccess token（必要なら更新済み）を取り出し、
// 固定endpointのResponses transportへ渡す。tokenはこの送信の間だけ使い、保持しない。
// 送る本文はAIResponsesRequestBuilderが作ったものだけで、ここでは中身を読まない・加えない
// 直近の送信が失敗したときの原因の種類を、値を含まない短い診断（種類＋識別子）で公開する（診断表示用）
@MainActor final class ChatGPTCredentialedResponsesTransport: AIResponsesChunkTransport, ObservableObject {
    typealias CredentialSource = @MainActor () async throws -> ChatGPTAccessCredential
    // access tokenからResponses transportを作る。本番は固定endpointのAIResponsesHTTPTransportだけ
    typealias TransportFactory = @MainActor (_ accessToken: String) -> any AIResponsesChunkTransport

    private let credentialSource: CredentialSource
    private let makeTransport: TransportFactory
    // 直近の送信の失敗の種類。成功・送信開始時はnil。トークン・本文・ヘッダーは含めない
    @Published private(set) var lastFailureDiagnostic: ChatGPTFailureDiagnostic?
    // 直近の送信の失敗のうち、利用者向けの分類に使う事実（認証のエラー・HTTPの原因）
    private(set) var lastCredentialError: ChatGPTSignInError?
    private(set) var lastHTTPDiagnostic: AIResponsesHTTPDiagnostic?

    init(credentialSource: @escaping CredentialSource,
         makeTransport: @escaping TransportFactory = { AIResponsesHTTPTransport(credential: $0) }) {
        self.credentialSource = credentialSource
        self.makeTransport = makeTransport
    }

    func receive(body: Data, onChunk: @MainActor (Data) throws -> Void) async throws {
        lastFailureDiagnostic = nil
        lastCredentialError = nil
        lastHTTPDiagnostic = nil
        let credential: ChatGPTAccessCredential
        do {
            credential = try await credentialSource()
        } catch {
            lastCredentialError = error as? ChatGPTSignInError
            lastFailureDiagnostic = ChatGPTFailureDiagnostic(category: .authentication, detail: Self.caseName(of: error))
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
                lastHTTPDiagnostic = diagnostic
                lastFailureDiagnostic = ChatGPTFailureDiagnostic(category: .network, detail: diagnostic.code)
            } else {
                // onChunk（ストリームの解析）が止めた場合など。enumのcase名だけを使う
                lastFailureDiagnostic = ChatGPTFailureDiagnostic(category: .response, detail: Self.caseName(of: error))
            }
            throw error
        }
    }

    // response.failedのエラーコード（識別子の文字だけ）を診断表示に添える
    func noteResponseErrorCode(_ code: String) {
        lastFailureDiagnostic = ChatGPTFailureDiagnostic(category: .response, detail: "response.failed(\(code))")
    }

    // エラーの型とcase名だけを返す（関連値は捨てる）。ここで扱うエラーは秘密値を持たない固定のenum
    private static func caseName(of error: Error) -> String {
        let described = String(describing: error)
        let name = described.split(separator: "(", maxSplits: 1).first.map(String.init) ?? described
        return "\(type(of: error)).\(name)"
    }
}

// 直近の送信の失敗の診断。種類は画面で表示言語の語にし、detail（型名・case名・コードなどの識別子）はそのまま出す。
// 種類を文字列の接頭辞にせず分けて持つのは、表示側が特定の言語の文字列を解析しなくて済むようにするため
struct ChatGPTFailureDiagnostic: Equatable {
    enum Category: Equatable {
        case authentication, network, response
    }

    let category: Category
    // 言語に依らない識別子だけ。トークン・本文・ヘッダーは含めない
    let detail: String
}

// Responses providerの失敗を、公式資料（Errors and recovery）の状態コード・エラーコードに従って
// 利用者が対処できる種類（AIWorkoutChatServiceFailure）に分類するprovider。
// 分類できない失敗は元のエラーのまま投げ、coordinatorが「通信に失敗」にまとめる。値・本文は読まない
@MainActor final class ChatGPTWorkoutChatProvider: AIWorkoutChatProvider {
    private let base: any AIWorkoutChatProvider
    private let transport: ChatGPTCredentialedResponsesTransport

    init(base: any AIWorkoutChatProvider, transport: ChatGPTCredentialedResponsesTransport) {
        self.base = base
        self.transport = transport
    }

    func send(_ request: AIWorkoutChatRequest) async throws -> AIWorkoutChatResponse {
        do {
            return try await base.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let failed = error as? AIResponsesFailedWithCode {
                transport.noteResponseErrorCode(failed.code)
            }
            if let failure = Self.classify(error: error, credentialError: transport.lastCredentialError,
                                           httpDiagnostic: transport.lastHTTPDiagnostic) {
                throw failure
            }
            throw error
        }
    }

    static func classify(
        error: Error,
        credentialError: ChatGPTSignInError?,
        httpDiagnostic: AIResponsesHTTPDiagnostic?
    ) -> AIWorkoutChatServiceFailure? {
        if let credentialError {
            switch credentialError {
            case .notSignedIn:
                return .notSignedIn
            case .refreshRequiresSignIn:
                return .signInRequired
            case .refreshRejected(.directUseNotGranted):
                return .notAvailableForAccount
            case .refreshFailed:
                // 通信エラー・5xx・期限切れなど。公式資料に従い認証情報は残し、時間をおいた再試行を案内する
                return .temporarilyUnavailable
            default:
                return nil
            }
        }
        if case .httpStatus(let status)? = httpDiagnostic {
            switch status {
            case 400: return .unsupportedRequest
            case 401: return .signInRequired
            case 403: return .notAvailableForAccount
            case 429: return .usageLimitReached
            case 500...599: return .temporarilyUnavailable
            default: return nil
            }
        }
        if let failed = error as? AIResponsesFailedWithCode {
            return classify(code: failed.code)
        }
        return nil
    }

    // 公式資料の「Structured Responses errors」の表にあるコードだけを分類する
    static func classify(code: String) -> AIWorkoutChatServiceFailure? {
        switch code {
        case "subscription_sharing_usage_limit_exceeded":
            return .usageLimitReached
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable":
            return .temporarilyUnavailable
        case "subscription_sharing_user_not_eligible":
            return .notAvailableForAccount
        case "subscription_sharing_unsupported_capability":
            return .unsupportedRequest
        case "subscription_sharing_invalid_user":
            return .signInRequired
        default:
            return nil
        }
    }
}

// 通常ストアのcontextで、実際のAI（ChatGPT）を使うチャットを組み立てる。
// 承認したときだけ既存の保存境界（AIWorkoutProposalReviewFormAction.approve）で通常の記録に保存する
enum ChatGPTWorkoutChatSession {
    @MainActor
    static func make(
        service: ChatGPTSignInService,
        model: String,
        context: ModelContext,
        bodyWeightContainer: ModelContainer? = nil,
        goalContainer: ModelContainer? = nil
    ) -> (presentation: AIWorkoutChatPresentation, transport: ChatGPTCredentialedResponsesTransport) {
        let transport = ChatGPTCredentialedResponsesTransport(credentialSource: {
            try await service.currentAccessCredential()
        })
        let provider = ChatGPTWorkoutChatProvider(
            base: AIResponsesChatProvider(model: model, transport: transport), transport: transport)
        // 体重・目標の提案は、それぞれのストア（運動記録とは別のファイル）を開けているときだけ受け付ける
        let presentation = AIWorkoutChatPresentation(coordinator: AIWorkoutChatCoordinator(provider: provider, bodyWeightContainer: bodyWeightContainer,
                                                                                            goalContainer: goalContainer),
                                                     context: context)
        return (presentation, transport)
    }
}

// おすすめメニュー（FR-10）・目標の声かけ（FR-11）を実際のAI（ChatGPT）で作る接続先。失敗の分類はチャットと同じ
@MainActor final class ChatGPTCompletionProvider: AICompletionProvider {
    private let base: AIResponsesChatProvider
    private let transport: ChatGPTCredentialedResponsesTransport

    init(service: ChatGPTSignInService, model: String) {
        transport = ChatGPTCredentialedResponsesTransport(credentialSource: {
            try await service.currentAccessCredential()
        })
        base = AIResponsesChatProvider(model: model, transport: transport)
    }

    func recommend(instructions: String, userContent: String) async throws -> Data {
        do {
            return try await base.complete(instructions: instructions, userContent: userContent)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let failed = error as? AIResponsesFailedWithCode {
                transport.noteResponseErrorCode(failed.code)
            }
            if let failure = ChatGPTWorkoutChatProvider.classify(error: error, credentialError: transport.lastCredentialError,
                                                                 httpDiagnostic: transport.lastHTTPDiagnostic) {
                throw failure
            }
            throw error
        }
    }
}
