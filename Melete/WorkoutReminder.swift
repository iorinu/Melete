import Foundation
import SwiftData
import UserNotifications

// 運動の通知（FR-13）。最後の運動日から設定日数が空いたら、次の運動記録まで毎日、設定時刻に通知する。
// macOSの予約には「N日後から毎日」を1件で表す方法が無いため、次の組み合わせで予約する（利用者と合意）:
// - 通知を出し始める日がまだ先: その日から1日ずつの単発の予約を最大 maxOneShotDays 日分入れる
// - 出し始める日を過ぎてから予約し直す（アプリを開いた・記録を変えた等）: 毎日の繰り返し予約1件にする（期限なく届く）
// 通知が始まる前から maxOneShotDays 日以上アプリを開かないと、単発の予約が尽きて通知が止まる。
// 通知の文面には設定した日数だけを入れ、種目名や記録の値は入れない（ロック画面にも表示されるため）

struct WorkoutReminderSettings: Equatable {
    var isEnabled = false
    // 最後の運動日から何日空いたら通知するか。例: 1日に運動して7日なら、最初の通知は8日
    var daysAfterLastWorkout = 7
    var hour = 20
    var minute = 0

    static let allowedDays = 1...60

    private static let enabledKey = "MeleteWorkoutReminderEnabled"
    private static let daysKey = "MeleteWorkoutReminderDays"
    private static let hourKey = "MeleteWorkoutReminderHour"
    private static let minuteKey = "MeleteWorkoutReminderMinute"

    // 保存されていない・範囲外の値は初期値にする
    init(defaults: UserDefaults) {
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        if let days = defaults.object(forKey: Self.daysKey) as? Int, Self.allowedDays.contains(days) { daysAfterLastWorkout = days }
        if let hour = defaults.object(forKey: Self.hourKey) as? Int, (0...23).contains(hour) { self.hour = hour }
        if let minute = defaults.object(forKey: Self.minuteKey) as? Int, (0...59).contains(minute) { self.minute = minute }
    }

    init() {}

    func save(to defaults: UserDefaults) {
        defaults.set(isEnabled, forKey: Self.enabledKey)
        defaults.set(daysAfterLastWorkout, forKey: Self.daysKey)
        defaults.set(hour, forKey: Self.hourKey)
        defaults.set(minute, forKey: Self.minuteKey)
    }
}

// 予約の計算。時計と暦を引数で受け取る純粋な関数にして、固定した時刻・タイムゾーンで単体テストする
enum WorkoutReminderSchedule {
    // 単発の予約の最大日数。macOSの1アプリあたりの予約上限（64件）より少なくする
    static let maxOneShotDays = 60

    struct Plan: Equatable {
        // 単発の予約の日付（年・月・日）。毎日の繰り返しにするなら空
        let oneShotDays: [DateComponents]
        let repeatsDaily: Bool
        // 次に通知する日時（画面の表示用）。予約しないならnil
        let nextFireDate: Date?

        static let none = Plan(oneShotDays: [], repeatsDaily: false, nextFireDate: nil)
    }

    /// lastWorkoutDay は最後の運動の実施日（yyyy-MM-dd）。運動の記録が無ければnil（通知しない）
    static func plan(lastWorkoutDay: String?, settings: WorkoutReminderSettings, now: Date, calendar: Calendar) -> Plan {
        guard settings.isEnabled, let lastWorkoutDay,
              WorkoutReminderSettings.allowedDays.contains(settings.daysAfterLastWorkout),
              let lastDay = day(from: lastWorkoutDay, calendar: calendar),
              let startDay = calendar.date(byAdding: .day, value: settings.daysAfterLastWorkout, to: lastDay) else {
            return .none
        }
        let today = calendar.startOfDay(for: now)
        if startDay <= today {
            // 出し始める日を過ぎている: 毎日の繰り返し。今日の時刻を過ぎていれば次は明日
            guard let todayFire = fireDate(on: today, settings: settings, calendar: calendar) else { return .none }
            let next = todayFire > now ? todayFire : calendar.date(byAdding: .day, value: 1, to: todayFire)
            return Plan(oneShotDays: [], repeatsDaily: true, nextFireDate: next)
        }
        // まだ先: 出し始める日から1日ずつ単発で予約する
        let days = (0..<maxOneShotDays).compactMap { offset -> DateComponents? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: startDay) else { return nil }
            return calendar.dateComponents([.year, .month, .day], from: date)
        }
        return Plan(oneShotDays: days, repeatsDaily: false, nextFireDate: fireDate(on: startDay, settings: settings, calendar: calendar))
    }

    static func day(from text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func fireDate(on day: Date, settings: WorkoutReminderSettings, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: settings.hour, minute: settings.minute, second: 0, of: day)
    }
}

