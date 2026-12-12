import Combine
import XCTest
import SwiftData
@testable import Melete

// Presentationと実coordinatorの接続契約を、合成provider・memory-only storeで確かめる。
@MainActor
final class AIWorkoutChatPresentationTests: XCTestCase {
    private final class SyntheticProvider: AIWorkoutChatProvider {
        enum Reply {
            case question
            case proposal
            case failure(SyntheticFailure)
        }

        var replies: [Reply]
        private(set) var requests: [AIWorkoutChatRequest] = []

        init(replies: [Reply]) { self.replies = replies }
        init(failingWith failure: SyntheticFailure) { replies = [.failure(failure)] }

        func send(_ request: AIWorkoutChatRequest) async throws -> AIWorkoutChatResponse {
            requests.append(request)
            switch replies.removeFirst() {
            case .question:
                return AIWorkoutChatResponse(json: try JSONSerialization.data(withJSONObject: ["kind": "askQuestion", "question": "何セットですか？"]))
            case .proposal:
                // 実データの名前・値・単位を参照せず、送信catalogのIDと固定の合成値だけで組み立てる。
                guard let exercise = request.catalog.exercises.first,
                      let metric = exercise.metrics.first else { throw SyntheticFailure() }
                let json: [String: Any] = [
                    "kind": "createWorkout", "day": "2026-01-15",
                    "entries": [["exerciseID": exercise.id.uuidString, "sets": [["values": [[
                        "metricID": metric.id.uuidString, "value": "7", "unit": "回",
                    ]]]]]],
                ]
                return AIWorkoutChatResponse(json: try JSONSerialization.data(withJSONObject: json))
            case let .failure(error): throw error
            }
        }
    }

    private struct SyntheticFailure: Error {}

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let exercise: Exercise
        let metric: MetricDefinition
        let presentation: AIWorkoutChatPresentation
        let provider: SyntheticProvider
        // 1つの画面の入力欄
        let draft: AIWorkoutChatDraft
    }

    private func makeFixture() throws -> Fixture {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("AIWorkoutChatPresentation-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let metric = MetricDefinition(name: "合成項目", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 0)
        let exercise = Exercise(name: "合成種目", metrics: [metric])
        context.insert(exercise)
        try context.save()

        let provider = SyntheticProvider(replies: [.question, .proposal])
        let coordinator = AIWorkoutChatCoordinator(provider: provider)
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator, context: context, calendar: Self.calendar)
        return Fixture(container: container, context: context, exercise: exercise, metric: metric, presentation: presentation, provider: provider,
                       draft: AIWorkoutChatDraft())
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        return calendar
    }

    private func count(_ container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<Workout>())
    }

    func testInitialSubmitDisplaysQuestionAsConversationAndClearsInput() async throws {
        let fixture = try makeFixture()
        fixture.draft.text = "合成の依頼"

        await fixture.presentation.submit(from: fixture.draft)

        XCTAssertEqual(fixture.presentation.pendingQuestion, "何セットですか？")
        XCTAssertEqual(fixture.draft.text, "")
        XCTAssertEqual(fixture.presentation.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(fixture.presentation.messages.map(\.text), ["合成の依頼", "何セットですか？"])
        XCTAssertNil(fixture.presentation.reviewSession)
        XCTAssertEqual(try count(fixture.container), 0)
        XCTAssertFalse(fixture.context.hasChanges)

        fixture.draft.text = "2セット"
        await fixture.presentation.submit(from: fixture.draft)
        let session = try XCTUnwrap(fixture.presentation.reviewSession)
        XCTAssertEqual(session.status, .reviewing)
        XCTAssertNil(fixture.presentation.pendingQuestion)
        XCTAssertEqual(fixture.draft.text, "")
        XCTAssertEqual(fixture.provider.requests.map(\.message), ["合成の依頼", "2セット"])
        XCTAssertEqual(try count(fixture.container), 0)

        let set = try XCTUnwrap(session.review.entries.first?.sets.first)
        try session.review.setValue("9", exerciseID: fixture.exercise.id, setID: set.id, metricID: fixture.metric.id)
        guard case .saved = fixture.presentation.approveReview() else { return XCTFail("明示承認で保存できること") }
        XCTAssertEqual(try count(fixture.container), 1)
        let workout = try XCTUnwrap(ModelContext(fixture.container).fetch(FetchDescriptor<Workout>()).first)
        XCTAssertEqual(workout.records.first?.sets.first?.values.first?.scaledValue, 9_000)
    }

    func testProviderErrorKeepsInputAndCancelingReviewSavesNothing() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("AIWorkoutChatPresentationFailure-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let provider = SyntheticProvider(failingWith: SyntheticFailure())
        let presentation = AIWorkoutChatPresentation(coordinator: AIWorkoutChatCoordinator(provider: provider), context: context, calendar: Self.calendar)
        let draft = AIWorkoutChatDraft(text: "合成の依頼")

        await presentation.submit(from: draft)

        XCTAssertEqual(draft.text, "合成の依頼")
        XCTAssertTrue(presentation.messages.isEmpty)
        XCTAssertNotNil(presentation.errorMessage)
        XCTAssertEqual(try count(container), 0)

        let fixture = try makeFixture()
        fixture.draft.text = "合成の依頼"
        await fixture.presentation.submit(from: fixture.draft)
        fixture.draft.text = "2セット"
        await fixture.presentation.submit(from: fixture.draft)
        XCTAssertNotNil(fixture.presentation.reviewSession)
        fixture.presentation.cancel()
        XCTAssertEqual(try count(fixture.container), 0)
    }

    func testExternalReviewDismissKeepsSessionEditableAndExplicitApprovalSaves() async throws {
        let fixture = try makeFixture()
        fixture.draft.text = "合成の依頼"
        await fixture.presentation.submit(from: fixture.draft)
        fixture.draft.text = "2セット"
        await fixture.presentation.submit(from: fixture.draft)

        let session = try XCTUnwrap(fixture.presentation.reviewSession)
        XCTAssertEqual(session.status, .reviewing)
        XCTAssertEqual(try count(fixture.container), 0)

        // sheetの外部dismiss後に呼ばれるrefreshを模し、承認前のsessionが維持されることを確認する。
        fixture.presentation.refreshReviewState()
        XCTAssertEqual(fixture.presentation.reviewSession?.id, session.id)
        XCTAssertEqual(session.status, .reviewing)
        XCTAssertEqual(try count(fixture.container), 0)

        let set = try XCTUnwrap(session.review.entries.first?.sets.first)
        try session.review.setValue("9", exerciseID: fixture.exercise.id, setID: set.id, metricID: fixture.metric.id)
        XCTAssertEqual(fixture.presentation.reviewSession?.id, session.id)
        guard case .saved = fixture.presentation.approveReview() else { return XCTFail("閉じた後も明示承認で保存できること") }
        XCTAssertNil(fixture.presentation.reviewSession)
        XCTAssertEqual(try count(fixture.container), 1)
        let workout = try XCTUnwrap(ModelContext(fixture.container).fetch(FetchDescriptor<Workout>()).first)
        XCTAssertEqual(workout.records.first?.sets.first?.values.first?.scaledValue, 9_000)
    }

    func testCancelAfterReviewDismissClearsSessionWithoutSaving() async throws {
        let fixture = try makeFixture()
        fixture.draft.text = "合成の依頼"
        await fixture.presentation.submit(from: fixture.draft)
        fixture.draft.text = "2セット"
        await fixture.presentation.submit(from: fixture.draft)

        let session = try XCTUnwrap(fixture.presentation.reviewSession)
        fixture.presentation.refreshReviewState()
        XCTAssertEqual(fixture.presentation.reviewSession?.id, session.id)
        XCTAssertEqual(try count(fixture.container), 0)

        fixture.presentation.cancel()
        XCTAssertNil(fixture.presentation.reviewSession)
        fixture.presentation.refreshReviewState()
        XCTAssertNil(fixture.presentation.reviewSession)
        XCTAssertEqual(try count(fixture.container), 0)
        XCTAssertFalse(fixture.context.hasChanges)
    }

    func testRefreshReviewStateClearsSessionFinishedByReviewFormActionAndAllowsNextConversation() async throws {
        let fixture = try makeFixture()
        fixture.draft.text = "合成の依頼"
        await fixture.presentation.submit(from: fixture.draft)
        fixture.draft.text = "2セット"
        await fixture.presentation.submit(from: fixture.draft)

        let approvedSession = try XCTUnwrap(fixture.presentation.reviewSession)
        guard case .saved = AIWorkoutProposalReviewFormAction.approve(approvedSession, in: fixture.context) else {
            return XCTFail("ReviewFormActionで承認できること")
        }
        fixture.presentation.refreshReviewState()
        XCTAssertNil(fixture.presentation.reviewSession)

        fixture.provider.replies = [.question]
        fixture.draft.text = "次の合成依頼"
        await fixture.presentation.submit(from: fixture.draft)
        XCTAssertEqual(fixture.presentation.pendingQuestion, "何セットですか？")

        // cancel経由で終了したsessionもrefresh後に破棄し、次の会話を開始できること。
        let secondFixture = try makeFixture()
        secondFixture.draft.text = "合成の依頼"
        await secondFixture.presentation.submit(from: secondFixture.draft)
        secondFixture.draft.text = "2セット"
        await secondFixture.presentation.submit(from: secondFixture.draft)
        let cancelledSession = try XCTUnwrap(secondFixture.presentation.reviewSession)
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.cancel(cancelledSession), .closed)
        secondFixture.presentation.refreshReviewState()
        XCTAssertNil(secondFixture.presentation.reviewSession)
        secondFixture.provider.replies = [.question]
        secondFixture.draft.text = "次の合成依頼"
        await secondFixture.presentation.submit(from: secondFixture.draft)
        XCTAssertEqual(secondFixture.presentation.pendingQuestion, "何セットですか？")
    }
}

