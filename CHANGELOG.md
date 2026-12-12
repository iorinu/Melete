# Changelog

## 0.3.0 (2026-12-13)

配布物はアドホック署名です。Apple Developer IDによる署名・公証はしていません（インストール手順は README を参照）。
The distributed app is ad-hoc signed. It is not signed with an Apple Developer ID or notarized (see the README for install steps).

- メニューバーの最近の記録：メニューバーのアイコンからクイック記録パネルを開き、チャットで運動記録を作成できます。メイン画面のチャットと会話・接続・設定を共有します。候補は確認画面で承認するまで保存されません
  Menu bar recent workouts: Open the quick-record panel from the menu bar icon to create workout records in chat. It shares the conversation, connection, and settings with the main chat. A proposal is not saved until you approve it on the review screen
- 音声入力：macOS標準の音声入力で入力欄に文字起こしできます。音声の処理先やMac内だけで処理されるかは未確認です。メニューバーパネルの実動作、音声入力、実AIへの送信もリリース準備時点では未確認です
  Dictation: Use macOS dictation to transcribe into the input field. Where speech is processed, including whether it is processed only on the Mac, has not been verified. The actual menu bar panel, dictation, and sending to the real AI service have also not been verified as of release preparation
- AI送信の同意：メニューバーパネルと音声入力について説明を追加し、同意の版を7に更新しました。以前の版への同意では実際のAIへ送信せず、更新後の説明を確認して同意し直す必要があります
  AI data-sharing consent: The disclosure now covers the menu bar panel and dictation, and the consent version is 7. Consent to an earlier version does not authorize sending to the real AI service; review the updated disclosure and consent again
- 運動の通知：通知予約の処理を直列化し、予約し直し中に新しい変更があった場合は最新の設定と最後の運動日に基づいて再予約するよう修正しました。古い状態での予約が最後に残る競合を防ぎます
  Workout reminders: Rescheduling is now serialized. If another change arrives during rescheduling, reminders are scheduled again using the latest settings and last workout date, preventing a stale schedule from being left behind

## 0.2.0 (2026-12-12)

Apple の Developer ID による署名・公証は、0.1.0と同じくしていません（インストール手順は README を参照）。
As with 0.1.0, it is not signed with an Apple Developer ID or notarized (see the README for install steps).

- 表示言語：英語と日本語に対応しました。設定の「Language / 言語」で選び、Meleteの再起動後に反映されます。言語を保存していない場合（初回起動や、以前の版から更新して未設定の場合）は、macOSの言語にかかわらず英語で起動します。種目名など利用者が入力した文字列は翻訳しません
  Display language: Melete now supports English and Japanese. Choose one in Settings → "Language / 言語"; it takes effect after restarting Melete. If no language has been saved (first launch, or after updating without choosing one), Melete starts in English regardless of the macOS language. User-entered text such as exercise names is not translated
- 言語を切り替えても、記録・目標・通知の予約・AI接続は変わらず、保存済みのAIへの送信の同意も取り消されません
  Switching the language does not change your records, goals, scheduled notifications, or AI connection, and does not revoke your saved consent to send data to the AI
- AI：おすすめメニューと今日の声かけでは、表示言語を返答言語としてAIへ送ります。チャットでは直近の入力と同じ言語で返答するよう指示します（表示言語は送りません）
  AI: Recommended menus and Today's Coaching now send the display language as the requested reply language. In chat, the AI is asked to reply in the language of your latest message (the display language is not sent)
- 0.2.0への更新時の再同意：AIへ送る内容が変わったため、0.1.0でした同意ではAIへ送りません。実際のAIへ送信する前に、送る内容の説明を確認してもう一度同意してください（言語の切り替えとは関係なく、この更新で1回必要です）
  Consent again when updating to 0.2.0: because what is sent to the AI has changed, the consent you gave in 0.1.0 is no longer used to send data. Review the updated explanation and consent again before sending data to the real AI service (this is needed once for this update and is unrelated to switching the language)
- 今日の声かけ：ChatGPTに接続してモデルを選び、今の版の送信内容に同意済みで、設定の「起動時に目標の声かけを作る」がオンのとき、起動後の自動作成では次のように扱います。別の言語で作った当日の結果や、言語の記録が無い以前の形式の当日の結果があれば、AIへ送らず、言語が異なる（または不明な）ことを添えてその結果を表示します。今の表示言語での作り直しは、利用者がボタンを押したときだけ行います
  Today's Coaching: when you are connected to ChatGPT, have selected a model, have consented to the current version of what is sent, and have turned on the setting to create a goal check-in at launch, the automatic run after launch works as follows. If today's result was created in another language, or in the older format without a recorded language, Melete does not send anything to the AI and shows that result with a note that the language differs (or is unknown). Regenerating in the current display language happens only when you press the button
- 修正：サイドバーの項目で、アイコンと文字以外の部分をクリックしても画面が切り替わらなかった問題を直しました
  Fix: clicking a sidebar item outside its icon and text now switches screens

## 0.1.0 (2026-12-04)

最初の配布版です。Apple の Developer ID による署名・公証はしていません（インストール手順は README を参照）。
The first release. It is not signed with an Apple Developer ID or notarized (see the README for install steps).

- 運動の記録：種目と数値項目の定義、セットごとの記録、カレンダー付きの履歴、編集・削除
- 分析：種目の項目ごとの推移と自己ベスト、体重の推移
- 体重：1日1件の記録・編集・削除と推移
- 利用目的と目標：種目・体重・頻度・継続の目標と、記録からの達成の判定
- 運動の通知：最後の運動から設定した日数がたったら毎日通知（初期状態はオフ）
- AI（Sign in with ChatGPT、実験的）：チャットでの運動・体重・目標の記録と修正・削除の提案（承認したときだけ保存）、おすすめメニュー、目標の声かけと見通し。送る内容は同意画面で説明し、同意するまで送りません
- データの保存場所を `~/Library/Application Support/jp.iorinu.Melete/` に変更し、以前の開発版の場所からデータをコピーします（以前の場所のファイルは残します）
