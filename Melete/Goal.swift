import Foundation
import SwiftData

// 目標（FR-06）。運動記録・体重とは別のストアファイル（MeleteGoals.store）に保存する。種目・項目はIDで参照する。
// 達成の状態は保存せず、画面に出すたびに記録から判定し直す（記録の追加・修正・削除で再評価するため）。
// 利用者と合意した判定の規則:
// - 達成の判定には、目標を作った後に入力した記録だけを使う（同じ日でも作成前に入力した記録、作成日より前の実施日の記録は使わない）。
//   編集しても作成日時は変えない（作成後に入力した記録を引き続き使う）
// - 種目別: 項目1つの値が目標以上。任意で、同じセットの別の項目1つが条件の値以上であること（例: 重量100kg以上を回数1回以上）。
//   単位が目標を作った時と違う値は使わない（換算しない）
// - 体重: 減らすなら目標以下、増やすなら目標以上の体重を記録したら達成
// - 頻度（週N回）: 期限なし。今週の運動日数と、達成した週の数・連続した週の数を出す。状態はずっと進行中
// - 継続（週N回をMか月）: 作成日が月曜ならその日、そうでなければ次の月曜から暦のMか月。期間のすべての週でN日以上なら達成。
//   最後の週が途中で終わる場合は、期限日までにN日以上で達成
// - 週は月曜から日曜。同じ日に何回運動しても1日。体重だけの日は数えない
// - 期限を過ぎても未達成なら期限切れ。期限後に達成した場合も達成済みにする（期限後だったことは別に表示しない）

enum GoalKind: String, CaseIterable, Identifiable {
    case exercise
    case bodyWeight
    case frequency
    case continuation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exercise: "種目"
        case .bodyWeight: "体重"
        case .frequency: "頻度（週N日）"
        case .continuation: "継続（週N日をMか月）"
        }
    }
}

enum BodyWeightGoalDirection: String, CaseIterable, Identifiable {
    case decrease
    case increase

    var id: String { rawValue }
    var title: String { self == .decrease ? "減らす" : "増やす" }
}

@Model final class Goal {
    var id: UUID
    var kindRaw: String
    /// 作成日時。これより後に入力した記録だけを判定に使う。編集しても変えない
    var createdAt: Date
    /// 作成した日（yyyy-MM-dd、ローカル日付）。これより前の実施日の記録は判定に使わない
    var createdDay: String
    var updatedAt: Date
    /// 期限日（yyyy-MM-dd）。種目・体重は利用者が決め、継続は期間から計算する。頻度はnil
    var deadline: String?

    // 種目別
    var exerciseID: UUID?
    var exerciseName: String?
    var metricID: UUID?
    var metricName: String?
    var metricUnit: String?
    var targetScaled: Int64?
    var conditionMetricID: UUID?
    var conditionMetricName: String?
    var conditionMetricUnit: String?
    var conditionScaled: Int64?

    // 体重
    var weightTargetScaled: Int64?
    var weightDirectionRaw: String?
    /// 作った時点の最新の体重（表示用）。記録が無ければnil
    var weightStartScaled: Int64?

    // 頻度・継続
    var daysPerWeek: Int?
    var months: Int?
    /// 継続の開始日（月曜）
    var startDay: String?

    init(createdAt: Date, createdDay: String) {
        id = UUID()
        kindRaw = GoalKind.exercise.rawValue
        self.createdAt = createdAt
        self.createdDay = createdDay
        updatedAt = createdAt
    }