// MARK: - 通知センター

// UNUserNotificationCenterのうち、ここで使う操作だけ。テストでは偽物に差し替える
@MainActor protocol WorkoutReminderNotificationCenter {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func pendingRequestIdentifiers() async -> [String]
    func removePendingRequests(withIdentifiers identifiers: [String])
    func add(_ request: UNNotificationRequest) async throws
}

@MainActor final class SystemWorkoutReminderNotificationCenter: WorkoutReminderNotificationCenter {
    private let center = UNUserNotificationCenter.current()

    init() {
        // Meleteを開いている間に通知の時刻になっても表示されるようにする（既定では前面のアプリの通知は表示されない）
        center.delegate = WorkoutReminderForegroundPresenter.shared
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func pendingRequestIdentifiers() async -> [String] {
        await center.pendingNotificationRequests().map(\.identifier)
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func add(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }
}

// Meleteの運動の通知だけを、アプリが前面にあるときも表示する
final class WorkoutReminderForegroundPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WorkoutReminderForegroundPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        notification.request.identifier.hasPrefix(WorkoutReminderModel.identifierPrefix) ? [.banner, .sound] : []
    }
}

// MARK: - 設定と予約の管理

@MainActor final class WorkoutReminderModel: ObservableObject {
    enum Permission: Equatable {
        case unknown
        case notDetermined
        case allowed
        case denied
    }

    // Meleteが予約する通知のIDの先頭。作り直すときは、これで始まる予約だけを消す
    nonisolated static let identifierPrefix = "jp.iorinu.Melete.workoutReminder."

    @Published private(set) var settings: WorkoutReminderSettings
    @Published private(set) var permission: Permission = .unknown
    @Published private(set) var plan: WorkoutReminderSchedule.Plan = .none
    // 予約できなかった・許可が無いなどの理由。値や記録の内容は含めない固定の文言
    @Published private(set) var message: String?
    // 最後に渡された最後の運動日。設定を変えたときの予約し直しに使う
    @Published private(set) var lastWorkoutDay: String?
    // nilなら操作できない（UIテスト用の隔離ストアなど）
    let disabledReason: String?

    private let center: (any WorkoutReminderNotificationCenter)?
    private let defaults: UserDefaults?
    private let now: @MainActor () -> Date
    private let calendar: () -> Calendar
    // 予約し直しを1つずつ行うための状態。予約し直しは通知センターの処理を待つ間に別の予約し直しが割り込めるので、
    // 重なると古い記録・設定で予約した結果が最後に残ることがある（保存→削除が続いたときなど）。
    // 実行中に来た依頼は「もう一度やり直す」印にまとめ、実行中のものが終わったら、その時点の最新の状態でやり直す
    private var isRescheduling = false
    private var needsAnotherReschedule = false
    // 実行中に予約し直しを頼んだ呼び出し元。最新の状態でのやり直しが終わるまで待たせる
    private var rescheduleWaiters: [CheckedContinuation<Void, Never>] = []
    // 許可確認中に新しいオン・オフ操作があれば、古い結果を適用しない
    private var enabledIntentGeneration = 0
    // 通知の文面の言語。起動時に決めた表示言語で、動作中は変わらない。
    // 言語の切替だけでは予約し直さず、予約済みの通知は予約したときの言語のまま（再起動後の予約し直しから新しい言語になる）
    private let localizer: Localizer

