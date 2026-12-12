import Foundation
import Observation
import SwiftData

// AIが提案する目標の作成・修正・削除（FR-06・FR-08）。
// 作成は何も送らずに頼める。修正・削除は、AIが目標の一覧を求め（requestGoals）、利用者が許可したときだけ、
// 目標の内容（種類・対象・値・期限・ID。達成の状況は送らない）を付けて送り直し、送った目標だけを対象にする。
// 確認カードに変更前→変更後を出し、承認したときだけ目標画面と同じ入口（GoalWriting）で保存・削除する。
// 1回の提案で扱うのは目標1件だけで、運動記録・体重と一緒には扱わない

// AIへ送る目標の内容。体重目標の「開始時の体重」は体重の記録なので送らない
struct AIGoalSummary: Encodable, Equatable {
    struct Metric: Encodable, Equatable {
        let metricID: UUID
        let name: String
        let unit: String
        let value: String
    }

    struct Weight: Encodable, Equatable {
        let value: String
        let unit: String
        let direction: String
    }

    let id: UUID
    let type: String
    let createdDay: String
    let deadline: String?
    let exerciseID: UUID?
    let exerciseName: String?
    let target: Metric?
    let condition: Metric?
    let bodyWeight: Weight?
    let daysPerWeek: Int?
    let months: Int?
    let startDay: String?
    // 送信時点の目標。承認前の比較に使うだけで、送信内容には含めない
    let snapshot: GoalSnapshot

    private enum CodingKeys: String, CodingKey {
        case id, type, createdDay, deadline, exerciseID, exerciseName, target, condition, bodyWeight, daysPerWeek, months, startDay
    }

    init(_ goal: GoalSnapshot) {
        id = goal.id
        type = goal.kind?.rawValue ?? "unknown"
        createdDay = goal.createdDay
        deadline = goal.deadline
        exerciseID = goal.exercise?.exerciseID
        exerciseName = goal.exercise?.exerciseName
        target = goal.exercise.map { Metric(metricID: $0.target.metricID, name: $0.target.name, unit: $0.target.unit, value: WorkoutAnalysis.formatted($0.target.scaled)) }
        condition = goal.exercise?.condition.map { Metric(metricID: $0.metricID, name: $0.name, unit: $0.unit, value: WorkoutAnalysis.formatted($0.scaled)) }
        bodyWeight = goal.bodyWeight.map { Weight(value: BodyWeightInput.formatted($0.targetScaled), unit: BodyWeightInput.unit, direction: $0.direction.rawValue) }
        daysPerWeek = goal.daysPerWeek
        months = goal.months
        startDay = goal.startDay
        snapshot = goal
    }

    // 保存済みの目標を作成日時の順に読む。未保存の変更がある context からは作らない（未確定の内容を送らないため）。
    // 知らない種類（将来の版で増えたもの）は送らない
    @MainActor static func make(in context: ModelContext) throws -> [AIGoalSummary] {
        guard !context.hasChanges else { throw AIGoalError.unsavedContext }
        return try context.fetch(FetchDescriptor<Goal>(sortBy: [SortDescriptor(\.createdAt)]))
            .map(\.snapshot)
            .filter { $0.kind != nil }
            .map(AIGoalSummary.init)
    }
}

struct AIGoalProposal: Equatable {
    // 目標の内容。値・単位・日付は文字列で受け取り、検証で確かめる
    enum Definition: Equatable {
        struct MetricValue: Equatable {
            let metricID: UUID
            let value: String
            let unit: String
        }

        case exercise(exerciseID: UUID, target: MetricValue, condition: MetricValue?, deadline: String)
        case bodyWeight(value: String, unit: String, direction: String, deadline: String)
        case frequency(daysPerWeek: Int)
        case continuation(daysPerWeek: Int, months: Int)

        var kind: GoalKind {
            switch self {
            case .exercise: .exercise
            case .bodyWeight: .bodyWeight
            case .frequency: .frequency
            case .continuation: .continuation
            }
        }
    }

    enum Operation: Equatable {
        case create(Definition)
        case edit(goalID: UUID, Definition)
        case delete(goalID: UUID)
    }

    static let createKind = "createGoal"
    static let editKind = "editGoal"
    static let deleteKind = "deleteGoal"

    static func isGoalKind(_ kind: String?) -> Bool {
        kind == createKind || kind == editKind || kind == deleteKind
    }

