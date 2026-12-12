# Melete リポジトリ案内

## 目的と対象

Melete は、筋力トレーニング等の種目・セット別の数値を記録する macOS アプリです。`project.yml` の deployment target は macOS 14.0 です。設計書にある将来機能を現行機能として扱わないでください。

## 主なファイル

- `project.yml`: XcodeGen のプロジェクト定義
- `Melete/MeleteApp.swift`: 起動時のSwiftData構成とUIテスト用ストアの隔離
- `Melete/Models.swift`: SwiftDataモデル、スキーマ、運動記録削除
- `Melete/MainView.swift`: 履歴・種目画面と保存操作
- `Melete/Forms.swift`, `Melete/MetricInput.swift`: 入力フォームと数値検証
- `Melete/StoreLocation.swift`: 通常のデータの保存場所（`~/Library/Application Support/jp.iorinu.Melete/`）と、以前の場所（Application Support直下の `default.store` など）からの一度だけのコピー。以前の場所のファイルは消さず、変更もしない
- `scripts/package-release.sh`: 配布用zip（簡易署名、Apple シリコンとIntelの両方）とSHA-256を `dist/` に作る。公開はしない
- `scripts/update-third-party-notices.sh`: 依存のライセンスから `THIRD_PARTY_NOTICES.md` を作り直す。依存を変えたら実行する
- `Melete/StoreWriteLock.swift`: 保存の照合から `save()` までを、プロセスをまたいで1つずつにするロック
- `Melete/WorkoutReminder*.swift`: 運動の通知（FR-13）の予約の計算・macOSへの予約・設定画面の「通知」タブ。テストは偽の通知センターを使い、実際の通知センターには触れない
- `Melete/BodyWeight.swift`, `Melete/BodyWeightView.swift`: 体重（FR-04）。運動記録のV1ストアとは別のストアファイル（`MeleteBodyWeight.store`。通常は保存場所のフォルダ、隔離起動時は隔離ストアと同じフォルダ）に保存し、1日1件・kgのみ。保存・削除は `BodyWeightWriting` を入口にし、`StoreWriteLock` で囲む
- `Melete/Goal.swift`, `Melete/GoalsView.swift`: 目標（FR-06）。運動記録・体重とは別のストアファイル（`MeleteGoals.store`。通常は保存場所のフォルダ、隔離起動時は隔離ストアと同じフォルダ）に保存し、達成の状態は保存せず画面に出すたびに `GoalEvaluation` で記録から判定する。保存・削除は `GoalWriting` を入口にし、`StoreWriteLock` で囲む
- `Melete/UserPurpose.swift`: 利用目的（FR-05）。UserDefaultsに保存し、初回の案内シートと設定画面の「利用目的」タブを持つ。UIテスト用の起動では保存せず、案内も出さない
- `Melete/WorkoutAnalysis.swift`, `Melete/AnalysisView.swift`: 分析画面（種目の推移と自己ベスト、体重の推移）
- `Melete/AIWorkout*.swift`: AIチャットの候補検証・確認画面・聞き返し・チャット画面
- `Melete/AIGoalCoaching.swift`, `Melete/GoalCoachingView.swift`: ホームの「今日の声かけ」（FR-11）と見通し（FR-12）。設定でオンのときの起動後1回、またはボタンで、目標・進み・関係する記録を送る。当日分だけを送る内容のハッシュと一緒にUserDefaultsに保存して使い回す
- `Melete/AIMenuRecommendation.swift`, `Melete/MenuRecommendationView.swift`: ホームのおすすめメニュー（FR-10）。ボタンを押したときだけ、利用目的・条件・種目・直近14日の運動記録・目標の一覧を送り、結果は表示するだけで保存しない
- メニューバーの最近の記録と音声クイック記録（`docs/menu-bar-voice-recording-design.md`）: パネル関連の実装は `Melete/AIWorkoutChatView.swift` と `Melete/AIWorkoutChatPresentation.swift`、アイコンは `Melete/MeleteMenuBarMark.swift`。パネル構成の独立試作とアイコンは利用者確認済み。パネルの中身は、隔離起動だけで開ける代わりのウィンドウ（`MeleteUITests/WorkoutFlowUITests.swift` の `QuickRecordProbeUITests`、デモのみ）で入力・送信・パネル内の確認画面での承認と、入力欄の文章が画面ごとであることを確認済み（2026-12-13）。メニューバーのアイコンから開く実際のパネル、パネルの高さの上限、macOSの音声入力、実AIへの送信は未確認
- `Melete/AIResponses*.swift`, `Melete/ChatGPT*.swift`: Sign in with ChatGPTによる接続（ログイン・認証情報の保存・モデル一覧・Responses APIへの送信）と設定画面の「AI接続」
- `docs/ja/implementation/ai-conversation-recording.md`: AIチャットの実装状況と、利用者が実サービスで確認した範囲の記録
- `MeleteTests/MeleteTests.swift`: 単体テスト
- `MeleteTests/LocalizationAssertion.swift`: 翻訳文言のテストの比較。その言語に訳があれば独立した期待値と厳密に比べ、訳の欠落（文言に現れた欠落キーを含む）は警告にして比較だけスキップし、翻訳リソースを読めなければ失敗にする。翻訳文言を固定の期待値と比べるテストはこれを使う（設計方針：翻訳の欠落はCIで警告のみ）
- `MeleteUITests/WorkoutFlowUITests.swift`: 隔離ストアでの画面フローのテスト
- `MeleteUITests/WindowProbeSmokeUITests.swift`: 保存操作なしで起動ウィンドウと隔離ストアを確認するスモークテスト
- `MeleteUITests/ScratchProbeUITests.swift`: scratch隔離UIテストの未検証スキャフォールド。`setUpWithError`でfixture作成・アプリ起動より前に無条件skipする。GUIフローは自動的に検証済みとは扱わない。
- `docs/ja/design/design-doc.md`: ユーザー確認待ちの設計案。実装済み仕様とは区別する

