import XCTest
import SQLite3
import SwiftData
@testable import Melete

/// 以前の場所（Application Support直下）から専用のフォルダへのデータの移行のテスト。
/// テスト専用の一時フォルダだけを使い、実データの場所には触れない
@MainActor
final class LegacyStoreMigrationTests: XCTestCase {
    private var root: URL!
    private var legacy: URL { root.appendingPathComponent("ApplicationSupport", isDirectory: true) }
    private var location: MeleteStoreLocation { MeleteStoreLocation(directory: legacy.appendingPathComponent(MeleteStoreLocation.folderName, isDirectory: true)) }
    private let calendar = WorkoutCalendarLogic.calendar(timeZone: TimeZone(identifier: "Asia/Tokyo")!)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MeleteLegacyMigration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // 以前の版と同じく、Application Support直下の default.store に運動記録を作る（コンテナは開いたまま返す）
    private func makeLegacyWorkoutStore(weight: String = "82.5") throws -> ModelContainer {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: legacy.appendingPathComponent("default.store"), cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let metric = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let exercise = Exercise(name: "合成ベンチ", metrics: [metric])
        context.insert(exercise)
        try context.save()
        var entry = WorkoutEntryDraft(exercise: exercise)
        entry.sets[0].values = [metric.id: weight]
        _ = try WorkoutCreationV1.save(day: .now, entries: [entry], in: context, calendar: calendar)
        return container
    }

    private func openWorkouts(at url: URL) throws -> [Workout] {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
        return try ModelContext(container).fetch(FetchDescriptor<Workout>())
    }

    private func fileData(_ name: String) -> Data? {
        FileManager.default.contents(atPath: legacy.appendingPathComponent(name).path)
    }

    func testStartupMigrationFailureHasIndependentEnglishAndJapaneseMessages() {
        let sourceDirectory = URL(fileURLWithPath: "/synthetic/Application Support", isDirectory: true)
        let error = LegacyStoreMigrationError.copyFailed("default.store")
        let sourcePath = sourceDirectory.appendingPathComponent("default.store").path
        let expectedEnglish = "Couldn't migrate the data from its previous location (\(sourcePath)). Migration failed. The original data has not been changed or deleted. Quit any other running copies of Melete, then open the app again."
        let expectedJapanese = "以前の場所（\(sourcePath)）のデータを移行できませんでした。移行に失敗しました。元データは変更・削除していません。他のMeleteを終了してから、もう一度起動してください。"

        let english = L10n.localizer(for: .english)
        let japanese = L10n.localizer(for: .japanese)
        LocalizationAssertion.equal(english.format("startup.error.legacyStoreMigrationFailed", sourcePath), expectedEnglish,
                                    key: "startup.error.legacyStoreMigrationFailed", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.format("startup.error.legacyStoreMigrationFailed", sourcePath), expectedJapanese,
                                    key: "startup.error.legacyStoreMigrationFailed", language: .japanese, localizer: japanese)
        XCTAssertEqual(StartupErrorMessage.description(for: error, legacyDirectory: sourceDirectory),
                       english.format("startup.error.legacyStoreMigrationFailed", sourcePath))
    }

