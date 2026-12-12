import Foundation
import Observation
import SwiftData

// AI会話から運動記録を作る基礎部分。
// ここにあるのは「送信用の定義カタログ」「AIの構造化候補の厳格な検証」「確認用draftと承認後の保存」
// 「リクエストIDごとのreviewの一元管理（同一アプリセッション内の二重登録防止）」。
// 未登録の種目は、候補に新しい種目の定義（1つまで）を含めて、記録と一緒に承認・保存できる。
// 新しい種目は確認中どこにも保存せず、承認時に通常V1の保存境界で記録と同じ1回の保存で確定する
// （docs/ja/implementation/ai-conversation-recording.md の設計メモ参照）。

// MARK: - AIへ送る定義カタログ

// 依頼時にAIへ渡す情報。種目名と有効な項目定義と、付けると決めたときだけ直近の運動記録（AIWorkoutProposalLimits.recentWorkoutDays日分）を持つ。
// 直近の記録は、AIが既存の記録の修正・削除を提案するときに、対象をIDで指定するために送る。
// 利用者が入力欄で選んだとき、またはAIが求めて利用者が許可したときだけ付ける。それより前の記録は送らない
struct AIWorkoutCatalog: Encodable, Equatable {
    struct MetricSummary: Encodable, Equatable {
        let id: UUID
        let name: String
        let unit: String
        let allowsDecimal: Bool
        let isRequired: Bool
    }

    struct ExerciseSummary: Encodable, Equatable {
        let id: UUID
        let name: String
        let metrics: [MetricSummary]
        // 送信時点の定義。承認前の比較に使うだけで、送信内容には含めない
        let metricSnapshots: [MetricDefinitionSnapshot]

        private enum CodingKeys: String, CodingKey {
            case id, name, metrics
        }
    }

    // 直近の運動記録。値はMetricValueに保存した時点の名前・単位で送り、未入力の値はvalueを省く
    struct RecentWorkout: Encodable, Equatable {
        struct Value: Encodable, Equatable {
            let id: UUID
            let metricID: UUID
            let name: String
            let unit: String
            let value: String?
        }

        struct SetSummary: Encodable, Equatable {
            let id: UUID
            let order: Int
            let values: [Value]
        }

        struct Record: Encodable, Equatable {
            let id: UUID
            let exerciseID: UUID
            let exerciseName: String
            let sets: [SetSummary]
        }

        let id: UUID
        let day: String
        let records: [Record]
        // 送信時点の記録（値を含む）。承認前の比較に使うだけで、送信内容には含めない
        let snapshot: [WorkoutRecordSnapshot]

        private enum CodingKeys: String, CodingKey {
            case id, day, records
        }
    }

    let exercises: [ExerciseSummary]
    // 直近の記録を付けたか。付けていなければ、AIは記録を求める応答（requestRecentWorkouts）を返せる
    let recentWorkoutsIncluded: Bool
    // 新しい日付が先。量の上限を超える分は古い日付から省く。付けていなければ空
    let recentWorkouts: [RecentWorkout]
    // 量の上限で古い記録を省いたか（AIに、送っていない記録があることを伝える）
    let recentWorkoutsTruncated: Bool

    init(exercises: [ExerciseSummary], recentWorkoutsIncluded: Bool = false, recentWorkouts: [RecentWorkout] = [],
         recentWorkoutsTruncated: Bool = false) {
        self.exercises = exercises
        self.recentWorkoutsIncluded = recentWorkoutsIncluded
        self.recentWorkouts = recentWorkouts
        self.recentWorkoutsTruncated = recentWorkoutsTruncated
    }

    func recentWorkout(id: UUID) -> RecentWorkout? {
        recentWorkouts.first { $0.id == id }
    }

    // 未保存の変更がある context からは作らない（未確定の名前や定義を外部へ送らないため）。
    // now・calendarは依頼時の時刻と暦で、直近の記録の範囲（今日を含むrecentWorkoutDays日）を決めるのに使う。
    // includeRecentWorkouts が false（既定）なら記録を一切読まず、付けない
    @MainActor static func make(in context: ModelContext, now: Date = .now, calendar: Calendar = .current,
                                includeRecentWorkouts: Bool = false) throws -> AIWorkoutCatalog {
        guard !context.hasChanges else { throw AIWorkoutProposalError.unsavedContext }
        // 呼び出し元contextの登録済みモデルは、別contextで保存された変更を反映していないことがある。
        // 送る内容は新しいcontextから読んだ保存済みの定義にする。呼び出し元contextの定義と食い違う種目は承認時に必ず拒否されるが、
        // 黙って外すとAIが「未登録の種目」と誤認するので、外さずにカタログ作成全体を失敗させる（一部だけのカタログは返さない）。
        // 意図的に外すのは、保存済みでアーカイブ済みの種目と、有効な項目が0件の種目だけ
        let storeContext = ModelContext(context.container)
        let all = try storeContext.fetch(FetchDescriptor<Exercise>())
        let idCounts = Dictionary(all.map { ($0.id, 1) }, uniquingKeysWith: +)
        var summaries: [ExerciseSummary] = []
        var hasInconsistentDefinition = false
        var overLimitIDs: [UUID] = []
        var overLimitItems: Set<AIWorkoutProposalLimits.Item> = []
        for exercise in all {
            // 保存済みでアーカイブ済みの種目は、重複や不正な定義があっても送らないので確かめる必要がない
            if exercise.isArchived { continue }
            // 同じIDが複数ある・定義が不正な種目は、どれを送るべきか判断できない
            guard idCounts[exercise.id] == 1, let stored = AIWorkoutDefinitionState(exercise) else {
                hasInconsistentDefinition = true
                continue
            }
            guard !stored.metricSnapshots.isEmpty else { continue }
            // 呼び出し元contextで同じIDがちょうど1件あり、定義（名前・アーカイブ状態・項目）が保存済みと一致すること
            guard let local = try AIWorkoutDefinitionState.uniqueExercise(id: exercise.id, in: context),
                  AIWorkoutDefinitionState(local) == stored else {
                hasInconsistentDefinition = true
                continue
            }
            // 候補の読み込み上限（1セットあたりの値の数・単位のバイト数）を超える種目は、AIが正しく返しても必ず拒否される。
            // かといって黙って外すと、AIが「未登録の種目」と誤認して別の種目を作る提案につながるため、
            // 該当する種目を集めておき、ループの後でカタログ作成全体を失敗させる（一部だけのカタログは返さない）
            var exceeded: Set<AIWorkoutProposalLimits.Item> = []
            if stored.metricSnapshots.count > AIWorkoutProposalLimits.maxValuesPerSet { exceeded.insert(.valuesPerSet) }
            if stored.metricSnapshots.contains(where: { $0.unit.utf8.count > AIWorkoutProposalLimits.maxUnitBytes }) { exceeded.insert(.unitLength) }
            guard exceeded.isEmpty else {
                overLimitIDs.append(exercise.id)
                overLimitItems.formUnion(exceeded)
                continue
            }
            let metrics = stored.metricSnapshots.map {
                MetricSummary(id: $0.id, name: $0.name, unit: $0.unit, allowsDecimal: $0.allowsDecimal, isRequired: $0.isRequired)
            }
            summaries.append(ExerciseSummary(id: exercise.id, name: stored.name, metrics: metrics, metricSnapshots: stored.metricSnapshots))
        }
        // 定義の食い違い・上限超過が1件でもあれば、途中まで作った summaries は捨てて何も返さない。
        // 食い違いを先に報告する（開き直した後の定義でないと、上限超過の判定も確かではないため）
        guard !hasInconsistentDefinition else { throw AIWorkoutProposalError.catalogDefinitionInconsistent }
        guard overLimitIDs.isEmpty else {
            throw AIWorkoutProposalError.catalogExerciseOverLimit(exerciseIDs: overLimitIDs.sorted { $0.uuidString < $1.uuidString }, items: overLimitItems)
        }
        summaries.sort {
            if $0.name == $1.name { return $0.id.uuidString < $1.id.uuidString }
            return $0.name < $1.name
        }
        guard includeRecentWorkouts else { return AIWorkoutCatalog(exercises: summaries) }
        let recent = try recentWorkouts(in: storeContext, now: now, calendar: calendar)
        return AIWorkoutCatalog(exercises: summaries, recentWorkoutsIncluded: true, recentWorkouts: recent.workouts,
                                recentWorkoutsTruncated: recent.truncated)
    }

