import Foundation
import Observation
import SwiftData

// AIが提案する体重の記録・修正・削除（FR-04・FR-08）。
// 体重の記録はAIへ送らない。体重は1日1件なので、AIは日付と値だけを返し、その日の今の値はアプリが体重のストアから調べて
// 確認カードに「変更前→変更後」で出す。承認したときだけ、通常の体重画面と同じ入口（BodyWeightWriting）で保存・削除する。
// 1回の提案で扱うのは体重1件だけで、運動記録と一緒には扱わない

struct AIBodyWeightProposal: Equatable {
    enum Operation: Equatable {
        // その日の体重を記録する（記録がなければ新しく、あれば上書き）。値・単位はAIが返した文字列のまま持ち、検証で確かめる
        case set(value: String, unit: String)
        case delete
    }

    static let setKind = "setBodyWeight"
    static let deleteKind = "deleteBodyWeight"

    static func isBodyWeightKind(_ kind: String?) -> Bool {
        kind == setKind || kind == deleteKind
    }

    let day: String
    let operation: Operation

    // JSONSerializationで読んだオブジェクトから読む。キーは種類ごとに決まったものだけを受け付け、
    // 値・単位・日付は文字列だけ（数値で返されたら読まない）。AIの出力内容はエラーに含めない
    static func decode(from object: [String: Any]) throws -> AIBodyWeightProposal {
        guard let kind = object["kind"] as? String, let day = object["day"] as? String else { throw AIWorkoutProposalError.malformed }
        // 日付は "yyyy-MM-dd" の10バイトだけ。長い文字列は中身を調べる前に拒否する
        guard day.utf8.count <= 10 else { throw AIWorkoutProposalError.invalidDay }
        switch kind {
        case setKind:
            guard Set(object.keys) == ["kind", "day", "value", "unit"],
                  let value = object["value"] as? String,
                  let unit = object["unit"] as? String else { throw AIWorkoutProposalError.malformed }
            guard value.utf8.count <= AIWorkoutProposalLimits.maxValueBytes else { throw AIWorkoutProposalError.limitExceeded(.valueLength) }
            guard unit.utf8.count <= AIWorkoutProposalLimits.maxUnitBytes else { throw AIWorkoutProposalError.limitExceeded(.unitLength) }
            return AIBodyWeightProposal(day: day, operation: .set(value: value, unit: unit))
        case deleteKind:
            guard Set(object.keys) == ["kind", "day"] else { throw AIWorkoutProposalError.malformed }
            return AIBodyWeightProposal(day: day, operation: .delete)
        default:
            throw AIWorkoutProposalError.malformed
        }
    }
}

enum AIBodyWeightError: LocalizedError, Equatable {
    // 体重のストアを開けていない（デモ・起動時に開けなかったなど）
    case unavailable
    case unsavedContext
    case invalidDay
    case futureDay
    case invalidValue
    // 単位がkgでない。換算はしない
    case unitMismatch
    // 削除しようとした日に体重の記録がない
    case notFound
    // 今の値と同じ値への変更
    case noChange
    // 確認した後に、その日の体重が別の場所で変更・削除・追加された
    case stale
    // 保存済み・キャンセル済み・保存処理中の確認カードを、もう一度承認しようとした
    case notPending

    var errorDescription: String? {
        errorDescription(localizer: L10n.current)
    }

    func errorDescription(localizer: Localizer) -> String? {
        switch self {
        case .unavailable: localizer.string("chat.error.bodyWeight.unavailable")
        case .unsavedContext: localizer.string("chat.error.bodyWeight.unsavedContext")
        case .invalidDay: localizer.string("chat.error.bodyWeight.invalidDay")
        case .futureDay: localizer.string("chat.error.bodyWeight.futureDay")
        case .invalidValue: localizer.string("chat.error.bodyWeight.invalidValue")
        case .unitMismatch: localizer.string("chat.error.bodyWeight.unitMismatch")
        case .notFound: localizer.string("chat.error.bodyWeight.notFound")
        case .noChange: localizer.string("chat.error.bodyWeight.noChange")
        case .stale: localizer.string("chat.error.bodyWeight.stale")
        case .notPending: localizer.string("chat.error.bodyWeight.notPending")
        }
    }
}

