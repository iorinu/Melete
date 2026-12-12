import SwiftData
import XCTest
@testable import Melete

// 扱わないエラーのときの汎用の文（common.error.unexpected）の期待値
let unexpectedErrorEnglish = "An unexpected error occurred. Check whether the change was applied, and try again if needed."
let unexpectedErrorJapanese = "予期しないエラーが発生しました。変更が反映されたか確認し、必要ならもう一度お試しください。"

/// Forms.swift が使う表示リソースを、アプリの実カタログから日英で確認する。
/// 固定文字列の期待値を使い、翻訳キー自体が表示される欠落も検出する。
final class FormsLocalizationRegressionTests: XCTestCase {
    func testWorkoutFormLabelsAndDeletionMessagesInEnglishAndJapanese() {
        let cases: [(AppLanguage, String, String, String, String, String)] = [
            (
                .english,
                "Bench press",
                "kg",
                "Weight (kg)*",
                "Weight: 72.5 kg",
                "Date: 2026-04-03\nExercise: Bench press\nSet 2: Weight: 72.5 kg\nThis is the last set, so the exercise record will also be deleted.\nThe workout and other exercise records will remain.\nThis deletion cannot be undone."
            ),
            (
                .japanese,
                "ベンチプレス",
                "kg",
                "Weight（kg）*",
                "Weight: 72.5kg",
                "対象日: 2026-04-03\n種目: ベンチプレス\nセット 2: Weight: 72.5kg\n最後のセットのため種目記録も削除されます。\nWorkoutと他の種目記録は残ります。\n削除後は元に戻せません。"
            )
        ]

        for (language, exercise, unit, expectedMetric, expectedValue, expectedDeletion) in cases {
            let localizer = Localizer(language: language, showsMissingKeys: true)

            LocalizationAssertion.equal(localizer.format("form.workout.metric.label", "Weight", unit, "*"), expectedMetric, key: "form.workout.metric.label", language: language, localizer: localizer)
            LocalizationAssertion.equal(localizer.string("form.workout.value.integer"), language == .english ? "Non-negative integer" : "0以上の整数",
                                         key: "form.workout.value.integer", language: language, localizer: localizer)
            LocalizationAssertion.equal(localizer.format("form.workout.valueSummary", "Weight", "72.5", unit), expectedValue, key: "form.workout.valueSummary", language: language, localizer: localizer)

            let deletionMessage = localizer.format(
                "form.workout.confirmDeleteSet.message",
                "2026-04-03",
                exercise,
                2,
                expectedValue,
                localizer.string("form.workout.deleteSet.lastSetEffect"),
                localizer.string("form.workout.deleteSet.workoutRemains"),
                localizer.string("form.workout.deletion.irreversible")
            )
            LocalizationAssertion.equal(deletionMessage, expectedDeletion, key: "form.workout.confirmDeleteSet.message", language: language, localizer: localizer,
                                       alsoUsing: ["form.workout.deleteSet.lastSetEffect", "form.workout.deleteSet.workoutRemains", "form.workout.deletion.irreversible"])
        }
    }
}

/// MainView.swift・Forms.swift に残っていた固定の日本語（入力の検証・削除・履歴のセット行・通信の診断）を、
/// 合成した値で日英とも確認する。期待値はカタログから取らず固定文字列で書き、キーの欠落や差し込み位置の誤りを検出する。
/// 種目名・項目名・単位・診断の識別子は利用者の値・識別子なので、どちらの言語でもそのまま出ることも確かめる
@MainActor
final class MainViewFormsLocalizationTests: XCTestCase {
    private let english = Localizer(language: .english, showsMissingKeys: true)
    private let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    // 必須の「重量」（小数可）と「回数」（整数のみ）を持つ合成の種目。2セット目まで用意する
    private func makeEntry(exerciseName: String = "ベンチプレス") -> (entry: WorkoutEntryDraft, exercise: Exercise, weight: MetricDefinition, reps: MetricDefinition) {
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let reps = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)
        let exercise = Exercise(name: exerciseName, metrics: [weight, reps])
        var entry = WorkoutEntryDraft(exercise: exercise)
        entry.sets[0].values = [weight.id: "60", reps.id: "8"]
        entry.sets.append(WorkoutSetDraft(values: [weight.id: "62.5", reps.id: "6"]))
        return (entry, exercise, weight, reps)
    }

    private func validationError(_ entries: [WorkoutEntryDraft], file: StaticString = #filePath, line: UInt = #line) -> WorkoutSetDraftValidationError? {
        guard case let .failure(error) = WorkoutSetDraftEditing.validatedEntries(entries) else {
            XCTFail("検証に失敗するはず", file: file, line: line)
            return nil
        }
        return error
    }

    func testInvalidNumberNamesExerciseSetAndMetricInBothLanguages() throws {
        var fixture = makeEntry()
        fixture.entry.sets[1].values[fixture.reps.id] = "10.5"

        let error = try XCTUnwrap(validationError([fixture.entry]))
        XCTAssertEqual(error.reason, .invalidNumber(exerciseName: "ベンチプレス", setNumber: 2, metricName: "回数"))
        LocalizationAssertion.equal(error.message(localizer: english), "ベンチプレス, set 2: enter a valid number of 0 or more for “回数”.", localizer: english)
        LocalizationAssertion.equal(error.message(localizer: japanese), "ベンチプレス・セット2の「回数」は0以上の有効な数値を入力してください。", localizer: japanese)
        // 失敗しても入力は消さない（直して再試行できる）
        XCTAssertEqual(fixture.entry.sets[1].values[fixture.reps.id], "10.5")
    }

    func testMissingRequiredValueInBothLanguages() throws {
        var fixture = makeEntry(exerciseName: "Synthetic Squat")
        fixture.entry.sets[1].values[fixture.weight.id] = ""

        let error = try XCTUnwrap(validationError([fixture.entry]))
        XCTAssertEqual(error.reason, .requiredValueMissing(exerciseName: "Synthetic Squat", setNumber: 2, metricName: "重量"))
        LocalizationAssertion.equal(error.message(localizer: english), "Synthetic Squat, set 2: “重量” is required.", localizer: english)
        LocalizationAssertion.equal(error.message(localizer: japanese), "Synthetic Squat・セット2の「重量」は必須です。", localizer: japanese)
    }

    func testChangedExerciseExplainsInputIsDiscardedOnCloseInBothLanguages() throws {
        let fixture = makeEntry(exerciseName: "Synthetic Row")
        // 下書きを作った後に種目名が変わった（別の画面での変更を想定）
        fixture.exercise.name = "Synthetic Row 2"

        let error = try XCTUnwrap(validationError([fixture.entry]))
        // 表示する名前は下書きを作った時点のもの
        XCTAssertEqual(error.reason, .exerciseOrMetricsChanged(exerciseName: "Synthetic Row"))
        LocalizationAssertion.equal(error.message(localizer: english), "Synthetic Row or its metrics have changed. Your input stays while this window is open, but it will be discarded when you close it. Write down the values before reopening the window.", localizer: english)
        LocalizationAssertion.equal(error.message(localizer: japanese), "Synthetic Rowまたは記録項目が変更されています。入力内容はこの画面を開いている間は保持されますが、画面を閉じると消去されます。画面を開き直す前に数値を記録してください。", localizer: japanese)
    }

    func testExerciseWithoutActiveMetricsCannotBeSavedInBothLanguages() throws {
        let exercise = Exercise(name: "Empty Lift", metrics: [])
        let entry = WorkoutEntryDraft(exercise: exercise)

        let error = try XCTUnwrap(validationError([entry]))
        XCTAssertEqual(error.reason, .noActiveMetrics(exerciseName: "Empty Lift"))
        LocalizationAssertion.equal(error.message(localizer: english), "Empty Lift has no active metrics, so the sets can't be saved. Restore a metric and try again.", localizer: english)
        LocalizationAssertion.equal(error.message(localizer: japanese), "Empty Liftは有効な記録項目がないため、セットを保存できません。項目を復帰してから再度お試しください。", localizer: japanese)
    }

    func testDeletionUnavailableAndMissingBaselineInBothLanguages() {
        LocalizationAssertion.equal(english.string("form.workout.deletion.unavailable"), "Deletion is not available.", key: "form.workout.deletion.unavailable", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.string("form.workout.deletion.unavailable"), "削除を利用できません。", key: "form.workout.deletion.unavailable", language: .japanese, localizer: japanese)

        let baseline = MetricDefinitionEditingSessionError.missingBaseline
        LocalizationAssertion.equal(baseline.message(localizer: english), "The metric history baseline couldn't be loaded, so your edits can't be saved. Reopen the window.", localizer: english)
        LocalizationAssertion.equal(baseline.message(localizer: japanese), "項目の履歴基準を取得できないため、編集を保存できません。画面を開き直してください。", localizer: japanese)
    }

    // 種目記録の削除の確認文。対象（日付・種目・セット数・各セットの値）と、Workout全体も消えること・元に戻せないことを日英とも伝える
    func testRecordDeletionConfirmationListsTargetAndIrreversibilityInBothLanguages() {
        let cases: [(Localizer, String, String, String, String)] = [
            (english, "Bench press", "Weight", "kg",
             "Date: 2026-04-03\nExercise: Bench press\nNumber of sets: 2\nSet 1: Weight: 60 kg\nSet 2: Weight: Not entered\nThis is the last exercise record, so the entire workout will also be deleted.\nThis deletion cannot be undone."),
            (japanese, "ベンチプレス", "重量", "kg",
             "対象日: 2026-04-03\n種目: ベンチプレス\nセット数: 2\nセット 1: 重量: 60kg\nセット 2: 重量: 未入力\n最後の種目記録のためWorkout全体も削除されます。\n削除後は元に戻せません。")
        ]
        for (localizer, exercise, metric, unit, expected) in cases {
            let sets = [
                localizer.format("form.workout.setValueSummary", 1, WorkoutHistoryText.value(name: metric, scaledValue: 60_000, unit: unit, localizer: localizer)),
                localizer.format("form.workout.setValueSummary", 2, WorkoutHistoryText.value(name: metric, scaledValue: nil, unit: unit, localizer: localizer))
            ].joined(separator: "\n")
            let message = localizer.format(
                "form.workout.confirmDeleteRecord.message",
                "2026-04-03", exercise, 2, sets,
                localizer.string("form.workout.deleteRecord.lastEffect"),
                localizer.string("form.workout.deletion.irreversible")
            )
            LocalizationAssertion.equal(message, expected, key: "form.workout.confirmDeleteRecord.message", language: localizer.language, localizer: localizer,
                                       // セット1の値は valueSummary、未入力のセット2は history.value.unentered で組み立てる
                                       alsoUsing: ["form.workout.setValueSummary", "form.workout.valueSummary", "history.value.unentered",
                                                   "form.workout.deleteRecord.lastEffect", "form.workout.deletion.irreversible"])
        }
    }

    func testHistorySetRowsKeepUserValuesAndDistinguishZeroFromUnentered() {
        LocalizationAssertion.equal(WorkoutHistoryText.setTitle(3, localizer: english), "Set 3", localizer: english)
        LocalizationAssertion.equal(WorkoutHistoryText.setTitle(3, localizer: japanese), "セット 3", localizer: japanese)

        LocalizationAssertion.equal(WorkoutHistoryText.value(name: "重量", scaledValue: 72_500, unit: "kg", localizer: english), "重量: 72.5 kg", localizer: english)
        LocalizationAssertion.equal(WorkoutHistoryText.value(name: "重量", scaledValue: 72_500, unit: "kg", localizer: japanese), "重量: 72.5kg", localizer: japanese)
        LocalizationAssertion.equal(WorkoutHistoryText.value(name: "Reps", scaledValue: 0, unit: "回", localizer: english), "Reps: 0 回", localizer: english)
        LocalizationAssertion.equal(WorkoutHistoryText.value(name: "Reps", scaledValue: 0, unit: "回", localizer: japanese), "Reps: 0回", localizer: japanese)
        LocalizationAssertion.equal(WorkoutHistoryText.value(name: "Memo", scaledValue: nil, unit: "%", localizer: english), "Memo: Not entered", localizer: english)
        LocalizationAssertion.equal(WorkoutHistoryText.value(name: "Memo", scaledValue: nil, unit: "%", localizer: japanese), "Memo: 未入力", localizer: japanese)
    }

    // 通信の診断は種類の語だけを訳し、型名・コードはそのまま出す
    func testLiveChatDiagnosticTranslatesOnlyCategory() {
        let cases: [(ChatGPTFailureDiagnostic, String, String)] = [
            (.init(category: .authentication, detail: "ChatGPTSignInError.notSignedIn"),
             "Last connection failure type: Authentication: ChatGPTSignInError.notSignedIn",
             "直近の通信の失敗の種類: 認証: ChatGPTSignInError.notSignedIn"),
            (.init(category: .network, detail: "http_429"),
             "Last connection failure type: Network: http_429",
             "直近の通信の失敗の種類: 通信: http_429"),
            (.init(category: .response, detail: "response.failed(synthetic_code)"),
             "Last connection failure type: Response: response.failed(synthetic_code)",
             "直近の通信の失敗の種類: 応答: response.failed(synthetic_code)"),
            (.init(category: .network, detail: AIResponsesHTTPDiagnostic.unexpectedContentType(nil).code),
             "Last connection failure type: Network: unexpectedContentType(none)",
             "直近の通信の失敗の種類: 通信: unexpectedContentType(none)"),
            (.init(category: .network, detail: AIResponsesHTTPDiagnostic.unexpectedContentType("application/json").code),
             "Last connection failure type: Network: unexpectedContentType(application/json)",
             "直近の通信の失敗の種類: 通信: unexpectedContentType(application/json)")
        ]
        for (diagnostic, expectedEN, expectedJA) in cases {
            LocalizationAssertion.equal(LiveChatDiagnosticText.text(diagnostic, localizer: english), expectedEN, localizer: english)
            LocalizationAssertion.equal(LiveChatDiagnosticText.text(diagnostic, localizer: japanese), expectedJA, localizer: japanese)
        }
    }
}

