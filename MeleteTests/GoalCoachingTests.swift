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

    private func model(_ provider: FakeProvider, language: AppLanguage = .english) -> GoalCoachingModel {
        GoalCoachingModel(provider: provider, modelName: "synthetic-model", goalContainer: goalContainer, bodyWeightContainer: weightContainer,
                          cache: GoalCoachingCache(defaults: defaults), language: language, now: { [unowned self] in clock })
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

    // MARK: - 返答の言語と当日分の言語

    func testRequestCarriesDisplayLanguageAsResponseLanguage() async throws {
        let goal = try createGoal(exerciseGoal())
        let provider = FakeProvider(.success(reply(goal.id)))
        await model(provider, language: .japanese).refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        await model(provider, language: .english).refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertTrue(provider.received[0].contains("\"responseLanguage\":\"ja\""), "表示言語で返答させる")
        XCTAssertTrue(provider.received[1].contains("\"responseLanguage\":\"en\""))
        XCTAssertTrue(AIGoalCoachingParser.instructions.contains("responseLanguage"), "返答の言語の指示を含める")
    }

    func testPreviousLanguageCacheIsShownWithoutAutoSendUntilManualRecreate() async throws {
        let goal = try createGoal(exerciseGoal())
        let provider = FakeProvider(.success(reply(goal.id)))
        // 日本語の表示で当日分を作る
        await model(provider, language: .japanese).refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 1)

        // 英語に切り替えて同じ日に再起動した: 自動では送らず、切替前の言語の結果である旨を出して表示する
        let switched = model(provider, language: .english)
        await switched.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 1, "古い言語の当日分があれば自動送信しない")
        guard case .result(_, _, reused: true) = switched.state else { return XCTFail("\(switched.state)") }
        XCTAssertEqual(switched.resultLanguageNotice, .known(.japanese))
        XCTAssertFalse(switched.isOutdated, "言語の違いだけでは内容の変化として扱わない")
        let englishLocalizer = Localizer(language: .english, showsMissingKeys: true)
        let notice = GoalCoachingCard.languageNoticeText(.known(.japanese), localizer: englishLocalizer)
        LocalizationAssertion.contains(notice, "Japanese", localizer: englishLocalizer)

        // 記録も変えて再起動しても自動送信しない。言語の違いと内容の変化の両方を示す
        try recordWorkout("145")
        let relaunched = model(provider, language: .english)
        await relaunched.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 1)
        XCTAssertEqual(relaunched.resultLanguageNotice, .known(.japanese))
        XCTAssertTrue(relaunched.isOutdated)
        relaunched.checkFreshness(purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertTrue(relaunched.isOutdated)

        // 手動の作り直しは表示言語で送り、当日分を置き換え、言語の注意を消す
        await relaunched.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 2)
        XCTAssertTrue(provider.received[1].contains("\"responseLanguage\":\"en\""))
        XCTAssertNil(relaunched.resultLanguageNotice)
        XCTAssertFalse(relaunched.isOutdated)
        let today = Workout.dayString(from: clock, calendar: calendar)
        XCTAssertEqual(GoalCoachingCache(defaults: defaults).loadToday(day: today)?.language, .known(.english))

        // 次の起動では、表示言語の当日分を使い回す
        let next = model(provider, language: .english)
        await next.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 2)
        XCTAssertNil(next.resultLanguageNotice)

        // 翌日は表示言語で自動作成する
        let japaneseAgain = model(provider, language: .japanese)
        clock = calendar.date(byAdding: .day, value: 1, to: clock)!
        await japaneseAgain.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 3, "日付が違う当日分は使わない")
        XCTAssertTrue(provider.received[2].contains("\"responseLanguage\":\"ja\""))
    }

    func testLegacyCacheWithoutLanguageIsShownAsUnknownWithoutAutoSend() async throws {
        let goal = try createGoal(exerciseGoal())
        let provider = FakeProvider(.success(reply(goal.id)))
        let probe = model(provider, language: .english)
        // アップデート前の形（言語を送らず、保存にも言語が無い）の当日分を合成する
        let prepared = try XCTUnwrap(probe.prepare(purposes: [], workoutContext: context, calendar: calendar))
        let legacyPayload = try prepared.request.with(responseLanguage: nil).payloadJSON()
        XCTAssertFalse(String(decoding: legacyPayload, as: UTF8.self).contains("responseLanguage"), "旧形式の送る内容には言語が無い")
        let legacyEntry: [String: Any] = [
            "day": prepared.request.today,
            "fingerprint": GoalCoachingCache.fingerprint(payload: legacyPayload, model: "synthetic-model"),
            "coaching": ["message": "合成の旧形式の声かけ", "goals": []],
            "createdAt": clock.addingTimeInterval(-600).timeIntervalSinceReferenceDate,
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: legacyEntry), forKey: GoalCoachingCache.key)

        let coaching = model(provider, language: .english)
        await coaching.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertTrue(provider.received.isEmpty, "旧形式の当日分があれば自動送信しない")
        guard case let .result(shown, _, reused: true) = coaching.state else { return XCTFail("\(coaching.state)") }
        XCTAssertEqual(shown.message, "合成の旧形式の声かけ")
        XCTAssertEqual(coaching.resultLanguageNotice, .unknown)
        XCTAssertFalse(coaching.isOutdated)
        for language in AppLanguage.allCases {
            let localizer = Localizer(language: language, showsMissingKeys: true)
            let text = GoalCoachingCard.languageNoticeText(.unknown, localizer: localizer)
            for named in AppLanguage.allCases {
                XCTAssertFalse(text.contains(localizer.string("language.name.\(named.rawValue)")), "旧形式では特定の言語名を出さない: \(text)")
            }
        }

        // 記録が変わっても自動送信せず、内容が変わった旨も出す
        try recordWorkout("145")
        let relaunched = model(provider, language: .english)
        await relaunched.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertTrue(provider.received.isEmpty)
        XCTAssertEqual(relaunched.resultLanguageNotice, .unknown)
        XCTAssertTrue(relaunched.isOutdated)

        // 手動で作り直すと表示言語で送り、注意が消える
        await relaunched.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(provider.received.count, 1)
        XCTAssertNil(relaunched.resultLanguageNotice)
        XCTAssertEqual(GoalCoachingCache(defaults: defaults).loadToday(day: prepared.request.today)?.language, .known(.english))
    }

    func testAutoRunAfterDeletingAllGoalsShowsOldLanguageCacheAsOutdatedWithoutSending() async throws {
        let provider = FakeProvider(.success(["kind": "goalCoaching", "message": "合成結果", "goals": []]))
        for (sourceLanguage, displayLanguage) in [(AppLanguage.japanese, AppLanguage.english), (.english, .japanese)] {
            let goal = try createGoal(exerciseGoal())
            let sendsBeforeManualGeneration = provider.received.count
            await model(provider, language: sourceLanguage).refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
            XCTAssertEqual(provider.received.count, sendsBeforeManualGeneration + 1, "手動生成ごとに1件送信する")
            try GoalWriting.delete(goal, in: goalContainer.mainContext)
            let relaunched = model(provider, language: displayLanguage)
            let sendsBeforeAutoRun = provider.received.count
            await relaunched.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
            XCTAssertEqual(provider.received.count, sendsBeforeAutoRun, "目標削除後も言語違いのキャッシュから送信しない")
            XCTAssertEqual(relaunched.resultLanguageNotice, .known(sourceLanguage))
            XCTAssertTrue(relaunched.isOutdated, "全目標削除を古い結果として示す")
            guard case .result(_, _, reused: true) = relaunched.state else { return XCTFail("\(relaunched.state)") }
        }

        // 手動更新は既存の安全条件どおり、目標なしで送信せず noGoals になる。
        let manual = model(provider, language: .english)
        await manual.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(manual.state, .noGoals)
        XCTAssertEqual(provider.received.count, 2)
    }

    func testAutoRunAfterDeletingAllGoalsShowsLegacyCacheAsUnknownAndOutdated() async throws {
        let goal = try createGoal(exerciseGoal())
        let provider = FakeProvider(.success(reply(goal.id)))
        let original = model(provider, language: .english)
        let prepared = try XCTUnwrap(original.prepare(purposes: [], workoutContext: context, calendar: calendar))
        let legacyPayload = try prepared.request.with(responseLanguage: nil).payloadJSON()
        let legacyEntry: [String: Any] = [
            "day": prepared.request.today,
            "fingerprint": GoalCoachingCache.fingerprint(payload: legacyPayload, model: "synthetic-model"),
            "coaching": ["message": "合成の旧形式", "goals": []],
            "createdAt": clock.addingTimeInterval(-600).timeIntervalSinceReferenceDate,
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: legacyEntry), forKey: GoalCoachingCache.key)
        try GoalWriting.delete(goal, in: goalContainer.mainContext)

        let relaunched = model(provider, language: .japanese)
        await relaunched.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertTrue(provider.received.isEmpty)
        XCTAssertEqual(relaunched.resultLanguageNotice, .unknown)
        XCTAssertTrue(relaunched.isOutdated)
        guard case let .result(result, _, reused: true) = relaunched.state else { return XCTFail("\(relaunched.state)") }
        XCTAssertEqual(result.message, "合成の旧形式")

        await relaunched.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        XCTAssertEqual(relaunched.state, .noGoals)
        XCTAssertTrue(provider.received.isEmpty, "手動 refresh でも目標なしなら送信しない")
    }

    func testFailedManualRecreateKeepsCacheAndDoesNotClaimCurrentLanguage() async throws {
        let goal = try createGoal(exerciseGoal())
        let provider = FakeProvider(.success(reply(goal.id)))
        await model(provider, language: .japanese).refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        let switched = model(provider, language: .english)
        await switched.autoRunIfNeeded(enabled: true, purposes: [], workoutContext: context, calendar: calendar)
        provider.reply = .failure(AIWorkoutChatServiceFailure.temporarilyUnavailable)
        await switched.refresh(force: true, purposes: [], workoutContext: context, calendar: calendar)
        guard case .failed = switched.state else { return XCTFail("\(switched.state)") }
        XCTAssertNil(switched.resultLanguageNotice)
        let today = Workout.dayString(from: clock, calendar: calendar)
        XCTAssertEqual(GoalCoachingCache(defaults: defaults).loadToday(day: today)?.language, .known(.japanese), "失敗しても当日分は置き換えない")
    }

    // MARK: - 応答の読み込み

    func testParserAcceptsOnlySentGoalsAndKnownOutlooks() throws {
        let sent = UUID()
        func parse(_ object: [String: Any]) throws -> GoalCoaching {
            try AIGoalCoachingParser.parse(try JSONSerialization.data(withJSONObject: object), sentGoalIDs: [sent])
        }
        let parsed = try parse(reply(sent, outlook: "insufficientData"))
        XCTAssertEqual(parsed.goals.first?.outlook, .insufficientData)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        LocalizationAssertion.equal(parsed.goals.first?.outlook.title(in: japanese), "情報不足", localizer: japanese, "情報不足は遅れと区別して表示する")
        let english = Localizer(language: .english, showsMissingKeys: true)
        LocalizationAssertion.equal(parsed.goals.first?.outlook.title(in: english), "Not enough data", localizer: english)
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
