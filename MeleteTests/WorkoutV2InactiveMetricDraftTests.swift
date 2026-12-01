import XCTest
import SwiftData
@testable import Melete

/// 非表示（isActive == false）の項目だけが別contextで変わったとき、V2の下書き作成・保存を不要に拒否しないことを確かめる。
/// 使用中の項目の集まりが変わった（非表示→使用中）ときは、これまでどおり拒否する。
/// ストアはすべてシステム一時ディレクトリの合成ストアを使う。
@MainActor
final class WorkoutV2InactiveMetricDraftTests: XCTestCase {
    private struct Fixture {
        let configuration: ModelConfiguration
        let schema: Schema
        let contextA: ModelContext
        let exerciseA: Exercise
        let weight: MetricDefinition
        let memo: MetricDefinition
    }

    // 使用中の「重量」と非表示の「メモ量」を持つ種目を、合成ストアに保存する
    private func makeFixture(name: String) throws -> Fixture {
        let schema = Schema(versionedSchema: MeleteSchemaV2.self)
        let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeleteV2InactiveMetric-\(UUID().uuidString).sqlite")
        let configuration = ModelConfiguration(
            "MeleteV2InactiveMetric-\(UUID().uuidString)", schema: schema, url: storeURL, cloudKitDatabase: .none
        )
        let containerA = try ModelContainer(for: schema, configurations: [configuration])
        let contextA = ModelContext(containerA)
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: false, sortOrder: 0)
        let memo = MetricDefinition(name: "メモ量", unit: "pt", allowsDecimal: false, isRequired: false, sortOrder: 1)
        memo.isActive = false
        let exercise = Exercise(name: name, metrics: [weight, memo])
        contextA.insert(exercise)
        try contextA.save()
        return Fixture(configuration: configuration, schema: schema, contextA: contextA,
                       exerciseA: exercise, weight: weight, memo: memo)
    }

    // 別containerのcontextで、非表示の項目を変更して保存する
    private func editMemoInAnotherContext(_ fixture: Fixture, _ change: (inout MetricDefinitionDraft) -> Void) throws {
        let containerB = try ModelContainer(for: fixture.schema, configurations: [fixture.configuration])
        let contextB = ModelContext(containerB)
        let exerciseB = try XCTUnwrap(try contextB.fetch(FetchDescriptor<Exercise>()).first { $0.id == fixture.exerciseA.id })
        var drafts = try MetricDefinitionEditingV2.draft(for: exerciseB, in: contextB)
        let index = try XCTUnwrap(drafts.firstIndex { $0.id == fixture.memo.id })
        change(&drafts[index])
        try MetricDefinitionEditingV2.save(drafts, for: exerciseB, in: contextB)
        XCTAssertFalse(contextB.hasChanges)
    }

    private func savedValueCount(_ fixture: Fixture) throws -> Int {
        let container = try ModelContainer(for: fixture.schema, configurations: [fixture.configuration])
        return try ModelContext(container).fetch(FetchDescriptor<MetricValue>()).count
    }

    func testNewWorkoutDraftIsCreatedAndSavedAfterInactiveMetricRename() throws {
        let fixture = try makeFixture(name: "非表示項目の改名後に新規記録")
        try editMemoInAnotherContext(fixture) { $0.name = "メモ量（改）" }

        var entry = try WorkoutCreationV2.makeEntryDraft(for: fixture.exerciseA, in: fixture.contextA)
        entry.sets[0].values[fixture.weight.id] = "40"
        _ = try WorkoutCreationV2.save(day: Date(timeIntervalSince1970: 1_700_000_000), entries: [entry], in: fixture.contextA)
        XCTAssertFalse(fixture.contextA.hasChanges)
        XCTAssertEqual(try savedValueCount(fixture), 1, "使用中の重量の値だけを保存する")
    }

    func testExistingNewWorkoutDraftIsSavedAfterInactiveMetricRename() throws {
        let fixture = try makeFixture(name: "下書き作成後に非表示項目を改名")
        var entry = try WorkoutCreationV2.makeEntryDraft(for: fixture.exerciseA, in: fixture.contextA)
        entry.sets[0].values[fixture.weight.id] = "42.5"
        try editMemoInAnotherContext(fixture) { $0.unit = "点" }

        _ = try WorkoutCreationV2.save(day: Date(timeIntervalSince1970: 1_700_000_000), entries: [entry], in: fixture.contextA)
        XCTAssertEqual(try savedValueCount(fixture), 1)
    }

    func testSetAdditionDraftIsCreatedAndSavedAfterInactiveMetricRename() throws {
        let fixture = try makeFixture(name: "非表示項目の改名後にセット追加")
        var entry = try WorkoutCreationV2.makeEntryDraft(for: fixture.exerciseA, in: fixture.contextA)
        entry.sets[0].values[fixture.weight.id] = "50"
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = try WorkoutCreationV2.save(day: day, entries: [entry], in: fixture.contextA)
        let record = try XCTUnwrap(workout.records.first)
        try editMemoInAnotherContext(fixture) { $0.name = "メモ量（改）" }

        var addition = try XCTUnwrap(
            try WorkoutValueEditingV2.appendSetDraft(for: record, exercise: fixture.exerciseA, in: fixture.contextA)
        )
        addition.values[fixture.weight.id] = "55"
        try WorkoutValueEditingV2.save([], additions: [addition], day: day, to: workout,
                                       exercises: [fixture.exerciseA], in: fixture.contextA)
        XCTAssertFalse(fixture.contextA.hasChanges)
        XCTAssertEqual(try savedValueCount(fixture), 2, "追加したセットの重量の値が保存される")
    }

    // 対照：非表示の項目が使用中になったら、使用中の項目の集まりが変わるので拒否する
    func testNewWorkoutDraftIsRejectedWhenInactiveMetricBecomesActive() throws {
        let fixture = try makeFixture(name: "非表示項目が使用中に変わる")
        try editMemoInAnotherContext(fixture) { $0.isActive = true }

        XCTAssertThrowsError(try WorkoutCreationV2.makeEntryDraft(for: fixture.exerciseA, in: fixture.contextA)) { error in
            guard case WorkoutCreationV2Error.missingReference = error else {
                return XCTFail("使用中の項目の変化はmissingReferenceで拒否する: \(error)")
            }
        }
        XCTAssertEqual(try savedValueCount(fixture), 0)
    }

    func testExistingNewWorkoutDraftIsRejectedWhenInactiveMetricBecomesActive() throws {
        let fixture = try makeFixture(name: "下書き作成後に非表示項目が使用中に変わる")
        var entry = try WorkoutCreationV2.makeEntryDraft(for: fixture.exerciseA, in: fixture.contextA)
        entry.sets[0].values[fixture.weight.id] = "60"
        try editMemoInAnotherContext(fixture) { $0.isActive = true }

        XCTAssertThrowsError(
            try WorkoutCreationV2.save(day: Date(timeIntervalSince1970: 1_700_000_000), entries: [entry], in: fixture.contextA)
        )
        XCTAssertFalse(fixture.contextA.hasChanges, "拒否後にcontextはclean")
        XCTAssertEqual(try savedValueCount(fixture), 0)
    }

    func testSetAdditionDraftIsRejectedWhenInactiveMetricBecomesActive() throws {
        let fixture = try makeFixture(name: "セット追加前に非表示項目が使用中に変わる")
        var entry = try WorkoutCreationV2.makeEntryDraft(for: fixture.exerciseA, in: fixture.contextA)
        entry.sets[0].values[fixture.weight.id] = "65"
        let workout = try WorkoutCreationV2.save(day: Date(timeIntervalSince1970: 1_700_000_000), entries: [entry], in: fixture.contextA)
        let record = try XCTUnwrap(workout.records.first)
        try editMemoInAnotherContext(fixture) { $0.isActive = true }

        XCTAssertThrowsError(
            try WorkoutValueEditingV2.appendSetDraft(for: record, exercise: fixture.exerciseA, in: fixture.contextA)
        ) { error in
            guard case WorkoutValueEditError.metricsChanged = error else {
                return XCTFail("使用中の項目の変化はmetricsChangedで拒否する: \(error)")
            }
        }
        XCTAssertEqual(try savedValueCount(fixture), 1)
    }
}
