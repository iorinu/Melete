import XCTest
@testable import Melete

/// 設定画面でモデル一覧の取得に失敗したときの文言。チャットと同じ分類で、次にすることと原因の種類を示す
@MainActor
final class ChatGPTModelListMessageTests: XCTestCase {
    private func message(_ error: Error) -> String {
        message(error, language: .japanese)
    }

    private func message(_ error: Error, language: AppLanguage) -> String {
        ChatGPTConnectionSettingsModel.modelListMessage(for: error, localizer: localizer(language))
    }

    private func localizer(_ language: AppLanguage) -> Localizer {
        Localizer(language: language, showsMissingKeys: true)
    }

    // 文言は、訳があるときだけ期待値と比べる（欠落は警告）。既定は日本語
    private func assertMessage(_ actual: String, _ expected: String, language: AppLanguage = .japanese,
                               file: StaticString = #filePath, line: UInt = #line) {
        LocalizationAssertion.equal(actual, expected, localizer: localizer(language), file: file, line: line)
    }

    private func assertMessage(_ actual: String, contains fragment: String, language: AppLanguage = .japanese,
                               file: StaticString = #filePath, line: UInt = #line) {
        LocalizationAssertion.contains(actual, fragment, localizer: localizer(language), file: file, line: line)
    }

    private func assertMessage(_ actual: String, hasSuffix suffix: String, language: AppLanguage = .japanese,
                               file: StaticString = #filePath, line: UInt = #line) {
        if LocalizationAssertion.isComparable(actual, localizer: localizer(language), file: file, line: line) {
            XCTAssertTrue(actual.hasSuffix(suffix), "\(suffix) / \(actual)", file: file, line: line)
        }
    }

    func testEachConnectionClassificationHasIndependentEnglishAndJapaneseCopy() {
        let cases: [(Error, String, String)] = [
            (ChatGPTSignInError.notSignedIn,
             "You’re not signed in to ChatGPT. Choose “Sign in with ChatGPT” to sign in.",
             "ChatGPTにログインしていません。「ChatGPTでログイン」からログインしてください。"),
            (ChatGPTModelListError.unexpectedStatus(401),
             "The ChatGPT connection is no longer valid. Sign out, then sign in again. (Reason: HTTP 401)",
             "ChatGPTへの接続が無効になっています。ログアウトしてから、ログインし直してください。（理由: HTTP 401）"),
            (ChatGPTModelListError.unexpectedStatus(429),
             "You’ve reached your ChatGPT usage limit. Check Usage in ChatGPT settings (chatgpt.com/settings/usage). (Reason: HTTP 429)",
             "ChatGPTの利用上限に達しました。ChatGPTの設定の「使用状況」（chatgpt.com/settings/usage）で確認してください。（理由: HTTP 429）"),
            (ChatGPTModelListError.unexpectedStatus(503),
             "ChatGPT is temporarily unavailable. Wait a while, then choose “Refresh List”. (Reason: HTTP 503)",
             "ChatGPTが一時的に利用できません。時間をおいてから「一覧を更新」を押してください。（理由: HTTP 503）"),
            (ChatGPTModelListError.unexpectedStatus(403),
             "This ChatGPT account can’t use a ChatGPT plan from this app. (Reason: HTTP 403)",
             "このChatGPTアカウントでは、このアプリからChatGPTプランを利用できません。（理由: HTTP 403）"),
            (ChatGPTModelListError.unexpectedStatus(404),
             "Couldn’t get the model list. Wait a while, then choose “Refresh List”. (Reason: HTTP 404)",
             "モデル一覧を取得できませんでした。時間をおいてから「一覧を更新」を押してください。（理由: HTTP 404）")
        ]
        for (error, english, japanese) in cases {
            assertMessage(message(error, language: .english), english, language: .english)
            assertMessage(message(error, language: .japanese), japanese)
        }
    }

    func testModelListMessagesNeverExposeSyntheticSecrets() {
        struct SyntheticSecretError: Error { let localizedDescription: String }
        let secret = "synthetic-token-secret-header-body"
        for language in [AppLanguage.english, .japanese] {
            let unknown = message(SyntheticSecretError(localizedDescription: secret), language: language)
            XCTAssertFalse(unknown.contains(secret), unknown)
            let network = message(ChatGPTModelListError.transportFailed, language: language)
            XCTAssertFalse(network.contains(secret), network)
            // 原因の種類（値を含まない識別子）を添える
            assertMessage(network, contains: "transportFailed", language: language)
        }
    }

