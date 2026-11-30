import XCTest
import SwiftData
@testable import Melete

// AIの候補に含めた「新しい種目」を、記録と一緒に承認・保存する流れの合成in-memoryテスト。
// 確認中はどこにも保存しないこと、承認時に種目と記録を1回の保存でまとめて確定すること、
// 失敗・キャンセル時にどちらも残らないこと、形式・内容の不正を拒否することを確かめる。
// 実データ・通常ストア・ネットワークは一切使わない
@MainActor
final class AIWorkoutProposalNewExerciseTests: XCTestCase {
    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let existing: Exercise
        let weight: MetricDefinition
        let reps: MetricDefinition
    }

    private struct SyntheticPersistError: Error {}

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        return calendar
    }

    private let pastDay = "2026-01-15"
    private let newName = "合成新種目"

    private func makeFixture() throws -> Fixture {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("AIWorkoutProposalNewExercise-\(UUID())", schema: schema,
                                               isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let reps = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)
        let existing = Exercise(name: "合成既存種目", metrics: [weight, reps])
        let archived = Exercise(name: "合成アーカイブ種目", metrics: [
            MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 0),
        ])
        archived.isArchived = true
        context.insert(existing)
        context.insert(archived)
        try context.save()
        return Fixture(container: container, context: context, existing: existing, weight: weight, reps: reps)
    }

    // MARK: - 候補JSON

    private func newExerciseJSON(name: String? = nil, metrics: [[String: Any]]? = nil) -> [String: Any] {
        ["name": name ?? newName, "metrics": metrics ?? [
            ["name": "重量", "unit": "kg", "allowsDecimal": true, "isRequired": true],
            ["name": "回数", "unit": "回", "allowsDecimal": false, "isRequired": true],
            ["name": "メモ", "unit": "段階", "allowsDecimal": false, "isRequired": false],
        ]]
    }

    private func newEntry(sets: [[String: Any]]? = nil) -> [String: Any] {
        ["useNewExercise": true, "sets": sets ?? Array(repeating: ["values": [
            ["newMetricIndex": 0, "value": "60", "unit": "kg"],
            ["newMetricIndex": 1, "value": "5", "unit": "回"],
        ]], count: 3)]
    }

    private func existingEntry(_ fixture: Fixture) -> [String: Any] {
        ["exerciseID": fixture.existing.id.uuidString, "sets": [["values": [
            ["metricID": fixture.weight.id.uuidString, "value": "40", "unit": "kg"],
            ["metricID": fixture.reps.id.uuidString, "value": "10", "unit": "回"],
        ]]]]
    }

    private func proposalData(newExercise: [String: Any]? = nil, entries: [[String: Any]]) throws -> Data {
        var object: [String: Any] = ["kind": "createWorkout", "day": pastDay, "entries": entries]
        if let newExercise { object["newExercise"] = newExercise }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func standardData() throws -> Data {
        try proposalData(newExercise: newExerciseJSON(), entries: [newEntry()])
    }

    // MARK: - 補助

    private func exercises(_ fixture: Fixture) throws -> [Exercise] {
        try ModelContext(fixture.container).fetch(FetchDescriptor<Exercise>())
    }

    private func workoutCount(_ fixture: Fixture) throws -> Int {
        try ModelContext(fixture.container).fetchCount(FetchDescriptor<Workout>())
    }

    private func beginReview(_ fixture: Fixture, data: Data) throws
        -> (coordinator: AIWorkoutProposalCoordinator, requestID: UUID, review: AIWorkoutProposalReview) {
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        let review = try coordinator.review(for: request.id, proposal: AIWorkoutProposal.decode(from: data),
                                            in: fixture.context, calendar: calendar)
        return (coordinator, request.id, review)
    }

    private func assertRejected(
        _ fixture: Fixture,
        _ expected: AIWorkoutProposalError,
        file: StaticString = #filePath,
        line: UInt = #line,
        data: () throws -> Data
    ) throws {
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        XCTAssertThrowsError(try coordinator.review(for: request.id, proposal: AIWorkoutProposal.decode(from: data()),
                                                    in: fixture.context, calendar: calendar),
                             file: file, line: line) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, expected, "\(error)", file: file, line: line)
        }
        XCTAssertFalse(fixture.context.hasChanges, file: file, line: line)
        XCTAssertEqual(try exercises(fixture).count, 2, "種目を作らない", file: file, line: line)
        XCTAssertEqual(try workoutCount(fixture), 0, file: file, line: line)
    }

    private func assertMalformed(_ data: Data, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try AIWorkoutProposal.decode(from: data), file: file, line: line) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .malformed, file: file, line: line)
        }
    }

    // MARK: - 確認中は保存しない

    func testReviewShowsNewExerciseDefinitionWithoutSavingAnything() throws {
        let fixture = try makeFixture()
        let (_, _, review) = try beginReview(fixture, data: standardData())

        let definition = try XCTUnwrap(review.newExercise)
        XCTAssertEqual(definition.name, newName)
        XCTAssertEqual(definition.metrics.map(\.name), ["重量", "回数", "メモ"])
        XCTAssertEqual(definition.metrics.map(\.unit), ["kg", "回", "段階"])
        XCTAssertEqual(definition.metrics.map(\.allowsDecimal), [true, false, false])
        XCTAssertEqual(definition.metrics.map(\.isRequired), [true, true, false])
        XCTAssertEqual(review.entries.count, 1)
        XCTAssertEqual(review.entries.first?.exerciseID, definition.id)
        XCTAssertEqual(review.entries.first?.metricSnapshots.map(\.id), definition.metrics.map(\.id),
                       "newMetricIndexの順番どおりに項目を対応させる")
        XCTAssertEqual(review.entries.first?.sets.first?.values[definition.metrics[0].id], "60")
        XCTAssertNil(review.entries.first?.sets.first?.values[definition.metrics[2].id], "任意項目の省略はnilのまま")
        XCTAssertFalse(fixture.context.hasChanges, "確認中はcontextに挿入しない")
        XCTAssertEqual(try exercises(fixture).count, 2)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    // MARK: - 承認・キャンセル

    func testApproveSavesNewExerciseAndWorkoutInOneSave() throws {
        let fixture = try makeFixture()
        let (coordinator, requestID, review) = try beginReview(fixture, data: standardData())
        let definition = try XCTUnwrap(review.newExercise)
        var saveCount = 0

        let workout = try coordinator.approve(requestID, in: fixture.context) { context in
            saveCount += 1
            try context.save()
        }

        XCTAssertEqual(saveCount, 1, "種目と記録を1回の保存で確定する")
        let stored = try exercises(fixture)
        XCTAssertEqual(stored.count, 3)
        let created = try XCTUnwrap(stored.first { $0.id == definition.id })
        XCTAssertEqual(created.name, newName)
        XCTAssertFalse(created.isArchived)
        let metrics = created.metrics.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(metrics.map(\.id), definition.metrics.map(\.id))
        XCTAssertEqual(metrics.map(\.name), ["重量", "回数", "メモ"])
        XCTAssertEqual(metrics.map(\.sortOrder), [0, 1, 2])
        XCTAssertTrue(metrics.allSatisfy(\.isActive))
        XCTAssertEqual(workout.records.count, 1)
        let record = try XCTUnwrap(workout.records.first)
        XCTAssertEqual(record.exerciseID, definition.id)
        XCTAssertEqual(record.sets.count, 3)
        let firstValues = try XCTUnwrap(record.sets.min { $0.sortOrder < $1.sortOrder }?.values)
        XCTAssertEqual(firstValues.first { $0.metricID == definition.metrics[0].id }?.scaledValue, 60_000)
        XCTAssertEqual(firstValues.first { $0.metricID == definition.metrics[1].id }?.scaledValue, 5_000)
        XCTAssertNil(firstValues.first { $0.metricID == definition.metrics[2].id }?.scaledValue)
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    func testExistingAndNewExerciseCanBeRecordedTogether() throws {
        let fixture = try makeFixture()
        let (coordinator, requestID, review) = try beginReview(
            fixture, data: proposalData(newExercise: newExerciseJSON(), entries: [existingEntry(fixture), newEntry()]))

        let workout = try coordinator.approve(requestID, in: fixture.context)

        XCTAssertEqual(Set(workout.records.map(\.exerciseID)),
                       Set([fixture.existing.id, try XCTUnwrap(review.newExercise).id]))
        XCTAssertEqual(try exercises(fixture).count, 3)
    }

    func testCancelCreatesNeitherExerciseNorWorkout() throws {
        let fixture = try makeFixture()
        let (coordinator, requestID, _) = try beginReview(fixture, data: standardData())

        try coordinator.cancel(requestID)

        XCTAssertEqual(try exercises(fixture).count, 2)
        XCTAssertEqual(try workoutCount(fixture), 0)
        XCTAssertFalse(fixture.context.hasChanges)
    }

    func testFailedSaveLeavesNeitherAndCanBeRetried() throws {
        let fixture = try makeFixture()
        let (coordinator, requestID, review) = try beginReview(fixture, data: standardData())

        XCTAssertThrowsError(try coordinator.approve(requestID, in: fixture.context) { _ in throw SyntheticPersistError() }) {
            XCTAssertTrue($0 is SyntheticPersistError)
        }
        XCTAssertEqual(try exercises(fixture).count, 2, "種目だけが保存されることはない")
        XCTAssertEqual(try workoutCount(fixture), 0)
        XCTAssertFalse(fixture.context.hasChanges, "失敗時はrollbackする")
        XCTAssertEqual(review.state, .pending, "確認中に戻して再試行できる")

        // 定義から作り直すので、同じreviewで再試行できる
        try coordinator.approve(requestID, in: fixture.context)
        XCTAssertEqual(try exercises(fixture).count, 3)
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    func testSameNameCreatedAfterReviewIsRejectedAtApproval() throws {
        let fixture = try makeFixture()
        let (coordinator, requestID, review) = try beginReview(fixture, data: standardData())
        // 確認中に、別の画面で同じ名前の種目が作られた（大文字・小文字や前後の空白だけが違う場合も同じ名前とみなす）
        let other = ModelContext(fixture.container)
        other.insert(Exercise(name: " \(newName) ", metrics: [
            MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 0),
        ]))
        try other.save()

        XCTAssertThrowsError(try coordinator.approve(requestID, in: fixture.context)) { error in
            guard case WorkoutCreationV1Error.duplicateExerciseName = error else {
                return XCTFail("duplicateExerciseNameで拒否されること: \(error)")
            }
        }
        XCTAssertEqual(try exercises(fixture).count, 3, "別の画面で作った種目だけが残る")
        XCTAssertEqual(try workoutCount(fixture), 0)
        XCTAssertEqual(review.state, .pending)
    }

    // MARK: - 内容の拒否

    func testNameMatchingExistingOrArchivedExerciseIsRejected() throws {
        let fixture = try makeFixture()
        for name in ["合成既存種目", "合成アーカイブ種目"] {
            try assertRejected(fixture, .newExerciseNameExists) {
                try proposalData(newExercise: newExerciseJSON(name: name), entries: [newEntry()])
            }
        }
        // 英字の大文字・小文字だけの違いも同じ名前として扱う
        let latin = ModelContext(fixture.container)
        latin.insert(Exercise(name: "Power Clean", metrics: [
            MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 0),
        ]))
        try latin.save()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        XCTAssertThrowsError(try coordinator.review(
            for: request.id,
            proposal: AIWorkoutProposal.decode(from: proposalData(newExercise: newExerciseJSON(name: "power clean"),
                                                                  entries: [newEntry()])),
            in: fixture.context, calendar: calendar)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .newExerciseNameExists)
        }
    }

    func testInvalidNewExerciseDefinitionsAreRejected() throws {
        let fixture = try makeFixture()
        let metric: (String, String) -> [String: Any] = { name, unit in
            ["name": name, "unit": unit, "allowsDecimal": false, "isRequired": true]
        }
        let cases: [(String, [String: Any])] = [
            ("空の名前", newExerciseJSON(name: "")),
            ("前後に空白", newExerciseJSON(name: " 合成新種目")),
            ("改行を含む", newExerciseJSON(name: "合成\n新種目")),
            ("項目なし", newExerciseJSON(metrics: [])),
            ("空の項目名", newExerciseJSON(metrics: [metric("", "回")])),
            ("空の単位", newExerciseJSON(metrics: [metric("回数", "")])),
            ("項目名の重複", newExerciseJSON(metrics: [metric("Reps", "回"), metric("reps", "回")])),
        ]
        for (label, definition) in cases {
            let entry = newEntry(sets: [["values": [["newMetricIndex": 0, "value": "5", "unit": "回"]]]])
            try assertRejected(fixture, .invalidNewExercise) {
                try proposalData(newExercise: definition, entries: [entry])
            }
            _ = label
        }
    }

    func testNewExerciseAndEntryMustCorrespondExactlyOnce() throws {
        let fixture = try makeFixture()
        // 定義だけで、どの記録からも使わない
        try assertRejected(fixture, .newExerciseMismatch) {
            try proposalData(newExercise: newExerciseJSON(), entries: [existingEntry(fixture)])
        }
        // 定義なしで使う
        try assertRejected(fixture, .newExerciseMismatch) {
            try proposalData(entries: [newEntry()])
        }
        // 2つの記録から使う
        try assertRejected(fixture, .newExerciseMismatch) {
            try proposalData(newExercise: newExerciseJSON(), entries: [newEntry(), newEntry()])
        }
    }

    func testMetricReferencesMustMatchExerciseKind() throws {
        let fixture = try makeFixture()
        // 新しい種目の記録で、登録済みの項目IDを使う
        try assertRejected(fixture, .unknownMetric) {
            try proposalData(newExercise: newExerciseJSON(), entries: [newEntry(sets: [["values": [
                ["metricID": fixture.weight.id.uuidString, "value": "60", "unit": "kg"],
            ]]])])
        }
        // 範囲外の番号
        try assertRejected(fixture, .unknownMetric) {
            try proposalData(newExercise: newExerciseJSON(), entries: [newEntry(sets: [["values": [
                ["newMetricIndex": 0, "value": "60", "unit": "kg"],
                ["newMetricIndex": 1, "value": "5", "unit": "回"],
                ["newMetricIndex": 3, "value": "1", "unit": "段階"],
            ]]])])
        }
        // 登録済みの種目の記録で、番号を使う
        try assertRejected(fixture, .unknownMetric) {
            try proposalData(entries: [["exerciseID": fixture.existing.id.uuidString, "sets": [["values": [
                ["newMetricIndex": 0, "value": "60", "unit": "kg"],
            ]]]]])
        }
    }

    func testNewExerciseValuesUseSameValueRules() throws {
        let fixture = try makeFixture()
        try assertRejected(fixture, .unitMismatch) {
            try proposalData(newExercise: newExerciseJSON(), entries: [newEntry(sets: [["values": [
                ["newMetricIndex": 0, "value": "60", "unit": "lb"],
                ["newMetricIndex": 1, "value": "5", "unit": "回"],
            ]]])])
        }
        try assertRejected(fixture, .missingRequiredValue) {
            try proposalData(newExercise: newExerciseJSON(), entries: [newEntry(sets: [["values": [
                ["newMetricIndex": 0, "value": "60", "unit": "kg"],
            ]]])])
        }
        try assertRejected(fixture, .invalidValue) {
            try proposalData(newExercise: newExerciseJSON(), entries: [newEntry(sets: [["values": [
                ["newMetricIndex": 0, "value": "60", "unit": "kg"],
                ["newMetricIndex": 1, "value": "5.5", "unit": "回"],
            ]]])])
        }
    }

    // MARK: - 形式の拒否

    func testAmbiguousReferencesAreMalformed() throws {
        let fixture = try makeFixture()
        let bothExercise: [String: Any] = ["exerciseID": fixture.existing.id.uuidString, "useNewExercise": true,
                                           "sets": [["values": [["newMetricIndex": 0, "value": "1", "unit": "kg"]]]]]
        let falseFlag: [String: Any] = ["useNewExercise": false, "sets": [["values": [
            ["metricID": fixture.weight.id.uuidString, "value": "1", "unit": "kg"],
        ]]]]
        let neither: [String: Any] = ["sets": [["values": [["newMetricIndex": 0, "value": "1", "unit": "kg"]]]]]
        let bothMetric: [String: Any] = ["useNewExercise": true, "sets": [["values": [
            ["metricID": fixture.weight.id.uuidString, "newMetricIndex": 0, "value": "1", "unit": "kg"],
        ]]]]
        for entry in [bothExercise, falseFlag, neither, bothMetric] {
            assertMalformed(try proposalData(newExercise: newExerciseJSON(), entries: [entry]))
        }
        // 新しい種目の定義に知らないキーがある
        var unknownKey = newExerciseJSON()
        unknownKey["archived"] = true
        assertMalformed(try proposalData(newExercise: unknownKey, entries: [newEntry()]))
    }

    func testNewExerciseLimits() throws {
        let tooMany = (0...AIWorkoutProposalLimits.maxNewExerciseMetrics).map {
            ["name": "項目\($0)", "unit": "回", "allowsDecimal": false, "isRequired": false] as [String: Any]
        }
        XCTAssertThrowsError(try AIWorkoutProposal.decode(from: proposalData(
            newExercise: newExerciseJSON(metrics: tooMany), entries: [newEntry()]))) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .limitExceeded(.newExerciseMetrics))
        }
        let longName = String(repeating: "あ", count: AIWorkoutProposalLimits.maxNameBytes / 3 + 1)
        XCTAssertThrowsError(try AIWorkoutProposal.decode(from: proposalData(
            newExercise: newExerciseJSON(name: longName), entries: [newEntry()]))) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .limitExceeded(.nameLength))
        }
    }
}
