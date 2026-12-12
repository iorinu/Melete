import XCTest
import SwiftData
@testable import Melete

/// 直近の記録を、利用者が選んだとき・AIが求めて利用者が許可したときだけ送ることのテスト。
/// providerは固定の応答を順に返す合成のもので、外部へは送らない。ストアはメモリ上だけ
@MainActor
final class AIWorkoutRecentWorkoutsRequestTests: XCTestCase {
    @MainActor private final class QueueProvider: AIWorkoutChatProvider {
        var replies: [[String: Any]]
        private(set) var received: [AIWorkoutChatRequest] = []

        init(_ replies: [[String: Any]]) { self.replies = replies }

        func send(_ request: AIWorkoutChatRequest) async throws -> AIWorkoutChatResponse {
            received.append(request)
            return AIWorkoutChatResponse(json: try JSONSerialization.data(withJSONObject: replies.removeFirst()))
        }
    }

    private static let requestRecords: [String: Any] = ["kind": "requestRecentWorkouts"]
    private static let question: [String: Any] = ["kind": "askQuestion", "question": "どのセットですか？"]

    private var context: ModelContext!
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    override func setUp() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let exercise = Exercise(name: "合成ベンチ", metrics: [weight])
        context.insert(exercise)
        try context.save()
        var entry = WorkoutEntryDraft(exercise: exercise)
        entry.sets[0].values = [weight.id: "61.5"]
        _ = try WorkoutCreationV1.save(day: .now, entries: [entry], in: context, calendar: calendar)
    }

    private func sentRecordValues(_ request: AIWorkoutChatRequest) -> [String] {
        request.catalog.recentWorkouts.flatMap(\.records).flatMap(\.sets).flatMap(\.values).compactMap(\.value)
    }

    func testRecordsAreNotSentByDefaultAndAreSentOnlyAfterPermission() async throws {
        let provider = QueueProvider([Self.requestRecords, Self.question])
        let coordinator = AIWorkoutChatCoordinator(provider: provider)

        let first = try await coordinator.send("昨日のベンチを直して", in: context, calendar: calendar)
        guard case .recentWorkoutsRequested = first else { return XCTFail("記録の要求になるべき: \(first)") }
        XCTAssertFalse(provider.received[0].catalog.recentWorkoutsIncluded, "既定では送らない")
        XCTAssertTrue(sentRecordValues(provider.received[0]).isEmpty)
        let firstJSON = try XCTUnwrap(String(data: provider.received[0].payloadJSON(), encoding: .utf8))
        XCTAssertFalse(firstJSON.contains("61.5"), "記録の値を送っていない")
        XCTAssertTrue(coordinator.isAwaitingRecentWorkoutsPermission)

        do {
            _ = try await coordinator.send("別の依頼", in: context, calendar: calendar)
            XCTFail("許可待ちの間は新しい依頼を受け付けない")
        } catch {
            XCTAssertEqual(error as? AIWorkoutChatError, .recentWorkoutsPermissionPending)
        }
        XCTAssertEqual(provider.received.count, 1)

        let second = try await coordinator.resendWithRecentWorkouts(in: context, calendar: calendar)
        guard case .question = second else { return XCTFail("送り直しの応答を返すべき: \(second)") }
        XCTAssertEqual(provider.received.count, 2)
        XCTAssertEqual(provider.received[1].message, "昨日のベンチを直して", "同じ依頼を送り直す")
        XCTAssertTrue(provider.received[1].catalog.recentWorkoutsIncluded)
        XCTAssertEqual(sentRecordValues(provider.received[1]), ["61.5"])
        XCTAssertFalse(coordinator.isAwaitingRecentWorkoutsPermission)
    }

    func testDecliningSendsNothingAndAllowsNewRequest() async throws {
        let provider = QueueProvider([Self.requestRecords, Self.question])
        let coordinator = AIWorkoutChatCoordinator(provider: provider)
        _ = try await coordinator.send("今日のベンチを消して", in: context, calendar: calendar)
        coordinator.declineRecentWorkouts()
        XCTAssertFalse(coordinator.isAwaitingRecentWorkoutsPermission)
        XCTAssertEqual(provider.received.count, 1, "断ったら何も送らない")

        _ = try await coordinator.send("ベンチ60kg10回", in: context, calendar: calendar)
        XCTAssertFalse(provider.received[1].catalog.recentWorkoutsIncluded)
    }

    func testOptingInSendsRecordsAndRepeatedRequestIsAnError() async throws {
        let provider = QueueProvider([Self.requestRecords])
        let coordinator = AIWorkoutChatCoordinator(provider: provider)
        do {
            _ = try await coordinator.send("2セット目を65kgに", includeRecentWorkouts: true, in: context, calendar: calendar)
            XCTFail("記録を付けたのにまた求めたら終える")
        } catch {
            XCTAssertEqual(error as? AIWorkoutChatError, .recentWorkoutsAlreadySent)
        }
        XCTAssertTrue(provider.received[0].catalog.recentWorkoutsIncluded, "選んだときは付ける")
        XCTAssertEqual(sentRecordValues(provider.received[0]), ["61.5"])
        XCTAssertFalse(coordinator.isAwaitingRecentWorkoutsPermission, "送り直しを繰り返さない")
    }

    func testRecordsRequestWithExtraKeysIsRejected() async throws {
        let provider = QueueProvider([["kind": "requestRecentWorkouts", "reason": "記録が必要です"]])
        let coordinator = AIWorkoutChatCoordinator(provider: provider)
        do {
            _ = try await coordinator.send("直して", in: context, calendar: calendar)
            XCTFail("kind以外のキーは受け付けない")
        } catch {
            XCTAssertEqual(error as? AIWorkoutChatError, .proposal(.malformed))
        }
        XCTAssertFalse(coordinator.isAwaitingRecentWorkoutsPermission)
    }

    func testPresentationResetsToggleAndRestoresTextWhenDeclined() async throws {
        let provider = QueueProvider([Self.question, Self.requestRecords])
        let presentation = AIWorkoutChatPresentation(coordinator: AIWorkoutChatCoordinator(provider: provider), context: context, calendar: calendar)

        let draft = AIWorkoutChatDraft()

        presentation.includeRecentWorkouts = true
        draft.text = "2セット目を直して"
        await presentation.submit(from: draft)
        XCTAssertTrue(provider.received[0].catalog.recentWorkoutsIncluded)
        XCTAssertFalse(presentation.includeRecentWorkouts, "送信したらオフに戻す")

        draft.text = "セット2です"
        await presentation.submit(from: draft)
        XCTAssertFalse(provider.received[1].catalog.recentWorkoutsIncluded, "オフなら回答にも付けない")
        XCTAssertTrue(presentation.isAwaitingRecentWorkoutsPermission)
        XCTAssertEqual(draft.text, "", "許可待ちの間は入力欄を空ける")

        presentation.declineRecentWorkouts(into: draft)
        XCTAssertFalse(presentation.isAwaitingRecentWorkoutsPermission)
        XCTAssertEqual(draft.text, "セット2です", "断ったら入力文を戻す")
        XCTAssertNotNil(presentation.errorMessage)
        XCTAssertEqual(provider.received.count, 2)
    }
}
