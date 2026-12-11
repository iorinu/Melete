import XCTest
import SwiftData
@testable import Melete

/// AIによる既存の運動記録の変更（編集・削除）のテスト。
/// 直近の記録のカタログ、提案の読み込みと検証、確認画面用の内容、承認時の保存・削除、確認後の変更の拒否を確かめる。
/// ストアはすべてメモリ上だけの合成ストア
@MainActor
final class AIWorkoutRecordChangeTests: XCTestCase {
    private var context: ModelContext!
    private var exercise: Exercise!
    private var weight: MetricDefinition!
    private var reps: MetricDefinition!
    private var memo: MetricDefinition!
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()
    // 依頼時刻: 東京で 2026-03-14 12:00
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 3, day: 14, hour: 12))! }

    override func setUp() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
        weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        reps = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)
        memo = MetricDefinition(name: "補助", unit: "回", allowsDecimal: false, isRequired: false, sortOrder: 2)
        exercise = Exercise(name: "合成ベンチ", metrics: [weight, reps, memo])
        context.insert(exercise)
        try context.save()
    }

    // MARK: - 補助

    @discardableResult
    private func saveWorkout(day: Int, month: Int = 3, sets: [(String, String)], exercise: Exercise? = nil) throws -> Workout {
        let target = exercise ?? self.exercise!
        var entry = WorkoutEntryDraft(exercise: target)
        let metrics = target.metrics.sorted { $0.sortOrder < $1.sortOrder }
        entry.sets = sets.map { WorkoutSetDraft(values: [metrics[0].id: $0.0, metrics[1].id: $0.1]) }
        return try WorkoutCreationV1.save(day: calendar.date(from: DateComponents(year: 2026, month: month, day: day))!,
                                          entries: [entry], in: context, calendar: calendar)
    }

    private func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func sortedSets(_ workout: Workout) -> [SetRecord] {
        workout.records.flatMap(\.sets).sorted { $0.sortOrder < $1.sortOrder }
    }

    private func value(_ set: SetRecord, _ metric: MetricDefinition) -> MetricValue {
        set.values.first { $0.metricID == metric.id }!
    }

    private func makeSession(_ object: [String: Any], coordinator given: AIWorkoutProposalCoordinator? = nil)
        throws -> AIWorkoutProposalCoordinator.ReviewSession {
        let coordinator = given ?? AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: context, now: now, calendar: calendar, includeRecentWorkouts: true)
        return try coordinator.reviewSession(for: request.id, proposal: AIWorkoutProposal.decode(from: data(object)),
                                             in: context, calendar: calendar, now: now)
    }

    private func assertRejected(_ object: [String: Any], _ expected: AIWorkoutProposalError,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try makeSession(object), file: file, line: line) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, expected, "\(error)", file: file, line: line)
        }
        XCTAssertFalse(context.hasChanges, file: file, line: line)
    }

    // 別のcontext（=別の画面や別のMelete）で、値を書き換えて保存する
    private func changeValueElsewhere(_ valueID: UUID, to scaled: Int64) throws {
        let other = ModelContext(context.container)
        let value = try XCTUnwrap(try other.fetch(FetchDescriptor<MetricValue>()).first { $0.id == valueID })
        value.scaledValue = scaled
        try other.save()
    }

    // MARK: - 直近の記録のカタログ

    func testCatalogSendsOnlyFourteenDaysIncludingTodayNewestFirst() throws {
        let boundary = try saveWorkout(day: 1, sets: [("50", "5")])          // 今日を含む14日目（含める）
        try saveWorkout(day: 28, month: 2, sets: [("40", "4")])               // 15日前（含めない）
        let latest = try saveWorkout(day: 13, sets: [("62.5", "8")])

        let catalog = try AIWorkoutCatalog.make(in: context, now: now, calendar: calendar, includeRecentWorkouts: true)
        XCTAssertEqual(catalog.recentWorkouts.map(\.id), [latest.id, boundary.id], "新しい日付が先")
        XCTAssertFalse(catalog.recentWorkoutsTruncated)
        let values = try XCTUnwrap(catalog.recentWorkouts.first?.records.first?.sets.first?.values)
        XCTAssertEqual(Set(values.compactMap(\.value)), ["62.5", "8"])
        XCTAssertNil(values.first { $0.metricID == memo.id }?.value, "未入力の値はvalueを省く")

        let json = try XCTUnwrap(String(data: catalog.requestPayloadJSON(), encoding: .utf8))
        XCTAssertFalse(json.contains("2026-02-28"), "範囲より前の記録は送らない")
        XCTAssertFalse(json.contains("\"snapshot\""), "比較用のスナップショットは送らない")
    }

    func testCatalogDropsOlderWorkoutsBeyondValueLimit() throws {
        // 1つの運動記録で上限を超える値（3項目 × 334セット = 1002）を持つ古い記録は丸ごと省く
        let manySets = Array(repeating: ("10", "1"), count: 334)
        try saveWorkout(day: 2, sets: manySets)
        let small = try saveWorkout(day: 10, sets: [("20", "2")])

        let catalog = try AIWorkoutCatalog.make(in: context, now: now, calendar: calendar, includeRecentWorkouts: true)
        XCTAssertEqual(catalog.recentWorkouts.map(\.id), [small.id])
        XCTAssertTrue(catalog.recentWorkoutsTruncated, "省いたことをAIに伝える")
    }

    // MARK: - 編集

    func testEditChangesValueAddsSetAndChangesDayAfterApproval() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10"), ("60", "8")])
        let second = sortedSets(workout)[1]
        let record = try XCTUnwrap(workout.records.first)
        let session = try makeSession([
            "kind": "editWorkout", "workoutID": workout.id.uuidString, "newDay": "2026-03-12",
            "valueChanges": [["valueID": value(second, weight).id.uuidString, "value": "65", "unit": "kg"]],
            "addedSets": [["recordID": record.id.uuidString, "values": [
                ["metricID": weight.id.uuidString, "value": "57.5", "unit": "kg"],
                ["metricID": reps.id.uuidString, "value": "6", "unit": "回"],
            ]]],
        ])
        guard case let .edit(plan)? = session.review.change else { return XCTFail("編集の候補になるべき") }
        XCTAssertEqual(plan.valueChanges.map(\.previousText), ["60"])
        XCTAssertEqual(plan.valueChanges.map(\.draft.text), ["65"])
        XCTAssertEqual(plan.addedSets.map(\.setOrder), [3], "その種目記録の最後の番号の次")
        XCTAssertNotNil(plan.newDay)
        XCTAssertNil(session.review.validationMessage())
        XCTAssertThrowsError(try session.review.setValue("1", exerciseID: exercise.id, setID: UUID(), metricID: weight.id),
                             "変更の候補は確認画面で直せない")
        XCTAssertFalse(context.hasChanges, "確認画面を作っただけでは何も変えない")

        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(session, in: context), .saved(workoutID: workout.id))
        XCTAssertEqual(workout.day, "2026-03-12")
        let sets = sortedSets(workout)
        XCTAssertEqual(sets.map(\.sortOrder), [1, 2, 3])
        XCTAssertEqual(value(sets[1], weight).scaledValue, 65_000)
        XCTAssertEqual(value(sets[0], weight).scaledValue, 60_000, "指定していない値は変えない")
        XCTAssertEqual(value(sets[2], weight).scaledValue, 57_500)
        XCTAssertNil(value(sets[2], memo).scaledValue, "任意項目は省略できる")
        XCTAssertFalse(context.hasChanges)
    }

    func testEditRejections() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10")])
        let other = try saveWorkout(day: 12, sets: [("30", "3")])
        let old = try saveWorkout(day: 20, month: 2, sets: [("40", "4")])
        let set = sortedSets(workout)[0]
        let weightValueID = value(set, weight).id.uuidString
        let record = try XCTUnwrap(workout.records.first)
        func editing(_ fields: [String: Any], workoutID: UUID? = nil) -> [String: Any] {
            fields.merging(["kind": "editWorkout", "workoutID": (workoutID ?? workout.id).uuidString]) { $1 }
        }

        assertRejected(editing(["valueChanges": [["valueID": weightValueID, "value": "1", "unit": "kg"]]], workoutID: old.id), .unknownWorkout)
        assertRejected(editing(["valueChanges": [["valueID": weightValueID, "value": "1", "unit": "kg"]]], workoutID: UUID()), .unknownWorkout)
        assertRejected(editing(["valueChanges": [["valueID": value(sortedSets(other)[0], weight).id.uuidString, "value": "1", "unit": "kg"]]]),
                       .unknownRecordTarget)
        assertRejected(editing(["valueChanges": [["valueID": weightValueID, "value": "1", "unit": "lb"]]]), .unitMismatch)
        assertRejected(editing(["valueChanges": [["valueID": weightValueID, "value": "-1", "unit": "kg"]]]), .invalidValue)
        assertRejected(editing(["valueChanges": [["valueID": value(set, reps).id.uuidString, "value": "1.5", "unit": "回"]]]), .invalidValue)
        assertRejected(editing(["valueChanges": [["valueID": weightValueID, "value": "1", "unit": "kg"],
                                                 ["valueID": weightValueID, "value": "2", "unit": "kg"]]]), .duplicateValueChange)
        assertRejected(editing([:]), .emptyChange)
        assertRejected(editing(["newDay": "2026-03-13"]), .emptyChange, "同じ日付は変更なし")
        assertRejected(editing(["newDay": "2026-03-15"]), .futureDay)
        assertRejected(editing(["newDay": "2026-02-30"]), .invalidDay)
        assertRejected(editing(["addedSets": [["recordID": record.id.uuidString, "values": [
            ["metricID": weight.id.uuidString, "value": "50", "unit": "kg"]]]]]), .missingRequiredValue)
        assertRejected(editing(["addedSets": [["recordID": UUID().uuidString, "values": [
            ["metricID": weight.id.uuidString, "value": "50", "unit": "kg"]]]]]), .unknownRecordTarget)
        XCTAssertEqual(value(set, weight).scaledValue, 60_000)
    }

    private func assertRejected(_ object: [String: Any], _ expected: AIWorkoutProposalError, _ label: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try makeSession(object), label, file: file, line: line) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, expected, "\(label): \(error)", file: file, line: line)
        }
    }

    func testAddingSetToArchivedExerciseIsRejected() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10")])
        let record = try XCTUnwrap(workout.records.first)
        exercise.isArchived = true
        try context.save()
        assertRejected(["kind": "editWorkout", "workoutID": workout.id.uuidString, "addedSets": [["recordID": record.id.uuidString, "values": [
            ["metricID": weight.id.uuidString, "value": "50", "unit": "kg"], ["metricID": reps.id.uuidString, "value": "5", "unit": "回"]]]]],
                       .exerciseUnavailableForAddition)
    }

    func testRecordChangedAfterCatalogIsRejectedAtReview() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10")])
        let valueID = value(sortedSets(workout)[0], weight).id
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: context, now: now, calendar: calendar, includeRecentWorkouts: true)
        // AIへ送った後、応答を受け取る前に別の場所で値が変わった
        try changeValueElsewhere(valueID, to: 61_000)
        XCTAssertThrowsError(try coordinator.reviewSession(
            for: request.id,
            proposal: AIWorkoutProposal.decode(from: data(["kind": "editWorkout", "workoutID": workout.id.uuidString,
                                                           "valueChanges": [["valueID": valueID.uuidString, "value": "65", "unit": "kg"]]])),
            in: context, calendar: calendar, now: now)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .staleRecord)
        }
    }

    func testRecordChangedAfterReviewIsNotOverwrittenAtApproval() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10")])
        let valueID = value(sortedSets(workout)[0], weight).id
        let session = try makeSession(["kind": "editWorkout", "workoutID": workout.id.uuidString,
                                   "valueChanges": [["valueID": valueID.uuidString, "value": "65", "unit": "kg"]]])
        // 確認画面を開いている間に、別の場所で同じ値が変わった
        try changeValueElsewhere(valueID, to: 70_000)

        // 文言の照合は日本語で行う（単体テストの起動では表示言語が英語になるため、言語を明示する）
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let outcome = AIWorkoutProposalReviewFormAction.approve(session, in: context, localizer: japanese)
        guard case let .failed(message) = outcome else { return XCTFail("確認後の変更は上書きしない: \(outcome)") }
        LocalizationAssertion.contains(message, "確認後に変更", localizer: japanese)
        XCTAssertEqual(session.review.state, .pending, "失敗したら確認中に戻る")
        let verification = ModelContext(context.container)
        XCTAssertEqual(try verification.fetch(FetchDescriptor<MetricValue>()).first { $0.id == valueID }?.scaledValue, 70_000)
    }

    func testChangeReviewCannotBeSavedThroughCreateOnlyApprove() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10")])
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: context, now: now, calendar: calendar, includeRecentWorkouts: true)
        _ = try coordinator.reviewSession(for: request.id, proposal: AIWorkoutProposal.decode(from: data(
            ["kind": "editWorkout", "workoutID": workout.id.uuidString, "newDay": "2026-03-10"])), in: context, calendar: calendar, now: now)
        XCTAssertThrowsError(try coordinator.approve(request.id, in: context)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalReviewError, .unsupportedOperation)
        }
        XCTAssertEqual(workout.day, "2026-03-13")
    }

    // MARK: - 削除

    func testDeleteSetKeepsOtherSetsAndDeletingLastSetRemovesWorkout() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10"), ("62.5", "8")])
        let second = sortedSets(workout)[1]
        let session = try makeSession(["kind": "deleteSet", "workoutID": workout.id.uuidString, "setID": second.id.uuidString])
        guard case .deleteSet? = session.review.change else { return XCTFail("セットの削除の候補になるべき") }
        XCTAssertTrue(session.review.change?.isDeletion == true)
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(session, in: context), .saved(workoutID: workout.id))
        XCTAssertEqual(sortedSets(workout).map(\.sortOrder), [1])

        let single = try saveWorkout(day: 12, sets: [("30", "3")])
        let only = sortedSets(single)[0]
        let last = try makeSession(["kind": "deleteSet", "workoutID": single.id.uuidString, "setID": only.id.uuidString])
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(last, in: context), .saved(workoutID: single.id))
        XCTAssertFalse(try context.fetch(FetchDescriptor<Workout>()).contains { $0.id == single.id },
                       "最後のセットなら、空になる種目記録と運動記録も削除する")
    }

    func testDeleteRecordAndWorkout() throws {
        let other = Exercise(name: "合成ロー", metrics: [MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0),
                                                       MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)])
        context.insert(other)
        try context.save()
        var bench = WorkoutEntryDraft(exercise: exercise)
        bench.sets[0].values = [weight.id: "60", reps.id: "10"]
        var row = WorkoutEntryDraft(exercise: other)
        let rowMetrics = other.metrics.sorted { $0.sortOrder < $1.sortOrder }
        row.sets[0].values = [rowMetrics[0].id: "40", rowMetrics[1].id: "12"]
        let workout = try WorkoutCreationV1.save(day: calendar.date(from: DateComponents(year: 2026, month: 3, day: 13))!,
                                                 entries: [bench, row], in: context, calendar: calendar)
        let rowRecord = try XCTUnwrap(workout.records.first { $0.exerciseID == other.id })

        let deleteRecord = try makeSession(["kind": "deleteExerciseRecord", "workoutID": workout.id.uuidString, "recordID": rowRecord.id.uuidString])
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(deleteRecord, in: context), .saved(workoutID: workout.id))
        XCTAssertEqual(workout.records.map(\.exerciseID), [exercise.id], "他の種目記録と運動記録は残る")

        let deleteWorkout = try makeSession(["kind": "deleteWorkout", "workoutID": workout.id.uuidString])
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(deleteWorkout, in: context), .saved(workoutID: workout.id))
        XCTAssertTrue(try context.fetch(FetchDescriptor<Workout>()).isEmpty)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Exercise>()).count, 2, "種目は消さない")
    }

    func testDeletionTargetChangedAfterReviewIsNotDeleted() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10"), ("62.5", "8")])
        let first = sortedSets(workout)[0]
        let session = try makeSession(["kind": "deleteSet", "workoutID": workout.id.uuidString, "setID": first.id.uuidString])
        try changeValueElsewhere(value(first, weight).id, to: 59_000)

        guard case .failed = AIWorkoutProposalReviewFormAction.approve(session, in: context) else { return XCTFail("確認後に変わったら削除しない") }
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<SetRecord>()), 2)
    }

    func testDeletionRejections() throws {
        let workout = try saveWorkout(day: 13, sets: [("60", "10")])
        let other = try saveWorkout(day: 12, sets: [("30", "3")])
        assertRejected(["kind": "deleteSet", "workoutID": workout.id.uuidString, "setID": sortedSets(other)[0].id.uuidString], .unknownRecordTarget)
        assertRejected(["kind": "deleteExerciseRecord", "workoutID": workout.id.uuidString, "recordID": UUID().uuidString], .unknownRecordTarget)
        assertRejected(["kind": "deleteWorkout", "workoutID": UUID().uuidString], .unknownWorkout)
    }

    // MARK: - 読み込み

    func testUnknownKeysInChangeProposalsAreMalformed() throws {
        let id = UUID().uuidString
        for object: [String: Any] in [
            ["kind": "editWorkout", "workoutID": id, "newDay": "2026-03-10", "note": "x"],
            ["kind": "deleteSet", "workoutID": id, "setID": id, "entries": []],
            ["kind": "deleteWorkout", "workoutID": id, "day": "2026-03-10"],
            ["kind": "deleteExerciseRecord", "workoutID": id],
        ] {
            XCTAssertThrowsError(try AIWorkoutProposal.decode(from: data(object))) { error in
                XCTAssertEqual(error as? AIWorkoutProposalError, .malformed, "\(object)")
            }
        }
    }
}