    var snapshot: GoalSnapshot {
        GoalSnapshot(
            id: id, kind: GoalKind(rawValue: kindRaw), createdAt: createdAt, createdDay: createdDay, updatedAt: updatedAt, deadline: deadline,
            exercise: exerciseID.flatMap { exerciseID in
                guard let metricID, let metricName, let metricUnit, let targetScaled else { return nil }
                let condition: GoalSnapshot.MetricTarget? = conditionMetricID.flatMap { conditionID in
                    guard let conditionMetricName, let conditionMetricUnit, let conditionScaled else { return nil }
                    return GoalSnapshot.MetricTarget(metricID: conditionID, name: conditionMetricName, unit: conditionMetricUnit, scaled: conditionScaled)
                }
                return GoalSnapshot.ExerciseTarget(exerciseID: exerciseID, exerciseName: exerciseName ?? "",
                                                   target: GoalSnapshot.MetricTarget(metricID: metricID, name: metricName, unit: metricUnit, scaled: targetScaled),
                                                   condition: condition)
            },
            bodyWeight: weightTargetScaled.flatMap { target in
                guard let direction = weightDirectionRaw.flatMap(BodyWeightGoalDirection.init(rawValue:)) else { return nil }
                return GoalSnapshot.BodyWeightTarget(targetScaled: target, direction: direction, startScaled: weightStartScaled)
            },
            daysPerWeek: daysPerWeek, months: months, startDay: startDay)
    }
}

/// 目標の内容（保存した値のコピー）。判定・表示・保存前の照合に使う
struct GoalSnapshot: Equatable, Identifiable {
    struct MetricTarget: Equatable {
        let metricID: UUID
        let name: String
        let unit: String
        let scaled: Int64
    }

    struct ExerciseTarget: Equatable {
        let exerciseID: UUID
        let exerciseName: String
        let target: MetricTarget
        let condition: MetricTarget?
    }

    struct BodyWeightTarget: Equatable {
        let targetScaled: Int64
        let direction: BodyWeightGoalDirection
        let startScaled: Int64?
    }

    let id: UUID
    /// 知らない種類（将来の版で増えたもの）ならnil
    let kind: GoalKind?
    let createdAt: Date
    let createdDay: String
    let updatedAt: Date
    let deadline: String?
    let exercise: ExerciseTarget?
    let bodyWeight: BodyWeightTarget?
    let daysPerWeek: Int?
    let months: Int?
    let startDay: String?
}

enum GoalSchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Goal.self] }
}

enum GoalStore {
    static let fileName = "MeleteGoals.store"

    /// 通常の保存場所。運動記録のストア（default.store）と同じApplication Supportに置く
    static var defaultURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent(fileName)
    }

    static func makeContainer(url: URL) throws -> ModelContainer {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: GoalSchemaV1.self)
        let configuration = ModelConfiguration("MeleteGoals", schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}

/// 画面に渡す目標のストアの状態。開けなくても運動記録などは使えるよう、起動エラーにはしない
enum GoalStoreStatus {
    case available(ModelContainer)
    case unavailable
}

// MARK: - 判定に使う記録

/// 判定に使う運動記録のセット。運動記録のストアから作り、目標のストアとは独立した値にする
struct GoalWorkoutSet: Equatable {
    struct Value: Equatable {
        let metricID: UUID
        let unit: String
        let scaled: Int64
    }

    let day: String
    let exerciseID: UUID
    /// セットを入力した日時（目標の作成より後かを判定する）
    let createdAt: Date
    /// 入力した値だけ（未入力の値は含めない）
    let values: [Value]

    @MainActor static func make(from workouts: [Workout]) -> [GoalWorkoutSet] {
        workouts.flatMap { workout in
            workout.records.flatMap { record in
                record.sets.map { set in
                    GoalWorkoutSet(day: workout.day, exerciseID: record.exerciseID, createdAt: set.createdAt,
                                   values: set.values.compactMap { value in
                                       value.scaledValue.map { Value(metricID: value.metricID, unit: value.unit, scaled: $0) }
                                   })
                }
            }
        }
    }
}

/// 判定に使う体重の記録
struct GoalWeightEntry: Equatable {
    let day: String
    let scaledValue: Int64
    /// 最後に入力した日時（上書きした場合はその日時）
    let updatedAt: Date

    @MainActor static func make(from entries: [BodyWeight]) -> [GoalWeightEntry] {
        entries.map { GoalWeightEntry(day: $0.day, scaledValue: $0.scaledValue, updatedAt: $0.updatedAt) }
    }
}

// MARK: - 判定

enum GoalStatus: Equatable {
    case inProgress
    case achieved
    case expired
}