/// 種目・記録項目の管理（作成・名前変更・アーカイブ・戻す・項目の編集を開く・項目の保存）の失敗文を日英で確認する。
/// 期待値はカタログから取らず、このファイルに固定文字列で書く（キーの欠落・差し込み位置・操作の取り違えを検出するため）。
/// エラーはすべて合成した値か、メモリ上だけのストアで作る（実データ・ファイル・通信を使わない）
@MainActor
final class ExerciseManagementErrorTextTests: XCTestCase {
    private typealias Operation = ExerciseManagementErrorText.Operation

    private let english = Localizer(language: .english, showsMissingKeys: true)
    private let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    // 操作ごとの「何をしていないか」の文（英語）
    private let outcomeEN: [Operation: String] = [
        .createExercise: "The exercise was not created. Your input is still on this screen.",
        .renameExercise: "The exercise name was not changed. Your input is still on this screen.",
        .archiveExercise: "The exercise was not archived. The exercise and its records remain unchanged.",
        .restoreExercise: "The exercise was not restored from the archive. The exercise and its records remain unchanged.",
        .openMetricDefinitions: "The metric editor was not opened. Metric definitions and recorded values were not changed.",
        .saveMetricDefinitions: "The metric definitions were not saved. Recorded values and their metric names, units, and history are unchanged. Your input is still on this screen."
    ]

    // 操作ごとの「何をしていないか」の文（日本語）
    private let outcomeJA: [Operation: String] = [
        .createExercise: "種目は作成していません。入力した内容はこの画面に残っています。",
        .renameExercise: "種目名は変更していません。入力した内容はこの画面に残っています。",
        .archiveExercise: "種目はアーカイブしていません。種目と記録はそのまま残っています。",
        .restoreExercise: "種目はアーカイブから戻していません。種目と記録はそのまま残っています。",
        .openMetricDefinitions: "項目の編集画面は開いていません。項目定義と記録済みの値は変更していません。",
        .saveMetricDefinitions: "項目定義は保存していません。記録済みの値と、その項目名・単位・履歴はそのままです。入力した内容はこの画面に残っています。"
    ]

    // 画面を開き直す・閉じるよう案内する文の後に付く、未保存の入力が消える警告。入力がある操作だけに付く
    private static let inputLossEN = " Closing this screen discards your unsaved input, so copy down anything you need before closing it."
    private static let inputLossJA = "画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。"
    private let draftOperations: Set<Operation> = [.createExercise, .renameExercise, .saveMetricDefinitions]
    private let allOperations: [Operation] = [.createExercise, .renameExercise, .archiveExercise, .restoreExercise, .openMetricDefinitions, .saveMetricDefinitions]

    private func inputLossEN(_ operation: Operation) -> String { draftOperations.contains(operation) ? Self.inputLossEN : "" }
    private func inputLossJA(_ operation: Operation) -> String { draftOperations.contains(operation) ? Self.inputLossJA : "" }

    private func assertMessage(_ error: Error, _ operation: Operation, en: String, ja: String, file: StaticString = #filePath, line: UInt = #line) {
        LocalizationAssertion.equal(ExerciseManagementErrorText.message(for: error, operation: operation, localizer: english), en, localizer: english, "\(operation) en", file: file, line: line)
        LocalizationAssertion.equal(ExerciseManagementErrorText.message(for: error, operation: operation, localizer: japanese), ja, localizer: japanese, "\(operation) ja", file: file, line: line)
    }

    // 文の組み立て（理由＋何をしていないか＋次にすること）と区切りを、1件ずつ全文で確かめる
    func testRepresentativeMessagesAreSpelledOutInBothLanguages() {
        assertMessage(ExerciseNameEditError.emptyName, .renameExercise,
                      en: "The exercise name is empty. The exercise name was not changed. Your input is still on this screen. Enter an exercise name.",
                      ja: "種目名が空です。種目名は変更していません。入力した内容はこの画面に残っています。種目名を入力してください。")
        assertMessage(ExerciseCreationInContextError.unsavedContext, .createExercise,
                      en: "Other unsaved changes are pending, so the operation was stopped. The exercise was not created. Your input is still on this screen. Save those changes first, or reopen the screen and try again. Closing this screen discards your unsaved input, so copy down anything you need before closing it.",
                      ja: "保存していない別の変更が残っているため、処理を中止しました。種目は作成していません。入力した内容はこの画面に残っています。先にその変更を保存するか、画面を開き直してからもう一度お試しください。画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。")
        assertMessage(StoreWriteLockError.busy, .restoreExercise,
                      en: "Another copy of Melete is saving, so the save lock could not be acquired. The exercise was not restored from the archive. The exercise and its records remain unchanged. Wait a moment and try again.",
                      ja: "別のMeleteが保存中で、保存用のロックを取得できませんでした。種目はアーカイブから戻していません。種目と記録はそのまま残っています。少し待ってからもう一度お試しください。")
        assertMessage(MetricDefinitionEditingV2Error.changed, .openMetricDefinitions,
                      en: "The metric definitions were changed elsewhere and no longer match this screen. The metric editor was not opened. Metric definitions and recorded values were not changed. Reopen the screen, then choose Manage Metrics again.",
                      ja: "項目定義がほかの画面などで変更され、この画面の内容と一致しません。項目の編集画面は開いていません。項目定義と記録済みの値は変更していません。画面を開き直してから、もう一度「項目を管理」を選んでください。")
        assertMessage(MetricDefinitionEditingError.sortOrderOverflow, .saveMetricDefinitions,
                      en: "The display order limit for metrics has been reached, so new metrics cannot be added. The metric definitions were not saved. Recorded values and their metric names, units, and history are unchanged. Your input is still on this screen. Remove the added rows to save your other changes.",
                      ja: "項目の表示順が上限に達したため、新しい項目を追加できません。項目定義は保存していません。記録済みの値と、その項目名・単位・履歴はそのままです。入力した内容はこの画面に残っています。追加した行を取り消すと、ほかの変更を保存できます。")
    }

    // 未保存の変更・対象の取り違えは、到達するすべての型と操作で同じ理由と次にすることを出し、何をしていないかは操作ごとに変える
    func testUnsavedAndWrongContextForEveryReachableTypeAndOperation() {
        let unsaved: [(Error, Operation)] = [
            (ExerciseCreationInContextError.unsavedContext, .createExercise),
            (ExerciseNameEditingInContextError.unsavedContext, .renameExercise),
            (ExerciseArchiveToggleInContextError.unsavedContext, .archiveExercise),
            (ExerciseArchiveToggleInContextError.unsavedContext, .restoreExercise),
            (MetricDefinitionEditingV1Error.unsavedContext, .saveMetricDefinitions),
            (MetricDefinitionEditingV2Error.unsavedContext, .openMetricDefinitions),
            (MetricDefinitionEditingV2Error.unsavedContext, .saveMetricDefinitions)
        ]
        for (error, operation) in unsaved {
            assertMessage(error, operation,
                          en: "Other unsaved changes are pending, so the operation was stopped. \(outcomeEN[operation]!) Save those changes first, or reopen the screen and try again.\(inputLossEN(operation))",
                          ja: "保存していない別の変更が残っているため、処理を中止しました。\(outcomeJA[operation]!)先にその変更を保存するか、画面を開き直してからもう一度お試しください。\(inputLossJA(operation))")
        }

        let wrong: [(Error, Operation)] = [
            (ExerciseNameEditingInContextError.wrongContext, .renameExercise),
            (ExerciseArchiveToggleInContextError.wrongContext, .archiveExercise),
            (ExerciseArchiveToggleInContextError.wrongContext, .restoreExercise),
            (MetricDefinitionEditingV1Error.wrongContext, .saveMetricDefinitions)
        ]
        for (error, operation) in wrong {
            assertMessage(error, operation,
                          en: "The exercise does not belong to the current data window, so the operation was stopped. \(outcomeEN[operation]!) Reopen the screen and try again.\(inputLossEN(operation))",
                          ja: "対象の種目が今のデータ画面のものではないため、処理を中止しました。\(outcomeJA[operation]!)画面を開き直してからもう一度お試しください。\(inputLossJA(operation))")
        }
    }

