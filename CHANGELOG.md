# Changelog

## 0.1.0 (unreleased)

最初の配布版です。Apple の Developer ID による署名・公証はしていません（インストール手順は README を参照）。
The first release. It is not signed with an Apple Developer ID or notarized (see the README for install steps).

- 運動の記録：種目と数値項目の定義、セットごとの記録、カレンダー付きの履歴、編集・削除
- 分析：種目の項目ごとの推移と自己ベスト、体重の推移
- 体重：1日1件の記録・編集・削除と推移
- 利用目的と目標：種目・体重・頻度・継続の目標と、記録からの達成の判定
- 運動の通知：最後の運動から設定した日数がたったら毎日通知（初期状態はオフ）
- AI（Sign in with ChatGPT、実験的）：チャットでの運動・体重・目標の記録と修正・削除の提案（承認したときだけ保存）、おすすめメニュー、目標の声かけと見通し。送る内容は同意画面で説明し、同意するまで送りません
- データの保存場所を `~/Library/Application Support/jp.iorinu.Melete/` に変更し、以前の開発版の場所からデータをコピーします（以前の場所のファイルは残します）
