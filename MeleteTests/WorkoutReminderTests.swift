import XCTest
import UserNotifications
@testable import Melete

/// 運動の通知（FR-13）のテスト。予約の計算は固定した時刻とタイムゾーンで、予約の実行は偽の通知センターで確かめる。
/// 実際のmacOSの通知センターには触れない
@MainActor
final class WorkoutReminderTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func enabled(days: Int = 7, hour: Int = 20, minute: Int = 0) -> WorkoutReminderSettings {
        var settings = WorkoutReminderSettings()
        settings.isEnabled = true
        settings.daysAfterLastWorkout = days
        settings.hour = hour
        settings.minute = minute
        return settings
    }

    private func ymd(_ components: DateComponents) -> String {
        String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    // MARK: - 予約の計算

    func testNoPlanWhenDisabledOrNoWorkout() {
        var off = enabled()
        off.isEnabled = false
        XCTAssertEqual(WorkoutReminderSchedule.plan(lastWorkoutDay: "2026-12-01", settings: off, now: date(2026, 12, 2), calendar: calendar), .none)
        XCTAssertEqual(WorkoutReminderSchedule.plan(lastWorkoutDay: nil, settings: enabled(), now: date(2026, 12, 2), calendar: calendar), .none,
                       "最初の運動記録の前は通知しない")
    }

    func testFutureStartSchedulesSixtyDailyOneShotsFromLastDayPlusDays() throws {
        // 設計書の例: 1日に運動して7日なら、最初の通知は8日20時
        let plan = WorkoutReminderSchedule.plan(lastWorkoutDay: "2026-12-01", settings: enabled(), now: date(2026, 12, 2, 9), calendar: calendar)
        XCTAssertFalse(plan.repeatsDaily)
        XCTAssertEqual(plan.oneShotDays.count, WorkoutReminderSchedule.maxOneShotDays)
        XCTAssertEqual(plan.oneShotDays.first.map(ymd), "2026-12-08")
        XCTAssertEqual(plan.oneShotDays.last.map(ymd), "2027-02-05", "月・年をまたいで1日ずつ")
        XCTAssertEqual(plan.nextFireDate, date(2026, 12, 8, 20))
    }

    func testStartTodayOrPastRepeatsDailyFromNextTime() {
        // 開始日が今日で、時刻の前なら今日から
        let beforeTime = WorkoutReminderSchedule.plan(lastWorkoutDay: "2026-12-01", settings: enabled(), now: date(2026, 12, 8, 19, 59), calendar: calendar)
        XCTAssertTrue(beforeTime.repeatsDaily)
        XCTAssertTrue(beforeTime.oneShotDays.isEmpty)
        XCTAssertEqual(beforeTime.nextFireDate, date(2026, 12, 8, 20))
        // 時刻を過ぎていれば明日から
        let afterTime = WorkoutReminderSchedule.plan(lastWorkoutDay: "2026-12-01", settings: enabled(), now: date(2026, 12, 8, 20, 1), calendar: calendar)
        XCTAssertEqual(afterTime.nextFireDate, date(2026, 12, 9, 20))
        // 開始日をとうに過ぎていれば毎日
        let past = WorkoutReminderSchedule.plan(lastWorkoutDay: "2026-10-01", settings: enabled(days: 3, hour: 7, minute: 30),
                                               now: date(2026, 12, 8, 6), calendar: calendar)
        XCTAssertTrue(past.repeatsDaily)
        XCTAssertEqual(past.nextFireDate, date(2026, 12, 8, 7, 30))
    }

    func testDayBeforeStartIsStillOneShot() {
        let plan = WorkoutReminderSchedule.plan(lastWorkoutDay: "2026-12-01", settings: enabled(), now: date(2026, 12, 7, 23, 59), calendar: calendar)
        XCTAssertFalse(plan.repeatsDaily, "前日はまだ単発の予約")
        XCTAssertEqual(plan.oneShotDays.first.map(ymd), "2026-12-08")
    }

    // MARK: - 予約の実行

    @MainActor private final class FakeCenter: WorkoutReminderNotificationCenter {
        var status: UNAuthorizationStatus = .notDetermined
        var grantOnRequest = true
        var requestCount = 0
        var pending: [UNNotificationRequest] = []
        var failAddAfter: Int?

        func authorizationStatus() async -> UNAuthorizationStatus { status }
        func requestAuthorization() async throws -> Bool {
            requestCount += 1
            status = grantOnRequest ? .authorized : .denied
            return grantOnRequest
        }
        func pendingRequestIdentifiers() async -> [String] { pending.map(\.identifier) }
        func removePendingRequests(withIdentifiers identifiers: [String]) {
            pending.removeAll { identifiers.contains($0.identifier) }
        }
        func add(_ request: UNNotificationRequest) async throws {
            if let limit = failAddAfter, pending.filter({ $0.identifier.hasPrefix(WorkoutReminderModel.identifierPrefix) }).count >= limit {
                throw NSError(domain: "synthetic", code: 1)
            }
            pending.removeAll { $0.identifier == request.identifier }
            pending.append(request)
        }
        var own: [UNNotificationRequest] { pending.filter { $0.identifier.hasPrefix(WorkoutReminderModel.identifierPrefix) } }
    }

    private func makeModel(_ center: FakeCenter, now: Date) throws -> (WorkoutReminderModel, UserDefaults, String) {
        let suite = "MeleteTests.WorkoutReminder.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let calendar = self.calendar
        return (WorkoutReminderModel(center: center, defaults: defaults, now: { now }, calendar: { calendar }), defaults, suite)
    }

    func testEnablingAsksPermissionAndSchedulesAndKeepsOtherAppsRequests() async throws {
        let center = FakeCenter()
        let foreign = UNNotificationRequest(identifier: "other.app.request", content: UNMutableNotificationContent(), trigger: nil)
        center.pending = [foreign]
        let (model, defaults, suite) = try makeModel(center, now: date(2026, 12, 2, 9))
        defer { defaults.removePersistentDomain(forName: suite) }

        await model.workoutsChanged(lastWorkoutDay: "2026-12-01")
        XCTAssertTrue(center.own.isEmpty, "オフのうちは予約しない")

        await model.setEnabled(true)
        XCTAssertEqual(center.requestCount, 1, "オンにしたときに許可を求める")
        XCTAssertTrue(model.settings.isEnabled)
        XCTAssertEqual(center.own.count, WorkoutReminderSchedule.maxOneShotDays)
        XCTAssertTrue(center.pending.contains { $0.identifier == "other.app.request" }, "Melete以外の予約には触れない")

        // 運動を記録したら、古い予約を消して作り直す
        await model.workoutsChanged(lastWorkoutDay: "2026-12-02")
        let firstTrigger = try XCTUnwrap(center.own.compactMap { $0.trigger as? UNCalendarNotificationTrigger }
            .map(\.dateComponents).min { ymd($0) < ymd($1) })
        XCTAssertEqual(ymd(firstTrigger), "2026-12-09")
        XCTAssertEqual(center.own.count, WorkoutReminderSchedule.maxOneShotDays, "古い予約を残さない")

        // オフにしたら全部消す
        await model.setEnabled(false)
        XCTAssertTrue(center.own.isEmpty)
        XCTAssertEqual(center.pending.map(\.identifier), ["other.app.request"])

        // 設定は保存され、作り直したモデルでも引き継ぐ
        await model.setDays(10)
        await model.setTime(hour: 7, minute: 15)
        let reloaded = WorkoutReminderSettings(defaults: defaults)
        XCTAssertEqual(reloaded.daysAfterLastWorkout, 10)
        XCTAssertEqual(reloaded.hour, 7)
        XCTAssertEqual(reloaded.minute, 15)
        XCTAssertFalse(reloaded.isEnabled)
    }

    func testDeniedPermissionKeepsReminderOff() async throws {
        let center = FakeCenter()
        center.grantOnRequest = false
        let (model, defaults, suite) = try makeModel(center, now: date(2026, 12, 2, 9))
        defer { defaults.removePersistentDomain(forName: suite) }
        await model.workoutsChanged(lastWorkoutDay: "2026-12-01")

        await model.setEnabled(true)
        XCTAssertFalse(model.settings.isEnabled)
        XCTAssertEqual(model.permission, .denied)
        XCTAssertNotNil(model.message)
        XCTAssertTrue(center.own.isEmpty)
    }

    func testRepeatingAfterStartAndNoPartialScheduleOnFailure() async throws {
        let center = FakeCenter()
        center.status = .authorized
        let (model, defaults, suite) = try makeModel(center, now: date(2026, 12, 20, 9))
        defer { defaults.removePersistentDomain(forName: suite) }
        await model.setEnabled(true)
        await model.workoutsChanged(lastWorkoutDay: "2026-12-01")
        XCTAssertEqual(center.own.count, 1, "開始日を過ぎていれば毎日の繰り返し1件")
        let trigger = try XCTUnwrap(center.own.first?.trigger as? UNCalendarNotificationTrigger)
        XCTAssertTrue(trigger.repeats)
        XCTAssertEqual(trigger.dateComponents.hour, 20)
        XCTAssertNil(trigger.dateComponents.day)

        // 予約の途中で失敗したら、一部だけ予約した状態を残さない
        center.failAddAfter = 5
        await model.workoutsChanged(lastWorkoutDay: "2026-12-19")
        XCTAssertTrue(center.own.isEmpty)
        XCTAssertNotNil(model.message)
        XCTAssertEqual(model.plan, .none)
    }

    func testDisabledModelNeverTouchesCenter() async {
        let model = WorkoutReminderModel(disabledReason: "テスト用")
        await model.setEnabled(true)
        await model.workoutsChanged(lastWorkoutDay: "2026-12-01")
        XCTAssertFalse(model.settings.isEnabled)
        XCTAssertFalse(model.isAvailable)
    }

    func testRequestsContainOnlyDaysAndUniqueIdentifiers() {
        let settings = enabled(days: 5, hour: 21, minute: 45)
        let plan = WorkoutReminderSchedule.plan(lastWorkoutDay: "2026-12-01", settings: settings, now: date(2026, 12, 2), calendar: calendar)
        let requests = WorkoutReminderModel.requests(for: plan, settings: settings)
        XCTAssertEqual(Set(requests.map(\.identifier)).count, requests.count)
        XCTAssertTrue(requests.allSatisfy { $0.identifier.hasPrefix(WorkoutReminderModel.identifierPrefix) })
        let content = requests[0].content
        XCTAssertEqual(content.body, "最後の運動から5日以上たちました。運動したら記録しましょう。")
        let trigger = requests[0].trigger as? UNCalendarNotificationTrigger
        XCTAssertEqual(trigger?.dateComponents.hour, 21)
        XCTAssertEqual(trigger?.dateComponents.minute, 45)
        XCTAssertNil(trigger?.dateComponents.timeZone, "タイムゾーンを付けず、その時点の端末の時刻で届ける")
    }
}