    // 保存済みの記録から、今日を含む直近recentWorkoutDays日の運動記録を新しい順に集める。
    // 値の数が上限を超える分は、古い運動記録から丸ごと省く（運動記録の途中で切らない）
    @MainActor private static func recentWorkouts(in storeContext: ModelContext, now: Date, calendar inputCalendar: Calendar)
        throws -> (workouts: [RecentWorkout], truncated: Bool) {
        let calendar = AIWorkoutProposalValidation.calendar(from: inputCalendar)
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -(AIWorkoutProposalLimits.recentWorkoutDays - 1), to: today) else {
            return ([], false)
        }
        // "yyyy-MM-dd" は文字列のまま日付順に比べられる
        let startDay = Workout.dayString(from: start, calendar: calendar)
        let todayString = Workout.dayString(from: today, calendar: calendar)
        let workouts = try storeContext.fetch(FetchDescriptor<Workout>())
            .filter { $0.day >= startDay && $0.day <= todayString }
            .sorted { ($0.day, $0.createdAt) > ($1.day, $1.createdAt) }
        var result: [RecentWorkout] = []
        var totalValues = 0
        for workout in workouts {
            let records = workout.records
                .sorted { $0.sortOrder == $1.sortOrder ? $0.id.uuidString < $1.id.uuidString : $0.sortOrder < $1.sortOrder }
                .map { record in
                    RecentWorkout.Record(
                        id: record.id, exerciseID: record.exerciseID, exerciseName: record.exerciseName,
                        sets: record.sets
                            .sorted { $0.sortOrder == $1.sortOrder ? $0.id.uuidString < $1.id.uuidString : $0.sortOrder < $1.sortOrder }
                            .map { set in
                                RecentWorkout.SetSummary(id: set.id, order: set.sortOrder, values: set.values
                                    .sorted { $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name < $1.name }
                                    .map { value in
                                        RecentWorkout.Value(id: value.id, metricID: value.metricID, name: value.name, unit: value.unit,
                                                            value: value.scaledValue.map(WorkoutAnalysis.formatted))
                                    })
                            })
                }
            let count = records.reduce(0) { total, record in record.sets.reduce(total) { $0 + $1.values.count } }
            guard totalValues + count <= AIWorkoutProposalLimits.maxRecentValues else {
                return (result, true)
            }
            totalValues += count
            result.append(RecentWorkout(
                id: workout.id, day: workout.day, records: records,
                snapshot: workout.records.map(WorkoutRecordSnapshot.init).sorted { $0.id.uuidString < $1.id.uuidString }))
        }
        return (result, false)
    }

    func exercise(id: UUID) -> ExerciseSummary? {
        exercises.first { $0.id == id }
    }

    // 送信用JSON。キー順を固定して、同じ定義なら同じ内容になるようにする
    func requestPayloadJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

// MARK: - 候補読み込みの安全上限

// AIの応答は信頼できない入力なので、読み込む大きさに上限を設ける。
// ここの値はメモリ枯渇や巨大な確認画面を防ぐための「実装上の安全上限」で、1日に記録できる量の仕様として
// 決めたものではない（数値の上限などの利用上の仕様は docs/ja/design/design-doc.md で未確定のまま）。
// 各値の根拠:
// - maxValueBytes: MetricInput は千倍した値を Int64 に収めるので、整数部は最大16桁。小数点と小数3桁を足した20バイトを
//   超える文字列は、先頭に0を並べた場合を除いて解釈できない
// - maxEntries / maxSetsPerEntry / maxTotalValues: 生成するdraftの大きさを抑えるための値。
//   20種目×50セット×2項目 = 2,000値 を受け付けられる範囲とし、値の総数は maxTotalValues で別に抑える
//   （各上限を掛け合わせた 20×50×16 = 16,000値 までは許さない）
// - maxValuesPerSet / maxUnitBytes: カタログ作成時にも同じ上限で確かめる。超える種目があれば、その種目を外して送るのではなく
//   カタログ作成全体を明示エラーで止める（外すとAIが未登録と誤認し、別種目の作成につながりうるため）
// - maxResponseBytes: 上の上限いっぱいの候補を、整形（インデント）や \uXXXX エスケープ付きで書いても収まる大きさ。
//   そのような候補はおよそ0.7MB以下なので、余裕を持たせて1MiBとする（テストで上限いっぱいの候補が収まることを確かめている）
enum AIWorkoutProposalLimits {
    // どの上限を超えたか。AIの出力内容そのものはエラーに含めない
    // （Hashable はカタログ作成エラーで Set にまとめるため）
    enum Item: Hashable {
        case responseSize
        case entries
        case setsPerEntry
        case valuesPerSet
        case totalValues
        case valueLength
        case unitLength
        case nameLength
        case newExerciseMetrics

        // 画面に出す上限の名前。起動時に決めた表示言語を使う
        var label: String { label(localizer: L10n.current) }

        // テストで言語を固定できるよう、Localizerを受け取る版
        func label(localizer: Localizer) -> String {
            switch self {
            case .responseSize: localizer.string("workoutProposal.limitItem.responseSize")
            case .entries: localizer.string("workoutProposal.limitItem.entries")
            case .setsPerEntry: localizer.string("workoutProposal.limitItem.setsPerEntry")
            case .valuesPerSet: localizer.string("workoutProposal.limitItem.valuesPerSet")
            case .totalValues: localizer.string("workoutProposal.limitItem.totalValues")
            case .valueLength: localizer.string("workoutProposal.limitItem.valueLength")
            case .unitLength: localizer.string("workoutProposal.limitItem.unitLength")
            case .nameLength: localizer.string("workoutProposal.limitItem.nameLength")
            case .newExerciseMetrics: localizer.string("workoutProposal.limitItem.newExerciseMetrics")
            }
        }
    }

    static let maxResponseBytes = 1_048_576
    static let maxEntries = 20
    static let maxSetsPerEntry = 50
    static let maxValuesPerSet = 16
    static let maxTotalValues = 2_000
    static let maxValueBytes = 20
    static let maxUnitBytes = 64
    // 新しい種目の名前・項目名の長さ（UTF-8バイト数）。実装上の安全上限
    static let maxNameBytes = 100
    // 新しい種目の項目数。1セットあたりの値の数の上限と同じにする（超えると記録できないため）
    static let maxNewExerciseMetrics = maxValuesPerSet
    // AIへ送る直近の運動記録の日数（今日を含む）。利用者と合意した範囲
    static let recentWorkoutDays = 14
    // AIへ送る直近の運動記録の値の総数。送信量を抑えるための実装上の安全上限（超える分は古い記録から省く）
    static let maxRecentValues = 1_000
    // 1回の編集の提案で修正できる値の数・追加できるセットの数（読み込みの安全上限）
    static let maxValueChanges = maxTotalValues
    static let maxAddedSets = maxSetsPerEntry
}

// MARK: - AIの構造化候補

// AIが返す記録候補。表示用の文章とは別に受け取り、知らないフィールドがあれば読み込み自体を失敗させる。
// 配列の要素数と文字列の長さは AIWorkoutProposalLimits の上限を超えた時点で読み込みをやめる
struct AIWorkoutProposal: Decodable, Equatable {
    static let createWorkoutKind = "createWorkout"
    // 既存の運動記録の変更（直近の記録としてAIへ送ったものだけが対象）
    static let editWorkoutKind = "editWorkout"
    static let deleteSetKind = "deleteSet"
    static let deleteExerciseRecordKind = "deleteExerciseRecord"
    static let deleteWorkoutKind = "deleteWorkout"

    // 候補に含める新しい種目の定義（1つまで）。名前・項目は表示と保存にそのまま使うので、ここでは形と長さだけを確かめ、
    // 内容（空欄・重複・既存の種目との重なり）は検証(makeReview)で確かめる
    struct NewExercise: Decodable, Equatable {
        struct Metric: Decodable, Equatable {
            let name: String
            let unit: String
            let allowsDecimal: Bool
            let isRequired: Bool

            init(from decoder: Decoder) throws {
                try decoder.rejectUnknownKeys(allowed: ["name", "unit", "allowsDecimal", "isRequired"])
                let container = try decoder.container(keyedBy: CodingKeys.self)
                name = try container.decode(String.self, forKey: .name)
                unit = try container.decode(String.self, forKey: .unit)
                allowsDecimal = try container.decode(Bool.self, forKey: .allowsDecimal)
                isRequired = try container.decode(Bool.self, forKey: .isRequired)
                guard name.utf8.count <= AIWorkoutProposalLimits.maxNameBytes else { throw AIWorkoutProposalError.limitExceeded(.nameLength) }
                guard unit.utf8.count <= AIWorkoutProposalLimits.maxUnitBytes else { throw AIWorkoutProposalError.limitExceeded(.unitLength) }
            }

            private enum CodingKeys: String, CodingKey {
                case name, unit, allowsDecimal, isRequired
            }
        }

        let name: String
        let metrics: [Metric]

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: ["name", "metrics"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            guard name.utf8.count <= AIWorkoutProposalLimits.maxNameBytes else { throw AIWorkoutProposalError.limitExceeded(.nameLength) }
            metrics = try container.decodeArray(Metric.self, forKey: .metrics, limit: AIWorkoutProposalLimits.maxNewExerciseMetrics, item: .newExerciseMetrics)
        }

        private enum CodingKeys: String, CodingKey {
            case name, metrics
        }
    }

    // 記録する種目は、登録済みの種目のID（exerciseID）か、候補の新しい種目（useNewExercise: true）のどちらか一方で指定する
    struct Entry: Decodable, Equatable {
        let exerciseID: UUID?
        let usesNewExercise: Bool
        let sets: [SetProposal]

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: ["exerciseID", "useNewExercise", "sets"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            exerciseID = try container.decodeIfPresent(UUID.self, forKey: .exerciseID)
            // falseを明示した場合も「新しい種目を使わない」指定として扱わず、曖昧な形として拒否する
            let useNewExercise = try container.decodeIfPresent(Bool.self, forKey: .useNewExercise)
            guard useNewExercise != false else { throw AIWorkoutProposalError.malformed }
            usesNewExercise = useNewExercise == true
            guard (exerciseID != nil) != usesNewExercise else { throw AIWorkoutProposalError.malformed }
            sets = try container.decodeArray(SetProposal.self, forKey: .sets, limit: AIWorkoutProposalLimits.maxSetsPerEntry, item: .setsPerEntry)
        }

        private enum CodingKeys: String, CodingKey {
            case exerciseID, useNewExercise, sets
        }
    }

    struct SetProposal: Decodable, Equatable {
        let values: [Value]

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: ["values"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            values = try container.decodeArray(Value.self, forKey: .values, limit: AIWorkoutProposalLimits.maxValuesPerSet, item: .valuesPerSet)
        }

        private enum CodingKeys: String, CodingKey {
            case values
        }
    }

