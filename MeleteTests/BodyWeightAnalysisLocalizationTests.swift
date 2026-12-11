import XCTest
@testable import Melete

/// BodyWeightView / AnalysisView の固定表示文言を実カタログで確認する。
final class BodyWeightAnalysisLocalizationTests: XCTestCase {
    private let english = Localizer(language: .english, showsMissingKeys: true)
    private let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    func testBodyWeightActionsAndWarningsInBothLanguages() {
        XCTAssertEqual(english.string("common.save"), "Save")
        XCTAssertEqual(japanese.string("common.save"), "保存")
        XCTAssertEqual(english.string("weight.delete.accessibility"), "Delete body weight for %@")
        XCTAssertEqual(japanese.string("weight.delete.accessibility"), "%@の体重を削除")
        XCTAssertEqual(english.format("weight.delete.confirm.message", "SYNTH-DAY", "65.4kg"),
                       "Delete the body weight entry for SYNTH-DAY (65.4kg)? This cannot be undone.")
        XCTAssertEqual(japanese.format("weight.delete.confirm.message", "SYNTH-DAY", "65.4kg"),
                       "SYNTH-DAYの65.4kgを削除します。削除した内容は元に戻せません。")
        XCTAssertEqual(english.format("weight.overwrite.message", "SYNTH-DAY", "65.4kg"),
                       "There is already a body weight entry for SYNTH-DAY (65.4kg). Only one entry is allowed per day. Replacing it will permanently remove the existing value.")
        XCTAssertEqual(japanese.format("weight.overwrite.message", "SYNTH-DAY", "65.4kg"),
                       "SYNTH-DAYには65.4kgの記録があります。体重は1日1件なので、上書きすると元の値は残りません。")
    }

    func testWeightAndAnalysisLabelsInBothLanguages() {
        let expected: [(String, String, String)] = [
            ("weight.chart.trend", "Trend", "推移"),
            ("weight.chart.date", "Measurement Date", "測定日"),
            ("analysis.chart.date", "Workout Date", "実施日"),
            ("weight.chart.weightAxis", "Body Weight (kg)", "体重（kg）"),
            ("analysis.metric", "Metric", "項目"),
            ("analysis.trend.empty", "No values recorded for this metric yet.", "この項目の数値の記録はまだありません。"),
            ("analysis.weight.latest", "Latest", "最新"),
            ("analysis.weight.minimum", "Minimum", "最小"),
            ("analysis.weight.maximum", "Maximum", "最大"),
            ("analysis.weight.changePeriod", "Change over period", "期間の変化"),
            ("analysis.weight.note", "Body weight is recorded once per day. It is stored separately from workouts and does not count as a workout day.", "体重は1日1件です。運動の記録とは別に保存し、運動した日には数えません。"),
            ("analysis.weight.empty", "No body weight records yet", "体重の記録はまだありません"),
            ("analysis.weight.emptyHint", "Log body weight from the sidebar to see its progress here.", "サイドバーの「体重」から記録すると、ここで推移を確認できます。"),
            ("analysis.weight.unavailable", "Body weight progress is unavailable because the data could not be opened.", "体重のデータを開けていないため、体重の推移は表示できません。")
        ]
        for (key, en, ja) in expected {
            XCTAssertEqual(english.string(key), en, "en: \(key)")
            XCTAssertEqual(japanese.string(key), ja, "ja: \(key)")
            XCTAssertTrue(english.hasTranslation(key))
            XCTAssertTrue(japanese.hasTranslation(key))
        }
        XCTAssertNotEqual(english.string("weight.chart.date"), english.string("analysis.chart.date"))
        XCTAssertNotEqual(japanese.string("weight.chart.date"), japanese.string("analysis.chart.date"))
        XCTAssertEqual(english.format("analysis.weight.since", "SYNTH-DAY"), "Since SYNTH-DAY")
        XCTAssertEqual(japanese.format("analysis.weight.since", "SYNTH-DAY"), "SYNTH-DAYから")
    }

    func testBodyWeightValidationAndWriteErrorsInBothLanguages() {
        XCTAssertEqual(BodyWeightWritingErrorText.message(for: BodyWeightWritingError.invalidValue, operation: .save, localizer: english),
                       "Enter a number greater than 0 and less than 1,000, with up to two decimal places.")
        XCTAssertEqual(BodyWeightWritingErrorText.message(for: BodyWeightWritingError.invalidValue, operation: .save, localizer: japanese),
                       "体重は0より大きく1000未満の数値（小数第2位まで）で入力してください。")
        for operation in [BodyWeightWritingErrorText.Operation.save, .overwrite, .delete] {
            let enBusy = BodyWeightWritingErrorText.message(for: StoreWriteLockError.busy, operation: operation, localizer: english)
            let jaBusy = BodyWeightWritingErrorText.message(for: StoreWriteLockError.busy, operation: operation, localizer: japanese)
            XCTAssertTrue(enBusy.contains("Nothing was"), enBusy)
            XCTAssertTrue(jaBusy.contains("していません。"), jaBusy)
            let enChanged = BodyWeightWritingErrorText.message(for: BodyWeightWritingError.changed, operation: operation, localizer: english)
            let jaChanged = BodyWeightWritingErrorText.message(for: BodyWeightWritingError.changed, operation: operation, localizer: japanese)
            XCTAssertTrue(enChanged.contains("Nothing was"), enChanged)
            XCTAssertTrue(jaChanged.contains("していません。"), jaChanged)
            XCTAssertTrue(english.hasTranslation("weight.writeError.\(operation == .save ? "save" : operation == .overwrite ? "overwrite" : "delete").storeBusy"))
        }
        let unknown = NSError(domain: "SYNTHETIC-SECRET", code: 1, userInfo: [NSLocalizedDescriptionKey: "synthetic unknown error"])
        XCTAssertEqual(BodyWeightWritingErrorText.message(for: unknown, operation: .delete, localizer: english), "synthetic unknown error")
        XCTAssertEqual(BodyWeightWritingErrorText.message(for: BodyWeightWritingErrorTextTestError(), operation: .delete, localizer: japanese),
                       BodyWeightWritingErrorTextTestError().localizedDescription)
    }
}

private struct BodyWeightWritingErrorTextTestError: LocalizedError {
    var errorDescription: String? { "synthetic unknown error" }
}