// 確認カードに出す内容と、承認・キャンセルの状態。
// 参照型にして、値のコピーから承認状態を迂回できないようにする。作れるのは make（検証済みの内容だけ）だけ
@Observable @MainActor final class AIBodyWeightReview: Identifiable {
    enum Change: Equatable {
        // previous が nil なら新しい記録、あれば上書き（previousは確認した時点のその日の記録）
        case record(day: String, scaledValue: Int64, previous: BodyWeightSnapshot?)
        case delete(BodyWeightSnapshot)

        var day: String {
            switch self {
            case let .record(day, _, _): day
            case let .delete(target): target.day
            }
        }
    }

    enum State: Equatable {
        case pending
        case saving
        case saved
        case cancelled
    }

    let id = UUID()
    let change: Change
    private(set) var state: State = .pending
    // 確認カードを作った体重のストア。承認は同じストアでだけ受け付ける
    private let container: ModelContainer
    private let calendar: Calendar

    private init(change: Change, container: ModelContainer, calendar: Calendar) {
        self.change = change
        self.container = container
        self.calendar = calendar
    }

    // AIの提案を検証して確認カードを作る。この時点では何も保存しない。
    // now・calendarは依頼時の時刻と暦で、AIに伝えた「今日」と同じ基準で未来の日付を拒否する
    static func make(for proposal: AIBodyWeightProposal, in context: ModelContext, calendar inputCalendar: Calendar, now: Date) throws -> AIBodyWeightReview {
        guard !context.hasChanges else { throw AIBodyWeightError.unsavedContext }
        let calendar = AIWorkoutProposalValidation.calendar(from: inputCalendar)
        guard let date = AIWorkoutProposalValidation.date(from: proposal.day, calendar: calendar) else { throw AIBodyWeightError.invalidDay }
        guard calendar.startOfDay(for: date) <= calendar.startOfDay(for: now) else { throw AIBodyWeightError.futureDay }
        let day = proposal.day
        let existing = try context.fetch(FetchDescriptor<BodyWeight>(predicate: #Predicate { $0.day == day }))
        // 1日1件のはずなので、2件以上あるときはどれが対象か決められない。保存せずにやり直してもらう
        guard existing.count <= 1 else { throw AIBodyWeightError.stale }
        let previous = existing.first?.snapshot
        switch proposal.operation {
        case let .set(value, unit):
            // 単位は表記の揺れも含めて換算・推測しない。kgと完全に一致するときだけ受け付ける
            guard unit == BodyWeightInput.unit else { throw AIBodyWeightError.unitMismatch }
            guard let scaled = BodyWeightInput.parse(value) else { throw AIBodyWeightError.invalidValue }
            guard previous?.scaledValue != scaled else { throw AIBodyWeightError.noChange }
            return AIBodyWeightReview(change: .record(day: day, scaledValue: scaled, previous: previous), container: context.container, calendar: calendar)
        case .delete:
            guard let previous else { throw AIBodyWeightError.notFound }
            return AIBodyWeightReview(change: .delete(previous), container: context.container, calendar: calendar)
        }
    }

    // 承認して保存・削除する。確認した時点からその日の体重が変わっていたら保存せず、この確認を終える（stale）。
    // それ以外の失敗（保存の失敗・別のMeleteが保存中など）は確認中に戻し、もう一度承認できる
    func approve(in context: ModelContext, now: Date = .now) throws {
        guard state == .pending else { throw AIBodyWeightError.notPending }
        guard context.container === container else { throw AIWorkoutProposalCoordinatorError.storeMismatch }
        state = .saving
        do {
            switch change {
            case let .record(day, scaledValue, previous):
                guard let date = AIWorkoutProposalValidation.date(from: day, calendar: calendar) else { throw AIBodyWeightError.invalidDay }
                // 上書きは、確認した時点のその日の記録と一致するときだけ行う（previousがnilなら、その日に記録がないときだけ新しく作る）
                try BodyWeightWriting.save(day: date, scaledValue: scaledValue, editing: nil, overwriting: previous,
                                           in: context, calendar: calendar, now: now)
            case let .delete(target):
                try BodyWeightWriting.delete(target, in: context)
            }
            state = .saved
        } catch BodyWeightWritingError.changed, BodyWeightWritingError.alreadyRecorded {
            state = .cancelled
            throw AIBodyWeightError.stale
        } catch {
            state = .pending
            throw error
        }
    }

    // 何度呼んでもよい。保存処理中・保存済みはキャンセルできない
    func cancel() throws {
        switch state {
        case .pending: state = .cancelled
        case .cancelled: return
        case .saving, .saved: throw AIBodyWeightError.notPending
        }
    }
}
