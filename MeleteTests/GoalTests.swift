import XCTest
import SwiftData
@testable import Melete

/// 目標（FR-06）と利用目的（FR-05）のテスト。判定は固定した日付・暦の値で確かめ、保存はメモリ上だけのストアと
/// テスト専用のUserDefaultsを使う。実データには触れない
@MainActor
final class GoalTests: XCTestCase {
    private let calendar = WorkoutCalendarLogic.calendar(timeZone: TimeZone(identifier: "Asia/Tokyo")!)
    // 2026-12-02 は水曜
    private lazy var createdAt = date(2026, 12, 2, 10)
    private let exerciseID = UUID()
    private let weightMetric = UUID()
    private let repsMetric = UUID()

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func goal(_ kind: GoalKind, deadline: String? = nil, exercise: GoalSnapshot.ExerciseTarget? = nil,
                      weight: GoalSnapshot.BodyWeightTarget? = nil, daysPerWeek: Int? = nil, months: Int? = nil,
                      startDay: String? = nil) -> GoalSnapshot {
        GoalSnapshot(id: UUID(), kind: kind, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt, deadline: deadline,
                     exercise: exercise, bodyWeight: weight, daysPerWeek: daysPerWeek, months: months, startDay: startDay)
    }

    private func benchGoal(target: Int64 = 100_000, reps: Int64? = nil, deadline: String = "2026-12-31") -> GoalSnapshot {
        goal(.exercise, deadline: deadline, exercise: GoalSnapshot.ExerciseTarget(
            exerciseID: exerciseID, exerciseName: "ベンチ",
            target: .init(metricID: weightMetric, name: "重量", unit: "kg", scaled: target),
            condition: reps.map { .init(metricID: repsMetric, name: "回数", unit: "回", scaled: $0) }))
    }

    private func set(_ day: String, weight: Int64, reps: Int64? = nil, unit: String = "kg", createdAt: Date? = nil) -> GoalWorkoutSet {
        var values = [GoalWorkoutSet.Value(metricID: weightMetric, unit: unit, scaled: weight)]
        if let reps { values.append(.init(metricID: repsMetric, unit: "回", scaled: reps)) }
        return GoalWorkoutSet(day: day, exerciseID: exerciseID, createdAt: createdAt ?? self.createdAt.addingTimeInterval(60), values: values)
    }

    private func evaluate(_ goal: GoalSnapshot, sets: [GoalWorkoutSet] = [], weights: [GoalWeightEntry] = [], today: String) -> GoalProgress {
        GoalEvaluation.evaluate(goal, sets: sets, weights: weights, today: today, calendar: calendar)
    }

    // MARK: - 種目

    func testExerciseGoalUsesOnlyRecordsEnteredAfterCreation() {
        let goal = benchGoal()
        let before = set("2026-12-02", weight: 105_000, createdAt: createdAt.addingTimeInterval(-60))
        let pastDay = set("2026-12-01", weight: 105_000)
        XCTAssertEqual(evaluate(goal, sets: [before, pastDay], today: "2026-12-03").status, .inProgress,
                       "作成前に入力した記録・作成日より前の実施日の記録は使わない")

        let progress = evaluate(goal, sets: [before, set("2026-12-03", weight: 95_000), set("2026-12-05", weight: 100_000)], today: "2026-12-06")
        XCTAssertEqual(progress.status, .achieved)
        XCTAssertEqual(progress.achievedDay, "2026-12-05")
        XCTAssertEqual(progress.currentScaled, 100_000)
    }

    func testExerciseConditionMustHoldInSameSetAndUnitMustMatch() {
        let goal = benchGoal(reps: 1_000)
        XCTAssertEqual(evaluate(goal, sets: [set("2026-12-03", weight: 100_000)], today: "2026-12-03").status, .inProgress,
                       "条件の項目が無いセットは使わない")
        XCTAssertEqual(evaluate(goal, sets: [set("2026-12-03", weight: 100_000, reps: 0)], today: "2026-12-03").status, .inProgress)
        XCTAssertEqual(evaluate(goal, sets: [set("2026-12-03", weight: 100_000, unit: "lb")], today: "2026-12-03").status, .inProgress,
                       "単位が違う値は換算せずに使わない")
        XCTAssertEqual(evaluate(goal, sets: [set("2026-12-03", weight: 100_000, reps: 1_000)], today: "2026-12-03").status, .achieved)
    }

    func testExpiredGoalBecomesAchievedWhenRecordedLater() {
        let goal = benchGoal(deadline: "2026-12-10")
        XCTAssertEqual(evaluate(goal, today: "2026-12-10").status, .inProgress, "期限日の当日はまだ進行中")
        XCTAssertEqual(evaluate(goal, today: "2026-12-11").status, .expired)
        XCTAssertEqual(evaluate(goal, sets: [set("2026-12-12", weight: 100_000)], today: "2026-12-12").status, .achieved,
                       "期限後に達成しても達成済み")
    }

    // MARK: - 体重