    // ロックを取れないとき（別のMeleteが保存中・ロックファイルを使えない）。ロックを使う5つの操作すべてで確かめる
    func testStoreLockFailuresForEveryLockedOperation() {
        let locked: [Operation] = [.createExercise, .renameExercise, .archiveExercise, .restoreExercise, .saveMetricDefinitions]
        for operation in locked {
            assertMessage(StoreWriteLockError.busy, operation,
                          en: "Another copy of Melete is saving, so the save lock could not be acquired. \(outcomeEN[operation]!) Wait a moment and try again.",
                          ja: "別のMeleteが保存中で、保存用のロックを取得できませんでした。\(outcomeJA[operation]!)少し待ってからもう一度お試しください。")
            assertMessage(StoreWriteLockError.unavailable, operation,
                          en: "The lock file in the storage folder could not be opened or locked, so the operation could not start. \(outcomeEN[operation]!) Check that the storage folder is accessible, then try again.",
                          ja: "保存先のロックファイルを開けないか、ロックできなかったため、処理を始められませんでした。\(outcomeJA[operation]!)保存先のフォルダにアクセスできるか確認してから、もう一度お試しください。")
        }
    }

    // 項目定義の保存・編集を開くときに届く項目のエラー（入力・競合・上限・履歴）
    func testMetricDefinitionErrorsForSaveAndOpen() {
        let save = Operation.saveMetricDefinitions
        assertMessage(MetricDefinitionEditingError.invalid, save,
                      en: "Enter a name and unit for every metric, and give each metric a different name (names that differ only in capitalization count as the same). \(outcomeEN[save]!)",
                      ja: "項目名と単位をすべて入力し、項目名が重複しないようにしてください（大文字と小文字の違いだけでは別の名前になりません）。\(outcomeJA[save]!)")
        assertMessage(MetricDefinitionEditingError.changed, save,
                      en: "The metric definitions were changed elsewhere after this screen was opened. \(outcomeEN[save]!) This cannot be saved as is. Close and reopen the screen, then enter your changes again from the latest definitions.\(Self.inputLossEN)",
                      ja: "この画面を開いた後に、項目定義がほかの画面などで変更されています。\(outcomeJA[save]!)このままでは保存できないため、画面を閉じて開き直し、最新の項目定義から入力し直してください。\(Self.inputLossJA)")
        assertMessage(MetricDefinitionEditingV2Error.changed, save,
                      en: "The metric definitions were changed elsewhere, or the changes include something this screen cannot save. \(outcomeEN[save]!) Close and reopen the screen, then enter your changes again from the latest definitions.\(Self.inputLossEN)",
                      ja: "項目定義がほかの画面などで変更されたか、この画面では保存できない変更が含まれています。\(outcomeJA[save]!)画面を閉じて開き直し、最新の項目定義から入力し直してください。\(Self.inputLossJA)")
        assertMessage(MetricDefinitionEditingV2Error.revisionOverflow, save,
                      en: "A metric has reached its revision number limit, so its name, unit, number format, and required setting cannot be changed. \(outcomeEN[save]!) Undo the changes to that metric to save your other changes.",
                      ja: "改定番号が上限に達した項目があるため、その項目の項目名・単位・入力形式・必須の設定は変更できません。\(outcomeJA[save]!)その項目の変更を元に戻すと、ほかの変更を保存できます。")

        for operation in [Operation.openMetricDefinitions, .saveMetricDefinitions] {
            assertMessage(MetricValueRevisionLinkingError.duplicateRevision, operation,
                          en: "The metric history contains a duplicate revision number, so the operation was stopped. \(outcomeEN[operation]!) If this continues after reopening the screen, the history data needs to be checked.\(inputLossEN(operation))",
                          ja: "項目の変更履歴に同じ改定番号が重複しているため、処理を中止しました。\(outcomeJA[operation]!)画面を開き直しても続く場合は、履歴データの確認が必要です。\(inputLossJA(operation))")
            assertMessage(MetricValueRevisionLinkingError.snapshotMismatch, operation,
                          en: "The metric definitions do not match the latest entry in their history, so the operation was stopped. \(outcomeEN[operation]!) If this continues after reopening the screen, the history data needs to be checked.\(inputLossEN(operation))",
                          ja: "項目定義と変更履歴の最新の内容が一致しないため、処理を中止しました。\(outcomeJA[operation]!)画面を開き直しても続く場合は、履歴データの確認が必要です。\(inputLossJA(operation))")
        }
    }

    // 操作を取り違えない: アーカイブと戻す、開くと保存で別の文になり、開く失敗を保存の失敗と書かない
    func testOperationIsNotMixedUp() {
        let archive = ExerciseManagementErrorText.message(for: StoreWriteLockError.busy, operation: .archiveExercise, localizer: english)
        let restore = ExerciseManagementErrorText.message(for: StoreWriteLockError.busy, operation: .restoreExercise, localizer: english)
        // 外側の文の訳が欠落すると操作ごとの部分が差し込まれないので、そのときだけ比べない（警告）
        if LocalizationAssertion.isComparable(archive + "\n" + restore, localizer: english) {
            XCTAssertNotEqual(archive, restore)
        }
        XCTAssertFalse(restore.contains("was not archived."))
        XCTAssertFalse(ExerciseManagementErrorText.message(for: StoreWriteLockError.busy, operation: .restoreExercise, localizer: japanese).contains("アーカイブしていません"))

        let openErrors: [Error] = [
            MetricDefinitionEditingV2Error.unsavedContext, MetricDefinitionEditingV2Error.changed,
            MetricValueRevisionLinkingError.duplicateRevision, MetricValueRevisionLinkingError.snapshotMismatch
        ]
        for error in openErrors {
            let en = ExerciseManagementErrorText.message(for: error, operation: .openMetricDefinitions, localizer: english)
            let ja = ExerciseManagementErrorText.message(for: error, operation: .openMetricDefinitions, localizer: japanese)
            XCTAssertFalse(en.contains("not saved"), en)
            XCTAssertFalse(en.contains("cannot save"), en)
            XCTAssertFalse(en.contains("enter your changes again"), en)
            XCTAssertFalse(ja.contains("保存していません"), ja)
            XCTAssertFalse(ja.contains("保存できない"), ja)
            XCTAssertFalse(ja.contains("入力し直して"), ja)
        }
        XCTAssertNotEqual(
            ExerciseManagementErrorText.message(for: MetricDefinitionEditingV2Error.changed, operation: .openMetricDefinitions, localizer: english),
            ExerciseManagementErrorText.message(for: MetricDefinitionEditingV2Error.changed, operation: .saveMetricDefinitions, localizer: english)
        )

        let rename = ExerciseManagementErrorText.message(for: ExerciseNameEditError.emptyName, operation: .renameExercise, localizer: english)
        XCTAssertFalse(rename.contains("created"))
    }

    // 画面を開き直す・閉じるよう案内するすべてのエラーで、入力がある操作（作成・名前変更・項目の保存）には
    // 閉じると未保存の入力が消えるので先に控える警告を文末に付け、入力がない操作（アーカイブ・戻す・開く）には付けない
    func testReopenGuidanceWarnsAboutInputLossOnlyForOperationsWithInput() {
        let reopenErrors: [Error] = [
            ExerciseCreationInContextError.unsavedContext,
            ExerciseNameEditingInContextError.unsavedContext, ExerciseNameEditingInContextError.wrongContext,
            ExerciseArchiveToggleInContextError.unsavedContext, ExerciseArchiveToggleInContextError.wrongContext,
            MetricDefinitionEditingError.changed,
            MetricDefinitionEditingV1Error.unsavedContext, MetricDefinitionEditingV1Error.wrongContext,
            MetricDefinitionEditingV2Error.unsavedContext, MetricDefinitionEditingV2Error.changed,
            MetricValueRevisionLinkingError.duplicateRevision, MetricValueRevisionLinkingError.snapshotMismatch
        ]
        for error in reopenErrors {
            for operation in allOperations {
                let en = ExerciseManagementErrorText.message(for: error, operation: operation, localizer: english)
                let ja = ExerciseManagementErrorText.message(for: error, operation: operation, localizer: japanese)
                // 再開の案内（開き直す・閉じる）が入っている前提を確かめる
                if LocalizationAssertion.isComparable(en, localizer: english) { XCTAssertTrue(en.lowercased().contains("reopen"), "\(error) \(operation): \(en)") }
                LocalizationAssertion.contains(ja, "開き直", localizer: japanese, "\(error) \(operation): \(ja)")
                if draftOperations.contains(operation) {
                    if LocalizationAssertion.isComparable(en, localizer: english) { XCTAssertTrue(en.hasSuffix(Self.inputLossEN), "\(error) \(operation): \(en)") }
                    if LocalizationAssertion.isComparable(ja, localizer: japanese) { XCTAssertTrue(ja.hasSuffix(Self.inputLossJA), "\(error) \(operation): \(ja)") }
                    LocalizationAssertion.contains(en, "copy down anything you need", localizer: english, en)
                    LocalizationAssertion.contains(ja, "控えてください", localizer: japanese, ja)
                } else {
                    // 入力がない操作では、入力が残っている・消えるとは書かない
                    XCTAssertFalse(en.contains("discards your unsaved input"), "\(error) \(operation): \(en)")
                    XCTAssertFalse(en.contains("Your input"), "\(error) \(operation): \(en)")
                    XCTAssertFalse(ja.contains("入力内容は消える"), "\(error) \(operation): \(ja)")
                    XCTAssertFalse(ja.contains("入力した内容"), "\(error) \(operation): \(ja)")
                }
            }
        }

        // 再開を案内しないエラーには、どの操作でも警告を付けない
        let otherErrors: [Error] = [
            ExerciseNameEditError.emptyName,
            MetricDefinitionEditingError.invalid, MetricDefinitionEditingError.sortOrderOverflow,
            MetricDefinitionEditingV2Error.revisionOverflow,
            StoreWriteLockError.busy, StoreWriteLockError.unavailable
        ]
        for error in otherErrors {
            for operation in allOperations {
                XCTAssertFalse(ExerciseManagementErrorText.message(for: error, operation: operation, localizer: english).contains("discards your unsaved input"), "\(error) \(operation)")
                XCTAssertFalse(ExerciseManagementErrorText.message(for: error, operation: operation, localizer: japanese).contains("入力内容は消える"), "\(error) \(operation)")
            }
        }
    }

