import XCTest
@testable import Melete

/// GoalsView.swift の固定UIラベルと目標削除確認を、実カタログから日英で確認する。
/// ユーザー入力に相当する合成目標名は翻訳せず、両言語で同じ値を使う。
final class GoalsLocalizationTests: XCTestCase {
    private func expectedLongDate(_ day: String) -> String {
        let parser = DateFormatter()
        parser.calendar = Calendar(identifier: .gregorian)
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: day) else {
            XCTFail("Invalid synthetic date: \(day)")
            return day
        }

        let formatter = DateFormatter()
        let region = Locale.current.region?.identifier ?? "US"
        formatter.locale = Locale(identifier: "en_\(region)")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    func testGoalLabelsAndDeletionConfirmationInEnglishAndJapanese() {
        let syntheticGoalName = "合成目標"
        let cases: [(AppLanguage, String, String, String, String)] = [
            (
                .english,
                "Goals",
                "Create Goal",
                "Delete this goal?",
                "Delete “合成目標”? Workout and body weight records will not be deleted. This cannot be undone."
            ),
            (
                .japanese,
                "目標",
                "目標を作成",
                "目標を削除しますか？",
                "「合成目標」を削除します。運動や体重の記録は削除されません。削除した目標は元に戻せません。"
            )
        ]

        for (language, expectedTitle, expectedCreate, expectedDeleteTitle, expectedDeleteMessage) in cases {
            let localizer = Localizer(language: language, showsMissingKeys: true)

            XCTAssertEqual(localizer.string("goals.title"), expectedTitle, "\(language)")
            XCTAssertEqual(localizer.string("goals.create"), expectedCreate, "\(language)")
            XCTAssertEqual(localizer.string("goal.delete.confirm.title"), expectedDeleteTitle, "\(language)")
            XCTAssertEqual(
                localizer.format("goal.delete.confirm.message", syntheticGoalName),
                expectedDeleteMessage,
                "\(language)"
            )
        }
    }

    func testFrequencyAndContinuationTextUsesEnglishSingularAndPlural() {
        let createdAt = Date(timeIntervalSince1970: 1_796_208_000)
        func goal(_ kind: GoalKind, daysPerWeek: Int, months: Int? = nil) -> GoalSnapshot {
            GoalSnapshot(
                id: UUID(), kind: kind, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
                deadline: nil, exercise: nil, bodyWeight: nil, daysPerWeek: daysPerWeek, months: months, startDay: nil
            )
        }

        XCTAssertEqual(GoalText.title(goal(.frequency, daysPerWeek: 1)), "Exercise 1 day per week")
        XCTAssertEqual(GoalText.title(goal(.frequency, daysPerWeek: 3)), "Exercise 3 days per week")
        XCTAssertEqual(GoalText.title(goal(.continuation, daysPerWeek: 1, months: 1)), "Exercise 1 day per week for 1 month")
        XCTAssertEqual(GoalText.title(goal(.continuation, daysPerWeek: 2, months: 3)), "Exercise 2 days per week for 3 months")
    }

    func testGoalStatusTextInEnglishForEachStatus() {
        XCTAssertEqual(GoalText.status(.inProgress), "In Progress")
        XCTAssertEqual(GoalText.status(.achieved), "Achieved")
        XCTAssertEqual(GoalText.status(.expired), "Expired")
    }

    func testExerciseAndBodyWeightGoalTitlesInEnglish() {
        let createdAt = Date(timeIntervalSince1970: 1_796_208_000)
        let bench = GoalSnapshot(
            id: UUID(), kind: .exercise, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
            deadline: "2026-12-31",
            exercise: .init(
                exerciseID: UUID(), exerciseName: "Synthetic Bench Press",
                target: .init(metricID: UUID(), name: "Weight", unit: "kg", scaled: 100_000),
                condition: .init(metricID: UUID(), name: "Reps", unit: "rep", scaled: 1_000)
            ),
            bodyWeight: nil, daysPerWeek: nil, months: nil, startDay: nil
        )
        let decrease = GoalSnapshot(
            id: UUID(), kind: .bodyWeight, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
            deadline: "2026-12-31", exercise: nil,
            bodyWeight: .init(targetScaled: 60_000, direction: .decrease, startScaled: 63_000),
            daysPerWeek: nil, months: nil, startDay: nil
        )
        let increase = GoalSnapshot(
            id: UUID(), kind: .bodyWeight, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
            deadline: "2026-12-31", exercise: nil,
            bodyWeight: .init(targetScaled: 70_000, direction: .increase, startScaled: 67_000),
            daysPerWeek: nil, months: nil, startDay: nil
        )

        XCTAssertEqual(GoalText.title(bench), "Synthetic Bench Press: Weight 100kg or more (Reps 1rep or more)")
        XCTAssertEqual(GoalText.title(decrease), "Reduce body weight to 60kg")
        XCTAssertEqual(GoalText.title(increase), "Increase body weight to 70kg")
    }