    // 値は現行フォームと同じく文字列で受け取り、MetricInputで検証する。
    // 単位はAIが発言から読み取ったものを返してもらい、項目の単位と一致するか確かめる（自動換算はしない）。
    // 項目は、登録済みの種目なら項目のID（metricID）、新しい種目なら定義の何番目か（newMetricIndex、0から）のどちらか一方で指定する
    struct Value: Decodable, Equatable {
        let metricID: UUID?
        let newMetricIndex: Int?
        let value: String
        let unit: String

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: ["metricID", "newMetricIndex", "value", "unit"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            metricID = try container.decodeIfPresent(UUID.self, forKey: .metricID)
            newMetricIndex = try container.decodeIfPresent(Int.self, forKey: .newMetricIndex)
            guard (metricID != nil) != (newMetricIndex != nil) else { throw AIWorkoutProposalError.malformed }
            value = try container.decode(String.self, forKey: .value)
            unit = try container.decode(String.self, forKey: .unit)
            // 長さはUTF-8のバイト数で数える（文字数より実際のメモリ量に近く、エスケープの有無にも左右されない）
            guard value.utf8.count <= AIWorkoutProposalLimits.maxValueBytes else { throw AIWorkoutProposalError.limitExceeded(.valueLength) }
            guard unit.utf8.count <= AIWorkoutProposalLimits.maxUnitBytes else { throw AIWorkoutProposalError.limitExceeded(.unitLength) }
        }

        private enum CodingKeys: String, CodingKey {
            case metricID, newMetricIndex, value, unit
        }
    }

    // 既存の値の修正。valueIDは直近の記録として送った値のID。単位は値の単位と一致するか確かめる（換算しない）
    struct ValueChange: Decodable, Equatable {
        let valueID: UUID
        let value: String
        let unit: String

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: ["valueID", "value", "unit"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            valueID = try container.decode(UUID.self, forKey: .valueID)
            value = try container.decode(String.self, forKey: .value)
            unit = try container.decode(String.self, forKey: .unit)
            guard value.utf8.count <= AIWorkoutProposalLimits.maxValueBytes else { throw AIWorkoutProposalError.limitExceeded(.valueLength) }
            guard unit.utf8.count <= AIWorkoutProposalLimits.maxUnitBytes else { throw AIWorkoutProposalError.limitExceeded(.unitLength) }
        }

        private enum CodingKeys: String, CodingKey {
            case valueID, value, unit
        }
    }

    // 既存の種目記録へのセットの追加。値は登録済みの種目と同じく metricID で指定する
    struct AddedSet: Decodable, Equatable {
        let recordID: UUID
        let values: [Value]

        init(from decoder: Decoder) throws {
            try decoder.rejectUnknownKeys(allowed: ["recordID", "values"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            recordID = try container.decode(UUID.self, forKey: .recordID)
            values = try container.decodeArray(Value.self, forKey: .values, limit: AIWorkoutProposalLimits.maxValuesPerSet, item: .valuesPerSet)
        }

        private enum CodingKeys: String, CodingKey {
            case recordID, values
        }
    }

    // 1つの運動記録の中の、値の修正・セットの追加・日付の変更。どれも省略できるが、1つも無ければ検証で拒否する
    struct Edit: Equatable {
        let workoutID: UUID
        let newDay: String?
        let valueChanges: [ValueChange]
        let addedSets: [AddedSet]
    }

    // 削除の対象。どれも、直近の記録として送った運動記録のIDと組で指定する
    enum Deletion: Equatable {
        case set(workoutID: UUID, setID: UUID)
        case record(workoutID: UUID, recordID: UUID)
        case workout(workoutID: UUID)
    }

    let kind: String
    // 以下3つは記録の作成(createWorkout)のときだけ使う。それ以外では空
    let day: String
    let newExercise: NewExercise?
    let entries: [Entry]
    // 既存の運動記録の変更のときだけ使う
    let edit: Edit?
    let deletion: Deletion?

    init(from decoder: Decoder) throws {
        // 種類ごとに受け付けるキーが違うので、先に kind だけを読む
        let kindContainer = try decoder.container(keyedBy: AnyCodingKey.self)
        let kind = try kindContainer.decode(String.self, forKey: AnyCodingKey(stringValue: "kind"))
        self.kind = kind
        switch kind {
        case Self.editWorkoutKind:
            try decoder.rejectUnknownKeys(allowed: ["kind", "workoutID", "newDay", "valueChanges", "addedSets"])
            let container = try decoder.container(keyedBy: ChangeKeys.self)
            let valueChanges = container.contains(.valueChanges)
                ? try container.decodeArray(ValueChange.self, forKey: .valueChanges, limit: AIWorkoutProposalLimits.maxValueChanges, item: .totalValues)
                : []
            let addedSets = container.contains(.addedSets)
                ? try container.decodeArray(AddedSet.self, forKey: .addedSets, limit: AIWorkoutProposalLimits.maxAddedSets, item: .setsPerEntry)
                : []
            let totalValues = addedSets.reduce(valueChanges.count) { $0 + $1.values.count }
            guard totalValues <= AIWorkoutProposalLimits.maxTotalValues else { throw AIWorkoutProposalError.limitExceeded(.totalValues) }
            edit = Edit(workoutID: try container.decode(UUID.self, forKey: .workoutID),
                        newDay: try container.decodeIfPresent(String.self, forKey: .newDay),
                        valueChanges: valueChanges, addedSets: addedSets)
            deletion = nil
        case Self.deleteSetKind:
            try decoder.rejectUnknownKeys(allowed: ["kind", "workoutID", "setID"])
            let container = try decoder.container(keyedBy: ChangeKeys.self)
            deletion = .set(workoutID: try container.decode(UUID.self, forKey: .workoutID), setID: try container.decode(UUID.self, forKey: .setID))
            edit = nil
        case Self.deleteExerciseRecordKind:
            try decoder.rejectUnknownKeys(allowed: ["kind", "workoutID", "recordID"])
            let container = try decoder.container(keyedBy: ChangeKeys.self)
            deletion = .record(workoutID: try container.decode(UUID.self, forKey: .workoutID),
                               recordID: try container.decode(UUID.self, forKey: .recordID))
            edit = nil
        case Self.deleteWorkoutKind:
            try decoder.rejectUnknownKeys(allowed: ["kind", "workoutID"])
            let container = try decoder.container(keyedBy: ChangeKeys.self)
            deletion = .workout(workoutID: try container.decode(UUID.self, forKey: .workoutID))
            edit = nil
        default:
            // 記録の作成。知らない kind もこの形で読み、検証(makeReview)で unsupportedKind として拒否する
            try decoder.rejectUnknownKeys(allowed: ["kind", "day", "newExercise", "entries"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            day = try container.decode(String.self, forKey: .day)
            newExercise = try container.decodeIfPresent(NewExercise.self, forKey: .newExercise)
            entries = try container.decodeArray(Entry.self, forKey: .entries, limit: AIWorkoutProposalLimits.maxEntries, item: .entries)
            // 各配列の上限内でも、掛け合わせると大きくなるので値の総数を別に確かめる
            let totalValues = entries.reduce(0) { total, entry in entry.sets.reduce(total) { $0 + $1.values.count } }
            guard totalValues <= AIWorkoutProposalLimits.maxTotalValues else { throw AIWorkoutProposalError.limitExceeded(.totalValues) }
            edit = nil
            deletion = nil
            return
        }
        day = ""
        newExercise = nil
        entries = []
    }

    private enum CodingKeys: String, CodingKey {
        case kind, day, newExercise, entries
    }

    private enum ChangeKeys: String, CodingKey {
        case workoutID, newDay, valueChanges, addedSets, setID, recordID
    }

    // 型の不一致・必須キーの欠落・未知のキーはすべて malformed にまとめる。
    // AIの出力内容をエラーメッセージやログへ流さないため、元のDecodingErrorは返さない。
    // 上限超過だけはどの上限かを区別して返す（内容は含めない）。依頼を分ければやり直せるため
    static func decode(from data: Data) throws -> AIWorkoutProposal {
        // JSONの解析は全体を一度に読み込むので、解析を始める前に大きさを確かめる
        guard data.count <= AIWorkoutProposalLimits.maxResponseBytes else { throw AIWorkoutProposalError.limitExceeded(.responseSize) }
        do {
            return try JSONDecoder().decode(AIWorkoutProposal.self, from: data)
        } catch let error as AIWorkoutProposalError {
            throw error
        } catch {
            throw AIWorkoutProposalError.malformed
        }
    }
}

private extension KeyedDecodingContainer {
    // 要素数の上限つきで配列を読む。上限を超える配列は、要素を構造体に変換する前に拒否する
    func decodeArray<T: Decodable>(_ type: T.Type, forKey key: Key, limit: Int, item: AIWorkoutProposalLimits.Item) throws -> [T] {
        var container = try nestedUnkeyedContainer(forKey: key)
        if let count = container.count, count > limit { throw AIWorkoutProposalError.limitExceeded(item) }
        var elements: [T] = []
        // count が分からない場合に備えて、読みながらも数を確かめる
        while !container.isAtEnd {
            guard elements.count < limit else { throw AIWorkoutProposalError.limitExceeded(item) }
            elements.append(try container.decode(T.self))
        }
        return elements
    }
}

// 任意の文字列キーでcontainerを開き、許可したキー以外が含まれていないか調べるためのキー型
private struct AnyCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        return nil
    }
}

private extension Decoder {
    func rejectUnknownKeys(allowed: Set<String>) throws {
        let container = try container(keyedBy: AnyCodingKey.self)
        guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: codingPath, debugDescription: "unknown key"))
        }
    }
}