    init(center: any WorkoutReminderNotificationCenter, defaults: UserDefaults, localizer: Localizer = L10n.current,
         now: @escaping @MainActor () -> Date = { Date() }, calendar: @escaping () -> Calendar = { Calendar.current }) {
        self.center = center
        self.defaults = defaults
        self.localizer = localizer
        self.now = now
        self.calendar = calendar
        settings = WorkoutReminderSettings(defaults: defaults)
        disabledReason = nil
    }

    init(disabledReason: String) {
        center = nil
        defaults = nil
        localizer = L10n.current
        now = { Date() }
        calendar = { Calendar.current }
        settings = WorkoutReminderSettings()
        self.disabledReason = disabledReason
    }

    /// 本番の構成。UIテスト用の隔離ストアや起動エラーのときは予約しない
    static func makeProduction(isolatedStoreActive: Bool, startupFailed: Bool) -> WorkoutReminderModel {
        if isolatedStoreActive { return WorkoutReminderModel(disabledReason: L10n.string("reminder.disabled.uiTest")) }
        if startupFailed { return WorkoutReminderModel(disabledReason: L10n.string("reminder.disabled.startupFailed")) }
        return WorkoutReminderModel(center: SystemWorkoutReminderNotificationCenter(), defaults: .standard)
    }

    var isAvailable: Bool { center != nil }

    // 通知をオンにする。まだ許可を求めていなければmacOSの許可を求め、許可されなければオフのままにする
    func setEnabled(_ enabled: Bool) async {
        guard let center else { return }
        enabledIntentGeneration += 1
        let intentGeneration = enabledIntentGeneration
        message = nil
        if enabled {
            var status = await center.authorizationStatus()
            guard intentGeneration == enabledIntentGeneration else { return }
            if status == .notDetermined {
                _ = try? await center.requestAuthorization()
                status = await center.authorizationStatus()
            }
            guard intentGeneration == enabledIntentGeneration else { return }
            permission = Self.permission(from: status)
            guard permission == .allowed else {
                message = localizer.string("reminder.error.notAllowed")
                return
            }
        }
        update { $0.isEnabled = enabled }
        await reschedule()
    }

    func setDays(_ days: Int) async {
        guard WorkoutReminderSettings.allowedDays.contains(days) else { return }
        update { $0.daysAfterLastWorkout = days }
        await reschedule()
    }

