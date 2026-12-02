import Foundation

// 分析画面（FR-07）の計算。画面から切り離して単体テストする。
// 値は保存時のスナップショット（MetricValueの名前・単位）で系列に分ける。
// 項目の名前か単位を変えた場合、変更前後は別の系列になり、値を混ぜない（自動の単位換算もしない）。
// 同じ項目で名前と単位が同じなら、期間が離れていても同じ系列にする（利用者と合意）

// 系列の区別。種目の中の項目IDと、保存時の名前・単位の組
struct WorkoutAnalysisSeriesKey: Hashable {
    let metricID: UUID
    let name: String
    let unit: String
}

// グラフの1点。1セットの1つの値
struct WorkoutAnalysisPoint: Identifiable, Equatable {
    // MetricValueのID
    let id: UUID
    // 実施日（yyyy-MM-dd）
    let day: String
    let setOrder: Int
    // 1000倍した整数（MetricValue.scaledValueと同じ尺度）
    let scaledValue: Int64

    var value: Decimal { Decimal(scaledValue) / Decimal(1000) }
}

struct WorkoutAnalysisSeries: Identifiable, Equatable {
    let key: WorkoutAnalysisSeriesKey
    // 日付・運動記録・セットの順。未入力の値は含めない
    let points: [WorkoutAnalysisPoint]
    // 未入力を含め、この系列の値が記録された最初と最後の日。まだ記録が無ければnil
    let firstDay: String?
    let lastDay: String?

    var id: WorkoutAnalysisSeriesKey { key }

    // 自己ベスト（最大値）。同じ値が複数あれば最初に記録した日のもの。数値の記録が無ければnil（0を仮の値にしない）
    var best: WorkoutAnalysisPoint? {
        points.reduce(nil) { current, point in
            guard let current else { return point }
            return point.scaledValue > current.scaledValue ? point : current
        }
    }
}

enum WorkoutAnalysis {
    /// 種目の系列を作る。順番は、今の定義での項目の順（定義に無い項目は最後）、同じ項目の中では記録を始めた日の順。
    /// 今の定義の項目で、今の名前・単位の記録がまだ無いものは、点の無い系列（未記録）として加える
    static func series(for exercise: Exercise, in workouts: [Workout]) -> [WorkoutAnalysisSeries] {
        struct Collected {
            var points: [WorkoutAnalysisPoint] = []
            var firstDay: String?
            var lastDay: String?
        }
        var collected: [WorkoutAnalysisSeriesKey: Collected] = [:]

        // 日付の文字列（yyyy-MM-dd）はそのまま並べ替えられる。同じ日は運動記録の作成順
        let orderedWorkouts = workouts.sorted { ($0.day, $0.createdAt) < ($1.day, $1.createdAt) }
        for workout in orderedWorkouts {
            for record in workout.records where record.exerciseID == exercise.id {
                for set in record.sets.sorted(by: { $0.sortOrder < $1.sortOrder }) {
                    for value in set.values {
                        let key = WorkoutAnalysisSeriesKey(metricID: value.metricID, name: value.name, unit: value.unit)
                        var entry = collected[key] ?? Collected()
                        if entry.firstDay == nil { entry.firstDay = workout.day }
                        entry.lastDay = workout.day
                        if let scaled = value.scaledValue {
                            entry.points.append(WorkoutAnalysisPoint(id: value.id, day: workout.day,
                                                                     setOrder: set.sortOrder, scaledValue: scaled))
                        }
                        collected[key] = entry
                    }
                }
            }
        }

        // 今の定義で、まだ記録の無い項目も「未記録」として選べるようにする
        for metric in exercise.metrics {
            let key = WorkoutAnalysisSeriesKey(metricID: metric.id, name: metric.name, unit: metric.unit)
            if collected[key] == nil { collected[key] = Collected() }
        }

        let sortOrders = Dictionary(exercise.metrics.map { ($0.id, $0.sortOrder) }, uniquingKeysWith: { first, _ in first })
        return collected.map { key, entry in
            WorkoutAnalysisSeries(key: key, points: entry.points, firstDay: entry.firstDay, lastDay: entry.lastDay)
        }
        .sorted { lhs, rhs in
            let lhsOrder = sortOrders[lhs.key.metricID] ?? Int.max
            let rhsOrder = sortOrders[rhs.key.metricID] ?? Int.max
            if lhsOrder != rhsOrder { return lhsOrder < rhsOrder }
            if lhs.key.metricID != rhs.key.metricID { return lhs.key.metricID.uuidString < rhs.key.metricID.uuidString }
            // 未記録（firstDayがnil）は同じ項目の最後に置く
            switch (lhs.firstDay, rhs.firstDay) {
            case let (l?, r?) where l != r: return l < r
            case (nil, _?): return false
            case (_?, nil): return true
            default: return (lhs.key.name, lhs.key.unit) < (rhs.key.name, rhs.key.unit)
            }
        }
    }

    /// 1000倍した整数を、入力と同じ10進数の表記にする（例: 62500 → "62.5"）
    static func formatted(_ scaledValue: Int64) -> String {
        NSDecimalNumber(decimal: Decimal(scaledValue) / Decimal(1000)).stringValue
    }

    /// 実施日（yyyy-MM-dd）を、グラフの横軸に使う日時にする。
    /// 利用者のカレンダーでその日の正午にし、タイムゾーンによって前後の日に表示がずれないようにする
    static func chartDate(for day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}