    // 知らないエラー・この画面で扱わないcaseは、エラー自身の説明（日本語のまま・macOSの言語）を出さず、表示言語の汎用の文にする
    func testUnknownAndUnhandledErrorsShowGenericLocalizedText() {
        struct SyntheticFailure: LocalizedError {
            var errorDescription: String? { "synthetic failure description" }
        }
        let others: [Error] = [
            SyntheticFailure(),
            NSError(domain: "SyntheticDomain", code: 42, userInfo: [NSLocalizedDescriptionKey: "synthetic ns error"]),
            MetricValueRevisionLinkingError.missingEntity,
            MetricValueRevisionLinkingError.metricMismatch,
            MetricValueRevisionLinkingError.valueAlreadyLinked
        ]
        let operations: [Operation] = [.createExercise, .renameExercise, .archiveExercise, .restoreExercise, .openMetricDefinitions, .saveMetricDefinitions]
        for error in others {
            for operation in operations {
                let en = ExerciseManagementErrorText.message(for: error, operation: operation, localizer: english)
                let ja = ExerciseManagementErrorText.message(for: error, operation: operation, localizer: japanese)
                LocalizationAssertion.equal(en, unexpectedErrorEnglish, key: "common.error.unexpected", language: .english, localizer: english)
                LocalizationAssertion.equal(ja, unexpectedErrorJapanese, key: "common.error.unexpected", language: .japanese, localizer: japanese)
                XCTAssertNotEqual(en, error.localizedDescription, "\(error) \(operation)")
                XCTAssertNotEqual(ja, error.localizedDescription, "\(error) \(operation)")
            }
        }
        XCTAssertEqual(MetricValueRevisionLinkingError.missingEntity.localizedDescription, "値または項目改定が見つかりません。")
    }

    // 実際の境界（メモリ上だけのストア）で未保存の変更があると拒否し、対象を変えず、既存の未保存変更も消さないこと
    func testRealBoundariesRejectUnsavedContextWithoutChangingAnything() throws {
        let container = try ModelContainer(for: Schema(MeleteSchemaV1.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let exercise = Exercise(name: "Synthetic Press", metrics: [MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)])
        context.insert(exercise)
        try context.save()
        // 無関係な未保存の変更を作る
        context.insert(Exercise(name: "Synthetic Pending", metrics: []))

        XCTAssertThrowsError(try ExerciseArchiveToggleInContext.toggle(exercise, in: context)) { error in
            XCTAssertEqual(error as? ExerciseArchiveToggleInContextError, .unsavedContext)
            LocalizationAssertion.equal(ExerciseManagementErrorText.message(for: error, operation: .archiveExercise, localizer: english), "Other unsaved changes are pending, so the operation was stopped. The exercise was not archived. The exercise and its records remain unchanged. Save those changes first, or reopen the screen and try again.", localizer: english)
        }
        XCTAssertFalse(exercise.isArchived)

        XCTAssertThrowsError(try ExerciseNameEditingInContext.save("Synthetic Renamed", for: exercise, in: context)) { error in
            XCTAssertEqual(error as? ExerciseNameEditingInContextError, .unsavedContext)
            LocalizationAssertion.equal(ExerciseManagementErrorText.message(for: error, operation: .renameExercise, localizer: japanese), "保存していない別の変更が残っているため、処理を中止しました。種目名は変更していません。入力した内容はこの画面に残っています。先にその変更を保存するか、画面を開き直してからもう一度お試しください。画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。", localizer: japanese)
        }
        XCTAssertEqual(exercise.name, "Synthetic Press")

        XCTAssertThrowsError(try MetricDefinitionEditingV2.draft(for: exercise, in: context)) { error in
            guard case .unsavedContext? = error as? MetricDefinitionEditingV2Error else { return XCTFail("\(error)") }
            LocalizationAssertion.equal(ExerciseManagementErrorText.message(for: error, operation: .openMetricDefinitions, localizer: english), "Other unsaved changes are pending, so the operation was stopped. The metric editor was not opened. Metric definitions and recorded values were not changed. Save those changes first, or reopen the screen and try again.", localizer: english)
        }
        // 拒否しても、既存の未保存の変更は破棄しない
        XCTAssertTrue(context.hasChanges)
    }
}

/// 運動記録の編集・セット追加・セット削除・種目記録削除・運動全体の削除で画面に出すエラー文（WorkoutRecordErrorText）を、
/// 型・case・操作ごとに日英で確かめる。期待値はカタログから取らず、このファイルに固定文字列で書く。
/// エラーは合成した値か、メモリ上だけのストアで実際の保存・削除の入口から作る（実データ・ファイル・通信を使わない）
@MainActor
final class WorkoutRecordErrorTextTests: XCTestCase {
    private typealias Operation = WorkoutRecordErrorText.Operation

    private let english = Localizer(language: .english, showsMissingKeys: true)
    private let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    private static let inputLossEN = " Closing this screen discards your unsaved input, so copy down anything you need before closing it."
    private static let inputLossJA = "画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。"

    // 画面に入力があるか（本体の判定とは別に、期待値として書く）
    private func hasInput(_ operation: Operation) -> Bool {
        switch operation {
        case .saveEdits: true
        case let .addSet(input), let .prepareSetDeletion(input), let .prepareRecordDeletion(input): input
        case .deleteSet, .deleteRecord, .prepareWorkoutDeletion, .deleteWorkout: false
        }
    }

    // 操作ごとの「何をしていないか」（英語）。入力がある操作は、入力が残っていることを続ける
    private func outcomeEN(_ operation: Operation) -> String {
        let base = switch operation {
        case .saveEdits: "The changes to this workout (date, values, and added sets) were not saved."
        case .addSet: "No set was added."
        case .prepareSetDeletion, .deleteSet: "The set was not deleted."
        case .prepareRecordDeletion, .deleteRecord: "The exercise record was not deleted."
        case .prepareWorkoutDeletion, .deleteWorkout: "The workout was not deleted."
        }
        return hasInput(operation) ? base + " Your input is still on this screen." : base
    }

    // 操作ごとの「何をしていないか」（日本語）
    private func outcomeJA(_ operation: Operation) -> String {
        let base = switch operation {
        case .saveEdits: "運動記録の変更（日付・数値・追加セット）は保存していません。"
        case .addSet: "セットは追加していません。"
        case .prepareSetDeletion, .deleteSet: "セットは削除していません。"
        case .prepareRecordDeletion, .deleteRecord: "種目記録は削除していません。"
        case .prepareWorkoutDeletion, .deleteWorkout: "運動記録は削除していません。"
        }
        return hasInput(operation) ? base + "入力した内容はこの画面に残っています。" : base
    }

    private func inputLossEN(_ operation: Operation) -> String { hasInput(operation) ? Self.inputLossEN : "" }
    private func inputLossJA(_ operation: Operation) -> String { hasInput(operation) ? Self.inputLossJA : "" }

    private let deletionOperations: [Operation] = [
        .prepareSetDeletion(hasUnsavedInput: false), .prepareSetDeletion(hasUnsavedInput: true), .deleteSet,
        .prepareRecordDeletion(hasUnsavedInput: false), .prepareRecordDeletion(hasUnsavedInput: true), .deleteRecord,
        .prepareWorkoutDeletion, .deleteWorkout
    ]

    private func assertMessage(_ error: Error, _ operation: Operation, en: String, ja: String, file: StaticString = #filePath, line: UInt = #line) {
        LocalizationAssertion.equal(WorkoutRecordErrorText.message(for: error, operation: operation, localizer: english), en, localizer: english, "\(error) \(operation) en", file: file, line: line)
        LocalizationAssertion.equal(WorkoutRecordErrorText.message(for: error, operation: operation, localizer: japanese), ja, localizer: japanese, "\(error) \(operation) ja", file: file, line: line)
    }

    // WorkoutValueEditError の各caseを保存したときの期待値。caseが増えたらここがコンパイルエラーになり、追加漏れに気づける
    private func expectedSaveEdits(_ error: WorkoutValueEditError) -> (en: String, ja: String) {
        let o = outcomeEN(.saveEdits), p = outcomeJA(.saveEdits)
        let w = Self.inputLossEN, v = Self.inputLossJA
        switch error {
        case let .invalid(exercise, set, metric):
            return ("\(exercise), set \(set): enter a valid number of 0 or more for “\(metric)”. \(o)",
                    "\(exercise)・セット\(set)の「\(metric)」は0以上の有効な数値を入力してください。\(p)")
        case let .required(exercise, set, metric):
            return ("\(exercise), set \(set): “\(metric)” is required. \(o)",
                    "\(exercise)・セット\(set)の「\(metric)」は必須です。\(p)")
        case .invalidDrafts:
            return ("Some values could not be read. \(o) Check the values and try again.",
                    "読み取れない入力値があります。\(p)入力値を確認してから、もう一度お試しください。")
        case .invalidStoredDay:
            return ("The saved date of this workout is invalid, so it cannot be edited. \(o) If this continues after reopening the screen, the saved data needs to be checked.\(w)",
                    "保存済みの運動日が正しくないため、この運動記録は編集できません。\(p)画面を開き直しても続く場合は、保存データの確認が必要です。\(v)")
        case .futureDay:
            return ("Choose today or an earlier date for the workout. \(o)",
                    "運動日は今日以前の日付を選択してください。\(p)")
        case .exerciseUnavailable:
            return ("The exercise for an added set was not found or has been archived. \(o) Cancel the added sets for that exercise to save your other changes, or reopen the screen.\(w)",
                    "追加セットの種目が見つからないか、アーカイブ済みです。\(p)その種目の追加セットを取り消すとほかの変更を保存できます。または画面を開き直してください。\(v)")
        case .metricsChanged:
            return ("The exercise may be missing or archived, or its active metrics may have changed. The changes to this workout (date, values, and added sets) were not saved. Your input is still on this screen. Cancel the added set to save your other changes, or close and reopen the screen, then review and save your changes. Closing this screen discards your unsaved input, so copy down anything you need before closing it.",
                    "種目が見つからないかアーカイブされたか、有効な記録項目が変わった可能性があります。運動記録の変更（日付・数値・追加セット）は保存していません。入力した内容はこの画面に残っています。追加セットを取り消すと、ほかの変更を保存できます。画面を閉じて開き直してから、変更内容を確認して保存してください。画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。")
        case .duplicateAdditionDraft:
            return ("The added sets contain a duplicate entry. \(o) Close and reopen the screen, then add the sets again.\(w)",
                    "追加セットの入力が重複しています。\(p)画面を閉じて開き直してから、セットを追加し直してください。\(v)")
        case .setOrderOverflow:
            return ("The set number limit has been reached, so no more sets can be added. \(o) Cancel the added sets to save your other changes.",
                    "セット番号が上限に達したため、これ以上セットを追加できません。\(p)追加セットを取り消すと、ほかの変更を保存できます。")
        case .emptySetMetrics:
            return ("An exercise with no active metrics cannot get an empty set. \(o) Cancel that added set to save your other changes.",
                    "有効な記録項目がない種目には、空のセットを追加できません。\(p)その追加セットを取り消すと、ほかの変更を保存できます。")
        case .storedValueMismatch:
            return ("The values on this screen no longer match the saved workout. \(o) Close and reopen the screen, then enter your changes again.\(w)",
                    "この画面の内容が保存済みの記録値と一致しません。\(p)画面を閉じて開き直してから、変更を入力し直してください。\(v)")
        case .unsavedContext:
            return ("Other unsaved changes are pending, so the operation was stopped. \(o) Save those changes first, or reopen the screen and try again.\(w)",
                    "保存していない別の変更が残っているため、処理を中止しました。\(p)先にその変更を保存するか、画面を開き直してからもう一度お試しください。\(v)")
        case .workoutContextMismatch:
            return ("This workout was changed elsewhere after this screen was opened, or it does not belong to the current data window. \(o) Close and reopen the screen, then enter your changes again.\(w)",
                    "この画面を開いた後に運動記録がほかの画面などで変更されたか、今のデータ画面のものではありません。\(p)画面を閉じて開き直してから、変更を入力し直してください。\(v)")
        }
    }