    func setTime(hour: Int, minute: Int) async {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return }
        update {
            $0.hour = hour
            $0.minute = minute
        }
        await reschedule()
    }

    /// 最後の運動日が変わった（記録の追加・日付の修正・削除）とき、起動時、日付・タイムゾーンが変わったときに呼ぶ
    func workoutsChanged(lastWorkoutDay: String?) async {
        self.lastWorkoutDay = lastWorkoutDay
        await reschedule()
    }

    func refreshPermission() async {
        guard let center else { return }
        permission = Self.permission(from: await center.authorizationStatus())
    }

    // Meleteの古い予約をすべて消してから、今の設定と最後の運動日で予約し直す。
    // オフ・許可なし・記録なしなら、消すだけで予約しない（古い通知を残さない）。
    // 重なって呼ばれても1つずつ行い、最後は必ず最新の設定と最後の運動日で予約した状態になる。
    // 戻るのは、呼んだ時点より後の状態での予約し直しが終わってから
    func reschedule() async {
        guard center != nil else { return }
        if isRescheduling {
            needsAnotherReschedule = true
            await withCheckedContinuation { rescheduleWaiters.append($0) }
            return
        }
        isRescheduling = true
        repeat {
            needsAnotherReschedule = false
            await rescheduleOnce()
        } while needsAnotherReschedule
        isRescheduling = false
        let waiters = rescheduleWaiters
        rescheduleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // 1回分の予約し直し。reschedule() からだけ呼ぶ（同時に2つ動かさない）
    private func rescheduleOnce() async {
        guard let center else { return }
        let ownIdentifiers = await center.pendingRequestIdentifiers().filter { $0.hasPrefix(Self.identifierPrefix) }
        center.removePendingRequests(withIdentifiers: ownIdentifiers)
        permission = Self.permission(from: await center.authorizationStatus())
        guard settings.isEnabled, permission == .allowed else {
            plan = .none
            return
        }
        let newPlan = WorkoutReminderSchedule.plan(lastWorkoutDay: lastWorkoutDay, settings: settings, now: now(), calendar: calendar())
        do {
            for request in Self.requests(for: newPlan, settings: settings, localizer: localizer) {
                try await center.add(request)
            }
            plan = newPlan
        } catch {
            // 一部だけ予約された状態を残さない
            let added = await center.pendingRequestIdentifiers().filter { $0.hasPrefix(Self.identifierPrefix) }
            center.removePendingRequests(withIdentifiers: added)
            plan = .none
            message = localizer.string("reminder.error.scheduleFailed")
        }
    }

    /// 予約する通知。文面は渡された言語で作り、時刻・日付・識別子は言語によらない
    static func requests(for plan: WorkoutReminderSchedule.Plan, settings: WorkoutReminderSettings,
                         localizer: Localizer = L10n.current) -> [UNNotificationRequest] {
        let content = UNMutableNotificationContent()
        content.title = "Melete"
        content.body = localizer.format("reminder.notification.body", settings.daysAfterLastWorkout)
        content.sound = .default
        // 日付・時刻はタイムゾーンを付けずに指定し、その時点の端末の暦で配信させる（タイムゾーンを変えても現地の時刻に届く）
        if plan.repeatsDaily {
            let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: settings.hour, minute: settings.minute), repeats: true)
            return [UNNotificationRequest(identifier: identifierPrefix + "daily", content: content, trigger: trigger)]
        }
        return plan.oneShotDays.map { day in
            var components = day
            components.hour = settings.hour
            components.minute = settings.minute
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let id = String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
            return UNNotificationRequest(identifier: identifierPrefix + id, content: content, trigger: trigger)
        }
    }

    private func update(_ change: (inout WorkoutReminderSettings) -> Void) {
        var next = settings
        change(&next)
        settings = next
        if let defaults { next.save(to: defaults) }
    }

    private static func permission(from status: UNAuthorizationStatus) -> Permission {
        switch status {
        case .authorized, .provisional: .allowed
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }
}

// 運動記録の保存を見張り、最後の運動日が変わったら知らせる。
// 通知の予約し直しは MainView の onChange でも行うが、メインウィンドウを1つも開いていないとき
// （メニューバーのパネルから記録を承認・修正・削除したときなど）にも効くよう、アプリ全体で1つ持つ。
// 読むだけで、ストアには書かない
@MainActor final class WorkoutLastDayObserver {
    private let container: ModelContainer
    private let onChange: (String?) -> Void
    // 最後に知らせた最後の運動日。まだ知らせていなければ .none（記録が無い nil とは区別する）
    private var reportedDay: String??
    private var observation: NSObjectProtocol?

    /// - Parameter onChange: 最後の運動日（記録が無ければnil）が変わったときに呼ぶ
    init(container: ModelContainer, onChange: @escaping (String?) -> Void) {
        self.container = container
        self.onChange = onChange
        // ストアの保存はメインスレッドで行う（AGENTS.md「保存の排他」）。受け取りもメインスレッドにそろえる
        observation = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { [weak self] note in
            let context = note.object as? ModelContext
            MainActor.assumeIsolated { self?.contextDidSave(context) }
        }
    }

    deinit {
        if let observation { NotificationCenter.default.removeObserver(observation) }
    }

    private func contextDidSave(_ context: ModelContext?) {
        // ほかのストア（体重・目標・デモ用メモリ）の保存は関係ない
        guard let context, context.container === container else { return }
        var descriptor = FetchDescriptor<Workout>(sortBy: [SortDescriptor(\.day, order: .reverse)])
        descriptor.fetchLimit = 1
        // 読めなかったときは何もしない（古い予約は、次に読めたときか MainView が直す）
        guard let workouts = try? container.mainContext.fetch(descriptor) else { return }
        let day = workouts.first?.day
        guard reportedDay != .some(day) else { return }
        reportedDay = .some(day)
        onChange(day)
    }
}
