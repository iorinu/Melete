import XCTest
@testable import Melete

#if DEBUG
/// UIテスト実行役（サンドボックス内）の一時ディレクトリについての経路ガードのテスト。
/// パスの判定だけを確かめ、実行役のコンテナには何も作らない。
/// 実行役の一時ディレクトリが無い・安全条件を満たさない環境ではスキップする。
final class UITestRunnerTemporaryAreaTests: XCTestCase {
    func testOnlyDirectChildOfRunnerTemporaryDirectoryIsAllowed() throws {
        let manager = FileManager.default
        guard let base = UITestStoreIsolation.trustedUITestRunnerTemporaryBase(manager: manager) else {
            throw XCTSkip("UIテスト実行役の一時ディレクトリが無いか、安全条件を満たしていません。")
        }
        let temporaryRoot = manager.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let direct = base.appendingPathComponent("MeleteWindowProbe-\(UUID().uuidString)", isDirectory: true)
        let nested = direct.appendingPathComponent("nested", isDirectory: true)

        XCTAssertTrue(UITestStoreIsolation.rootIsInAllowedArea(direct, temporaryRoot: temporaryRoot, manager: manager),
                      "実行役の一時ディレクトリの直下は許可する")
        XCTAssertFalse(UITestStoreIsolation.rootIsInAllowedArea(nested, temporaryRoot: temporaryRoot, manager: manager),
                       "より深い階層は拒否する")
        XCTAssertFalse(UITestStoreIsolation.rootIsInAllowedArea(base, temporaryRoot: temporaryRoot, manager: manager),
                       "一時ディレクトリ自体は拒否する")
        // 別アプリのコンテナは許可しない
        let otherContainer = base.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("jp.example.Other/Data/tmp/MeleteWindowProbe-\(UUID().uuidString)", isDirectory: true)
        XCTAssertFalse(UITestStoreIsolation.rootIsInAllowedArea(otherContainer, temporaryRoot: temporaryRoot, manager: manager))
    }
}
#endif
