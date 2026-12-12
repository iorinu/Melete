import SwiftData
import SwiftUI
import AppKit

@main
struct MeleteApp: App {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let container: ModelContainer?
    private let startupError: String?
    private let isolatedStoreActive: Bool
    private let storeMode: MainView.StoreMode
    private let scratchProcessMarker: String?
    // 体重のストア（運動記録とは別のファイル）。開けなくても運動記録は使えるよう、起動エラーにはしない
    private let bodyWeightStore: BodyWeightStoreStatus
    // 目標のストア（運動記録・体重とは別のファイル）。開けなくても運動記録は使えるよう、起動エラーにはしない
    private let goalStore: GoalStoreStatus
    // 設定画面「AI接続」の状態。UIテスト用の隔離ストアでは保存先に触れない無効な状態で作る
    @StateObject private var aiConnectionSettings: ChatGPTConnectionSettingsModel
    // 運動の通知。UIテスト用の隔離ストア・起動エラーでは予約しない無効な状態で作る
    @StateObject private var workoutReminder: WorkoutReminderModel
    // 利用目的。UIテスト用の隔離ストア・起動エラーでは保存せず、初回の案内も出さない
    @StateObject private var userPurpose: UserPurposeModel
    // 表示言語の設定。UIテスト・単体テストの起動では保存しない。反映は再起動後
    @StateObject private var appLanguage: AppLanguageSettingsModel
    // 実際のAIの「チャットで記録」の会話。すべてのメインウィンドウとメニューバーのパネルで1つを共有する
    @State private var liveChat: SharedLiveWorkoutChat
    // メニューバーのパネルからメインウィンドウの画面を開く仕組み
    @State private var navigator: MainWindowNavigator
    // メニューバーのパネルの入力欄の文章とパネル用のデモ。パネルを閉じても残す
    @State private var quickRecord: MenuBarQuickRecordModel
    // 運動記録の保存を見張り、メインウィンドウが無いときも通知を予約し直す。ストアを開けなかったときとV2検証用ではnil
    @State private var lastWorkoutDayObserver: WorkoutLastDayObserver?

