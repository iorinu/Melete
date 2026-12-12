import XCTest
import SwiftData
@testable import Melete

/// おすすめメニュー（FR-10）のテスト。providerは合成のもので外部へは送らない。ストアはすべてメモリ上だけ
@MainActor
final class MenuRecommendationTests: XCTestCase {
    @MainActor private final class FakeProvider: AICompletionProvider {
        enum Reply {
            case data([String: Any])
            case failure(Error)
            // 取り消されるまで待つ
            case hang
        }

        var reply: Reply
        private(set) var received: [(instructions: String, userContent: String)] = []

        init(_ reply: Reply) { self.reply = reply }

        func recommend(instructions: String, userContent: String) async throws -> Data {
            received.append((instructions, userContent))
            switch reply {
            case let .data(object): return try JSONSerialization.data(withJSONObject: object)
            case let .failure(error): throw error
            case .hang:
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return Data()
            }
        }
    }

    private var context: ModelContext!
    private var goalContainer: ModelContainer!
    private var exercise: Exercise!
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    override func setUp() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        exercise = Exercise(name: "合成スクワット", metrics: [weight])
        context.insert(exercise)
        try context.save()
        var entry = WorkoutEntryDraft(exercise: exercise)
        entry.sets[0].values = [weight.id: "72.5"]
        _ = try WorkoutCreationV1.save(day: .now, entries: [entry], in: context, calendar: calendar)
        let goalSchema = Schema(versionedSchema: GoalSchemaV1.self)
        goalContainer = try ModelContainer(for: goalSchema, configurations: [
            ModelConfiguration("MenuGoalMemory-\(UUID())", schema: goalSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        try GoalWriting.create(GoalDraft(kind: .frequency, daysPerWeek: 3), latestWeight: nil, in: goalContainer.mainContext, calendar: calendar)
    }

    private func menuReply(exerciseID: String? = nil, name: String = "AIが付けた名前") -> [String: Any] {
        var item: [String: Any] = ["name": name, "sets": ["70kg×8回", "70kg×8回"], "note": "フォームを優先"]
        if let exerciseID { item["exerciseID"] = exerciseID }
        return ["kind": "menu", "title": "脚の日", "summary": "軽めに", "items": [item], "missingInfo": ["目標の期限がありません"]]
    }

    private func model(_ provider: FakeProvider, withGoals: Bool = true) -> MenuRecommendationModel {
        MenuRecommendationModel(provider: provider, goalContainer: withGoals ? goalContainer : nil)
    }

    // MARK: - 送る内容

    func testRequestCarriesPurposesConditionRecentWorkoutsAndGoals() async throws {
        let provider = FakeProvider(.data(menuReply(exerciseID: exercise.id.uuidString)))
        let recommender = model(provider)
        recommender.condition = "  30分で  "
        await recommender.generate(purposes: [.health, .strength], in: context, calendar: calendar)

        let sent = try XCTUnwrap(provider.received.first)
        XCTAssertEqual(sent.instructions, AIMenuRecommendationParser.instructions)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sent.userContent.utf8)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["today", "timeZone", "purposes", "condition", "catalog", "goals", "responseLanguage"])
        XCTAssertEqual(json["responseLanguage"] as? String, recommender.language.rawValue, "表示言語で返答させる")
        XCTAssertEqual(json["purposes"] as? [String], ["strength", "health"], "決まった順で送る")
        XCTAssertEqual(json["condition"] as? String, "30分で", "前後の空白は除く")
        XCTAssertTrue(sent.userContent.contains("72.5"), "直近の運動記録を送る")
        XCTAssertEqual((json["goals"] as? [Any])?.count, 1, "目標の一覧を送る")
        XCTAssertEqual((json["catalog"] as? [String: Any])?["recentWorkoutsIncluded"] as? Bool, true)
    }

