import Foundation

// Sign in with ChatGPTで使えるモデルの一覧を取得する。
// 公式手順（Models and inference）: GET https://api.openai.com/v1/models に Authorization: Bearer <access token>。
// 応答の models のうち visibility が "list" のものだけを選択肢にし、slug をmodelとして使う。
// 送るのはaccess tokenだけで、記録・入力文は送らない。送信先は固定し、redirectには追従しない

// 設定画面で選べるモデル。slugはResponses APIのmodelにそのまま渡す
struct ChatGPTModelOption: Equatable, Identifiable, Hashable {
    let slug: String
    let displayName: String

    var id: String { slug }
}

// エラーには関連値を持たせず、URL・ヘッダー・本文・URLSession由来の詳細を外へ出さない
enum ChatGPTModelListError: LocalizedError, Equatable {
    case invalidCredential
    case invalidTestingConfiguration
    case redirectRejected
    // HTTP 200以外。status codeは秘密値ではないので、原因の切り分けのために表示する
    case unexpectedStatus(Int?)
    case invalidResponse
    case responseTooLarge
    case timedOut
    case transportFailed
    // JSONとして読めない、またはmodelsの形が想定と違う
    case malformedBody
    // 選べるモデル（visibility == "list"）が1つも無い
    case noSelectableModel

    var errorDescription: String? {
        switch self {
        case .noSelectableModel:
            return "選べるモデルがありませんでした。"
        case .timedOut:
            return "モデル一覧の取得がタイムアウトしました。"
        default:
            return "モデル一覧を取得できませんでした（理由: \(diagnosticCode)）。"
        }
    }

    // 画面に出す原因の種類。値・本文・ヘッダーは含めない。表示言語に依らないよう識別子は英語の語で書く
    var diagnosticCode: String {
        switch self {
        case .invalidCredential: return "invalidCredential"
        case .invalidTestingConfiguration: return "invalidTestingConfiguration"
        case .redirectRejected: return "redirect"
        case .unexpectedStatus(let status): return "HTTP \(status.map(String.init) ?? "unknown")"
        case .invalidResponse: return "invalidResponse"
        case .responseTooLarge: return "responseTooLarge"
        case .timedOut: return "timedOut"
        case .transportFailed: return "transportFailed"
        case .malformedBody: return "malformedBody"
        case .noSelectableModel: return "noSelectableModel"
        }
    }
}

struct ChatGPTModelListHTTPTransport {
    static let productionEndpoint = URL(string: "https://api.openai.com/v1/models")!
    static let productionDeadline: TimeInterval = 30
    // 公式資料に応答の大きさの記述は無い。実サービスで256KBを超えたため（2026-12-01確認）、
    // メモリを使い切らない範囲で余裕を持たせる
    static let maxResponseBodyLength = 8 * 1024 * 1024
    // 一覧として受け付ける件数とslug・表示名の長さの上限
    static let maxModelCount = 200
    private static let maxSlugLength = 256
    private static let maxDisplayNameLength = 256
    private static let maxCredentialLength = 16 * 1024

    private let endpoint: URL
    private let deadline: TimeInterval
    private let protocolClasses: [AnyClass]?

    init() {
        self.endpoint = Self.productionEndpoint
        self.deadline = Self.productionDeadline
        self.protocolClasses = nil
    }

    // URLSessionを使わない純粋なrequest生成。送信先は常に固定のendpoint
    static func makeProductionURLRequest(accessToken: String) throws -> URLRequest {
        try makeURLRequest(url: productionEndpoint, accessToken: accessToken, timeout: productionDeadline)
    }

    #if DEBUG
    static let syntheticEndpoint = URL(string: "melete-synthetic-oauth://models")!