    func testBodyWeightGoalFollowsDirection() {
        let decrease = goal(.bodyWeight, deadline: "2026-12-31", weight: .init(targetScaled: 60_000, direction: .decrease, startScaled: 63_000))
        let after = createdAt.addingTimeInterval(60)
        let weights = [GoalWeightEntry(day: "2026-12-03", scaledValue: 61_000, updatedAt: after),
                       GoalWeightEntry(day: "2026-12-04", scaledValue: 60_000, updatedAt: after)]
        let progress = evaluate(decrease, weights: weights, today: "2026-12-05")
        XCTAssertEqual(progress.status, .achieved)
        XCTAssertEqual(progress.achievedDay, "2026-12-04")
        XCTAssertEqual(progress.currentScaled, 60_000)

        let increase = goal(.bodyWeight, deadline: "2026-12-31", weight: .init(targetScaled: 62_000, direction: .increase, startScaled: nil))
        XCTAssertEqual(evaluate(increase, weights: weights, today: "2026-12-05").status, .inProgress)
        // 作成前に入力した体重は使わない（作成後に上書きした場合は使う）
        let old = [GoalWeightEntry(day: "2026-12-02", scaledValue: 59_000, updatedAt: createdAt.addingTimeInterval(-1))]
        XCTAssertEqual(evaluate(decrease, weights: old, today: "2026-12-05").status, .inProgress)
    }

    // MARK: - 頻度

    func testFrequencyCountsDistinctDaysPerMondayWeekAndStreak() {
        let goal = goal(.frequency, daysPerWeek: 2)
        // 作成した週（11/30〜12/6）: 12/2・12/3（同じ日の2セットは1日）→ 達成
        // 次の週（12/7〜12/13）: 12/8・12/13 → 達成
        // 今週（12/14〜）: 12/14 の1日だけ（途中なので連続は切らない）
        let sets = [set("2026-12-02", weight: 1_000), set("2026-12-02", weight: 2_000), set("2026-12-03", weight: 1_000),
                    set("2026-12-08", weight: 1_000), set("2026-12-13", weight: 1_000), set("2026-12-14", weight: 1_000)]
        let progress = evaluate(goal, sets: sets, today: "2026-12-15")
        XCTAssertEqual(progress.status, .inProgress, "頻度はずっと進行中")
        XCTAssertEqual(progress.thisWeekDays, 1)
        XCTAssertEqual(progress.achievedWeeks, 2)
        XCTAssertEqual(progress.streakWeeks, 2)

        // 先週が未達なら連続は0
        let broken = sets.filter { $0.day != "2026-12-13" }
        XCTAssertEqual(evaluate(goal, sets: broken, today: "2026-12-15").streakWeeks, 0)
    }

    // MARK: - 継続

    func testContinuationPeriodStartsOnNextMonday() {
        // 水曜に作ったら次の月曜から。暦の1か月後の前日が期限
        let period = GoalEvaluation.continuationPeriod(createdDay: "2026-12-02", months: 1, calendar: calendar)
        XCTAssertEqual(period?.start, "2026-12-07")
        XCTAssertEqual(period?.deadline, "2027-01-06")
        // 月曜に作ったらその日から
        XCTAssertEqual(GoalEvaluation.continuationPeriod(createdDay: "2026-12-07", months: 3, calendar: calendar)?.start, "2026-12-07")
        XCTAssertEqual(GoalEvaluation.continuationPeriod(createdDay: "2026-12-07", months: 3, calendar: calendar)?.deadline, "2027-03-06")
    }

    func testContinuationNeedsEveryWeekIncludingPartialLastWeek() {
        // 期間 12/7(月)〜1/6(水): 12/7・12/14・12/21・12/28 の4週と、1/4〜1/6 の途中の週
        let goal = goal(.continuation, deadline: "2027-01-06", daysPerWeek: 1, months: 1, startDay: "2026-12-07")
        var sets = ["2026-12-08", "2026-12-15", "2026-12-22", "2026-12-29"].map { set($0, weight: 1_000) }
        var progress = evaluate(goal, sets: sets, today: "2027-01-05")
        XCTAssertEqual(progress.status, .inProgress)
        XCTAssertEqual(progress.achievedWeeks, 4)
        XCTAssertEqual(progress.totalWeeks, 5)
        XCTAssertEqual(evaluate(goal, sets: sets, today: "2027-01-07").status, .expired)

        // 最後の週の期限日より後の運動は数えない
        XCTAssertEqual(evaluate(goal, sets: sets + [set("2027-01-07", weight: 1_000)], today: "2027-01-08").status, .expired)

        sets.append(set("2027-01-06", weight: 1_000))
        progress = evaluate(goal, sets: sets, today: "2027-01-07")
        XCTAssertEqual(progress.status, .achieved)
        XCTAssertEqual(progress.achievedDay, "2027-01-06")
        // 開始前の週の運動は数えない
        XCTAssertEqual(evaluate(goal, sets: [set("2026-12-03", weight: 1_000)], today: "2026-12-05").achievedWeeks, 0)
    }

    // MARK: - 保存

