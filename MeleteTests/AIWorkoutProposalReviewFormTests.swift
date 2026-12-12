import XCTest
import SwiftData
@testable import Melete

// AIの記録候補の確認画面で使う「組(ReviewSession)」とボタン操作の結果を、合成in-memoryデータで確かめる。
// 実データ・通常ストア・ネットワークは一切使わない。画面の見た目そのものは検証しない
@MainActor
final class AIWorkoutProposalReviewFormTests: XCTestCase {
    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let exercise: Exercise
        let weight: MetricDefinition
        let reps: MetricDefinition
        let assist: MetricDefinition
        let coordinator: AIWorkoutProposalCoordinator
        let session: AIWorkoutProposalCoordinator.ReviewSession
    }

    private struct PersistFailure: Error {}

    private struct MarkedPersistFailure: LocalizedError {
        var errorDescription: String? { "SYNTHETIC_SECRET_MARKER_7F3A91" }
    }

    // 日付の解釈を実行環境のタイムゾーンに依存させない
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        return calendar
    }

    private static func makeContainer() throws -> ModelContainer {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("AIWorkoutProposalReviewFormMemory-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func makeFixture() throws -> Fixture {
        let container = try Self.makeContainer()
        let context = ModelContext(container)
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let reps = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)
        let assist = MetricDefinition(name: "補助", unit: "段階", allowsDecimal: false, isRequired: false, sortOrder: 2)
        let exercise = Exercise(name: "合成種目A", metrics: [weight, reps, assist])
        context.insert(exercise)
        try context.save()

        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: context)
        let set: [String: Any] = ["values": [
            ["metricID": weight.id.uuidString, "value": "60", "unit": "kg"],
            ["metricID": reps.id.uuidString, "value": "10", "unit": "回"],
        ]]
        let data = try JSONSerialization.data(withJSONObject: [
            "kind": "createWorkout",
            "day": "2026-01-15",
            "entries": [["exerciseID": exercise.id.uuidString, "sets": [set, set]]],
        ])
        let session = try coordinator.reviewSession(for: request.id, proposal: AIWorkoutProposal.decode(from: data), in: context, calendar: calendar)
        return Fixture(container: container, context: context, exercise: exercise, weight: weight, reps: reps, assist: assist, coordinator: coordinator, session: session)
    }

    private func workoutCount(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<Workout>())
    }

    private func firstSetID(_ fixture: Fixture) throws -> UUID {
        try XCTUnwrap(fixture.session.review.entries.first?.sets.first?.id)
    }

    private func setValue(_ fixture: Fixture, _ text: String, metric: MetricDefinition) throws {
        try fixture.session.review.setValue(text, exerciseID: fixture.exercise.id, setID: firstSetID(fixture), metricID: metric.id)
    }

    private func firstSetValue(_ fixture: Fixture, metric: MetricDefinition) throws -> String? {
        try XCTUnwrap(fixture.session.review.entries.first?.sets.first).values[metric.id]
    }

    // MARK: - 組の作成

    func testSessionWrapsTheSameReviewAsCoordinatorForTheSameResponse() throws {
        let fixture = try makeFixture()
        XCTAssertEqual(fixture.session.id, fixture.session.review.id)
        XCTAssertEqual(fixture.session.status, .reviewing)
        XCTAssertEqual(fixture.session.review.dayString, "2026-01-15")
        // 確認画面に出すのは、種目の有効な項目定義（名前・単位・必須）と候補の値
        let entry = try XCTUnwrap(fixture.session.review.entries.first)
        XCTAssertEqual(entry.exerciseName, "合成種目A")
        XCTAssertEqual(entry.metricSnapshots.map(\.name), ["重量", "回数", "補助"])
        XCTAssertEqual(entry.metricSnapshots.map(\.isRequired), [true, true, false])
        XCTAssertEqual(entry.sets.count, 2)
        XCTAssertNil(try firstSetValue(fixture, metric: fixture.assist))
        XCTAssertEqual(try workoutCount(fixture.container), 0)
    }

    // MARK: - 承認

    func testApproveSavesEditedValuesOnceAndRepeatedTapsDoNotSaveAgain() throws {
        let fixture = try makeFixture()
        try setValue(fixture, "62.5", metric: fixture.weight)
        try setValue(fixture, "2", metric: fixture.assist)

        let outcome = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context)
        guard case let .saved(workoutID) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(fixture.session.status, .saved(workoutID: workoutID))

        // 閉じる途中の再タップ・連打を想定。保存済みの結果を返すだけで、2件目は作らない
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context), .saved(workoutID: workoutID))
        XCTAssertEqual(try workoutCount(fixture.container), 1)

        let workout = try XCTUnwrap(ModelContext(fixture.container).fetch(FetchDescriptor<Workout>()).first)
        XCTAssertEqual(workout.id, workoutID)
        XCTAssertEqual(workout.day, "2026-01-15")
        let sets = try XCTUnwrap(workout.records.first).sets.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(sets.count, 2)
        let first = Dictionary(uniqueKeysWithValues: sets[0].values.map { ($0.metricID, $0.scaledValue) })
        XCTAssertEqual(first[fixture.weight.id], 62_500)
        XCTAssertEqual(first[fixture.reps.id], 10_000)
        XCTAssertEqual(first[fixture.assist.id], 2_000)
        // 修正していないセットはAIの候補のまま。省略された任意項目はnil（0ではない）
        let second = Dictionary(uniqueKeysWithValues: sets[1].values.map { ($0.metricID, $0.scaledValue) })
        XCTAssertEqual(second[fixture.weight.id], 60_000)
        XCTAssertEqual(second[fixture.assist.id], .some(nil))
    }

    func testInvalidEditIsExplainedAndNothingIsSaved() throws {
        let fixture = try makeFixture()
        try setValue(fixture, "10.5", metric: fixture.reps)

        let message = try XCTUnwrap(fixture.session.review.validationMessage())
        // 利用者が付けた項目名を、どの値か分かるように含める（既定の表示言語の文言）
        LocalizationAssertion.contains(message, "回数", localizer: L10n.current)
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context), .failed(message))
        XCTAssertEqual(fixture.session.review.state, .pending)
        XCTAssertEqual(try firstSetValue(fixture, metric: fixture.reps), "10.5")
        XCTAssertEqual(try workoutCount(fixture.container), 0)

        // 必須項目を空にした場合も同じく保存しない
        try setValue(fixture, "", metric: fixture.reps)
        guard case .failed = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context) else { return XCTFail() }
        XCTAssertEqual(try workoutCount(fixture.container), 0)
    }

    func testSaveFailureKeepsEditsAndAllowsRetry() throws {
        let fixture = try makeFixture()
        try setValue(fixture, "70", metric: fixture.weight)

        let outcome = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context) { _ in throw PersistFailure() }
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(fixture.session.review.state, .pending)
        XCTAssertEqual(fixture.session.status, .reviewing)
        XCTAssertEqual(try firstSetValue(fixture, metric: fixture.weight), "70")
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture.container), 0)

        guard case .saved = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context) else { return XCTFail() }
        XCTAssertEqual(try workoutCount(fixture.container), 1)
    }

    func testUnknownPersistErrorDoesNotExposeLocalizedDescription() throws {
        let fixture = try makeFixture()

        // 文言の照合は日本語で行う（単体テストの起動では表示言語が英語になるため、言語を明示する）
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let outcome = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context, localizer: japanese) { _ in
            throw MarkedPersistFailure()
        }

        guard case let .failed(message) = outcome else { return XCTFail("保存失敗として扱うこと") }
        XCTAssertFalse(message.contains("SYNTHETIC_SECRET_MARKER_7F3A91"), message)
        LocalizationAssertion.equal(message, "保存処理中にエラーが発生しました。記録を確認してください。", localizer: japanese)
        XCTAssertEqual(fixture.session.review.state, .pending)
        XCTAssertEqual(try workoutCount(fixture.container), 0)
    }

    func testDefinitionChangedElsewhereIsRejectedAndEditsAreKept() throws {
        let fixture = try makeFixture()
        try setValue(fixture, "65", metric: fixture.weight)
        // 確認中に別のcontextで項目定義が変わった場合
        let other = ModelContext(fixture.container)
        let exerciseID = fixture.exercise.id
        let stored = try XCTUnwrap(other.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == exerciseID })).first)
        let storedWeight = try XCTUnwrap(stored.metrics.first { $0.name == "重量" })
        storedWeight.unit = "lb"
        try other.save()

        guard case .failed = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context) else { return XCTFail() }
        XCTAssertEqual(fixture.session.review.state, .pending)
        XCTAssertEqual(try firstSetValue(fixture, metric: fixture.weight), "65")
        XCTAssertEqual(try workoutCount(fixture.container), 0)
    }

    func testApproveWithContextFromAnotherStoreIsRejectedWithoutChangingEitherStore() throws {
        let fixture = try makeFixture()
        let otherContainer = try Self.makeContainer()

        guard case .failed = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: ModelContext(otherContainer)) else { return XCTFail() }
        XCTAssertEqual(fixture.session.review.state, .pending)
        XCTAssertEqual(try workoutCount(fixture.container), 0)
        XCTAssertEqual(try workoutCount(otherContainer), 0)
    }

    // MARK: - キャンセル

    func testCancelClosesWithoutSavingAndLaterApproveDoesNotSave() throws {
        let fixture = try makeFixture()

        XCTAssertEqual(AIWorkoutProposalReviewFormAction.cancel(fixture.session), .closed)
        XCTAssertEqual(fixture.session.status, .cancelled)
        XCTAssertEqual(fixture.session.review.state, .cancelled)
        // 二度目のキャンセルも閉じるだけ
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.cancel(fixture.session), .closed)
        // キャンセル後の承認タップは保存を試みない
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context), .closed)
        XCTAssertThrowsError(try fixture.session.review.setValue("1", exerciseID: fixture.exercise.id, setID: firstSetID(fixture), metricID: fixture.weight.id))
        XCTAssertEqual(try workoutCount(fixture.container), 0)
    }

    func testCancelAfterSaveIsRejectedAndDoesNotReportCancellation() throws {
        let fixture = try makeFixture()
        guard case let .saved(workoutID) = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context) else { return XCTFail() }

        guard case .failed = AIWorkoutProposalReviewFormAction.cancel(fixture.session) else { return XCTFail() }
        XCTAssertEqual(fixture.session.status, .saved(workoutID: workoutID))
        XCTAssertEqual(try workoutCount(fixture.container), 1)
    }

    // MARK: - 画面に出るエラー文の日英（実際の検証・承認の経路）

    // 修正後の値の検証メッセージは、指定した言語で出て、承認ボタンの結果と同じ文になる。何も保存しない
    func testValidationMessagesFromRealReviewInEnglishAndJapanese() throws {
        let fixture = try makeFixture()
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        // 種目名・項目名は利用者の値なので、どちらの言語でも翻訳せずそのまま入る
        let cases: [(String, String, String)] = [
            ("10.5", "合成種目A, set 1: enter a valid number of 0 or more for “回数”.", "合成種目A・セット1の「回数」は0以上の有効な数値を入力してください。"),
            ("", "合成種目A, set 1: “回数” is required.", "合成種目A・セット1の「回数」は必須です。"),
        ]
        for (input, en, ja) in cases {
            try setValue(fixture, input, metric: fixture.reps)
            LocalizationAssertion.equal(fixture.session.review.validationMessage(localizer: english), en, localizer: english)
            LocalizationAssertion.equal(fixture.session.review.validationMessage(localizer: japanese), ja, localizer: japanese)
            // 承認は必ず失敗する（保存しない）。文言は訳があるときだけ比べる
            for (localizer, expected) in [(english, en), (japanese, ja)] {
                let outcome = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context, localizer: localizer)
                guard case let .failed(message) = outcome else {
                    XCTFail("approval must fail: \(outcome)")
                    continue
                }
                LocalizationAssertion.equal(message, expected, localizer: localizer)
            }
            XCTAssertEqual(fixture.session.review.state, .pending)
            XCTAssertEqual(try firstSetValue(fixture, metric: fixture.reps), input)
            XCTAssertEqual(try workoutCount(fixture.container), 0)
        }
        // 直せば検証メッセージは無くなる
        try setValue(fixture, "8", metric: fixture.reps)
        XCTAssertNil(fixture.session.review.validationMessage(localizer: english))
        XCTAssertNil(fixture.session.review.validationMessage(localizer: japanese))
    }

    // 保存処理中の承認・キャンセルのタップは、確認のエラー（保存処理中・確認中ではない）を指定した言語で示し、二重に保存しない
    func testTapsDuringSaveShowLocalizedReviewErrors() throws {
        let fixture = try makeFixture()
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        var outcomes: [AIWorkoutProposalReviewFormAction.Outcome] = []

        let outcome = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context) { context in
            XCTAssertEqual(fixture.session.review.state, .saving)
            outcomes.append(AIWorkoutProposalReviewFormAction.approve(fixture.session, in: context, localizer: english))
            outcomes.append(AIWorkoutProposalReviewFormAction.approve(fixture.session, in: context, localizer: japanese))
            outcomes.append(AIWorkoutProposalReviewFormAction.cancel(fixture.session, localizer: english))
            outcomes.append(AIWorkoutProposalReviewFormAction.cancel(fixture.session, localizer: japanese))
            try context.save()
        }

        guard case .saved = outcome else { return XCTFail("\(outcome)") }
        // 保存中の操作はすべて失敗する（状態を変えない）。文言は訳があるときだけ比べる
        let expectedMessages: [(String, Localizer)] = [
            ("Saving is in progress.", english),
            ("保存処理中です。", japanese),
            ("This proposal can't be changed because it is no longer under review.", english),
            ("この候補は確認中ではないため変更できません。", japanese),
        ]
        XCTAssertEqual(outcomes.count, expectedMessages.count)
        for (outcome, (expected, localizer)) in zip(outcomes, expectedMessages) {
            guard case let .failed(message) = outcome else {
                XCTFail("must fail while saving: \(outcome)")
                continue
            }
            LocalizationAssertion.equal(message, expected, localizer: localizer)
        }
        XCTAssertEqual(try workoutCount(fixture.container), 1)
    }

    // 想定外のエラーは、英語でもエラー本文（外部の応答などを含みうる）を出さず、決まった文だけを出す
    func testUnknownPersistErrorIsHiddenInEnglishToo() throws {
        let fixture = try makeFixture()
        let english = Localizer(language: .english, showsMissingKeys: true)

        let outcome = AIWorkoutProposalReviewFormAction.approve(fixture.session, in: fixture.context, localizer: english) { _ in
            throw MarkedPersistFailure()
        }

        guard case let .failed(message) = outcome else { return XCTFail("保存失敗として扱うこと: \(outcome)") }
        LocalizationAssertion.equal(message, "An error occurred while saving. Check your records.", localizer: english)
        XCTAssertEqual(fixture.session.review.state, .pending)
        XCTAssertEqual(try workoutCount(fixture.container), 0)
    }

    // 確認中でない候補の値の修正は拒否され、そのエラーの文は日英で出る（画面ではこの文を actionError に出す）
    func testEditingAfterCancelGivesLocalizedNotEditable() throws {
        let fixture = try makeFixture()
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.cancel(fixture.session), .closed)

        var editError: Error?
        XCTAssertThrowsError(try setValue(fixture, "70", metric: fixture.weight)) { editError = $0 }
        let error = try XCTUnwrap(editError as? AIWorkoutProposalReviewError)
        XCTAssertEqual(error, .notEditable)
        LocalizationAssertion.equal(error.errorDescription(localizer: Localizer(language: .english, showsMissingKeys: true)), "This proposal can't be changed because it is no longer under review.", localizer: Localizer(language: .english, showsMissingKeys: true))
        LocalizationAssertion.equal(error.errorDescription(localizer: Localizer(language: .japanese, showsMissingKeys: true)), "この候補は確認中ではないため変更できません。", localizer: Localizer(language: .japanese, showsMissingKeys: true))
        XCTAssertEqual(try firstSetValue(fixture, metric: fixture.weight), "60")
        XCTAssertEqual(try workoutCount(fixture.container), 0)
    }
}