    init() {
        // 表示言語は、画面の文言を作る前に一度だけ決める（以後このプロセスでは変えない）
        _ = L10n.current
        do {
            var resolvedContainer: ModelContainer?
            var resolvedIsolatedStoreActive = false
            var resolvedStoreMode: MainView.StoreMode = .v1
            var resolvedScratchProcessMarker: String?
            // 体重のストアの場所。隔離ストアで起動したときは、隔離ストアと同じフォルダに置く
            var resolvedBodyWeightURL: URL?
            var resolvedGoalURL: URL?
            let arguments = ProcessInfo.processInfo.arguments
#if DEBUG
            let isolatedStoreURL = Self.isolatedStoreURLFromLaunchArguments(arguments: arguments)
            let route = StartupRouteSelection.select(arguments: arguments, isDebug: true, isolationIsValid: isolatedStoreURL != nil)
#else
            let route = StartupRouteSelection.select(arguments: arguments, isDebug: false, isolationIsValid: false)
#endif
            let configuration: ModelConfiguration
            var usingIsolatedStore = false
            var selectedMode: MainView.StoreMode = .v1
            guard route != .error else { throw StartupError.invalidUITestStore }
#if DEBUG && MELETE_SCRATCH_ISOLATION
            // 失敗し得る証拠の検証は、プロパティとModelContainerを確定する前に行う。
            // scratch検証ビルドはV1/V2どちらの隔離起動でもmarker+PIDの証拠を必須にする
            if route == .isolatedV1 || route == .isolatedV2 {
                guard let evidence = Self.scratchEvidence(arguments: arguments) else {
                    throw StartupError.invalidUITestStore
                }
                resolvedScratchProcessMarker = evidence
            }
#endif
#if DEBUG
            if route == .isolatedV1 || route == .isolatedV2 {
                guard let isolatedStoreURL else { throw StartupError.invalidUITestStore }
                if route == .isolatedV2 {
                    let schema = Schema(versionedSchema: MeleteSchemaV2.self)
                    configuration = ModelConfiguration("MeleteUITestV2", schema: schema, url: isolatedStoreURL, cloudKitDatabase: .none)
                    do {
                        resolvedContainer = try ModelContainer(for: schema, migrationPlan: MeleteMigrationPlan.self, configurations: [configuration])
                    } catch {
#if MELETE_SCRATCH_ISOLATION
                        // SwiftDataの詳細エラーにはパス等が含まれ得るため、scratch専用画面には出さない
                        throw StartupError.scratchStoreOpenFailed
#else
                        throw error
#endif
                    }
                    selectedMode = .isolatedV2Experimental
                } else {
                    let schema = Schema(versionedSchema: MeleteSchemaV1.self)
                    configuration = ModelConfiguration("MeleteUITest", schema: schema, url: isolatedStoreURL, cloudKitDatabase: .none)
                    do {
                        resolvedContainer = try ModelContainer(for: schema, configurations: [configuration])
                    } catch {
#if MELETE_SCRATCH_ISOLATION
                        // V2と同じく、パス等を含み得る詳細エラーはscratch専用画面に出さない
                        throw StartupError.scratchStoreOpenFailed
#else
                        throw error
#endif
                    }
                }
                usingIsolatedStore = true
                resolvedBodyWeightURL = isolatedStoreURL.deletingLastPathComponent().appendingPathComponent(BodyWeightStore.fileName)
                resolvedGoalURL = isolatedStoreURL.deletingLastPathComponent().appendingPathComponent(GoalStore.fileName)
            } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil || NSClassFromString("XCTestCase") != nil {
                throw StartupError.invalidUITestStore
            } else {
#if MELETE_SCRATCH_ISOLATION
                // scratch検証ビルドは隔離ストア専用。通常ストアは開かずに起動エラーにする
                throw StartupError.invalidUITestStore
#else
                let production = try Self.productionConfiguration()
                configuration = production.configuration
                resolvedContainer = try ModelContainer(for: production.schema, configurations: [configuration])
                resolvedBodyWeightURL = BodyWeightStore.defaultURL
                resolvedGoalURL = GoalStore.defaultURL
#endif
            }
#else
            let production = try Self.productionConfiguration()
            configuration = production.configuration
            resolvedContainer = try ModelContainer(for: production.schema, configurations: [configuration])
            resolvedBodyWeightURL = BodyWeightStore.defaultURL
            resolvedGoalURL = GoalStore.defaultURL
#endif
            resolvedIsolatedStoreActive = usingIsolatedStore
            resolvedStoreMode = selectedMode
            container = resolvedContainer
            isolatedStoreActive = resolvedIsolatedStoreActive
            storeMode = resolvedStoreMode
            scratchProcessMarker = resolvedScratchProcessMarker
            startupError = nil
            if let resolvedBodyWeightURL, let weightContainer = try? BodyWeightStore.makeContainer(url: resolvedBodyWeightURL) {
                bodyWeightStore = .available(weightContainer)
            } else {
                bodyWeightStore = .unavailable
            }
            if let resolvedGoalURL, let goalContainer = try? GoalStore.makeContainer(url: resolvedGoalURL) {
                goalStore = .available(goalContainer)
            } else {
                goalStore = .unavailable
            }
        } catch {
            container = nil
            isolatedStoreActive = false
            storeMode = .v1
            scratchProcessMarker = nil
            startupError = StartupErrorMessage.description(for: error, legacyDirectory: URL.applicationSupportDirectory)
            bodyWeightStore = .unavailable
            goalStore = .unavailable
        }
        // StateObjectの初期値はautoclosureで遅れて評価されるため、selfを捕まえないよう先に値を取り出す
        let settingsModel = ChatGPTConnectionSettingsModel.makeProduction(
            isolatedStoreActive: isolatedStoreActive, startupFailed: container == nil)
        _aiConnectionSettings = StateObject(wrappedValue: settingsModel)
        // 同意を取り消したら、どの画面を開いていなくても会話を取り消して捨てる
        _liveChat = State(initialValue: SharedLiveWorkoutChat(consentChanges: settingsModel.$hasDataSharingConsent.eraseToAnyPublisher()))
        _navigator = State(initialValue: MainWindowNavigator())
        _quickRecord = State(initialValue: MenuBarQuickRecordModel())
        let reminderModel = WorkoutReminderModel.makeProduction(
            isolatedStoreActive: isolatedStoreActive, startupFailed: container == nil)
        _workoutReminder = StateObject(wrappedValue: reminderModel)
        // V2検証用のストアは記録の型が違うので見張らない（V2の画面では MainView が予約し直す）
        var observer: WorkoutLastDayObserver?
        if let container, storeMode != .isolatedV2Experimental {
            observer = WorkoutLastDayObserver(container: container) { day in
                Task { await reminderModel.workoutsChanged(lastWorkoutDay: day) }
            }
        }
        _lastWorkoutDayObserver = State(initialValue: observer)
        let purposeModel = UserPurposeModel.makeProduction(
            isolatedStoreActive: isolatedStoreActive, startupFailed: container == nil)
        _userPurpose = StateObject(wrappedValue: purposeModel)
        let languageModel = AppLanguageSettingsModel.makeProduction()
        _appLanguage = StateObject(wrappedValue: languageModel)
    }