// MARK: - 定義の比較

// カタログ作成・候補検証で、種目の定義を context ごとに比べるための値。
// 項目IDの重複や他の種目に属する項目を持つ種目は整合性を判断できないので、作れない(nil)ようにしている
private struct AIWorkoutDefinitionState: Equatable {
    let name: String
    let isArchived: Bool
    let metricSnapshots: [MetricDefinitionSnapshot]

    @MainActor init?(_ exercise: Exercise) {
        let metricIDs = exercise.metrics.map(\.id)
        guard Set(metricIDs).count == metricIDs.count,
              exercise.metrics.allSatisfy({ $0.exercise?.id == exercise.id }) else { return nil }
        name = exercise.name
        isArchived = exercise.isArchived
        metricSnapshots = WorkoutEntryDraft(exercise: exercise).metricSnapshots
    }

    // 同じIDの種目がちょうど1件あるときだけ返す（0件は削除済み、2件以上は整合性を判断できない）
    @MainActor static func uniqueExercise(id: UUID, in context: ModelContext) throws -> Exercise? {
        let matches = try context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == id }))
        return matches.count == 1 ? matches.first : nil
    }
}

// MARK: - 検証

@MainActor enum AIWorkoutProposalValidation {
    // 候補を検証し、確認画面に出すためのdraftを作る。この段階では context に何も挿入・保存しない。
    // catalog はAIへ送ったものを渡す。送っていない種目や、送信後に定義が変わった種目は保存対象にしない。
    // fileprivate にして、このファイルの外（UI・@testable import したテストを含む）からは呼べないようにしている。
    // 外からreviewを得る経路を AIWorkoutProposalCoordinator.review(for:...) だけにし、同じ応答から別々のreviewを作らせないため
    fileprivate static func makeReview(for proposal: AIWorkoutProposal, catalog: AIWorkoutCatalog, in context: ModelContext, calendar inputCalendar: Calendar = .current, now: Date = .now) throws -> AIWorkoutProposalReview {
        // 候補の "yyyy-MM-dd" は既存画面(MainView)と同じグレゴリオ暦の日付として扱う。
        // 入力calendarからはタイムゾーンだけを引き継ぎ、暦の種類（仏暦など）は使わない。
        // 日付の解釈・未来日判定・reviewの表示と保存をすべてこの1つの暦で行い、食い違いを防ぐ
        let calendar = AIWorkoutProposalValidation.calendar(from: inputCalendar)
        guard !context.hasChanges else { throw AIWorkoutProposalError.unsavedContext }
        // 既存の運動記録の変更（編集・削除）は、送った直近の記録だけを対象に別の検証を行う
        if let edit = proposal.edit {
            return try makeEditReview(edit, catalog: catalog, in: context, calendar: calendar, now: now)
        }
        if let deletion = proposal.deletion {
            return try makeDeletionReview(deletion, catalog: catalog, in: context, calendar: calendar)
        }
        guard proposal.kind == AIWorkoutProposal.createWorkoutKind else { throw AIWorkoutProposalError.unsupportedKind }
        guard let day = date(from: proposal.day, calendar: calendar) else { throw AIWorkoutProposalError.invalidDay }
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) else { throw AIWorkoutProposalError.futureDay }
        guard !proposal.entries.isEmpty else { throw AIWorkoutProposalError.emptyEntries }
        let existingIDs = proposal.entries.compactMap(\.exerciseID)
        guard Set(existingIDs).count == existingIDs.count else { throw AIWorkoutProposalError.duplicateExercise }
        // 新しい種目は、定義があるときにちょうど1つの記録から使われる（定義だけ・指定だけは対応が取れない）
        let newExerciseUses = proposal.entries.filter(\.usesNewExercise).count
        guard (proposal.newExercise == nil && newExerciseUses == 0) || (proposal.newExercise != nil && newExerciseUses == 1) else {
            throw AIWorkoutProposalError.newExerciseMismatch
        }

        // 呼び出し元contextの登録済みモデルは、別contextで保存された変更（アーカイブ・名前・項目定義・削除）を
        // 反映していないことがある。保存済みの定義は新しいcontextから読み、呼び出し元contextの定義とも突き合わせる
        // （V1保存境界と同じ二重確認。どちらか一方だけでは古い定義を見逃す）
        let storeContext = ModelContext(context.container)
        let newExercise = try proposal.newExercise.map { try newExerciseDefinition(from: $0, storeContext: storeContext, context: context) }
        var drafts: [WorkoutEntryDraft] = []
        for entry in proposal.entries {
            var draft: WorkoutEntryDraft
            if entry.usesNewExercise, let newExercise {
                // 確認用draftは、どのcontextにも挿入しないモデルから作る（保存は承認時に定義から作り直す）
                draft = WorkoutEntryDraft(exercise: newExercise.makeModel())
            } else if let exerciseID = entry.exerciseID {
                guard let sent = catalog.exercise(id: exerciseID) else { throw AIWorkoutProposalError.unknownExercise }
                guard let storedExercise = try AIWorkoutDefinitionState.uniqueExercise(id: exerciseID, in: storeContext),
                      let stored = AIWorkoutDefinitionState(storedExercise),
                      let live = try AIWorkoutDefinitionState.uniqueExercise(id: exerciseID, in: context),
                      AIWorkoutDefinitionState(live) == stored,
                      !stored.isArchived, stored.name == sent.name, stored.metricSnapshots == sent.metricSnapshots else {
                    throw AIWorkoutProposalError.staleDefinition
                }
                // draftは保存時に使う呼び出し元contextのモデルから作る（定義は上で保存済みの定義と一致を確認済み）
                draft = WorkoutEntryDraft(exercise: live)
            } else {
                throw AIWorkoutProposalError.newExerciseMismatch
            }
            guard !entry.sets.isEmpty else { throw AIWorkoutProposalError.emptySets }

            // 項目IDの重複はAIWorkoutDefinitionStateで除外済み（新しい種目はIDを新しく発行する）ので、uniqueKeysWithValuesでも落ちない
            let metricsByID = Dictionary(uniqueKeysWithValues: draft.metricSnapshots.map { ($0.id, $0) })
            // 新しい種目の項目は、定義の順番（newMetricIndex）で指す。draftの項目は定義の順番どおりに並ぶ
            let newMetricIDs = entry.usesNewExercise ? (newExercise?.metrics.map(\.id) ?? []) : []
            var sets: [WorkoutSetDraft] = []
            for set in entry.sets {
                var values: [UUID: String] = [:]
                for value in set.values {
                    // 登録済みの種目ではmetricIDだけ、新しい種目ではnewMetricIndexだけを受け付ける
                    let metricID: UUID
                    if entry.usesNewExercise {
                        guard value.metricID == nil, let index = value.newMetricIndex, newMetricIDs.indices.contains(index) else {
                            throw AIWorkoutProposalError.unknownMetric
                        }
                        metricID = newMetricIDs[index]
                    } else {
                        guard value.newMetricIndex == nil, let id = value.metricID else { throw AIWorkoutProposalError.unknownMetric }
                        metricID = id
                    }
                    guard let metric = metricsByID[metricID] else { throw AIWorkoutProposalError.unknownMetric }
                    guard values[metricID] == nil else { throw AIWorkoutProposalError.duplicateMetric }
                    guard value.unit == metric.unit else { throw AIWorkoutProposalError.unitMismatch }
                    // 前後の空白も含めて受け付けない。MetricInputは空白を取り除いてから解釈するため、ここで先に弾く
                    guard value.value == value.value.trimmingCharacters(in: .whitespacesAndNewlines),
                          MetricInput.parse(value.value, allowsDecimal: metric.allowsDecimal) != nil else {
                        throw AIWorkoutProposalError.invalidValue
                    }
                    values[metricID] = value.value
                }
                // 任意項目は省略を許し、nilのまま保存する（0とは区別する）
                guard draft.metricSnapshots.allSatisfy({ !$0.isRequired || values[$0.id] != nil }) else {
                    throw AIWorkoutProposalError.missingRequiredValue
                }
                sets.append(WorkoutSetDraft(values: values))
            }
            draft.sets = sets
            drafts.append(draft)
        }