// 通常画面の「チャットで記録」から開くデモを、factoryが作るmemory-only storeだけで確かめる。
// 実ストア・ネットワークには触れない（factoryは外からcontainerを受け取らない）。
@MainActor
final class AIWorkoutChatDemoTests: XCTestCase {
    func testScriptSeedAndFailureMessageUseSessionLanguage() async throws {
        let expected: [(AppLanguage, String, String, String, String, String)] = [
            (.english, "(Demo) How many sets did you do?\nThis is a fixed script. Your answer is not read; the next screen shows a candidate with fixed synthetic values.", "Demo Exercise (Synthetic)", "Weight", "Reps", "The demo couldn't be prepared. Nothing was saved. Your regular records are unaffected."),
            (.japanese, "（デモ）何セット行いましたか？\nこれは固定の台本です。回答の内容は読み取らず、次に決まった合成値の記録候補を表示します。", "デモ種目（合成）", "重量", "回数", "デモを準備できませんでした。何も保存していません。通常の記録には影響ありません。"),
        ]
        for (language, question, exerciseName, weightName, repsName, failure) in expected {
            let localizer = L10n.localizer(for: language)
            guard case let .ready(demo) = AIWorkoutChatDemoSession.prepare(localizer: localizer) else {
                return XCTFail("demo should be prepared")
            }
            XCTAssertEqual(demo.localizer.language, language)
            XCTAssertEqual(demo.presentation.pendingQuestion, nil)
            let seed = try XCTUnwrap(ModelContext(demo.container).fetch(FetchDescriptor<Exercise>()).first)
            // デモの種目・項目名は表示言語の文言から作る（訳が欠落しているときは比べない）
            LocalizationAssertion.equal(seed.name, exerciseName, localizer: localizer)
            LocalizationAssertion.equal(seed.metrics.sorted { $0.sortOrder < $1.sortOrder }.map(\.name), [weightName, repsName], localizer: localizer)
            let session = try await advanceToReview(demo)
            LocalizationAssertion.equal(demo.presentation.messages.first(where: { $0.role == .assistant })?.text, question, localizer: localizer)
            XCTAssertEqual(session.review.entries.first?.exerciseID, seed.id)
            let metricUnits = seed.metrics.sorted { $0.sortOrder < $1.sortOrder }.map(\.unit)
            LocalizationAssertion.equal(metricUnits, ["kg", language == .english ? "reps" : "回"], localizer: localizer)
            guard case let .failed(message) = AIWorkoutChatDemoSession.prepare(using: { throw SyntheticFailureForLocalization() }, localizer: localizer) else {
                return XCTFail("failure should be localized")
            }
            LocalizationAssertion.equal(message, failure, localizer: localizer)
        }
    }