    // 通常のストアの構成。専用のフォルダを使い、以前の場所（Application Support直下）のデータがあれば先にコピーする。
    // コピーに失敗したら起動エラーにする（空のデータで起動して、記録が消えたように見せないため）
    private static func productionConfiguration() throws -> (schema: Schema, configuration: ModelConfiguration) {
        let location = MeleteStoreLocation.production
        try LegacyStoreMigration.migrateIfNeeded(legacyDirectory: URL.applicationSupportDirectory, location: location)
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        return (schema, ModelConfiguration(schema: schema, url: location.workoutStoreURL, cloudKitDatabase: .none))
    }

#if DEBUG
    private static func isolatedStoreURLFromLaunchArguments(arguments: [String]) -> URL? {
#if MELETE_SCRATCH_ISOLATION
        guard ScratchLaunchArgumentShape.isAccepted(arguments: arguments) else { return nil }
#endif
        guard arguments.contains("--melete-ui-test-root") || arguments.contains("--melete-ui-test-store") || arguments.contains("--melete-v2-experimental") else { return nil }
        return UITestStoreIsolation.storeURL(arguments: arguments)
    }

#if MELETE_SCRATCH_ISOLATION
    private static func scratchEvidence(arguments: [String]) -> String? {
        guard let storeURL = UITestStoreIsolation.storeURL(arguments: arguments),
              let marker = try? String(contentsOf: storeURL.deletingLastPathComponent().appendingPathComponent(UITestStoreIsolation.storeMarker), encoding: .utf8),
              let uuid = UUID(uuidString: marker) else { return nil }
        return "melete-scratch-evidence-\(uuid.uuidString)-pid-\(ProcessInfo.processInfo.processIdentifier)"
    }
#endif
#endif

    private enum StartupError: LocalizedError {
        case invalidUITestStore
        case scratchStoreOpenFailed
        var errorDescription: String? {
            switch self {
            case .invalidUITestStore:
                return L10n.string("startup.error.invalidUITestStore")
            case .scratchStoreOpenFailed:
                return L10n.string("startup.error.scratchStoreOpenFailed")
            }
        }
    }

