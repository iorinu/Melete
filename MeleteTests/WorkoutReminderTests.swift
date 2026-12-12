import XCTest
import UserNotifications
import Combine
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
        // true にすると、次の add を release() まで止める（予約し直しが重なる順番を作るため）
        var holdsNextAdd = false
        private(set) var isHoldingAdd = false
        private var heldAdd: CheckedContinuation<Void, Never>?
        private var addWasReleased = false
        var addEntered: (() -> Void)?
        var holdsAuthorization = false
        private var authorizationContinuation: CheckedContinuation<Bool, Never>?
        private var authorizationResolution: Bool?
        var authorizationRequestEntered: (() -> Void)?
        var holdsStatus = false
        private var statusContinuation: CheckedContinuation<UNAuthorizationStatus, Never>?
        private var statusResolution: UNAuthorizationStatus?
        var statusRequestEntered: (() -> Void)?

        func release() {
            addWasReleased = true
            isHoldingAdd = false
            heldAdd?.resume()
            heldAdd = nil
        }

        func releaseAuthorization(_ granted: Bool) {
            status = granted ? .authorized : .denied
            authorizationResolution = granted
            authorizationContinuation?.resume(returning: granted)
            authorizationContinuation = nil
        }

        func releaseStatus(_ status: UNAuthorizationStatus) {
            self.status = status
            statusResolution = status
            statusContinuation?.resume(returning: status)
            statusContinuation = nil
        }

        func authorizationStatus() async -> UNAuthorizationStatus {
            guard holdsStatus else { return status }
            holdsStatus = false
            return await withCheckedContinuation {
                if let statusResolution {
                    $0.resume(returning: statusResolution)
                    return
                }
                statusContinuation = $0
                statusRequestEntered?()
            }
        }
        func requestAuthorization() async throws -> Bool {
            requestCount += 1
            if holdsAuthorization {
                holdsAuthorization = false
                return await withCheckedContinuation {
                    if let authorizationResolution {
                        $0.resume(returning: authorizationResolution)
                        return
                    }
                    authorizationContinuation = $0
                    authorizationRequestEntered?()
                }
            }
            status = grantOnRequest ? .authorized : .denied
            return grantOnRequest
        }
        func pendingRequestIdentifiers() async -> [String] { pending.map(\.identifier) }
        func removePendingRequests(withIdentifiers identifiers: [String]) {
            pending.removeAll { identifiers.contains($0.identifier) }
        }
        func add(_ request: UNNotificationRequest) async throws {
            if holdsNextAdd {
                holdsNextAdd = false
                isHoldingAdd = true
                await withCheckedContinuation {
                    if addWasReleased {
                        $0.resume()
                        return
                    }
                    heldAdd = $0
                    addEntered?()
                    addEntered = nil
                }
            }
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

    // 予約し直しが重なっても、最後は最新の最後の運動日で予約した状態になる。
    // 記録の保存で予約し直している途中（通知の追加を待っている間）に、その記録を削除した場合
    func testOverlappingReschedulesEndWithLatestWorkoutState() async throws {
        let center = FakeCenter()
        center.status = .authorized
        let (model, defaults, suite) = try makeModel(center, now: date(2026, 12, 2, 9))
        defer { defaults.removePersistentDomain(forName: suite) }
        defer { center.release() }
        await model.setEnabled(true)

        center.holdsNextAdd = true
        let addStarted = expectation(description: "最初の追加が保留される")
        center.addEntered = { addStarted.fulfill() }
        let saving = Task { await model.workoutsChanged(lastWorkoutDay: "2026-12-01") }
        await fulfillment(of: [addStarted], timeout: 2)
        // 保存の予約し直しが通知の追加で止まっている間に、記録を削除した
        let deleteEntered = expectation(description: "削除操作が最新状態を反映する")
        var deletingCompleted = false
        let observation = model.$lastWorkoutDay
            .dropFirst()
            .sink { day in
                if day == nil { deleteEntered.fulfill() }
            }
        defer { observation.cancel() }
        let deleting = Task {
            await model.workoutsChanged(lastWorkoutDay: nil)
            deletingCompleted = true
        }
        await fulfillment(of: [deleteEntered], timeout: 2)
        XCTAssertFalse(deletingCompleted, "削除側は先行する追加の解放を待っている")
        let savingFinished = expectation(description: "保存側が終了する")
        let deletingFinished = expectation(description: "削除側が終了する")
        let savingCompletion = Task { await saving.value; savingFinished.fulfill() }
        let deletingCompletion = Task { await deleting.value; deletingFinished.fulfill() }
        center.release()
        await fulfillment(of: [savingFinished, deletingFinished], timeout: 3)
        _ = savingCompletion
        _ = deletingCompletion

        XCTAssertNil(model.lastWorkoutDay)
        XCTAssertTrue(center.own.isEmpty, "削除した記録をもとにした予約を残さない")
        XCTAssertEqual(model.plan, .none, "表示する予定も削除後の状態にする")

        // その後に記録すれば、また予約する（1つずつ行う仕組みが止まったままにならない）
        let subsequentSaveFinished = expectation(description: "その後の保存も終了する")
        Task {
            await model.workoutsChanged(lastWorkoutDay: "2026-12-02")
            subsequentSaveFinished.fulfill()
        }
        await fulfillment(of: [subsequentSaveFinished], timeout: 3)
        XCTAssertEqual(center.own.count, WorkoutReminderSchedule.maxOneShotDays)
    }

    func testDisableInvalidatesInFlightEnableAuthorization() async throws {
        let center = FakeCenter()
        center.status = .notDetermined
        center.holdsAuthorization = true
        let requestEntered = expectation(description: "許可要求が保留される")
        center.authorizationRequestEntered = { requestEntered.fulfill() }
        let (model, defaults, suite) = try makeModel(center, now: date(2026, 12, 2, 9))
        defer { defaults.removePersistentDomain(forName: suite) }
        defer { center.releaseAuthorization(true) }
        await model.workoutsChanged(lastWorkoutDay: "2026-12-01")

        let enableFinished = expectation(description: "古いオン操作が終了する")
        Task {
            await model.setEnabled(true)
            enableFinished.fulfill()
        }
        await fulfillment(of: [requestEntered], timeout: 2)
        let disableFinished = expectation(description: "新しいオフ操作が終了する")
        Task {
            await model.setEnabled(false)
            disableFinished.fulfill()
        }
        await fulfillment(of: [disableFinished], timeout: 2)
        center.releaseAuthorization(true)
        await fulfillment(of: [enableFinished], timeout: 2)

        XCTAssertFalse(model.settings.isEnabled, "新しいオフ操作を古い許可結果で上書きしない")
        XCTAssertFalse(WorkoutReminderSettings(defaults: defaults).isEnabled, "オフ設定が保存される")
        XCTAssertEqual(model.plan, .none)
        XCTAssertTrue(center.own.isEmpty)
    }

    func testDisableDuringInitialStatusCheckDoesNotRequestAuthorization() async throws {
        let center = FakeCenter()
        center.holdsStatus = true
        let statusEntered = expectation(description: "初回の許可状態確認が保留される")
        center.statusRequestEntered = { statusEntered.fulfill() }
        let (model, defaults, suite) = try makeModel(center, now: date(2026, 12, 2, 9))
        defer { defaults.removePersistentDomain(forName: suite) }
        defer { center.releaseStatus(.notDetermined) }

        let enableFinished = expectation(description: "古いオン操作が終了する")
        let enabling = Task {
            await model.setEnabled(true)
            enableFinished.fulfill()
        }
        await fulfillment(of: [statusEntered], timeout: 2)
        await model.setEnabled(false)
        center.releaseStatus(.notDetermined)
        await fulfillment(of: [enableFinished], timeout: 2)
        XCTAssertEqual(center.requestCount, 0, "失効したオン操作は許可要求を出さない")
        XCTAssertFalse(model.settings.isEnabled)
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
        let japaneseLocalizer = Localizer(language: .japanese, showsMissingKeys: true)
        let englishLocalizer = Localizer(language: .english, showsMissingKeys: true)
        let japanese = WorkoutReminderModel.requests(for: plan, settings: settings, localizer: japaneseLocalizer)
        LocalizationAssertion.equal(japanese[0].content.body, "最後の運動から5日以上たちました。運動したら記録しましょう。", localizer: japaneseLocalizer)
        let english = WorkoutReminderModel.requests(for: plan, settings: settings, localizer: englishLocalizer)
        LocalizationAssertion.equal(english[0].content.body, "It's been 5 days or more since your last workout. Log it when you work out.", localizer: englishLocalizer)
        let trigger = requests[0].trigger as? UNCalendarNotificationTrigger
        XCTAssertEqual(trigger?.dateComponents.hour, 21)
        XCTAssertEqual(trigger?.dateComponents.minute, 45)
        XCTAssertNil(trigger?.dateComponents.timeZone, "タイムゾーンを付けず、その時点の端末の時刻で届ける")
        // 言語で変わるのは文面だけ。識別子・時刻は同じ
        XCTAssertEqual(japanese.map(\.identifier), english.map(\.identifier))
        XCTAssertEqual(japanese.compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.dateComponents },
                       english.compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.dateComponents })
    }

    func testNotificationBodyPluralBoundaries() {
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        for days in [WorkoutReminderSettings.allowedDays.lowerBound, 2, WorkoutReminderSettings.allowedDays.upperBound] {
            var settings = enabled(days: days)
            settings.isEnabled = true
            let plan = WorkoutReminderSchedule.plan(lastWorkoutDay: "2026-12-01", settings: settings, now: date(2026, 12, 1, 9), calendar: calendar)
            let en = WorkoutReminderModel.requests(for: plan, settings: settings, localizer: english).first?.content.body
            let ja = WorkoutReminderModel.requests(for: plan, settings: settings, localizer: japanese).first?.content.body
            let expectedEnglish = days == 1
                ? "It's been 1 day or more since your last workout. Log it when you work out."
                : "It's been \(days) days or more since your last workout. Log it when you work out."
            LocalizationAssertion.equal(en, expectedEnglish, localizer: english, "\(days)")
            LocalizationAssertion.equal(ja, "最後の運動から\(days)日以上たちました。運動したら記録しましょう。", localizer: japanese, "\(days)")
        }
    }

    /// 言語の切替だけでは予約済みの通知を作り直さない。再起動後の現行の予約し直しで、その時点の言語になる
    func testLanguageSwitchDoesNotRescheduleAndRelaunchUsesNewLanguageWithoutDuplicates() async throws {
        let center = FakeCenter()
        center.status = .authorized
        let suite = "MeleteTests.WorkoutReminderLanguage.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = date(2026, 12, 2, 9)
        let calendar = self.calendar
        let englishLocalizer = Localizer(language: .english, showsMissingKeys: true)
        let english = WorkoutReminderModel(center: center, defaults: defaults, localizer: englishLocalizer,
                                           now: { now }, calendar: { calendar })
        await english.setEnabled(true)
        await english.workoutsChanged(lastWorkoutDay: "2026-12-01")
        let before = center.own
        XCTAssertEqual(before.count, WorkoutReminderSchedule.maxOneShotDays)
        assertBodies(before, havePrefix: "It's been", localizer: englishLocalizer)

        // 言語を日本語に切り替える（保存だけ。通知センターには触れない）
        let language = AppLanguageSettingsModel(activeLanguage: .english, defaults: defaults)
        language.select(.japanese)
        XCTAssertTrue(language.needsRestart)
        XCTAssertEqual(center.own.map(\.identifier), before.map(\.identifier), "切替だけでは削除・再予約しない")
        // 予約済みは予約したときの文面のまま（訳の有無に関係なく、文面が変わっていないことを確かめる）
        XCTAssertEqual(center.own.map(\.content.body), before.map(\.content.body), "予約済みは予約したときの言語のまま")
        XCTAssertEqual(english.settings, WorkoutReminderSettings(defaults: defaults), "通知の設定は変わらない")

        // 再起動: 起動時の現行の予約し直しで、新しい言語の文面になる。時刻・識別子・有効状態は同じで、重複しない
        let relaunchedLocalizer = Localizer(language: AppLanguage.stored(in: defaults), showsMissingKeys: true)
        XCTAssertEqual(relaunchedLocalizer.language, .japanese)
        let relaunched = WorkoutReminderModel(center: center, defaults: defaults, localizer: relaunchedLocalizer,
                                              now: { now }, calendar: { calendar })
        XCTAssertTrue(relaunched.settings.isEnabled)
        await relaunched.workoutsChanged(lastWorkoutDay: "2026-12-01")
        XCTAssertEqual(center.own.map(\.identifier).sorted(), before.map(\.identifier).sorted())
        XCTAssertEqual(Set(center.own.map(\.identifier)).count, center.own.count, "重複しない")
        XCTAssertEqual(center.own.compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.dateComponents }.sorted { ymd($0) < ymd($1) },
                       before.compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.dateComponents }.sorted { ymd($0) < ymd($1) })
        assertBodies(center.own, havePrefix: "最後の運動から", localizer: relaunchedLocalizer)
    }

    // 通知の文面がその言語の書き出しで始まるか。訳が欠落しているときは警告にして比べない
    private func assertBodies(_ requests: [UNNotificationRequest], havePrefix prefix: String, localizer: Localizer,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(requests.isEmpty, file: file, line: line)
        for body in requests.map(\.content.body)
        where LocalizationAssertion.isComparable(body, localizer: localizer, file: file, line: line) {
            XCTAssertTrue(body.hasPrefix(prefix), body, file: file, line: line)
        }
    }
}