    private struct SyntheticFailureForLocalization: Error {}

    private func count(_ session: AIWorkoutChatDemoSession) throws -> Int {
        try ModelContext(session.container).fetchCount(FetchDescriptor<Workout>())
    }

    // 1往復目（質問）→2往復目（候補）まで進めて、確認中のsessionを返す
    private func advanceToReview(_ demo: AIWorkoutChatDemoSession, first: String = "合成の依頼", answer: String = "合成の回答") async throws -> AIWorkoutProposalCoordinator.ReviewSession {
        let draft = AIWorkoutChatDraft(text: first)
        await demo.presentation.submit(from: draft)
        XCTAssertEqual(demo.presentation.pendingQuestion, AIWorkoutChatDemoSession.question(localizer: demo.localizer))
        XCTAssertNil(demo.presentation.reviewSession)
        draft.text = answer
        await demo.presentation.submit(from: draft)
        return try XCTUnwrap(demo.presentation.reviewSession)
    }

    func testFactoryCreatesSeparateMemoryOnlyV1StoreWithFixedSyntheticSeed() throws {
        let demo = try AIWorkoutChatDemoSession.make(localizer: L10n.localizer(for: .japanese))
        XCTAssertFalse(demo.container.configurations.isEmpty)
        XCTAssertTrue(demo.container.configurations.allSatisfy(\.isStoredInMemoryOnly))
        XCTAssertEqual(Set(demo.container.schema.entities.map(\.name)),
                       Set(Schema(versionedSchema: MeleteSchemaV1.self).entities.map(\.name)))
        // 表示・承認に使うcontextは、modelContainer環境と同じデモcontainerのmainContext
        XCTAssertTrue(demo.context.container === demo.container)
        XCTAssertTrue(demo.context === demo.container.mainContext)
        XCTAssertFalse(demo.context.hasChanges)

        let exercises = try ModelContext(demo.container).fetch(FetchDescriptor<Exercise>())
        XCTAssertEqual(exercises.map(\.id), [demo.exerciseID])
        XCTAssertEqual(exercises.first?.name, AIWorkoutChatDemoSession.exerciseName(localizer: demo.localizer))
        let metrics = try XCTUnwrap(exercises.first).metrics.sorted { $0.sortOrder < $1.sortOrder }
        LocalizationAssertion.equal(metrics.map(\.unit), ["kg", "回"], localizer: demo.localizer)
        XCTAssertEqual(try count(demo), 0)

        // 開くたびに別のmemory storeになり、前のデモの内容を共有しない
        let other = try AIWorkoutChatDemoSession.make()
        XCTAssertFalse(other.container === demo.container)
        XCTAssertNotEqual(other.exerciseID, demo.exerciseID)
    }

    func testScriptAsksQuestionThenProposesFixedValuesIgnoringInputAndSavesNothingBeforeApproval() async throws {
        let calendar = WorkoutCalendarLogic.calendar(timeZone: .current)
        let demo = try AIWorkoutChatDemoSession.make(calendar: calendar)
        let session = try await advanceToReview(demo, first: "合成の依頼A", answer: "99セット 123kg")
        XCTAssertEqual(try count(demo), 0)
        XCTAssertFalse(demo.context.hasChanges)

        let entry = try XCTUnwrap(session.review.entries.first)
        XCTAssertEqual(session.review.entries.count, 1)
        XCTAssertEqual(entry.exerciseID, demo.exerciseID)
        // 入力の数値は解釈せず、固定の合成値だけを候補にする
        XCTAssertEqual(entry.sets.count, AIWorkoutChatDemoSession.setCount)
        for set in entry.sets {
            XCTAssertEqual(set.values[demo.weightMetricID], AIWorkoutChatDemoSession.weightValue)
            XCTAssertEqual(set.values[demo.repsMetricID], AIWorkoutChatDemoSession.repsValue)
        }
        XCTAssertLessThanOrEqual(calendar.startOfDay(for: session.review.day), calendar.startOfDay(for: .now))

        // 別の入力でも同じ候補になる（入力内容が候補に反映されたと誤認させない）
        let other = try AIWorkoutChatDemoSession.make(calendar: calendar)
        let otherSession = try await advanceToReview(other, first: "全く別の依頼", answer: "1セット")
        XCTAssertEqual(otherSession.review.entries.first?.sets.map { $0.values[other.weightMetricID] },
                       entry.sets.map { $0.values[demo.weightMetricID] })
    }

    func testCancelledReviewSavesNothingAndConversationCanBeRestarted() async throws {
        let demo = try AIWorkoutChatDemoSession.make()
        let session = try await advanceToReview(demo)

        // シートを外から閉じた場合は確認中のまま残り、再表示できる
        demo.presentation.refreshReviewState()
        XCTAssertEqual(demo.presentation.reviewSession?.id, session.id)

        XCTAssertEqual(AIWorkoutProposalReviewFormAction.cancel(session), .closed)
        demo.presentation.refreshReviewState()
        XCTAssertNil(demo.presentation.reviewSession)
        XCTAssertEqual(try count(demo), 0)
        XCTAssertFalse(demo.context.hasChanges)

        // 取消後も同じデモで再送でき、台本は質問から始まる
        let next = try await advanceToReview(demo)
        XCTAssertNotEqual(next.id, session.id)
        XCTAssertEqual(try count(demo), 0)
    }