    var body: some Scene {
        // idはメニューバーのパネルからメインウィンドウを開き直すため（openWindow）
        WindowGroup(id: MainWindowNavigator.mainWindowID) {
            Group {
                if let container {
                    VStack(spacing: 0) {
#if DEBUG
                        if isolatedStoreActive {
                            Text(L10n.string("debug.isolatedStoreActive"))
                                .accessibilityIdentifier("melete-isolated-store-active")
                                .padding(6)
                        }
                        if storeMode == .isolatedV2Experimental {
                            Text(L10n.string("debug.experimentalV2Active"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("melete-experimental-v2-active")
                                .padding(4)
                        }
#if DEBUG && MELETE_SCRATCH_ISOLATION
                        if let scratchProcessMarker {
                            Text(scratchProcessMarker)
                                .accessibilityIdentifier("melete-scratch-process-evidence")
                                .accessibilityHidden(false)
                        }
#endif
#endif
                        MainView(storeMode: storeMode, aiConnection: aiConnectionSettings, workoutReminder: workoutReminder,
                                 bodyWeightStore: bodyWeightStore, goalStore: goalStore, userPurpose: userPurpose,
                                 liveChat: liveChat, navigator: navigator)
                            .modelContainer(container)
                    }
#if DEBUG
                    // UIテスト用の代わりのウィンドウ。隔離起動で専用の起動引数があるときだけ開く
                    .background(MenuBarQuickRecordProbeOpener(isAllowed: MenuBarQuickRecordProbe.isAllowed(
                        isolatedStoreActive: isolatedStoreActive, arguments: ProcessInfo.processInfo.arguments)))
#endif
                } else {
                    ContentUnavailableView(L10n.string("startup.error.title"), systemImage: "externaldrive.badge.exclamationmark",
                                           description: Text(verbatim: L10n.string("startup.error.description") + "\n" + (startupError ?? "")))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
                } else {
                    WindowMaterial().ignoresSafeArea()
                }
            }
            .background(WindowTransparencyConfigurator())
            // SwiftUIが書式化する日付などを、表示言語＋macOSの地域設定にそろえる
            .environment(\.locale, L10n.dateLocale)
        }
        .windowResizability(.contentSize)

        Settings {
            MeleteSettingsView(aiConnection: aiConnectionSettings, workoutReminder: workoutReminder, userPurpose: userPurpose,
                               appLanguage: appLanguage)
                .environment(\.locale, L10n.dateLocale)
        }

        // メニューバーのアイコン。アプリが起動している間だけ表示する（Dockのアイコンは残す）。
        // メニューバー自体には記録の内容を出さない（画面共有などで意図せず見せないため）
        MenuBarExtra {
            quickRecordPanel
        } label: {
            MeleteMenuBarMark()
                .frame(width: 18, height: 18)
                .accessibilityLabel("Melete")
        }
        .menuBarExtraStyle(.window)

#if DEBUG
        // UIテストでメニューバーのパネルを直接操作できない場合の代わりのウィンドウ（パネルと同じ画面・同じ入力欄・同じデモ）。
        // ウィンドウメニューには出さず、隔離起動で専用の起動引数があるときだけ中身を表示する
        Window(L10n.string("menuBar.probe.title"), id: MenuBarQuickRecordProbe.windowID) {
            if MenuBarQuickRecordProbe.isAllowed(isolatedStoreActive: isolatedStoreActive, arguments: ProcessInfo.processInfo.arguments) {
                // ここで accessibilityIdentifier を付けると、パネルの中のすべての要素の識別子が上書きされ、
                // UIテストが入力欄などを見つけられなくなる（ウィンドウ自体はシーンのIDで見分けられる）
                quickRecordPanel
            } else {
                Text(L10n.string("menuBar.probe.unavailable"))
                    .padding()
            }
        }
        .windowResizability(.contentSize)
        .commandsRemoved()
#endif
    }

    // メニューバーのパネルの中身。メインウィンドウと同じストア（container）・同じ設定・同じ会話を使い、自分でストアを開かない
    private var quickRecordPanel: some View {
        MenuBarQuickRecordPanel(container: container, storeMode: storeMode, isolatedStoreActive: isolatedStoreActive,
                                aiConnection: aiConnectionSettings, liveChat: liveChat, navigator: navigator,
                                model: quickRecord, bodyWeightStore: bodyWeightStore, goalStore: goalStore)
            // メインウィンドウ・設定画面と同じく、SwiftUIが書式化する日付・数値を表示言語＋macOSの地域設定にそろえる
            .environment(\.locale, L10n.dateLocale)
    }
}

/// 起動表示の境界で、旧ストア移行の既知エラーだけを表示言語に変換する。
/// それ以外のエラーは従来どおりLocalizedErrorの説明を使う。
enum StartupErrorMessage {
    static func description(for error: Error, legacyDirectory: URL) -> String {
        guard case let LegacyStoreMigrationError.copyFailed(fileName) = error else {
            return error.localizedDescription
        }
        let sourcePath = legacyDirectory.appendingPathComponent(fileName).path
        return L10n.format("startup.error.legacyStoreMigrationFailed", sourcePath)
    }
}

private struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct WindowTransparencyConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configureWindow(for: view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { configureWindow(for: view) }
    }

    private func configureWindow(for view: NSView) {
        guard let window = view.window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
    }
}

#if DEBUG && MELETE_SCRATCH_ISOLATION
/// scratch検証ビルドの起動引数の「形」だけを確認する。ファイルやストアには一切触れない純粋関数。
/// 単体テストで挙動を固定できるよう、privateにしていない。
/// root/storeは各1回必須、V2と言語フラグはそれぞれ0回か1回だけ許可する。
/// フラグ直後の値が欠けている場合の拒否はStartupRouteSelection側の責務。
enum ScratchLaunchArgumentShape {
    static func isAccepted(arguments: [String]) -> Bool {
        let flags = ["--melete-ui-test-root", "--melete-ui-test-store", "--melete-v2-experimental", AppLanguageLaunch.uiTestLanguageArgument]
        // argv[0]は実行ファイルのパスなので形チェックの対象外にする
        let values = Array(arguments.dropFirst())
        guard values.filter({ $0 == "--melete-ui-test-root" }).count == 1,
              values.filter({ $0 == "--melete-ui-test-store" }).count == 1,
              values.filter({ $0 == "--melete-v2-experimental" }).count <= 1,
              values.filter({ $0 == AppLanguageLaunch.uiTestLanguageArgument }).count <= 1,
              !values.contains(where: { $0.hasPrefix("--melete-") && !flags.contains($0) }) else { return false }
        if values.contains(AppLanguageLaunch.uiTestLanguageArgument),
           AppLanguageLaunch.requestedTestLanguage(arguments: arguments) == nil { return false }
        return true
    }
}
#endif

#if DEBUG
enum UITestStoreIsolation {
    static let rootMarker = ".melete-ui-test-root"
    static let storeMarker = ".melete-ui-test-store"