    // 1件を全文で書き、文の組み立て（理由＋何をしていないか＋次にすること＋警告）と区切りを確かめる
    func testRepresentativeMessagesAreSpelledOutInBothLanguages() {
        assertMessage(WorkoutSetDeletionError.changed, .deleteSet,
                      en: "The item to delete was changed elsewhere after it was shown on this screen. The set was not deleted. Close and reopen the screen to load the latest records, then try again.",
                      ja: "削除の対象が、この画面に表示した後にほかの画面などで変更されています。セットは削除していません。画面を閉じて開き直し、最新の記録を確認してからもう一度お試しください。")
        assertMessage(WorkoutValueEditError.storedValueMismatch, .saveEdits,
                      en: "The values on this screen no longer match the saved workout. The changes to this workout (date, values, and added sets) were not saved. Your input is still on this screen. Close and reopen the screen, then enter your changes again. Closing this screen discards your unsaved input, so copy down anything you need before closing it.",
                      ja: "この画面の内容が保存済みの記録値と一致しません。運動記録の変更（日付・数値・追加セット）は保存していません。入力した内容はこの画面に残っています。画面を閉じて開き直してから、変更を入力し直してください。画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。")
        assertMessage(StoreWriteLockError.busy, .deleteWorkout,
                      en: "Another copy of Melete is saving, so the save lock could not be acquired. The workout was not deleted. Wait a moment and try again.",
                      ja: "別のMeleteが保存中で、保存用のロックを取得できませんでした。運動記録は削除していません。少し待ってからもう一度お試しください。")
    }

    // 保存（日付・数値・追加セット）で届く WorkoutValueEditError の全case
    func testEveryWorkoutValueEditErrorWhenSavingEdits() {
        let all: [WorkoutValueEditError] = [
            .invalid(exerciseName: "Bench Press", setOrder: 2, metricName: "Weight"),
            .required(exerciseName: "ベンチプレス", setOrder: 3, metricName: "重量"),
            .invalidDrafts, .invalidStoredDay, .futureDay, .exerciseUnavailable, .metricsChanged,
            .duplicateAdditionDraft, .setOrderOverflow, .emptySetMetrics, .storedValueMismatch,
            .unsavedContext, .workoutContextMismatch
        ]
        for error in all {
            let expected = expectedSaveEdits(error)
            assertMessage(error, .saveEdits, en: expected.en, ja: expected.ja)
        }
    }

    // 利用者が付けた種目名・項目名は、どちらの言語でも翻訳せずそのまま出す
    func testUserValuesAreKeptVerbatimInBothLanguages() {
        for (exercise, metric) in [("ベンチプレス", "重量"), ("Bench Press", "Weight")] {
            let error = WorkoutValueEditError.invalid(exerciseName: exercise, setOrder: 2, metricName: metric)
            for localizer in [english, japanese] {
                let message = WorkoutRecordErrorText.message(for: error, operation: .saveEdits, localizer: localizer)
                LocalizationAssertion.contains(message, exercise, localizer: localizer)
                LocalizationAssertion.contains(message, metric, localizer: localizer)
            }
        }
        assertMessage(WorkoutValueEditError.invalid(exerciseName: "ベンチプレス", setOrder: 2, metricName: "重量"), .saveEdits,
                      en: "ベンチプレス, set 2: enter a valid number of 0 or more for “重量”. The changes to this workout (date, values, and added sets) were not saved. Your input is still on this screen.",
                      ja: "ベンチプレス・セット2の「重量」は0以上の有効な数値を入力してください。運動記録の変更（日付・数値・追加セット）は保存していません。入力した内容はこの画面に残っています。")
    }

    // セットの入力欄を用意するとき（V2）に届くエラー。入力があるときだけ、入力が残ることと消える警告を付ける
    func testErrorsWhenAddingSet() {
        for operation in [Operation.addSet(hasUnsavedInput: false), .addSet(hasUnsavedInput: true)] {
            let o = outcomeEN(operation), p = outcomeJA(operation)
            assertMessage(WorkoutValueEditError.metricsChanged, operation,
                          en: "The exercise may be missing or archived, or its active metrics may have changed. \(o) Close and reopen the screen, then try adding the set again.\(inputLossEN(operation))",
                          ja: "種目が見つからないかアーカイブされたか、有効な記録項目が変わった可能性があります。\(p)画面を閉じて開き直してから、もう一度セットを追加してください。\(inputLossJA(operation))")
            assertMessage(WorkoutCreationV2Error.unsavedContext, operation,
                          en: "Other unsaved changes are pending, so the operation was stopped. \(o) Save those changes first, or reopen the screen and try again.\(inputLossEN(operation))",
                          ja: "保存していない別の変更が残っているため、処理を中止しました。\(p)先にその変更を保存するか、画面を開き直してからもう一度お試しください。\(inputLossJA(operation))")
        }
        LocalizationAssertion.equal(WorkoutRecordErrorText.message(for: WorkoutValueEditError.metricsChanged, operation: .addSet(hasUnsavedInput: false), localizer: english), "The exercise may be missing or archived, or its active metrics may have changed. No set was added. Close and reopen the screen, then try adding the set again.", localizer: english)
    }

    func testMetricsChangedTextForSavingAndAddingSet() {
        for operation in [Operation.saveEdits, .addSet(hasUnsavedInput: false), .addSet(hasUnsavedInput: true)] {
            let o = outcomeEN(operation), p = outcomeJA(operation)
            let isSaving: Bool = { if case .saveEdits = operation { true } else { false } }()
            let retryEN = isSaving ? "then review and save your changes." : "then try adding the set again."
            let retryJA = isSaving ? "変更内容を確認して保存してください。" : "もう一度セットを追加してください。"
            let nextEN = isSaving ? "Cancel the added set to save your other changes, or close and reopen the screen, " : "Close and reopen the screen, "
            let nextJA = isSaving ? "追加セットを取り消すと、ほかの変更を保存できます。画面を閉じて開き直してから、" : "画面を閉じて開き直してから、"
            assertMessage(WorkoutValueEditError.metricsChanged, operation,
                          en: "The exercise may be missing or archived, or its active metrics may have changed. \(o) \(nextEN)\(retryEN)\(inputLossEN(operation))",
                          ja: "種目が見つからないかアーカイブされたか、有効な記録項目が変わった可能性があります。\(p)\(nextJA)\(retryJA)\(inputLossJA(operation))")
        }
    }

    // V2の保存先の取り違え・未保存の変更と、項目の改定への結び付けのエラー（全case）。保存とセットの追加の両方で確かめる
    func testV2AndRevisionLinkingErrorsForSaveAndAddSet() {
        for operation in [Operation.saveEdits, .addSet(hasUnsavedInput: false), .addSet(hasUnsavedInput: true)] {
            let o = outcomeEN(operation), p = outcomeJA(operation)
            let w = inputLossEN(operation), v = inputLossJA(operation)
            assertMessage(WorkoutValueEditingV2Error.workoutContextMismatch, operation,
                          en: "This workout does not belong to the current data window. \(o) Close and reopen the screen, then enter your changes again.\(w)",
                          ja: "この運動記録は今のデータ画面のものではありません。\(p)画面を閉じて開き直してから、変更を入力し直してください。\(v)")
            assertMessage(WorkoutCreationV2Error.unsavedContext, operation,
                          en: "Other unsaved changes are pending, so the operation was stopped. \(o) Save those changes first, or reopen the screen and try again.\(w)",
                          ja: "保存していない別の変更が残っているため、処理を中止しました。\(p)先にその変更を保存するか、画面を開き直してからもう一度お試しください。\(v)")

            let historyNextEN = "If this continues after reopening the screen, the history data needs to be checked."
            let historyNextJA = "画面を開き直しても続く場合は、履歴データの確認が必要です。"
            let linking: [(MetricValueRevisionLinkingError, String, String)] = [
                (.missingEntity, "A value or metric revision for the added set could not be found, so the operation was stopped.", "追加セットの値または項目の改定が見つからないため、処理を中止しました。"),
                (.metricMismatch, "A value in the added set does not match the metric of its revision, so the operation was stopped.", "追加セットの値と項目の改定とで項目が一致しないため、処理を中止しました。"),
                (.valueAlreadyLinked, "A value in the added set is already linked to a metric revision, so the operation was stopped.", "追加セットの値にはすでに項目の改定が結び付いているため、処理を中止しました。"),
                (.duplicateRevision, "The metric history contains a duplicate revision number, so the operation was stopped.", "項目の変更履歴に同じ改定番号が重複しているため、処理を中止しました。"),
                (.snapshotMismatch, "The metric definitions do not match the latest entry in their history, so the operation was stopped.", "項目定義と変更履歴の最新の内容が一致しないため、処理を中止しました。")
            ]
            for (error, reasonEN, reasonJA) in linking {
                assertMessage(error, operation,
                              en: "\(reasonEN) \(o) \(historyNextEN)\(w)",
                              ja: "\(reasonJA)\(p)\(historyNextJA)\(v)")
            }
        }
    }