        // 通常フォームと同じ検証にも通しておく（ここで失敗するなら上の検証との食い違いなので保存させない）
        guard case .success = WorkoutSetDraftEditing.validatedEntries(drafts) else { throw AIWorkoutProposalError.invalidValue }
        // 検証に使ったcontextのcontainerをreviewに結び付け、承認はそのcontainerのcontextでだけ受け付ける
        return AIWorkoutProposalReview(day: day, entries: drafts, calendar: calendar, container: context.container,
                                       newExercise: newExercise)
    }

    // MARK: 既存の運動記録の変更

    // 送った直近の記録の運動記録を、呼び出し元contextのモデルで返す。
    // 保存済み（新しいcontext）と呼び出し元contextの両方で、日付と記録（値を含む）が送信時のスナップショットと一致すること。
    // 送っていない運動記録は unknownWorkout、送信後に変わった・消えたものは staleRecord で拒否する
    private static func liveRecentWorkout(_ workoutID: UUID, catalog: AIWorkoutCatalog, storeContext: ModelContext,
                                          context: ModelContext) throws -> Workout {
        guard let sent = catalog.recentWorkout(id: workoutID) else { throw AIWorkoutProposalError.unknownWorkout }
        let descriptor = FetchDescriptor<Workout>(predicate: #Predicate { $0.id == workoutID })
        let stored = try storeContext.fetch(descriptor)
        let local = try context.fetch(descriptor)
        func snapshot(_ workout: Workout) -> [WorkoutRecordSnapshot] {
            workout.records.map(WorkoutRecordSnapshot.init).sorted { $0.id.uuidString < $1.id.uuidString }
        }
        guard stored.count == 1, let storedWorkout = stored.first, local.count == 1, let localWorkout = local.first,
              storedWorkout.day == sent.day, localWorkout.day == sent.day,
              snapshot(storedWorkout) == sent.snapshot, snapshot(localWorkout) == sent.snapshot else {
            throw AIWorkoutProposalError.staleRecord
        }
        return localWorkout
    }

    // 値の修正・セットの追加・日付の変更を検証し、確認用の計画にする。この段階では何も変更・保存しない
    private static func makeEditReview(_ edit: AIWorkoutProposal.Edit, catalog: AIWorkoutCatalog, in context: ModelContext,
                                       calendar: Calendar, now: Date) throws -> AIWorkoutProposalReview {
        let storeContext = ModelContext(context.container)
        let workout = try liveRecentWorkout(edit.workoutID, catalog: catalog, storeContext: storeContext, context: context)
        guard let originalDay = date(from: workout.day, calendar: calendar) else { throw AIWorkoutProposalError.staleRecord }

        var newDay: Date?
        if let text = edit.newDay {
            guard let day = date(from: text, calendar: calendar) else { throw AIWorkoutProposalError.invalidDay }
            guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) else { throw AIWorkoutProposalError.futureDay }
            // 今と同じ日付なら変更なしとして扱う
            if text != workout.day { newDay = day }
        }

        // 値の修正。保存済みの値のスナップショット（名前・単位・形式）をdraftにし、修正後の文字列だけを入れる
        let storedDrafts = Dictionary(grouping: WorkoutValueEditing.drafts(for: workout), by: \.valueID)
        var seenValueIDs = Set<UUID>()
        var valueChanges: [AIWorkoutEditPlan.ValueChange] = []
        for change in edit.valueChanges {
            guard seenValueIDs.insert(change.valueID).inserted else { throw AIWorkoutProposalError.duplicateValueChange }
            guard let matches = storedDrafts[change.valueID], matches.count == 1, var draft = matches.first else {
                throw AIWorkoutProposalError.unknownRecordTarget
            }
            guard change.unit == draft.unit else { throw AIWorkoutProposalError.unitMismatch }
            guard isValidValueText(change.value, allowsDecimal: draft.allowsDecimal) else { throw AIWorkoutProposalError.invalidValue }
            let previous = draft.text
            draft.text = change.value
            valueChanges.append(AIWorkoutEditPlan.ValueChange(draft: draft, previousText: previous))
        }

        // セットの追加。追加先の種目は、送ったカタログにあり（アーカイブしていない）、定義が送信時から変わっていないこと
        var addedSets: [AIWorkoutEditPlan.AddedSet] = []
        var nextOrders: [UUID: Int] = [:]
        for added in edit.addedSets {
            let records = workout.records.filter { $0.id == added.recordID }
            guard records.count == 1, let record = records.first else { throw AIWorkoutProposalError.unknownRecordTarget }
            guard let sent = catalog.exercise(id: record.exerciseID) else { throw AIWorkoutProposalError.exerciseUnavailableForAddition }
            guard let storedExercise = try AIWorkoutDefinitionState.uniqueExercise(id: record.exerciseID, in: storeContext),
                  let stored = AIWorkoutDefinitionState(storedExercise),
                  let live = try AIWorkoutDefinitionState.uniqueExercise(id: record.exerciseID, in: context),
                  AIWorkoutDefinitionState(live) == stored,
                  !stored.isArchived, stored.name == sent.name, stored.metricSnapshots == sent.metricSnapshots else {
                throw AIWorkoutProposalError.staleDefinition
            }
            guard var draft = WorkoutValueEditing.appendSetDraft(for: record, exercise: live), !draft.metrics.isEmpty else {
                throw AIWorkoutProposalError.exerciseUnavailableForAddition
            }
            guard !added.values.isEmpty else { throw AIWorkoutProposalError.emptySets }
            // 項目IDの重複はAIWorkoutDefinitionStateで除外済みなので、uniqueKeysWithValuesでも落ちない
            let metricsByID = Dictionary(uniqueKeysWithValues: draft.metrics.map { ($0.id, $0) })
            var values: [UUID: String] = [:]
            for value in added.values {
                guard value.newMetricIndex == nil, let metricID = value.metricID, let metric = metricsByID[metricID] else {
                    throw AIWorkoutProposalError.unknownMetric
                }
                guard values[metricID] == nil else { throw AIWorkoutProposalError.duplicateMetric }
                guard value.unit == metric.unit else { throw AIWorkoutProposalError.unitMismatch }
                guard isValidValueText(value.value, allowsDecimal: metric.allowsDecimal) else { throw AIWorkoutProposalError.invalidValue }
                values[metricID] = value.value
            }
            // 任意項目は省略を許し、nilのまま保存する（0とは区別する）
            guard draft.metrics.allSatisfy({ !$0.isRequired || values[$0.id] != nil }) else {
                throw AIWorkoutProposalError.missingRequiredValue
            }
            draft.values = values
            // 保存時と同じ規則で番号を決める（その種目記録の最大の番号の次から、追加した順に）
            let base = nextOrders[record.id] ?? record.sets.map(\.sortOrder).max() ?? 0
            let (order, overflow) = base.addingReportingOverflow(1)
            guard !overflow else { throw AIWorkoutProposalError.invalidValue }
            nextOrders[record.id] = order
            addedSets.append(AIWorkoutEditPlan.AddedSet(draft: draft, setOrder: order))
        }

        guard !valueChanges.isEmpty || !addedSets.isEmpty || newDay != nil else { throw AIWorkoutProposalError.emptyChange }
        // 通常の編集画面と同じ検証にも通しておく（ここで失敗するなら上の検証との食い違いなので保存させない）
        guard case .success = WorkoutValueEditing.validatedValues(from: valueChanges.map(\.draft)) else {
            throw AIWorkoutProposalError.invalidValue
        }
        let plan = AIWorkoutEditPlan(workoutID: workout.id, baseline: WorkoutAdditionBaseline(workout), originalDay: originalDay,
                                     newDay: newDay, valueChanges: valueChanges, addedSets: addedSets)
        return AIWorkoutProposalReview(day: newDay ?? originalDay, entries: [], calendar: calendar, container: context.container,
                                       change: .edit(plan))
    }

    // 削除の対象を確かめ、通常画面と同じ削除の対象（確認時点の記録のスナップショット）にする。この段階では何も削除しない
    private static func makeDeletionReview(_ deletion: AIWorkoutProposal.Deletion, catalog: AIWorkoutCatalog, in context: ModelContext,
                                           calendar: Calendar) throws -> AIWorkoutProposalReview {
        let storeContext = ModelContext(context.container)
        let change: AIWorkoutRecordChange
        let workout: Workout
        switch deletion {
        case let .workout(workoutID):
            workout = try liveRecentWorkout(workoutID, catalog: catalog, storeContext: storeContext, context: context)
            do {
                change = .deleteWorkout(try WorkoutDeletion.captureTarget(workout: workout, in: context))
            } catch is WorkoutSetDeletionError {
                throw AIWorkoutProposalError.staleRecord
            }
        case let .record(workoutID, recordID):
            workout = try liveRecentWorkout(workoutID, catalog: catalog, storeContext: storeContext, context: context)
            let records = workout.records.filter { $0.id == recordID }
            guard records.count == 1, let record = records.first else { throw AIWorkoutProposalError.unknownRecordTarget }
            change = .deleteRecord(WorkoutRecordDeletionTarget(workout: workout, record: record))
        case let .set(workoutID, setID):
            workout = try liveRecentWorkout(workoutID, catalog: catalog, storeContext: storeContext, context: context)
            let records = workout.records.filter { $0.sets.contains { $0.id == setID } }
            guard records.count == 1, let record = records.first else { throw AIWorkoutProposalError.unknownRecordTarget }
            let sets = record.sets.filter { $0.id == setID }
            guard sets.count == 1, let set = sets.first else { throw AIWorkoutProposalError.unknownRecordTarget }
            change = .deleteSet(WorkoutSetDeletionTarget(workout: workout, record: record, set: set))
        }
        guard let day = date(from: workout.day, calendar: calendar) else { throw AIWorkoutProposalError.staleRecord }
        return AIWorkoutProposalReview(day: day, entries: [], calendar: calendar, container: context.container, change: change)
    }

    // 前後の空白を含まず、項目の形式（整数・小数第3位まで）で0以上の数値として読めること
    private static func isValidValueText(_ text: String, allowsDecimal: Bool) -> Bool {
        text == text.trimmingCharacters(in: .whitespacesAndNewlines) && MetricInput.parse(text, allowsDecimal: allowsDecimal) != nil
    }

    // 新しい種目の定義を、手動の種目作成（ExerciseForm）と同じ規則で確かめ、IDを発行した値型の定義にする。
    // 名前は、保存済み・呼び出し元contextのどちらかに同じ名前の種目（アーカイブ済みを含む）があれば拒否する
    private static func newExerciseDefinition(from proposed: AIWorkoutProposal.NewExercise, storeContext: ModelContext,
                                              context: ModelContext) throws -> NewExerciseDefinition {
        guard isCleanText(proposed.name), !proposed.metrics.isEmpty,
              proposed.metrics.allSatisfy({ isCleanText($0.name) && isCleanText($0.unit) }),
              Set(proposed.metrics.map { $0.name.lowercased() }).count == proposed.metrics.count else {
            throw AIWorkoutProposalError.invalidNewExercise
        }
        let existing = try storeContext.fetch(FetchDescriptor<Exercise>()) + context.fetch(FetchDescriptor<Exercise>())
        let key = NewExerciseDefinition.nameKey(proposed.name)
        guard !existing.contains(where: { NewExerciseDefinition.nameKey($0.name) == key }) else {
            throw AIWorkoutProposalError.newExerciseNameExists
        }
        let metrics = proposed.metrics.enumerated().map { index, metric in
            NewExerciseDefinition.Metric(id: UUID(), name: metric.name, unit: metric.unit, allowsDecimal: metric.allowsDecimal,
                                         isRequired: metric.isRequired, sortOrder: index)
        }
        return NewExerciseDefinition(id: UUID(), name: proposed.name, metrics: metrics)
    }

    // 空でなく、前後に空白がなく、改行などの制御文字を含まない文字列だけを受け付ける
    private static func isCleanText(_ text: String) -> Bool {
        !text.isEmpty && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    // 入力calendarのタイムゾーンを保ったまま、既存画面と同じ組み立てのグレゴリオ暦を返す
    static func calendar(from inputCalendar: Calendar) -> Calendar {
        WorkoutCalendarLogic.calendar(timeZone: inputCalendar.timeZone)
    }

    // "yyyy-MM-dd" だけを受け付ける。2026-02-30 のような存在しない日付は、往復変換が一致しないので拒否する
    static func date(from text: String, calendar: Calendar) -> Date? {
        guard text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              Workout.dayString(from: date, calendar: calendar) == text else { return nil }
        return date
    }
}