    static func storeURL(arguments: [String]) -> URL? {
        guard let rootIndex = arguments.firstIndex(of: "--melete-ui-test-root"),
              arguments.indices.contains(rootIndex + 1),
              let index = arguments.firstIndex(of: "--melete-ui-test-store"),
              arguments.indices.contains(index + 1) else { return nil }
        let manager = FileManager.default
        let root = URL(fileURLWithPath: arguments[rootIndex + 1], isDirectory: true).standardizedFileURL
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let temporaryRoot = manager.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let directory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true).standardizedFileURL
        let resolvedDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard directory.path.hasPrefix(rootPath) else { return nil }
        let relativePath = String(directory.path.dropFirst(rootPath.count))
        let expectedResolvedDirectory = resolvedRoot.appendingPathComponent(relativePath, isDirectory: true).standardizedFileURL
        let rootMarkerURL = root.appendingPathComponent(rootMarker)
        let storeMarkerURL = directory.appendingPathComponent(storeMarker)
        let rootMarkerIsNotSymlink = rootMarkerURL.resolvingSymlinksInPath().standardizedFileURL == rootMarkerURL
        let storeMarkerIsNotSymlink = storeMarkerURL.resolvingSymlinksInPath().standardizedFileURL == storeMarkerURL
        let rootAttributes = try? manager.attributesOfItem(atPath: resolvedRoot.path)
        let rootOwner = (rootAttributes?[.ownerAccountID] as? NSNumber)?.uint32Value
        let rootPermissions = (rootAttributes?[.posixPermissions] as? NSNumber)?.uint16Value
        let rootIsDirectory = (rootAttributes?[.type] as? FileAttributeType) == .typeDirectory
        let directoryAttributes = try? manager.attributesOfItem(atPath: resolvedDirectory.path)
        let directoryOwner = (directoryAttributes?[.ownerAccountID] as? NSNumber)?.uint32Value
        let directoryPermissions = (directoryAttributes?[.posixPermissions] as? NSNumber)?.uint16Value
        let directoryIsDirectory = (directoryAttributes?[.type] as? FileAttributeType) == .typeDirectory
        let rootMarkerIsRegular = (try? manager.attributesOfItem(atPath: rootMarkerURL.path)[.type] as? FileAttributeType) == .some(.typeRegular)
        let storeMarkerIsRegular = (try? manager.attributesOfItem(atPath: storeMarkerURL.path)[.type] as? FileAttributeType) == .some(.typeRegular)
        guard resolvedRoot == root,
              rootIsInAllowedArea(resolvedRoot, temporaryRoot: temporaryRoot, manager: manager),
              resolvedDirectory == expectedResolvedDirectory,
              rootOwner == getuid(),
              rootPermissions == 0o700,
              rootIsDirectory,
              rootMarkerIsNotSymlink,
              directoryOwner == getuid(),
              directoryPermissions == 0o700,
              directoryIsDirectory,
              storeMarkerIsNotSymlink,
              rootMarkerIsRegular,
              hasSingleHardLink(at: rootMarkerURL, manager: manager),
              (try? String(contentsOf: rootMarkerURL, encoding: .utf8)) == "Melete UI test root v1",
              storeMarkerIsRegular,
              hasSingleHardLink(at: storeMarkerURL, manager: manager),
              let marker = try? String(contentsOf: storeMarkerURL, encoding: .utf8),
              UUID(uuidString: marker) != nil,
              let contents = try? manager.contentsOfDirectory(atPath: directory.path),
              validStoreContents(contents, in: directory, manager: manager),
              let rootContents = try? manager.contentsOfDirectory(atPath: root.path),
              Set(rootContents) == Set([rootMarker, directory.lastPathComponent]) else { return nil }
        return directory.appendingPathComponent("Melete.store")
    }