    let operation: Operation

    // JSONSerializationで読んだオブジェクトから読む。キーは種類ごとに決まったものだけを受け付ける。AIの出力内容はエラーに含めない
    static func decode(from object: [String: Any]) throws -> AIGoalProposal {
        switch object["kind"] as? String {
        case createKind:
            guard Set(object.keys) == ["kind", "goal"] else { throw AIWorkoutProposalError.malformed }
            return AIGoalProposal(operation: .create(try definition(from: object["goal"])))
        case editKind:
            guard Set(object.keys) == ["kind", "goalID", "goal"] else { throw AIWorkoutProposalError.malformed }
            return AIGoalProposal(operation: .edit(goalID: try uuid(object["goalID"]), try definition(from: object["goal"])))
        case deleteKind:
            guard Set(object.keys) == ["kind", "goalID"] else { throw AIWorkoutProposalError.malformed }
            return AIGoalProposal(operation: .delete(goalID: try uuid(object["goalID"])))
        default:
            throw AIWorkoutProposalError.malformed
        }
    }

    private static func definition(from value: Any?) throws -> Definition {
        guard let object = value as? [String: Any], let type = object["type"] as? String else { throw AIWorkoutProposalError.malformed }
        switch type {
        case GoalKind.exercise.rawValue:
            guard Set(object.keys).isSubset(of: ["type", "exerciseID", "metricID", "value", "unit", "condition", "deadline"]) else {
                throw AIWorkoutProposalError.malformed
            }
            var condition: Definition.MetricValue?
            if let raw = object["condition"] {
                guard let conditionObject = raw as? [String: Any], Set(conditionObject.keys) == ["metricID", "value", "unit"] else {
                    throw AIWorkoutProposalError.malformed
                }
                condition = Definition.MetricValue(metricID: try uuid(conditionObject["metricID"]), value: try text(conditionObject["value"]),
                                                   unit: try text(conditionObject["unit"]))
            }
            return .exercise(exerciseID: try uuid(object["exerciseID"]),
                             target: Definition.MetricValue(metricID: try uuid(object["metricID"]), value: try text(object["value"]), unit: try text(object["unit"])),
                             condition: condition, deadline: try text(object["deadline"]))
        case GoalKind.bodyWeight.rawValue:
            guard Set(object.keys) == ["type", "value", "unit", "direction", "deadline"] else { throw AIWorkoutProposalError.malformed }
            return .bodyWeight(value: try text(object["value"]), unit: try text(object["unit"]), direction: try text(object["direction"]),
                               deadline: try text(object["deadline"]))
        case GoalKind.frequency.rawValue:
            guard Set(object.keys) == ["type", "daysPerWeek"] else { throw AIWorkoutProposalError.malformed }
            return .frequency(daysPerWeek: try integer(object["daysPerWeek"]))
        case GoalKind.continuation.rawValue:
            guard Set(object.keys) == ["type", "daysPerWeek", "months"] else { throw AIWorkoutProposalError.malformed }
            return .continuation(daysPerWeek: try integer(object["daysPerWeek"]), months: try integer(object["months"]))
        default:
            throw AIWorkoutProposalError.malformed
        }
    }

    // 文字列だけを受け付ける（数値で返されたら読まない）。長い文字列は中身を調べる前に拒否する
    private static func text(_ value: Any?) throws -> String {
        guard let string = value as? String else { throw AIWorkoutProposalError.malformed }
        guard string.utf8.count <= AIWorkoutProposalLimits.maxValueBytes else { throw AIWorkoutProposalError.limitExceeded(.valueLength) }
        return string
    }

    private static func uuid(_ value: Any?) throws -> UUID {
        guard let string = value as? String, let id = UUID(uuidString: string) else { throw AIWorkoutProposalError.malformed }
        return id
    }

    // 整数だけを受け付ける。JSONの true/false や小数は、NSNumberとしてIntに変換できてしまうので先に除く
    private static func integer(_ value: Any?) throws -> Int {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number), let int = value as? Int else { throw AIWorkoutProposalError.malformed }
        return int
    }
}