enum AIWorkoutProposalError: LocalizedError, Equatable {
    case unsavedContext
    case malformed
    case unsupportedKind
    case invalidDay
    case futureDay
    case emptyEntries
    case duplicateExercise
    case unknownExercise
    case staleDefinition
    case emptySets
    case unknownMetric
    case duplicateMetric
    case unitMismatch
    case invalidValue
    case missingRequiredValue
    // 新しい種目の定義と、記録での指定が対応していない（定義だけ・指定だけ・複数の記録から使う）
    case newExerciseMismatch
    // 新しい種目の名前・記録項目・単位が空・前後に空白がある・項目名が重複している・項目がない
    case invalidNewExercise
    // 新しい種目と同じ名前の種目（アーカイブ済みを含む）がすでにある
    case newExerciseNameExists
    case limitExceeded(AIWorkoutProposalLimits.Item)
    // カタログ作成時に、安全上限を超える種目があった。画面で該当種目を示せるようIDを持つが、
    // 種目名は記録内容に近い情報なのでメッセージには入れない
    case catalogExerciseOverLimit(exerciseIDs: [UUID], items: Set<AIWorkoutProposalLimits.Item>)
    // カタログ作成時に、送る対象の種目の定義が呼び出し元contextと保存済みで食い違う、または同じIDが重複している・定義が不正で
    // 確かめられなかった。画面を開き直せば回復できる。種目名は記録内容に近い情報なのでメッセージには入れない
    case catalogDefinitionInconsistent
    // 既存の運動記録の変更で、対象が送った直近の記録に無い
    case unknownWorkout
    // 対象の運動記録が、AIへ送った後に変更・削除された
    case staleRecord
    // 指定された値・セット・種目記録が、対象の運動記録に無い
    case unknownRecordTarget
    // 同じ値の修正が重複している
    case duplicateValueChange
    // 変更する内容（値の修正・セットの追加・日付の変更）が1つも無い
    case emptyChange
    // セットを追加しようとした種目が、アーカイブ済み・有効な項目が無い・送っていない
    case exerciseUnavailableForAddition

    // 画面に出す文。起動時に決めた表示言語を使う
    var errorDescription: String? { errorDescription(localizer: L10n.current) }

    // テストで言語を固定できるよう、Localizerを受け取る版。
    // 文に入れるのはアプリが持つ上限の値・件数・上限の名前だけで、AIの応答内容や種目名・IDは入れない
    func errorDescription(localizer: Localizer) -> String {
        switch self {
        case .unsavedContext: localizer.string("workoutProposal.proposalError.unsavedContext")
        case .unknownWorkout:
            // 日数は複数形（英語の day / days）をcatalogで切り替えるため、Int として渡す
            localizer.format("workoutProposal.proposalError.unknownWorkout", AIWorkoutProposalLimits.recentWorkoutDays)
        case .staleRecord: localizer.string("workoutProposal.proposalError.staleRecord")
        case .unknownRecordTarget: localizer.string("workoutProposal.proposalError.unknownRecordTarget")
        case .duplicateValueChange: localizer.string("workoutProposal.proposalError.duplicateValueChange")
        case .emptyChange: localizer.string("workoutProposal.proposalError.emptyChange")
        case .exerciseUnavailableForAddition: localizer.string("workoutProposal.proposalError.exerciseUnavailableForAddition")
        case .malformed: localizer.string("workoutProposal.proposalError.malformed")
        case let .limitExceeded(item):
            localizer.format("workoutProposal.proposalError.limitExceeded", item.label(localizer: localizer))
        case let .catalogExerciseOverLimit(exerciseIDs, items):
            Self.catalogOverLimitMessage(exerciseCount: exerciseIDs.count, items: items, localizer: localizer)
        case .catalogDefinitionInconsistent: localizer.string("workoutProposal.proposalError.catalogDefinitionInconsistent")
        case .unsupportedKind: localizer.string("workoutProposal.proposalError.unsupportedKind")
        case .invalidDay: localizer.string("workoutProposal.proposalError.invalidDay")
        case .futureDay: localizer.string("workoutProposal.proposalError.futureDay")
        case .emptyEntries: localizer.string("workoutProposal.proposalError.emptyEntries")
        case .duplicateExercise: localizer.string("workoutProposal.proposalError.duplicateExercise")
        case .unknownExercise: localizer.string("workoutProposal.proposalError.unknownExercise")
        case .staleDefinition: localizer.string("workoutProposal.proposalError.staleDefinition")
        case .emptySets: localizer.string("workoutProposal.proposalError.emptySets")
        case .unknownMetric: localizer.string("workoutProposal.proposalError.unknownMetric")
        case .duplicateMetric: localizer.string("workoutProposal.proposalError.duplicateMetric")
        case .unitMismatch: localizer.string("workoutProposal.proposalError.unitMismatch")
        case .invalidValue: localizer.string("workoutProposal.proposalError.invalidValue")
        case .missingRequiredValue: localizer.string("workoutProposal.proposalError.missingRequiredValue")
        case .newExerciseMismatch: localizer.string("workoutProposal.proposalError.newExerciseMismatch")
        case .invalidNewExercise: localizer.string("workoutProposal.proposalError.invalidNewExercise")
        case .newExerciseNameExists: localizer.string("workoutProposal.proposalError.newExerciseNameExists")
        }
    }

    // どの上限を超えたかを、上限の値と一緒に説明する（Setは順序を持たないので、決まった順で確かめて文を組み立てる）。
    // 複数形の切り替えは引数が1つの文でだけ行う（件数の文と、理由を差し込む文を分けている）
    private static func catalogOverLimitMessage(exerciseCount: Int, items: Set<AIWorkoutProposalLimits.Item>,
                                                localizer: Localizer) -> String {
        var reasons: [String] = []
        if items.contains(.valuesPerSet) {
            reasons.append(localizer.format("workoutProposal.proposalError.catalogOverLimit.reason.valuesPerSet", AIWorkoutProposalLimits.maxValuesPerSet))
        }
        if items.contains(.unitLength) {
            reasons.append(localizer.format("workoutProposal.proposalError.catalogOverLimit.reason.unitLength", AIWorkoutProposalLimits.maxUnitBytes))
        }
        let separator = localizer.string("workoutProposal.proposalError.catalogOverLimit.reasonSeparator")
        return localizer.format("workoutProposal.proposalError.catalogOverLimit.summary", exerciseCount)
            + localizer.format("workoutProposal.proposalError.catalogOverLimit.reasons", reasons.joined(separator: separator))
            + localizer.string("workoutProposal.proposalError.catalogOverLimit.action")
    }
}

// MARK: - 確認用draftと承認

// 確認画面で表示・修正し、承認またはキャンセルするための候補。
// 参照型(class)にして、値型のコピーから同じインスタンスの承認状態を迂回できないようにしている。
// 作成(makeReview)と承認(approve)はどちらも fileprivate で、このファイルの外からは呼べない（コンパイルエラーになる）。
// そのため外からは AIWorkoutProposalCoordinator を通してしかreviewを作れず、承認もできない。
// 外へ公開しているのは、確認画面に必要な値の読み取り・修正(setValue)・検証メッセージ・キャンセルだけ。
// 応答の再送・再生成に対する二重登録の防止は、同一アプリセッション内の同じcoordinatorインスタンスの範囲に限られる
// （coordinatorを複数作った場合・アプリ再起動後の再送は防げない。coordinatorの説明を参照）
// @Observable にして、確認画面がこのインスタンスの entries / state を直接表示する（画面側に値のコピーを持たせず、
// 表示中の値と承認時に保存される値が食い違わないようにするため）。公開する読み書きの範囲は変わらない
@Observable @MainActor final class AIWorkoutProposalReview: Identifiable {
    enum State: Equatable {
        case pending
        case saving
        case saved(workoutID: UUID)
        case cancelled
    }