/// AIの提案の確認画面（運動記録）と、チャットの体重・目標の確認カードの文言を、実カタログから日英で確かめる。
/// 削除の範囲・元に戻せない警告・承認の明示が両言語に残ること、数の単複、利用者の値（種目名・項目名・単位・入力値）が
/// 翻訳されずにそのまま差し込まれることを確かめる。値はすべて合成値で、保存・通信は行わない
@MainActor
final class AIReviewLocalizationTests: XCTestCase {
    private let english = Localizer(language: .english, showsMissingKeys: true)
    private let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    // MARK: - 見出し・説明・ボタン

    func testWorkoutReviewTitlesDescriptionsAndButtonsInEnglishAndJapanese() {
        typealias Text = AIWorkoutProposalReviewText
        XCTAssertEqual(Text.Kind(nil), .create)

        let expected: [(Text.Kind, String, String, String, String)] = [
            (.create, "Review the AI's Suggested Record", "AIの記録候補を確認",
             "Review the details and correct the values if needed. The record is saved only when you press “Approve and Save”. The date, exercises, number of sets, and the definition of a new exercise can't be changed on this screen.",
             "内容を確認し、必要なら数値を直してください。「承認して保存」を押したときだけ記録します。日付・種目・セット数と、新しく作る種目の定義はこの画面では変更できません。"),
            (.edit, "Review the AI's Suggested Change", "AIの変更の提案を確認",
             "Compare the values before and after the change. The change is made only when you press “Approve and Save”. You can't correct the details on this screen. If something is wrong, cancel and ask again.",
             "変更前と変更後を確認してください。「承認して保存」を押したときだけ変更します。この画面では内容を直せません。違っていればキャンセルして、もう一度依頼してください。"),
            (.delete, "Review the AI's Suggested Deletion", "AIの削除の提案を確認",
             "Review what will be deleted and its effect. It is deleted only when you press “Approve and Delete”. Deleted data can't be restored.",
             "削除する内容と影響を確認してください。「承認して削除」を押したときだけ削除します。削除した内容は元に戻せません。")
        ]
        for (kind, titleEN, titleJA, descriptionEN, descriptionJA) in expected {
            LocalizationAssertion.equal(Text.title(kind, localizer: english), titleEN, localizer: english)
            LocalizationAssertion.equal(Text.title(kind, localizer: japanese), titleJA, localizer: japanese)
            LocalizationAssertion.equal(Text.description(kind, localizer: english), descriptionEN, localizer: english)
            LocalizationAssertion.equal(Text.description(kind, localizer: japanese), descriptionJA, localizer: japanese)

            // 説明文が案内するボタン名と、実際の承認ボタンの文言が両言語で一致する（承認前の明示確認が食い違わない）
            let isDeletion = kind == .delete
            for localizer in [english, japanese] {
                let button = Text.approveButton(isDeletion: isDeletion, localizer: localizer)
                let other = Text.approveButton(isDeletion: !isDeletion, localizer: localizer)
                let description = Text.description(kind, localizer: localizer)
                // ボタン名・説明文のどちらかの訳が欠落しているときだけ警告にする
                if LocalizationAssertion.isComparable(description + "\n" + button, localizer: localizer) {
                    XCTAssertTrue(description.contains(button), "\(kind) \(localizer.language)")
                }
                XCTAssertFalse(description.contains(other), "\(kind) \(localizer.language)")
            }
        }

        LocalizationAssertion.equal(Text.approveButton(isDeletion: false, localizer: english), "Approve and Save", localizer: english)
        LocalizationAssertion.equal(Text.approveButton(isDeletion: false, localizer: japanese), "承認して保存", localizer: japanese)
        LocalizationAssertion.equal(Text.approveButton(isDeletion: true, localizer: english), "Approve and Delete", localizer: english)
        LocalizationAssertion.equal(Text.approveButton(isDeletion: true, localizer: japanese), "承認して削除", localizer: japanese)
        LocalizationAssertion.equal(Text.cancelButton(localizer: english), "Cancel", localizer: english)
        LocalizationAssertion.equal(Text.cancelButton(localizer: japanese), "キャンセル", localizer: japanese)
        LocalizationAssertion.equal(Text.dayLabel(localizer: english), "Workout Date", localizer: english)
        LocalizationAssertion.equal(Text.dayLabel(localizer: japanese), "運動日", localizer: japanese)
    }

