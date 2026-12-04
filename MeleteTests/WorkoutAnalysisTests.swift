import XCTest
import SwiftData
@testable import Melete

/// 分析画面（FR-07）の計算のテスト。メモリ上だけのV1ストアに合成データを作る
@MainActor
final class WorkoutAnalysisTests: XCTestCase {
    private var context: ModelContext!

    override func setUp() async throws {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    private func makeExercise(_ name: String, metrics: [(String, String)]) -> Exercise {
        let definitions = metrics.enumerated().map { index, metric in
            MetricDefinition(name: metric.0, unit: metric.1, allowsDecimal: true, isRequired: false, sortOrder: index)
        }
        let exercise = Exercise(name: name, metrics: definitions)
        context.insert(exercise)
        return exercise
    }

    // 1日の運動記録を作る。setsは「セットごとの [項目: 1000倍の値またはnil]」
    @discardableResult
    private func addWorkout(day: String, exercise: Exercise, sets: [[MetricDefinition: Int64?]]) -> Workout {
        let records = [ExerciseRecord(exercise: exercise, sortOrder: 0, sets: sets.enumerated().map { index, values in
            SetRecord(sortOrder: index + 1, values: values.map { MetricValue(metric: $0.key, scaledValue: $0.value) })
        })]
        let workout = Workout(day: Workout.dayFormatter.date(from: day)!, records: records,
                              calendar: { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }())
        context.insert(workout)
        return workout
    }

    func testEverySetBecomesAPointAndBestIsTheMaximum() throws {
        let bench = makeExercise("ベンチプレス", metrics: [("重量", "kg")])
        let weight = bench.metrics[0]
        addWorkout(day: "2026-11-25", exercise: bench, sets: [[weight: 65_000], [weight: 62_500]])
        addWorkout(day: "2026-11-20", exercise: bench, sets: [[weight: 60_000]])
        addWorkout(day: "2026-12-01", exercise: bench, sets: [[weight: 70_000], [weight: 70_000]])

        let series = WorkoutAnalysis.series(for: bench, in: try context.fetch(FetchDescriptor<Workout>()))
        XCTAssertEqual(series.count, 1)
        let item = try XCTUnwrap(series.first)
        XCTAssertEqual(item.points.map(\.day), ["2026-11-20", "2026-11-25", "2026-11-25", "2026-12-01", "2026-12-01"],
                       "日付順に、全セットを1点ずつ並べる")
        XCTAssertEqual(item.points.map(\.scaledValue), [60_000, 65_000, 62_500, 70_000, 70_000], "同じ日はセット順")
        XCTAssertEqual(item.best?.scaledValue, 70_000)
        XCTAssertEqual(item.best?.setOrder, 1, "同じ最大値なら最初に記録したもの")
        XCTAssertEqual(item.firstDay, "2026-11-20")
        XCTAssertEqual(item.lastDay, "2026-12-01")
    }

    func testRenamedOrReunitedMetricIsSplitAndSameNameUnitIsMerged() throws {
        let bench = makeExercise("ベンチプレス", metrics: [("重量", "kg")])
        let weight = bench.metrics[0]
        addWorkout(day: "2026-11-01", exercise: bench, sets: [[weight: 60_000]])
        weight.unit = "lb"
        addWorkout(day: "2026-11-10", exercise: bench, sets: [[weight: 150_000]])
        weight.unit = "kg"
        addWorkout(day: "2026-11-20", exercise: bench, sets: [[weight: 65_000]])

        let series = WorkoutAnalysis.series(for: bench, in: try context.fetch(FetchDescriptor<Workout>()))
        XCTAssertEqual(series.map(\.key.unit), ["kg", "lb"], "単位を変えた前後は別の系列。記録を始めた日の順")
        let kilograms = try XCTUnwrap(series.first { $0.key.unit == "kg" })
        XCTAssertEqual(kilograms.points.map(\.scaledValue), [60_000, 65_000], "名前と単位が同じなら、期間が離れていても同じ系列")
        XCTAssertEqual(kilograms.best?.scaledValue, 65_000)
        let pounds = try XCTUnwrap(series.first { $0.key.unit == "lb" })
        XCTAssertEqual(pounds.best?.scaledValue, 150_000, "lbの値はkgの自己ベストに混ぜない")
    }

    func testMissingValuesAreNotPlottedAndUnrecordedMetricsHaveNoBest() throws {
        let squat = makeExercise("スクワット", metrics: [("重量", "kg"), ("回数", "回")])
        let weight = squat.metrics[0]
        let reps = squat.metrics[1]
        addWorkout(day: "2026-11-15", exercise: squat, sets: [[weight: nil, reps: 0]])

        let series = WorkoutAnalysis.series(for: squat, in: try context.fetch(FetchDescriptor<Workout>()))
        XCTAssertEqual(series.map(\.key.name), ["重量", "回数"], "今の定義の項目の順")
        let weightSeries = series[0]
        XCTAssertTrue(weightSeries.points.isEmpty, "未入力は点にしない")
        XCTAssertNil(weightSeries.best, "数値が無ければ自己ベストは無い（0を仮の値にしない）")
        XCTAssertEqual(weightSeries.firstDay, "2026-11-15", "未入力でも記録した日は分かる")
        XCTAssertEqual(series[1].points.map(\.scaledValue), [0], "0は未入力と区別して点にする")
        XCTAssertEqual(series[1].best?.scaledValue, 0)
    }

    func testCurrentMetricWithoutRecordsAppearsAsUnrecordedAndOtherExercisesAreIgnored() throws {
        let bench = makeExercise("ベンチプレス", metrics: [("重量", "kg")])
        let row = makeExercise("ローイング", metrics: [("重量", "kg")])
        addWorkout(day: "2026-11-15", exercise: row, sets: [[row.metrics[0]: 40_000]])

        let series = WorkoutAnalysis.series(for: bench, in: try context.fetch(FetchDescriptor<Workout>()))
        XCTAssertEqual(series.count, 1)
        XCTAssertTrue(series[0].points.isEmpty, "別の種目の記録は含めない")
        XCTAssertNil(series[0].firstDay, "まだ記録の無い項目は未記録として選べる")
    }

    func testFormattingAndChartDate() {
        XCTAssertEqual(WorkoutAnalysis.formatted(62_500), "62.5")
        XCTAssertEqual(WorkoutAnalysis.formatted(1), "0.001")
        XCTAssertEqual(WorkoutAnalysis.formatted(70_000), "70")

        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        for calendar in [tokyo, newYork] {
            let date = WorkoutAnalysis.chartDate(for: "2026-12-01", calendar: calendar)!
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            XCTAssertEqual([components.year, components.month, components.day], [2026, 12, 1], "利用者の暦で同じ日になる")
        }
        XCTAssertNil(WorkoutAnalysis.chartDate(for: "不正"))
    }
}

/// 分析画面の体重の変化量の表示（FR-07）
final class AnalysisBodyWeightTextTests: XCTestCase {
    func testSignedWeightChange() {
        XCTAssertEqual(AnalysisView.signedWeight(-1_200), "-1.2kg")
        XCTAssertEqual(AnalysisView.signedWeight(500), "+0.5kg")
        XCTAssertEqual(AnalysisView.signedWeight(0), "±0kg")
    }
}
