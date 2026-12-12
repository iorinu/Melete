import XCTest
@testable import Melete

/// BodyWeightView / AnalysisView の固定表示文言を実カタログで確認する。
final class BodyWeightAnalysisLocalizationTests: XCTestCase {
    private let english = Localizer(language: .english, showsMissingKeys: true)
    private let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    func testBodyWeightActionsAndWarningsInBothLanguages() {
        LocalizationAssertion.equal(english.string("common.save"), "Save", key: "common.save", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.string("common.save"), "保存", key: "common.save", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(english.string("weight.delete.accessibility"), "Delete body weight for %@", key: "weight.delete.accessibility", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.string("weight.delete.accessibility"), "%@の体重を削除", key: "weight.delete.accessibility", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(english.format("weight.delete.confirm.message", "SYNTH-DAY", "65.4kg"), "Delete the body weight entry for SYNTH-DAY (65.4kg)? This cannot be undone.", key: "weight.delete.confirm.message", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.format("weight.delete.confirm.message", "SYNTH-DAY", "65.4kg"), "SYNTH-DAYの65.4kgを削除します。削除した内容は元に戻せません。", key: "weight.delete.confirm.message", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(english.format("weight.overwrite.message", "SYNTH-DAY", "65.4kg"), "There is already a body weight entry for SYNTH-DAY (65.4kg). Only one entry is allowed per day. Replacing it will permanently remove the existing value.", key: "weight.overwrite.message", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.format("weight.overwrite.message", "SYNTH-DAY", "65.4kg"), "SYNTH-DAYには65.4kgの記録があります。体重は1日1件なので、上書きすると元の値は残りません。", key: "weight.overwrite.message", language: .japanese, localizer: japanese)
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
            LocalizationAssertion.equal(english.string(key), en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(japanese.string(key), ja, key: key, language: .japanese, localizer: japanese)
        }
        // 体重画面と分析画面のグラフの日付ラベルは別のキー（訳が欠落してもキーが違うので比較は成り立つ）
        XCTAssertNotEqual(english.string("weight.chart.date"), english.string("analysis.chart.date"))
        XCTAssertNotEqual(japanese.string("weight.chart.date"), japanese.string("analysis.chart.date"))
        LocalizationAssertion.equal(english.format("analysis.weight.since", "SYNTH-DAY"), "Since SYNTH-DAY", key: "analysis.weight.since", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.format("analysis.weight.since", "SYNTH-DAY"), "SYNTH-DAYから", key: "analysis.weight.since", language: .japanese, localizer: japanese)
    }

    func testBodyWeightValidationAndWriteErrorsInBothLanguages() {
        LocalizationAssertion.equal(BodyWeightWritingErrorText.message(for: BodyWeightWritingError.invalidValue, operation: .save, localizer: english),
                       "Enter a number greater than 0 and less than 1,000, with up to two decimal places.", key: "weight.validation.value", language: .english, localizer: english)
        LocalizationAssertion.equal(BodyWeightWritingErrorText.message(for: BodyWeightWritingError.invalidValue, operation: .save, localizer: japanese),
                       "体重は0より大きく1000未満の数値（小数第2位まで）で入力してください。", key: "weight.validation.value", language: .japanese, localizer: japanese)
        for operation in [BodyWeightWritingErrorText.Operation.save, .overwrite, .delete] {
            let enBusy = BodyWeightWritingErrorText.message(for: StoreWriteLockError.busy, operation: operation, localizer: english)
            let jaBusy = BodyWeightWritingErrorText.message(for: StoreWriteLockError.busy, operation: operation, localizer: japanese)
            let operationKey = operation == .save ? "save" : operation == .overwrite ? "overwrite" : "delete"
            let busyKey = "weight.writeError.\(operationKey).storeBusy"
            let busyEnglish = operation == .save ? "Another Melete is saving. Nothing was saved. Wait a moment and try again." : operation == .overwrite ? "Another Melete is saving. Nothing was overwritten. Wait a moment and try again." : "Another Melete is saving. Nothing was deleted. Wait a moment and try again."
            let busyJapanese = operation == .save ? "別のMeleteが保存中です。保存していません。少し待ってからもう一度お試しください。" : operation == .overwrite ? "別のMeleteが保存中です。上書きしていません。少し待ってからもう一度お試しください。" : "別のMeleteが保存中です。削除していません。少し待ってからもう一度お試しください。"
            LocalizationAssertion.equal(enBusy, busyEnglish, key: busyKey, language: .english, localizer: english)
            LocalizationAssertion.equal(jaBusy, busyJapanese, key: busyKey, language: .japanese, localizer: japanese)
            let enChanged = BodyWeightWritingErrorText.message(for: BodyWeightWritingError.changed, operation: operation, localizer: english)
            let jaChanged = BodyWeightWritingErrorText.message(for: BodyWeightWritingError.changed, operation: operation, localizer: japanese)
            let changedKey = "weight.writeError.\(operationKey).changed"
            let changedEnglish = operation == .save ? "The body weight entry changed after you reviewed it. Nothing was saved. Reopen the screen and try again." : operation == .overwrite ? "The body weight entry changed after you reviewed it. Nothing was overwritten. Reopen the screen and try again." : "The body weight entry changed after you reviewed it. Nothing was deleted. Reopen the screen and try again."
            let changedJapanese = operation == .save ? "体重の記録が確認した後に変更されています。保存していません。画面を開き直してからもう一度お試しください。" : operation == .overwrite ? "体重の記録が確認した後に変更されています。上書きしていません。画面を開き直してからもう一度お試しください。" : "体重の記録が確認した後に変更されています。削除していません。画面を開き直してからもう一度お試しください。"
            LocalizationAssertion.equal(enChanged, changedEnglish, key: changedKey, language: .english, localizer: english)
            LocalizationAssertion.equal(jaChanged, changedJapanese, key: changedKey, language: .japanese, localizer: japanese)
        }
        // 扱わないエラーは、エラー自身の説明を出さず、表示言語の汎用の文にする
        let unknown = NSError(domain: "SYNTHETIC-SECRET", code: 1, userInfo: [NSLocalizedDescriptionKey: "synthetic unknown error"])
        let enUnknown = BodyWeightWritingErrorText.message(for: unknown, operation: .delete, localizer: english)
        let jaUnknown = BodyWeightWritingErrorText.message(for: BodyWeightWritingErrorTextTestError(), operation: .delete, localizer: japanese)
        LocalizationAssertion.equal(enUnknown, unexpectedErrorEnglish, key: "common.error.unexpected", language: .english, localizer: english)
        LocalizationAssertion.equal(jaUnknown, unexpectedErrorJapanese, key: "common.error.unexpected", language: .japanese, localizer: japanese)
        XCTAssertFalse(enUnknown.contains("synthetic unknown error"))
        XCTAssertFalse(jaUnknown.contains("synthetic unknown error"))
    }
}

private struct BodyWeightWritingErrorTextTestError: LocalizedError {
    var errorDescription: String? { "synthetic unknown error" }
}
