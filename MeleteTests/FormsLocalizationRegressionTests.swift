import XCTest
@testable import Melete

/// Forms.swift が使う表示リソースを、アプリの実カタログから日英で確認する。
/// 固定文字列の期待値を使い、翻訳キー自体が表示される欠落も検出する。
final class FormsLocalizationRegressionTests: XCTestCase {
    func testWorkoutFormLabelsAndDeletionMessagesInEnglishAndJapanese() {
        let cases: [(AppLanguage, String, String, String, String, String)] = [
            (
                .english,
                "Bench press",
                "kg",
                "Weight (kg)*",
                "Weight: 72.5 kg",
                "Date: 2026-04-03\nExercise: Bench press\nSet 2: Weight: 72.5 kg\nThis is the last set, so the exercise record will also be deleted.\nThe workout and other exercise records will remain.\nThis deletion cannot be undone."
            ),
            (
                .japanese,
                "ベンチプレス",
                "kg",
                "Weight（kg）*",
                "Weight: 72.5kg",
                "対象日: 2026-04-03\n種目: ベンチプレス\nセット 2: Weight: 72.5kg\n最後のセットのため種目記録も削除されます。\nWorkoutと他の種目記録は残ります。\n削除後は元に戻せません。"
            )
        ]

        for (language, exercise, unit, expectedMetric, expectedValue, expectedDeletion) in cases {
            let localizer = Localizer(language: language, showsMissingKeys: true)

            XCTAssertEqual(localizer.format("form.workout.metric.label", "Weight", unit, "*"), expectedMetric, "\(language)")
            XCTAssertEqual(localizer.string("form.workout.value.integer"), language == .english ? "Non-negative integer" : "0以上の整数", "\(language)")
            XCTAssertEqual(localizer.format("form.workout.valueSummary", "Weight", "72.5", unit), expectedValue, "\(language)")

            let deletionMessage = localizer.format(
                "form.workout.confirmDeleteSet.message",
                "2026-04-03",
                exercise,
                2,
                expectedValue,
                localizer.string("form.workout.deleteSet.lastSetEffect"),
                localizer.string("form.workout.deleteSet.workoutRemains"),
                localizer.string("form.workout.deletion.irreversible")
            )
            XCTAssertEqual(deletionMessage, expectedDeletion, "\(language)")
        }
    }
}