    private func makeContext() throws -> ModelContext {
        let schema = Schema(versionedSchema: GoalSchemaV1.self)
        let configuration = ModelConfiguration("GoalMemory-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    private func goals(_ context: ModelContext) throws -> [Goal] {
        try context.fetch(FetchDescriptor<Goal>())
    }

    func testCreateValidatesAndStoresContinuationPeriod() throws {
        let context = try makeContext()
        XCTAssertThrowsError(try GoalWriting.create(GoalDraft(kind: .exercise, deadline: "2026-12-31"), latestWeight: nil,
                                                    in: context, calendar: calendar, now: createdAt), "種目と値が無ければ作らない")
        XCTAssertThrowsError(try GoalWriting.create(GoalDraft(kind: .bodyWeight, deadline: "2026-12-01", bodyWeightTarget: 60_000, bodyWeightDirection: .decrease),
                                                    latestWeight: nil, in: context, calendar: calendar, now: createdAt)) { error in
            XCTAssertEqual(error as? GoalWritingError, .pastDeadline)
        }
        XCTAssertThrowsError(try GoalWriting.create(GoalDraft(kind: .frequency, daysPerWeek: 8), latestWeight: nil, in: context, calendar: calendar, now: createdAt))
        XCTAssertTrue(try goals(context).isEmpty)

        try GoalWriting.create(GoalDraft(kind: .continuation, daysPerWeek: 3, months: 1), latestWeight: 70_000, in: context, calendar: calendar, now: createdAt)
        let saved = try XCTUnwrap(try goals(context).first).snapshot
        XCTAssertEqual(saved.kind, .continuation)
        XCTAssertEqual(saved.createdDay, "2026-12-02")
        XCTAssertEqual(saved.startDay, "2026-12-07")
        XCTAssertEqual(saved.deadline, "2027-01-06")
        XCTAssertNil(saved.bodyWeight, "体重目標でなければ体重の値を持たない")

        try GoalWriting.create(GoalDraft(kind: .bodyWeight, deadline: "2026-12-31", bodyWeightTarget: 60_000, bodyWeightDirection: .decrease),
                               latestWeight: 63_500, in: context, calendar: calendar, now: createdAt)
        let weightGoal = try XCTUnwrap(try goals(context).first { $0.kindRaw == "bodyWeight" }).snapshot
        XCTAssertEqual(weightGoal.bodyWeight, .init(targetScaled: 60_000, direction: .decrease, startScaled: 63_500))
    }

    func testUpdateKeepsCreationAndRejectsStaleOrKindChange() throws {
        let context = try makeContext()
        let draft = GoalDraft(kind: .exercise, deadline: "2026-12-31", exercise: benchGoal().exercise)
        try GoalWriting.create(draft, latestWeight: nil, in: context, calendar: calendar, now: createdAt)
        let original = try XCTUnwrap(try goals(context).first).snapshot

        var edited = draft
        edited.exercise = benchGoal(target: 90_000).exercise
        let later = date(2026, 12, 20)
        try GoalWriting.update(original, with: edited, in: context, calendar: calendar, now: later)
        let updated = try XCTUnwrap(try goals(context).first).snapshot
        XCTAssertEqual(updated.exercise?.target.scaled, 90_000)
        XCTAssertEqual(updated.createdAt, original.createdAt, "編集しても作成日時は変えない")
        XCTAssertEqual(updated.createdDay, "2026-12-02")

        XCTAssertThrowsError(try GoalWriting.update(original, with: edited, in: context, calendar: calendar, now: later)) { error in
            XCTAssertEqual(error as? GoalWritingError, .changed, "確認した時点から変わっていたら保存しない")
        }
        XCTAssertThrowsError(try GoalWriting.update(updated, with: GoalDraft(kind: .frequency, daysPerWeek: 3), in: context, calendar: calendar, now: later))

        try GoalWriting.delete(updated, in: context)
        XCTAssertTrue(try goals(context).isEmpty)
    }

    // MARK: - 利用目的

    func testPurposesPersistAndOnboardingIsShownOnce() throws {
        let suite = "MeleteGoalTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = UserPurposeModel(defaults: defaults)
        XCTAssertTrue(first.needsOnboarding)
        XCTAssertNil(first.summary)
        first.skipOnboarding()
        XCTAssertFalse(UserPurposeModel(defaults: defaults).needsOnboarding, "スキップしたら次回は出さない")

        let second = UserPurposeModel(defaults: defaults)
        second.set(.health, selected: true)
        second.set(.diet, selected: true)
        let reloaded = UserPurposeModel(defaults: defaults)
        XCTAssertEqual(reloaded.purposes, [.diet, .health])
        // 表示は起動時の表示言語（テストの起動では英語）。言語ごとの文言はAppLocalizationTestsで確かめる
        XCTAssertEqual(reloaded.summary, [UserPurpose.diet.title, UserPurpose.health.title].joined(separator: L10n.string("purpose.separator")))
        reloaded.set(.diet, selected: false)
        XCTAssertEqual(UserPurposeModel(defaults: defaults).purposes, [.health])

        // UIテスト用の起動では保存せず、案内も出さない
        XCTAssertFalse(UserPurposeModel.makeProduction(isolatedStoreActive: true, startupFailed: false).needsOnboarding)
    }
}