enum AIGoalError: LocalizedError, Equatable {
    // 目標のストアを開けていない（デモ・起動時に開けなかったなど）
    case unavailable
    case unsavedContext
    // 修正・削除の対象が、今回送った目標の一覧に無い（一覧を送っていない場合を含む）
    case unknownGoal
    // 修正で目標の種類を変えようとした
    case kindChange
    case unknownExercise
    case unknownMetric
    case unitMismatch
    case invalidValue
    case invalidDeadline
    case pastDeadline
    case invalidDirection
    case invalidCount
    case noChange
    // 確認した後に、対象の目標が別の場所で変更・削除された
    case stale
    // 保存済み・キャンセル済み・保存処理中の確認カードを、もう一度承認しようとした
    case notPending

    var errorDescription: String? {
        errorDescription(localizer: L10n.current)
    }

    func errorDescription(localizer: Localizer) -> String? {
        switch self {
        case .unavailable: localizer.string("chat.error.goal.unavailable")
        case .unsavedContext: localizer.string("chat.error.goal.unsavedContext")
        case .unknownGoal: localizer.string("chat.error.goal.unknownGoal")
        case .kindChange: localizer.string("chat.error.goal.kindChange")
        case .unknownExercise: localizer.string("chat.error.goal.unknownExercise")
        case .unknownMetric: localizer.string("chat.error.goal.unknownMetric")
        case .unitMismatch: localizer.string("chat.error.goal.unitMismatch")
        case .invalidValue: localizer.string("chat.error.goal.invalidValue")
        case .invalidDeadline: localizer.string("chat.error.goal.invalidDeadline")
        case .pastDeadline: localizer.string("chat.error.goal.pastDeadline")
        case .invalidDirection: localizer.string("chat.error.goal.invalidDirection")
        case .invalidCount: localizer.string("chat.error.goal.invalidCount")
        case .noChange: localizer.string("chat.error.goal.noChange")
        case .stale: localizer.string("chat.error.goal.stale")
        case .notPending: localizer.string("chat.error.goal.notPending")
        }
    }
}

// 確認カードに出す内容と、承認・キャンセルの状態。参照型にして、値のコピーから承認状態を迂回できないようにする
@Observable @MainActor final class AIGoalReview: Identifiable {
    enum Change: Equatable {
        case create(GoalDraft)
        case update(original: GoalSnapshot, GoalDraft)
        case delete(GoalSnapshot)
    }

    enum State: Equatable {
        case pending
        case saving
        case saved
        case cancelled
    }

    let id = UUID()
    let change: Change
    /// 確認カードに出す、変更後（作成・修正）の目標。削除ならnil
    let preview: GoalSnapshot?
    private(set) var state: State = .pending
    private let container: ModelContainer
    private let calendar: Calendar
    // 体重目標を作るときの「開始時の体重」（体重のストアの最新の記録。AIには送らない）
    private let latestWeight: Int64?

    private init(change: Change, preview: GoalSnapshot?, container: ModelContainer, calendar: Calendar, latestWeight: Int64?) {
        self.change = change
        self.preview = preview
        self.container = container
        self.calendar = calendar
        self.latestWeight = latestWeight
    }

    /// AIの提案を検証して確認カードを作る。この時点では何も保存しない。
    /// - catalog: 今回の依頼で送った種目・項目の定義
    /// - sentGoals: 今回の依頼で送った目標の一覧（送っていなければnil。修正・削除はできない）
    static func make(for proposal: AIGoalProposal, catalog: AIWorkoutCatalog, sentGoals: [AIGoalSummary]?, in context: ModelContext,
                     latestWeight: Int64?, calendar inputCalendar: Calendar, now: Date) throws -> AIGoalReview {
        guard !context.hasChanges else { throw AIGoalError.unsavedContext }
        let calendar = AIWorkoutProposalValidation.calendar(from: inputCalendar)
        let today = Workout.dayString(from: now, calendar: calendar)
        switch proposal.operation {
        case let .create(definition):
            let draft = try draft(from: definition, catalog: catalog, original: nil, today: today, calendar: calendar)
            return AIGoalReview(change: .create(draft), preview: preview(of: draft, createdAt: now, createdDay: today, calendar: calendar),
                                container: context.container, calendar: calendar, latestWeight: latestWeight)
        case let .edit(goalID, definition):
            let original = try currentGoal(goalID, sentGoals: sentGoals, in: context)
            guard original.kind == definition.kind else { throw AIGoalError.kindChange }
            let draft = try draft(from: definition, catalog: catalog, original: original, today: today, calendar: calendar)
            let preview = preview(of: draft, createdAt: original.createdAt, createdDay: original.createdDay, calendar: calendar)
            guard !sameContent(original, preview) else { throw AIGoalError.noChange }
            return AIGoalReview(change: .update(original: original, draft), preview: preview, container: context.container, calendar: calendar, latestWeight: nil)
        case let .delete(goalID):
            let original = try currentGoal(goalID, sentGoals: sentGoals, in: context)
            return AIGoalReview(change: .delete(original), preview: nil, container: context.container, calendar: calendar, latestWeight: nil)
        }
    }