    // セット・種目記録・運動全体の削除（確認を開く・実行する）で届くエラー。競合・未保存の変更・見つからないを区別する
    func testDeletionErrorsForEveryDeletionOperation() {
        for operation in deletionOperations {
            let o = outcomeEN(operation), p = outcomeJA(operation)
            let w = inputLossEN(operation), v = inputLossJA(operation)
            assertMessage(WorkoutSetDeletionError.unsavedContext, operation,
                          en: "Other unsaved changes are pending, so the operation was stopped. \(o) Save those changes first, or reopen the screen and try again.\(w)",
                          ja: "保存していない別の変更が残っているため、処理を中止しました。\(p)先にその変更を保存するか、画面を開き直してからもう一度お試しください。\(v)")
            assertMessage(WorkoutDeletionError.notFound, operation,
                          en: "The item to delete could not be found. It may already have been deleted. \(o) Check the latest records, then try again.",
                          ja: "削除の対象が見つかりません。すでに削除された可能性があります。\(p)最新の記録を確認してから、もう一度お試しください。")
            switch operation {
            case .prepareWorkoutDeletion, .deleteWorkout:
                // 履歴の画面からの削除は、履歴で最新の記録を確かめるよう案内する（編集画面を開き直す案内はしない）
                assertMessage(WorkoutSetDeletionError.changed, operation,
                              en: "This workout was changed elsewhere after it was shown in the history. \(o) Check the latest records in the history, then try again.",
                              ja: "この運動記録は、履歴に表示した後にほかの画面などで変更されています。\(p)履歴で最新の記録を確認してから、もう一度お試しください。")
            default:
                assertMessage(WorkoutSetDeletionError.changed, operation,
                              en: "The item to delete was changed elsewhere after it was shown on this screen. \(o) Close and reopen the screen to load the latest records, then try again.\(w)",
                              ja: "削除の対象が、この画面に表示した後にほかの画面などで変更されています。\(p)画面を閉じて開き直し、最新の記録を確認してからもう一度お試しください。\(v)")
            }
        }
    }

    // ロックを取れないとき。ロックを使う保存・削除の操作すべてで確かめる
    func testStoreLockFailuresForEveryLockedOperation() {
        for operation in [Operation.saveEdits, .deleteSet, .deleteRecord, .deleteWorkout] {
            let o = outcomeEN(operation), p = outcomeJA(operation)
            assertMessage(StoreWriteLockError.busy, operation,
                          en: "Another copy of Melete is saving, so the save lock could not be acquired. \(o) Wait a moment and try again.",
                          ja: "別のMeleteが保存中で、保存用のロックを取得できませんでした。\(p)少し待ってからもう一度お試しください。")
            assertMessage(StoreWriteLockError.unavailable, operation,
                          en: "The lock file in the storage folder could not be opened or locked, so the operation could not start. \(o) Check that the storage folder is accessible, then try again.",
                          ja: "保存先のロックファイルを開けないか、ロックできなかったため、処理を始められませんでした。\(p)保存先のフォルダにアクセスできるか確認してから、もう一度お試しください。")
        }
    }

    // 操作を取り違えない: セット・種目記録・運動全体の削除で、削除していない対象を別々に書く。削除の失敗を保存の失敗と書かない
    func testOperationIsNotMixedUp() {
        let set = WorkoutRecordErrorText.message(for: WorkoutSetDeletionError.changed, operation: .deleteSet, localizer: english)
        let record = WorkoutRecordErrorText.message(for: WorkoutSetDeletionError.changed, operation: .deleteRecord, localizer: english)
        let workout = WorkoutRecordErrorText.message(for: WorkoutSetDeletionError.changed, operation: .deleteWorkout, localizer: english)
        LocalizationAssertion.contains(set, "The set was not deleted.", localizer: english)
        LocalizationAssertion.contains(record, "The exercise record was not deleted.", localizer: english)
        LocalizationAssertion.contains(workout, "The workout was not deleted.", localizer: english)
        let deletionErrors: [Error] = [WorkoutSetDeletionError.unsavedContext, WorkoutSetDeletionError.changed, WorkoutDeletionError.notFound, StoreWriteLockError.busy]
        for operation in deletionOperations {
            for error in deletionErrors {
                let en = WorkoutRecordErrorText.message(for: error, operation: operation, localizer: english)
                let ja = WorkoutRecordErrorText.message(for: error, operation: operation, localizer: japanese)
                XCTAssertFalse(en.contains("not saved"), en)
                XCTAssertFalse(ja.contains("保存していません"), ja)
            }
        }
        let addSet = WorkoutRecordErrorText.message(for: WorkoutValueEditError.metricsChanged, operation: .addSet(hasUnsavedInput: true), localizer: english)
        XCTAssertFalse(addSet.contains("not saved"), addSet)
    }

    // 画面を開き直す・閉じるよう案内するエラーでは、編集画面に入力がある操作にだけ、入力が消える警告を文末に付ける
    func testInputLossWarningOnlyWhenInputExists() {
        let reopenErrors: [Error] = [
            WorkoutSetDeletionError.unsavedContext, WorkoutSetDeletionError.changed,
            WorkoutValueEditError.unsavedContext, WorkoutValueEditError.storedValueMismatch, WorkoutValueEditError.workoutContextMismatch,
            WorkoutValueEditError.metricsChanged, WorkoutValueEditError.invalidStoredDay,
            WorkoutValueEditingV2Error.workoutContextMismatch, WorkoutCreationV2Error.unsavedContext,
            MetricValueRevisionLinkingError.duplicateRevision, MetricValueRevisionLinkingError.missingEntity
        ]
        let operations: [Operation] = [.saveEdits, .addSet(hasUnsavedInput: true), .addSet(hasUnsavedInput: false),
                                       .prepareSetDeletion(hasUnsavedInput: true), .prepareSetDeletion(hasUnsavedInput: false), .deleteSet,
                                       .prepareRecordDeletion(hasUnsavedInput: true), .prepareRecordDeletion(hasUnsavedInput: false), .deleteRecord]
        for error in reopenErrors {
            for operation in operations {
                let en = WorkoutRecordErrorText.message(for: error, operation: operation, localizer: english)
                let ja = WorkoutRecordErrorText.message(for: error, operation: operation, localizer: japanese)
                if LocalizationAssertion.isComparable(en, localizer: english) { XCTAssertTrue(en.lowercased().contains("reopen"), "\(error) \(operation): \(en)") }
                LocalizationAssertion.contains(ja, "開き直", localizer: japanese, "\(error) \(operation): \(ja)")
                if hasInput(operation) {
                    if LocalizationAssertion.isComparable(en, localizer: english) { XCTAssertTrue(en.hasSuffix(Self.inputLossEN), "\(error) \(operation): \(en)") }
                    if LocalizationAssertion.isComparable(ja, localizer: japanese) { XCTAssertTrue(ja.hasSuffix(Self.inputLossJA), "\(error) \(operation): \(ja)") }
                    LocalizationAssertion.contains(en, "Your input is still on this screen.", localizer: english, en)
                } else {
                    XCTAssertFalse(en.contains("discards your unsaved input"), "\(error) \(operation): \(en)")
                    XCTAssertFalse(en.contains("Your input"), "\(error) \(operation): \(en)")
                    XCTAssertFalse(ja.contains("入力内容は消える"), "\(error) \(operation): \(ja)")
                    XCTAssertFalse(ja.contains("入力した内容"), "\(error) \(operation): \(ja)")
                }
            }
        }
        // 再開を案内しないエラーには、入力がある操作でも警告を付けない
        let otherErrors: [Error] = [WorkoutValueEditError.futureDay, WorkoutValueEditError.setOrderOverflow, WorkoutValueEditError.invalidDrafts,
                                    StoreWriteLockError.busy, StoreWriteLockError.unavailable, WorkoutDeletionError.notFound]
        for error in otherErrors {
            XCTAssertFalse(WorkoutRecordErrorText.message(for: error, operation: .saveEdits, localizer: english).contains("discards your unsaved input"), "\(error)")
            XCTAssertFalse(WorkoutRecordErrorText.message(for: error, operation: .saveEdits, localizer: japanese).contains("入力内容は消える"), "\(error)")
        }
    }

    // 編集画面を開いた時点で保存済みの運動日が不正なときの案内（保存の失敗とは書かない）
    func testInvalidStoredDayNotice() {
        LocalizationAssertion.equal(WorkoutRecordErrorText.invalidStoredDayNotice(localizer: english), "The saved date of this workout is invalid, so it cannot be edited. The workout has not been changed.", localizer: english)
        LocalizationAssertion.equal(WorkoutRecordErrorText.invalidStoredDayNotice(localizer: japanese), "保存済みの運動日が正しくないため、この運動記録は編集できません。運動記録は変更していません。", localizer: japanese)
    }

    // 知らないエラー・この画面で扱わないcaseは、エラー自身の説明（日本語のまま・macOSの言語）を出さず、表示言語の汎用の文にする
    func testUnknownAndUnhandledErrorsShowGenericLocalizedText() {
        struct SyntheticFailure: LocalizedError {
            var errorDescription: String? { "synthetic failure description" }
        }
        let others: [Error] = [
            SyntheticFailure(),
            NSError(domain: "SyntheticDomain", code: 7, userInfo: [NSLocalizedDescriptionKey: "synthetic ns error"]),
            WorkoutCreationV2Error.invalidEntries, WorkoutCreationV2Error.missingReference, WorkoutCreationV2Error.ambiguousMetric
        ]
        let operations: [Operation] = [.saveEdits, .addSet(hasUnsavedInput: true)] + deletionOperations
        for error in others {
            for operation in operations {
                let en = WorkoutRecordErrorText.message(for: error, operation: operation, localizer: english)
                let ja = WorkoutRecordErrorText.message(for: error, operation: operation, localizer: japanese)
                LocalizationAssertion.equal(en, unexpectedErrorEnglish, key: "common.error.unexpected", language: .english, localizer: english)
                LocalizationAssertion.equal(ja, unexpectedErrorJapanese, key: "common.error.unexpected", language: .japanese, localizer: japanese)
                XCTAssertNotEqual(en, error.localizedDescription, "\(error) \(operation)")
                XCTAssertNotEqual(ja, error.localizedDescription, "\(error) \(operation)")
            }
        }
    }

