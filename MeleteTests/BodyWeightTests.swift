import XCTest
import SwiftData
@testable import Melete

/// 体重（FR-04）のテスト。保存・削除はメモリ上だけのストアか、テスト専用の一時フォルダのストアで確かめ、実データには触れない
@MainActor
final class BodyWeightTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private var now: Date { date(2026, 12, 4, 21) }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema(versionedSchema: BodyWeightSchemaV1.self)
        let configuration = ModelConfiguration("BodyWeightMemory-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    private func save(_ day: Date, _ scaled: Int64, editing: BodyWeightSnapshot? = nil, overwriting: BodyWeightSnapshot? = nil, in context: ModelContext) throws {
        try BodyWeightWriting.save(day: day, scaledValue: scaled, editing: editing, overwriting: overwriting, in: context, calendar: calendar, now: now)
    }

    private func all(_ context: ModelContext) throws -> [BodyWeight] {
        try context.fetch(FetchDescriptor<BodyWeight>(sortBy: [SortDescriptor(\.day)]))
    }

    // MARK: - 入力

    func testParseAcceptsUpToTwoDecimalsWithinRange() {
        XCTAssertEqual(BodyWeightInput.parse("65.4"), 65_400)
        XCTAssertEqual(BodyWeightInput.parse(" 65.45 "), 65_450)
        XCTAssertEqual(BodyWeightInput.parse("70"), 70_000)
        XCTAssertEqual(BodyWeightInput.parse("999.99"), 999_990)
        XCTAssertNil(BodyWeightInput.parse("65.456"), "小数第3位は受け付けない")
        XCTAssertNil(BodyWeightInput.parse("0"), "0は受け付けない")
        XCTAssertNil(BodyWeightInput.parse("1000"), "1000以上は受け付けない")
        XCTAssertNil(BodyWeightInput.parse("-1"))
        XCTAssertNil(BodyWeightInput.parse("abc"))
        XCTAssertNil(BodyWeightInput.parse(""))
        XCTAssertEqual(BodyWeightInput.formatted(65_400), "65.4")
    }

    // MARK: - 追加・上書き

    func testCreateAndOverwriteSameDayOnlyAfterConfirmation() throws {
        let context = try makeContext()
        try save(date(2026, 12, 3), 65_400, in: context)
        let first = try XCTUnwrap(try all(context).first)
        XCTAssertEqual(first.day, "2026-12-03")
        XCTAssertEqual(first.unit, "kg")

        // 同じ日に確認なしで保存しようとすると、既存の記録を返して保存しない
        XCTAssertThrowsError(try save(date(2026, 12, 3, 22), 64_800, in: context)) { error in
            XCTAssertEqual(error as? BodyWeightWritingError, .alreadyRecorded(first.snapshot))
        }
        XCTAssertEqual(try all(context).map(\.scaledValue), [65_400])

        // 上書きを承認すると、同じ記録の値を置き換えて1日1件のままにする
        try save(date(2026, 12, 3), 64_800, overwriting: first.snapshot, in: context)
        let records = try all(context)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.id, first.id)
        XCTAssertEqual(records.first?.scaledValue, 64_800)
    }

    func testRejectsFutureDayAndInvalidValue() throws {
        let context = try makeContext()
        XCTAssertThrowsError(try save(date(2026, 12, 5), 65_000, in: context)) { error in
            XCTAssertEqual(error as? BodyWeightWritingError, .futureDay)
        }
        XCTAssertThrowsError(try save(date(2026, 12, 4), 0, in: context)) { error in
            XCTAssertEqual(error as? BodyWeightWritingError, .invalidValue)
        }
        XCTAssertThrowsError(try save(date(2026, 12, 4), 65_005, in: context), "小数第3位がある値は保存しない")
        // 今日（ローカル日付）は記録できる
        try save(date(2026, 12, 4, 23), 65_000, in: context)
        XCTAssertEqual(try all(context).map(\.day), ["2026-12-04"])
    }

    func testOverwriteIsRejectedWhenConfirmedRecordChangedOrDisappeared() throws {
        let context = try makeContext()
        try save(date(2026, 12, 3), 65_400, in: context)
        let confirmed = try XCTUnwrap(try all(context).first).snapshot

        // 確認の後に値が変わっていたら、新しい値で確認し直してもらう
        let entry = try XCTUnwrap(try all(context).first)
        try save(date(2026, 12, 3), 66_000, editing: entry.snapshot, in: context)
        XCTAssertThrowsError(try save(date(2026, 12, 3), 64_000, overwriting: confirmed, in: context)) { error in
            guard case .alreadyRecorded(let latest)? = error as? BodyWeightWritingError else { return XCTFail("\(error)") }
            XCTAssertEqual(latest.scaledValue, 66_000)
        }

        // 確認の後に消えていたら、保存しない
        let latest = try XCTUnwrap(try all(context).first).snapshot
        try BodyWeightWriting.delete(latest, in: context)
        XCTAssertThrowsError(try save(date(2026, 12, 3), 64_000, overwriting: latest, in: context)) { error in
            XCTAssertEqual(error as? BodyWeightWritingError, .changed)
        }
        XCTAssertTrue(try all(context).isEmpty)
    }

    // MARK: - 編集

    func testEditChangesValueAndDayAndRejectsStaleSnapshot() throws {
        let context = try makeContext()
        try save(date(2026, 12, 1), 65_000, in: context)
        let original = try XCTUnwrap(try all(context).first).snapshot

        try save(date(2026, 12, 2), 64_500, editing: original, in: context)
        let edited = try XCTUnwrap(try all(context).first)
        XCTAssertEqual(edited.id, original.id)
        XCTAssertEqual(edited.day, "2026-12-02")
        XCTAssertEqual(edited.scaledValue, 64_500)

        // 確認した時点の内容（古い値）での編集は保存しない
        XCTAssertThrowsError(try save(date(2026, 12, 2), 63_000, editing: original, in: context)) { error in
            XCTAssertEqual(error as? BodyWeightWritingError, .changed)
        }
        XCTAssertEqual(try all(context).first?.scaledValue, 64_500)
    }

    func testEditMovingOntoRecordedDayNeedsConfirmationAndKeepsEditedRecord() throws {
        let context = try makeContext()
        try save(date(2026, 12, 1), 65_000, in: context)
        try save(date(2026, 12, 2), 64_000, in: context)
        let records = try all(context)
        let moving = records[0].snapshot
        let target = records[1].snapshot

        XCTAssertThrowsError(try save(date(2026, 12, 2), 65_200, editing: moving, in: context)) { error in
            XCTAssertEqual(error as? BodyWeightWritingError, .alreadyRecorded(target))
        }
        XCTAssertEqual(try all(context).count, 2, "確認前は何も変えない")

        try save(date(2026, 12, 2), 65_200, editing: moving, overwriting: target, in: context)
        let after = try all(context)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first?.id, moving.id)
        XCTAssertEqual(after.first?.day, "2026-12-02")
        XCTAssertEqual(after.first?.scaledValue, 65_200)
    }

    func testEditKeepingSameDayDoesNotConflictWithItself() throws {
        let context = try makeContext()
        try save(date(2026, 12, 1), 65_000, in: context)
        let original = try XCTUnwrap(try all(context).first).snapshot
        try save(date(2026, 12, 1), 65_100, editing: original, in: context)
        XCTAssertEqual(try all(context).map(\.scaledValue), [65_100])
    }

    // MARK: - 削除

    func testDeleteOnlyWhenUnchanged() throws {
        let context = try makeContext()
        try save(date(2026, 12, 1), 65_000, in: context)
        let original = try XCTUnwrap(try all(context).first).snapshot
        let stale = BodyWeightSnapshot(id: original.id, day: original.day, scaledValue: 64_000)
        XCTAssertThrowsError(try BodyWeightWriting.delete(stale, in: context)) { error in
            XCTAssertEqual(error as? BodyWeightWritingError, .changed)
        }
        XCTAssertEqual(try all(context).count, 1)
        try BodyWeightWriting.delete(original, in: context)
        XCTAssertTrue(try all(context).isEmpty)
    }

    // MARK: - ファイルのストア

    func testFileStorePersistsAcrossReopenAndUsesItsOwnLockFile() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("MeleteBodyWeightTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: directory) }
        let url = directory.appendingPathComponent(BodyWeightStore.fileName)

        do {
            let context = ModelContext(try BodyWeightStore.makeContainer(url: url))
            XCTAssertEqual(StoreWriteLock.lockFileURL(for: context)?.lastPathComponent, "MeleteBodyWeight.store" + StoreWriteLock.lockFileSuffix,
                           "運動記録のストアとは別のロックファイルを使う")
            try save(date(2026, 12, 2), 65_400, in: context)
        }
        let reopened = ModelContext(try BodyWeightStore.makeContainer(url: url))
        let records = try all(reopened)
        XCTAssertEqual(records.map(\.day), ["2026-12-02"])
        XCTAssertEqual(records.map(\.scaledValue), [65_400])
    }

    func testIsolatedStoreDirectoryMayContainBodyWeightStore() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent("MeleteBodyWeightRoot-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(manager.createFile(atPath: root.appendingPathComponent(UITestStoreIsolation.rootMarker).path,
                                         contents: Data("Melete UI test root v1".utf8), attributes: [.posixPermissions: 0o600]))
        let store = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: store, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(manager.createFile(atPath: store.appendingPathComponent(UITestStoreIsolation.storeMarker).path,
                                         contents: Data(UUID().uuidString.utf8), attributes: [.posixPermissions: 0o600]))
        // 目標のストア（GoalStore）も同じフォルダに作られる
        for name in [BodyWeightStore.fileName, BodyWeightStore.fileName + "-wal", BodyWeightStore.fileName + "-shm",
                     BodyWeightStore.fileName + StoreWriteLock.lockFileSuffix,
                     GoalStore.fileName, GoalStore.fileName + "-wal", GoalStore.fileName + "-shm",
                     GoalStore.fileName + StoreWriteLock.lockFileSuffix] {
            XCTAssertTrue(manager.createFile(atPath: store.appendingPathComponent(name).path, contents: Data(), attributes: [.posixPermissions: 0o600]))
        }
        let arguments = ["--melete-ui-test-root", root.path, "--melete-ui-test-store", store.path]
        XCTAssertEqual(UITestStoreIsolation.storeURL(arguments: arguments)?.lastPathComponent, "Melete.store",
                       "体重のストアがある隔離ストアも開ける")
    }
}
