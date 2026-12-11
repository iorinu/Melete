import XCTest
@testable import Melete

final class ChatGPTSignInErrorLocalizationTests: XCTestCase {
    func testSignInAndSignOutErrorsHaveIndependentEnglishAndJapaneseMessages() {
        let store = ChatGPTCredentialStoreError.accessDenied
        let cases: [(ChatGPTSignInError, String, String)] = [
            (.alreadyInProgress, "A sign-in or sign-out is already in progress. Wait for it to finish.", "ログインまたはログアウトが進行中です。完了するまでお待ちください。"),
            (.cancelled, "Sign-in was canceled. Your saved session was not changed.", "ログインを取り消しました。保存済みのセッションは変更されていません。"),
            (.loginFailed(.expired), "The sign-in attempt expired. Start sign-in again.", "ログインの有効期限が切れました。もう一度ログインしてください。"),
            (.accountMismatch, "A different ChatGPT account is already saved. Sign out first, then sign in with the account you want.", "別のChatGPTアカウントが保存されています。先にログアウトしてから、使用するアカウントでログインしてください。"),
            (.storage(store), "Access to the credential store was denied. Allow access, then try again.", "認証情報の保存先へのアクセスが拒否されました。アクセスを許可して、もう一度お試しください。"),
            (.refreshRequiresSignIn, "The session needs to be renewed. Sign out, then sign in again.", "セッションの再認証が必要です。ログアウトしてから、もう一度ログインしてください。"),
            (.refreshFailed(.transportFailed), "A temporary connection problem prevented refreshing your session. Your saved session was not changed. Try again later.", "一時的な通信障害のためセッションを更新できませんでした。保存済みのセッションは変更されていません。時間をおいて再度お試しください。"),
            (.tokenExchangeFailed(.timedOut), "A temporary connection problem prevented sign-in. Check your connection and try again later.", "一時的な通信障害のためログインできませんでした。接続を確認し、時間をおいて再度お試しください。"),
            (.tokenExchangeFailed(.unexpectedStatus), "The sign-in response could not be verified. Your saved session was not changed. Try again.", "ログイン応答を検証できませんでした。保存済みのセッションは変更されていません。もう一度お試しください。"),
            (.signingKeysUnavailable(.unexpectedStatus), "Sign-in couldn’t be completed. Check your connection and try again.", "ログインを完了できませんでした。接続を確認して、もう一度お試しください。"),
            (.tokenRejected(.expired), "The sign-in attempt expired. Start sign-in again.", "ログインの有効期限が切れました。もう一度ログインしてください。"),
        ]
        for (error, expectedEnglish, expectedJapanese) in cases {
            LocalizationAssertion.equal(ChatGPTSignInErrorText.message(for: error, localizer: Localizer(language: .english, showsMissingKeys: true)), expectedEnglish, localizer: Localizer(language: .english, showsMissingKeys: true))
            LocalizationAssertion.equal(ChatGPTSignInErrorText.message(for: error, localizer: Localizer(language: .japanese, showsMissingKeys: true)), expectedJapanese, localizer: Localizer(language: .japanese, showsMissingKeys: true))
        }
    }

    func testUnexpectedErrorDoesNotClaimSavedSessionWasUnchanged() {
        let englishLocalizer = Localizer(language: .english, showsMissingKeys: true)
        let japaneseLocalizer = Localizer(language: .japanese, showsMissingKeys: true)
        let english = ChatGPTSignInErrorText.message(for: .unexpectedFailure, localizer: englishLocalizer)
        let japanese = ChatGPTSignInErrorText.message(for: .unexpectedFailure, localizer: japaneseLocalizer)
        LocalizationAssertion.equal(english, "An unexpected sign-in error occurred. Try again.", localizer: englishLocalizer)
        LocalizationAssertion.equal(japanese, "ログイン中に予期しないエラーが発生しました。もう一度お試しください。", localizer: japaneseLocalizer)
        XCTAssertFalse(english.localizedCaseInsensitiveContains("saved session"))
        XCTAssertFalse(japanese.contains("保存済み"))
    }

    func testNestedKnownErrorsNeverExposeTheirValues() {
        let cases: [ChatGPTSignInError] = [
            .storage(.operationFailed), .browserOpenFailed, .loginFailed(.listenerFailed),
            .tokenExchangeFailed(.invalidResponse), .signingKeysUnavailable(.transportFailed),
            .tokenRejected(.idTokenRejected), .refreshFailed(.transportFailed), .refreshRejected(.invalidField),
            .unexpectedFailure,
        ]
        let secret = "synthetic-secret-token-and-header"
        for error in cases {
            for language in [AppLanguage.english, .japanese] {
                let localizer = Localizer(language: language, showsMissingKeys: true)
                let message = ChatGPTSignInErrorText.message(for: error, localizer: localizer)
                XCTAssertFalse(message.contains(secret))
                XCTAssertFalse(message.contains("Bearer"))
                XCTAssertFalse(message.contains("http"))
                // 訳の欠落は警告のみ（設計方針）。翻訳リソースを読めないときは失敗になる
                _ = LocalizationAssertion.isComparable(message, localizer: localizer)
            }
        }
    }

    func testCorruptedSavedAuthenticationHasSafeSupportGuidance() {
        let expected = ("Saved authentication information could not be read. Contact support for help.",
                        "保存された認証情報を読み取れません。サポートにお問い合わせください。")
        LocalizationAssertion.equal(ChatGPTSignInErrorText.message(for: .storage(.corruptedData), localizer: Localizer(language: .english, showsMissingKeys: true)), expected.0, localizer: Localizer(language: .english, showsMissingKeys: true))
        LocalizationAssertion.equal(ChatGPTSignInErrorText.message(for: .storage(.corruptedData), localizer: Localizer(language: .japanese, showsMissingKeys: true)), expected.1, localizer: Localizer(language: .japanese, showsMissingKeys: true))
        XCTAssertFalse(expected.0.localizedCaseInsensitiveContains("sign out"))
        XCTAssertFalse(expected.1.contains("ログアウト"))
    }
}