    // MARK: - 削除の範囲

    func testDeletionConsequencesMatchScopeInEnglishAndJapanese() {
        typealias Text = AIWorkoutProposalReviewText
        let expected: [(Text.DeletionScope, String, String)] = [
            (.set(isLastSet: true, isOnlyRecord: true),
             "This is the last set, so the exercise record and the entire workout record will also be deleted.",
             "最後のセットのため、種目記録と運動記録全体も削除されます。"),
            (.set(isLastSet: true, isOnlyRecord: false),
             "This is the last set, so this exercise record will also be deleted. The workout record and other exercise records will remain.",
             "最後のセットのため、この種目記録も削除されます。運動記録と他の種目記録は残ります。"),
            // 最後のセットでなければ、種目記録が1つだけでも運動記録は消えない
            (.set(isLastSet: false, isOnlyRecord: true), "The other sets will remain.", "他のセットは残ります。"),
            (.set(isLastSet: false, isOnlyRecord: false), "The other sets will remain.", "他のセットは残ります。"),
            (.record(isOnlyRecord: true),
             "This is the last exercise record, so the entire workout record will also be deleted.",
             "最後の種目記録のため、運動記録全体も削除されます。"),
            (.record(isOnlyRecord: false),
             "The workout record and other exercise records will remain.",
             "運動記録と他の種目記録は残ります。"),
            (.workout, "All exercises and sets in this workout record will be deleted.", "この運動記録の全種目・セットを削除します。")
        ]
        for (scope, en, ja) in expected {
            LocalizationAssertion.equal(Text.deletionConsequence(scope, localizer: english), en, localizer: english, "\(scope)")
            LocalizationAssertion.equal(Text.deletionConsequence(scope, localizer: japanese), ja, localizer: japanese, "\(scope)")
        }

        // 運動記録全体が消える場合と残る場合が、両言語とも同じ文にならない
        for localizer in [english, japanese] {
            let texts = [
                Text.deletionConsequence(.set(isLastSet: true, isOnlyRecord: true), localizer: localizer),
                Text.deletionConsequence(.set(isLastSet: true, isOnlyRecord: false), localizer: localizer),
                Text.deletionConsequence(.set(isLastSet: false, isOnlyRecord: true), localizer: localizer),
                Text.deletionConsequence(.record(isOnlyRecord: true), localizer: localizer),
                Text.deletionConsequence(.record(isOnlyRecord: false), localizer: localizer),
                Text.deletionConsequence(.workout, localizer: localizer)
            ]
            XCTAssertEqual(Set(texts).count, texts.count, "\(localizer.language)")
        }

        let sections: [(Text.Section, String, String)] = [
            (.deleteSet, "Set to Delete", "削除するセット"),
            (.deleteRecord, "Exercise Record to Delete", "削除する種目記録"),
            (.deleteWorkout, "Workout Record to Delete", "削除する運動記録"),
            (.editTarget, "Workout Record to Change", "対象の運動記録"),
            (.dayChange, "Date Change", "日付の変更"),
            (.valueChanges, "Value Corrections", "値の修正"),
            (.addedSets, "Added Sets", "セットの追加")
        ]
        for (section, en, ja) in sections {
            LocalizationAssertion.equal(Text.sectionTitle(section, localizer: english), en, localizer: english)
            LocalizationAssertion.equal(Text.sectionTitle(section, localizer: japanese), ja, localizer: japanese)
        }
    }