struct GoalProgress: Equatable {
    let status: GoalStatus
    /// 達成した日（達成済みのとき）
    let achievedDay: String?
    /// 種目: 作成後の記録の、目標の項目の最大値（条件付きなら条件を満たすセットの中で）。体重: 作成後の最新の体重
    let currentScaled: Int64?
    /// 頻度・継続: 今週の運動日数
    let thisWeekDays: Int?
    /// 頻度: 達成した週の数。継続: 達成した週の数
    let achievedWeeks: Int?
    /// 頻度: 今週または先週まで連続して達成した週の数
    let streakWeeks: Int?
    /// 継続: 期間の週の数
    let totalWeeks: Int?
}

enum GoalEvaluation {
    static func evaluate(_ goal: GoalSnapshot, sets: [GoalWorkoutSet], weights: [GoalWeightEntry], today: String, calendar: Calendar) -> GoalProgress {
        switch goal.kind {
        case .exercise: return exercise(goal, sets: sets, today: today)
        case .bodyWeight: return bodyWeight(goal, weights: weights, today: today)
        case .frequency: return frequency(goal, sets: sets, today: today, calendar: calendar)
        case .continuation: return continuation(goal, sets: sets, today: today, calendar: calendar)
        case nil: return GoalProgress(status: .inProgress, achievedDay: nil, currentScaled: nil, thisWeekDays: nil,
                                      achievedWeeks: nil, streakWeeks: nil, totalWeeks: nil)
        }
    }

    // 目標を作った後に入力した、作成日以降の実施日のセット
    private static func eligible(_ sets: [GoalWorkoutSet], for goal: GoalSnapshot) -> [GoalWorkoutSet] {
        sets.filter { $0.createdAt >= goal.createdAt && $0.day >= goal.createdDay }
    }

    // 達成日の有無と期限から状態を決める。期限後の達成も達成済み
    private static func status(achievedDay: String?, deadline: String?, today: String) -> GoalStatus {
        if achievedDay != nil { return .achieved }
        if let deadline, today > deadline { return .expired }
        return .inProgress
    }

    private static func exercise(_ goal: GoalSnapshot, sets: [GoalWorkoutSet], today: String) -> GoalProgress {
        guard let target = goal.exercise else {
            return GoalProgress(status: status(achievedDay: nil, deadline: goal.deadline, today: today), achievedDay: nil, currentScaled: nil,
                                thisWeekDays: nil, achievedWeeks: nil, streakWeeks: nil, totalWeeks: nil)
        }
        var best: Int64?
        var achievedDay: String?
        for set in eligible(sets, for: goal) where set.exerciseID == target.exerciseID {
            // 単位が目標を作った時と同じ値だけを使う（換算しない）
            guard let value = set.values.first(where: { $0.metricID == target.target.metricID && $0.unit == target.target.unit }) else { continue }
            if let condition = target.condition {
                guard let conditionValue = set.values.first(where: { $0.metricID == condition.metricID && $0.unit == condition.unit }),
                      conditionValue.scaled >= condition.scaled else { continue }
            }
            best = max(best ?? value.scaled, value.scaled)
            if value.scaled >= target.target.scaled, achievedDay.map({ set.day < $0 }) ?? true { achievedDay = set.day }
        }
        return GoalProgress(status: status(achievedDay: achievedDay, deadline: goal.deadline, today: today), achievedDay: achievedDay,
                            currentScaled: best, thisWeekDays: nil, achievedWeeks: nil, streakWeeks: nil, totalWeeks: nil)
    }

    private static func bodyWeight(_ goal: GoalSnapshot, weights: [GoalWeightEntry], today: String) -> GoalProgress {
        let entries = weights.filter { $0.updatedAt >= goal.createdAt && $0.day >= goal.createdDay }
        let latest = entries.max { $0.day < $1.day }
        var achievedDay: String?
        if let target = goal.bodyWeight {
            achievedDay = entries
                .filter { target.direction == .decrease ? $0.scaledValue <= target.targetScaled : $0.scaledValue >= target.targetScaled }
                .map(\.day).min()
        }
        return GoalProgress(status: status(achievedDay: achievedDay, deadline: goal.deadline, today: today), achievedDay: achievedDay,
                            currentScaled: latest?.scaledValue, thisWeekDays: nil, achievedWeeks: nil, streakWeeks: nil, totalWeeks: nil)
    }