    // テスト専用の初期化。独自スキームの合成endpoint以外は受け付けない
    init(testingSyntheticEndpoint endpoint: URL, protocolClasses: [AnyClass],
         deadlineForTesting: TimeInterval? = nil) throws {
        guard endpoint == Self.syntheticEndpoint,
              endpoint.scheme == ChatGPTOAuthTokenHTTPTransport.syntheticScheme,
              !protocolClasses.isEmpty else {
            throw ChatGPTModelListError.invalidTestingConfiguration
        }
        if let deadline = deadlineForTesting {
            guard deadline.isFinite, deadline > 0, deadline <= Self.productionDeadline else {
                throw ChatGPTModelListError.invalidTestingConfiguration
            }
        }
        self.endpoint = Self.syntheticEndpoint
        self.deadline = deadlineForTesting ?? Self.productionDeadline
        self.protocolClasses = protocolClasses
    }
    #endif

    /// モデル一覧を1回取得し、選べるモデルだけを返す。取消は他の結果より優先してCancellationErrorにする
    func fetch(accessToken: String) async throws -> [ChatGPTModelOption] {
        if Task.isCancelled {
            throw CancellationError()
        }
        let urlRequest = try Self.makeURLRequest(url: endpoint, accessToken: accessToken, timeout: deadline)
        let observedStatus = ObservedStatus()
        let body: Data
        do {
            body = try await ChatGPTOAuthHTTPExchange.perform(
                urlRequest, expectedURL: endpoint, maxBodyLength: Self.maxResponseBodyLength,
                deadline: deadline, urlLoadingTimeout: deadline, protocolClasses: protocolClasses, hooks: nil,
                statusObserver: { observedStatus.set($0) })
        } catch let error as ChatGPTOAuthTokenHTTPTransportError {
            throw Self.listError(for: error, status: observedStatus.value)
        }
        return try Self.parse(body)
    }

    /// 応答のmodelsからvisibilityが"list"のものだけを、出現順・slugの重複なしで返す
    static func parse(_ body: Data) throws -> [ChatGPTModelOption] {
        guard body.count <= maxResponseBodyLength,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let models = object["models"] as? [Any] else {
            throw ChatGPTModelListError.malformedBody
        }
        var options: [ChatGPTModelOption] = []
        var seen = Set<String>()
        for case let model as [String: Any] in models {
            guard model["visibility"] as? String == "list",
                  let slug = model["slug"] as? String, isValidSlug(slug),
                  seen.insert(slug).inserted else {
                continue
            }
            // 表示名が無い・長すぎる・制御文字を含むときはslugを表示する
            let displayName = (model["display_name"] as? String).flatMap { name in
                isDisplayable(name) ? name : nil
            } ?? slug
            options.append(ChatGPTModelOption(slug: slug, displayName: displayName))
            if options.count == maxModelCount { break }
        }
        guard !options.isEmpty else { throw ChatGPTModelListError.noSelectableModel }
        return options
    }

    // slugはmodelとしてJSONに入れて送るので、可視ASCIIだけに限る
    private static func isValidSlug(_ value: String) -> Bool {
        (1...maxSlugLength).contains(value.utf8.count) && value.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }

    private static func isDisplayable(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && value.count <= maxDisplayNameLength
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func makeURLRequest(url: URL, accessToken: String, timeout: TimeInterval) throws -> URLRequest {
        guard (1...maxCredentialLength).contains(accessToken.utf8.count),
              accessToken.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
            throw ChatGPTModelListError.invalidCredential
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.httpShouldHandleCookies = false
        return request
    }

    // URLSessionのdelegate queueから書かれるので、lockで守る
    private final class ObservedStatus: @unchecked Sendable {
        private let lock = NSLock()
        private var status: Int?
        func set(_ value: Int) { lock.withLock { status = value } }
        var value: Int? { lock.withLock { status } }
    }

    private static func listError(for error: ChatGPTOAuthTokenHTTPTransportError,
                                  status: Int?) -> ChatGPTModelListError {
        switch error {
        case .redirectRejected: return .redirectRejected
        case .unexpectedStatus: return .unexpectedStatus(status)
        case .invalidResponse: return .invalidResponse
        case .responseTooLarge: return .responseTooLarge
        case .timedOut: return .timedOut
        case .notImplemented, .invalidRequest, .invalidTestingConfiguration, .transportFailed: return .transportFailed
        }
    }
}