    /// rootを置いてよい場所か。通常DEBUGはシステム一時ディレクトリ配下と、UIテスト実行役の一時ディレクトリの直下のみ。
    /// scratch検証ビルド（MELETE_SCRATCH_ISOLATION）だけ、安全条件を満たすscratch直下も許可する。
    /// 拒否理由が経路ガードであることを単体テストで確認できるよう、privateにしていない。
    static func rootIsInAllowedArea(_ root: URL, temporaryRoot: URL, manager: FileManager) -> Bool {
        let temporaryPrefix = temporaryRoot.path.hasSuffix("/") ? temporaryRoot.path : temporaryRoot.path + "/"
        if root != temporaryRoot, root.path.hasPrefix(temporaryPrefix) { return true }
        // UIテストの実行役はサンドボックス内で動くため、テストが作るrootはそのコンテナの一時ディレクトリに置かれる。
        // scratchと同じく「直下の子ディレクトリ」だけを許可し、より深い階層や一時ディレクトリ自体は拒否する
        if let runnerBase = trustedUITestRunnerTemporaryBase(manager: manager),
           root.deletingLastPathComponent().standardizedFileURL.path == runnerBase.path {
            return true
        }
#if MELETE_SCRATCH_ISOLATION
        // scratchは「直下の子ディレクトリ」だけを許可し、より深い階層やscratch自体は拒否する
        if let scratchBase = trustedScratchBase(manager: manager),
           root.deletingLastPathComponent().standardizedFileURL.path == scratchBase.path {
            return true
        }
#endif
        return false
    }

    /// ホームからの相対位置。ユーザー名などの個人パスは埋め込まない
    static let scratchRelativeComponents = [".hermes", "cache", "scratch"]