    let id = UUID()
    let day: Date
    // 検証で使ったのと同じグレゴリオ暦（入力calendarのタイムゾーン）。確認画面の表示と承認時の保存もこの暦で行う
    let calendar: Calendar
    private(set) var entries: [WorkoutEntryDraft]
    private(set) var state: State = .pending
    // 記録と一緒に作る新しい種目の定義（無ければnil）。確認画面では表示だけで編集はできない
    let newExercise: NewExerciseDefinition?
    // 既存の運動記録の変更（編集・削除）。記録の作成ならnil。確認画面では表示だけで、その場では直せない（利用者と合意）。
    // 変更のときは entries は空で、day は変更後（変更しないなら今）の実施日
    let change: AIWorkoutRecordChange?
    // 検証に使ったcontextのcontainer。承認時に、これと同じインスタンス（===）のcontainerのcontextだけを受け付ける。
    // coordinator側の照合（storeMismatch）に加えた二重の防御で、coordinatorの外からは参照できない。
    // 強参照で持つのは、解放後に別のcontainerが同じメモリ番地を再利用して一致と誤判定されるのを防ぐため
    private let container: ModelContainer

    var dayString: String {
        Workout.dayString(from: day, calendar: calendar)
    }

    // 生成は検証(AIWorkoutProposalValidation.makeReview)からだけ行う
    fileprivate init(day: Date, entries: [WorkoutEntryDraft], calendar: Calendar, container: ModelContainer,
                     newExercise: NewExerciseDefinition? = nil, change: AIWorkoutRecordChange? = nil) {
        self.day = day
        self.entries = entries
        self.calendar = calendar
        self.container = container
        self.newExercise = newExercise
        self.change = change
    }

    // 確認中の値の修正。既存のセット・項目の値だけを書き換えられ、項目やセットの追加はできない。
    // 既存の運動記録の変更（編集・削除）の候補は、確認画面で直せない
    func setValue(_ value: String, exerciseID: UUID, setID: UUID, metricID: UUID) throws {
        guard state == .pending, change == nil else { throw AIWorkoutProposalReviewError.notEditable }
        guard let entryIndex = entries.firstIndex(where: { $0.exerciseID == exerciseID }),
              let setIndex = entries[entryIndex].sets.firstIndex(where: { $0.id == setID }),
              entries[entryIndex].metricSnapshots.contains(where: { $0.id == metricID }) else {
            throw AIWorkoutProposalReviewError.unknownField
        }
        entries[entryIndex].sets[setIndex].values[metricID] = value
    }

    // 修正後の値を通常フォームと同じ規則で検証し、問題があれば表示用のメッセージを返す。
    // localizer は文言の言語だけに使い（テストで言語を固定するため）、検証の結果には影響しない
    func validationMessage(localizer: Localizer = L10n.current) -> String? {
        // 変更の候補は検証済みの値をそのまま保存し、確認画面では値を直せないので、表示するメッセージは無い
        guard change == nil else { return nil }
        if case let .failure(error) = WorkoutSetDraftEditing.validatedEntries(entries) { return error.message(localizer: localizer) }
        return nil
    }

    func cancel() throws {
        switch state {
        case .pending: state = .cancelled
        case .cancelled: break
        case .saving, .saved: throw AIWorkoutProposalReviewError.notEditable
        }
    }

    // 承認時の保存。必ず通常V1の保存境界を通し、最新の定義と修正後の値をもう一度検証する。
    // fileprivate なので、呼べるのはこのファイル内の AIWorkoutProposalCoordinator.approve だけ。
    // 検証時とは別のcontainerのcontextは、状態の確認・保存より前に拒否する（状態もstoreも変えない）。
    // 成功したら saved になり、このインスタンスでの再承認は拒否する。
    // 失敗時は pending に戻して修正・再試行できるようにする
    fileprivate func approve(in context: ModelContext, persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> Workout {
        guard context.container === container else { throw AIWorkoutProposalReviewError.storeMismatch }
        // 既存の運動記録の変更は commit からだけ保存する（削除では返す Workout が無いため）
        guard change == nil else { throw AIWorkoutProposalReviewError.unsupportedOperation }
        switch state {
        case .pending: break
        case .saving: throw AIWorkoutProposalReviewError.inProgress
        case .saved: throw AIWorkoutProposalReviewError.alreadySaved
        case .cancelled: throw AIWorkoutProposalReviewError.cancelled
        }
        state = .saving
        do {
            // 新しい種目があれば、記録と同じ1回の保存で一緒に確定する（失敗すればどちらも残らない）
            let workout = try WorkoutCreationV1.save(day: day, entries: entries, in: context, calendar: calendar,
                                                     newExercises: newExercise.map { [$0] } ?? [], persist: persist)
            state = .saved(workoutID: workout.id)
            return workout
        } catch {
            state = .pending
            throw error
        }
    }

    // 承認時の保存。作成・編集・削除のどれでも使える入口で、保存した（または変更・削除した）運動記録のIDを返す。
    // 記録の作成は approve と同じ処理。既存の運動記録の変更は、通常画面と同じV1の保存境界を通し、
    // 確認画面を作った時点の記録から変わっていれば拒否する（上書き・削除しない）。失敗時は pending に戻す
    fileprivate func commit(in context: ModelContext, persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> UUID {
        guard let change else { return try approve(in: context, persist: persist).id }
        guard context.container === container else { throw AIWorkoutProposalReviewError.storeMismatch }
        switch state {
        case .pending: break
        case .saving: throw AIWorkoutProposalReviewError.inProgress
        case .saved: throw AIWorkoutProposalReviewError.alreadySaved
        case .cancelled: throw AIWorkoutProposalReviewError.cancelled
        }
        state = .saving
        do {
            try apply(change, in: context, persist: persist)
            state = .saved(workoutID: change.workoutID)
            return change.workoutID
        } catch {
            state = .pending
            throw error
        }
    }

    private func apply(_ change: AIWorkoutRecordChange, in context: ModelContext, persist: (ModelContext) throws -> Void) throws {
        switch change {
        case let .edit(plan):
            let workoutID = plan.workoutID
            let matches = try context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.id == workoutID }))
            guard matches.count == 1, let workout = matches.first else { throw WorkoutValueEditError.workoutContextMismatch }
            let exerciseIDs = Set(plan.addedSets.map(\.draft.exerciseID))
            let exercises = try context.fetch(FetchDescriptor<Exercise>()).filter { exerciseIDs.contains($0.id) }
            try WorkoutSetAdditionV1.save(plan.valueChanges.map(\.draft), additions: plan.addedSets.map(\.draft), baseline: plan.baseline,
                                           day: plan.newDay ?? plan.originalDay, to: workout, exercises: exercises, in: context,
                                           calendar: calendar, persist: persist)
        case let .deleteSet(target):
            try WorkoutSetDeletion.delete(target, in: context) { try persist(context) }
        case let .deleteRecord(target):
            try WorkoutRecordDeletion.delete(target, in: context) { try persist(context) }
        case let .deleteWorkout(target):
            // 運動記録全体の削除は、通常画面と同じく削除の関数自身が保存する
            try WorkoutDeletion.delete(target, in: context)
        }
    }
}

enum AIWorkoutProposalReviewError: LocalizedError, Equatable {
    case notEditable
    case unknownField
    case inProgress
    case alreadySaved
    case cancelled
    // 検証時とは別のcontainer（store）のcontextで承認しようとした
    case storeMismatch
    // 既存の運動記録の変更の候補を、記録の作成用の入口（approve）で保存しようとした
    case unsupportedOperation

    // 画面に出す文。起動時に決めた表示言語を使う
    var errorDescription: String? { errorDescription(localizer: L10n.current) }

    // テストで言語を固定できるよう、Localizerを受け取る版
    func errorDescription(localizer: Localizer) -> String {
        switch self {
        case .unsupportedOperation: localizer.string("workoutProposal.reviewError.unsupportedOperation")
        case .notEditable: localizer.string("workoutProposal.reviewError.notEditable")
        case .unknownField: localizer.string("workoutProposal.reviewError.unknownField")
        case .inProgress: localizer.string("workoutProposal.reviewError.inProgress")
        case .alreadySaved: localizer.string("workoutProposal.reviewError.alreadySaved")
        case .cancelled: localizer.string("workoutProposal.reviewError.cancelled")
        case .storeMismatch: localizer.string("workoutProposal.reviewError.storeMismatch")
        }
    }
}

// MARK: - リクエスト単位の一元管理

// 同じAIの応答から確認用draftを何度も作って二重に記録しないよう、リクエストIDごとにreviewを1つだけ持つ。
// 保証する範囲と限界:
// - 対象は「同じアプリセッション内で、同じcoordinatorインスタンスを通した操作」だけ。
//   AIWorkoutProposalValidation.makeReview と review.approve は fileprivate なので、このファイルの外からは
//   このcoordinatorを通さずにreviewを作ることも承認することもできない（UIへの配線は未実装）。
//   ただしcoordinatorを複数作るとそれぞれ別の管理になり、互いの二重登録は防げない
// - 状態はメモリ上にだけあり、アプリを再起動すると失われる。再起動後に同じ応答を受け取った場合の二重登録は防げない
//   （防ぐにはリクエストIDの永続化が必要で、データベースモデルの追加・スキーマ移行を伴うため扱っていない）
// - 1つのIDは、beginRequestに渡したcontextのcontainer（store）に結び付く。review・承認は同じcontainerの別contextでもよいが、
//   別のcontainerのcontextは、種目・項目のIDや定義がまったく同じでも storeMismatch で拒否する。
//   この拒否は応答の固定・review作成・保存より前に行い、管理情報もどちらのstoreも変えない。
//   review自身も検証時のcontainerを持ち、承認時に別containerを拒否する（こちらの照合を先に通るので、通常は届かない二重の防御）
// - 異なるリクエストIDは、応答の内容が同じでも別の依頼として独立に記録できる（同じ内容の運動を2回行うことがあるため）。
//   通信の自動再試行など「同じ送信のやり直し」では、新しいIDを発行せず同じIDを使い続ける必要がある
// 各操作の扱い:
// - 応答: 1つのIDにつき最初に渡された応答だけを受け付ける。異なる応答は、検証に失敗した後でも conflictingResponse で拒否する。
//   同じ応答を何度渡しても、作成済みのreviewを返して作り直さない（確認中の修正も失われない）
// - 検証の失敗: 同じ応答で試し直せる（未保存の変更を保存した後など）。送ったカタログはIDに固定され、差し替えられない
// - 保存の失敗: reviewは確認中に戻り、同じreviewで再試行できる。定義の競合（staleDefinition）は再試行しても通らないので、
//   キャンセルして新しいリクエストから依頼し直す
// - 保存の成功: 以後、同じIDでのreview取得・承認・キャンセルをすべて alreadySaved で拒否する
// - キャンセル: そのIDは終了し、後から届いた応答や承認も cancelled で拒否する。記録するには新しいリクエストを始める
@MainActor final class AIWorkoutProposalCoordinator {
    enum Status: Equatable {
        case awaitingResponse
        case reviewing
        case saved(workoutID: UUID)
        case cancelled
    }

