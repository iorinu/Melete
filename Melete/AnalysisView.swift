import Charts
import SwiftUI

// 分析画面（FR-07）。種目と系列（項目の名前・単位の組）を選び、自己ベストと全セットの推移を表示する。
// 「体重」に切り替えると、体重の推移と最新・最小・最大・期間の変化を表示する。
// 計算はWorkoutAnalysisに任せ、この画面は選択と表示だけを持つ。データは読むだけで変更しない
struct AnalysisView: View {
    enum Subject: String, CaseIterable, Identifiable {
        case exercise
        case bodyWeight

        var id: String { rawValue }
        var title: String { self == .exercise ? L10n.string("analysis.exercise") : L10n.string("analysis.weight") }
    }

    let exercises: [Exercise]
    let workouts: [Workout]
    /// 体重の記録。体重のストアを開けていないときはnil
    var weights: [BodyWeight]? = nil

    @State private var subject: Subject = .exercise

    @State private var selectedExerciseID: UUID?
    @State private var selectedSeriesKey: WorkoutAnalysisSeriesKey?

    // 使用中の種目を先に、アーカイブ済みを後に、それぞれ名前順で並べる
    private var orderedExercises: [Exercise] {
        exercises.sorted { ($0.isArchived ? 1 : 0, $0.name) < ($1.isArchived ? 1 : 0, $1.name) }
    }

    private var selectedExercise: Exercise? {
        orderedExercises.first { $0.id == selectedExerciseID } ?? orderedExercises.first
    }

    private var series: [WorkoutAnalysisSeries] {
        guard let selectedExercise else { return [] }
        return WorkoutAnalysis.series(for: selectedExercise, in: workouts)
    }

