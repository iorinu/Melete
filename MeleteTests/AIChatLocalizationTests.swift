import XCTest
@testable import Melete

/// AIWorkoutChatView.swift のチャット入力・デモの案内・外部送信の許可の文言を、実カタログから日英で確認する。
/// 送る内容・送らない場合の扱い（何も送らず保存しない）・送らないもの（達成の状況・体重の記録）の意味が
/// 両言語に残っていることも確かめる。会話の文は合成値で、翻訳せずにそのまま差し込まれることを確かめる。
final class AIChatLocalizationTests: XCTestCase {
    private let english = Localizer(language: .english, showsMissingKeys: true)
    private let japanese = Localizer(language: .japanese, showsMissingKeys: true)

    // MARK: - 入力欄・状態・デモの案内

    func testInputStatusAndFooterInEnglishAndJapanese() {
        LocalizationAssertion.equal(AIWorkoutChatText.inputPlaceholder(isDemo: false, localizer: english), "Describe a workout, body weight, or goal…", key: "chat.input.placeholder", language: .english, localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.inputPlaceholder(isDemo: false, localizer: japanese), "運動・体重・目標の内容を入力…", key: "chat.input.placeholder", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(AIWorkoutChatText.inputPlaceholder(isDemo: true, localizer: english), "Describe a workout…", key: "chat.input.placeholder.demo", language: .english, localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.inputPlaceholder(isDemo: true, localizer: japanese), "運動内容を入力…", key: "chat.input.placeholder.demo", language: .japanese, localizer: japanese)

        LocalizationAssertion.equal(AIWorkoutChatText.status(isCancelling: false, localizer: english), "Sending…", key: "chat.status.sending", language: .english, localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.status(isCancelling: false, localizer: japanese), "送信中…", key: "chat.status.sending", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(AIWorkoutChatText.status(isCancelling: true, localizer: english), "Cancelling. Confirming that the request has stopped…", key: "chat.status.cancelling", language: .english, localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.status(isCancelling: true, localizer: japanese), "取消中です。停止を確認しています…", key: "chat.status.cancelling", language: .japanese, localizer: japanese)

        LocalizationAssertion.equal(
            AIWorkoutChatText.footer(isDemo: false, localizer: english),
            "What you send goes to the connected AI service. Records are saved only if you approve them on the review screen.",
            key: "chat.footer", language: .english, localizer: english
        )
        LocalizationAssertion.equal(
            AIWorkoutChatText.footer(isDemo: false, localizer: japanese),
            "送信内容はAI接続先に送られます。記録は確認画面で承認した場合にのみ保存されます。",
            key: "chat.footer", language: .japanese, localizer: japanese
        )
        LocalizationAssertion.equal(
            AIWorkoutChatText.footer(isDemo: true, localizer: english),
            "This is a demo, so nothing is sent externally. Records are saved to demo memory only if you approve them on the review screen.",
            key: "chat.footer.demo", language: .english, localizer: english
        )
        LocalizationAssertion.equal(
            AIWorkoutChatText.footer(isDemo: true, localizer: japanese),
            "デモのため外部へは送信しません。記録は確認画面で承認した場合にのみ、デモ用メモリへ保存されます。",
            key: "chat.footer.demo", language: .japanese, localizer: japanese
        )

        LocalizationAssertion.equal(
            AIWorkoutChatText.emptyDescription(isDemo: false, localizer: english),
            "Describe a workout or body weight entry, a goal to create, or a change or deletion of any of these. The AI asks questions if needed and shows suggestions on a review screen. Body weight records are not sent to the AI.",
            key: "chat.empty.description", language: .english, localizer: english
        )
        LocalizationAssertion.equal(
            AIWorkoutChatText.emptyDescription(isDemo: false, localizer: japanese),
            "運動や体重の記録、目標の作成と、それらの修正・削除を入力すると、必要に応じて質問し、候補を確認画面に表示します。体重の記録はAIへ送りません。",
            key: "chat.empty.description", language: .japanese, localizer: japanese
        )
        LocalizationAssertion.equal(
            AIWorkoutChatText.emptyDescription(isDemo: true, localizer: japanese),
            "依頼を入力すると、固定の台本で質問し、合成値の記録候補を確認画面に表示します。入力内容は読み取りません。",
            key: "chat.empty.description.demo", language: .japanese, localizer: japanese
        )
    }

    func testButtonsAndDemoBannerInEnglishAndJapanese() {
        let expected: [(String, String, String)] = [
            ("chat.empty.title", "Log Workouts by Chat", "運動をチャットで記録"),
            ("chat.send", "Send", "送信"),
            ("chat.cancelRequest", "Cancel", "取消"),
            ("chat.discardConversation", "Discard Conversation", "会話を破棄"),
            ("chat.input.answerPrompt", "Enter your answer to the question", "質問への回答を入力"),
            ("chat.review.reopen", "Open Review Screen", "確認画面を開く"),
            ("chat.permission.decline", "Don't Send", "送らない"),
            ("chat.recentWorkouts.permission.send", "Send Records", "記録を送る"),
            ("chat.goals.permission.send", "Send Goals", "目標を送る"),
            ("chat.demo.banner.title", "Demo (Synthetic AI, No External Connection)", "デモ（合成AI・外部通信なし）"),
            ("chat.demo.banner.v2Note",
             "Uses V1-format demo memory, separate from the V2 test store. Nothing is saved as V2.",
             "V2検証用ストアとは別の、V1形式のデモ用メモリを使います。V2としては保存しません。"),
            // 音声入力は既存の共通キーを使い回す（文言を重複させない）
            ("common.dictation", "Dictation", "音声入力"),
            ("common.dictation.help", "Dictation (macOS)", "音声入力（macOS標準）")
        ]
        for (key, en, ja) in expected {
            LocalizationAssertion.equal(english.string(key), en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(japanese.string(key), ja, key: key, language: .japanese, localizer: japanese)
        }

        // デモの案内は、実際のAIに接続しないこと・入力を読まないこと・デモ用メモリにだけ保存して閉じると消えることを両言語で示す
        LocalizationAssertion.equal(english.string("chat.demo.banner.body"), "Not connected to a real AI. Responses follow a fixed script, and what you type is not read. Approved records are saved only to demo memory in this window, don't appear in your regular history, and are erased when you close the window.", localizer: english)
        LocalizationAssertion.equal(japanese.string("chat.demo.banner.body"), "実際のAIには接続していません。固定の台本で応答し、入力内容は読み取りません。承認した記録はこのウィンドウ内のデモ用メモリにだけ保存され、通常の履歴には反映されず、ウィンドウを閉じると消えます。", localizer: japanese)
        LocalizationAssertion.equal(japanese.string("chat.demo.reviewNotice"), "デモ: 数値は固定の合成値で、チャットの入力内容は反映されていません。承認するとこのウィンドウ内のデモ用メモリにだけ保存し、通常の履歴には反映されません。ウィンドウを閉じると消えます。", localizer: japanese)
    }

    // MARK: - 外部送信の許可

    func testRecentWorkoutsPermissionKeepsSentFieldsAndDeclineMeaning() {
        let days = AIWorkoutProposalLimits.recentWorkoutDays
        XCTAssertEqual(days, 14)

        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsPermissionTitle(localizer: english), "The AI is asking for your workout records from the last 14 days", localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsPermissionTitle(localizer: japanese), "AIが直近14日の運動記録を求めています", localizer: japanese)
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsPermissionBody(localizer: english), "To edit or delete records, choose whether to send your workout records from the last 14 days, including today (date, exercise name, set values and units, record IDs). If you choose not to send them, nothing is sent and nothing is saved.", localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsPermissionBody(localizer: japanese), "記録の修正・削除のために、今日を含む直近14日の運動記録（日付・種目名・セットの値と単位・記録のID）を送ってよいか選んでください。送らない場合は何も送らず、何も保存しません。", localizer: japanese)
    }

    func testGoalsPermissionKeepsSentFieldsAndExcludedData() {
        LocalizationAssertion.equal(english.string("chat.goals.permission.title"), "The AI is asking for your goal list", localizer: english)
        LocalizationAssertion.equal(japanese.string("chat.goals.permission.title"), "AIが目標の一覧を求めています", localizer: japanese)
        LocalizationAssertion.equal(english.string("chat.goals.permission.body"), "To edit or delete goals, choose whether to send your goal list. For each goal, it sends the type, creation date, and ID, plus details that depend on the type. Exercise: exercise name and ID; metric name, ID, and unit with the target value; the condition, if set (same details); deadline. Body Weight: target weight and unit, direction (decrease or increase), deadline. Frequency: days per week. Consistency: days per week, months, start date, deadline (end date). Achievement status and body weight records (including the starting weight of a body weight goal) are not sent. If you choose not to send it, nothing is sent and nothing is saved.", localizer: english)
        LocalizationAssertion.equal(japanese.string("chat.goals.permission.body"), "目標の修正・削除のために、目標の一覧を送ってよいか選んでください。各目標の種類・作成日・IDと、種類に応じて次の内容を送ります。種目：種目の名前とID、項目の名前・ID・単位と目標の値、条件（付けた場合。同じ内容）、期限。体重：目標の体重と単位、方向（減らす・増やす）、期限。頻度：週の日数。継続：週の日数、月数、開始日、期限（終了日）。達成の状況と体重の記録（体重の目標の開始時の体重を含む）は送りません。送らない場合は何も送らず、何も保存しません。", localizer: japanese)
    }

    // MARK: - 数量の複数形

    func testRecentWorkoutDayCountsUsePluralsInEnglishAndJapanese() {
        // 1日（単数）と、現行の14日（複数）の両方を確かめる
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsToggle(days: 1, localizer: english), "Send records from the last 1 day (when asking to edit or delete records)", localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsToggle(localizer: english), "Send records from the last 14 days (when asking to edit or delete records)", localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsToggle(days: 1, localizer: japanese), "直近1日の記録を送る（記録の修正・削除を頼むとき）", localizer: japanese)
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsToggle(localizer: japanese), "直近14日の記録を送る（記録の修正・削除を頼むとき）", localizer: japanese)

        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsToggleHelp(days: 1, localizer: english), "Workout records from the last 1 day, including today, are attached only to messages sent while this is on. It turns off after sending.", localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsToggleHelp(localizer: english), "Workout records from the last 14 days, including today, are attached only to messages sent while this is on. It turns off after sending.", localizer: english)
        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsToggleHelp(localizer: japanese), "オンにした送信にだけ、今日を含む直近14日の運動記録を付けます。送信するとオフに戻ります。", localizer: japanese)

        LocalizationAssertion.equal(AIWorkoutChatText.recentWorkoutsPermissionTitle(days: 1, localizer: english), "The AI is asking for your workout records from the last 1 day", localizer: english)
        LocalizationAssertion.contains(AIWorkoutChatText.recentWorkoutsPermissionBody(days: 1, localizer: english),
                                       "from the last 1 day, including today", localizer: english)
    }

    func testDemoSavedCountUsesPluralsForZeroOneAndMany() {
        let expected: [(Int, String, String)] = [
            (0, "0 records saved in this demo (demo memory only)", "このデモで保存した記録: 0件（デモ用メモリ内のみ）"),
            (1, "1 record saved in this demo (demo memory only)", "このデモで保存した記録: 1件（デモ用メモリ内のみ）"),
            (2, "2 records saved in this demo (demo memory only)", "このデモで保存した記録: 2件（デモ用メモリ内のみ）")
        ]
        for (count, en, ja) in expected {
            LocalizationAssertion.equal(AIWorkoutChatText.demoSavedCount(count, localizer: english), en, localizer: english)
            LocalizationAssertion.equal(AIWorkoutChatText.demoSavedCount(count, localizer: japanese), ja, localizer: japanese)
        }
    }

    // MARK: - 吹き出しの読み上げ

    func testMessageAccessibilityLabelKeepsConversationTextUntranslated() {
        // 会話の文は合成値。% を含んでも書式として解釈されず、そのまま差し込まれる
        let text = "合成メッセージ 40kg × 8 (100%)"
        let expected: [(AIWorkoutChatText.Speaker, String, String)] = [
            (.user, "You: \(text)", "あなた: \(text)"),
            (.assistant, "AI question: \(text)", "AIの質問: \(text)"),
            (.demo, "Demo question: \(text)", "デモの質問: \(text)")
        ]
        for (speaker, en, ja) in expected {
            LocalizationAssertion.equal(AIWorkoutChatText.messageAccessibilityLabel(speaker: speaker, text: text, localizer: english), en, localizer: english)
            LocalizationAssertion.equal(AIWorkoutChatText.messageAccessibilityLabel(speaker: speaker, text: text, localizer: japanese), ja, localizer: japanese)
        }
    }

    func testMessageAccessibilityLabelAllowsTranslationsToReorderValues() throws {
        // テスト専用の翻訳（一時フォルダの ja.lproj）で、話し手と本文の順番を入れ替えられることを確かめる
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIChatLocalizationTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lproj = root.appendingPathComponent("ja.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        let strings = """
        "chat.message.accessibility" = "%2$@ (%1$@)";
        "chat.message.speaker.user" = "SPEAKER";
        """
        try strings.write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        let bundle = try XCTUnwrap(Bundle(path: root.path))
        let reordered = Localizer(language: .japanese, bundle: bundle, showsMissingKeys: true)

        XCTAssertEqual(
            AIWorkoutChatText.messageAccessibilityLabel(speaker: .user, text: "SYNTHETIC TEXT", localizer: reordered),
            "SYNTHETIC TEXT (SPEAKER)"
        )
    }

    // MARK: - 拒否と承認結果

    func testBodyWeightAndGoalErrorsHaveEnglishAndJapaneseDescriptions() {
        let bodyWeight: [(AIBodyWeightError, String, String)] = [
            (.unavailable, "Body weight data couldn't be opened, so body weight records can't be created, changed, or deleted. Nothing has been saved.", "体重のデータを開けていないため、体重の記録・修正・削除はできません。何も保存していません。"),
            (.unsavedContext, "There are unsaved changes to body weight data. Reopen the Body Weight screen and try again.", "体重に未保存の変更があります。体重の画面を開き直してから、もう一度依頼してください。"),
            (.invalidDay, "The body weight measurement date couldn't be read. Nothing has been saved.", "体重の測定日を読み取れませんでした。何も保存していません。"),
            (.futureDay, "Body weight can't be recorded for a future date. Nothing has been saved.", "未来の日付には体重を記録できません。何も保存していません。"),
            (.invalidValue, "Enter a body weight greater than 0 and less than 1,000, with up to two decimal places. Nothing has been saved.", "体重は0より大きく1000未満の数値（小数第2位まで）で依頼してください。何も保存していません。"),
            (.unitMismatch, "Body weight is recorded only in kg. No conversion was made and saving was stopped. Please use kg.", "体重の単位はkgだけです。換算せずに保存を中止しました。kgで依頼してください。"),
            (.notFound, "There is no body weight record for that day. Nothing has been deleted.", "その日の体重の記録はありません。何も削除していません。"),
            (.noChange, "The body weight for that day already has this value. Nothing has been changed.", "その日の体重はすでに同じ値です。何も変更していません。"),
            (.stale, "The body weight for that day changed elsewhere after you reviewed it. Nothing has been saved. Please try again.", "確認した後に、その日の体重が別の場所で変更されています。何も保存していません。もう一度依頼してください。"),
            (.notPending, "This review is already finished. Start a new request.", "この確認は終わっています。新しく依頼してください。")
        ]
        for (error, en, ja) in bodyWeight {
            let key = bodyWeightErrorKey(error)
            LocalizationAssertion.equal(error.errorDescription(localizer: english) ?? "", en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(error.errorDescription(localizer: japanese) ?? "", ja, key: key, language: .japanese, localizer: japanese)
        }

        let goals: [(AIGoalError, String, String)] = [
            (.unavailable, "Goal data couldn't be opened, so goals can't be created, changed, or deleted. Nothing has been saved.", "目標のデータを開けていないため、目標の作成・修正・削除はできません。何も保存していません。"),
            (.unsavedContext, "There are unsaved changes to goals. Reopen the Goals screen and try again.", "目標に未保存の変更があります。目標の画面を開き直してから、もう一度依頼してください。"),
            (.unknownGoal, "The target goal couldn't be found. Nothing has been saved. Please try again.", "対象の目標が見つかりませんでした。何も保存していません。もう一度依頼してください。"),
            (.kindChange, "A goal's type can't be changed. Delete the current goal before asking to create a new one. Nothing has been saved.", "目標の種類は変えられません。今の目標を削除してから、新しく作るよう依頼してください。何も保存していません。"),
            (.unknownExercise, "The goal's exercise doesn't match a registered, non-archived exercise. Nothing has been saved.", "目標の種目が、登録済みの種目（アーカイブしていないもの）に当てはまりませんでした。何も保存していません。"),
            (.unknownMetric, "The goal's metric doesn't match a metric recorded for that exercise. Nothing has been saved.", "目標の項目が、種目の記録項目に当てはまりませんでした。何も保存していません。"),
            (.unitMismatch, "The goal's unit doesn't match the metric's unit. No conversion was made and saving was stopped.", "目標の単位が記録項目と一致しません。換算せずに保存を中止しました。"),
            (.invalidValue, "The goal value is invalid (exercise targets must be greater than 0; body weight must be greater than 0 and less than 1,000, with up to two decimal places). Nothing has been saved.", "目標の値が正しくありません（種目の目標は0より大きい数値、体重は0より大きく1000未満で小数第2位まで）。何も保存していません。"),
            (.invalidDeadline, "The goal deadline couldn't be read. Nothing has been saved.", "目標の期限を読み取れませんでした。何も保存していません。"),
            (.pastDeadline, "Set the deadline to today or a later date. Nothing has been saved.", "期限は今日以降の日付にしてください。何も保存していません。"),
            (.invalidDirection, "The body weight goal direction (decrease or increase) couldn't be read. Nothing has been saved.", "体重の目標の方向（減らす・増やす）を読み取れませんでした。何も保存していません。"),
            (.invalidCount, "Specify 1–7 days per week, or 1–24 months for a consistency goal. Nothing has been saved.", "週の日数は1〜7日、継続の月数は1〜24か月で依頼してください。何も保存していません。"),
            (.noChange, "The goal is already the same. Nothing has been changed.", "目標の内容が今と同じです。何も変更していません。"),
            (.stale, "The target goal changed elsewhere after you reviewed it. Nothing has been saved. Please try again.", "確認した後に、対象の目標が別の場所で変更されています。何も保存していません。もう一度依頼してください。"),
            (.notPending, "This review is already finished. Start a new request.", "この確認は終わっています。新しく依頼してください。")
        ]
        for (error, en, ja) in goals {
            let key = goalErrorKey(error)
            LocalizationAssertion.equal(error.errorDescription(localizer: english) ?? "", en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(error.errorDescription(localizer: japanese) ?? "", ja, key: key, language: .japanese, localizer: japanese)
        }
    }

    private func bodyWeightErrorKey(_ error: AIBodyWeightError) -> String {
        switch error {
        case .unavailable: "chat.error.bodyWeight.unavailable"
        case .unsavedContext: "chat.error.bodyWeight.unsavedContext"
        case .invalidDay: "chat.error.bodyWeight.invalidDay"
        case .futureDay: "chat.error.bodyWeight.futureDay"
        case .invalidValue: "chat.error.bodyWeight.invalidValue"
        case .unitMismatch: "chat.error.bodyWeight.unitMismatch"
        case .notFound: "chat.error.bodyWeight.notFound"
        case .noChange: "chat.error.bodyWeight.noChange"
        case .stale: "chat.error.bodyWeight.stale"
        case .notPending: "chat.error.bodyWeight.notPending"
        }
    }

    private func goalErrorKey(_ error: AIGoalError) -> String {
        switch error {
        case .unavailable: "chat.error.goal.unavailable"
        case .unsavedContext: "chat.error.goal.unsavedContext"
        case .unknownGoal: "chat.error.goal.unknownGoal"
        case .kindChange: "chat.error.goal.kindChange"
        case .unknownExercise: "chat.error.goal.unknownExercise"
        case .unknownMetric: "chat.error.goal.unknownMetric"
        case .unitMismatch: "chat.error.goal.unitMismatch"
        case .invalidValue: "chat.error.goal.invalidValue"
        case .invalidDeadline: "chat.error.goal.invalidDeadline"
        case .pastDeadline: "chat.error.goal.pastDeadline"
        case .invalidDirection: "chat.error.goal.invalidDirection"
        case .invalidCount: "chat.error.goal.invalidCount"
        case .noChange: "chat.error.goal.noChange"
        case .stale: "chat.error.goal.stale"
        case .notPending: "chat.error.goal.notPending"
        }
    }

    func testDeclineAndGoalNoticesInEnglishAndJapanese() {
        // 期待値はカタログから読まず、文字列で直接書く（カタログ側の変更を検出するため）
        let expected: [(String, String, String)] = [
            ("chat.recentWorkouts.declined",
             "Canceled without sending your recent workout records. Nothing has been saved.",
             "直近の記録を送らずに取り消しました。何も保存していません。"),
            ("chat.goals.declined",
             "Canceled without sending your goal list. Nothing has been saved.",
             "目標の一覧を送らずに取り消しました。何も保存していません。"),
            ("chat.goal.notice.created", "Goal created.", "目標を作成しました。"),
            ("chat.goal.notice.updated", "Goal updated.", "目標を修正しました。"),
            ("chat.goal.notice.deleted", "Goal deleted.", "目標を削除しました。")
        ]
        for (key, en, ja) in expected {
            LocalizationAssertion.equal(english.string(key), en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(japanese.string(key), ja, key: key, language: .japanese, localizer: japanese)
        }
    }

    func testBodyWeightNoticesInsertDayAndValueInEachLanguageOrder() throws {
        // 日付と値（単位付き）は合成値。翻訳されず、そのまま差し込まれることを確かめる
        let day = "SYNTH-DAY-2001-02-03"
        let value = "65.4kg"

        let recordedEnglish = english.format("chat.bodyWeight.notice.recorded", day, value)
        let recordedJapanese = japanese.format("chat.bodyWeight.notice.recorded", day, value)
        let updatedEnglish = english.format("chat.bodyWeight.notice.updated", day, value)
        let updatedJapanese = japanese.format("chat.bodyWeight.notice.updated", day, value)
        let deletedEnglish = english.format("chat.bodyWeight.notice.deleted", day)
        let deletedJapanese = japanese.format("chat.bodyWeight.notice.deleted", day)

        LocalizationAssertion.equal(recordedEnglish, "Recorded your body weight for SYNTH-DAY-2001-02-03 (65.4kg).", key: "chat.bodyWeight.notice.recorded", language: .english, localizer: english)
        LocalizationAssertion.equal(recordedJapanese, "SYNTH-DAY-2001-02-03の体重（65.4kg）を記録しました。", key: "chat.bodyWeight.notice.recorded", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(updatedEnglish, "Changed your body weight for SYNTH-DAY-2001-02-03 to 65.4kg.", key: "chat.bodyWeight.notice.updated", language: .english, localizer: english)
        LocalizationAssertion.equal(updatedJapanese, "SYNTH-DAY-2001-02-03の体重を65.4kgに修正しました。", key: "chat.bodyWeight.notice.updated", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(deletedEnglish, "Deleted your body weight for SYNTH-DAY-2001-02-03.", key: "chat.bodyWeight.notice.deleted", language: .english, localizer: english)
        LocalizationAssertion.equal(deletedJapanese, "SYNTH-DAY-2001-02-03の体重を削除しました。", key: "chat.bodyWeight.notice.deleted", language: .japanese, localizer: japanese)

        // 日英とも、日付が値より前に来る（差し込みの順番が入れ替わっていない）
        // 訳が欠落している文は差し込みが行われないので確かめない（警告）
        for (text, localizer) in [(recordedEnglish, english), (recordedJapanese, japanese), (updatedEnglish, english), (updatedJapanese, japanese)]
        where LocalizationAssertion.isComparable(text, localizer: localizer) {
            let dayRange = try XCTUnwrap(text.range(of: day), text)
            let valueRange = try XCTUnwrap(text.range(of: value), text)
            XCTAssertLessThan(dayRange.lowerBound, valueRange.lowerBound, text)
        }

        // 記録・修正・削除が同じ文にならず区別できる。削除は値を含まない
        XCTAssertEqual(Set([recordedEnglish, updatedEnglish, deletedEnglish]).count, 3)
        XCTAssertEqual(Set([recordedJapanese, updatedJapanese, deletedJapanese]).count, 3)
        XCTAssertFalse(deletedEnglish.contains(value))
        XCTAssertFalse(deletedJapanese.contains(value))
    }

    // MARK: - カタログ

    func testNewChatKeysHaveBothTranslations() {
        let keys = [
            "chat.empty.title", "chat.empty.description", "chat.empty.description.demo",
            "chat.status.sending", "chat.status.cancelling", "chat.review.closed", "chat.review.reopen",
            "chat.input.answerPrompt", "chat.input.placeholder", "chat.input.placeholder.demo",
            "chat.cancelRequest", "chat.discardConversation", "chat.send", "chat.footer", "chat.footer.demo",
            "chat.recentWorkouts.toggle", "chat.recentWorkouts.toggle.help",
            "chat.recentWorkouts.permission.title", "chat.recentWorkouts.permission.body",
            "chat.recentWorkouts.permission.send", "chat.permission.decline",
            "chat.goals.permission.title", "chat.goals.permission.body", "chat.goals.permission.send",
            "chat.demo.banner.title", "chat.demo.banner.body", "chat.demo.banner.v2Note",
            "chat.demo.savedCount", "chat.demo.reviewNotice",
            "chat.message.accessibility", "chat.message.speaker.user", "chat.message.speaker.ai", "chat.message.speaker.demo"
        ]
        for key in keys {
            LocalizationAssertion.warnIfMissing(key: key, language: .english, localizer: english)
            LocalizationAssertion.warnIfMissing(key: key, language: .japanese, localizer: japanese)
        }
    }

    func testExistingChatTitleTranslationIsUnchanged() {
        // 既存のキーの翻訳を上書きしていないこと
        LocalizationAssertion.equal(english.string("chat.title"), "Log by Chat", localizer: english)
        LocalizationAssertion.equal(japanese.string("chat.title"), "チャットで記録", localizer: japanese)
    }

    func testCoordinatorErrorsHaveEnglishAndJapaneseMessages() {
        let expected: [(AIWorkoutChatError, String, String, String)] = [
            (.emptyMessage, "chat.error.emptyMessage", "Enter a request.", "依頼の内容を入力してください。"),
            (.busy, "chat.error.busy", "A request is in progress. Save or cancel it before trying again.", "進行中の依頼があります。保存またはキャンセルしてから、もう一度依頼してください。"),
            (.cancelled, "chat.error.cancelled", "The request was cancelled. Nothing has been saved.", "依頼を取り消しました。何も保存していません。"),
            (.providerFailed, "chat.error.providerFailed", "Communication with the AI failed. Nothing has been saved. Try again.", "AIとの通信に失敗しました。何も保存していません。もう一度依頼してください。"),
            (.service(.notSignedIn), "chat.error.service.notSignedIn", "You are not signed in to ChatGPT. Sign in from AI Connection in Settings (⌘,). Nothing has been saved.", "ChatGPTにログインしていません。設定（⌘,）の「AI接続」からログインしてください。何も保存していません。"),
            (.service(.signInRequired), "chat.error.service.signInRequired", "The ChatGPT connection is no longer valid. Sign out and sign in again from AI Connection in Settings (⌘,). Nothing has been saved.", "ChatGPTへの接続が無効になっています。設定（⌘,）の「AI接続」でログアウトしてから、ログインし直してください。何も保存していません。"),
            (.service(.usageLimitReached), "chat.error.service.usageLimitReached", "You have reached the ChatGPT usage limit. Check Usage in ChatGPT settings (chatgpt.com/settings/usage). Nothing has been saved.", "ChatGPTの利用上限に達しました。ChatGPTの設定の「使用状況」（chatgpt.com/settings/usage）で確認してください。何も保存していません。"),
            (.service(.temporarilyUnavailable), "chat.error.service.temporarilyUnavailable", "ChatGPT is temporarily unavailable. Try again later. Nothing has been saved.", "ChatGPTが一時的に利用できません。時間をおいてから、もう一度依頼してください。何も保存していません。"),
            (.service(.notAvailableForAccount), "chat.error.service.notAvailableForAccount", "This ChatGPT account cannot use a ChatGPT plan from this app. Nothing has been saved.", "このChatGPTアカウントでは、このアプリからChatGPTプランを利用できません。何も保存していません。"),
            (.service(.unsupportedRequest), "chat.error.service.unsupportedRequest", "The selected model or request is not supported by this connection. Choose another model in AI Connection in Settings (⌘,). Nothing has been saved.", "選んだモデルまたは依頼の内容は、この接続では使えません。設定（⌘,）の「AI接続」で別のモデルを選んでください。何も保存していません。"),
            (.invalidQuestion, "chat.error.invalidQuestion", "The AI question could not be read. Nothing has been saved. Try again.", "AIからの質問を読み込めませんでした。何も保存していません。もう一度依頼してください。"),
            (.noPendingQuestion, "chat.error.noPendingQuestion", "There is no question to answer. Start a new request.", "回答する質問がありません。新しく依頼してください。"),
            (.questionPending, "chat.error.questionPending", "You have not answered the AI question. Answer it, or cancel and discard the conversation before starting a new request.", "AIからの質問に回答していません。回答するか、キャンセルして会話を破棄してから新しく依頼してください。"),
            (.conversationLimitExceeded, "chat.error.conversationLimitExceeded", "The conversation exceeded this feature’s temporary implementation safety limit (not a specification), so it cannot continue. Nothing has been saved. Start a new request.", "会話がこの機能の実装上の安全上限（暫定の値で、仕様ではありません）を超えたため続けられません。何も保存していません。新しく依頼し直してください。"),
            (.recentWorkoutsPermissionPending, "chat.error.recentWorkoutsPermissionPending", "The AI is asking for your recent workout records. Choose whether to send them before making another request.", "AIが直近の記録を求めています。送るか送らないかを選んでから、次の依頼をしてください。"),
            (.noRecentWorkoutsRequest, "chat.error.noRecentWorkoutsRequest", "There is no request asking for recent workout records. Start a new request.", "直近の記録を求めている依頼はありません。新しく依頼してください。"),
            (.goalsPermissionPending, "chat.error.goalsPermissionPending", "The AI is asking for your goal list. Choose whether to send it before making another request.", "AIが目標の一覧を求めています。送るか送らないかを選んでから、次の依頼をしてください。"),
            (.noGoalsRequest, "chat.error.noGoalsRequest", "There is no request asking for your goal list. Start a new request.", "目標の一覧を求めている依頼はありません。新しく依頼してください。"),
            (.unexpected, "chat.error.unexpected", "The request could not be processed. Nothing has been saved.", "依頼を処理できませんでした。何も保存していません。")
        ]
        for (error, key, en, ja) in expected {
            LocalizationAssertion.warnIfMissing(key: key, language: .english, localizer: english)
            LocalizationAssertion.warnIfMissing(key: key, language: .japanese, localizer: japanese)
            // errorDescription は起動時の言語に従う。訳の有無に関係なく、このキーの文言を返すことだけを確かめる
            XCTAssertEqual(error.errorDescription, L10n.string(key), "errorDescription must use \(key)")
            // 文言そのものは、言語ごとの Localizer で独立した期待値と比べる
            LocalizationAssertion.equal(english.string(key), en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(japanese.string(key), ja, key: key, language: .japanese, localizer: japanese)
        }
        LocalizationAssertion.equal(english.format("chat.error.recentWorkoutsAlreadySent", 14), "Your recent workout records were sent, but the AI could not find the target. Nothing has been saved. Edit records older than the last 14 days on the Records screen.", key: "chat.error.recentWorkoutsAlreadySent", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.format("chat.error.recentWorkoutsAlreadySent", 14), "直近の記録を送りましたが、AIが対象を見つけられませんでした。何も保存していません。直近14日より前の記録は、記録画面で編集してください。", key: "chat.error.recentWorkoutsAlreadySent", language: .japanese, localizer: japanese)
    }

    func testChatWriteErrorsUseOperationSpecificCatalogMessagesInBothLanguages() {
        let snapshot = BodyWeightSnapshot(id: UUID(), day: "2026-01-02", scaledValue: 987_650)
        let bodyCases: [(BodyWeightWritingError, AIWorkoutChatErrorText.Operation, String, String)] = [
            (.invalidValue, .bodyWeightSave, "weight.validation.value", "weight.validation.value"),
            (.futureDay, .bodyWeightSave, "weight.validation.futureDay", "weight.validation.futureDay"),
            (.alreadyRecorded(snapshot), .bodyWeightSave, "weight.writeError.alreadyRecorded", "weight.writeError.alreadyRecorded"),
            (.changed, .bodyWeightSave, "weight.writeError.save.changed", "weight.writeError.save.changed"),
            (.changed, .bodyWeightOverwrite, "weight.writeError.overwrite.changed", "weight.writeError.overwrite.changed"),
            (.changed, .bodyWeightDelete, "weight.writeError.delete.changed", "weight.writeError.delete.changed"),
            (.unsavedContext, .bodyWeightSave, "weight.writeError.save.unsavedContext", "weight.writeError.save.unsavedContext"),
            (.unsavedContext, .bodyWeightOverwrite, "weight.writeError.overwrite.unsavedContext", "weight.writeError.overwrite.unsavedContext"),
            (.unsavedContext, .bodyWeightDelete, "weight.writeError.delete.unsavedContext", "weight.writeError.delete.unsavedContext")
        ]
        for (error, operation, enKey, jaKey) in bodyCases {
            let message = AIWorkoutChatErrorText.message(for: .bodyWeightWriting(error), operation: operation, localizer: english)
            let expectedEN = enKey == "weight.writeError.alreadyRecorded"
                ? english.format(enKey, MainView.displayDay(snapshot.day), "987.65kg") : english.string(enKey)
            let expectedJA = jaKey == "weight.writeError.alreadyRecorded"
                ? japanese.format(jaKey, MainView.displayDay(snapshot.day), "987.65kg") : japanese.string(jaKey)
            XCTAssertEqual(message, expectedEN)
            XCTAssertEqual(AIWorkoutChatErrorText.message(for: .bodyWeightWriting(error), operation: operation, localizer: japanese), expectedJA)
            LocalizationAssertion.warnIfMissing(key: enKey, language: .english, localizer: english)
            LocalizationAssertion.warnIfMissing(key: jaKey, language: .japanese, localizer: japanese)
        }

        let goalCases: [(GoalWritingError, AIWorkoutChatErrorText.Operation, String, String)] = [
            (.invalidGoal, .goalSave, "goalForm.error.invalidGoal", "goalForm.error.invalidGoal"),
            (.pastDeadline, .goalSave, "goal.writeError.pastDeadline", "goal.writeError.pastDeadline"),
            (.changed, .goalSave, "goal.writeError.save.changed", "goal.writeError.save.changed"),
            (.changed, .goalDelete, "goal.writeError.delete.changed", "goal.writeError.delete.changed"),
            (.unsavedContext, .goalSave, "goal.writeError.save.unsavedContext", "goal.writeError.save.unsavedContext"),
            (.unsavedContext, .goalDelete, "goal.writeError.delete.unsavedContext", "goal.writeError.delete.unsavedContext")
        ]
        for (error, operation, enKey, jaKey) in goalCases {
            XCTAssertEqual(AIWorkoutChatErrorText.message(for: .goalWriting(error), operation: operation, localizer: english), english.string(enKey))
            XCTAssertEqual(AIWorkoutChatErrorText.message(for: .goalWriting(error), operation: operation, localizer: japanese), japanese.string(jaKey))
            LocalizationAssertion.warnIfMissing(key: enKey, language: .english, localizer: english)
            LocalizationAssertion.warnIfMissing(key: jaKey, language: .japanese, localizer: japanese)
        }

        let lockCases: [(StoreWriteLockError, AIWorkoutChatErrorText.Operation, String, String)] = [
            (.busy, .bodyWeightSave, "weight.writeError.save.storeBusy", "weight.writeError.save.storeBusy"),
            (.busy, .bodyWeightOverwrite, "weight.writeError.overwrite.storeBusy", "weight.writeError.overwrite.storeBusy"),
            (.busy, .bodyWeightDelete, "weight.writeError.delete.storeBusy", "weight.writeError.delete.storeBusy"),
            (.unavailable, .bodyWeightSave, "weight.writeError.save.storeUnavailable", "weight.writeError.save.storeUnavailable"),
            (.unavailable, .bodyWeightOverwrite, "weight.writeError.overwrite.storeUnavailable", "weight.writeError.overwrite.storeUnavailable"),
            (.unavailable, .bodyWeightDelete, "weight.writeError.delete.storeUnavailable", "weight.writeError.delete.storeUnavailable"),
            (.busy, .goalSave, "goal.writeError.save.storeBusy", "goal.writeError.save.storeBusy"),
            (.busy, .goalDelete, "goal.writeError.delete.storeBusy", "goal.writeError.delete.storeBusy"),
            (.unavailable, .goalSave, "goal.writeError.save.storeUnavailable", "goal.writeError.save.storeUnavailable"),
            (.unavailable, .goalDelete, "goal.writeError.delete.storeUnavailable", "goal.writeError.delete.storeUnavailable")
        ]
        for (error, operation, enKey, jaKey) in lockCases {
            XCTAssertEqual(AIWorkoutChatErrorText.message(for: .storeLock(error), operation: operation, localizer: english), english.string(enKey))
            XCTAssertEqual(AIWorkoutChatErrorText.message(for: .storeLock(error), operation: operation, localizer: japanese), japanese.string(jaKey))
            LocalizationAssertion.warnIfMissing(key: enKey, language: .english, localizer: english)
            LocalizationAssertion.warnIfMissing(key: jaKey, language: .japanese, localizer: japanese)
        }

        // busy は「待ってから再試行」が利用者の次の行動なので、操作ごとの正確な再試行手順を期待値で直接書く。
        // 体重は共通の「try again」、目標は「try saving again」「try deleting again」と操作を名指しする
        let busyRetryCases: [(AIWorkoutChatErrorText.Operation, String, String)] = [
            (.bodyWeightSave, "Wait a moment and try again.", "少し待ってからもう一度お試しください。"),
            (.bodyWeightOverwrite, "Wait a moment and try again.", "少し待ってからもう一度お試しください。"),
            (.bodyWeightDelete, "Wait a moment and try again.", "少し待ってからもう一度お試しください。"),
            (.goalSave, "Wait a moment and try saving again.", "少し待ってからもう一度保存してください。"),
            (.goalDelete, "Wait a moment and try deleting again.", "少し待ってからもう一度削除してください。")
        ]
        for (operation, retryEN, retryJA) in busyRetryCases {
            let messageEN = AIWorkoutChatErrorText.message(for: .storeLock(.busy), operation: operation, localizer: english)
            let messageJA = AIWorkoutChatErrorText.message(for: .storeLock(.busy), operation: operation, localizer: japanese)
            if LocalizationAssertion.isComparable(messageEN, localizer: english) {
                XCTAssertTrue(messageEN.hasSuffix(retryEN), "busy retry en: \(operation): \(messageEN)")
            }
            if LocalizationAssertion.isComparable(messageJA, localizer: japanese) {
                XCTAssertTrue(messageJA.hasSuffix(retryJA), "busy retry ja: \(operation): \(messageJA)")
            }
        }

        // A user-specific value remains visible only for the existing already-recorded UI behavior;
        // generic/unmatched errors never include that value or arbitrary underlying details.
        let alreadyRecorded = AIWorkoutChatErrorText.message(for: .bodyWeightWriting(.alreadyRecorded(snapshot)), operation: .bodyWeightSave, localizer: english)
        LocalizationAssertion.contains(alreadyRecorded, "987.65kg", localizer: english)
        XCTAssertFalse(AIWorkoutChatErrorText.message(for: .unexpected, operation: .bodyWeightSave, localizer: english).contains("987.65"))
        for error in [AIWorkoutChatError.bodyWeightWriting(.changed), .goalWriting(.changed), .storeLock(.busy)] {
            XCTAssertTrue([english.string("chat.error.unexpected"), japanese.string("chat.error.unexpected")].contains(error.localizedDescription))
            XCTAssertFalse(error.localizedDescription.contains("987.65"))
        }
    }

    // 承認の失敗のうち、書き込みの入口以外のエラー（stale・notPending・保存先の不一致など）は、
    // 操作の種類に関係なく、それぞれの具体的な理由を日英で出す。「依頼を処理できませんでした」にまとめない。
    // 実際の流れ: AIBodyWeightReview.approve / AIGoalReview.approve が投げた AIBodyWeightError・AIGoalError・
    // AIWorkoutProposalCoordinatorError を、coordinator が .bodyWeight / .goal / .request に包み、
    // AIWorkoutChatPresentation の approve*Review の catch が AIWorkoutChatErrorText.message に渡す
    func testApprovalNonWriteErrorsKeepSpecificReasonInBothLanguages() {
        let bodyWeightOperations: [AIWorkoutChatErrorText.Operation] = [.bodyWeightSave, .bodyWeightOverwrite, .bodyWeightDelete]
        let goalOperations: [AIWorkoutChatErrorText.Operation] = [.goalSave, .goalDelete]
        let unexpectedEN = "The request could not be processed. Nothing has been saved."
        let unexpectedJA = "依頼を処理できませんでした。何も保存していません。"

        // stale は「別の場所で変更された」ことが利用者の次の行動（もう一度依頼する）に直結するので、期待値を直接書く
        for operation in bodyWeightOperations {
            LocalizationAssertion.equal(AIWorkoutChatErrorText.message(for: .bodyWeight(.stale), operation: operation, localizer: english), "The body weight for that day changed elsewhere after you reviewed it. Nothing has been saved. Please try again.", localizer: english, "body weight stale en: \(operation)")
            LocalizationAssertion.equal(AIWorkoutChatErrorText.message(for: .bodyWeight(.stale), operation: operation, localizer: japanese), "確認した後に、その日の体重が別の場所で変更されています。何も保存していません。もう一度依頼してください。", localizer: japanese, "body weight stale ja: \(operation)")
        }
        for operation in goalOperations {
            LocalizationAssertion.equal(AIWorkoutChatErrorText.message(for: .goal(.stale), operation: operation, localizer: english), "The target goal changed elsewhere after you reviewed it. Nothing has been saved. Please try again.", localizer: english, "goal stale en: \(operation)")
            LocalizationAssertion.equal(AIWorkoutChatErrorText.message(for: .goal(.stale), operation: operation, localizer: japanese), "確認した後に、対象の目標が別の場所で変更されています。何も保存していません。もう一度依頼してください。", localizer: japanese, "goal stale ja: \(operation)")
        }

        // 承認で実際に生じうる、そのほかの書き込み以外のエラー。それぞれのエラー自身の説明文と同じになる
        let bodyWeightErrors: [AIBodyWeightError] = [.notPending, .invalidDay]
        for error in bodyWeightErrors {
            for operation in bodyWeightOperations {
                for localizer in [english, japanese] {
                    let message = AIWorkoutChatErrorText.message(for: .bodyWeight(error), operation: operation, localizer: localizer)
                    XCTAssertEqual(message, error.errorDescription(localizer: localizer), "body weight \(error): \(operation)")
                    XCTAssertFalse([unexpectedEN, unexpectedJA].contains(message), "body weight \(error): \(operation)")
                }
            }
        }
        for operation in goalOperations {
            for localizer in [english, japanese] {
                let message = AIWorkoutChatErrorText.message(for: .goal(.notPending), operation: operation, localizer: localizer)
                XCTAssertEqual(message, AIGoalError.notPending.errorDescription(localizer: localizer), "goal notPending: \(operation)")
                XCTAssertFalse([unexpectedEN, unexpectedJA].contains(message), "goal notPending: \(operation)")
            }
        }
        // 確認カードと承認の保存先が食い違った（storeMismatch）ときも、具体的な理由を出す
        for operation in bodyWeightOperations + goalOperations {
            for localizer in [english, japanese] {
                let message = AIWorkoutChatErrorText.message(for: .request(.storeMismatch), operation: operation, localizer: localizer)
                XCTAssertEqual(message, localizer.string("workoutProposal.error.storeMismatch"), "storeMismatch: \(operation)")
                XCTAssertFalse([unexpectedEN, unexpectedJA].contains(message), "storeMismatch: \(operation)")
            }
        }
        LocalizationAssertion.warnIfMissing(key: "workoutProposal.error.storeMismatch", language: .english, localizer: english)
        LocalizationAssertion.warnIfMissing(key: "workoutProposal.error.storeMismatch", language: .japanese, localizer: japanese)
    }

    // 操作と食い違う書き込みエラー（体重の操作に目標の書き込みエラーなど）と .unexpected は、
    // 誤った操作を示す文や下のエラーの内容を出さず、固定の「依頼を処理できませんでした」に戻る
    func testApprovalMismatchedWriteErrorsAndUnexpectedFallBackToFixedMessage() {
        let snapshot = BodyWeightSnapshot(id: UUID(), day: "2026-01-02", scaledValue: 987_650)
        let unexpectedEN = "The request could not be processed. Nothing has been saved."
        let unexpectedJA = "依頼を処理できませんでした。何も保存していません。"
        let cases: [(AIWorkoutChatError, AIWorkoutChatErrorText.Operation)] = [
            (.goalWriting(.changed), .bodyWeightSave),
            (.goalWriting(.unsavedContext), .bodyWeightOverwrite),
            (.goalWriting(.pastDeadline), .bodyWeightDelete),
            (.bodyWeightWriting(.changed), .goalSave),
            (.bodyWeightWriting(.alreadyRecorded(snapshot)), .goalSave),
            (.bodyWeightWriting(.unsavedContext), .goalDelete),
            (.unexpected, .bodyWeightSave),
            (.unexpected, .bodyWeightOverwrite),
            (.unexpected, .bodyWeightDelete),
            (.unexpected, .goalSave),
            (.unexpected, .goalDelete)
        ]
        for (error, operation) in cases {
            let en = AIWorkoutChatErrorText.message(for: error, operation: operation, localizer: english)
            let ja = AIWorkoutChatErrorText.message(for: error, operation: operation, localizer: japanese)
            // 訳の有無に関係なく、決まった「処理できなかった」の文言（chat.error.unexpected）に落ちることを確かめる
            XCTAssertEqual(en, english.string("chat.error.unexpected"), "en: \(error) / \(operation)")
            XCTAssertEqual(ja, japanese.string("chat.error.unexpected"), "ja: \(error) / \(operation)")
            LocalizationAssertion.equal(en, unexpectedEN, localizer: english, "\(error) / \(operation)")
            LocalizationAssertion.equal(ja, unexpectedJA, localizer: japanese, "\(error) / \(operation)")
            // 合成の体重の値を含めない
            XCTAssertFalse(en.contains("987.65"))
            XCTAssertFalse(ja.contains("987.65"))
        }
    }
}