    // 発行したリクエストID と、そのIDでAIへ送るカタログの組
    struct Request {
        let id: UUID
        let catalog: AIWorkoutCatalog
    }

    private struct Slot {
        // beginRequestに渡したcontextのcontainer。IDではなくインスタンスの同一性（===）で照合する。
        // 強参照で持つのは、解放後に別のcontainerが同じメモリ番地を再利用して一致と誤判定されるのを防ぐため
        let container: ModelContainer
        let catalog: AIWorkoutCatalog
        var proposal: AIWorkoutProposal?
        var review: AIWorkoutProposalReview?
        // reviewを作る前（応答待ち・検証失敗の後）にキャンセルされたか。review作成後のキャンセルはreviewの状態で表す
        var cancelledWithoutReview = false

        // 状態はreviewから決める。外から呼べる review.cancel を直接呼ばれた場合も、キャンセル済みとして扱うため
        // 入れ子の型は外側の @MainActor を引き継がないため、MainActor隔離の review.state を読むここにも明示する
        @MainActor var status: Status {
            if cancelledWithoutReview { return .cancelled }
            switch review?.state {
            case nil: return .awaitingResponse
            case .pending, .saving: return .reviewing
            case let .saved(workoutID): return .saved(workoutID: workoutID)
            case .cancelled: return .cancelled
            }
        }
    }

    // 保存済み・キャンセル済みのIDも、再承認を拒否するためにセッション中は消さない
    private var slots: [UUID: Slot] = [:]

    // カタログを作り、新しいリクエストIDと結び付ける。IDはcoordinatorだけが発行する
    // （呼び出し側が任意のIDを作れると、再生成のたびに新しいIDを使って管理を迂回できてしまうため）
    func beginRequest(in context: ModelContext, now: Date = .now, calendar: Calendar = .current,
                      includeRecentWorkouts: Bool = false) throws -> Request {
        let catalog = try AIWorkoutCatalog.make(in: context, now: now, calendar: calendar, includeRecentWorkouts: includeRecentWorkouts)
        let id = UUID()
        slots[id] = Slot(container: context.container, catalog: catalog)
        return Request(id: id, catalog: catalog)
    }

    func status(of requestID: UUID) -> Status? {
        slots[requestID]?.status
    }

    // そのIDの応答から確認用のreviewを返す。作成済みなら同じインスタンスを返し、作り直さない
    func review(for requestID: UUID, proposal: AIWorkoutProposal, in context: ModelContext, calendar: Calendar = .current, now: Date = .now) throws -> AIWorkoutProposalReview {
        let slot = try openSlot(requestID, in: context)
        if let bound = slot.proposal, bound != proposal { throw AIWorkoutProposalCoordinatorError.conflictingResponse }
        if let review = slot.review { return review }
        // 検証より先に応答をIDへ固定する（検証に失敗した後で、別の応答に差し替えさせないため）
        slots[requestID]?.proposal = proposal
        let review = try AIWorkoutProposalValidation.makeReview(for: proposal, catalog: slot.catalog, in: context, calendar: calendar, now: now)
        slots[requestID]?.review = review
        return review
    }

    // 承認時の保存。外から承認できる唯一の入口。保存そのものと失敗時の扱いはreviewの approve に任せる（失敗すれば確認中に戻る）
    func approve(_ requestID: UUID, in context: ModelContext, persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> Workout {
        guard let review = try openSlot(requestID, in: context).review else { throw AIWorkoutProposalCoordinatorError.noReview }
        return try review.approve(in: context, persist: persist)
    }

    // 承認時の保存。作成・編集・削除のどれでも使える入口で、対象の運動記録のIDを返す
    func commit(_ requestID: UUID, in context: ModelContext, persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> UUID {
        guard let review = try openSlot(requestID, in: context).review else { throw AIWorkoutProposalCoordinatorError.noReview }
        return try review.commit(in: context, persist: persist)
    }

    // 何度呼んでもよい。保存処理中はreviewの cancel が notEditable で拒否する
    func cancel(_ requestID: UUID) throws {
        guard let slot = slots[requestID] else { throw AIWorkoutProposalCoordinatorError.unknownRequest }
        switch slot.status {
        case .cancelled: return
        case let .saved(workoutID): throw AIWorkoutProposalCoordinatorError.alreadySaved(workoutID: workoutID)
        case .awaitingResponse: slots[requestID]?.cancelledWithoutReview = true
        case .reviewing: try slot.review?.cancel()
        }
    }

    // まだ終了していない（保存済み・キャンセル済みでない）IDの管理情報を返す。
    // containerの照合は状態の確認より先に行い、別storeのcontextには状態に関係なく storeMismatch を返す
    // （ここでは読むだけで、slotもstoreも変えない）
    private func openSlot(_ requestID: UUID, in context: ModelContext) throws -> Slot {
        guard let slot = slots[requestID] else { throw AIWorkoutProposalCoordinatorError.unknownRequest }
        guard context.container === slot.container else { throw AIWorkoutProposalCoordinatorError.storeMismatch }
        switch slot.status {
        case let .saved(workoutID): throw AIWorkoutProposalCoordinatorError.alreadySaved(workoutID: workoutID)
        case .cancelled: throw AIWorkoutProposalCoordinatorError.cancelled
        case .awaitingResponse, .reviewing: return slot
        }
    }
}

// MARK: - 確認画面へ渡す組

extension AIWorkoutProposalCoordinator {
    // 確認画面へ渡す「coordinator・リクエストID・review」の組。
    // 初期化子は fileprivate で、reviewSession(for:...) からだけ作られる。1つのIDのreviewは作成後に差し替えられないので、
    // 画面に表示しているreviewと、承認・キャンセルするリクエストIDが食い違うことはない。
    // 承認・キャンセルは coordinator の approve / cancel をそのまま呼ぶだけで、別の保存経路は持たない
    struct ReviewSession: Identifiable {
        let id: UUID
        let requestID: UUID
        let review: AIWorkoutProposalReview
        private let coordinator: AIWorkoutProposalCoordinator

        fileprivate init(requestID: UUID, review: AIWorkoutProposalReview, reviewID: UUID, coordinator: AIWorkoutProposalCoordinator) {
            id = reviewID
            self.requestID = requestID
            self.review = review
            self.coordinator = coordinator
        }

        @MainActor var status: Status? {
            coordinator.status(of: requestID)
        }

        @MainActor func approve(in context: ModelContext, persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> Workout {
            try coordinator.approve(requestID, in: context, persist: persist)
        }

        @MainActor func commit(in context: ModelContext, persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> UUID {
            try coordinator.commit(requestID, in: context, persist: persist)
        }

        @MainActor func cancel() throws {
            try coordinator.cancel(requestID)
        }
    }

    // review(for:...) と同じ検証・同じreviewを返し、確認画面用の組にまとめる
    func reviewSession(for requestID: UUID, proposal: AIWorkoutProposal, in context: ModelContext, calendar: Calendar = .current, now: Date = .now) throws -> ReviewSession {
        let review = try review(for: requestID, proposal: proposal, in: context, calendar: calendar, now: now)
        return ReviewSession(requestID: requestID, review: review, reviewID: review.id, coordinator: self)
    }
}

// AIの応答内容はメッセージに含めない
enum AIWorkoutProposalCoordinatorError: LocalizedError, Equatable {
    // このcoordinatorが発行していないID（別のcoordinator・アプリ再起動前のIDを含む）
    case unknownRequest
    // 同じIDに、最初とは異なる応答が渡された
    case conflictingResponse
    case alreadySaved(workoutID: UUID)
    case cancelled
    // 応答からreviewを作る前に承認しようとした
    case noReview
    // beginRequestとは別のcontainer（store）のcontextで、reviewの作成や承認をしようとした
    case storeMismatch

    var errorDescription: String? {
        errorDescription(localizer: L10n.current)
    }

    func errorDescription(localizer: Localizer) -> String? {
        switch self {
        case .unknownRequest: localizer.string("workoutProposal.error.unknownRequest")
        case .conflictingResponse: localizer.string("workoutProposal.error.conflictingResponse")
        case .alreadySaved: localizer.string("workoutProposal.error.alreadySaved")
        case .cancelled: localizer.string("workoutProposal.error.cancelled")
        case .noReview: localizer.string("workoutProposal.error.noReview")
        case .storeMismatch: localizer.string("workoutProposal.error.storeMismatch")
        }
    }
}