    // MARK: - 数の単複

    func testRecordSummaryUsesPluralSetCountsInEnglishAndJapanese() {
        // 種目名は利用者の値。% を含んでも書式として解釈されず、翻訳もされない
        let name = "合成種目 100%@ Bench"
        let expected: [(Int, String, String)] = [
            (0, "\(name) (0 sets)", "\(name)（0セット）"),
            (1, "\(name) (1 set)", "\(name)（1セット）"),
            (2, "\(name) (2 sets)", "\(name)（2セット）"),
            (21, "\(name) (21 sets)", "\(name)（21セット）")
        ]
        for (count, en, ja) in expected {
            LocalizationAssertion.equal(AIWorkoutProposalReviewText.recordSummary(exerciseName: name, setCount: count, localizer: english), en, localizer: english)
            LocalizationAssertion.equal(AIWorkoutProposalReviewText.recordSummary(exerciseName: name, setCount: count, localizer: japanese), ja, localizer: japanese)
        }
    }

    // MARK: - 利用者の値はそのまま

    func testWorkoutLinesKeepUserValuesUntranslated() {
        typealias Text = AIWorkoutProposalReviewText
        let exercise = "合成種目%@A"
        let metric = "Weight %d"
        let unit = "kg%"

        LocalizationAssertion.equal(Text.dayLine("SYNTH-DAY", localizer: english), "Workout date: SYNTH-DAY", localizer: english)
        LocalizationAssertion.equal(Text.dayLine("SYNTH-DAY", localizer: japanese), "運動日: SYNTH-DAY", localizer: japanese)

        LocalizationAssertion.equal(Text.setLine(exerciseName: exercise, setOrder: 3, values: "\(metric) 62.5\(unit)", localizer: english), "合成種目%@A, set 3: Weight %d 62.5kg%", localizer: english)
        LocalizationAssertion.equal(Text.setLine(exerciseName: exercise, setOrder: 3, values: "\(metric) 62.5\(unit)", localizer: japanese), "合成種目%@A・セット3: Weight %d 62.5kg%", localizer: japanese)
        LocalizationAssertion.equal(Text.setValues(setOrder: 2, values: "SYNTH", localizer: english), "Set 2: SYNTH", localizer: english)
        LocalizationAssertion.equal(Text.setValues(setOrder: 2, values: "SYNTH", localizer: japanese), "セット 2: SYNTH", localizer: japanese)
        LocalizationAssertion.equal(Text.setHeader(3, localizer: english), "Set 3", localizer: english)
        LocalizationAssertion.equal(Text.setHeader(3, localizer: japanese), "セット 3", localizer: japanese)

        LocalizationAssertion.equal(Text.dayChange(from: "SYNTH-OLD", to: "SYNTH-NEW", localizer: english), "SYNTH-OLD → SYNTH-NEW", localizer: english)
        LocalizationAssertion.equal(Text.dayChange(from: "SYNTH-OLD", to: "SYNTH-NEW", localizer: japanese), "SYNTH-OLD → SYNTH-NEW", localizer: japanese)

        // 変更前と変更後の値が入れ替わらない
        let previous = Text.valueText("60", unit: unit, localizer: english)
        let new = Text.valueText("65.125", unit: unit, localizer: english)
        XCTAssertEqual(previous, "60kg%")
        XCTAssertEqual(new, "65.125kg%")
        LocalizationAssertion.equal(Text.valueChangeLine(exerciseName: exercise, setOrder: 1, metricName: metric, previous: previous, new: new, localizer: english), "合成種目%@A, set 1, Weight %d: 60kg% → 65.125kg%", localizer: english)
        LocalizationAssertion.equal(Text.valueChangeLine(exerciseName: exercise, setOrder: 1, metricName: metric, previous: previous, new: new, localizer: japanese), "合成種目%@A・セット1 Weight %d: 60kg% → 65.125kg%", localizer: japanese)

        LocalizationAssertion.equal(Text.valueText("", unit: unit, localizer: english), "Not entered", localizer: english)
        LocalizationAssertion.equal(Text.valueText("", unit: unit, localizer: japanese), "未入力", localizer: japanese)
        XCTAssertEqual(Text.valueText("8", unit: "回", localizer: english), "8回")
        LocalizationAssertion.equal(Text.noValues(localizer: english), "No values", localizer: english)
        LocalizationAssertion.equal(Text.noValues(localizer: japanese), "値なし", localizer: japanese)
    }

