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

            LocalizationAssertion.equal(localizer.string("goals.title"), expectedTitle, key: "goals.title", language: language, localizer: localizer)
            LocalizationAssertion.equal(localizer.string("goals.create"), expectedCreate, key: "goals.create", language: language, localizer: localizer)
            LocalizationAssertion.equal(localizer.string("goal.delete.confirm.title"), expectedDeleteTitle, key: "goal.delete.confirm.title", language: language, localizer: localizer)
            LocalizationAssertion.equal(
                localizer.format("goal.delete.confirm.message", syntheticGoalName),
                expectedDeleteMessage,
                key: "goal.delete.confirm.message", language: language, localizer: localizer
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

        LocalizationAssertion.equal(GoalText.title(goal(.frequency, daysPerWeek: 1)), "Exercise 1 day per week", localizer: L10n.current)
        LocalizationAssertion.equal(GoalText.title(goal(.frequency, daysPerWeek: 3)), "Exercise 3 days per week", localizer: L10n.current)
        LocalizationAssertion.equal(GoalText.title(goal(.continuation, daysPerWeek: 1, months: 1)), "Exercise 1 day per week for 1 month", localizer: L10n.current)
        LocalizationAssertion.equal(GoalText.title(goal(.continuation, daysPerWeek: 2, months: 3)), "Exercise 2 days per week for 3 months", localizer: L10n.current)
    }

    func testGoalStatusTextInEnglishForEachStatus() {
        LocalizationAssertion.equal(GoalText.status(.inProgress), "In Progress", localizer: L10n.current)
        LocalizationAssertion.equal(GoalText.status(.achieved), "Achieved", localizer: L10n.current)
        LocalizationAssertion.equal(GoalText.status(.expired), "Expired", localizer: L10n.current)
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

        LocalizationAssertion.equal(GoalText.title(bench), "Synthetic Bench Press: Weight 100kg or more (Reps 1rep or more)", localizer: L10n.current)
        LocalizationAssertion.equal(GoalText.title(decrease), "Reduce body weight to 60kg", localizer: L10n.current)
        LocalizationAssertion.equal(GoalText.title(increase), "Increase body weight to 70kg", localizer: L10n.current)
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
        LocalizationAssertion.equal(GoalText.details(exercise, progress: exerciseProgress), ["Best since creation: 95kg", "Deadline: \(expectedLongDate("2026-12-31"))"], localizer: L10n.current)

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
        LocalizationAssertion.equal(GoalText.details(weight, progress: weightProgress), ["Starting weight: 63kg; Latest since creation: 60kg", "Deadline: \(expectedLongDate("2026-12-31"))", "Achieved: \(expectedLongDate("2026-12-04"))"], localizer: L10n.current)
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
        LocalizationAssertion.equal(GoalText.details(zeroGoal, progress: zeroProgress), [
            "This week: 0/1 day; achieved weeks: 0; current streak: 0 weeks"
        ], localizer: L10n.current)

        let (oneGoal, oneProgress) = fixture(daysPerWeek: 1, thisWeekDays: 1, achievedWeeks: 1, streakWeeks: 1)
        LocalizationAssertion.equal(GoalText.details(oneGoal, progress: oneProgress), [
            "This week: 1/1 day; achieved weeks: 1; current streak: 1 week"
        ], localizer: L10n.current)

        let (manyGoal, manyProgress) = fixture(daysPerWeek: 3, thisWeekDays: 2, achievedWeeks: 4, streakWeeks: 2)
        LocalizationAssertion.equal(GoalText.details(manyGoal, progress: manyProgress), [
            "This week: 2/3 days; achieved weeks: 4; current streak: 2 weeks"
        ], localizer: L10n.current)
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
        LocalizationAssertion.equal(GoalText.details(oneGoal, progress: oneProgress), [
            "Period: \(expectedLongDate("2026-12-01"))–\(expectedLongDate("2026-12-31"))",
            "Achieved weeks: 1/1; this week: 1/1 day"
        ], localizer: L10n.current)

        let (manyGoal, manyProgress) = fixture(
            daysPerWeek: 3, months: 3, startDay: "2026-10-01", deadline: "2026-12-31",
            thisWeekDays: 0, achievedWeeks: 0, totalWeeks: 13
        )
        LocalizationAssertion.equal(GoalText.details(manyGoal, progress: manyProgress), [
            "Period: \(expectedLongDate("2026-10-01"))–\(expectedLongDate("2026-12-31"))",
            "Achieved weeks: 0/13; this week: 0/3 days"
        ], localizer: L10n.current)
    }

    // MARK: - 目標のフォーム（種類・方向・Stepper・説明・入力検証）と未知形式の目標

    private let english = Localizer(language: .english, showsMissingKeys: true)
    private let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    private func assertLocalized(_ actual: String, _ expected: String, key: String,
                                 language: AppLanguage, localizer: Localizer,
                                 requiredKeys: [String] = [], file: StaticString = #filePath,
                                 line: UInt = #line) {
        LocalizationAssertion.equal(actual, expected, key: key, language: language,
                                    localizer: localizer, alsoUsing: requiredKeys, file: file, line: line)
    }

    func testGoalKindAndDirectionTitlesInEnglishAndJapaneseKeepStoredRawValues() {
        let expectedKinds: [(GoalKind, String, String)] = [
            (.exercise, "Exercise", "種目"),
            (.bodyWeight, "Body Weight", "体重"),
            (.frequency, "Frequency (N days per week)", "頻度（週N日）"),
            (.continuation, "Consistency (N days per week for M months)", "継続（週N日をMか月）")
        ]
        // 表示名の確認がすべての種類を網羅しているか
        XCTAssertEqual(expectedKinds.map(\.0), GoalKind.allCases)
        for (kind, en, ja) in expectedKinds {
            let key = "goals.kind.\(kind.rawValue)"
            assertLocalized(GoalText.kindTitle(kind, localizer: english), en, key: key, language: .english, localizer: english)
            assertLocalized(GoalText.kindTitle(kind, localizer: japanese), ja, key: key, language: .japanese, localizer: japanese)
        }

        let expectedDirections: [(BodyWeightGoalDirection, String, String)] = [
            (.decrease, "Decrease", "減らす"),
            (.increase, "Increase", "増やす")
        ]
        XCTAssertEqual(expectedDirections.map(\.0), BodyWeightGoalDirection.allCases)
        for (direction, en, ja) in expectedDirections {
            let key = "goals.direction.\(direction.rawValue)"
            assertLocalized(GoalText.directionTitle(direction, localizer: english), en, key: key, language: .english, localizer: english)
            assertLocalized(GoalText.directionTitle(direction, localizer: japanese), ja, key: key, language: .japanese, localizer: japanese)
        }

        // 保存値は表示の翻訳で変わらない
        XCTAssertEqual(GoalKind.allCases.map(\.rawValue), ["exercise", "bodyWeight", "frequency", "continuation"])
        XCTAssertEqual(BodyWeightGoalDirection.allCases.map(\.rawValue), ["decrease", "increase"])
    }

    func testStepperLabelsUsePluralsAtBoundsInEnglishAndJapanese() {
        // 週の日数は1...7、月数は1...24（GoalWritingの許容範囲）の下限・複数・上限を確かめる
        XCTAssertEqual(GoalWriting.allowedDaysPerWeek, 1...7)
        XCTAssertEqual(GoalWriting.allowedMonths, 1...24)

        let days: [(Int, String, String)] = [
            (1, "1 day per week", "週1日"),
            (2, "2 days per week", "週2日"),
            (7, "7 days per week", "週7日")
        ]
        for (count, en, ja) in days {
            assertLocalized(GoalFormText.daysPerWeek(count, localizer: english), en, key: "goals.quantity.daysPerWeek", language: .english, localizer: english)
            assertLocalized(GoalFormText.daysPerWeek(count, localizer: japanese), ja, key: "goals.quantity.daysPerWeek", language: .japanese, localizer: japanese)
        }

        let months: [(Int, String, String)] = [
            (1, "1 month", "1か月"),
            (2, "2 months", "2か月"),
            (24, "24 months", "24か月")
        ]
        for (count, en, ja) in months {
            assertLocalized(GoalFormText.months(count, localizer: english), en, key: "goals.quantity.months", language: .english, localizer: english)
            assertLocalized(GoalFormText.months(count, localizer: japanese), ja, key: "goals.quantity.months", language: .japanese, localizer: japanese)
        }
    }

    func testFormFieldTextKeepsUserInputAndLanguageWordOrder() {
        // 項目名・単位は利用者の入力に相当する合成値。翻訳せずにそのまま差し込む
        assertLocalized(GoalFormText.metricOption(name: "合成 Reps", unit: "回", localizer: english), "合成 Reps (回)", key: "goalForm.metricOption", language: .english, localizer: english)
        assertLocalized(GoalFormText.metricOption(name: "合成 Reps", unit: "回", localizer: japanese), "合成 Reps（回）", key: "goalForm.metricOption", language: .japanese, localizer: japanese)

        assertLocalized(GoalFormText.startingWeight(63_500, localizer: english), "63.5kg (Latest record)", key: "goalForm.startingWeight.value", language: .english, localizer: english, requiredKeys: ["goalForm.latestRecord"])
        assertLocalized(GoalFormText.startingWeight(63_500, localizer: japanese), "63.5kg（最新の記録）", key: "goalForm.startingWeight.value", language: .japanese, localizer: japanese, requiredKeys: ["goalForm.latestRecord"])
        assertLocalized(GoalFormText.startingWeight(nil, localizer: english), "No record", key: "goalForm.noRecord", language: .english, localizer: english)
        assertLocalized(GoalFormText.startingWeight(nil, localizer: japanese), "記録なし", key: "goalForm.noRecord", language: .japanese, localizer: japanese)

        assertLocalized(GoalFormText.periodRange(start: "START", deadline: "END", localizer: english), "START–END", key: "goalForm.periodRange", language: .english, localizer: english)
        assertLocalized(GoalFormText.periodRange(start: "START", deadline: "END", localizer: japanese), "START〜END", key: "goalForm.periodRange", language: .japanese, localizer: japanese)
    }

    func testFormHintsAndUnknownGoalInEnglishAndJapanese() {
        LocalizationAssertion.equal(english.string("goalForm.conditionExample"), "Example: weight 100kg or more, with at least 1 rep in the same set", key: "goalForm.conditionExample", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.string("goalForm.conditionExample"), "例：重量100kg以上で、同じセットの回数が1回以上", key: "goalForm.conditionExample", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(
            english.string("goalForm.frequencyHint"),
            "There is no deadline. Workout days are counted for each week from Monday to Sunday (multiple workouts on the same day count as one day). Days with only a body weight entry are not counted.",
            key: "goalForm.frequencyHint", language: .english, localizer: english
        )
        LocalizationAssertion.equal(
            japanese.string("goalForm.frequencyHint"),
            "期限はありません。月曜から日曜の1週間に、運動した日（同じ日に何回運動しても1日）を数えます。体重だけの日は数えません。",
            key: "goalForm.frequencyHint", language: .japanese, localizer: japanese
        )
        LocalizationAssertion.equal(english.string("goals.detail.weightSeparator"), "; ", key: "goals.detail.weightSeparator", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.string("goals.detail.weightSeparator"), "\u{3000}", key: "goals.detail.weightSeparator", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(english.string("goals.title.unknown"), "Goal not supported in this version", key: "goals.title.unknown", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.string("goals.title.unknown"), "この版では表示できない目標", key: "goals.title.unknown", language: .japanese, localizer: japanese)

        // 未知形式の目標（kindがnil）は、テストの表示言語（英語）で表示する
        let createdAt = Date(timeIntervalSince1970: 1_796_208_000)
        let unknown = GoalSnapshot(
            id: UUID(), kind: nil, createdAt: createdAt, createdDay: "2026-12-02", updatedAt: createdAt,
            deadline: nil, exercise: nil, bodyWeight: nil, daysPerWeek: nil, months: nil, startDay: nil
        )
        LocalizationAssertion.equal(GoalText.title(unknown), "Goal not supported in this version", localizer: L10n.current)
    }

    func testValidationErrorsInEnglishAndJapanese() {
        let expected: [(GoalFormText.ValidationError, String, String)] = [
            (.selectExerciseAndMetric, "Select an exercise and a metric.", "種目と項目を選んでください。"),
            (.targetDecimal, "Enter a target value greater than 0 (up to 3 decimal places).", "目標の値は0より大きい数値（小数第3位まで）で入力してください。"),
            (.targetInteger, "Enter a target value as a whole number greater than 0.", "目標の値は0より大きい整数で入力してください。"),
            (.condition, "Select a condition metric and enter a value (a number of 0 or more).", "条件の項目と値（0以上の数値）を入力してください。"),
            (.invalidWeight, "Enter a body weight greater than 0 and less than 1000 (up to 2 decimal places).", "体重は0より大きく1000未満の数値（小数第2位まで）で入力してください。"),
            (.invalidGoal, "Check the goal details.", "目標の内容を確認してください。")
        ]
        XCTAssertEqual(expected.map(\.0), GoalFormText.ValidationError.allCases)
        for (error, en, ja) in expected {
            let key: String
            switch error {
            case .selectExerciseAndMetric: key = "selectExerciseAndMetric"
            case .targetDecimal: key = "targetDecimal"
            case .targetInteger: key = "targetInteger"
            case .condition: key = "condition"
            case .invalidWeight: key = "invalidWeight"
            case .invalidGoal: key = "invalidGoal"
            }
            let translationKey = "goalForm.error.\(key)"
            assertLocalized(error.message(localizer: english), en, key: translationKey, language: .english, localizer: english)
            assertLocalized(error.message(localizer: japanese), ja, key: translationKey, language: .japanese, localizer: japanese)
        }
    }

    // MARK: - 目標の保存・削除のエラー表示

    // GoalWritingErrorはCaseIterableではないため、caseが増えたらここがコンパイルエラーになるようにして網羅を保つ
    private func allGoalWritingErrors() -> [GoalWritingError] {
        let all: [GoalWritingError] = [.invalidGoal, .pastDeadline, .changed, .unsavedContext]
        for error in all {
            switch error {
            case .invalidGoal, .pastDeadline, .changed, .unsavedContext: break
            }
        }
        return all
    }

    func testGoalWritingErrorMessagesForSaveAndDeleteInEnglishAndJapanese() {
        typealias Operation = GoalWritingErrorText.Operation
        let expected: [(GoalWritingError, Operation, String, String)] = [
            (.invalidGoal, .save, "Check the goal details.", "目標の内容を確認してください。"),
            (.invalidGoal, .delete, "Check the goal details.", "目標の内容を確認してください。"),
            (.pastDeadline, .save, "Choose a deadline of today or later.", "期限は今日以降の日付にしてください。"),
            (.pastDeadline, .delete, "Choose a deadline of today or later.", "期限は今日以降の日付にしてください。"),
            (.changed, .save,
             "This goal was changed after you checked it. Reopen the screen and try again. Your changes were not saved.",
             "目標が確認した後に変更されています。画面を開き直してからもう一度お試しください。変更は保存していません。"),
            (.changed, .delete,
             "This goal was changed after you checked it. Reopen the screen and try again. The goal was not deleted.",
             "目標が確認した後に変更されています。画面を開き直してからもう一度お試しください。目標は削除していません。"),
            (.unsavedContext, .save,
             "The goal was not saved because there are unsaved changes. Reopen the screen.",
             "未保存の変更があるため、目標を保存できません。画面を開き直してください。"),
            (.unsavedContext, .delete,
             "The goal was not deleted because there are unsaved changes. Reopen the screen.",
             "未保存の変更があるため、目標を削除できません。画面を開き直してください。")
        ]
        // すべてのcaseを保存・削除の両方で確かめているか
        for error in allGoalWritingErrors() {
            XCTAssertEqual(expected.filter { $0.0 == error }.count, 2, "\(error)")
        }

        for (error, operation, en, ja) in expected {
            let key: String
            switch (error, operation) {
            case (.invalidGoal, _): key = "goalForm.error.invalidGoal"
            case (.pastDeadline, _): key = "goal.writeError.pastDeadline"
            case (.changed, .save): key = "goal.writeError.save.changed"
            case (.changed, .delete): key = "goal.writeError.delete.changed"
            case (.unsavedContext, .save): key = "goal.writeError.save.unsavedContext"
            case (.unsavedContext, .delete): key = "goal.writeError.delete.unsavedContext"
            }
            assertLocalized(GoalWritingErrorText.message(for: error, operation: operation, localizer: english), en, key: key, language: .english, localizer: english)
            assertLocalized(GoalWritingErrorText.message(for: error, operation: operation, localizer: japanese), ja, key: key, language: .japanese, localizer: japanese)
            // Error型として渡しても（画面のcatchと同じ経路）同じ文になる
            let asError: Error = error
            assertLocalized(GoalWritingErrorText.message(for: asError, operation: operation, localizer: english), en, key: key, language: .english, localizer: english)
            assertLocalized(GoalWritingErrorText.message(for: asError, operation: operation, localizer: japanese), ja, key: key, language: .japanese, localizer: japanese)
        }
    }

    // StoreWriteLockErrorはCaseIterableではないため、caseが増えたらここがコンパイルエラーになるようにして網羅を保つ
    private func allStoreWriteLockErrors() -> [StoreWriteLockError] {
        let all: [StoreWriteLockError] = [.busy, .unavailable]
        for error in all {
            switch error {
            case .busy, .unavailable: break
            }
        }
        return all
    }

    func testStoreWriteLockErrorMessagesForSaveAndDeleteInEnglishAndJapanese() {
        typealias Operation = GoalWritingErrorText.Operation
        let expected: [(StoreWriteLockError, Operation, String, String)] = [
            (.busy, .save,
             "Another copy of Melete is saving, so the save lock could not be acquired. The goal was not saved. Wait a moment and try saving again.",
             "別のMeleteが保存中で、保存用のロックを取得できませんでした。目標は保存していません。少し待ってからもう一度保存してください。"),
            (.busy, .delete,
             "Another copy of Melete is saving, so the save lock could not be acquired. The goal was not deleted. Wait a moment and try deleting again.",
             "別のMeleteが保存中で、保存用のロックを取得できませんでした。目標は削除していません。少し待ってからもう一度削除してください。"),
            (.unavailable, .save,
             "The lock file in the storage folder could not be opened or locked, so saving could not start. The goal was not saved. Check that the storage folder is accessible, then try again.",
             "保存先のロックファイルを開けないか、ロックできなかったため、保存を始められませんでした。目標は保存していません。保存先のフォルダにアクセスできるか確認してから、もう一度お試しください。"),
            (.unavailable, .delete,
             "The lock file in the storage folder could not be opened or locked, so deletion could not start. The goal was not deleted. Check that the storage folder is accessible, then try again.",
             "保存先のロックファイルを開けないか、ロックできなかったため、削除を始められませんでした。目標は削除していません。保存先のフォルダにアクセスできるか確認してから、もう一度お試しください。")
        ]
        // すべてのcaseを保存・削除の両方で確かめているか
        for error in allStoreWriteLockErrors() {
            XCTAssertEqual(expected.filter { $0.0 == error }.map { "\($0.1)" }.sorted(), ["delete", "save"], "\(error)")
        }

        for (error, operation, en, ja) in expected {
            let key = "goal.writeError.\(operation == .save ? "save" : "delete").store\(error == .busy ? "Busy" : "Unavailable")"
            assertLocalized(GoalWritingErrorText.message(for: error, operation: operation, localizer: english), en, key: key, language: .english, localizer: english)
            assertLocalized(GoalWritingErrorText.message(for: error, operation: operation, localizer: japanese), ja, key: key, language: .japanese, localizer: japanese)
            // Error型として渡しても（画面のcatchと同じ経路）同じ文になり、ロック側の日本語の文言には戻らない
            let asError: Error = error
            assertLocalized(GoalWritingErrorText.message(for: asError, operation: operation, localizer: english), en, key: key, language: .english, localizer: english)
            assertLocalized(GoalWritingErrorText.message(for: asError, operation: operation, localizer: japanese), ja, key: key, language: .japanese, localizer: japanese)
            XCTAssertNotEqual(GoalWritingErrorText.message(for: asError, operation: operation, localizer: english), error.errorDescription, "\(error) \(operation)")
        }
    }

    func testGoalWritingErrorTextShowsGenericTextForUnknownErrorsAndKeepsOriginalDescriptions() {
        // 未知のエラーは、エラー自身の説明を出さず、表示言語の汎用の文にする
        let unknown = NSError(domain: "MeleteTests.synthetic", code: 1, userInfo: [NSLocalizedDescriptionKey: "合成エラー"])
        for operation in [GoalWritingErrorText.Operation.save, .delete] {
            let en = GoalWritingErrorText.message(for: unknown, operation: operation, localizer: english)
            let ja = GoalWritingErrorText.message(for: unknown, operation: operation, localizer: japanese)
            LocalizationAssertion.equal(en, unexpectedErrorEnglish, key: "common.error.unexpected", language: .english, localizer: english)
            LocalizationAssertion.equal(ja, unexpectedErrorJapanese, key: "common.error.unexpected", language: .japanese, localizer: japanese)
            XCTAssertFalse(en.contains("合成エラー"))
            XCTAssertFalse(ja.contains("合成エラー"))
        }

        // GoalWritingError自身の文言（AIへの説明などで使う）は画面の翻訳で変わらない
        XCTAssertEqual(GoalWritingError.invalidGoal.errorDescription, "目標の内容を確認してください。")
        XCTAssertEqual(GoalWritingError.pastDeadline.errorDescription, "期限は今日以降の日付にしてください。")
        XCTAssertEqual(GoalWritingError.changed.errorDescription, "目標が確認した後に変更されています。画面を開き直してからもう一度お試しください。変更は保存していません。")
        XCTAssertEqual(GoalWritingError.unsavedContext.errorDescription, "未保存の変更があるため、目標を保存できません。画面を開き直してください。")
    }

    func testNewGoalKeysHaveBothTranslations() {
        let keys = [
            "goals.title.unknown", "goals.detail.weightSeparator",
            "goals.kind.exercise", "goals.kind.bodyWeight", "goals.kind.frequency", "goals.kind.continuation",
            "goals.direction.decrease", "goals.direction.increase",
            "goalForm.metricOption", "goalForm.startingWeight.value", "goalForm.periodRange",
            "goalForm.conditionExample", "goalForm.frequencyHint",
            "goalForm.error.selectExerciseAndMetric", "goalForm.error.targetDecimal", "goalForm.error.targetInteger",
            "goalForm.error.condition", "goalForm.error.invalidWeight", "goalForm.error.invalidGoal",
            "goal.writeError.pastDeadline", "goal.writeError.save.changed", "goal.writeError.save.unsavedContext",
            "goal.writeError.delete.changed", "goal.writeError.delete.unsavedContext",
            "goal.writeError.save.storeBusy", "goal.writeError.save.storeUnavailable",
            "goal.writeError.delete.storeBusy", "goal.writeError.delete.storeUnavailable"
        ]
        for key in keys {
            LocalizationAssertion.warnIfMissing(key: key, language: .english, localizer: english)
            LocalizationAssertion.warnIfMissing(key: key, language: .japanese, localizer: japanese)
        }
    }
}
