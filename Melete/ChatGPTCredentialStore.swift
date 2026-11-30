import Foundation
import Security

// Sign in with ChatGPTの認証情報（検証済みsession）と、installationごとのhost IDを保存する境界。
// 本番はmacOSのログインkeychain（従来のファイル型keychain）だけを使い、ファイル・UserDefaultsへはfallbackしない
// （保存先を使えないときは保存せずに失敗する）。
// data protection keychainはチームIDでの署名とentitlementが必要なため使わない（利用者と合意済み）。
// そのため「この端末だけ」（kSecAttrAccessible…ThisDeviceOnly）は効かず、指定もしない。
// - 中身はkeychainがディスク上で暗号化する。iCloud同期はしない（kSecAttrSynchronizable = false）
// - 項目を作ったアプリ以外が読むにはmacOSの許可が要る。署名が変わる（ビルドし直す）と許可ダイアログが出ることがある
// - service名はbundle IDから作るので、UIテスト用ビルド（別bundle ID）と通常ビルドの項目は混ざらない
// - 単体テストの実行中はKeychainに触れず固定のエラーにする。テストはメモリ上の合成storeだけを使う
// 値はログ・エラー・表示に出さない。アプリ本体からはまだ呼び出さない

// 保存するsession。access_token・refresh_tokenは秘密値。
// 検証済みcandidate（初回登録・refresh）か、保存済みの値の読み戻しからだけ作れる
struct ChatGPTStoredSession: Equatable {
    let accessToken: String
    let refreshToken: String
    // ID token検証で得たsub（アカウント識別子）
    let subject: String
    // 同じ認可試行で発行され、ID tokenのaudと一致したclient_id。refresh・revokeで使う
    let clientID: String
    let expiresAt: Date
    let grantedScopes: [String]

    /// ID token検証とdirect scopeの確認に合格したcandidateからだけ作る
    init(candidate: ChatGPTOAuthAuthorizedTokenCandidate) {
        self.init(accessToken: candidate.accessToken, refreshToken: candidate.refreshToken,
                  subject: candidate.subject, clientID: candidate.clientID,
                  expiresAt: candidate.expiresAt, grantedScopes: candidate.grantedScopes)
    }

    /// refresh grantの検証に合格したcandidateから作る。sub・client_idは更新元のsessionのまま
    init(refreshed: ChatGPTOAuthRefreshedTokenCandidate) {
        self.init(accessToken: refreshed.accessToken, refreshToken: refreshed.refreshToken,
                  subject: refreshed.subject, clientID: refreshed.clientID,
                  expiresAt: refreshed.expiresAt, grantedScopes: refreshed.grantedScopes)
    }

    fileprivate init(accessToken: String, refreshToken: String, subject: String, clientID: String,
                     expiresAt: Date, grantedScopes: [String]) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.subject = subject
        self.clientID = clientID
        self.expiresAt = expiresAt
        self.grantedScopes = grantedScopes
    }

    // ChatGPT planでの推論利用が許可されているか。保存時と読み戻し時の両方で確かめる
    var allowsDirectUse: Bool {
        grantedScopes.contains(ChatGPTOAuthTokenResponseParser.directUseScope)
    }
}

// 秘密値・アカウント識別子を含むため、print・dump・デバッガ表示では伏せ字にする
extension ChatGPTStoredSession: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "ChatGPTStoredSession(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

// エラーには値を含めない（関連値を持たせない）
enum ChatGPTCredentialStoreError: LocalizedError, Equatable {
    // 保存先（keychain）を使えない。keychainがロック中・見つからないなど
    case protectedStorageUnavailable
    // keychainへのアクセスを利用者が許可しなかった
    case accessDenied
    // 単体テストの実行中に本番のKeychain storeを使おうとした
    case unavailableInTests
    // bundle IDが無く、項目の名前を決められない
    case missingBundleIdentifier
    // 保存・削除に失敗した（OSの詳細は捨てる）
    case operationFailed
    // 保存されていた値を読めない、または検査に合格しない
    case corruptedData
    // 保存しようとした値が検査に合格しない（direct scopeが無い・空の値など）
    case invalidValue

    var errorDescription: String? {
        switch self {
        case .protectedStorageUnavailable:
            return "キーチェーンを使えないため、認証情報を保存できません。"
        case .accessDenied:
            return "キーチェーンへのアクセスが許可されませんでした。"
        case .unavailableInTests:
            return "テスト中は認証情報の保存先を使えません。"
        case .missingBundleIdentifier:
            return "アプリの識別子を取得できません。"
        case .operationFailed:
            return "認証情報の保存先の操作に失敗しました。"
        case .corruptedData:
            return "保存された認証情報を読み取れません。"
        case .invalidValue:
            return "保存しようとした認証情報が無効です。"
        }
    }
}

