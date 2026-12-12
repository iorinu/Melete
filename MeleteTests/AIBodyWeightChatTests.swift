import XCTest
import SwiftData
@testable import Melete

/// AIチャットからの体重の記録・修正・削除のテスト。
/// providerは固定の応答を順に返す合成のもので、外部へは送らない。運動記録・体重のストアはどちらもメモリ上だけ
@MainActor
final class AIBodyWeightChatTests: XCTestCase {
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
    private var weightContainer: ModelContainer!
    private var weightContext: ModelContext { weightContainer.mainContext }
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()
    private let now = Date()

    override func setUp() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        let weightSchema = Schema(versionedSchema: BodyWeightSchemaV1.self)
        weightContainer = try ModelContainer(for: weightSchema, configurations: [
            ModelConfiguration("AIBodyWeightMemory-\(UUID())", schema: weightSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
    }

    // 今日からdays日前の "yyyy-MM-dd"
    private func day(_ daysAgo: Int) -> String {
        let date = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
        return Workout.dayString(from: date, calendar: calendar)
    }

    private func setReply(_ day: String, _ value: String, unit: String = "kg") -> [String: Any] {
        ["kind": "setBodyWeight", "day": day, "value": value, "unit": unit]
    }

    private func coordinator(_ provider: QueueProvider, withWeight: Bool = true) -> AIWorkoutChatCoordinator {
        let fixed = now
        return AIWorkoutChatCoordinator(provider: provider, bodyWeightContainer: withWeight ? weightContainer : nil, now: { fixed })
    }

    private func saveWeight(_ day: String, _ scaled: Int64) throws {
        let date = try XCTUnwrap(AIWorkoutProposalValidation.date(from: day, calendar: calendar))
        try BodyWeightWriting.save(day: date, scaledValue: scaled, editing: nil, overwriting: nil, in: weightContext, calendar: calendar, now: now)
    }

    private func weights() throws -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: try weightContext.fetch(FetchDescriptor<BodyWeight>()).map { ($0.day, $0.scaledValue) })
    }

    private func bodyWeightReview(_ outcome: AIWorkoutChatCoordinator.Outcome) throws -> AIBodyWeightReview {
        guard case let .bodyWeightReview(review) = outcome else {
            XCTFail("体重の確認カードになるべき: \(outcome)")
            throw CancellationError()
        }
        return review
    }

    private func assertSendFails(_ reply: [String: Any], withWeight: Bool = true, expected: AIWorkoutChatError,
                                 file: StaticString = #filePath, line: UInt = #line) async {
        let chat = coordinator(QueueProvider([reply]), withWeight: withWeight)
        do {
            _ = try await chat.send("体重", in: context, calendar: calendar)
            XCTFail("拒否されるべき", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? AIWorkoutChatError, expected, file: file, line: line)
        }
        XCTAssertFalse(chat.isBusy, "失敗したら次の依頼を受け付ける", file: file, line: line)
    }

    // MARK: - 記録・上書き・削除

    func testNewWeightIsSavedOnlyAfterApproval() async throws {
        let provider = QueueProvider([setReply(day(0), "65.4")])
        let chat = coordinator(provider)
        let review = try bodyWeightReview(try await chat.send("今日の体重65.4kg", in: context, calendar: calendar))
        XCTAssertEqual(review.change, .record(day: day(0), scaledValue: 65_400, previous: nil))
        XCTAssertTrue(try weights().isEmpty, "承認するまで保存しない")
        XCTAssertTrue(chat.isBusy, "確認中は次の依頼を受け付けない")

        try chat.approveBodyWeight()
        XCTAssertEqual(try weights(), [day(0): 65_400])
        XCTAssertEqual(review.state, .saved)
        XCTAssertFalse(chat.isBusy)
        XCTAssertThrowsError(try review.approve(in: weightContext), "同じ確認カードで二重に保存しない")
        XCTAssertEqual(try weights().count, 1)
    }

    func testExistingDayShowsPreviousValueAndOverwrites() async throws {
        try saveWeight(day(1), 64_800)
        let provider = QueueProvider([setReply(day(1), "65.2")])
        let chat = coordinator(provider)
        let review = try bodyWeightReview(try await chat.send("昨日の体重を65.2に直して", in: context, calendar: calendar))
        guard case let .record(_, scaled, previous) = review.change else { return XCTFail("\(review.change)") }
        XCTAssertEqual(scaled, 65_200)
        XCTAssertEqual(previous?.scaledValue, 64_800, "確認カードに変更前の値を出す")

        try chat.approveBodyWeight()
        XCTAssertEqual(try weights(), [day(1): 65_200], "1日1件のまま上書きする")
    }