    func testCopiesAllStoresIncludingUncheckpointedChangesAndLeavesLegacyUntouched() throws {
        // コンテナを開いたまま（書き込みがWALに残ったまま）移行しても、内容がそろってコピーされること
        let legacyContainer = try makeLegacyWorkoutStore()
        let weightContainer = try BodyWeightStore.makeContainer(url: legacy.appendingPathComponent(BodyWeightStore.fileName))
        try BodyWeightWriting.save(day: .now, scaledValue: 65_400, editing: nil, overwriting: nil, in: ModelContext(weightContainer), calendar: calendar)
        let goalContainer = try GoalStore.makeContainer(url: legacy.appendingPathComponent(GoalStore.fileName))
        try GoalWriting.create(GoalDraft(kind: .frequency, daysPerWeek: 3), latestWeight: nil, in: ModelContext(goalContainer), calendar: calendar)
        let legacyBefore = fileData("default.store")

        let copied = try LegacyStoreMigration.migrateIfNeeded(legacyDirectory: legacy, location: location)
        XCTAssertEqual(copied, ["default.store", BodyWeightStore.fileName, GoalStore.fileName])

        let workouts = try openWorkouts(at: location.workoutStoreURL)
        XCTAssertEqual(workouts.count, 1)
        XCTAssertEqual(workouts.first?.records.first?.sets.first?.values.first?.scaledValue, 82_500)
        let weights = try ModelContext(try BodyWeightStore.makeContainer(url: location.bodyWeightStoreURL)).fetch(FetchDescriptor<BodyWeight>())
        XCTAssertEqual(weights.map(\.scaledValue), [65_400])
        let goals = try ModelContext(try GoalStore.makeContainer(url: location.goalStoreURL)).fetch(FetchDescriptor<Goal>())
        XCTAssertEqual(goals.map(\.daysPerWeek), [3])

        XCTAssertEqual(fileData("default.store"), legacyBefore, "以前の場所のファイルは変えない")
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("default.store").path), "以前の場所のファイルは消さない")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: location.directory.path).filter { $0.contains("-migrating-") }
        XCTAssertTrue(leftovers.isEmpty, "途中のファイルを残さない")
        _ = legacyContainer
    }

    func testForeignOrUnreadableFilesAreNotCopied() throws {
        // ほかのアプリの default.store（Meleteの表が無いSQLite）
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(legacy.appendingPathComponent("default.store").path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, "CREATE TABLE ZOTHER (Z_PK INTEGER PRIMARY KEY); INSERT INTO ZOTHER VALUES (1);", nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(database)
        // SQLiteとして読めないファイル
        FileManager.default.createFile(atPath: legacy.appendingPathComponent(GoalStore.fileName).path, contents: Data("not sqlite".utf8))

        let copied = try LegacyStoreMigration.migrateIfNeeded(legacyDirectory: legacy, location: location)
        XCTAssertTrue(copied.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.workoutStoreURL.path), "Meleteのものでないファイルはコピーしない")
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.goalStoreURL.path))
    }

    func testMigratesOnlyOnceAndNeverOverwritesNewStore() throws {
        _ = try makeLegacyWorkoutStore(weight: "82.5")
        try LegacyStoreMigration.migrateIfNeeded(legacyDirectory: legacy, location: location)

        // 新しい場所のデータを消しても、以前のデータを戻さない（移行済みの印）
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: location.workoutStoreURL.path + suffix) }
        XCTAssertTrue(try LegacyStoreMigration.migrateIfNeeded(legacyDirectory: legacy, location: location).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.workoutStoreURL.path))
    }

    func testExistingNewStoreIsKept() throws {
        _ = try makeLegacyWorkoutStore(weight: "82.5")
        // 新しい場所に既にデータがある（印は無い）
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        _ = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: location.workoutStoreURL, cloudKitDatabase: .none)])
        let copied = try LegacyStoreMigration.migrateIfNeeded(legacyDirectory: legacy, location: location)
        XCTAssertFalse(copied.contains("default.store"), "新しい場所のデータを上書きしない")
        XCTAssertTrue(try openWorkouts(at: location.workoutStoreURL).isEmpty)
    }

    func testFreshInstallCreatesFolderAndMarkerOnly() throws {
        XCTAssertTrue(try LegacyStoreMigration.migrateIfNeeded(legacyDirectory: legacy, location: location).isEmpty)
        let contents = try FileManager.default.contentsOfDirectory(atPath: location.directory.path)
        XCTAssertEqual(contents, [LegacyStoreMigration.markerFileName])
    }

    func testLockHeldByAnotherMeleteFailsWithoutCopying() throws {
        _ = try makeLegacyWorkoutStore()
        let lockPath = legacy.appendingPathComponent("default.store").path + StoreWriteLock.lockFileSuffix
        let descriptor = open(lockPath, O_RDWR | O_CREAT, 0o600)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer { close(descriptor) }
        // 同じプロセスでも、別に開いたファイルへのflockは衝突する（別のMeleteが保存中なのと同じ）
        XCTAssertThrowsError(try LegacyStoreMigration.migrateIfNeeded(legacyDirectory: legacy, location: location, lockTimeout: 0.1)) { error in
            XCTAssertEqual(error as? LegacyStoreMigrationError, .copyFailed("default.store"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.workoutStoreURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.directory.appendingPathComponent(LegacyStoreMigration.markerFileName).path),
                       "失敗したら移行済みにしない（次の起動でやり直す）")
    }
}