    // Models.swift のエラーの errorDescription（AIの承認の流れなどと共有）は変えていないこと
    func testSharedErrorDescriptionsAreUnchanged() {
        XCTAssertEqual(WorkoutSetDeletionError.changed.localizedDescription, "削除対象が確認後に変更されました。画面を更新してから再度お試しください。")
        XCTAssertEqual(WorkoutSetDeletionError.unsavedContext.localizedDescription, "未保存の変更があります。先に保存するか、画面を開き直してから削除してください。")
        XCTAssertEqual(WorkoutValueEditError.workoutContextMismatch.localizedDescription, "運動記録が現在のデータ画面に属していません。画面を開き直してください。")
        XCTAssertEqual(WorkoutDeletionError.notFound.localizedDescription, "削除対象の運動記録が見つかりません。履歴を更新してから再度お試しください。")
    }

    // MARK: - 実際の保存・削除の入口（メモリ上だけのストア）

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let exercise: Exercise
        let workout: Workout
        let record: ExerciseRecord
        let set: SetRecord
    }

    // 合成の種目・運動記録（1種目・1セット・重量60kg）を、テストごとに別名のメモリ上だけのストアへ保存する
    private func makeFixture(_ versionedSchema: any VersionedSchema.Type) throws -> Fixture {
        let schema = Schema(versionedSchema: versionedSchema)
        let configuration = ModelConfiguration("WorkoutRecordErrorText-\(UUID().uuidString)", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let metric = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let exercise = Exercise(name: "合成ベンチプレス", metrics: [metric])
        let set = SetRecord(sortOrder: 1, values: [MetricValue(metric: metric, scaledValue: 60_000)])
        let record = ExerciseRecord(exercise: exercise, sortOrder: 0, sets: [set])
        let workout = Workout(day: .now, records: [record])
        context.insert(exercise)
        context.insert(workout)
        try context.save()
        return Fixture(container: container, context: context, exercise: exercise, workout: workout, record: record, set: set)
    }

    // 別の画面などでの変更（競合）を、別のcontextからの保存で作る
    private func changeStoredValueElsewhere(_ fixture: Fixture) throws {
        let other = ModelContext(fixture.container)
        other.autosaveEnabled = false
        let value = try XCTUnwrap(other.fetch(FetchDescriptor<MetricValue>()).first)
        value.scaledValue = 70_000
        try other.save()
    }

    private func storedValues(_ fixture: Fixture) throws -> [Int64?] {
        try ModelContext(fixture.container).fetch(FetchDescriptor<MetricValue>()).map(\.scaledValue)
    }

    private func storedWorkoutCount(_ fixture: Fixture) throws -> Int {
        try ModelContext(fixture.container).fetchCount(FetchDescriptor<Workout>())
    }

    // V1: 確認後に別の画面などで変わった記録は、セット・種目記録・運動全体のどれも削除せず、競合として伝える
    func testV1DeletionBoundariesReportConflictWithoutDeleting() throws {
        let fixture = try makeFixture(MeleteSchemaV1.self)
        let setTarget = WorkoutSetDeletionTarget(workout: fixture.workout, record: fixture.record, set: fixture.set)
        let recordTarget = WorkoutRecordDeletionTarget(workout: fixture.workout, record: fixture.record)
        let workoutTarget = try WorkoutDeletion.captureTarget(workout: fixture.workout, in: fixture.context)
        try changeStoredValueElsewhere(fixture)

        XCTAssertThrowsError(try WorkoutSetDeletion.delete(setTarget, in: fixture.context, persist: { try fixture.context.save() })) { error in
            guard case .changed? = error as? WorkoutSetDeletionError else { return XCTFail("\(error)") }
            assertMessage(error, .deleteSet,
                          en: "The item to delete was changed elsewhere after it was shown on this screen. The set was not deleted. Close and reopen the screen to load the latest records, then try again.",
                          ja: "削除の対象が、この画面に表示した後にほかの画面などで変更されています。セットは削除していません。画面を閉じて開き直し、最新の記録を確認してからもう一度お試しください。")
        }
        XCTAssertThrowsError(try WorkoutRecordDeletion.delete(recordTarget, in: fixture.context, persist: { try fixture.context.save() })) { error in
            guard case .changed? = error as? WorkoutSetDeletionError else { return XCTFail("\(error)") }
            assertMessage(error, .deleteRecord,
                          en: "The item to delete was changed elsewhere after it was shown on this screen. The exercise record was not deleted. Close and reopen the screen to load the latest records, then try again.",
                          ja: "削除の対象が、この画面に表示した後にほかの画面などで変更されています。種目記録は削除していません。画面を閉じて開き直し、最新の記録を確認してからもう一度お試しください。")
        }
        XCTAssertThrowsError(try WorkoutDeletion.delete(workoutTarget, in: fixture.context)) { error in
            guard case .changed? = error as? WorkoutSetDeletionError else { return XCTFail("\(error)") }
            assertMessage(error, .deleteWorkout,
                          en: "This workout was changed elsewhere after it was shown in the history. The workout was not deleted. Check the latest records in the history, then try again.",
                          ja: "この運動記録は、履歴に表示した後にほかの画面などで変更されています。運動記録は削除していません。履歴で最新の記録を確認してから、もう一度お試しください。")
        }
        // 何も削除せず、別の画面などでの変更もそのまま残す
        XCTAssertEqual(try storedWorkoutCount(fixture), 1)
        XCTAssertEqual(try storedValues(fixture), [70_000])
    }

    // V1: 開いた後に別の画面などで変わった運動記録の保存は、競合として伝え、別の変更を上書きしない
    func testV1SaveReportsConflictWithoutOverwriting() throws {
        let fixture = try makeFixture(MeleteSchemaV1.self)
        var drafts = WorkoutValueEditing.drafts(for: fixture.workout)
        drafts[0].text = "65"
        let baseline = WorkoutAdditionBaseline(fixture.workout)
        try changeStoredValueElsewhere(fixture)

        XCTAssertThrowsError(try WorkoutSetAdditionV1.save(drafts, additions: [], baseline: baseline, day: .now, to: fixture.workout, exercises: [fixture.exercise], in: fixture.context)) { error in
            guard case .workoutContextMismatch? = error as? WorkoutValueEditError else { return XCTFail("\(error)") }
            assertMessage(error, .saveEdits,
                          en: "This workout was changed elsewhere after this screen was opened, or it does not belong to the current data window. The changes to this workout (date, values, and added sets) were not saved. Your input is still on this screen. Close and reopen the screen, then enter your changes again. Closing this screen discards your unsaved input, so copy down anything you need before closing it.",
                          ja: "この画面を開いた後に運動記録がほかの画面などで変更されたか、今のデータ画面のものではありません。運動記録の変更（日付・数値・追加セット）は保存していません。入力した内容はこの画面に残っています。画面を閉じて開き直してから、変更を入力し直してください。画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。")
        }
        XCTAssertEqual(try storedValues(fixture), [70_000])
    }

    // V1: 未来の運動日は保存せず、入力の誤りとして伝える（値も日付も変えない）
    func testV1SaveRejectsFutureDayWithoutSaving() throws {
        let fixture = try makeFixture(MeleteSchemaV1.self)
        var drafts = WorkoutValueEditing.drafts(for: fixture.workout)
        drafts[0].text = "65"
        let originalDay = fixture.workout.day
        let now = Date.now

        XCTAssertThrowsError(try WorkoutSetAdditionV1.save(drafts, additions: [], baseline: WorkoutAdditionBaseline(fixture.workout), day: now.addingTimeInterval(3 * 86_400), to: fixture.workout, exercises: [fixture.exercise], in: fixture.context, now: now)) { error in
            guard case .futureDay? = error as? WorkoutValueEditError else { return XCTFail("\(error)") }
            assertMessage(error, .saveEdits,
                          en: "Choose today or an earlier date for the workout. The changes to this workout (date, values, and added sets) were not saved. Your input is still on this screen.",
                          ja: "運動日は今日以前の日付を選択してください。運動記録の変更（日付・数値・追加セット）は保存していません。入力した内容はこの画面に残っています。")
        }
        XCTAssertEqual(try storedValues(fixture), [60_000])
        XCTAssertEqual(fixture.workout.day, originalDay)
    }

    // V2: 未保存の変更があると、セット追加の準備・削除の確認を始めず、既存の未保存の変更も消さない
    func testV2BoundariesRejectUnsavedContext() throws {
        let fixture = try makeFixture(MeleteSchemaV2.self)
        // 無関係な未保存の変更を作る
        fixture.context.insert(Exercise(name: "Synthetic Pending", metrics: []))

        XCTAssertThrowsError(try WorkoutValueEditingV2.appendSetDraft(for: fixture.record, exercise: fixture.exercise, in: fixture.context)) { error in
            guard case .unsavedContext? = error as? WorkoutCreationV2Error else { return XCTFail("\(error)") }
            assertMessage(error, .addSet(hasUnsavedInput: true),
                          en: "Other unsaved changes are pending, so the operation was stopped. No set was added. Your input is still on this screen. Save those changes first, or reopen the screen and try again. Closing this screen discards your unsaved input, so copy down anything you need before closing it.",
                          ja: "保存していない別の変更が残っているため、処理を中止しました。セットは追加していません。入力した内容はこの画面に残っています。先にその変更を保存するか、画面を開き直してからもう一度お試しください。画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。")
        }
        XCTAssertThrowsError(try WorkoutDeletionV2.captureRecordDeletionTarget(workout: fixture.workout, record: fixture.record, in: fixture.context)) { error in
            guard case .unsavedContext? = error as? WorkoutSetDeletionError else { return XCTFail("\(error)") }
            assertMessage(error, .prepareRecordDeletion(hasUnsavedInput: false),
                          en: "Other unsaved changes are pending, so the operation was stopped. The exercise record was not deleted. Save those changes first, or reopen the screen and try again.",
                          ja: "保存していない別の変更が残っているため、処理を中止しました。種目記録は削除していません。先にその変更を保存するか、画面を開き直してからもう一度お試しください。")
        }
        XCTAssertThrowsError(try WorkoutDeletionV2.captureWorkoutDeletionTarget(workout: fixture.workout, in: fixture.context)) { error in
            guard case .unsavedContext? = error as? WorkoutSetDeletionError else { return XCTFail("\(error)") }
            assertMessage(error, .prepareWorkoutDeletion,
                          en: "Other unsaved changes are pending, so the operation was stopped. The workout was not deleted. Save those changes first, or reopen the screen and try again.",
                          ja: "保存していない別の変更が残っているため、処理を中止しました。運動記録は削除していません。先にその変更を保存するか、画面を開き直してからもう一度お試しください。")
        }
        XCTAssertTrue(fixture.context.hasChanges)
        XCTAssertEqual(try storedWorkoutCount(fixture), 1)
    }

    // V2: セット追加欄の準備中に最新の項目定義との不一致を検出する。失敗時に追加下書きは作られない。
    func testV2SetAdditionPreparationFailureDoesNotSuggestCancelingANonexistentSet() throws {
        let fixture = try makeFixture(MeleteSchemaV2.self)
        let other = ModelContext(fixture.container)
        other.autosaveEnabled = false
        let latestExercise = try XCTUnwrap(other.fetch(FetchDescriptor<Exercise>()).first)
        latestExercise.metrics.append(MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1))
        try other.save()

        XCTAssertThrowsError(try WorkoutValueEditingV2.appendSetDraft(for: fixture.record, exercise: fixture.exercise, in: fixture.context)) { error in
            guard case .metricsChanged? = error as? WorkoutValueEditError else { return XCTFail("\(error)") }
            assertMessage(error, .addSet(hasUnsavedInput: false),
                          en: "The exercise may be missing or archived, or its active metrics may have changed. No set was added. Close and reopen the screen, then try adding the set again.",
                          ja: "種目が見つからないかアーカイブされたか、有効な記録項目が変わった可能性があります。セットは追加していません。画面を閉じて開き直してから、もう一度セットを追加してください。")
        }
        XCTAssertEqual(try storedWorkoutCount(fixture), 1)
        XCTAssertEqual(try ModelContext(fixture.container).fetch(FetchDescriptor<SetRecord>()).count, 1)
    }

