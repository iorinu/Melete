# Melete

<p align="center">
  <img src="docs/prototypes/melete-icon-g1.svg" alt="Melete app icon" width="160">
</p>

English | [日本語](README.ja.md)

Melete is a macOS app for recording strength workouts and other exercise sessions. It lets you define exercises and the numeric values tracked for each one, then review workout history by date.

When no app language has been saved (on first launch or for an existing user with no saved preference), Melete starts in English regardless of the macOS language. If a language has been saved, Melete starts in that selected language. Choose English or Japanese in Settings; the change takes effect after restarting Melete. User-entered text, including exercise and metric names, is kept as entered. A limited English display was visually checked using an isolated store. GitHub issues and other posts may be written in English or Japanese.

## Screenshots

These screenshots show the Japanese interface with sample data in an isolated store. The AI confirmation screen shows the offline demo, not a response from an AI service.

Exercise management:

![Exercise management screen with a sample exercise](docs/screenshots/exercises-ja.png)

AI workout proposal confirmation (demo):

![Confirmation screen for a demo workout proposal](docs/screenshots/ai-confirmation-demo-ja.png)

## Install

Melete runs on macOS 14 or later (Apple silicon and Intel).

1. Download `Melete-<version>.zip` from [Releases](https://github.com/iorinu/Melete/releases), open it, and move `Melete.app` to the Applications folder. You can check the download against the `.sha256` file on the same page (`shasum -a 256 Melete-<version>.zip`).
2. Melete is not signed with an Apple Developer ID or notarized, so the first time you open it macOS shows "“Melete.app” Not Opened" (Apple could not verify that it is free of malware). Open it as follows:
   1. Click "Done" (do not click "Move to Trash").
   2. Open System Settings → Privacy & Security, scroll down, and click "Open Anyway" next to the line about Melete (you may be asked for your password or Touch ID).
   3. Open `Melete.app` again and click "Open Anyway" in the confirmation. After that it opens normally.

   On macOS 15 and later, right-clicking the app in Finder and choosing "Open" no longer allows it.
3. To update, quit Melete and replace `Melete.app` with the new one. Your data is stored separately and is kept. Because the app is unsigned, macOS may ask for permission to access the keychain when Melete reads your ChatGPT credentials after an update; choose "Always Allow" to stop being asked for that version.

See [CHANGELOG.md](CHANGELOG.md) for the release history.

## Features

- Create, rename, archive, and restore exercises.
- Define numeric exercise metrics with units, integer or decimal input (up to three decimal places), and required or optional values. Metrics can be enabled or hidden from future entry forms.
- Record multiple exercises and sets on a date, with separate values per set; review, edit, and delete workouts, exercise records, or sets in the calendar-based history.
- Review progress in the "分析" (Analysis) screen: pick an exercise and a metric to see every recorded set as a point over time and the personal best (maximum). Renaming a metric or changing its unit starts a separate series, so values are never mixed or converted. Switching to "体重" (Body weight) shows the body weight trend with the latest, lowest, and highest values and the change over the period.
- Store ordinary workout and exercise data locally with SwiftData. There is no app feature for cloud sync, backup, export, or import.
- App-provided labels are localized; user-entered names and text are not translated.

V2 data handling is experimental and intended for isolated validation, not ordinary use with the app's real data.

- Workout reminders (off by default): in Settings → "通知" (Notifications), turn on a daily macOS notification that starts a set number of days (default 7) after your last workout, at a set time (default 20:00), and continues every day until you record a workout. Nothing is sent before your first workout. The notification shows only the number of days. Because macOS cannot schedule "every day starting N days from now" in one request, Melete schedules up to 60 single-day notifications before reminders start and switches to one daily repeating notification when you open the app after they start; if you do not open Melete for 60 days or more before reminders start, they stop. Delivery while the Mac is asleep, off, or in a Focus mode has not been verified.

- Body weight: on the "体重" (Body weight) screen, record one weight per day in kg (up to two decimal places), edit or delete entries, and view the trend chart. The latest weight appears on Home. Weights are stored in a separate file (`MeleteBodyWeight.store` in the data folder) from workouts, do not count as workout days, and are not sent to the AI. You can also ask the AI chat to record, change, or delete a weight (see "AI chat" below).

- Purpose: choose any of weight loss, strength, and general health. You are asked on first launch (you can skip) and can change it later in Settings (⌘,) → "利用目的" (Purpose). Changing it does not delete records or goals.
- Goals: on the "目標" (Goals) screen, create, edit, or delete goals for an exercise (one metric at or above a target, optionally with one more condition on another metric in the same set, such as weight ≥ 100 kg with reps ≥ 1), body weight (lose or gain), frequency (N days a week, no deadline), or continuation (N days a week for M months). Only records entered after a goal was created count, and goals are grouped as in progress, achieved, or expired. Weeks run Monday to Sunday, several workouts on one day count as one day, and weight-only days do not count. A continuation goal starts on the day it is created if that is a Monday, otherwise on the next Monday. A goal achieved after its deadline still counts as achieved. Home shows goals in progress. Goals are stored in a separate file (`MeleteGoals.store` in the data folder). You can also ask the AI chat to create, change, or delete a goal; your goals are sent only when the AI asks and you allow it (see "AI chat" below).

Synchronization is not implemented.

## AI chat (experimental)

The "チャットで記録" (Record by chat) screen can turn a message such as "Bench press 60 kg, 10 reps, 3 sets today" into a workout suggestion, can propose changes to recent workouts ("change set 2 of yesterday's bench press to 65 kg", "delete today's rowing"), can propose recording, changing, or deleting a body weight ("weight 65.4 kg today", "delete yesterday's weight"), and can propose creating, changing, or deleting a goal ("bench press 100 kg by the end of the year", "lower my bench press goal to 95 kg"). It is experimental and has only been checked manually in a limited setup (sign-in, model selection, follow-up questions, a suggestion for registered exercises with review and cancel, a new exercise suggestion with review, cancel, and approval, and token refresh). For edits and deletions proposed by the AI, only a value edit with workouts sent via the checkbox, its review screen, and cancel have been checked manually; the rest has only been checked with automated tests on synthetic data. For body weight proposals, the review cards for recording, changing, and deleting, and the follow-up question for a request based on the current value, have been checked manually. For goal proposals, consenting again, the review card and approval for a new goal, and the goal-list request, sending, and review card for a change have been checked manually.

### Using it

1. Open Settings (⌘,) → "AI接続" (AI connection) and choose "ChatGPTでログイン" (Sign in with ChatGPT). Your browser opens the ChatGPT sign-in page.
2. After signing in, pick a model in the same settings tab. The list comes from your ChatGPT account.
3. Open "チャットで記録". The first time, it explains what is sent and asks for your consent; nothing is sent until you choose "同意して使う" (Agree and use). If what is sent changes in a later version, the app asks for consent again.
4. Send a message. The AI may ask a follow-up question or show a suggestion on a review screen.

In the chat input, Enter sends the message and Shift+Enter inserts a line break. While a Japanese input method is converting text, Enter confirms the conversion instead of sending.

You can revoke consent under Settings → "AI接続" → "同意を取り消す" (Revoke consent). Revoking cancels and discards the current conversation, and the chat screen asks again the next time you open it.

Until you sign in and select a model, the chat screen shows an offline scripted demo instead. The demo ignores your text, makes no network requests, and uses an in-memory store separate from your workout data.

The AI connection uses [Sign in with ChatGPT](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt) and your own ChatGPT plan usage. Check OpenAI's conditions and [policies](https://openai.com/policies/) before using it.

### Voice input

The microphone button next to the chat input starts macOS dictation in the input field, the same as "Start Dictation" in the Edit menu. Turn on dictation in System Settings → Keyboard → Dictation first. Speech is handled by macOS according to those settings; the app does not use the microphone itself. Dictated text is only placed in the input field and is sent when you send the message.

You can also send messages from the menu bar panel. It sends the same data to the same destination as the chat screen, and the panel and the chat screen share one conversation. If "直近14日の記録を送る" (send the last 14 days of workouts) is on in the chat screen, the panel shows that too and its next message includes those workouts; it turns off after a successful send.

Converting speech to text follows the settings and behavior of macOS dictation. Where macOS processes speech (including whether it stays on the Mac) has not been verified. Melete itself does not receive audio, and does not save audio or send it to the AI. Dictated text is sent to the AI only when you press send.

Because the explanation of the menu bar panel and dictation was added, the version of the data sharing explanation was raised to 7. Even if you agreed before, you are asked to agree again the next time you use the real AI.

When a MacBook is used with the lid closed (clamshell mode), its built-in microphone is unavailable, so dictation needs an external microphone such as AirPods, a webcam, a display with a microphone, or a USB microphone. If "Automatic" does not pick it, choose it under "Microphone source" in the Dictation settings. Dictation with an external microphone in clamshell mode has not been tested.

### What is sent and saved

- Sent to OpenAI (`api.openai.com`) for each message: your message, the names, units, and IDs of your exercises and metrics, today's date, your time zone, and the earlier turns of the same conversation. Requests set `store: false`.
- In chat, the AI is instructed to reply in the same language as your latest message; the app's display language is not sent for chat. The recommended-menu and goal-coaching requests also send the app's display language (English or Japanese) as the requested reply language.
- Your workouts from the last 14 days including today (dates, exercise names, set values and units, and record IDs) are sent only when you turn on "直近14日の記録を送る" (send the last 14 days of workouts) below the chat input for that message, or when the AI asks for them and you choose "記録を送る" (send workouts). Otherwise no workouts are sent, and older workouts are never sent. The checkbox turns off after each message.
- The AI cannot write to your data, run commands, or access files. A suggestion is saved only after you review and approve it, and it is validated again against your current data when you approve.
- The AI can propose changes to the workouts it received: editing values, adding sets, or changing the date of one workout at a time, or deleting one set, exercise record, or workout. The review screen shows the target with before and after values, or what will be deleted (including an exercise record or workout that becomes empty). It cannot be edited there; cancel and ask again if it is wrong. If the workout changed after the review screen opened, nothing is saved or deleted.
- Body weight records are never sent to the AI (a value you type in your message is sent as part of the message). Because there is one weight per day, the AI returns only a date and a value in kg; the app looks up that day's current weight and shows a review card in the chat with before and after values, or the value to delete. It is saved or deleted only when you approve, and nothing happens if that day's weight changed after the card appeared. For requests based on the current value ("lower it by 0.2 kg") or in units other than kg, the AI asks for the value. Workouts and body weight are not handled in the same request.
- On Home, "Today's Coaching" has the AI briefly describe how your goals are going, with an outlook per goal ("on track" and "behind" are AI estimates; "not enough information" and "no outlook" are shown separately from "behind"). It is created when you press the button, or once after launch if you turn on the setting (off by default). It sends your purposes, your goals, the progress the app calculated, and the related records entered after each goal was created (daily best of the goal's metric for an exercise goal, workout days for frequency and continuation goals, and body weight records for a body weight goal). Nothing is sent if you have no goals. The app's display language is also sent as the requested reply language. User-entered names are to be returned as entered, not translated. Today's result is saved with a fingerprint of the data and reply language it was made from. If today's result is in another language or uses the older cache format without a recorded language, it is shown with a notice and isn't automatically resent; you can recreate it manually, but that recreation sends nothing if there are no goals. If goals or records change afterwards, the card says it is out of date. On failure, an earlier result is not shown as current. Creating/recreating coaching, showing an outdated result, and automatic creation after launch were manually checked before the localization changes; localized replies and cache cases have not been verified against the real AI service.
- On Home, "Create Recommendation" sends your purposes, an optional condition you type (such as "30 minutes" or "leg day"), your exercises, your workouts from the last 14 days including today, your goals (without progress), and the app's display language as the requested reply language. User-entered names and condition text are not translated. It shows today's menu per exercise, creates no records or plans, and the result disappears when you quit the app. Body weight is not sent. The app does not ask about injuries or health, and the AI is told not to guess them. The microphone button next to the condition field starts macOS dictation, the same as in the chat. Creating, recreating, and cancelling a recommendation were manually checked before the localization changes; localized replies have not been verified against the real AI service.
- You can ask for a new goal without anything extra being sent. For changes and deletions, your goal list is sent only when the AI asks for it and you choose "目標を送る" (send goals). Each goal includes its type, creation date, and ID, plus details that depend on the type: exercise goals send the exercise name and ID, the metric name, ID, and unit with the target value, the condition if set (same details), and the deadline; body weight goals send the target weight and unit, the direction (decrease or increase), and the deadline; frequency goals send days per week; consistency goals send days per week, months, the start date, and the deadline (end date). Achievement status and body weight records (including the starting weight of a body weight goal) are never sent. A review card in the chat shows the new goal, the goal before and after, or the goal to delete; it is saved or deleted only when you approve, and nothing happens if the goal changed after the card appeared. A change cannot switch the goal type, and the records used for judging (those entered after the goal was created) stay the same.
- If you mention an exercise that is not registered yet, the AI may suggest creating one new exercise (name, metrics, and units) together with the workout. The review screen shows the new exercise's definition; approving creates the exercise and the workout in a single save, and cancelling creates neither. A suggestion with the same name as an existing or archived exercise is rejected.
- Failures are shown with a short message about what to do next (for example, sign in again or check usage limits) and a value-free failure kind. Nothing is saved on failure.

### Credentials

- Tokens are stored in your macOS login keychain under `<bundle ID>.chatgpt-oauth` and are not synced to iCloud. Builds with a different bundle ID (such as UI test builds) use separate items.
- Because the app is not signed with a developer team, macOS may ask for your login keychain password after you rebuild the app. Choose "Always Allow" to stop the prompt for that build.
- The access token is refreshed only when the app sends a request. Nothing runs in the background.
- Signing out first revokes the refresh token with OpenAI, then deletes the credentials from this Mac. If revocation fails, the local credentials are still deleted; disconnect the app in your ChatGPT settings in that case.
- AI connection is disabled when the app runs with an isolated UI test store.

Since the localization changes, only part of the English display has been visually checked, using an isolated store; this does not cover every screen or feature. The Japanese display in the running app after the localization changes, VoiceOver, and localized AI replies from the real service remain unverified.

## Requirements and build

- macOS 14.0 or later (the deployment target in `project.yml`).
- Xcode with the macOS SDK.
- XcodeGen to regenerate the Xcode project when needed.

The tracked `Melete.xcodeproj` can be used to build the app with Xcode. Its project definition is `project.yml`; when that definition changes, regenerate the project with XcodeGen rather than editing the generated project by hand:

```sh
xcodegen generate
```

Build the app using the `Melete` scheme:

```sh
xcodebuild -project Melete.xcodeproj -scheme Melete build
```

The project uses Swift Package Manager dependencies declared in `project.yml`: JOSESwift 3.0.0 and SwiftNIO 2.105.0. Xcode resolves these packages as part of project setup/build.

Building verifies compilation; it does not run the app or validate its behavior against existing real-user data. Running the normal `Melete` app uses its ordinary local SwiftData store. For safe test procedures and isolated-store requirements, consult [AGENTS.md](AGENTS.md); do not use unrestricted tests against real data.

## Data and limitations

All data stays on this Mac in `~/Library/Application Support/jp.iorinu.Melete/`: workouts and exercises in `Melete.store`, body weight in `MeleteBodyWeight.store`, and goals in `MeleteGoals.store`. Settings such as purposes, notifications, and AI connection are stored in the app's preferences (UserDefaults), and ChatGPT credentials in the login keychain.

- Development builds before 0.1.0 stored data directly in `~/Library/Application Support/` (workouts in `default.store`). When 0.1.0 first starts and the new folder has no data, it copies Melete's data from the old location after checking it. The old files are kept; you can delete them yourself once the new version works. If the copy fails, the app shows an error without opening any data.
- There is no backup or export feature. To keep a copy, quit Melete and copy the whole data folder.
- To uninstall, delete `Melete.app`. To remove your data as well, sign out in Settings → "AI接続" (AI connection) first, then delete the data folder.

Workout and exercise data is stored locally using SwiftData. The normal app configuration is V1. The experimental V2 route is for isolated validation and should not be treated as a supported migration or ordinary real-data execution path. The app has no backup or recovery feature, so a successful build does not establish that existing data is safe to open, modify, or migrate.

See [AGENTS.md](AGENTS.md) for repository-specific build and isolated-testing guidance.

## License

Melete is released under the [MIT License](LICENSE). Licenses of the libraries it uses are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), which is also included in the app.