    func testNewExerciseAndValueInputTextsInEnglishAndJapanese() {
        typealias Text = AIWorkoutProposalReviewText
        LocalizationAssertion.equal(Text.newExerciseTitle(localizer: english), "New Exercise to Create", localizer: english)
        LocalizationAssertion.equal(Text.newExerciseTitle(localizer: japanese), "新しく作る種目", localizer: japanese)
        LocalizationAssertion.equal(Text.newExerciseNotice(localizer: english), "If you approve, this exercise is created together with the record. If you cancel, neither the exercise nor the record is created.", localizer: english)
        LocalizationAssertion.equal(Text.newExerciseNotice(localizer: japanese), "承認すると、この種目も記録と一緒に作成します。キャンセルすると種目も記録も作成しません。", localizer: japanese)

        LocalizationAssertion.equal(Text.newExerciseMetricLine(name: "Bench 50%", unit: "kg", allowsDecimal: true, isRequired: true, localizer: english), "• Bench 50% (kg) · Up to 3 decimal places · Required", localizer: english)
        LocalizationAssertion.equal(Text.newExerciseMetricLine(name: "Bench 50%", unit: "kg", allowsDecimal: true, isRequired: true, localizer: japanese), "・Bench 50%（kg）　小数第3位まで・必須", localizer: japanese)
        LocalizationAssertion.equal(Text.newExerciseMetricLine(name: "回数", unit: "回", allowsDecimal: false, isRequired: false, localizer: english), "• 回数 (回) · Integer · Optional", localizer: english)
        LocalizationAssertion.equal(Text.newExerciseMetricLine(name: "回数", unit: "回", allowsDecimal: false, isRequired: false, localizer: japanese), "・回数（回）　整数・任意", localizer: japanese)

        LocalizationAssertion.equal(Text.entryTitle(exerciseName: "合成%@種目", isNewExercise: true, localizer: english), "合成%@種目 (New)", localizer: english)
        LocalizationAssertion.equal(Text.entryTitle(exerciseName: "合成%@種目", isNewExercise: true, localizer: japanese), "合成%@種目（新規）", localizer: japanese)
        XCTAssertEqual(Text.entryTitle(exerciseName: "合成%@種目", isNewExercise: false, localizer: english), "合成%@種目")

        LocalizationAssertion.equal(Text.metricLabel(name: "重量", unit: "kg", localizer: english), "重量 (kg)", localizer: english)
        LocalizationAssertion.equal(Text.metricLabel(name: "重量", unit: "kg", localizer: japanese), "重量（kg）", localizer: japanese)
        LocalizationAssertion.equal(Text.valuePlaceholder(allowsDecimal: true, localizer: english), "Up to 3 decimal places", localizer: english)
        LocalizationAssertion.equal(Text.valuePlaceholder(allowsDecimal: true, localizer: japanese), "小数第3位まで", localizer: japanese)
        LocalizationAssertion.equal(Text.valuePlaceholder(allowsDecimal: false, localizer: english), "Non-negative integer", localizer: english)
        LocalizationAssertion.equal(Text.valuePlaceholder(allowsDecimal: false, localizer: japanese), "0以上の整数", localizer: japanese)

        // 入力欄の読み上げ。日本語は従来の読み上げと同じ文
        LocalizationAssertion.equal(Text.valueAccessibilityLabel(exerciseName: "合成種目A", setNumber: 2, metricName: "重量", unit: "kg", isRequired: true, localizer: english), "合成種目A, set 2, 重量 (kg), Required", localizer: english)
        LocalizationAssertion.equal(Text.valueAccessibilityLabel(exerciseName: "合成種目A", setNumber: 2, metricName: "重量", unit: "kg", isRequired: true, localizer: japanese), "合成種目A・セット2の重量（kg）必須", localizer: japanese)
        LocalizationAssertion.equal(Text.valueAccessibilityLabel(exerciseName: "合成種目A", setNumber: 1, metricName: "補助", unit: "段階", isRequired: false, localizer: japanese), "合成種目A・セット1の補助（段階）任意", localizer: japanese)
    }