    func testDeleteRemovesOnlyAfterApprovalAndMissingDayIsRejected() async throws {
        try saveWeight(day(2), 66_000)
        let chat = coordinator(QueueProvider([["kind": "deleteBodyWeight", "day": day(2)]]))
        let review = try bodyWeightReview(try await chat.send("おとといの体重を消して", in: context, calendar: calendar))
        XCTAssertEqual(review.change, .delete(try XCTUnwrap(try weightContext.fetch(FetchDescriptor<BodyWeight>()).first).snapshot))
        XCTAssertEqual(try weights().count, 1, "承認するまで削除しない")
        try chat.approveBodyWeight()
        XCTAssertTrue(try weights().isEmpty)

        await assertSendFails(["kind": "deleteBodyWeight", "day": day(3)], expected: .bodyWeight(.notFound))
    }

    func testCancelSavesNothing() async throws {
        let chat = coordinator(QueueProvider([setReply(day(0), "65.4")]))
        let review = try bodyWeightReview(try await chat.send("体重65.4", in: context, calendar: calendar))
        try chat.cancelCurrent()
        XCTAssertEqual(review.state, .cancelled)
        XCTAssertFalse(chat.isBusy)
        XCTAssertThrowsError(try review.approve(in: weightContext), "キャンセルした確認カードは承認できない")
        XCTAssertTrue(try weights().isEmpty)
    }

    // MARK: - 送る内容

    func testWeightRecordsAreNeverSent() async throws {
        try saveWeight(day(1), 64_850)
        let provider = QueueProvider([["kind": "askQuestion", "question": "何kgですか？"]])
        let chat = coordinator(provider)
        _ = try await chat.send("体重を記録して", includeRecentWorkouts: true, in: context, calendar: calendar)
        let payload = try XCTUnwrap(String(data: provider.received[0].payloadJSON(), encoding: .utf8))
        XCTAssertFalse(payload.contains("64.85"), "体重の値を送らない")
        XCTAssertFalse(payload.lowercased().contains("bodyweight"), "体重の項目を送らない")
    }

    // MARK: - 検証

    func testInvalidProposalsAreRejectedWithoutSaving() async throws {
        await assertSendFails(setReply(day(0), "143.3", unit: "lb"), expected: .bodyWeight(.unitMismatch))
        await assertSendFails(setReply(day(0), "65.456"), expected: .bodyWeight(.invalidValue))
        await assertSendFails(setReply(day(0), "0"), expected: .bodyWeight(.invalidValue))
        await assertSendFails(setReply(day(-1), "65"), expected: .bodyWeight(.futureDay))
        await assertSendFails(setReply("2026-02-30", "65"), expected: .bodyWeight(.invalidDay))
        // 値は文字列だけ。数値で返されたら読まない
        await assertSendFails(["kind": "setBodyWeight", "day": day(0), "value": 65.4, "unit": "kg"], expected: .proposal(.malformed))
        await assertSendFails(["kind": "setBodyWeight", "day": day(0), "value": "65.4", "unit": "kg", "note": "朝"], expected: .proposal(.malformed))
        await assertSendFails(["kind": "deleteBodyWeight", "day": day(0), "value": "65"], expected: .proposal(.malformed))
        // 体重のストアを開けていないときは受け付けない
        await assertSendFails(setReply(day(0), "65.4"), withWeight: false, expected: .bodyWeight(.unavailable))
        XCTAssertTrue(try weights().isEmpty)

        try saveWeight(day(0), 65_400)
        await assertSendFails(setReply(day(0), "65.40"), expected: .bodyWeight(.noChange))
    }

    func testApprovalIsRejectedWhenWeightChangedAfterReview() async throws {
        try saveWeight(day(1), 64_800)
        let chat = coordinator(QueueProvider([setReply(day(1), "65.2")]))
        let review = try bodyWeightReview(try await chat.send("昨日の体重を65.2に", in: context, calendar: calendar))

        // 確認中に体重画面などで同じ日の値が変わった
        let current = try XCTUnwrap(try weightContext.fetch(FetchDescriptor<BodyWeight>()).first).snapshot
        let date = try XCTUnwrap(AIWorkoutProposalValidation.date(from: day(1), calendar: calendar))
        try BodyWeightWriting.save(day: date, scaledValue: 64_500, editing: current, overwriting: nil, in: weightContext, calendar: calendar, now: now)

        XCTAssertThrowsError(try chat.approveBodyWeight()) { error in
            XCTAssertEqual(error as? AIWorkoutChatError, .bodyWeight(.stale))
        }
        XCTAssertEqual(review.state, .cancelled, "確認カードは終わる")
        XCTAssertFalse(chat.isBusy)
        XCTAssertEqual(try weights(), [day(1): 64_500], "変わった値を上書きしない")
    }