    // 承認して保存・削除する。確認した時点から目標が変わっていたら保存せず、この確認を終える（stale）。
    // それ以外の失敗（保存の失敗・別のMeleteが保存中など）は確認中に戻し、もう一度承認できる
    func approve(in context: ModelContext, now: Date = .now) throws {
        guard state == .pending else { throw AIGoalError.notPending }
        guard context.container === container else { throw AIWorkoutProposalCoordinatorError.storeMismatch }
        state = .saving
        do {
            switch change {
            case let .create(draft):
                try GoalWriting.create(draft, latestWeight: draft.kind == .bodyWeight ? latestWeight : nil, in: context, calendar: calendar, now: now)
            case let .update(original, draft):
                try GoalWriting.update(original, with: draft, in: context, calendar: calendar, now: now)
            case let .delete(target):
                try GoalWriting.delete(target, in: context)
            }
            state = .saved
        } catch GoalWritingError.changed {
            state = .cancelled
            throw AIGoalError.stale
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
        case .saving, .saved: throw AIGoalError.notPending
        }
    }

    // 修正・削除の対象。今回送った目標にあり、保存済みの目標が送信時と同じであること
    private static func currentGoal(_ id: UUID, sentGoals: [AIGoalSummary]?, in context: ModelContext) throws -> GoalSnapshot {
        guard let sent = sentGoals?.first(where: { $0.id == id }) else { throw AIGoalError.unknownGoal }
        var descriptor = FetchDescriptor<Goal>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 2
        let found = try context.fetch(descriptor)
        guard found.count == 1, let current = found.first?.snapshot, current == sent.snapshot else { throw AIGoalError.stale }
        return current
    }

    // 内容（種類・対象・値・期限・週の日数・月数）が同じか。作成日時・更新日時は比べない
    private static func sameContent(_ lhs: GoalSnapshot, _ rhs: GoalSnapshot) -> Bool {
        lhs.kind == rhs.kind && lhs.deadline == rhs.deadline && lhs.exercise == rhs.exercise
            && lhs.bodyWeight?.targetScaled == rhs.bodyWeight?.targetScaled && lhs.bodyWeight?.direction == rhs.bodyWeight?.direction
            && lhs.daysPerWeek == rhs.daysPerWeek && lhs.months == rhs.months
    }

    // 確認カードに出す目標。保存はしない（GoalWritingが保存するときと同じ規則で、継続の期間を計算する）
    static func preview(of draft: GoalDraft, createdAt: Date, createdDay: String, calendar: Calendar) -> GoalSnapshot {
        var deadline = draft.deadline
        var startDay: String?
        if draft.kind == .continuation, let months = draft.months {
            let period = GoalEvaluation.continuationPeriod(createdDay: createdDay, months: months, calendar: calendar)
            startDay = period?.start
            deadline = period?.deadline
        }
        if draft.kind == .frequency { deadline = nil }
        return GoalSnapshot(
            id: UUID(), kind: draft.kind, createdAt: createdAt, createdDay: createdDay, updatedAt: createdAt, deadline: deadline,
            exercise: draft.kind == .exercise ? draft.exercise : nil,
            bodyWeight: draft.kind == .bodyWeight ? draft.bodyWeightTarget.map {
                GoalSnapshot.BodyWeightTarget(targetScaled: $0, direction: draft.bodyWeightDirection ?? .decrease, startScaled: nil)
            } : nil,
            daysPerWeek: draft.kind == .frequency || draft.kind == .continuation ? draft.daysPerWeek : nil,
            months: draft.kind == .continuation ? draft.months : nil,
            startDay: startDay)
    }