## 生成物とコマンド

`Melete.xcodeproj` は `project.yml` から XcodeGen で生成されるため、プロジェクト設定を変える場合は `project.yml` を編集し、生成物の手編集を避けてください。必要時は `xcodegen generate` で再生成します。

このリポジトリで使えるプロジェクト・scheme名に基づくコマンド:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Melete.xcodeproj -scheme Melete build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Melete.xcodeproj -scheme Melete test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Melete.xcodeproj -scheme Melete -only-testing:MeleteUITests/WorkoutFlowUITests test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Melete.xcodeproj -scheme Melete-WindowProbe -only-testing:MeleteUITests/WindowProbeSmokeUITests test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Melete.xcodeproj -scheme Melete-WindowProbe -only-testing:MeleteUITests/QuickRecordProbeUITests test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Melete.xcodeproj -scheme Melete-WindowProbe test
```

`Melete-WindowProbe` はUIテスト起動時のウィンドウ確認およびUIテスト専用で、アプリIDは `jp.iorinu.Melete.UITesting` です。通常の `Melete` schemeは従来どおり `jp.iorinu.Melete` を使い、既存データ向けのビルド・テストに使用します。

`ScratchProbeUITests` は未検証のスキャフォールドで、現在は `setUpWithError` からfixture作成・アプリ起動より前に無条件skipします。記述されているGUIフローは自動的に検証済みとは扱いません。

Xcode のインストール先が異なる環境では、`DEVELOPER_DIR` のパスを適宜読み替えてください。

UIテストでは `CODE_SIGNING_ALLOWED=NO` を付けないでください。

UIテストを実行するときの注意:

- Xcode 27以降、UIテストの実行役（`jp.iorinu.MeleteUITests.xctrunner`）はサンドボックス内で動き、テストが作る隔離ストアは `~/Library/Containers/jp.iorinu.MeleteUITests.xctrunner/Data/tmp` の直下に置かれます。アプリはDEBUG構成のときだけ、この場所の直下を隔離ストアの置き場所として許可します。ほかの安全確認（印ファイル・権限・所有者など）は変わりません。
- テストはアプリを強制終了するため、macOSが「ウィンドウなし」の状態を復元して最初のウィンドウが開かないことがあります。UIテストの起動引数には `-ApplePersistenceIgnoreState YES` を付けてください。
- 値を持たない起動引数（`--melete-quick-record-probe` など）は、`-ApplePersistenceIgnoreState YES` より後ろ（末尾）に置いてください。前に置くとmacOSの引数の解釈がずれ、ウィンドウが1枚も開きません。
- SwiftUIで子を持つビュー（パネル全体・確認画面全体など）に `accessibilityIdentifier` を付けると、中のすべての要素の識別子が上書きされ、UIテストが入力欄やボタンを見つけられなくなります。識別子は個々の要素に付けてください。
- `WindowProbeSmokeUITests` の「種目」への画面切り替え（`testExerciseNavigationAfterIsolationCheck`）は、隔離確認後にボタンを押しても画面が切り替わらず失敗します。原因は調べていません。
- 実行中はMacを操作しないでください。ほかのアプリを使っていると、macOSがテスト中のアプリを前面に出さず、クリックが届きません。テストが合成したクリックは、その位置の一番手前にあるウィンドウに届くため、ほかのアプリを誤って操作するおそれもあります。

## ドキュメント配置

- `docs/ja/design/`: 設計案・計画。現行実装の仕様として扱わない
- `docs/ja/specs/`: 機能要件・仕様
- `docs/ja/implementation/`: 実装状況・確認記録
- `docs/ja/operations/`: 運用・復旧手順
- `docs/prototypes/`: プロトタイプ素材。既存リンク維持のため共有素材として現状の場所に置く
- 目次と分類の説明は `docs/README.md` と `docs/ja/README.md` を参照。設計案と現状の区別を維持し、移動時はリポジトリ内参照も更新する

## CI・リリース

- mainへの直接pushは行わないでください。機能追加・修正・リリース準備を含む変更はブランチで行い、プルリクエスト（PR）を通じてmainに取り込んでください。
- `.github/workflows/ci.yml`: mainへのpushとプルリクエストで、`project.yml` と `Melete.xcodeproj` の一致（XcodeGen 2.46.0、ダウンロードはSHA-256で確認）、単体テスト（`MeleteTests`）、Releaseビルドを行う。UIテストは動かさない。Xcodeは実行環境に入っている一番新しい正式版（`scripts/ci-select-xcode.sh`）
- `.github/workflows/release.yml`: `v*` のタグをpushすると、`scripts/release-check.sh`（タグと `MARKETING_VERSION` の一致、CHANGELOG.md のその版が unreleased でないこと）→ 単体テスト → `scripts/package-release.sh` → GitHub Releaseの公開（zipとSHA-256を添付）を行う
- リリースの手順: ブランチ上で `project.yml` の `MARKETING_VERSION`・`CURRENT_PROJECT_VERSION` を上げて `xcodegen generate` → CHANGELOG.md にその版の節を書き、日付を入れる → PRを作成してmainにマージする → main上でバージョン変更とCHANGELOGが含まれるマージ済みコミットを確認する → ユーザーの明示確認を得てから `vX.Y.Z` タグを作成し、`git push origin vX.Y.Z` でタグをpushする。タグのpushで公開まで進むため、明示確認前にタグを作成・pushしない
- 依存を変えたら `scripts/update-third-party-notices.sh` で `THIRD_PARTY_NOTICES.md` を作り直してコミットする

## データとプライバシー

- ローカルの実データを読み書き・削除したり、初期化したりしないでください。保存や移行を扱う変更は、テスト専用の一時ストアを使ってください。
- 専用ストア引数が存在するが不正な場合、アプリは起動エラーになります。UIテスト起動時は引数と「隔離ストア使用中」表示・ストアマーカーを必ず確認し、いずれかが欠けていたら操作を中断してください。通常ストアへのfallbackを許可しないでください。
- 実APIに個人データを送信しないでください。外部接続の検証にはダミーデータを使い、必要な場合もユーザーの明示的な許可なしに実データを送らないでください。
- AIが提案する変更は、内容を画面で確認し、ユーザーが承認してから適用する設計です。実装済みなのは、チャットでの運動記録の作成（新しい種目1つを含む場合あり）と、直近14日の運動記録の編集（値の修正・セットの追加・日付の変更）・削除の承認、体重1件の記録・上書き・削除の承認（`AIBodyWeightProposal.swift`。体重の記録はAIへ送らず、日付で対象を決める）、目標1件の作成・修正・削除の承認（`AIGoalProposal.swift`。目標の一覧はAIが `requestGoals` で求めて利用者が許可したときだけ送る）です。それ以外の承認フローは未実装なので、実装済みとして仮定しないでください。
- 実際のAIへ送るのは、ユーザーが送る内容の説明に同意したあとだけです。送る内容を変える場合は、`ChatGPTConnectionSettingsModel.currentDataSharingConsentVersion` を上げて同意を取り直し、チャット画面と設定画面の説明（`ChatGPTDataSharingDisclosure`）、README、`docs/ja/implementation/ai-conversation-recording.md` も合わせて更新してください。
- ログ、テストデータ、コミットに個人情報、実記録、認証情報、秘密情報を含めないでください。

## 保存の排他（対象とする範囲）

- 同じプロセス内：保存・削除の入口はすべてメインスレッド（`@MainActor`）の同期関数で、最新データとの照合から `save()` までの間に別の書き込みは入りません。入口に `async` を加えたり、照合と保存の間に `await` を挟んだりしないでください。
- 別のプロセス（Meleteの複数起動、同じアプリIDのDebug版と通常版など）：入口は `StoreWriteLock` で、照合から保存までをストアの横のロックファイル（`<ストア名>-melete-write-lock`）への `flock` で囲みます。後から保存する側は待ってから最新データと照合するので、古い変更として拒否されます。数秒待っても取れなければ保存せずにエラーにします。新しい保存・削除の入口を追加するときも `StoreWriteLock.withLock` で囲んでください。
- 対象外：Melete以外のツールによるストアへの直接の書き込みや、同じユーザーの別プロセスが隔離ストアの確認後・オープン前にフォルダを差し替えるような意図的な操作は防げません。

## 設計案と現状

`docs/ja/design/design-doc.md` は設計案（ユーザー確認待ち）です。AI接続、目標、分析、通知、同期、バックアップ等の記述は、コードで実装を確認できない限り未実装または未確定として扱ってください。設計案の候補や検討結果を確定仕様として記述せず、変更時は現行コードと設計案のどちらに基づくかを明確にしてください。