    func testNewDayApprovalIsRejectedWhenRecordWasAddedAfterReview() async throws {
        let chat = coordinator(QueueProvider([setReply(day(0), "65.4")]))
        _ = try bodyWeightReview(try await chat.send("今日の体重65.4", in: context, calendar: calendar))
        try saveWeight(day(0), 66_000)
        XCTAssertThrowsError(try chat.approveBodyWeight()) { error in
            XCTAssertEqual(error as? AIWorkoutChatError, .bodyWeight(.stale))
        }
        XCTAssertEqual(try weights(), [day(0): 66_000], "確認した後に追加された記録を上書きしない")
    }

    // MARK: - 画面の状態

    func testPresentationShowsCardAndNoticeAfterApproval() async throws {
        let provider = QueueProvider([setReply(day(0), "65.4")])
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(provider), context: context, calendar: calendar)
        await presentation.submit(from: AIWorkoutChatDraft(text: "今日の体重65.4kg"))
        XCTAssertNotNil(presentation.bodyWeightReview)
        XCTAssertTrue(presentation.hasOpenReview, "確認カードを出している間は次の依頼を送れない")
        XCTAssertEqual(presentation.messages.map(\.text), ["今日の体重65.4kg"])

        presentation.approveBodyWeightReview()
        XCTAssertNil(presentation.bodyWeightReview)
        XCTAssertFalse(presentation.hasOpenReview)
        XCTAssertNotNil(presentation.noticeMessage)
        XCTAssertNil(presentation.errorMessage)
        XCTAssertEqual(try weights(), [day(0): 65_400])
    }

    // 承認の失敗（stale）は、画面でも「依頼を処理できませんでした」にまとめず、具体的な理由を出す
    func testPresentationShowsStaleReasonWhenApprovalIsRejected() async throws {
        try saveWeight(day(1), 64_800)
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(QueueProvider([setReply(day(1), "65.2")])),
                                                     context: context, calendar: calendar)
        let draft = AIWorkoutChatDraft(text: "昨日の体重を65.2に")
        await presentation.submit(from: draft)
        XCTAssertNotNil(presentation.bodyWeightReview)

        // 確認中に体重画面などで同じ日の値が変わった
        let current = try XCTUnwrap(try weightContext.fetch(FetchDescriptor<BodyWeight>()).first).snapshot
        let date = try XCTUnwrap(AIWorkoutProposalValidation.date(from: day(1), calendar: calendar))
        try BodyWeightWriting.save(day: date, scaledValue: 64_500, editing: current, overwriting: nil, in: weightContext, calendar: calendar, now: now)

        presentation.approveBodyWeightReview()
        XCTAssertEqual(presentation.errorMessage, AIBodyWeightError.stale.errorDescription)
        XCTAssertNotEqual(presentation.errorMessage, AIWorkoutChatError.unexpected.errorDescription)
        XCTAssertNil(presentation.bodyWeightReview, "確認カードは終わったので閉じる")
        XCTAssertNil(presentation.noticeMessage)
        XCTAssertEqual(try weights(), [day(1): 64_500], "変わった値を上書きしない")
    }

    // coordinator の冒頭の確認が投げる AIBodyWeightError.notPending も、画面では具体的な理由になる
    func testPresentationShowsNotPendingReasonWhenCoordinatorNoLongerHasReview() async throws {
        let chat = coordinator(QueueProvider([setReply(day(0), "65.4")]))
        let presentation = AIWorkoutChatPresentation(coordinator: chat, context: context, calendar: calendar)
        let draft = AIWorkoutChatDraft(text: "今日の体重65.4")
        await presentation.submit(from: draft)
        let review = try XCTUnwrap(presentation.bodyWeightReview)

        // 画面の確認カードは残ったまま、coordinator 側だけ確認を終える
        try chat.cancelCurrent()
        XCTAssertEqual(review.state, .cancelled)
        XCTAssertThrowsError(try chat.approveBodyWeight()) { error in
            // coordinator の投げる型は従来どおり（互換性のため変えていない）
            XCTAssertEqual(error as? AIBodyWeightError, .notPending)
        }

        presentation.approveBodyWeightReview()
        XCTAssertEqual(presentation.errorMessage, AIBodyWeightError.notPending.errorDescription)
        XCTAssertNotEqual(presentation.errorMessage, AIWorkoutChatError.unexpected.errorDescription)
        XCTAssertNil(presentation.bodyWeightReview, "終わった確認カードは閉じる")
        XCTAssertNil(presentation.noticeMessage)
        XCTAssertTrue(try weights().isEmpty, "何も保存しない")
    }

    func testPresentationCancelClosesCard() async throws {
        let presentation = AIWorkoutChatPresentation(coordinator: coordinator(QueueProvider([setReply(day(0), "65.4")])),
                                                     context: context, calendar: calendar)
        let draft = AIWorkoutChatDraft(text: "体重65.4")
        await presentation.submit(from: draft)
        presentation.cancel(restoringInto: draft)
        XCTAssertNil(presentation.bodyWeightReview)
        XCTAssertTrue(try weights().isEmpty)
    }
}
