import XCTest
import SwiftData
@testable import Melete

/// AIチャットからの目標の作成・修正・削除と、目標の一覧を許可したときだけ送ることのテスト。
/// providerは固定の応答を順に返す合成のもので、外部へは送らない。ストアはすべてメモリ上だけ
@MainActor
final class AIGoalChatTests: XCTestCase {
    @MainActor private final class QueueProvider: AIWorkoutChatProvider {
        var replies: [[String: Any]]
        private(set) var received: [AIWorkoutChatRequest] = []

        init(_ replies: [[String: Any]]) { self.replies = replies }

        func send(_ request: AIWorkoutChatRequest) async throws -> AIWorkoutChatResponse {
            received.append(request)
            return AIWorkoutChatResponse(json: try JSONSerialization.data(withJSONObject: replies.removeFirst()))
        }
    }

    private var context: ModelContext!
    private var goalContainer: ModelContainer!
    private var weightContainer: ModelContainer!
    private var goalContext: ModelContext { goalContainer.mainContext }
    private var exercise: Exercise!
    private var weightMetric: MetricDefinition!
    private var repsMetric: MetricDefinition!
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()
    private let now = Date()

    override func setUp() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        weightMetric = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        repsMetric = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)
        exercise = Exercise(name: "合成ベンチ", metrics: [weightMetric, repsMetric])
        context.insert(exercise)
        try context.save()
        let goalSchema = Schema(versionedSchema: GoalSchemaV1.self)
        goalContainer = try ModelContainer(for: goalSchema, configurations: [
            ModelConfiguration("AIGoalMemory-\(UUID())", schema: goalSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let weightSchema = Schema(versionedSchema: BodyWeightSchemaV1.self)
        weightContainer = try ModelContainer(for: weightSchema, configurations: [
            ModelConfiguration("AIGoalWeightMemory-\(UUID())", schema: weightSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
    }

    private func day(_ offset: Int) -> String {
        Workout.dayString(from: calendar.date(byAdding: .day, value: offset, to: now)!, calendar: calendar)
    }

    private func coordinator(_ provider: QueueProvider, withGoals: Bool = true) -> AIWorkoutChatCoordinator {
        let fixed = now
        return AIWorkoutChatCoordinator(provider: provider, bodyWeightContainer: weightContainer,
                                        goalContainer: withGoals ? goalContainer : nil, now: { fixed })
    }

    private func benchGoal(_ value: String = "100", deadline: String? = nil, condition: [String: Any]? = nil) -> [String: Any] {
        var goal: [String: Any] = ["type": "exercise", "exerciseID": exercise.id.uuidString, "metricID": weightMetric.id.uuidString,
                                   "value": value, "unit": "kg", "deadline": deadline ?? day(30)]
        if let condition { goal["condition"] = condition }
        return goal
    }

    private func goals() throws -> [GoalSnapshot] {
        try goalContext.fetch(FetchDescriptor<Goal>(sortBy: [SortDescriptor(\.createdAt)])).map(\.snapshot)
    }

    private func goalReview(_ outcome: AIWorkoutChatCoordinator.Outcome) throws -> AIGoalReview {
        guard case let .goalReview(review) = outcome else {
            XCTFail("目標の確認カードになるべき: \(outcome)")
            throw CancellationError()
        }
        return review
    }

    // 目標を1つ作っておく（目標画面から作ったのと同じ）
    private func makeExistingGoal() throws -> GoalSnapshot {
        let draft = GoalDraft(kind: .exercise, deadline: day(30), exercise: GoalSnapshot.ExerciseTarget(
            exerciseID: exercise.id, exerciseName: "合成ベンチ",
            target: .init(metricID: weightMetric.id, name: "重量", unit: "kg", scaled: 100_000), condition: nil))
        return try GoalWriting.create(draft, latestWeight: nil, in: goalContext, calendar: calendar, now: now.addingTimeInterval(-3600)).snapshot
    }

    private func assertSendFails(_ reply: [String: Any], withGoals: Bool = true, expected: AIWorkoutChatError,
                                 file: StaticString = #filePath, line: UInt = #line) async {
        let chat = coordinator(QueueProvider([reply]), withGoals: withGoals)
        do {
            _ = try await chat.send("目標", in: context, calendar: calendar)
            XCTFail("拒否されるべき", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? AIWorkoutChatError, expected, file: file, line: line)
        }
        XCTAssertFalse(chat.isBusy, file: file, line: line)
    }

    // MARK: - 作成

    func testCreateSendsNoGoalsAndSavesOnlyAfterApproval() async throws {
        _ = try makeExistingGoal()
        let provider = QueueProvider([["kind": "createGoal", "goal": benchGoal("120", condition: ["metricID": repsMetric.id.uuidString, "value": "1", "unit": "回"])]])
        let chat = coordinator(provider)
        let review = try goalReview(try await chat.send("ベンチ120kgを1回", in: context, calendar: calendar))
        XCTAssertFalse(provider.received[0].goalsIncluded, "作成では目標の一覧を送らない")
        XCTAssertTrue(provider.received[0].goals.isEmpty)
        let payload = try XCTUnwrap(String(data: provider.received[0].payloadJSON(), encoding: .utf8))
        XCTAssertFalse(payload.contains("\"target\""), "既存の目標の内容を送らない")
        // 目標名は起動時の表示言語で変わる。種目名・項目名・単位は利用者の入力なので翻訳しない
        let expectedTitle = switch L10n.language {
        case .english: "合成ベンチ: 重量 120kg or more (回数 1回 or more)"
        case .japanese: "合成ベンチ：重量 120kg以上（回数 1回以上）"
        }
        LocalizationAssertion.equal(review.preview.map(GoalText.title), expectedTitle, localizer: L10n.current)
        XCTAssertEqual(try goals().count, 1, "承認するまで保存しない")

        try chat.approveGoal()
        let saved = try XCTUnwrap(try goals().last)
        XCTAssertEqual(saved.exercise?.target.scaled, 120_000)
        XCTAssertEqual(saved.exercise?.condition?.scaled, 1_000)
        XCTAssertFalse(chat.isBusy)
    }

    func testCreateBodyWeightUsesLatestWeightWithoutSendingIt() async throws {
        let weightDay = try XCTUnwrap(AIWorkoutProposalValidation.date(from: day(-1), calendar: calendar))
        try BodyWeightWriting.save(day: weightDay, scaledValue: 66_600, editing: nil, overwriting: nil, in: weightContainer.mainContext, calendar: calendar, now: now)
        let provider = QueueProvider([["kind": "createGoal", "goal": ["type": "bodyWeight", "value": "60", "unit": "kg", "direction": "decrease", "deadline": day(60)]]])
        let chat = coordinator(provider)
        _ = try goalReview(try await chat.send("体重60kgまで減らす", in: context, calendar: calendar))
        let payload = try XCTUnwrap(String(data: provider.received[0].payloadJSON(), encoding: .utf8))
        XCTAssertFalse(payload.contains("66.6"), "体重の記録を送らない")
        try chat.approveGoal()
        XCTAssertEqual(try goals().first?.bodyWeight, .init(targetScaled: 60_000, direction: .decrease, startScaled: 66_600))
    }

    func testCreateFrequencyAndContinuation() async throws {
        let chat = coordinator(QueueProvider([["kind": "createGoal", "goal": ["type": "frequency", "daysPerWeek": 3]],
                                              ["kind": "createGoal", "goal": ["type": "continuation", "daysPerWeek": 2, "months": 3]]]))
        _ = try goalReview(try await chat.send("週3日", in: context, calendar: calendar))
        try chat.approveGoal()
        let review = try goalReview(try await chat.send("週2日を3か月", in: context, calendar: calendar))
        XCTAssertNotNil(review.preview?.startDay, "確認カードに期間を出す")
        try chat.approveGoal()
        XCTAssertEqual(try goals().map(\.kind), [.frequency, .continuation])
        XCTAssertEqual(try goals().last?.startDay, review.preview?.startDay)
    }

    // MARK: - 目標の一覧の要求

    func testEditRequestsGoalsAndSendsThemOnlyAfterPermission() async throws {
        let existing = try makeExistingGoal()
        let provider = QueueProvider([["kind": "requestGoals"],
                                      ["kind": "editGoal", "goalID": existing.id.uuidString, "goal": benchGoal("95", deadline: day(45))]])
        let chat = coordinator(provider)
        let first = try await chat.send("ベンチの目標を95kgに下げて", in: context, calendar: calendar)
        guard case .goalsRequested = first else { return XCTFail("目標の一覧の要求になるべき: \(first)") }
        XCTAssertFalse(provider.received[0].goalsIncluded)
        XCTAssertTrue(chat.isAwaitingGoalsPermission)
        do {
            _ = try await chat.send("別の依頼", in: context, calendar: calendar)
            XCTFail("許可待ちの間は新しい依頼を受け付けない")
        } catch {
            XCTAssertEqual(error as? AIWorkoutChatError, .goalsPermissionPending)
        }

        let review = try goalReview(try await chat.resendWithGoals(in: context, calendar: calendar))
        XCTAssertEqual(provider.received[1].message, "ベンチの目標を95kgに下げて", "同じ依頼を送り直す")
        XCTAssertTrue(provider.received[1].goalsIncluded)
        XCTAssertEqual(provider.received[1].goals.map(\.id), [existing.id])
        XCTAssertEqual(provider.received[1].goals.first?.target?.value, "100")
        guard case let .update(original, _) = review.change else { return XCTFail("\(review.change)") }
        XCTAssertEqual(original, existing)
        XCTAssertEqual(try goals().first?.exercise?.target.scaled, 100_000, "承認するまで変えない")

        try chat.approveGoal()
        let updated = try XCTUnwrap(try goals().first)
        XCTAssertEqual(updated.exercise?.target.scaled, 95_000)
        XCTAssertEqual(updated.deadline, day(45))
        XCTAssertEqual(updated.createdAt, existing.createdAt, "作成日時は変えない")
    }

    func testDecliningGoalsSendsNothing() async throws {
        _ = try makeExistingGoal()
        let provider = QueueProvider([["kind": "requestGoals"], ["kind": "askQuestion", "question": "何をしますか？"]])
        let chat = coordinator(provider)
        _ = try await chat.send("目標を消して", in: context, calendar: calendar)
        chat.declineGoals()
        XCTAssertFalse(chat.isAwaitingGoalsPermission)
        XCTAssertEqual(provider.received.count, 1, "断ったら何も送らない")
        _ = try await chat.send("ベンチ60kg", in: context, calendar: calendar)
        XCTAssertFalse(provider.received[1].goalsIncluded)
    }

    func testRepeatedGoalsRequestEndsTheRequest() async throws {
        let chat = coordinator(QueueProvider([["kind": "requestGoals"], ["kind": "requestGoals"]]))
        _ = try await chat.send("目標を直して", in: context, calendar: calendar)
        do {
            _ = try await chat.resendWithGoals(in: context, calendar: calendar)
            XCTFail("目標を送ったのにまた求めたら終える")
        } catch {
            XCTAssertEqual(error as? AIWorkoutChatError, .goalsAlreadySent)
        }
        XCTAssertFalse(chat.isAwaitingGoalsPermission)
    }

    // MARK: - 修正・削除の検証

    func testEditAndDeleteNeedSentGoals() async throws {
        let existing = try makeExistingGoal()
        // 目標の一覧を送っていない依頼では、IDを知っていても修正・削除できない
        await assertSendFails(["kind": "deleteGoal", "goalID": existing.id.uuidString], expected: .goal(.unknownGoal))
        await assertSendFails(["kind": "editGoal", "goalID": existing.id.uuidString, "goal": benchGoal("90")], expected: .goal(.unknownGoal))
        XCTAssertEqual(try goals(), [existing])
    }

    func testDeleteAndKindChangeAndNoChangeAfterGoalsAreSent() async throws {
        let existing = try makeExistingGoal()
        let provider = QueueProvider([["kind": "requestGoals"], ["kind": "editGoal", "goalID": existing.id.uuidString, "goal": ["type": "frequency", "daysPerWeek": 3]],
                                      ["kind": "requestGoals"], ["kind": "editGoal", "goalID": existing.id.uuidString, "goal": benchGoal("100", deadline: existing.deadline)],
                                      ["kind": "requestGoals"], ["kind": "deleteGoal", "goalID": existing.id.uuidString]])
        let chat = coordinator(provider)
        for expected in [AIWorkoutChatError.goal(.kindChange), .goal(.noChange)] {
            _ = try await chat.send("目標を直して", in: context, calendar: calendar)
            do {
                _ = try await chat.resendWithGoals(in: context, calendar: calendar)
                XCTFail("拒否されるべき")
            } catch {
                XCTAssertEqual(error as? AIWorkoutChatError, expected)
            }
        }
        _ = try await chat.send("目標を消して", in: context, calendar: calendar)
        let review = try goalReview(try await chat.resendWithGoals(in: context, calendar: calendar))
        XCTAssertEqual(review.change, .delete(existing))
        XCTAssertEqual(try goals().count, 1, "承認するまで削除しない")
        try chat.approveGoal()
        XCTAssertTrue(try goals().isEmpty)
    }

    func testApprovalIsRejectedWhenGoalChangedAfterReview() async throws {
        let existing = try makeExistingGoal()
        let chat = coordinator(QueueProvider([["kind": "requestGoals"], ["kind": "deleteGoal", "goalID": existing.id.uuidString]]))
        _ = try await chat.send("目標を消して", in: context, calendar: calendar)
        let review = try goalReview(try await chat.resendWithGoals(in: context, calendar: calendar))
        // 確認中に目標画面で変更された
        var draft = GoalDraft(kind: .exercise, deadline: existing.deadline, exercise: existing.exercise)
        draft.exercise = GoalSnapshot.ExerciseTarget(exerciseID: exercise.id, exerciseName: "合成ベンチ",
                                                     target: .init(metricID: weightMetric.id, name: "重量", unit: "kg", scaled: 110_000), condition: nil)
        try GoalWriting.update(existing, with: draft, in: goalContext, calendar: calendar, now: now)
        XCTAssertThrowsError(try chat.approveGoal()) { error in
            XCTAssertEqual(error as? AIWorkoutChatError, .goal(.stale))
        }
        XCTAssertEqual(review.state, .cancelled)
        XCTAssertFalse(chat.isBusy)
        XCTAssertEqual(try goals().count, 1, "変わった目標を削除しない")
    }

    func testInvalidGoalsAreRejected() async throws {
        await assertSendFails(["kind": "createGoal", "goal": benchGoal().merging(["unit": "lb"]) { $1 }], expected: .goal(.unitMismatch))
        await assertSendFails(["kind": "createGoal", "goal": benchGoal().merging(["metricID": UUID().uuidString]) { $1 }], expected: .goal(.unknownMetric))
        await assertSendFails(["kind": "createGoal", "goal": benchGoal().merging(["exerciseID": UUID().uuidString]) { $1 }], expected: .goal(.unknownExercise))
        await assertSendFails(["kind": "createGoal", "goal": benchGoal("0")], expected: .goal(.invalidValue))
        await assertSendFails(["kind": "createGoal", "goal": benchGoal(deadline: day(-1))], expected: .goal(.pastDeadline))
        await assertSendFails(["kind": "createGoal", "goal": benchGoal(condition: ["metricID": repsMetric.id.uuidString, "value": "1.5", "unit": "回"])],
                              expected: .goal(.invalidValue))
        await assertSendFails(["kind": "createGoal", "goal": ["type": "frequency", "daysPerWeek": 8]], expected: .goal(.invalidCount))
        await assertSendFails(["kind": "createGoal", "goal": ["type": "bodyWeight", "value": "60", "unit": "kg", "direction": "down", "deadline": day(30)]],
                              expected: .goal(.invalidDirection))
        // 型が違う・余分なキーがある応答は読まない
        await assertSendFails(["kind": "createGoal", "goal": ["type": "frequency", "daysPerWeek": true]], expected: .proposal(.malformed))
        await assertSendFails(["kind": "createGoal", "goal": ["type": "frequency", "daysPerWeek": 2.5]], expected: .proposal(.malformed))
        await assertSendFails(["kind": "createGoal", "goal": benchGoal().merging(["value": 100]) { $1 }], expected: .proposal(.malformed))
        await assertSendFails(["kind": "createGoal", "goal": ["type": "frequency", "daysPerWeek": 3], "note": "x"], expected: .proposal(.malformed))
        await assertSendFails(["kind": "requestGoals", "reason": "必要です"], expected: .proposal(.malformed))
        // 目標のストアを開けていないときは受け付けない
        await assertSendFails(["kind": "createGoal", "goal": ["type": "frequency", "daysPerWeek": 3]], withGoals: false, expected: .goal(.unavailable))
        XCTAssertTrue(try goals().isEmpty)
    }

    // MARK: - 画面の状態

    func testPresentationGoalsPermissionAndApproval() async throws {
        let existing = try makeExistingGoal()
        let provider = QueueProvider([["kind": "requestGoals"], ["kind": "deleteGoal", "goalID": existing.id.uuidString]])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        let draft = AIWorkoutChatDraft(text: "ベンチの目標を消して")
        await presentation.submit(from: draft)
        XCTAssertTrue(presentation.isAwaitingGoalsPermission)
        XCTAssertTrue(presentation.isAwaitingPermission)
        XCTAssertEqual(draft.text, "", "許可待ちの間は入力欄を空ける")

        await presentation.sendGoals(from: draft)
        XCTAssertFalse(presentation.isAwaitingGoalsPermission)
        XCTAssertNotNil(presentation.goalReview)
        XCTAssertTrue(presentation.hasOpenReview)
        XCTAssertEqual(presentation.messages.map(\.text), ["ベンチの目標を消して"])

        presentation.approveGoalReview()
        XCTAssertNil(presentation.goalReview)
        // 知らせは起動時の表示言語で変わる
        let expectedNotice = switch L10n.language {
        case .english: "Goal deleted."
        case .japanese: "目標を削除しました。"
        }
        LocalizationAssertion.equal(presentation.noticeMessage, expectedNotice, localizer: L10n.current)
        XCTAssertTrue(try goals().isEmpty)
    }

    // 承認の失敗（stale）は、画面でも「依頼を処理できませんでした」にまとめず、具体的な理由を出す
    func testPresentationShowsStaleReasonWhenApprovalIsRejected() async throws {
        let existing = try makeExistingGoal()
        let provider = QueueProvider([["kind": "requestGoals"], ["kind": "deleteGoal", "goalID": existing.id.uuidString]])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        let chatDraft = AIWorkoutChatDraft(text: "ベンチの目標を消して")
        await presentation.submit(from: chatDraft)
        await presentation.sendGoals(from: chatDraft)
        XCTAssertNotNil(presentation.goalReview)

        // 確認中に目標画面で変更された
        var draft = GoalDraft(kind: .exercise, deadline: existing.deadline, exercise: existing.exercise)
        draft.exercise = GoalSnapshot.ExerciseTarget(exerciseID: exercise.id, exerciseName: "合成ベンチ",
                                                     target: .init(metricID: weightMetric.id, name: "重量", unit: "kg", scaled: 110_000), condition: nil)
        try GoalWriting.update(existing, with: draft, in: goalContext, calendar: calendar, now: now)

        presentation.approveGoalReview()
        XCTAssertEqual(presentation.errorMessage, AIGoalError.stale.errorDescription)
        XCTAssertNotEqual(presentation.errorMessage, AIWorkoutChatError.unexpected.errorDescription)
        XCTAssertNil(presentation.goalReview, "確認カードは終わったので閉じる")
        XCTAssertNil(presentation.noticeMessage)
        XCTAssertEqual(try goals().count, 1, "変わった目標を削除しない")
    }

    // coordinator の冒頭の確認が投げる AIGoalError.notPending も、画面では具体的な理由になる
    func testPresentationShowsNotPendingReasonWhenCoordinatorNoLongerHasReview() async throws {
        let chat = coordinator(QueueProvider([["kind": "createGoal", "goal": benchGoal()]]))
        let presentation = AIWorkoutChatPresentation(coordinator: chat, context: context, calendar: calendar)
        let draft = AIWorkoutChatDraft(text: "ベンチ100kg")
        await presentation.submit(from: draft)
        let review = try XCTUnwrap(presentation.goalReview)

        // 画面の確認カードは残ったまま、coordinator 側だけ確認を終える
        try chat.cancelCurrent()
        XCTAssertEqual(review.state, .cancelled)
        XCTAssertThrowsError(try chat.approveGoal()) { error in
            // coordinator の投げる型は従来どおり（互換性のため変えていない）
            XCTAssertEqual(error as? AIGoalError, .notPending)
        }

        presentation.approveGoalReview()
        XCTAssertEqual(presentation.errorMessage, AIGoalError.notPending.errorDescription)
        XCTAssertNotEqual(presentation.errorMessage, AIWorkoutChatError.unexpected.errorDescription)
        XCTAssertNil(presentation.goalReview, "終わった確認カードは閉じる")
        XCTAssertNil(presentation.noticeMessage)
        XCTAssertTrue(try goals().isEmpty, "何も保存しない")
    }

    func testPresentationDeclineRestoresText() async throws {
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(QueueProvider([["kind": "requestGoals"]])), context: context, calendar: calendar)
        let draft = AIWorkoutChatDraft(text: "目標を直して")
        await presentation.submit(from: draft)
        presentation.declineGoals(into: draft)
        XCTAssertFalse(presentation.isAwaitingGoalsPermission)
        XCTAssertEqual(draft.text, "目標を直して", "断ったら入力文を戻す")
    }
}
