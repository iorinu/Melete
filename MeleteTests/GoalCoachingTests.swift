import XCTest
import SwiftData
@testable import Melete

/// 目標の声かけ（FR-11）・見通し（FR-12）のテスト。providerは合成のもので外部へは送らない。
/// ストアはすべてメモリ上だけ、当日分の保存はテスト専用のUserDefaultsを使う
@MainActor
final class GoalCoachingTests: XCTestCase {
    @MainActor private final class FakeProvider: AICompletionProvider {
        var reply: Result<[String: Any], Error>
        private(set) var received: [String] = []

        init(_ reply: Result<[String: Any], Error>) { self.reply = reply }

        func recommend(instructions: String, userContent: String) async throws -> Data {
            received.append(userContent)
            return try JSONSerialization.data(withJSONObject: try reply.get())
        }
    }

    private var context: ModelContext!
    private var goalContainer: ModelContainer!
    private var weightContainer: ModelContainer!
    private var exercise: Exercise!
    private var weightMetric: MetricDefinition!
    private var defaults: UserDefaults!
    private var suiteName = ""
    private var clock = Date()
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    override func setUp() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        weightMetric = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        exercise = Exercise(name: "合成デッドリフト", metrics: [weightMetric])
        context.insert(exercise)
        try context.save()
        let goalSchema = Schema(versionedSchema: GoalSchemaV1.self)
        goalContainer = try ModelContainer(for: goalSchema, configurations: [
            ModelConfiguration("CoachingGoalMemory-\(UUID())", schema: goalSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let weightSchema = Schema(versionedSchema: BodyWeightSchemaV1.self)
        weightContainer = try ModelContainer(for: weightSchema, configurations: [
            ModelConfiguration("CoachingWeightMemory-\(UUID())", schema: weightSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        suiteName = "MeleteGoalCoachingTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        clock = Date()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func model(_ provider: FakeProvider) -> GoalCoachingModel {
        GoalCoachingModel(provider: provider, modelName: "synthetic-model", goalContainer: goalContainer, bodyWeightContainer: weightContainer,
                          cache: GoalCoachingCache(defaults: defaults), now: { [unowned self] in clock })
    }

    @discardableResult
    private func createGoal(_ draft: GoalDraft) throws -> GoalSnapshot {
        try GoalWriting.create(draft, latestWeight: nil, in: goalContainer.mainContext, calendar: calendar, now: clock.addingTimeInterval(-60)).snapshot
    }

    private func exerciseGoal() -> GoalDraft {
        let deadline = Workout.dayString(from: calendar.date(byAdding: .day, value: 30, to: clock)!, calendar: calendar)
        return GoalDraft(kind: .exercise, deadline: deadline, exercise: .init(exerciseID: exercise.id, exerciseName: "合成デッドリフト",
                                                                              target: .init(metricID: weightMetric.id, name: "重量", unit: "kg", scaled: 150_000), condition: nil))
    }

    private func recordWorkout(_ value: String) throws {
        var entry = WorkoutEntryDraft(exercise: exercise)
        entry.sets[0].values = [weightMetric.id: value]
        _ = try WorkoutCreationV1.save(day: clock, entries: [entry], in: context, calendar: calendar)
    }

    private func reply(_ goalID: UUID, outlook: String = "onTrack") -> [String: Any] {
        ["kind": "goalCoaching", "message": "いい調子です", "goals": [["goalID": goalID.uuidString, "outlook": outlook, "comment": "あと少し"]]]
    }

    // MARK: - 送る・送らない

    func testNoGoalsMeansNoRequest() async {
        let provider = FakeProvider(.success([:]))
        let coaching = model(provider)
        await coaching.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(coaching.state, .noGoals)
        XCTAssertTrue(provider.received.isEmpty, "目標が無ければAIを呼ばない")
    }

    func testRequestCarriesProgressAndRelatedRecordsAndWeightsOnlyForWeightGoals() async throws {
        let goal = try createGoal(exerciseGoal())
        try recordWorkout("140")
        let dayString = Workout.dayString(from: clock, calendar: calendar)
        try BodyWeightWriting.save(day: clock, scaledValue: 66_600, editing: nil, overwriting: nil, in: weightContainer.mainContext, calendar: calendar, now: clock)
        let provider = FakeProvider(.success(reply(goal.id)))
        let coaching = model(provider)
        await coaching.refresh(force: true, purposes: [.strength], workoutContext: context, calendar: calendar)

        let sent = try XCTUnwrap(provider.received.first)
        XCTAssertTrue(sent.contains("\"dailyBest\":[{\"day\":\"\(dayString)\",\"value\":\"140\"}]"), "目標の項目の日ごとの最高値を送る")
        XCTAssertTrue(sent.contains("\"currentValue\":\"140kg\""), "アプリが計算した進みを送る")
        XCTAssertTrue(sent.contains("\"status\":\"inProgress\""))
        XCTAssertFalse(sent.contains("66.6"), "体重の目標が無ければ体重を送らない")

        try createGoal(GoalDraft(kind: .bodyWeight, deadline: exerciseGoal().deadline, bodyWeightTarget: 60_000, bodyWeightDirection: .decrease))
        try BodyWeightWriting.save(day: clock, scaledValue: 66_000, editing: BodyWeightSnapshot(
            id: try XCTUnwrap(try weightContainer.mainContext.fetch(FetchDescriptor<BodyWeight>()).first).id, day: dayString, scaledValue: 66_600),
            overwriting: nil, in: weightContainer.mainContext, calendar: calendar, now: clock)
        await coaching.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertTrue(provider.received[1].contains("\"weights\":[{\"day\":\"\(dayString)\",\"value\":\"66\"}]"), "体重の目標のときだけ体重を送る")
    }

    // MARK: - 当日分の使い回し

    func testSameDaySameDataIsReusedAndChangesOrForceRegenerate() async throws {
        let goal = try createGoal(exerciseGoal())
        let provider = FakeProvider(.success(reply(goal.id)))
        let coaching = model(provider)
        await coaching.refresh(force: false, purposes: [], workoutContext: context, calendar: calendar)
        guard case .result(_, _, reused: false) = coaching.state else { return XCTFail("\(coaching.state)") }
        XCTAssertEqual(provider.received.count, 1)

        // 再起動したのと同じく、新しいモデルでも当日分を使い回す
        let relaunched = model(provider)
        await relaunched.refresh(force: false, purposes: [], workoutContext: context, calendar: calendar)
        guard case .result(_, _, reused: true) = relaunched.state else { return XCTFail("\(relaunched.state)") }
        XCTAssertEqual(provider.received.count, 1, "同じ日・同じデータならAIを呼ばない")

        // 記録が変わったら、古いことを示し、作り直す
        try recordWorkout("145")
        relaunched.checkFreshness(purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertTrue(relaunched.isOutdated)
        await relaunched.refresh(force: false, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 2)
        XCTAssertFalse(relaunched.isOutdated)

        // 強制なら同じデータでも作り直す
        await relaunched.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 3)

        // 日付が変わったら使い回さない
        clock = calendar.date(byAdding: .day, value: 1, to: clock)!
        await relaunched.refresh(force: false, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 4)
    }

    func testFailureDoesNotShowOldResultOrOverwriteCache() async throws {
        let goal = try createGoal(exerciseGoal())
        let provider = FakeProvider(.success(reply(goal.id)))
        let coaching = model(provider)
        await coaching.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        provider.reply = .failure(AIWorkoutChatServiceFailure.temporarilyUnavailable)
        await coaching.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(coaching.state, .failed(AIWorkoutChatError.service(.temporarilyUnavailable).localizedDescription), "失敗したら前の結果を最新として出さない")

        // 失敗しても当日分の保存は残り、同じデータなら使い回せる
        let relaunched = model(provider)
        await relaunched.refresh(force: false, purposes: [], workoutContext: context, calendar: calendar)
        guard case .result(_, _, reused: true) = relaunched.state else { return XCTFail("\(relaunched.state)") }
    }

    func testAutoRunOnlyWhenEnabledAndOnce() async throws {
        let goal = try createGoal(exerciseGoal())
        let provider = FakeProvider(.success(reply(goal.id)))
        let coaching = model(provider)
        await coaching.autoRunIfNeeded(enabled: false, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(coaching.state, .idle, "オフなら作らない")
        XCTAssertTrue(provider.received.isEmpty)
        await coaching.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        await coaching.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 1, "起動後1回だけ")
    }

    // MARK: - 応答の読み込み

    func testParserAcceptsOnlySentGoalsAndKnownOutlooks() throws {
        let sent = UUID()
        func parse(_ object: [String: Any]) throws -> GoalCoaching {
            try AIGoalCoachingParser.parse(try JSONSerialization.data(withJSONObject: object), sentGoalIDs: [sent])
        }
        let parsed = try parse(reply(sent, outlook: "insufficientData"))
        XCTAssertEqual(parsed.goals.first?.outlook, .insufficientData)
        XCTAssertEqual(parsed.goals.first?.outlook.title, "情報不足", "情報不足は遅れと区別して表示する")
        XCTAssertNoThrow(try parse(["kind": "goalCoaching", "message": "目標についてひとこと"]))
        XCTAssertThrowsError(try parse(reply(UUID())), "送っていない目標は受け付けない")
        XCTAssertThrowsError(try parse(reply(sent, outlook: "late")))
        XCTAssertThrowsError(try parse(reply(sent).merging(["extra": 1]) { $1 }))
        XCTAssertThrowsError(try parse(["kind": "goalCoaching", "message": "x",
                                        "goals": [["goalID": sent.uuidString, "outlook": "onTrack"], ["goalID": sent.uuidString, "outlook": "behind"]]]),
                             "同じ目標の重複は受け付けない")
        XCTAssertThrowsError(try parse(["kind": "goalCoaching", "message": "  "]))
    }
}