    func testExplicitApprovalSavesOnlyIntoDemoStore() async throws {
        let demo = try AIWorkoutChatDemoSession.make()
        let unrelated = try AIWorkoutChatDemoSession.make()
        let session = try await advanceToReview(demo)

        // 別のstoreのcontextでは承認できない（デモの候補を他のstoreへ保存しない）
        guard case .failed = AIWorkoutProposalReviewFormAction.approve(session, in: unrelated.context) else {
            return XCTFail("別storeでの承認は拒否されること")
        }
        XCTAssertEqual(try count(unrelated), 0)
        XCTAssertEqual(try count(demo), 0)

        guard case let .saved(workoutID) = AIWorkoutProposalReviewFormAction.approve(session, in: demo.context) else {
            return XCTFail("デモcontextでの明示承認で保存できること")
        }
        demo.presentation.refreshReviewState()
        XCTAssertNil(demo.presentation.reviewSession)
        XCTAssertEqual(try count(demo), 1)
        XCTAssertEqual(try count(unrelated), 0)
        XCTAssertFalse(demo.context.hasChanges)
        let workout = try XCTUnwrap(ModelContext(demo.container).fetch(FetchDescriptor<Workout>()).first)
        XCTAssertEqual(workout.id, workoutID)
        XCTAssertEqual(workout.records.first?.sets.count, AIWorkoutChatDemoSession.setCount)

        // 保存後に同じsessionを再承認しても二重に保存しない
        _ = AIWorkoutProposalReviewFormAction.approve(session, in: demo.context)
        XCTAssertEqual(try count(demo), 1)

        // 保存後も次の会話を始められる
        _ = try await advanceToReview(demo)
        XCTAssertEqual(try count(demo), 1)
    }

    func testPreparationFailsClosedWithFixedMessage() {
        struct SyntheticFailure: LocalizedError { var errorDescription: String? { "内部の詳細" } }
        guard case let .failed(message) = AIWorkoutChatDemoSession.prepare(using: { throw SyntheticFailure() }) else {
            return XCTFail("初期化失敗はfailedになること")
        }
        XCTAssertEqual(message, AIWorkoutChatDemoSession.unavailableMessage())
        XCTAssertFalse(message.contains("内部の詳細"))

        guard case .ready = AIWorkoutChatDemoSession.prepare() else { return XCTFail("通常はデモを準備できること") }
    }
}

/// メニューバーのパネル（最近の運動記録・音声クイック記録）と、会話の共有・画面ごとの入力欄のテスト。
/// providerは固定の応答を順に返す合成のもので、外部へは送らない。ストアはすべてメモリ上だけ
@MainActor
final class MenuBarQuickRecordTests: XCTestCase {
    @MainActor private final class QueueProvider: AIWorkoutChatProvider {
        enum Reply {
            case json([String: Any])
            case failure
        }

        var replies: [Reply]
        private(set) var received: [AIWorkoutChatRequest] = []

        init(_ replies: [Reply]) { self.replies = replies }

        func send(_ request: AIWorkoutChatRequest) async throws -> AIWorkoutChatResponse {
            received.append(request)
            switch replies.removeFirst() {
            case let .json(json): return AIWorkoutChatResponse(json: try JSONSerialization.data(withJSONObject: json))
            case .failure: throw SyntheticFailure()
            }
        }
    }

    private struct SyntheticFailure: Error {}

    private var container: ModelContainer!
    private var context: ModelContext!
    private var weightContainer: ModelContainer!
    private var goalContainer: ModelContainer!
    private var exercise: Exercise!
    private var metric: MetricDefinition!
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()
    private let now = Date()