    // 運動した日（作成後に入力したセットがある日）の集合
    private static func workoutDays(_ sets: [GoalWorkoutSet], for goal: GoalSnapshot) -> Set<String> {
        Set(eligible(sets, for: goal).map(\.day))
    }

    /// その日を含む週の月曜（yyyy-MM-dd）
    static func weekStart(of day: String, calendar: Calendar) -> String? {
        guard let date = date(day, calendar: calendar) else { return nil }
        // 月曜=0 … 日曜=6
        let offset = (calendar.component(.weekday, from: date) + 5) % 7
        return calendar.date(byAdding: .day, value: -offset, to: date).map { Workout.dayString(from: $0, calendar: calendar) }
    }

    static func addingDays(_ days: Int, to day: String, calendar: Calendar) -> String? {
        date(day, calendar: calendar).flatMap { calendar.date(byAdding: .day, value: days, to: $0) }.map { Workout.dayString(from: $0, calendar: calendar) }
    }

    // "yyyy-MM-dd" だけを読む。2026-02-30 のような存在しない日付は、往復変換が一致しないのでnil
    private static func date(_ day: String, calendar: Calendar) -> Date? {
        guard day.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              Workout.dayString(from: date, calendar: calendar) == day else { return nil }
        return date
    }

    private static func count(_ days: Set<String>, from start: String, through end: String) -> Int {
        days.filter { $0 >= start && $0 <= end }.count
    }

    private static func frequency(_ goal: GoalSnapshot, sets: [GoalWorkoutSet], today: String, calendar: Calendar) -> GoalProgress {
        let needed = goal.daysPerWeek ?? 1
        let days = workoutDays(sets, for: goal)
        guard let thisWeek = weekStart(of: today, calendar: calendar),
              let firstWeek = weekStart(of: goal.createdDay, calendar: calendar),
              let thisWeekEnd = addingDays(6, to: thisWeek, calendar: calendar) else {
            return GoalProgress(status: .inProgress, achievedDay: nil, currentScaled: nil, thisWeekDays: nil, achievedWeeks: nil, streakWeeks: nil, totalWeeks: nil)
        }
        let thisWeekDays = count(days, from: thisWeek, through: thisWeekEnd)
        // 作成した週から今週までを古い順にたどり、達成した週を数える
        var weekResults: [Bool] = []
        var week = firstWeek
        while week <= thisWeek, let end = addingDays(6, to: week, calendar: calendar) {
            weekResults.append(count(days, from: week, through: end) >= needed)
            guard let next = addingDays(7, to: week, calendar: calendar) else { break }
            week = next
        }
        // 連続: 今週が達成済みなら今週から、まだなら先週からさかのぼって数える（今週は途中なので、未達でも連続を切らない）
        var streak = 0
        var remaining = weekResults
        if remaining.last == false { remaining.removeLast() }
        for achieved in remaining.reversed() {
            guard achieved else { break }
            streak += 1
        }
        return GoalProgress(status: .inProgress, achievedDay: nil, currentScaled: nil, thisWeekDays: thisWeekDays,
                            achievedWeeks: weekResults.filter { $0 }.count, streakWeeks: streak, totalWeeks: nil)
    }

    /// 継続の期間（開始日の月曜と期限日）。作成日が月曜ならその日、それ以外は次の月曜から暦のMか月
    static func continuationPeriod(createdDay: String, months: Int, calendar: Calendar) -> (start: String, deadline: String)? {
        guard let created = date(createdDay, calendar: calendar) else { return nil }
        let offset = (calendar.component(.weekday, from: created) + 5) % 7
        let startDate = offset == 0 ? created : calendar.date(byAdding: .day, value: 7 - offset, to: created)
        guard let startDate,
              let end = calendar.date(byAdding: .month, value: months, to: startDate),
              let deadline = calendar.date(byAdding: .day, value: -1, to: end) else { return nil }
        return (Workout.dayString(from: startDate, calendar: calendar), Workout.dayString(from: deadline, calendar: calendar))
    }

