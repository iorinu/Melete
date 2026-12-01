import XCTest
import SwiftData
@testable import Melete

/// StoreWriteLockのテスト。別のMeleteプロセスが保存中の状態は、同じロックファイルを別に開いてflockで再現する
/// （flockは開いたファイルごとのロックなので、同じプロセスからでも別プロセスと同じように衝突する）。
/// ストアはすべてシステム一時ディレクトリの合成ストアを使う。
@MainActor
final class StoreWriteLockTests: XCTestCase {
    private var savedTimeout: TimeInterval = 3

    override func setUp() async throws {
        savedTimeout = StoreWriteLock.waitTimeout
        StoreWriteLock.waitTimeout = 0.2
    }

    override func tearDown() async throws {
        StoreWriteLock.waitTimeout = savedTimeout
    }

    private func makeContext() throws -> (ModelContext, URL) {
        let schema = Schema(versionedSchema: MeleteSchemaV2.self)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeleteStoreWriteLock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let storeURL = directory.appendingPathComponent("Melete.store")
        let configuration = ModelConfiguration("MeleteStoreWriteLock-\(UUID().uuidString)", schema: schema,
                                               url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return (ModelContext(container), storeURL)
    }

    // 別プロセスの保存中を再現する。戻り値をcloseするとロックが外れる
    private func holdLockAsAnotherProcess(_ context: ModelContext) throws -> Int32 {
        let url = try XCTUnwrap(StoreWriteLock.lockFileURL(for: context))
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        return descriptor
    }

    private func canLockAsAnotherProcess(_ context: ModelContext) throws -> Bool {
        let descriptor = try holdLockAsAnotherProcessIfFree(context)
        defer { if descriptor >= 0 { close(descriptor) } }
        return descriptor >= 0
    }

    private func holdLockAsAnotherProcessIfFree(_ context: ModelContext) throws -> Int32 {
        let url = try XCTUnwrap(StoreWriteLock.lockFileURL(for: context))
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return -1 }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); return -1 }
        return descriptor
    }

    func testLockFileSitsNextToStoreAndInMemoryStoreIsNotLocked() throws {
        let (context, storeURL) = try makeContext()
        XCTAssertEqual(StoreWriteLock.lockFileURL(for: context)?.path, storeURL.path + StoreWriteLock.lockFileSuffix)

        let schema = Schema(versionedSchema: MeleteSchemaV2.self)
        let memory = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let memoryContext = ModelContext(memory)
        XCTAssertNil(StoreWriteLock.lockFileURL(for: memoryContext))
        XCTAssertEqual(try StoreWriteLock.withLock(for: memoryContext) { 1 }, 1, "メモリ上だけのストアはロックせずに実行する")
    }

    func testLockIsReentrantAndReleasedAfterBody() throws {
        let (context, _) = try makeContext()
        let result = try StoreWriteLock.withLock(for: context) {
            XCTAssertFalse(try canLockAsAnotherProcess(context), "実行中は別プロセスがロックできない")
            return try StoreWriteLock.withLock(for: context) { "入れ子" }
        }
        XCTAssertEqual(result, "入れ子", "同じプロセス内の入れ子は待たずに実行する")
        XCTAssertTrue(try canLockAsAnotherProcess(context), "終わったらロックを外す")

        // 中でエラーになってもロックを外す
        struct Synthetic: Error {}
        XCTAssertThrowsError(try StoreWriteLock.withLock(for: context) { throw Synthetic() })
        XCTAssertTrue(try canLockAsAnotherProcess(context))
    }

    func testBusyLockRejectsWithoutRunningBody() throws {
        let (context, _) = try makeContext()
        let other = try holdLockAsAnotherProcess(context)
        defer { close(other) }
        var ran = false
        XCTAssertThrowsError(try StoreWriteLock.withLock(for: context) { ran = true }) { error in
            XCTAssertEqual(error as? StoreWriteLockError, .busy)
        }
        XCTAssertFalse(ran, "ロックが取れなければ照合も保存もしない")
    }

    func testWaitsForAnotherProcessThatFinishesWithinTimeout() throws {
        StoreWriteLock.waitTimeout = 2
        let (context, _) = try makeContext()
        let other = try holdLockAsAnotherProcess(context)
        // 別プロセスの保存が少し後に終わる状況。待っている間はメインスレッドが止まるので、別スレッドで外す
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { close(other) }
        XCTAssertEqual(try StoreWriteLock.withLock(for: context) { 1 }, 1)
    }

    // 作成・編集・削除の各入口が、別プロセスの保存中は何も変えずに拒否することを確かめる
    func testWriteEntryPointsRejectWhileAnotherProcessIsSaving() throws {
        let (context, storeURL) = try makeContext()
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: false, sortOrder: 0)
        let exercise = Exercise(name: "ロック確認種目", metrics: [weight])
        context.insert(exercise)
        try context.save()
        var entry = try WorkoutCreationV2.makeEntryDraft(for: exercise, in: context)
        entry.sets[0].values[weight.id] = "10"
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = try WorkoutCreationV2.save(day: day, entries: [entry], in: context)
        let record = try XCTUnwrap(workout.records.first)
        let deletion = try WorkoutDeletionV2.captureWorkoutDeletionTarget(workout: workout, in: context)
        var addition = try XCTUnwrap(try WorkoutValueEditingV2.appendSetDraft(for: record, exercise: exercise, in: context))
        addition.values[weight.id] = "12"
        var metricDrafts = try MetricDefinitionEditingV2.draft(for: exercise, in: context)
        metricDrafts[0].unit = "lb"

        let other = try holdLockAsAnotherProcess(context)
        defer { close(other) }
        func assertBusy(_ label: String, _ action: () throws -> Void) {
            XCTAssertThrowsError(try action(), label) { error in
                XCTAssertEqual(error as? StoreWriteLockError, .busy, label)
            }
            XCTAssertFalse(context.hasChanges, "\(label): contextは変更しない")
        }
        assertBusy("新規記録") { _ = try WorkoutCreationV2.save(day: day, entries: [entry], in: context) }
        assertBusy("セット追加") {
            try WorkoutValueEditingV2.save([], additions: [addition], day: day, to: workout, exercises: [exercise], in: context)
        }
        assertBusy("項目定義の編集") { try MetricDefinitionEditingV2.save(metricDrafts, for: exercise, in: context) }
        assertBusy("記録の削除") { try WorkoutDeletionV2.delete(deletion, in: context) }

        // 別のcontainerで読み直し、どれも保存されていないことを確かめる
        let schema = Schema(versionedSchema: MeleteSchemaV2.self)
        let verification = ModelContext(try ModelContainer(for: schema, configurations: [
            ModelConfiguration("MeleteStoreWriteLockVerify-\(UUID().uuidString)", schema: schema, url: storeURL, cloudKitDatabase: .none)
        ]))
        XCTAssertEqual(try verification.fetch(FetchDescriptor<Workout>()).count, 1)
        XCTAssertEqual(try verification.fetch(FetchDescriptor<SetRecord>()).count, 1)
        XCTAssertEqual(try verification.fetch(FetchDescriptor<MetricDefinition>()).first?.unit, "kg")
    }

    func testIsolatedStoreDirectoryMayContainLockFile() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent("MeleteStoreWriteLockRoot-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(manager.createFile(atPath: root.appendingPathComponent(UITestStoreIsolation.rootMarker).path,
                                         contents: Data("Melete UI test root v1".utf8), attributes: [.posixPermissions: 0o600]))
        let store = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: store, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(manager.createFile(atPath: store.appendingPathComponent(UITestStoreIsolation.storeMarker).path,
                                         contents: Data(UUID().uuidString.utf8), attributes: [.posixPermissions: 0o600]))
        XCTAssertTrue(manager.createFile(atPath: store.appendingPathComponent("Melete.store" + StoreWriteLock.lockFileSuffix).path,
                                         contents: Data(), attributes: [.posixPermissions: 0o600]))
        let arguments = ["--melete-ui-test-root", root.path, "--melete-ui-test-store", store.path]
        XCTAssertEqual(UITestStoreIsolation.storeURL(arguments: arguments)?.lastPathComponent, "Melete.store",
                       "ロックファイルが残っている隔離ストアも開ける")

        // 一覧にない名前のファイルは、これまでどおり拒否する
        XCTAssertTrue(manager.createFile(atPath: store.appendingPathComponent("Melete.store-unknown").path,
                                         contents: Data(), attributes: [.posixPermissions: 0o600]))
        XCTAssertNil(UITestStoreIsolation.storeURL(arguments: arguments))
    }
}