    // V2: 別のcontextに属する運動記録は保存せず、保存先の取り違えとして伝える
    func testV2SaveRejectsWorkoutFromAnotherContext() throws {
        let fixture = try makeFixture(MeleteSchemaV2.self)
        let other = ModelContext(fixture.container)
        other.autosaveEnabled = false
        var drafts = WorkoutValueEditing.drafts(for: fixture.workout)
        drafts[0].text = "65"

        XCTAssertThrowsError(try WorkoutValueEditingV2.save(drafts, additions: [], day: .now, to: fixture.workout, exercises: [fixture.exercise], in: other)) { error in
            guard case .workoutContextMismatch? = error as? WorkoutValueEditingV2Error else { return XCTFail("\(error)") }
            assertMessage(error, .saveEdits,
                          en: "This workout does not belong to the current data window. The changes to this workout (date, values, and added sets) were not saved. Your input is still on this screen. Close and reopen the screen, then enter your changes again. Closing this screen discards your unsaved input, so copy down anything you need before closing it.",
                          ja: "この運動記録は今のデータ画面のものではありません。運動記録の変更（日付・数値・追加セット）は保存していません。入力した内容はこの画面に残っています。画面を閉じて開き直してから、変更を入力し直してください。画面を閉じると保存していない入力内容は消えるため、必要な内容は閉じる前に控えてください。")
        }
        XCTAssertEqual(try storedValues(fixture), [60_000])
    }

    func testNewWorkoutCreationErrorsAreTranslatedIndependently() {
        let cases: [(Error, String, String)] = [
            (WorkoutCreationV1Error.unsavedContext, "There are other unsaved changes, so this workout wasn't saved. Save or cancel those changes first, then try again. Keep this screen open to retain these entries.", "ほかに未保存の変更があるため、この運動記録は保存していません。先にその変更を保存または取り消してから再度お試しください。入力を残すため、この画面は開いたままにしてください。"),
            (WorkoutCreationV2Error.unsavedContext, "There are other unsaved changes, so this workout wasn't saved. Save or cancel those changes first, then try again. Keep this screen open to retain these entries.", "ほかに未保存の変更があるため、この運動記録は保存していません。先にその変更を保存または取り消してから再度お試しください。入力を残すため、この画面は開いたままにしてください。"),
            (WorkoutCreationV1Error.invalidEntries, "Check the workout details. Nothing was saved.", "運動記録の内容を確認してください。保存していません。"),
            (WorkoutCreationV2Error.invalidEntries, "Check the workout details. Nothing was saved.", "運動記録の内容を確認してください。保存していません。"),
            (WorkoutCreationV1Error.staleDefinition, "An exercise or item changed while you were entering this workout. Nothing was saved. Your entries here are unsaved; copy them down before reopening this screen.", "入力中に種目または記録項目が変更されました。保存していません。この画面の入力は未保存です。画面を開き直す前に内容を控えてください。"),
            (WorkoutCreationV1Error.duplicateExerciseName, "An exercise with that name already exists, including archived exercises. Nothing was saved. Check Exercises and try again.", "同じ名前の種目がすでにあります（アーカイブ済みを含む）。保存していません。種目画面で確認してください。"),
            (WorkoutCreationV2Error.missingReference, "An exercise or item changed or is no longer available. Nothing was saved. Your entries here are unsaved; copy them down before reopening this screen.", "種目または項目が見つからないか、変更されています。保存していません。この画面の入力は未保存です。画面を開き直す前に内容を控えてください。"),
            (WorkoutCreationV2Error.ambiguousMetric, "An exercise has duplicate item IDs, so the workout wasn't saved. Contact support.", "種目の項目IDが重複しているため、運動記録を保存していません。サポートにお問い合わせください。"),
            (StoreWriteLockError.busy, "Another Melete process is saving. Nothing was saved. Keep this screen open and try again shortly.", "別のMeleteが保存中です。保存していません。この画面を開いたまま、少し待ってからもう一度お試しください。"),
            (StoreWriteLockError.unavailable, "Melete couldn't prepare to save. Nothing was saved. Keep this screen open and try again; contact support if this continues.", "保存の準備ができませんでした。保存していません。この画面を開いたまま再度お試しください。続く場合はサポートにお問い合わせください。"),
            (MetricValueRevisionLinkingError.missingEntity, "The item history could not be linked safely. Nothing was saved. Contact support.", "項目の履歴を安全に関連付けられませんでした。保存していません。サポートにお問い合わせください。"),
            (MetricValueRevisionLinkingError.metricMismatch, "The item history could not be linked safely. Nothing was saved. Contact support.", "項目の履歴を安全に関連付けられませんでした。保存していません。サポートにお問い合わせください。"),
            (MetricValueRevisionLinkingError.valueAlreadyLinked, "The item history could not be linked safely. Nothing was saved. Contact support.", "項目の履歴を安全に関連付けられませんでした。保存していません。サポートにお問い合わせください。"),
            (MetricValueRevisionLinkingError.duplicateRevision, "The item history has duplicate revision numbers. Nothing was saved. Contact support.", "項目の履歴に重複した改定番号があります。保存していません。サポートにお問い合わせください。"),
            (MetricValueRevisionLinkingError.snapshotMismatch, "The current item definition doesn't match its history. Nothing was saved. Contact support.", "現在の項目定義と履歴が一致しません。保存していません。サポートにお問い合わせください。"),
            (NSError(domain: "synthetic", code: 1, userInfo: [NSLocalizedDescriptionKey: "private details"]), "The workout couldn't be saved. Nothing was saved. Keep this screen open and try again; contact support if this continues.", "運動記録を保存できませんでした。保存していません。この画面を開いたまま再度お試しください。続く場合はサポートにお問い合わせください。")
        ]
        for (error, expectedEnglish, expectedJapanese) in cases {
            LocalizationAssertion.equal(WorkoutCreationErrorText.message(for: error, localizer: english), expectedEnglish, localizer: english)
            LocalizationAssertion.equal(WorkoutCreationErrorText.message(for: error, localizer: japanese), expectedJapanese, localizer: japanese)
        }
    }

    func testV2NewWorkoutSaveFailureUsesScreenTranslationWithoutSaving() throws {
        let fixture = try makeFixture(MeleteSchemaV2.self)
        let before = try storedWorkoutCount(fixture)
        XCTAssertThrowsError(try WorkoutCreationV2.save(day: .now, entries: [], in: fixture.context)) { error in
            guard case WorkoutCreationV2Error.invalidEntries = error else { return XCTFail("\(error)") }
            LocalizationAssertion.equal(WorkoutCreationErrorText.message(for: error, localizer: english), "Check the workout details. Nothing was saved.", localizer: english)
            LocalizationAssertion.equal(WorkoutCreationErrorText.message(for: error, localizer: japanese), "運動記録の内容を確認してください。保存していません。", localizer: japanese)
        }
        XCTAssertEqual(try storedWorkoutCount(fixture), before)
    }

    func testWorkoutEntryDraftFailureUsesAddOperationTranslationIndependently() {
        let expectedEnglish = "Could not add the selected exercise. Your existing input is unchanged. This operation did not save a workout. Keep this screen open and try again; contact support if this continues."
        let expectedJapanese = "対象の種目を追加できませんでした。入力済みの内容はそのまま残っています。この操作では運動記録を保存していません。この画面を開いたまま再度お試しください。続く場合はサポートにお問い合わせください。"
        let errors: [Error] = [
            WorkoutCreationV1Error.unsavedContext, WorkoutCreationV1Error.invalidEntries, WorkoutCreationV1Error.staleDefinition, WorkoutCreationV1Error.duplicateExerciseName,
            WorkoutCreationV2Error.unsavedContext, WorkoutCreationV2Error.invalidEntries, WorkoutCreationV2Error.missingReference, WorkoutCreationV2Error.ambiguousMetric,
            StoreWriteLockError.busy, StoreWriteLockError.unavailable,
            MetricValueRevisionLinkingError.missingEntity, MetricValueRevisionLinkingError.metricMismatch, MetricValueRevisionLinkingError.valueAlreadyLinked, MetricValueRevisionLinkingError.duplicateRevision, MetricValueRevisionLinkingError.snapshotMismatch,
            NSError(domain: "synthetic", code: 1, userInfo: [NSLocalizedDescriptionKey: "private details"])
        ]
        for error in errors {
            LocalizationAssertion.equal(WorkoutCreationErrorText.message(for: error, operation: .addEntry, localizer: english), expectedEnglish, localizer: english)
            LocalizationAssertion.equal(WorkoutCreationErrorText.message(for: error, operation: .addEntry, localizer: japanese), expectedJapanese, localizer: japanese)
        }

        let unknown = NSError(domain: "synthetic", code: 2, userInfo: [NSLocalizedDescriptionKey: "private details"])
        LocalizationAssertion.equal(WorkoutCreationErrorText.message(for: unknown, operation: .saveWorkout, localizer: english), "The workout couldn't be saved. Nothing was saved. Keep this screen open and try again; contact support if this continues.", localizer: english)
        LocalizationAssertion.equal(WorkoutCreationErrorText.message(for: unknown, operation: .saveWorkout, localizer: japanese), "運動記録を保存できませんでした。保存していません。この画面を開いたまま再度お試しください。続く場合はサポートにお問い合わせください。", localizer: japanese)
    }
}