    /// UIテスト実行役（MeleteUITestsのbundle ID + ".xctrunner"）の一時ディレクトリの、ホームからの相対位置
    static let uiTestRunnerTemporaryRelativeComponents = ["Library", "Containers", "jp.iorinu.MeleteUITests.xctrunner", "Data", "tmp"]

    /// 安全条件を満たすUIテスト実行役の一時ディレクトリを返す。条件を満たさなければnil（fail closed）
    static func trustedUITestRunnerTemporaryBase(manager: FileManager = .default) -> URL? {
        trustedDirectory(underHome: uiTestRunnerTemporaryRelativeComponents, manager: manager)
    }

    /// 安全条件を満たすscratchの場所を返す。条件を満たさなければnil（fail closed）。
    /// この関数自体は場所の計算だけで、許可するかどうかはrootIsInAllowedAreaのコンパイル条件で決まる。
    static func trustedScratchBase(manager: FileManager = .default) -> URL? {
        trustedDirectory(underHome: scratchRelativeComponents, manager: manager)
    }

    /// ホームから相対位置をたどり、途中のすべての階層が信頼できるディレクトリのときだけ、その場所を返す
    private static func trustedDirectory(underHome components: [String], manager: FileManager) -> URL? {
        // HOME環境変数は起動時に差し替えられるため使わず、パスワードDBのホームを使う
        guard let entry = getpwuid(getuid()), let homePointer = entry.pointee.pw_dir else { return nil }
        let home = URL(fileURLWithPath: String(cString: homePointer), isDirectory: true).standardizedFileURL
        guard home.path != "/", home.resolvingSymlinksInPath().standardizedFileURL == home else { return nil }
        var current = home
        for component in components {
            current = current.appendingPathComponent(component, isDirectory: true)
            guard isTrustedDirectory(current, manager: manager) else { return nil }
        }
        return current.standardizedFileURL
    }

    /// symlinkでない実ディレクトリで、所有者が自分、group/otherに書き込み権限がないこと
    static func isTrustedDirectory(_ url: URL, manager: FileManager) -> Bool {
        // attributesOfItemはsymlinkをたどらないため、symlinkならtypeがtypeSymbolicLinkになり拒否される
        guard let attributes = try? manager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value else { return false }
        return permissions & 0o022 == 0
    }

    private static func validStoreContents(_ contents: [String], in directory: URL, manager: FileManager) -> Bool {
        // 書き込みロックのファイル（StoreWriteLock）は、保存したことのある隔離ストアに残る
        // 体重のストア（BodyWeightStore）・目標のストア（GoalStore）も同じフォルダに置く
        let allowedNames: Set<String> = [storeMarker, "Melete.store", "Melete.store-wal", "Melete.store-shm",
                                         "Melete.store" + StoreWriteLock.lockFileSuffix,
                                         BodyWeightStore.fileName, BodyWeightStore.fileName + "-wal", BodyWeightStore.fileName + "-shm",
                                         BodyWeightStore.fileName + StoreWriteLock.lockFileSuffix,
                                         GoalStore.fileName, GoalStore.fileName + "-wal", GoalStore.fileName + "-shm",
                                         GoalStore.fileName + StoreWriteLock.lockFileSuffix]
        guard Set(contents).isSubset(of: allowedNames), contents.contains(storeMarker) else { return false }
        for name in contents where name != storeMarker {
            let url = directory.appendingPathComponent(name)
            guard url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL,
                   let attributes = try? manager.attributesOfItem(atPath: url.path),
                   attributes[.type] as? FileAttributeType == .typeRegular,
                   hasSingleHardLink(attributes) else { return false }
        }
        return true
    }

    private static func hasSingleHardLink(at url: URL, manager: FileManager) -> Bool {
        guard let attributes = try? manager.attributesOfItem(atPath: url.path) else { return false }
        return hasSingleHardLink(attributes)
    }

    private static func hasSingleHardLink(_ attributes: [FileAttributeKey: Any]) -> Bool {
        guard let count = attributes[.referenceCount] as? NSNumber else { return false }
        return count.uint64Value == 1
    }
}
#endif
