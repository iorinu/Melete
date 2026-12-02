import XCTest
@testable import Melete

/// 設定画面でモデル一覧の取得に失敗したときの文言。チャットと同じ分類で、次にすることと原因の種類を示す
@MainActor
final class ChatGPTModelListMessageTests: XCTestCase {
    private func message(_ error: Error) -> String {
        ChatGPTConnectionSettingsModel.modelListMessage(for: error)
    }

    func testHTTPStatusesAreClassifiedLikeChat() {
        let signIn = message(ChatGPTModelListError.unexpectedStatus(401))
        XCTAssertTrue(signIn.contains("ログインし直してください"), signIn)
        XCTAssertTrue(signIn.hasSuffix("（理由: HTTP 401）"), "原因の種類を添える: \(signIn)")

        XCTAssertTrue(message(ChatGPTModelListError.unexpectedStatus(403)).contains("このChatGPTアカウントでは"))
        XCTAssertTrue(message(ChatGPTModelListError.unexpectedStatus(429)).contains("利用上限"))
        let unavailable = message(ChatGPTModelListError.unexpectedStatus(503))
        XCTAssertTrue(unavailable.contains("一時的に利用できません"), unavailable)
        XCTAssertTrue(unavailable.contains("「一覧を更新」"), "設定画面での次の操作を示す: \(unavailable)")
    }

    func testUnclassifiedFailuresKeepReasonAndSuggestRetry() {
        let notFound = message(ChatGPTModelListError.unexpectedStatus(404))
        XCTAssertEqual(notFound, "モデル一覧を取得できませんでした。時間をおいてから「一覧を更新」を押してください。（理由: HTTP 404）")
        let malformed = message(ChatGPTModelListError.malformedBody)
        XCTAssertTrue(malformed.hasSuffix("（理由: malformedBody）"), malformed)
        let unknownStatus = message(ChatGPTModelListError.unexpectedStatus(nil))
        XCTAssertTrue(unknownStatus.hasSuffix("（理由: HTTP 不明）"), unknownStatus)
    }

    func testNetworkFailuresAskToCheckNetwork() {
        for error in [ChatGPTModelListError.timedOut, .transportFailed] {
            let text = message(error)
            XCTAssertTrue(text.contains("ネットワークを確認"), text)
            XCTAssertTrue(text.contains("理由: \(error.diagnosticCode)"), text)
        }
    }

    func testNoSelectableModel() {
        XCTAssertEqual(message(ChatGPTModelListError.noSelectableModel), "このChatGPTアカウントで選べるモデルがありませんでした。")
    }

    func testCredentialFailuresFromTokenRefresh() {
        XCTAssertTrue(message(ChatGPTSignInError.refreshRequiresSignIn).contains("ログインし直してください"))
        XCTAssertTrue(message(ChatGPTSignInError.notSignedIn).contains("「ChatGPTでログイン」"))
        XCTAssertTrue(message(ChatGPTSignInError.refreshFailed(.timedOut)).contains("一時的に利用できません"))
        // 分類できない認証エラーは、その固定の説明をそのまま出す
        XCTAssertEqual(message(ChatGPTSignInError.unexpectedFailure), ChatGPTSignInError.unexpectedFailure.errorDescription)
    }

    func testUnknownErrorFallsBackToGenericMessage() {
        struct Synthetic: Error {}
        XCTAssertEqual(message(Synthetic()), "モデル一覧を取得できませんでした。時間をおいてから「一覧を更新」を押してください。")
    }
}