    private static func continuation(_ goal: GoalSnapshot, sets: [GoalWorkoutSet], today: String, calendar: Calendar) -> GoalProgress {
        let needed = goal.daysPerWeek ?? 1
        guard let start = goal.startDay, let deadline = goal.deadline else {
            return GoalProgress(status: .inProgress, achievedDay: nil, currentScaled: nil, thisWeekDays: nil, achievedWeeks: nil, streakWeeks: nil, totalWeeks: nil)
        }
        let days = workoutDays(sets, for: goal)
        var total = 0
        var achievedWeeks = 0
        // すべての週で達成したときの、最後の週の達成日（N日目の運動日）のうち最も遅い日
        var latestAchievingDay: String?
        var allAchieved = true
        var week = start
        while week <= deadline {
            guard let weekEnd = addingDays(6, to: week, calendar: calendar) else { break }
            let end = min(weekEnd, deadline)
            let weekDays = days.filter { $0 >= week && $0 <= end }.sorted()
            total += 1
            if weekDays.count >= needed {
                achievedWeeks += 1
                let day = weekDays[needed - 1]
                if latestAchievingDay.map({ day > $0 }) ?? true { latestAchievingDay = day }
            } else {
                allAchieved = false
            }
            guard let next = addingDays(7, to: week, calendar: calendar) else { break }
            week = next
        }
        let achievedDay = allAchieved && total > 0 ? latestAchievingDay : nil
        var thisWeekDays: Int?
        if let thisWeek = weekStart(of: today, calendar: calendar), let thisWeekEnd = addingDays(6, to: thisWeek, calendar: calendar),
           thisWeekEnd >= start, thisWeek <= deadline {
            thisWeekDays = count(days, from: max(thisWeek, start), through: min(thisWeekEnd, deadline))
        }
        return GoalProgress(status: status(achievedDay: achievedDay, deadline: deadline, today: today), achievedDay: achievedDay,
                            currentScaled: nil, thisWeekDays: thisWeekDays, achievedWeeks: achievedWeeks, streakWeeks: nil, totalWeeks: total)
    }
}

// MARK: - 保存

/// 目標のフォームの入力（検証済みの値）。種類に関係する値だけを持つ
struct GoalDraft: Equatable {
    var kind: GoalKind
    var deadline: String?
    var exercise: GoalSnapshot.ExerciseTarget?
    var bodyWeightTarget: Int64?
    var bodyWeightDirection: BodyWeightGoalDirection?
    var daysPerWeek: Int?
    var months: Int?
}

enum GoalWritingError: LocalizedError, Equatable {
    case invalidGoal
    case pastDeadline
    case changed
    case unsavedContext

    var errorDescription: String? {
        switch self {
        case .invalidGoal: "目標の内容を確認してください。"
        case .pastDeadline: "期限は今日以降の日付にしてください。"
        case .changed: "目標が確認した後に変更されています。画面を開き直してからもう一度お試しください。変更は保存していません。"
        case .unsavedContext: "未保存の変更があるため、目標を保存できません。画面を開き直してください。"
        }
    }
}

// 目標の保存・削除の入口。照合からsave()までをStoreWriteLockで囲む
@MainActor enum GoalWriting {
    static let allowedDaysPerWeek = 1...7
    static let allowedMonths = 1...24

    /// 目標を作る。latestWeight は作った時点の最新の体重（体重目標の開始時の値として表示する）
    @discardableResult
    static func create(_ draft: GoalDraft, latestWeight: Int64?, in context: ModelContext, calendar: Calendar = .current, now: Date = .now) throws -> Goal {
        let createdDay = Workout.dayString(from: now, calendar: calendar)
        try validate(draft, createdDay: createdDay, today: createdDay)
        return try StoreWriteLock.withLock(for: context) {
            guard !context.hasChanges else { throw GoalWritingError.unsavedContext }
            let goal = Goal(createdAt: now, createdDay: createdDay)
            apply(draft, to: goal, calendar: calendar)
            goal.weightStartScaled = draft.kind == .bodyWeight ? latestWeight : nil
            context.insert(goal)
            try save(context)
            return goal
        }
    }