    func testResponseLanguageFollowsDisplayLanguageOnly() async throws {
        for language in AppLanguage.allCases {
            let provider = FakeProvider(.data(menuReply()))
            let recommender = MenuRecommendationModel(provider: provider, goalContainer: goalContainer, language: language)
            // 条件の文章の言語ではなく、表示言語を返答の言語にする
            recommender.condition = language == .english ? "脚の日にしたい" : "leg day please"
            await recommender.generate(purposes: [], in: context, calendar: calendar)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(provider.received[0].userContent.utf8)) as? [String: Any])
            XCTAssertEqual(json["responseLanguage"] as? String, language.rawValue)
            XCTAssertEqual(provider.received[0].instructions, AIMenuRecommendationParser.instructions, "指示文は言語で変えない")
        }
        XCTAssertTrue(AIMenuRecommendationParser.instructions.contains("responseLanguage"))
    }

    func testEmptyConditionIsOmittedAndTooLongIsRejected() async throws {
        let provider = FakeProvider(.data(menuReply()))
        let recommender = model(provider, withGoals: false)
        await recommender.generate(purposes: [], in: context, calendar: calendar)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(provider.received[0].userContent.utf8)) as? [String: Any])
        XCTAssertNil(json["condition"])
        XCTAssertEqual((json["goals"] as? [Any])?.count, 0, "目標のストアを開けていなければ目標は送らない")

        recommender.condition = String(repeating: "あ", count: 200)
        await recommender.generate(purposes: [], in: context, calendar: calendar)
        XCTAssertEqual(recommender.state, .failed(AIMenuError.conditionTooLong.localizedDescription))
        XCTAssertEqual(provider.received.count, 1, "長すぎる条件は送らない")
    }

    // MARK: - 応答の読み込み

    func testRegisteredExerciseUsesAppNameAndUnknownIDIsUnregistered() async throws {
        let provider = FakeProvider(.data(menuReply(exerciseID: exercise.id.uuidString)))
        let recommender = model(provider)
        await recommender.generate(purposes: [], in: context, calendar: calendar)
        guard case let .result(menu) = recommender.state else { return XCTFail("\(recommender.state)") }
        XCTAssertEqual(menu.title, "脚の日")
        XCTAssertEqual(menu.items.first?.name, "合成スクワット", "登録済みの種目はアプリの種目名にする")
        XCTAssertEqual(menu.items.first?.exerciseID, exercise.id)
        XCTAssertEqual(menu.items.first?.sets.count, 2)
        XCTAssertEqual(menu.missingInfo, ["目標の期限がありません"])

        provider.reply = .data(menuReply(exerciseID: UUID().uuidString, name: "ブルガリアンスクワット"))
        await recommender.generate(purposes: [], in: context, calendar: calendar)
        guard case let .result(other) = recommender.state else { return XCTFail("\(recommender.state)") }
        XCTAssertNil(other.items.first?.exerciseID, "カタログに無いIDは未登録の種目として扱う")
        XCTAssertEqual(other.items.first?.name, "ブルガリアンスクワット")
    }

    func testMalformedRepliesAreRejected() throws {
        let catalog = try AIWorkoutCatalog.make(in: context)
        func parse(_ object: [String: Any]) throws -> MenuRecommendation {
            try AIMenuRecommendationParser.parse(try JSONSerialization.data(withJSONObject: object), catalog: catalog)
        }
        XCTAssertNoThrow(try parse(menuReply()))
        XCTAssertThrowsError(try parse(menuReply().merging(["kind": "createWorkout"]) { $1 }))
        XCTAssertThrowsError(try parse(menuReply().merging(["extra": "x"]) { $1 }), "余分なキーは受け付けない")
        XCTAssertThrowsError(try parse(menuReply().merging(["title": "  "]) { $1 }), "空のタイトルは受け付けない")
        XCTAssertThrowsError(try parse(menuReply().merging(["items": [["name": "x", "sets": [60]]]]) { $1 }), "セットは文字列だけ")
        XCTAssertThrowsError(try parse(menuReply().merging(["items": Array(repeating: ["name": "x", "sets": []], count: 16)]) { $1 }))
        XCTAssertThrowsError(try parse(["kind": "menu", "title": "空", "items": []]), "種目も足りない情報も無い応答は表示しない")
        XCTAssertNoThrow(try parse(["kind": "menu", "title": "作れません", "items": [], "missingInfo": ["種目がありません"]]))
        XCTAssertThrowsError(try AIMenuRecommendationParser.parse(Data("not json".utf8), catalog: catalog))
    }

    // MARK: - 状態

    func testFailureShowsFixedMessageAndCancelRestoresPreviousState() async throws {
        let provider = FakeProvider(.failure(AIWorkoutChatServiceFailure.usageLimitReached))
        let recommender = model(provider)
        await recommender.generate(purposes: [], in: context, calendar: calendar)
        XCTAssertEqual(recommender.state, .failed(AIWorkoutChatError.service(.usageLimitReached).localizedDescription))

        provider.reply = .failure(URLError(.notConnectedToInternet))
        await recommender.generate(purposes: [], in: context, calendar: calendar)
        guard case let .failed(message) = recommender.state else { return XCTFail("\(recommender.state)") }
        XCTAssertFalse(message.contains("NSURLError"), "接続先のエラーの内容は表示しない")

        provider.reply = .data(menuReply())
        await recommender.generate(purposes: [], in: context, calendar: calendar)
        guard case .result = recommender.state else { return XCTFail("\(recommender.state)") }
        let shown = recommender.state

        provider.reply = .hang
        let generating = Task { await recommender.generate(purposes: [], in: context, calendar: calendar) }
        while provider.received.count < 4 { await Task.yield() }
        XCTAssertTrue(recommender.isGenerating)
        recommender.cancel()
        await generating.value
        XCTAssertEqual(recommender.state, shown, "取り消したら、作る前の表示に戻す")
    }
}