// 保存先の抽象。本番はKeychain、テストはメモリ上の合成storeを使う
protocol ChatGPTCredentialStoring {
    func loadSession() throws -> ChatGPTStoredSession?
    func saveSession(_ session: ChatGPTStoredSession) throws
    func deleteSession() throws
    // installationごとのhost ID。無ければ新しいUUIDv4を作って保存し、以後は同じ値を返す
    func loadOrCreateAgentHostID() throws -> String
}

// MARK: - 保存形式

// Keychainに入れるJSONの形。項目名を固定し、読み戻し時にすべて検査する
private struct ChatGPTStoredSessionPayload: Codable {
    let version: Int
    let accessToken: String
    let refreshToken: String
    let subject: String
    let clientID: String
    // 1970年からの秒数
    let expiresAt: Double
    let grantedScopes: [String]

    static let currentVersion = 1
}

enum ChatGPTCredentialCodec {
    // 1項目の上限（UTF-8バイト数）。token responseの検証と同じ上限
    private static let maxValueLength = 16 * 1024
    private static let maxPayloadLength = 64 * 1024

    static func encode(_ session: ChatGPTStoredSession) throws -> Data {
        guard isValid(session) else { throw ChatGPTCredentialStoreError.invalidValue }
        let payload = ChatGPTStoredSessionPayload(
            version: ChatGPTStoredSessionPayload.currentVersion,
            accessToken: session.accessToken, refreshToken: session.refreshToken,
            subject: session.subject, clientID: session.clientID,
            expiresAt: session.expiresAt.timeIntervalSince1970, grantedScopes: session.grantedScopes)
        do {
            return try JSONEncoder().encode(payload)
        } catch {
            throw ChatGPTCredentialStoreError.invalidValue
        }
    }

    static func decode(_ data: Data) throws -> ChatGPTStoredSession {
        guard data.count <= maxPayloadLength else { throw ChatGPTCredentialStoreError.corruptedData }
        let payload: ChatGPTStoredSessionPayload
        do {
            payload = try JSONDecoder().decode(ChatGPTStoredSessionPayload.self, from: data)
        } catch {
            throw ChatGPTCredentialStoreError.corruptedData
        }
        guard payload.version == ChatGPTStoredSessionPayload.currentVersion, payload.expiresAt.isFinite else {
            throw ChatGPTCredentialStoreError.corruptedData
        }
        let session = ChatGPTStoredSession(
            accessToken: payload.accessToken, refreshToken: payload.refreshToken,
            subject: payload.subject, clientID: payload.clientID,
            expiresAt: Date(timeIntervalSince1970: payload.expiresAt), grantedScopes: payload.grantedScopes)
        // 保存後に書き換えられた値や古い形式は、使える認証情報として扱わない
        guard isValid(session) else { throw ChatGPTCredentialStoreError.corruptedData }
        return session
    }

    private static func isValid(_ session: ChatGPTStoredSession) -> Bool {
        let values = [session.accessToken, session.refreshToken, session.subject, session.clientID]
        return values.allSatisfy { (1...maxValueLength).contains($0.utf8.count) }
            && session.expiresAt.timeIntervalSince1970.isFinite
            && session.allowsDirectUse
    }
}

// MARK: - Keychain

struct ChatGPTKeychainCredentialStore: ChatGPTCredentialStoring {
    static let sessionAccount = "chatgpt-session"
    static let agentHostIDAccount = "agent-host-id"

    private let service: String