    // AIの目標の内容を、目標画面のフォームと同じ保存内容（GoalDraft）にする
    private static func draft(from definition: AIGoalProposal.Definition, catalog: AIWorkoutCatalog, original: GoalSnapshot?,
                              today: String, calendar: Calendar) throws -> GoalDraft {
        switch definition {
        case let .exercise(exerciseID, target, condition, deadline):
            let deadline = try validDeadline(deadline, original: original, today: today, calendar: calendar)
            let targetMetric = try metric(target, exerciseID: exerciseID, catalog: catalog, original: original)
            guard targetMetric.scaled > 0 else { throw AIGoalError.invalidValue }
            var conditionMetric: GoalSnapshot.MetricTarget?
            if let condition {
                conditionMetric = try metric(condition, exerciseID: exerciseID, catalog: catalog, original: original)
                guard conditionMetric?.metricID != targetMetric.metricID else { throw AIGoalError.unknownMetric }
            }
            // 種目名は、修正で同じ種目なら目標に保存した名前を引き継ぐ（アーカイブ済みの種目の目標も直せるように）
            let name = original?.exercise?.exerciseID == exerciseID ? original?.exercise?.exerciseName : catalog.exercise(id: exerciseID)?.name
            guard let name else { throw AIGoalError.unknownExercise }
            return GoalDraft(kind: .exercise, deadline: deadline,
                             exercise: GoalSnapshot.ExerciseTarget(exerciseID: exerciseID, exerciseName: name, target: targetMetric, condition: conditionMetric))
        case let .bodyWeight(value, unit, direction, deadline):
            let deadline = try validDeadline(deadline, original: original, today: today, calendar: calendar)
            guard unit == BodyWeightInput.unit else { throw AIGoalError.unitMismatch }
            guard let scaled = BodyWeightInput.parse(value) else { throw AIGoalError.invalidValue }
            guard let direction = BodyWeightGoalDirection(rawValue: direction) else { throw AIGoalError.invalidDirection }
            return GoalDraft(kind: .bodyWeight, deadline: deadline, bodyWeightTarget: scaled, bodyWeightDirection: direction)
        case let .frequency(daysPerWeek):
            guard GoalWriting.allowedDaysPerWeek.contains(daysPerWeek) else { throw AIGoalError.invalidCount }
            return GoalDraft(kind: .frequency, daysPerWeek: daysPerWeek)
        case let .continuation(daysPerWeek, months):
            guard GoalWriting.allowedDaysPerWeek.contains(daysPerWeek), GoalWriting.allowedMonths.contains(months) else { throw AIGoalError.invalidCount }
            return GoalDraft(kind: .continuation, daysPerWeek: daysPerWeek, months: months)
        }
    }

    // 期限は存在する日付で、今日以降であること（修正で期限を変えないときは、期限切れの目標もそのまま直せる）
    private static func validDeadline(_ text: String, original: GoalSnapshot?, today: String, calendar: Calendar) throws -> String {
        guard AIWorkoutProposalValidation.date(from: text, calendar: calendar) != nil else { throw AIGoalError.invalidDeadline }
        if text != original?.deadline, text < today { throw AIGoalError.pastDeadline }
        return text
    }

    // 項目の値を、送った種目の定義（修正で目標と同じ項目なら、目標に保存した名前・単位）に照らして読む。単位は換算しない
    private static func metric(_ value: AIGoalProposal.Definition.MetricValue, exerciseID: UUID, catalog: AIWorkoutCatalog,
                               original: GoalSnapshot?) throws -> GoalSnapshot.MetricTarget {
        let saved = original?.exercise?.exerciseID == exerciseID
            ? [original?.exercise?.target, original?.exercise?.condition].compactMap { $0 }.first { $0.metricID == value.metricID }
            : nil
        let definition = catalog.exercise(id: exerciseID)?.metrics.first { $0.id == value.metricID }
        guard saved != nil || catalog.exercise(id: exerciseID) != nil else { throw AIGoalError.unknownExercise }
        guard let name = saved?.name ?? definition?.name, let unit = saved?.unit ?? definition?.unit else { throw AIGoalError.unknownMetric }
        guard value.unit == unit else { throw AIGoalError.unitMismatch }
        // 小数を使えるかは今の定義に従う（目標に保存した項目が今は使われていないときは小数も受け付ける）
        guard let scaled = MetricInput.parse(value.value, allowsDecimal: definition?.allowsDecimal ?? true) else { throw AIGoalError.invalidValue }
        return GoalSnapshot.MetricTarget(metricID: value.metricID, name: name, unit: unit, scaled: scaled)
    }
}