    func testGoalDetailsShowActualProgressInEnglish() {
        let createdAt = Date(timeIntervalSince1970: 1_796_208_000)
        let exercise = GoalSnapshot(
            id: UUID(), kind: .exercise, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
            deadline: "2026-12-31",
            exercise: .init(
                exerciseID: UUID(), exerciseName: "Synthetic Bench Press",
                target: .init(metricID: UUID(), name: "Weight", unit: "kg", scaled: 100_000), condition: nil
            ),
            bodyWeight: nil, daysPerWeek: nil, months: nil, startDay: nil
        )
        let exerciseProgress = GoalProgress(
            status: .inProgress, achievedDay: nil, currentScaled: 95_000,
            thisWeekDays: nil, achievedWeeks: nil, streakWeeks: nil, totalWeeks: nil
        )
        XCTAssertEqual(
            GoalText.details(exercise, progress: exerciseProgress),
            ["Best since creation: 95kg", "Deadline: \(expectedLongDate("2026-12-31"))"]
        )

        let weight = GoalSnapshot(
            id: UUID(), kind: .bodyWeight, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
            deadline: "2026-12-31", exercise: nil,
            bodyWeight: .init(targetScaled: 60_000, direction: .decrease, startScaled: 63_000),
            daysPerWeek: nil, months: nil, startDay: nil
        )
        let weightProgress = GoalProgress(
            status: .achieved, achievedDay: "2026-12-04", currentScaled: 60_000,
            thisWeekDays: nil, achievedWeeks: nil, streakWeeks: nil, totalWeeks: nil
        )
        XCTAssertEqual(
            GoalText.details(weight, progress: weightProgress),
            ["Starting weight: 63kg　Latest since creation: 60kg", "Deadline: \(expectedLongDate("2026-12-31"))", "Achieved: \(expectedLongDate("2026-12-04"))"]
        )
    }

    func testFrequencyGoalDetailsInEnglishUseProgressCountsAndPluralization() {
        let createdAt = Date(timeIntervalSince1970: 1_796_208_000)
        func fixture(daysPerWeek: Int, thisWeekDays: Int, achievedWeeks: Int, streakWeeks: Int) -> (GoalSnapshot, GoalProgress) {
            let goal = GoalSnapshot(
                id: UUID(), kind: .frequency, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
                deadline: nil, exercise: nil, bodyWeight: nil, daysPerWeek: daysPerWeek, months: nil, startDay: nil
            )
            let progress = GoalProgress(
                status: .inProgress, achievedDay: nil, currentScaled: nil,
                thisWeekDays: thisWeekDays, achievedWeeks: achievedWeeks, streakWeeks: streakWeeks, totalWeeks: nil
            )
            return (goal, progress)
        }

        let (zeroGoal, zeroProgress) = fixture(daysPerWeek: 1, thisWeekDays: 0, achievedWeeks: 0, streakWeeks: 0)
        XCTAssertEqual(GoalText.details(zeroGoal, progress: zeroProgress), [
            "This week: 0/1 day; achieved weeks: 0; current streak: 0 weeks"
        ])

        let (oneGoal, oneProgress) = fixture(daysPerWeek: 1, thisWeekDays: 1, achievedWeeks: 1, streakWeeks: 1)
        XCTAssertEqual(GoalText.details(oneGoal, progress: oneProgress), [
            "This week: 1/1 day; achieved weeks: 1; current streak: 1 week"
        ])

        let (manyGoal, manyProgress) = fixture(daysPerWeek: 3, thisWeekDays: 2, achievedWeeks: 4, streakWeeks: 2)
        XCTAssertEqual(GoalText.details(manyGoal, progress: manyProgress), [
            "This week: 2/3 days; achieved weeks: 4; current streak: 2 weeks"
        ])
    }

    func testContinuationGoalDetailsInEnglishUsePeriodAndProgressCounts() {
        let createdAt = Date(timeIntervalSince1970: 1_796_208_000)
        func fixture(daysPerWeek: Int, months: Int, startDay: String, deadline: String,
                     thisWeekDays: Int?, achievedWeeks: Int, totalWeeks: Int) -> (GoalSnapshot, GoalProgress) {
            let goal = GoalSnapshot(
                id: UUID(), kind: .continuation, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
                deadline: deadline, exercise: nil, bodyWeight: nil, daysPerWeek: daysPerWeek, months: months, startDay: startDay
            )
            let progress = GoalProgress(
                status: .inProgress, achievedDay: nil, currentScaled: nil,
                thisWeekDays: thisWeekDays, achievedWeeks: achievedWeeks, streakWeeks: nil, totalWeeks: totalWeeks
            )
            return (goal, progress)
        }

        let (oneGoal, oneProgress) = fixture(
            daysPerWeek: 1, months: 1, startDay: "2026-12-01", deadline: "2026-12-31",
            thisWeekDays: 1, achievedWeeks: 1, totalWeeks: 1
        )
        XCTAssertEqual(GoalText.details(oneGoal, progress: oneProgress), [
            "Period: \(expectedLongDate("2026-12-01"))–\(expectedLongDate("2026-12-31"))",
            "Achieved weeks: 1/1; this week: 1/1 day"
        ])

        let (manyGoal, manyProgress) = fixture(
            daysPerWeek: 3, months: 3, startDay: "2026-10-01", deadline: "2026-12-31",
            thisWeekDays: 0, achievedWeeks: 0, totalWeeks: 13
        )
        XCTAssertEqual(GoalText.details(manyGoal, progress: manyProgress), [
            "Period: \(expectedLongDate("2026-10-01"))–\(expectedLongDate("2026-12-31"))",
            "Achieved weeks: 0/13; this week: 0/3 days"
        ])
    }
}