    /// - Parameter bundleIdentifier: 項目のservice名に使う。既定は実行中のアプリのbundle ID
    init(bundleIdentifier: String? = Bundle.main.bundleIdentifier) throws {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            throw ChatGPTCredentialStoreError.missingBundleIdentifier
        }
        self.service = Self.serviceName(bundleIdentifier: bundleIdentifier)
    }

    static func serviceName(bundleIdentifier: String) -> String {
        "\(bundleIdentifier).chatgpt-oauth"
    }

    // MARK: query（SecItemを呼ばない純粋な組み立て。テストで内容を確かめる）

    // すべての操作に共通する条件。ログインkeychain（data protection keychainではない）を明示し、同期項目は扱わない
    static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: false,
            kSecAttrSynchronizable as String: false,
        ]
    }

    // 新規保存時の属性。ログインkeychainではkSecAttrAccessibleが効かないため付けない
    static func addAttributes(service: String, account: String, data: Data) -> [String: Any] {
        var query = baseQuery(service: service, account: account)
        query[kSecValueData as String] = data
        return query
    }

    static func loadQuery(service: String, account: String) -> [String: Any] {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }

    // MARK: ChatGPTCredentialStoring

    func loadSession() throws -> ChatGPTStoredSession? {
        guard let data = try read(account: Self.sessionAccount) else { return nil }
        return try ChatGPTCredentialCodec.decode(data)
    }

    func saveSession(_ session: ChatGPTStoredSession) throws {
        try write(ChatGPTCredentialCodec.encode(session), account: Self.sessionAccount)
    }

    func deleteSession() throws {
        try Self.ensureNotRunningUnitTests()
        let status = SecItemDelete(Self.baseQuery(service: service, account: Self.sessionAccount) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Self.error(for: status)
        }
    }

    func loadOrCreateAgentHostID() throws -> String {
        if let data = try read(account: Self.agentHostIDAccount) {
            guard let value = String(data: data, encoding: .utf8),
                  ChatGPTOAuthAuthorizationRequestBuilder.isValidAgentHostID(value) else {
                throw ChatGPTCredentialStoreError.corruptedData
            }
            return value
        }
        let value = ChatGPTAgentHostID.generate()
        try write(Data(value.utf8), account: Self.agentHostIDAccount)
        return value
    }

    // MARK: SecItem

    private func read(account: String) throws -> Data? {
        try Self.ensureNotRunningUnitTests()
        var result: CFTypeRef?
        let status = SecItemCopyMatching(Self.loadQuery(service: service, account: account) as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw ChatGPTCredentialStoreError.corruptedData }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw Self.error(for: status)
        }
    }

    // 既存の項目があれば値だけを更新し、無ければ保護属性つきで新規に追加する
    private func write(_ data: Data, account: String) throws {
        try Self.ensureNotRunningUnitTests()
        let query = Self.baseQuery(service: service, account: account)
        let update = [kSecValueData as String: data] as CFDictionary
        let status = SecItemUpdate(query as CFDictionary, update)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            let addStatus = SecItemAdd(Self.addAttributes(service: service, account: account, data: data) as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Self.error(for: addStatus) }
        default:
            throw Self.error(for: status)
        }
    }

    // 単体テストからは本物のKeychainに触れない（実際の認証情報を読み書きしない）
    private static func ensureNotRunningUnitTests() throws {
        let environment = ProcessInfo.processInfo.environment
        if environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil {
            throw ChatGPTCredentialStoreError.unavailableInTests
        }
    }

    // OSStatusの詳細は外へ出さず、固定のエラーにまとめる
    private static func error(for status: OSStatus) -> ChatGPTCredentialStoreError {
        switch status {
        case errSecAuthFailed, errSecUserCanceled:
            return .accessDenied
        case errSecInteractionNotAllowed, errSecNotAvailable, errSecNoSuchKeychain:
            return .protectedStorageUnavailable
        default:
            return .operationFailed
        }
    }
}

// MARK: - host ID

enum ChatGPTAgentHostID {
    // 小文字の正規形 `urn:uuid:` + UUIDv4。UUID()はversion 4・variant 10xxを返す
    static func generate() -> String {
        "urn:uuid:" + UUID().uuidString.lowercased()
    }
}

#if DEBUG
// MARK: - テスト専用のメモリ上store

// 単体テスト専用。値はプロセスのメモリ上だけに置き、Keychain・ファイルには保存しない。Releaseには含まれない
final class ChatGPTInMemoryCredentialStore: ChatGPTCredentialStoring {
    // 保存形式の検査を本番と同じにするため、encodeした値を持つ
    private(set) var sessionData: Data?
    private(set) var agentHostID: String?
    // 次の操作で投げるエラー（失敗経路のテスト用）
    var failNextOperation: ChatGPTCredentialStoreError?
    // saveSessionだけで投げるエラー（保存の失敗経路のテスト用）
    var failSaveWith: ChatGPTCredentialStoreError?
    // deleteSessionだけで投げるエラー（削除の失敗経路のテスト用）
    var failDeleteWith: ChatGPTCredentialStoreError?
    private(set) var saveCount = 0
    private(set) var deleteCount = 0

    func loadSession() throws -> ChatGPTStoredSession? {
        try consumeFailure()
        return try sessionData.map(ChatGPTCredentialCodec.decode)
    }

    func saveSession(_ session: ChatGPTStoredSession) throws {
        try consumeFailure()
        if let failSaveWith { throw failSaveWith }
        sessionData = try ChatGPTCredentialCodec.encode(session)
        saveCount += 1
    }

    func deleteSession() throws {
        try consumeFailure()
        if let failDeleteWith { throw failDeleteWith }
        sessionData = nil
        deleteCount += 1
    }

    func loadOrCreateAgentHostID() throws -> String {
        try consumeFailure()
        if let agentHostID { return agentHostID }
        let value = ChatGPTAgentHostID.generate()
        agentHostID = value
        return value
    }

    // 保存済みの値を壊す（読み戻し時の検査のテスト用）
    func replaceSessionDataForTesting(_ data: Data?) {
        sessionData = data
    }

    private func consumeFailure() throws {
        if let failure = failNextOperation {
            failNextOperation = nil
            throw failure
        }
    }
}
#endif