    private var selectedSeries: WorkoutAnalysisSeries? {
        series.first { $0.key == selectedSeriesKey } ?? series.first { !$0.points.isEmpty } ?? series.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.string("analysis.title"))
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                    Text(L10n.string("analysis.description"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Picker(L10n.string("analysis.subject"), selection: $subject) {
                    ForEach(Subject.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 240)
                .accessibilityIdentifier("analysisSubjectPicker")
                if subject == .bodyWeight {
                    bodyWeightDetail
                } else if orderedExercises.isEmpty {
                    ContentUnavailableView {
                        Label(L10n.string("analysis.none"), systemImage: "chart.xyaxis.line")
                    } description: {
                        Text(L10n.string("analysis.noneHint"))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else {
                    pickers
                    if let selectedSeries {
                        seriesDetail(selectedSeries)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        // 種目を変えたら、その種目の系列から選び直す
        .onChange(of: selectedExerciseID) { selectedSeriesKey = nil }
    }

    private var pickers: some View {
        Form {
            Picker("種目", selection: Binding(
                get: { selectedExercise?.id },
                set: { selectedExerciseID = $0 }
            )) {
                ForEach(orderedExercises) { exercise in
                    Text(exercise.isArchived ? "\(exercise.name)（アーカイブ済み）" : exercise.name)
                        .tag(Optional(exercise.id))
                }
            }
            .accessibilityIdentifier("analysisExercisePicker")
            Picker("項目", selection: Binding(
                get: { selectedSeries?.key },
                set: { selectedSeriesKey = $0 }
            )) {
                ForEach(series) { item in
                    Text(seriesLabel(item)).tag(Optional(item.key))
                }
            }
            .disabled(series.isEmpty)
            .accessibilityIdentifier("analysisSeriesPicker")
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(maxHeight: 130)
    }

    @ViewBuilder
    private func seriesDetail(_ item: WorkoutAnalysisSeries) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("analysis.best"))
                .font(.headline)
            if let best = item.best {
                Text("\(WorkoutAnalysis.formatted(best.scaledValue))\(item.key.unit)")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .accessibilityIdentifier("analysisBestValue")
                Text("\(item.key.name)・\(MainView.displayDay(best.day))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.string("analysis.unrecorded"))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("analysisBestValue")
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.string("analysis.trend"))
                .font(.headline)
            if item.points.isEmpty {
                Text("この項目の数値の記録はまだありません。")
                    .foregroundStyle(.secondary)
            } else {
                Chart(item.points) { point in
                    if let date = WorkoutAnalysis.chartDate(for: point.day) {
                        PointMark(
                            x: .value("実施日", date, unit: .day),
                            y: .value("\(item.key.name)（\(item.key.unit)）", NSDecimalNumber(decimal: point.value).doubleValue)
                        )
                        .foregroundStyle(Color.accentColor)
                    }
                }
                .chartYAxisLabel("\(item.key.name)（\(item.key.unit)）")
                .frame(height: 260)
                .accessibilityIdentifier("analysisChart")
            }
            Text("1日に複数のセットがある場合は、セットごとに点を表示します。未入力の値は表示しません。項目の名前か単位を変えた場合、変更の前と後は別の項目として表示し、値を混ぜません（単位の換算もしません）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // 体重の推移。値は体重の記録のまま（1日1件、kg）で、集約しない
    @ViewBuilder
    private var bodyWeightDetail: some View {
        if let weights {
            let entries = weights.sorted { $0.day < $1.day }
            if let first = entries.first, let latest = entries.last,
               let minimum = entries.min(by: { $0.scaledValue < $1.scaledValue }),
               let maximum = entries.max(by: { $0.scaledValue < $1.scaledValue }) {
                HStack(alignment: .top, spacing: 28) {
                    weightStat("最新", value: latest.scaledValue, day: latest.day)
                    weightStat("最小", value: minimum.scaledValue, day: minimum.day)
                    weightStat("最大", value: maximum.scaledValue, day: maximum.day)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("期間の変化").font(.subheadline).foregroundStyle(.secondary)
                        Text(Self.signedWeight(latest.scaledValue - first.scaledValue))
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .accessibilityIdentifier("analysisWeightChange")
                        Text("\(MainView.displayDay(first.day))から").font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("推移").font(.headline)
                    Chart(entries) { entry in
                        if let date = WorkoutAnalysis.chartDate(for: entry.day) {
                            let value = NSDecimalNumber(decimal: Decimal(entry.scaledValue) / Decimal(1000)).doubleValue
                            LineMark(x: .value("測定日", date, unit: .day), y: .value("体重（kg）", value))
                                .foregroundStyle(Color.accentColor.opacity(0.6))
                            PointMark(x: .value("測定日", date, unit: .day), y: .value("体重（kg）", value))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartYAxisLabel("体重（kg）")
                    .frame(height: 260)
                    .accessibilityIdentifier("analysisWeightChart")
                    Text("体重は1日1件です。運動の記録とは別に保存し、運動した日には数えません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView {
                    Label("体重の記録はまだありません", systemImage: "scalemass")
                } description: {
                    Text("サイドバーの「体重」から記録すると、ここで推移を確認できます。")
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            }
        } else {
            Text("体重のデータを開けていないため、体重の推移は表示できません。")
                .foregroundStyle(.secondary)
        }
    }

    private func weightStat(_ title: String, value: Int64, day: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text("\(BodyWeightInput.formatted(value))\(BodyWeightInput.unit)")
                .font(.system(size: 24, weight: .bold, design: .rounded))
            Text(MainView.displayDay(day)).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// 変化量を符号付きで（例: -1.2kg、+0.5kg、±0kg）
    static func signedWeight(_ scaled: Int64) -> String {
        let text = "\(BodyWeightInput.formatted(abs(scaled)))\(BodyWeightInput.unit)"
        return scaled > 0 ? "+\(text)" : (scaled < 0 ? "-\(text)" : "±\(text)")
    }

    // 同じ項目に複数の系列がある（名前か単位を変えた）ときは、記録した期間を添えて見分けられるようにする
    private func seriesLabel(_ item: WorkoutAnalysisSeries) -> String {
        let base = "\(item.key.name)（\(item.key.unit)）"
        let sameMetricCount = series.filter { $0.key.metricID == item.key.metricID }.count
        guard sameMetricCount > 1 else { return item.firstDay == nil ? "\(base)・未記録" : base }
        guard let first = item.firstDay, let last = item.lastDay else { return "\(base)・未記録" }
        return first == last ? "\(base)・\(first)" : "\(base)・\(first)〜\(last)"
    }
}