    /// 目標を編集する。種類と作成日時は変えない。確認した時点から変わっていたら保存しない
    static func update(_ original: GoalSnapshot, with draft: GoalDraft, in context: ModelContext, calendar: Calendar = .current, now: Date = .now) throws {
        guard original.kind == draft.kind else { throw GoalWritingError.invalidGoal }
        let today = Workout.dayString(from: now, calendar: calendar)
        try validate(draft, createdDay: original.createdDay, today: nil)
        // 期限を変えるときだけ、今日以降であることを求める（変えずに他を直すときは、期限切れの目標も直せる）
        if let deadline = draft.deadline, deadline != original.deadline, deadline < today { throw GoalWritingError.pastDeadline }
        try StoreWriteLock.withLock(for: context) {
            guard !context.hasChanges else { throw GoalWritingError.unsavedContext }
            guard let goal = try fetch(original.id, in: context), goal.snapshot == original else { throw GoalWritingError.changed }
            apply(draft, to: goal, calendar: calendar)
            goal.updatedAt = now
            try save(context)
        }
    }

    static func delete(_ target: GoalSnapshot, in context: ModelContext) throws {
        try StoreWriteLock.withLock(for: context) {
            guard !context.hasChanges else { throw GoalWritingError.unsavedContext }
            guard let goal = try fetch(target.id, in: context), goal.snapshot == target else { throw GoalWritingError.changed }
            context.delete(goal)
            try save(context)
        }
    }

    // today を渡したときは、期限が今日以降であることも確かめる（作成時）
    private static func validate(_ draft: GoalDraft, createdDay: String, today: String?) throws {
        switch draft.kind {
        case .exercise:
            guard let exercise = draft.exercise, exercise.target.scaled > 0, draft.deadline != nil else { throw GoalWritingError.invalidGoal }
            if let condition = exercise.condition {
                guard condition.metricID != exercise.target.metricID, condition.scaled >= 0 else { throw GoalWritingError.invalidGoal }
            }
        case .bodyWeight:
            guard let target = draft.bodyWeightTarget, BodyWeightInput.allowedScaledRange.contains(target), target % 10 == 0,
                  draft.bodyWeightDirection != nil, draft.deadline != nil else { throw GoalWritingError.invalidGoal }
        case .frequency:
            guard let days = draft.daysPerWeek, allowedDaysPerWeek.contains(days) else { throw GoalWritingError.invalidGoal }
        case .continuation:
            guard let days = draft.daysPerWeek, allowedDaysPerWeek.contains(days),
                  let months = draft.months, allowedMonths.contains(months) else { throw GoalWritingError.invalidGoal }
        }
        if draft.kind == .exercise || draft.kind == .bodyWeight, let deadline = draft.deadline {
            guard deadline.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { throw GoalWritingError.invalidGoal }
            if let today, deadline < today { throw GoalWritingError.pastDeadline }
            guard deadline >= createdDay else { throw GoalWritingError.pastDeadline }
        }
    }