    override func setUp() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration("MenuBarQuickRecord-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        context = ModelContext(container)
        metric = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: false, sortOrder: 0)
        exercise = Exercise(name: "合成種目", metrics: [metric])
        context.insert(exercise)
        try context.save()
        let weightSchema = Schema(versionedSchema: BodyWeightSchemaV1.self)
        weightContainer = try ModelContainer(for: weightSchema, configurations: [
            ModelConfiguration("MenuBarQuickRecordWeight-\(UUID())", schema: weightSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let goalSchema = Schema(versionedSchema: GoalSchemaV1.self)
        goalContainer = try ModelContainer(for: goalSchema, configurations: [
            ModelConfiguration("MenuBarQuickRecordGoal-\(UUID())", schema: goalSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
    }

    private func day(_ daysAgo: Int) -> String {
        Workout.dayString(from: calendar.date(byAdding: .day, value: -daysAgo, to: now)!, calendar: calendar)
    }

    private func coordinator(_ provider: QueueProvider) -> AIWorkoutChatCoordinator {
        let fixed = now
        return AIWorkoutChatCoordinator(provider: provider, bodyWeightContainer: weightContainer, goalContainer: goalContainer,
                                        now: { fixed })
    }

    private func workoutCount() throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<Workout>())
    }

    private func proposalReply(day: String) -> QueueProvider.Reply {
        .json(["kind": "createWorkout", "day": day,
               "entries": [["exerciseID": exercise.id.uuidString, "sets": [["values": [[
                   "metricID": metric.id.uuidString, "value": "7", "unit": "回",
               ]]]]]]])
    }

    private static let question: QueueProvider.Reply = .json(["kind": "askQuestion", "question": "何セットですか？"])
    private static let english = Localizer(language: .english, showsMissingKeys: true)
    private static let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    // 合成の運動記録を作る。setCounts は種目ごとのセット数
    @discardableResult
    private func makeWorkout(daysAgo: Int, createdAt: Date, setCounts: [Int], scaled: Int64? = 7_000) throws -> Workout {
        let records = setCounts.enumerated().map { index, count in
            ExerciseRecord(exercise: exercise, sortOrder: index, sets: (1...count).map { order in
                SetRecord(sortOrder: order, values: [MetricValue(metric: metric, scaledValue: scaled)])
            })
        }
        let date = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
        let workout = Workout(day: date, records: records, calendar: calendar)
        workout.createdAt = createdAt
        context.insert(workout)
        try context.save()
        return workout
    }

    // MARK: - 最近の運動記録

    func testRecentWorkoutsAreLatestThreeWithoutPeriodLimitOrderedByDayThenCreatedAt() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let old = try makeWorkout(daysAgo: 400, createdAt: base, setCounts: [1])
        let sameDayEarlier = try makeWorkout(daysAgo: 2, createdAt: base, setCounts: [1])
        let sameDayLater = try makeWorkout(daysAgo: 2, createdAt: base.addingTimeInterval(60), setCounts: [1])
        let newest = try makeWorkout(daysAgo: 0, createdAt: base, setCounts: [1])

        // パネルと同じ読み方（並び・件数）で読む
        let summaries = MenuBarRecentWorkouts.summaries(from: try context.fetch(MenuBarRecentWorkouts.descriptor))
        XCTAssertEqual(summaries.map(\.id), [newest.id, sameDayLater.id, sameDayEarlier.id])
        XCTAssertFalse(summaries.map(\.id).contains(old.id))

        // 古い記録しかなくても、期間で区切らずに表示する
        for workout in [sameDayEarlier, sameDayLater, newest] { context.delete(workout) }
        try context.save()
        let onlyOld = MenuBarRecentWorkouts.summaries(from: try context.fetch(MenuBarRecentWorkouts.descriptor))
        XCTAssertEqual(onlyOld.map(\.id), [old.id])
        XCTAssertEqual(onlyOld.first?.day, day(400))
    }

    func testSetsAreLimitedToThreePerWorkoutAndHiddenSetsAreCounted() throws {
        let four = MenuBarRecentWorkouts.summary(of: try makeWorkout(daysAgo: 0, createdAt: now, setCounts: [4]))
        XCTAssertEqual(four.sets.count, 3)
        XCTAssertEqual(four.hiddenSetCount, 1)
        let five = MenuBarRecentWorkouts.summary(of: try makeWorkout(daysAgo: 1, createdAt: now, setCounts: [2, 3]))
        XCTAssertEqual(five.sets.count, 3)
        XCTAssertEqual(five.hiddenSetCount, 2)
        XCTAssertEqual(five.exerciseNames, ["合成種目"], "同じ種目を2回記録しても種目名は1回だけ")
        let three = MenuBarRecentWorkouts.summary(of: try makeWorkout(daysAgo: 2, createdAt: now, setCounts: [3]))
        XCTAssertEqual(three.hiddenSetCount, 0)
        // 値の書式は履歴画面と同じ。訳は言語を指定して確かめる
        let workout = try makeWorkout(daysAgo: 2, createdAt: now, setCounts: [1])
        LocalizationAssertion.equal(MenuBarRecentWorkouts.summary(of: workout, localizer: Self.japanese).sets.first?.valuesText,
                                    "回数: 7回", localizer: Self.japanese)
        LocalizationAssertion.equal(MenuBarRecentWorkouts.summary(of: workout, localizer: Self.english).sets.first?.valuesText,
                                    "回数: 7 回", localizer: Self.english)
    }

    func testUnfilledValueArchivedExerciseAndEmpty() throws {
        exercise.isArchived = true
        try context.save()
        let unfilled = try makeWorkout(daysAgo: 0, createdAt: now, setCounts: [1], scaled: nil)
        let summary = MenuBarRecentWorkouts.summary(of: unfilled, localizer: Self.japanese)
        LocalizationAssertion.equal(summary.sets.first?.valuesText, "回数: 未入力", localizer: Self.japanese)
        LocalizationAssertion.equal(MenuBarRecentWorkouts.summary(of: unfilled, localizer: Self.english).sets.first?.valuesText,
                                    "回数: Not entered", localizer: Self.english)
        XCTAssertEqual(summary.exerciseNames, ["合成種目"], "アーカイブした種目の記録もそのまま表示する")
        XCTAssertTrue(MenuBarRecentWorkouts.summaries(from: []).isEmpty)
    }

    // パネルの文言を英語・日本語の両方で確かめる。セット数・日数の複数形と、差し込みの順番
    func testPanelTextInBothLanguages() {
        let line = MenuBarRecentWorkoutSummary.SetLine(exerciseName: "合成種目", setOrder: 2, valuesText: "回数: 7回")
        LocalizationAssertion.equal(MenuBarQuickRecordText.setLine(line, localizer: Self.english), "合成種目 set 2  回数: 7回",
                                    key: "menuBar.recent.setLine", language: .english, localizer: Self.english)
        LocalizationAssertion.equal(MenuBarQuickRecordText.setLine(line, localizer: Self.japanese), "合成種目 セット2　回数: 7回",
                                    key: "menuBar.recent.setLine", language: .japanese, localizer: Self.japanese)
        LocalizationAssertion.equal(MenuBarQuickRecordText.moreSets(1, localizer: Self.english), "1 more set",
                                    key: "menuBar.recent.moreSets", language: .english, localizer: Self.english)
        LocalizationAssertion.equal(MenuBarQuickRecordText.moreSets(2, localizer: Self.english), "2 more sets",
                                    key: "menuBar.recent.moreSets", language: .english, localizer: Self.english)
        LocalizationAssertion.equal(MenuBarQuickRecordText.moreSets(2, localizer: Self.japanese), "ほか2セット",
                                    key: "menuBar.recent.moreSets", language: .japanese, localizer: Self.japanese)
        LocalizationAssertion.equal(MenuBarQuickRecordText.includesRecentWorkouts(days: 14, localizer: Self.english),
                                    "Your next message will include workouts from the last 14 days (set in the main window)",
                                    key: "menuBar.includesRecentWorkouts", language: .english, localizer: Self.english)
        LocalizationAssertion.equal(MenuBarQuickRecordText.includesRecentWorkouts(days: 14, localizer: Self.japanese),
                                    "次の送信に直近14日の運動記録を付けます（メインウィンドウで設定）",
                                    key: "menuBar.includesRecentWorkouts", language: .japanese, localizer: Self.japanese)
        // 会話の文は翻訳せずにそのまま差し込む
        let reply = AIWorkoutChatPresentation.Message(role: .assistant, text: "何セットですか？")
        LocalizationAssertion.equal(MenuBarQuickRecordText.message(reply, isDemo: false, localizer: Self.english), "AI: 何セットですか？",
                                    key: "menuBar.message", language: .english, localizer: Self.english, alsoUsing: ["menuBar.speaker.ai"])
        LocalizationAssertion.equal(MenuBarQuickRecordText.message(reply, isDemo: true, localizer: Self.japanese), "デモ: 何セットですか？",
                                    key: "menuBar.message", language: .japanese, localizer: Self.japanese, alsoUsing: ["menuBar.speaker.demo"])
        LocalizationAssertion.equal(MenuBarQuickRecordText.exerciseNames(["ベンチ", "スクワット"], localizer: Self.english), "ベンチ, スクワット",
                                    key: "menuBar.recent.exerciseSeparator", language: .english, localizer: Self.english)
        LocalizationAssertion.equal(MenuBarQuickRecordText.exerciseNames(["ベンチ", "スクワット"], localizer: Self.japanese), "ベンチ、スクワット",
                                    key: "menuBar.recent.exerciseSeparator", language: .japanese, localizer: Self.japanese)
        LocalizationAssertion.equal(MenuBarQuickRecordText.footer(isDemo: true, localizer: Self.english),
                                    "This is a demo, so nothing is sent outside Melete.",
                                    key: "menuBar.footer.demo", language: .english, localizer: Self.english)
    }

    // MARK: - パネルの状態

    func testModeResolution() {
        func mode(container: Bool = true, store: MainView.StoreMode = .v1, isolated: Bool = false,
                  live: Bool = false, consent: Bool = false) -> MenuBarQuickRecordMode {
            MenuBarQuickRecordMode.resolve(containerAvailable: container, storeMode: store, isolatedStoreActive: isolated,
                                           hasChatConfiguration: live, needsDataSharingConsent: consent)
        }
        XCTAssertEqual(mode(container: false, live: true), .startupFailed)
        XCTAssertEqual(mode(store: .isolatedV2Experimental, isolated: true), .v2Disabled, "V2はscratchでも隔離より優先して無効")
        XCTAssertEqual(mode(isolated: true, live: true), .isolatedDemo, "隔離起動では実AIへ送らない")
        XCTAssertEqual(mode(live: true), .live)
        XCTAssertEqual(mode(consent: true), .needsConsent)
        XCTAssertEqual(mode(), .notConnected, "未接続ではデモにしない")
    }

    // MARK: - 入力欄は画面ごと、会話は共有

    func testSubmitSendsOnlyTheOperatingScreensTextAndClearsOnlyThatScreen() async throws {
        let provider = QueueProvider([Self.question])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        let panel = AIWorkoutChatDraft(text: "パネルの文章")
        let window = AIWorkoutChatDraft(text: "ウィンドウの書きかけ")

        await presentation.submit(from: panel)

        XCTAssertEqual(provider.received.map(\.message), ["パネルの文章"])
        XCTAssertEqual(panel.text, "")
        XCTAssertEqual(window.text, "ウィンドウの書きかけ", "ほかの画面の入力欄は変えない")
        XCTAssertEqual(presentation.pendingQuestion, "何セットですか？", "会話はどの画面からも同じものが見える")
    }

    func testNothingIsSentWithoutExplicitSubmit() {
        let provider = QueueProvider([Self.question])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        let panel = AIWorkoutChatDraft()
        // 文字起こしが入力欄に入っただけの状態
        panel.text = "ベンチ60キロ10回"
        XCTAssertTrue(AIWorkoutChatSubmitRule.canSubmit(presentation: presentation, text: panel.text))
        XCTAssertTrue(provider.received.isEmpty)
        XCTAssertFalse(AIWorkoutChatSubmitRule.canSubmit(presentation: presentation, text: "  \n"))
    }

    func testDeclineRestoresTextIntoOperatingScreenOnly() async throws {
        let provider = QueueProvider([.json(["kind": "requestRecentWorkouts"])])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        let panel = AIWorkoutChatDraft(text: "昨日の記録を直して")
        let window = AIWorkoutChatDraft()

        await presentation.submit(from: panel)
        XCTAssertTrue(presentation.isAwaitingRecentWorkoutsPermission)
        XCTAssertFalse(AIWorkoutChatSubmitRule.canSubmit(presentation: presentation, text: "別の依頼"), "許可待ちの間はどの画面からも送れない")

        presentation.declineRecentWorkouts(into: window)
        XCTAssertEqual(window.text, "昨日の記録を直して", "操作した画面の入力欄に戻す")
        XCTAssertEqual(panel.text, "")
    }

    // 6.4節の1〜3: メインウィンドウの「直近14日の記録を送る」は共有され、パネルからの送信にも効く
    func testSharedRecentWorkoutsToggleAppliesToPanelSubmit() async throws {
        try makeWorkout(daysAgo: 1, createdAt: now, setCounts: [1])
        let provider = QueueProvider([.failure, Self.question])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        let panel = AIWorkoutChatDraft(text: "パネルから")

        // メインウィンドウでオンにした
        presentation.includeRecentWorkouts = true

        // 失敗したらオンのまま残り、文章も残る
        await presentation.submit(from: panel)
        XCTAssertTrue(provider.received[0].catalog.recentWorkoutsIncluded)
        XCTAssertTrue(presentation.includeRecentWorkouts)
        XCTAssertEqual(panel.text, "パネルから")

        // 成功したらオフに戻る（パネルの表示も消える）
        await presentation.submit(from: panel)
        XCTAssertTrue(provider.received[1].catalog.recentWorkoutsIncluded)
        XCTAssertFalse(presentation.includeRecentWorkouts)
    }

    // MARK: - 複数の場所からの承認

    private func reviewingPresentation() async throws -> AIWorkoutChatPresentation {
        let provider = QueueProvider([proposalReply(day: day(0))])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        await presentation.submit(from: AIWorkoutChatDraft(text: "合成の依頼"))
        XCTAssertNotNil(presentation.reviewSession)
        return presentation
    }

    func testApprovingSameWorkoutReviewFromTwoPlacesSavesOnce() async throws {
        let presentation = try await reviewingPresentation()
        let session = try XCTUnwrap(presentation.reviewSession)
        XCTAssertFalse(AIWorkoutChatSubmitRule.canSubmit(presentation: presentation, text: "次"), "確認中はどこからも送れない")

        // パネルの確認画面とメインウィンドウの確認画面が同じ候補を承認する
        guard case let .saved(first) = AIWorkoutProposalReviewFormAction.approve(session, in: context) else { return XCTFail() }
        guard case let .saved(second) = AIWorkoutProposalReviewFormAction.approve(session, in: context) else { return XCTFail() }
        XCTAssertEqual(first, second)
        XCTAssertEqual(try workoutCount(), 1)
        // 共有の状態に反映され、もう一方の画面は承認できる状態で残らない
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.cancel(session).isClosed, false)
        presentation.refreshReviewState()
        XCTAssertNil(presentation.reviewSession)
        XCTAssertNil(presentation.approveReview())
        XCTAssertEqual(try workoutCount(), 1)
    }

    func testCancelInOnePlaceThenApproveElsewhereSavesNothing() async throws {
        let presentation = try await reviewingPresentation()
        let session = try XCTUnwrap(presentation.reviewSession)
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.cancel(session), .closed)
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(session, in: context), .closed)
        presentation.refreshReviewState()
        XCTAssertNil(presentation.reviewSession)
        XCTAssertEqual(try workoutCount(), 0)
    }

    func testApprovingBodyWeightCardTwiceSavesOnce() async throws {
        let provider = QueueProvider([.json(["kind": "setBodyWeight", "day": day(0), "value": "65.4", "unit": "kg"])])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        await presentation.submit(from: AIWorkoutChatDraft(text: "体重65.4"))
        XCTAssertNotNil(presentation.bodyWeightReview)

        presentation.approveBodyWeightReview()
        presentation.approveBodyWeightReview()
        XCTAssertNil(presentation.bodyWeightReview)
        XCTAssertEqual(try weightContainer.mainContext.fetchCount(FetchDescriptor<BodyWeight>()), 1)
    }

    // 体重のカードを一方でキャンセルした後に、もう一方の画面のカードで承認しても保存しない
    func testCancellingBodyWeightCardThenApprovingElsewhereSavesNothing() async throws {
        let provider = QueueProvider([.json(["kind": "setBodyWeight", "day": day(0), "value": "65.4", "unit": "kg"])])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        await presentation.submit(from: AIWorkoutChatDraft(text: "体重65.4"))
        XCTAssertNotNil(presentation.bodyWeightReview)

        presentation.cancel(restoringInto: AIWorkoutChatDraft())
        presentation.approveBodyWeightReview()
        XCTAssertNil(presentation.bodyWeightReview)
        XCTAssertNil(presentation.noticeMessage)
        XCTAssertEqual(try weightContainer.mainContext.fetchCount(FetchDescriptor<BodyWeight>()), 0)
    }

    func testApprovingGoalCardTwiceSavesOnceAndCancelElsewhereSavesNothing() async throws {
        let goal: QueueProvider.Reply = .json(["kind": "createGoal", "goal": ["type": "frequency", "daysPerWeek": 3]])
        let provider = QueueProvider([goal, goal])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        await presentation.submit(from: AIWorkoutChatDraft(text: "週3回の目標"))
        XCTAssertNotNil(presentation.goalReview)

        // パネルのカードとメインウィンドウのカードで続けて承認する
        presentation.approveGoalReview()
        presentation.approveGoalReview()
        XCTAssertNil(presentation.goalReview)
        XCTAssertEqual(try goalContainer.mainContext.fetchCount(FetchDescriptor<Goal>()), 1)

        // 一方でキャンセルした後に、もう一方で承認しても保存しない
        await presentation.submit(from: AIWorkoutChatDraft(text: "週3回の目標"))
        XCTAssertNotNil(presentation.goalReview)
        presentation.cancel(restoringInto: AIWorkoutChatDraft())
        presentation.approveGoalReview()
        XCTAssertNil(presentation.goalReview)
        XCTAssertEqual(try goalContainer.mainContext.fetchCount(FetchDescriptor<Goal>()), 1)
    }

    // 確認画面（パネル内・シート）で保存したときの知らせは会話と一緒に共有し、どの画面から送っても次の送信で消える
    func testWorkoutSavedNoticeIsSharedAndClearedByNextSubmitFromAnyScreen() async throws {
        let provider = QueueProvider([proposalReply(day: day(0)), Self.question])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        await presentation.submit(from: AIWorkoutChatDraft(text: "合成の依頼"))
        let session = try XCTUnwrap(presentation.reviewSession)

        // パネルの確認画面で承認し、パネルとメインウィンドウの両方が確定を知らせる（2回目は何も変えない）
        guard case .saved = AIWorkoutProposalReviewFormAction.approve(session, in: context) else { return XCTFail() }
        presentation.refreshReviewState()
        presentation.refreshReviewState()
        XCTAssertNil(presentation.reviewSession)
        // 知らせは起動時の表示言語で変わる
        let expectedNotice = switch L10n.language {
        case .english: "Workout saved."
        case .japanese: "運動記録を保存しました。"
        }
        LocalizationAssertion.equal(presentation.noticeMessage, expectedNotice, localizer: L10n.current)
        XCTAssertEqual(try workoutCount(), 1)

        // メインウィンドウから次の依頼を送ると、パネルにも残っていた知らせが消える
        await presentation.submit(from: AIWorkoutChatDraft(text: "次の依頼"))
        XCTAssertNil(presentation.noticeMessage)
    }

    func testCancelledWorkoutReviewShowsNoSavedNotice() async throws {
        let presentation = try await reviewingPresentation()
        let session = try XCTUnwrap(presentation.reviewSession)
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.cancel(session), .closed)
        presentation.refreshReviewState()
        XCTAssertNil(presentation.reviewSession)
        XCTAssertNil(presentation.noticeMessage)
        XCTAssertEqual(try workoutCount(), 0)
    }

    // MARK: - アプリ全体で1つの会話

    func testSharedLiveChatKeepsConversationPerModelAndDiscardsOnConsentRevocation() async throws {
        let consent = CurrentValueSubject<Bool, Never>(true)
        let hub = SharedLiveWorkoutChat(consentChanges: consent.eraseToAnyPublisher())
        let provider = QueueProvider([Self.question])
        var made = 0
        let make = { () -> SharedLiveWorkoutChat.Live in
            made += 1
            return .init(model: "model-a", presentation: AIWorkoutChatPresentation(coordinator: self.coordinator(provider),
                                                                                    context: self.context, calendar: self.calendar),
                         transport: nil)
        }
        hub.prepare(model: "model-a", make: make)
        hub.prepare(model: "model-a", make: make)
        XCTAssertEqual(made, 1, "同じモデルなら会話を作り直さない（どの画面から用意しても同じ会話）")
        let presentation = try XCTUnwrap(hub.presentation(forModel: "model-a"))
        XCTAssertNil(hub.presentation(forModel: "model-b"))

        await presentation.submit(from: AIWorkoutChatDraft(text: "合成の依頼"))
        XCTAssertNotNil(presentation.pendingQuestion)

        consent.send(false)
        XCTAssertNil(hub.live)
        XCTAssertNil(presentation.pendingQuestion, "同意を取り消したら会話を取り消して捨てる")
    }

    // モデルを変えて会話を作り直すときは、古い会話の確認中の候補を取り消す。
    // 残すと、どこかの画面に残った古い確認画面から、捨てた会話の候補を承認できてしまう
    func testChangingModelCancelsOldConversationsReview() async throws {
        let hub = SharedLiveWorkoutChat(consentChanges: Just(true).eraseToAnyPublisher())
        let provider = QueueProvider([proposalReply(day: day(0))])
        let old = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        hub.prepare(model: "model-a") { .init(model: "model-a", presentation: old, transport: nil) }
        await old.submit(from: AIWorkoutChatDraft(text: "合成の依頼"))
        let session = try XCTUnwrap(old.reviewSession)

        hub.prepare(model: "model-b") {
            .init(model: "model-b", presentation: AIWorkoutChatPresentation(coordinator: self.coordinator(QueueProvider([])),
                                                                             context: self.context, calendar: self.calendar),
                  transport: nil)
        }
        XCTAssertNil(old.reviewSession)
        XCTAssertEqual(session.review.state, .cancelled, "古い確認画面は閉じる（取り消し済みになる）")
        XCTAssertEqual(AIWorkoutProposalReviewFormAction.approve(session, in: context), .closed, "古い候補は承認しても保存しない")
        XCTAssertEqual(try workoutCount(), 0)
    }

    // MARK: - 通知の予約し直し（メインウィンドウが無いときも）

    func testLastWorkoutDayObserverReportsChangesFromApprovalsAndDeletions() async throws {
        let mainContext = container.mainContext
        var reported: [String?] = []
        var expectation = XCTestExpectation(description: "最初の保存")
        let observer = WorkoutLastDayObserver(container: container) { day in
            reported.append(day)
            expectation.fulfill()
        }
        // パネルから承認したのと同じ保存の経路（メインウィンドウは無い）
        let provider = QueueProvider([proposalReply(day: day(0))])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: mainContext, calendar: calendar)
        await presentation.submit(from: AIWorkoutChatDraft(text: "合成の依頼"))
        let session = try XCTUnwrap(presentation.reviewSession)
        guard case .saved = AIWorkoutProposalReviewFormAction.approve(session, in: mainContext) else { return XCTFail() }
        await fulfillment(of: [expectation], timeout: 2)
        XCTAssertEqual(reported, [day(0)])

        // 最後の運動日の記録を削除すると、記録が無くなったことを知らせる
        expectation = XCTestExpectation(description: "削除")
        for workout in try mainContext.fetch(FetchDescriptor<Workout>()) { mainContext.delete(workout) }
        try mainContext.save()
        await fulfillment(of: [expectation], timeout: 2)
        XCTAssertEqual(reported, [day(0), nil])

        // ほかのストアの保存には反応しない
        expectation = XCTestExpectation(description: "ほかのストア")
        expectation.isInverted = true
        weightContainer.mainContext.insert(BodyWeight(day: day(0), scaledValue: 65_000))
        try weightContainer.mainContext.save()
        await fulfillment(of: [expectation], timeout: 0.5)
        XCTAssertEqual(reported, [day(0), nil])
        withExtendedLifetime(observer) {}
    }

    // MARK: - パネルからメインウィンドウを開く

    // MARK: - パネルからメインウィンドウを開く

    func testNavigatorRequestIsConsumedOnceByTargetWindow() {
        let navigator = MainWindowNavigator()
        _ = navigator.makeRequest(.workoutDay("2026-12-01"), targetWindowNumber: 7)
        XCTAssertNil(navigator.consume(windowNumber: 3), "宛先でないウィンドウは受け取らない")
        XCTAssertEqual(navigator.consume(windowNumber: 7), .workoutDay("2026-12-01"))
        XCTAssertNil(navigator.consume(windowNumber: 7), "1回だけ受け取る")

        _ = navigator.makeRequest(.chat, targetWindowNumber: nil)
        XCTAssertEqual(navigator.consume(windowNumber: nil), .chat, "宛先が無ければ次に現れたウィンドウが受け取る")
    }

    // MARK: - パネルの持ち物

    func testPanelModelKeepsDraftAndDemoAcrossReopen() {
        let model = MenuBarQuickRecordModel()
        model.draft.text = "書きかけ"
        model.prepareDemoIfNeeded()
        guard case let .ready(first)? = model.demo else { return XCTFail("デモを用意できること") }
        model.prepareDemoIfNeeded()
        guard case let .ready(second)? = model.demo else { return XCTFail() }
        XCTAssertTrue(first === second, "開き直しても同じデモを使う")
        XCTAssertEqual(model.draft.text, "書きかけ")

        // メインウィンドウのデモとは別の会話・別のデモ用メモリ
        guard case let .ready(windowDemo) = AIWorkoutChatDemoSession.prepare() else { return XCTFail() }
        XCTAssertFalse(windowDemo === first)
        XCTAssertFalse(windowDemo.container === first.container)
    }
}

private extension AIWorkoutProposalReviewFormAction.Outcome {
    var isClosed: Bool { self == .closed }
}