    func testValueAccessibilityLabelAllowsTranslationsToReorderValues() throws {
        // テスト専用の翻訳（一時フォルダの ja.lproj）で、差し込む値の順番を入れ替えても取り違えないことを確かめる
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIReviewLocalizationTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lproj = root.appendingPathComponent("ja.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        let strings = """
        "aiReview.workout.value.accessibility" = "%5$@|%4$@|%3$@|%2$lld|%1$@";
        "form.metric.required" = "REQ";
        """
        try strings.write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        let bundle = try XCTUnwrap(Bundle(path: root.path))
        let reordered = Localizer(language: .japanese, bundle: bundle, showsMissingKeys: true)

        XCTAssertEqual(
            AIWorkoutProposalReviewText.valueAccessibilityLabel(exerciseName: "EX", setNumber: 7, metricName: "METRIC", unit: "UNIT",
                                                                isRequired: true, localizer: reordered),
            "REQ|UNIT|METRIC|7|EX"
        )
    }

    func testValueSummaryUsesCatalogOnlyForMissingValues() throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("AIReviewLocalizationMemory-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let memo = MetricDefinition(name: "Memo 100%@", unit: "回", allowsDecimal: false, isRequired: false, sortOrder: 1)
        let filled = SetRecord(sortOrder: 2, values: [MetricValue(metric: weight, scaledValue: 62_500), MetricValue(metric: memo, scaledValue: nil)])
        let empty = SetRecord(sortOrder: 3, values: [])
        context.insert(filled)
        context.insert(empty)

        // 項目名の順に並ぶ。値・単位・項目名はそのまま、未入力だけが翻訳される
        LocalizationAssertion.equal(AIWorkoutProposalReviewText.valueSummary(WorkoutSetSnapshot(filled), localizer: english), "Memo 100%@ Not entered / 重量 62.5kg", localizer: english)
        LocalizationAssertion.equal(AIWorkoutProposalReviewText.valueSummary(WorkoutSetSnapshot(filled), localizer: japanese), "Memo 100%@ 未入力 / 重量 62.5kg", localizer: japanese)
        LocalizationAssertion.equal(AIWorkoutProposalReviewText.valueSummary(WorkoutSetSnapshot(empty), localizer: english), "No values", localizer: english)
        LocalizationAssertion.equal(AIWorkoutProposalReviewText.valueSummary(WorkoutSetSnapshot(empty), localizer: japanese), "値なし", localizer: japanese)
    }

    func testActionErrorMessagesInEnglishAndJapanese() {
        typealias Text = AIWorkoutProposalReviewText
        LocalizationAssertion.equal(Text.unexpectedError(localizer: english), "An error occurred while saving. Check your records.", localizer: english)
        LocalizationAssertion.equal(Text.unexpectedError(localizer: japanese), "保存処理中にエラーが発生しました。記録を確認してください。", localizer: japanese)
        LocalizationAssertion.equal(Text.changedAfterReview(localizer: english), "The workout record was changed after you reviewed it, so nothing was saved or deleted. Cancel and ask again.", localizer: english)
        LocalizationAssertion.equal(Text.changedAfterReview(localizer: japanese), "対象の運動記録が確認後に変更されたため、保存・削除しませんでした。キャンセルして、もう一度依頼してください。", localizer: japanese)
    }

    // MARK: - 体重の確認カード

    func testBodyWeightReviewCardTextsInEnglishAndJapanese() {
        typealias Text = AIChatReviewCardText
        let titles: [(Text.Action, String, String)] = [
            (.create, "Log Body Weight", "体重を記録"),
            (.update, "Change Body Weight", "体重を修正"),
            (.delete, "Delete Body Weight", "体重を削除")
        ]
        for (action, en, ja) in titles {
            LocalizationAssertion.equal(Text.bodyWeightTitle(action, localizer: english), en, localizer: english)
            LocalizationAssertion.equal(Text.bodyWeightTitle(action, localizer: japanese), ja, localizer: japanese)
        }

        let labels: [(String, String, String)] = [
            (Text.bodyWeightDayLabel(localizer: english), "Measurement Date", Text.bodyWeightDayLabel(localizer: japanese)),
            (Text.bodyWeightValueLabel(localizer: english), "Weight", Text.bodyWeightValueLabel(localizer: japanese)),
            (Text.before(localizer: english), "Before", Text.before(localizer: japanese)),
            (Text.after(localizer: english), "After", Text.after(localizer: japanese)),
            (Text.bodyWeightDeleteValueLabel(localizer: english), "Value to Delete", Text.bodyWeightDeleteValueLabel(localizer: japanese))
        ]
        for (actual, expected, _) in labels { LocalizationAssertion.equal(actual, expected, localizer: english) }
        LocalizationAssertion.equal(labels.map { $0.2 }, ["測定日", "体重", "変更前", "変更後", "削除する値"], localizer: japanese)

        // 上書き（1日1件）と、削除は元に戻せないことの警告
        LocalizationAssertion.equal(Text.bodyWeightOverwriteNote(localizer: english), "Body weight is limited to one entry per day, so the previous value won't be kept if you approve.", localizer: english)
        LocalizationAssertion.equal(Text.bodyWeightOverwriteNote(localizer: japanese), "体重は1日1件なので、承認すると変更前の値は残りません。", localizer: japanese)
        LocalizationAssertion.equal(Text.irreversibleDeletion(localizer: english), "Deleted data can't be restored.", localizer: english)
        LocalizationAssertion.equal(Text.irreversibleDeletion(localizer: japanese), "削除した内容は元に戻せません。", localizer: japanese)

        // 値と単位（kg）は現行の書式のまま。言語で変わらない
        XCTAssertEqual(Text.bodyWeightValue(65_400), "65.4kg")
        XCTAssertEqual(Text.bodyWeightValue(1_005), "1.005kg")

        LocalizationAssertion.equal(Text.approveButton(isDeletion: false, localizer: english), "Approve and Save", localizer: english)
        LocalizationAssertion.equal(Text.approveButton(isDeletion: true, localizer: japanese), "承認して削除", localizer: japanese)
        LocalizationAssertion.equal(Text.cancelButton(localizer: english), "Cancel", localizer: english)
        LocalizationAssertion.equal(Text.cancelButton(localizer: japanese), "キャンセル", localizer: japanese)
    }

    // MARK: - 目標の確認カード

    func testGoalReviewCardTextsInEnglishAndJapanese() throws {
        typealias Text = AIChatReviewCardText
        let titles: [(Text.Action, String, String)] = [
            (.create, "Create Goal", "目標を作成"),
            (.update, "Change Goal", "目標を修正"),
            (.delete, "Delete Goal", "目標を削除")
        ]
        for (action, en, ja) in titles {
            LocalizationAssertion.equal(Text.goalTitle(action, localizer: english), en, localizer: english)
            LocalizationAssertion.equal(Text.goalTitle(action, localizer: japanese), ja, localizer: japanese)
        }

        let notes: [(Text.Action, String, String)] = [
            (.create, "Achievement is evaluated using records entered after you create the goal.", "目標を作った後に入力した記録で、達成したかを判定します。"),
            (.update, "The records used for evaluation (those entered after the goal was created) don't change.", "判定に使う記録（目標を作った後に入力したもの）は変わりません。"),
            (.delete, "Workout and body weight records will not be deleted. Deleted goals can't be restored.", "運動や体重の記録は削除されません。削除した目標は元に戻せません。")
        ]
        for (action, en, ja) in notes {
            LocalizationAssertion.equal(Text.goalNote(action, localizer: english), en, localizer: english)
            LocalizationAssertion.equal(Text.goalNote(action, localizer: japanese), ja, localizer: japanese)
        }

        // 期間は開始日が終了日より前に来る（差し込みの順番が入れ替わっていない）
        let start = "SYNTH-START-2001-02-03"
        let end = "SYNTH-END-2001-05-06"
        let periodEnglish = Text.goalPeriod(start: start, deadline: end, localizer: english)
        let periodJapanese = Text.goalPeriod(start: start, deadline: end, localizer: japanese)
        LocalizationAssertion.equal(periodEnglish, "Period: \(start)–\(end)", localizer: english)
        LocalizationAssertion.equal(periodJapanese, "期間：\(start)〜\(end)", localizer: japanese)
        // 訳が欠落している文は差し込みが行われないので確かめない（警告）
        for (text, localizer) in [(periodEnglish, english), (periodJapanese, japanese)]
        where LocalizationAssertion.isComparable(text, localizer: localizer) {
            let startRange = try XCTUnwrap(text.range(of: start))
            let endRange = try XCTUnwrap(text.range(of: end))
            XCTAssertLessThan(startRange.lowerBound, endRange.lowerBound, text)
        }

        LocalizationAssertion.equal(Text.goalDeadline(end, localizer: english), "Deadline: \(end)", localizer: english)
        LocalizationAssertion.equal(Text.goalDeadline(end, localizer: japanese), "期限：\(end)", localizer: japanese)
        LocalizationAssertion.equal(Text.goalNoDeadline(localizer: english), "No deadline", localizer: english)
        LocalizationAssertion.equal(Text.goalNoDeadline(localizer: japanese), "期限なし", localizer: japanese)
    }

    // MARK: - カタログ

    func testNewReviewKeysHaveBothTranslations() {
        let keys = [
            "aiReview.approveAndSave", "aiReview.approveAndDelete", "aiReview.before", "aiReview.after", "aiReview.deletion.irreversible",
            "aiReview.workout.title.create", "aiReview.workout.title.edit", "aiReview.workout.title.delete",
            "aiReview.workout.description.create", "aiReview.workout.description.edit", "aiReview.workout.description.delete",
            "aiReview.workout.newExercise.title", "aiReview.workout.newExercise.metric", "aiReview.workout.newExercise.notice",
            "aiReview.workout.entry.new", "aiReview.workout.metric.label", "aiReview.workout.value.accessibility",
            "aiReview.workout.section.deleteSet", "aiReview.workout.section.deleteRecord", "aiReview.workout.section.deleteWorkout",
            "aiReview.workout.section.editTarget", "aiReview.workout.section.dayChange", "aiReview.workout.section.valueChanges",
            "aiReview.workout.section.addedSets", "aiReview.workout.dayLine", "aiReview.workout.setLine", "aiReview.workout.recordSummary",
            "aiReview.workout.setCount", "aiReview.workout.dayChange", "aiReview.workout.valueChange",
            "aiReview.workout.consequence.lastSetDeletesWorkout", "aiReview.workout.consequence.lastSetDeletesRecord",
            "aiReview.workout.consequence.lastRecordDeletesWorkout", "aiReview.workout.consequence.otherRecordsRemain",
            "aiReview.workout.consequence.deleteWorkout", "aiReview.workout.error.unexpected", "aiReview.workout.error.changedAfterReview",
            "aiReview.bodyWeight.title.create", "aiReview.bodyWeight.title.update", "aiReview.bodyWeight.title.delete",
            "aiReview.bodyWeight.deleteValue", "aiReview.bodyWeight.overwriteNote",
            "aiReview.goal.title.create", "aiReview.goal.title.update", "aiReview.goal.title.delete",
            "aiReview.goal.note.update", "aiReview.goal.note.delete", "aiReview.goal.noDeadline"
        ]
        for key in keys {
            LocalizationAssertion.warnIfMissing(key: key, language: .english, localizer: english)
            LocalizationAssertion.warnIfMissing(key: key, language: .japanese, localizer: japanese)
        }
    }

    func testReusedKeysKeepTheirExistingTranslations() {
        // 使い回した既存のキーの翻訳を上書きしていないこと
        let expected: [(String, String, String)] = [
            ("common.cancel", "Cancel", "キャンセル"),
            ("form.workout.day", "Workout Date", "運動日"),
            ("form.workout.deleteSet.otherSetsRemain", "The other sets will remain.", "他のセットは残ります。"),
            ("form.workout.value.unentered", "Not entered", "未入力"),
            ("form.workout.noValues", "No values", "値なし"),
            ("form.metric.required", "Required", "必須"),
            ("form.metric.optional", "Optional", "任意"),
            ("weight.date", "Measurement Date", "測定日"),
            ("weight.field", "Weight", "体重"),
            ("goalForm.description", "Achievement is evaluated using records entered after you create the goal.", "目標を作った後に入力した記録で、達成したかを判定します。")
        ]
        for (key, en, ja) in expected {
            LocalizationAssertion.equal(english.string(key), en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(japanese.string(key), ja, key: key, language: .japanese, localizer: japanese)
        }
    }
}