    func testNetworkAndEmptyModelListHaveEnglishAndJapaneseCopy() {
        assertMessage(message(ChatGPTModelListError.transportFailed, language: .english),
                       "Couldn’t connect to ChatGPT. Check your network, then try “Refresh List” again later (Reason: transportFailed).", language: .english)
        assertMessage(message(ChatGPTModelListError.transportFailed, language: .japanese),
                       "ChatGPTに接続できませんでした。ネットワークを確認し、時間をおいてから「一覧を更新」を押してください（理由: transportFailed）。")
        assertMessage(message(ChatGPTModelListError.noSelectableModel, language: .english),
                      "There are no models available to select for this ChatGPT account.", language: .english)
        assertMessage(message(ChatGPTModelListError.noSelectableModel, language: .japanese),
                       "このChatGPTアカウントで選べるモデルがありませんでした。")
    }

    func testHTTPStatusesAreClassifiedLikeChat() {
        let signIn = message(ChatGPTModelListError.unexpectedStatus(401))
        assertMessage(signIn, contains: "ログインし直してください")
        // 原因の種類を添える
        assertMessage(signIn, hasSuffix: "（理由: HTTP 401）")

        assertMessage(message(ChatGPTModelListError.unexpectedStatus(403)), contains: "このChatGPTアカウントでは")
        assertMessage(message(ChatGPTModelListError.unexpectedStatus(429)), contains: "利用上限")
        let unavailable = message(ChatGPTModelListError.unexpectedStatus(503))
        assertMessage(unavailable, contains: "一時的に利用できません")
        // 設定画面での次の操作を示す
        assertMessage(unavailable, contains: "「一覧を更新」")
    }

    func testUnclassifiedFailuresKeepReasonAndSuggestRetry() {
        let notFound = message(ChatGPTModelListError.unexpectedStatus(404))
        assertMessage(notFound, "モデル一覧を取得できませんでした。時間をおいてから「一覧を更新」を押してください。（理由: HTTP 404）")
        let malformed = message(ChatGPTModelListError.malformedBody)
        assertMessage(malformed, hasSuffix: "（理由: malformedBody）")
        let unknownStatus = message(ChatGPTModelListError.unexpectedStatus(nil))
        assertMessage(unknownStatus, hasSuffix: "（理由: HTTP unknown）")
        assertMessage(message(ChatGPTModelListError.unexpectedStatus(nil), language: .english),
                      "Couldn’t get the model list. Wait a while, then choose “Refresh List”. (Reason: HTTP unknown)", language: .english)
    }

    func testNetworkFailuresAskToCheckNetwork() {
        for error in [ChatGPTModelListError.timedOut, .transportFailed] {
            let text = message(error)
            assertMessage(text, contains: "ネットワークを確認")
            assertMessage(text, contains: "理由: \(error.diagnosticCode)")
        }
    }

    func testNoSelectableModel() {
        assertMessage(message(ChatGPTModelListError.noSelectableModel), "このChatGPTアカウントで選べるモデルがありませんでした。")
    }

    func testCredentialFailuresFromTokenRefresh() {
        assertMessage(message(ChatGPTSignInError.refreshRequiresSignIn), contains: "ログインし直してください")
        assertMessage(message(ChatGPTSignInError.notSignedIn), contains: "「ChatGPTでログイン」")
        assertMessage(message(ChatGPTSignInError.refreshFailed(.timedOut)), contains: "一時的に利用できません")
        // 既知の認証エラーはChatGPTSignInErrorTextへ委譲し、外部の生本文は表示しない
        assertMessage(message(ChatGPTSignInError.unexpectedFailure, language: .english),
                      "An unexpected sign-in error occurred. Try again.", language: .english)
        assertMessage(message(ChatGPTSignInError.unexpectedFailure, language: .japanese),
                      "ログイン中に予期しないエラーが発生しました。もう一度お試しください。")
    }

    func testUnclassifiedKnownSignInErrorRetainsSpecificGuidance() {
        assertMessage(message(ChatGPTSignInError.storage(.accessDenied)), contains: "アクセスが拒否")
        assertMessage(message(ChatGPTSignInError.storage(.accessDenied), language: .english), contains: "Access to the credential store was denied", language: .english)
    }

    func testUnknownErrorFallsBackToGenericMessage() {
        struct Synthetic: LocalizedError { var errorDescription: String? { "synthetic-private-token-host-id" } }
        for language in [AppLanguage.english, .japanese] {
            let text = message(Synthetic(), language: language)
            XCTAssertFalse(text.contains("synthetic-private-token-host-id"), text)
            assertMessage(text, language == .english
                ? "Couldn’t get the model list. Wait a while, then choose “Refresh List”."
                : "モデル一覧を取得できませんでした。時間をおいてから「一覧を更新」を押してください。", language: language)
        }
    }
}