    private static func apply(_ draft: GoalDraft, to goal: Goal, calendar: Calendar) {
        goal.kindRaw = draft.kind.rawValue
        let exercise = draft.kind == .exercise ? draft.exercise : nil
        goal.exerciseID = exercise?.exerciseID
        goal.exerciseName = exercise?.exerciseName
        goal.metricID = exercise?.target.metricID
        goal.metricName = exercise?.target.name
        goal.metricUnit = exercise?.target.unit
        goal.targetScaled = exercise?.target.scaled
        goal.conditionMetricID = exercise?.condition?.metricID
        goal.conditionMetricName = exercise?.condition?.name
        goal.conditionMetricUnit = exercise?.condition?.unit
        goal.conditionScaled = exercise?.condition?.scaled
        let isWeight = draft.kind == .bodyWeight
        goal.weightTargetScaled = isWeight ? draft.bodyWeightTarget : nil
        goal.weightDirectionRaw = isWeight ? draft.bodyWeightDirection?.rawValue : nil
        goal.daysPerWeek = draft.kind == .frequency || draft.kind == .continuation ? draft.daysPerWeek : nil
        switch draft.kind {
        case .exercise, .bodyWeight:
            goal.deadline = draft.deadline
            goal.months = nil
            goal.startDay = nil
        case .frequency:
            goal.deadline = nil
            goal.months = nil
            goal.startDay = nil
        case .continuation:
            // 期間は作成日から決める（編集で月数を変えても、開始の週は変えない）
            let period = GoalEvaluation.continuationPeriod(createdDay: goal.createdDay, months: draft.months ?? 1, calendar: calendar)
            goal.months = draft.months
            goal.startDay = period?.start
            goal.deadline = period?.deadline
        }
    }

    private static func fetch(_ id: UUID, in context: ModelContext) throws -> Goal? {
        var descriptor = FetchDescriptor<Goal>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private static func save(_ context: ModelContext) throws {
        do {
            try context.save()
        } catch {
            // 保存できなかった変更を残さない（次の保存で意図せず書き込まれないように）
            context.rollback()
            throw error
        }
    }
}

// MARK: - 目標に関係する記録（目標の声かけで送る）

/// 目標の判定に使う記録をまとめたもの。判定と同じく、目標を作った後に入力した記録だけを集める
struct GoalRecordSummary: Encodable, Equatable {
    struct DayValue: Encodable, Equatable {
        let day: String
        let value: String
    }

    /// 種目: 目標の項目の日ごとの最高値（条件付きなら条件を満たすセットだけ）
    let dailyBest: [DayValue]?
    /// 体重: 体重の記録
    let weights: [DayValue]?
    /// 頻度・継続: 運動した日
    let workoutDays: [String]?

    /// 送る件数の上限。新しい日付から数える
    static let maxEntries = 60
}

extension GoalEvaluation {
    static func records(for goal: GoalSnapshot, sets: [GoalWorkoutSet], weights: [GoalWeightEntry]) -> GoalRecordSummary {
        switch goal.kind {
        case .exercise:
            guard let target = goal.exercise else { return GoalRecordSummary(dailyBest: [], weights: nil, workoutDays: nil) }
            var best: [String: Int64] = [:]
            for set in sets where set.createdAt >= goal.createdAt && set.day >= goal.createdDay && set.exerciseID == target.exerciseID {
                guard let value = set.values.first(where: { $0.metricID == target.target.metricID && $0.unit == target.target.unit }) else { continue }
                if let condition = target.condition {
                    guard let conditionValue = set.values.first(where: { $0.metricID == condition.metricID && $0.unit == condition.unit }),
                          conditionValue.scaled >= condition.scaled else { continue }
                }
                best[set.day] = max(best[set.day] ?? value.scaled, value.scaled)
            }
            let days = best.keys.sorted().suffix(GoalRecordSummary.maxEntries)
            return GoalRecordSummary(dailyBest: days.map { .init(day: $0, value: WorkoutAnalysis.formatted(best[$0]!)) }, weights: nil, workoutDays: nil)
        case .bodyWeight:
            let entries = weights.filter { $0.updatedAt >= goal.createdAt && $0.day >= goal.createdDay }.sorted { $0.day < $1.day }
                .suffix(GoalRecordSummary.maxEntries)
            return GoalRecordSummary(dailyBest: nil, weights: entries.map { .init(day: $0.day, value: BodyWeightInput.formatted($0.scaledValue)) }, workoutDays: nil)
        case .frequency, .continuation:
            let days = Set(sets.filter { $0.createdAt >= goal.createdAt && $0.day >= goal.createdDay }.map(\.day)).sorted()
                .suffix(GoalRecordSummary.maxEntries)
            return GoalRecordSummary(dailyBest: nil, weights: nil, workoutDays: Array(days))
        case nil:
            return GoalRecordSummary(dailyBest: nil, weights: nil, workoutDays: nil)
        }
    }
}
