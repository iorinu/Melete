import Charts
import SwiftUI

// 分析画面（FR-07）。種目と系列（項目の名前・単位の組）を選び、自己ベストと全セットの推移を表示する。
// 計算はWorkoutAnalysisに任せ、この画面は選択と表示だけを持つ。データは読むだけで変更しない
struct AnalysisView: View {
    let exercises: [Exercise]
    let workouts: [Workout]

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
                    Text("分析")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                    Text("種目の項目を選んで、自己ベストと記録の推移を確認できます。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if orderedExercises.isEmpty {
                    ContentUnavailableView {
                        Label("種目がありません", systemImage: "chart.xyaxis.line")
                    } description: {
                        Text("種目を作成して運動を記録すると、ここで推移を確認できます。")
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
            Text("自己ベスト（最大値）")
                .font(.headline)
            if let best = item.best {
                Text("\(WorkoutAnalysis.formatted(best.scaledValue))\(item.key.unit)")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .accessibilityIdentifier("analysisBestValue")
                Text("\(item.key.name)・\(MainView.displayDay(best.day))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("未記録")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("analysisBestValue")
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            Text("推移")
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

    // 同じ項目に複数の系列がある（名前か単位を変えた）ときは、記録した期間を添えて見分けられるようにする
    private func seriesLabel(_ item: WorkoutAnalysisSeries) -> String {
        let base = "\(item.key.name)（\(item.key.unit)）"
        let sameMetricCount = series.filter { $0.key.metricID == item.key.metricID }.count
        guard sameMetricCount > 1 else { return item.firstDay == nil ? "\(base)・未記録" : base }
        guard let first = item.firstDay, let last = item.lastDay else { return "\(base)・未記録" }
        return first == last ? "\(base)・\(first)" : "\(base)・\(first)〜\(last)"
    }
}
