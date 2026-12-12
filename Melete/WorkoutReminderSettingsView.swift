import SwiftUI

// 設定画面（⌘,）の「通知」タブ。運動の通知（FR-13）のオンオフ・日数・時刻と、許可の状態・次の通知の予定を表示する
struct WorkoutReminderSettingsView: View {
    @ObservedObject var model: WorkoutReminderModel

    var body: some View {
        Form {
            Section(L10n.string("reminder.settings.section")) {
                Toggle(L10n.string("reminder.settings.toggle"), isOn: Binding(
                    get: { model.settings.isEnabled },
                    set: { enabled in Task { await model.setEnabled(enabled) } }
                ))
                .disabled(!model.isAvailable)
                .accessibilityIdentifier("workoutReminderToggle")
                Stepper(value: Binding(
                    get: { model.settings.daysAfterLastWorkout },
                    set: { days in Task { await model.setDays(days) } }
                ), in: WorkoutReminderSettings.allowedDays) {
                    LabeledContent(L10n.string("reminder.settings.startDay"),
                                   value: L10n.format("reminder.settings.startDay.value", model.settings.daysAfterLastWorkout))
                }
                .disabled(!model.isAvailable)
                .accessibilityIdentifier("workoutReminderDays")
                DatePicker(L10n.string("reminder.settings.time"), selection: Binding(
                    get: { timeDate },
                    set: { date in
                        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                        Task { await model.setTime(hour: components.hour ?? 20, minute: components.minute ?? 0) }
                    }
                ), displayedComponents: .hourAndMinute)
                .disabled(!model.isAvailable)
                .accessibilityIdentifier("workoutReminderTime")
                LabeledContent(L10n.string("reminder.settings.permission")) {
                    Text(permissionText).accessibilityIdentifier("workoutReminderPermission")
                }
                LabeledContent(L10n.string("reminder.settings.next")) {
                    Text(nextText)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("workoutReminderNext")
                }
                if let message = model.message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let reason = model.disabledReason {
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                }
            }
            Section(L10n.string("reminder.settings.about")) {
                Text(L10n.string("reminder.settings.about.schedule"))
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.format("reminder.settings.about.expiry", WorkoutReminderSchedule.maxOneShotDays))
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.string("reminder.settings.about.privacy"))
                    .fixedSize(horizontal: false, vertical: true)
                // 言語を切り替えても、予約済みの通知は予約したときの言語のまま（設計の決定）
                Text(L10n.string("reminder.settings.about.language"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .task { await model.refreshPermission() }
    }

    // DatePickerは日時を扱うので、今日の日付に設定の時刻を合わせた日時を渡す
    private var timeDate: Date {
        Calendar.current.date(bySettingHour: model.settings.hour, minute: model.settings.minute, second: 0, of: Date()) ?? Date()
    }

    private var permissionText: String {
        switch model.permission {
        case .allowed: L10n.string("reminder.permission.allowed")
        case .denied: L10n.string("reminder.permission.denied")
        case .notDetermined: L10n.string("reminder.permission.notDetermined")
        case .unknown: model.isAvailable ? L10n.string("common.checking") : L10n.string("common.unavailable")
        }
    }

    private var nextText: String {
        guard model.isAvailable else { return "—" }
        guard model.settings.isEnabled else { return L10n.string("common.off") }
        guard model.permission == .allowed else { return L10n.string("reminder.next.notAllowed") }
        guard model.lastWorkoutDay != nil else { return L10n.string("reminder.next.noWorkout") }
        guard let next = model.plan.nextFireDate else { return L10n.string("reminder.next.notScheduled") }
        // 日時は表示言語＋macOSの地域設定で書式化する（予約の時刻の計算は変えない）
        let text = next.formatted(Date.FormatStyle(date: .long, time: .shortened).locale(L10n.dateLocale))
        return L10n.format(model.plan.repeatsDaily ? "reminder.next.repeating" : "reminder.next.startingFrom", text)
    }
}
