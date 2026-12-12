import XCTest
import SwiftData
@testable import Melete

// AI会話から記録する第1段階（構造化候補・検証・確認用draft・承認後保存）の合成in-memoryテスト。
// 実データ・通常ストア・ネットワークは一切使わない。
@MainActor
final class AIWorkoutProposalTests: XCTestCase {
    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let exercise: Exercise
        let weight: MetricDefinition
        let reps: MetricDefinition
        let memo: MetricDefinition
    }

    // テストの日付解釈を固定するためのカレンダー（実行環境のタイムゾーンに依存させない）
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        return calendar
    }

    private let pastDay = "2026-01-15"

    private func makeFixture() throws -> Fixture {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("AIWorkoutProposalMemory-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let weight = MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0)
        let reps = MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1)
        let memo = MetricDefinition(name: "補助", unit: "段階", allowsDecimal: false, isRequired: false, sortOrder: 2)
        let exercise = Exercise(name: "合成種目A", metrics: [weight, reps, memo])
        context.insert(exercise)
        try context.save()
        return Fixture(container: container, context: context, exercise: exercise, weight: weight, reps: reps, memo: memo)
    }

    private func value(_ metric: MetricDefinition, _ text: String, unit: String? = nil) -> [String: Any] {
        ["metricID": metric.id.uuidString, "value": text, "unit": unit ?? metric.unit]
    }

    private func standardSets(_ fixture: Fixture, count: Int = 3) -> [[String: Any]] {
        Array(repeating: ["values": [value(fixture.weight, "60"), value(fixture.reps, "10")]], count: count)
    }

    private func proposalData(kind: String = "createWorkout", day: String? = nil, entries: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["kind": kind, "day": day ?? pastDay, "entries": entries])
    }

    private func standardProposal(_ fixture: Fixture) throws -> AIWorkoutProposal {
        try AIWorkoutProposal.decode(from: proposalData(entries: [["exerciseID": fixture.exercise.id.uuidString, "sets": standardSets(fixture)]]))
    }

    // coordinatorと、そこで始めた1つのリクエストの組。
    // AIWorkoutProposalValidation.makeReview と review.approve は fileprivate で、テストからは呼べない（呼ぶとコンパイルエラー）。
    // そのためテストのreview作成・承認は、UIと同じくすべてこの組を通して coordinator の公開APIで行う
    @MainActor private struct CoordinatedRequest {
        let coordinator: AIWorkoutProposalCoordinator
        let request: AIWorkoutProposalCoordinator.Request

        var id: UUID { request.id }
        var catalog: AIWorkoutCatalog { request.catalog }

        init(in context: ModelContext) throws {
            let coordinator = AIWorkoutProposalCoordinator()
            self.request = try coordinator.beginRequest(in: context)
            self.coordinator = coordinator
        }

        func review(_ proposal: AIWorkoutProposal, in context: ModelContext, calendar: Calendar, now: Date = .now) throws -> AIWorkoutProposalReview {
            try coordinator.review(for: request.id, proposal: proposal, in: context, calendar: calendar, now: now)
        }

        @discardableResult
        func approve(in context: ModelContext, persist: (ModelContext) throws -> Void = { try $0.save() }) throws -> Workout {
            try coordinator.approve(request.id, in: context, persist: persist)
        }

        var status: AIWorkoutProposalCoordinator.Status? { coordinator.status(of: request.id) }
    }

    // coordinatorを通してreviewを作る。request を渡さなければ、その場で新しいリクエストを始める（カタログもその時点で作られる）
    private func makeReview(_ fixture: Fixture, proposal: AIWorkoutProposal? = nil, request: CoordinatedRequest? = nil) throws -> (request: CoordinatedRequest, review: AIWorkoutProposalReview) {
        let request = try request ?? CoordinatedRequest(in: fixture.context)
        let review = try request.review(proposal ?? standardProposal(fixture), in: fixture.context, calendar: calendar)
        return (request, review)
    }

    private func workoutCount(_ fixture: Fixture) throws -> Int {
        try ModelContext(fixture.container).fetchCount(FetchDescriptor<Workout>())
    }

    // coordinatorを通した検証が expected で失敗し、reviewが作られず（応答待ちのまま）、storeも変わらないことを確かめる
    private func assertRejected(
        _ fixture: Fixture,
        _ expected: AIWorkoutProposalError,
        request: CoordinatedRequest? = nil,
        now: Date = .now,
        file: StaticString = #filePath,
        line: UInt = #line,
        data: () throws -> Data
    ) throws {
        let request = try request ?? CoordinatedRequest(in: fixture.context)
        XCTAssertThrowsError(try request.review(AIWorkoutProposal.decode(from: data()), in: fixture.context, calendar: calendar, now: now), file: file, line: line) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, expected, "\(error)", file: file, line: line)
        }
        XCTAssertEqual(request.status, .awaitingResponse, file: file, line: line)
        XCTAssertFalse(fixture.context.hasChanges, file: file, line: line)
        XCTAssertEqual(try workoutCount(fixture), 0, file: file, line: line)
    }

    // MARK: - 送信用カタログ

    func testCatalogContainsActiveMetricDefinitionsAndOnlyRecentRecords() throws {
        let fixture = try makeFixture()
        let inactive = MetricDefinition(name: "無効項目", unit: "m", allowsDecimal: true, isRequired: false, sortOrder: 3)
        inactive.isActive = false
        fixture.exercise.metrics.append(inactive)
        let archived = Exercise(name: "合成アーカイブ種目", metrics: [MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 0)])
        archived.isArchived = true
        fixture.context.insert(archived)
        try fixture.context.save()
        // 直近（今日を含む14日）より前の記録は含まれず、直近の記録は含まれることを確かめる
        var entry = WorkoutEntryDraft(exercise: fixture.exercise)
        entry.sets[0].values = [fixture.weight.id: "123.5", fixture.reps.id: "7"]
        _ = try WorkoutCreationV1.save(day: Calendar.current.date(byAdding: .day, value: -20, to: .now)!, entries: [entry], in: fixture.context)
        var recentEntry = WorkoutEntryDraft(exercise: fixture.exercise)
        recentEntry.sets[0].values = [fixture.weight.id: "45.5", fixture.reps.id: "9"]
        let recent = try WorkoutCreationV1.save(day: .now, entries: [recentEntry], in: fixture.context)

        // 既定では記録を一切付けない
        let withoutRecords = try AIWorkoutCatalog.make(in: fixture.context)
        XCTAssertFalse(withoutRecords.recentWorkoutsIncluded)
        XCTAssertTrue(withoutRecords.recentWorkouts.isEmpty)
        let withoutText = try XCTUnwrap(String(data: withoutRecords.requestPayloadJSON(), encoding: .utf8))
        XCTAssertFalse(withoutText.contains("45.5"), "既定では直近の記録も送らない")

        let catalog = try AIWorkoutCatalog.make(in: fixture.context, includeRecentWorkouts: true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: catalog.requestPayloadJSON()) as? [String: Any])

        XCTAssertEqual(Set(json.keys), ["exercises", "recentWorkoutsIncluded", "recentWorkouts", "recentWorkoutsTruncated"])
        XCTAssertEqual(json["recentWorkoutsIncluded"] as? Bool, true)
        let recentWorkouts = try XCTUnwrap(json["recentWorkouts"] as? [[String: Any]])
        XCTAssertEqual(recentWorkouts.map { $0["id"] as? String }, [recent.id.uuidString], "直近の記録だけを送る")
        XCTAssertEqual(Set(try XCTUnwrap(recentWorkouts.first).keys), ["id", "day", "records"], "比較用のスナップショットは送らない")
        let exercises = try XCTUnwrap(json["exercises"] as? [[String: Any]])
        XCTAssertEqual(exercises.count, 1)
        let exercise = try XCTUnwrap(exercises.first)
        XCTAssertEqual(Set(exercise.keys), ["id", "name", "metrics"])
        XCTAssertEqual(exercise["name"] as? String, "合成種目A")
        XCTAssertEqual(exercise["id"] as? String, fixture.exercise.id.uuidString)
        let metrics = try XCTUnwrap(exercise["metrics"] as? [[String: Any]])
        XCTAssertEqual(metrics.map { $0["name"] as? String }, ["重量", "回数", "補助"])
        for metric in metrics {
            XCTAssertEqual(Set(metric.keys), ["id", "name", "unit", "allowsDecimal", "isRequired"])
        }
        let text = try XCTUnwrap(String(data: catalog.requestPayloadJSON(), encoding: .utf8))
        XCTAssertFalse(text.contains("123.5"), "直近より前の記録の値は送らない")
        XCTAssertTrue(text.contains("45.5"))
        XCTAssertFalse(text.contains("無効項目"))
        XCTAssertFalse(text.contains("合成アーカイブ種目"))
    }

    func testCatalogRefusesContextWithUnsavedChanges() throws {
        let fixture = try makeFixture()
        fixture.exercise.name = "未保存の名前"
        XCTAssertThrowsError(try AIWorkoutCatalog.make(in: fixture.context)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .unsavedContext)
        }
    }

    func testCatalogExcludesExerciseWithoutActiveMetrics() throws {
        let fixture = try makeFixture()
        for metric in fixture.exercise.metrics { metric.isActive = false }
        try fixture.context.save()
        XCTAssertTrue(try AIWorkoutCatalog.make(in: fixture.context).exercises.isEmpty)
    }

    // 別contextで保存された変更の後でも、古い名前・単位やアーカイブ済み種目をカタログに入れない。
    // 呼び出し元contextが変更を反映していればすべての種目を新しい定義で送り、反映していなければカタログ全体を明示エラーにする。
    // どちらの場合も、変更していない種目だけが黙って残る・黙って消えるような一部だけのカタログは返さない
    func testCatalogNeverSendsDefinitionOutdatedByAnotherContext() throws {
        let mutations: [(label: String, mutate: (Exercise, ModelContext) throws -> Void)] = [
            ("アーカイブ", { exercise, context in exercise.isArchived = true; try context.save() }),
            ("名前変更", { exercise, context in exercise.name = "合成種目A改"; try context.save() }),
            ("単位変更", { exercise, context in exercise.metrics.first(where: { $0.name == "回数" })?.unit = "レップ"; try context.save() }),
        ]
        for (label, mutate) in mutations {
            let fixture = try makeFixture()
            let unrelated = try XCTUnwrap(addExercises(fixture, count: 1).first)
            let (persisted, other) = try fetchInOtherContext(fixture)
            try mutate(persisted, other)

            let catalog: AIWorkoutCatalog
            do {
                catalog = try AIWorkoutCatalog.make(in: fixture.context)
            } catch let error as AIWorkoutProposalError where error == .catalogDefinitionInconsistent {
                // 呼び出し元contextが古いまま: 全体が失敗し、一部だけのカタログは返らない
                XCTAssertFalse(fixture.context.hasChanges, label)
                continue
            }
            // カタログが作れた場合: 無関係な種目は失われず、変更した種目はアーカイブ時だけ外れ、それ以外は最新の定義で入る
            XCTAssertEqual(catalog.exercise(id: unrelated.id)?.name, unrelated.name, label)
            let sent = catalog.exercise(id: persisted.id)
            if persisted.isArchived {
                XCTAssertNil(sent, label)
                XCTAssertEqual(catalog.exercises.map(\.id), [unrelated.id], label)
            } else {
                XCTAssertEqual(Set(catalog.exercises.map(\.id)), [persisted.id, unrelated.id], label)
                XCTAssertEqual(sent?.name, persisted.name, label)
                XCTAssertEqual(sent?.metricSnapshots, WorkoutEntryDraft(exercise: persisted).metricSnapshots, label)
            }
        }
    }

    // 別contextから保存済みの種目を取り出す（contextも返すのは、保存までcontextを生かしておくため）
    private func fetchInOtherContext(_ fixture: Fixture) throws -> (exercise: Exercise, context: ModelContext) {
        let other = ModelContext(fixture.container)
        let exerciseID = fixture.exercise.id
        let exercise = try XCTUnwrap(other.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == exerciseID })).first)
        return (exercise, other)
    }

    // カタログ作成と同じく、指定したcontextでfixtureの種目をfetchする（呼び出し元contextではcached定義が返る）
    private func fetchFixtureExercise(_ fixture: Fixture, in context: ModelContext) throws -> Exercise {
        let exerciseID = fixture.exercise.id
        return try XCTUnwrap(context.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == exerciseID })).first)
    }

    // localのcached定義が古い種目があるとき、カタログ作成全体が明示エラーになり、一部の種目だけのカタログも返らないことを確かめる。
    // 未保存の変更・上限超過とは原因が違うので、それらのエラーでは代用させず、定義の食い違い専用のケースで表す
    // （利用者に誤った対処を示さないため）。種目名は記録内容に近い情報なので、メッセージに含まれないことも確かめる
    private func assertCatalogFailsWholeForOutdatedLocalDefinition(
        _ fixture: Fixture,
        forbiddenTexts: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var catalog: AIWorkoutCatalog?
        XCTAssertThrowsError(catalog = try AIWorkoutCatalog.make(in: fixture.context), "古い定義の種目を黙って外さず、カタログ作成全体を失敗させること", file: file, line: line) { error in
            guard let proposalError = error as? AIWorkoutProposalError else {
                return XCTFail("AIWorkoutProposalErrorで失敗すること: \(error)", file: file, line: line)
            }
            XCTAssertNotEqual(proposalError, .unsavedContext, file: file, line: line)
            if case .catalogExerciseOverLimit = proposalError {
                XCTFail("上限超過のエラーで代用しないこと: \(proposalError)", file: file, line: line)
            }
            XCTAssertEqual(proposalError, .catalogDefinitionInconsistent, file: file, line: line)
            let message = proposalError.errorDescription ?? ""
            XCTAssertFalse(message.isEmpty, file: file, line: line)
            for text in forbiddenTexts {
                XCTAssertFalse(message.contains(text), message, file: file, line: line)
            }
        }
        XCTAssertNil(catalog, file: file, line: line)
        XCTAssertFalse(fixture.context.hasChanges, file: file, line: line)
    }

    // 正常な種目と、別contextで名前を変えて保存した種目が共存するとき。
    // 呼び出し元contextのcached名がSwiftDataにより新しい名前へ更新されるかは環境に依存するので、両方の場合を条件で確かめる:
    // 更新されていれば両種目が最新の定義で入り、古いままならカタログ全体を明示エラーにする（一部だけのカタログは返さない）
    func testCatalogFailsWholeWhenLocalNameIsOutdatedByAnotherContext() throws {
        let fixture = try makeFixture()
        let normal = try XCTUnwrap(addExercises(fixture, count: 1).first)
        // 前提: 変更前は両方の種目が送れる（正常な種目そのものはエラーの原因にならない）
        XCTAssertEqual(try Set(AIWorkoutCatalog.make(in: fixture.context).exercises.map(\.id)), [fixture.exercise.id, normal.id])

        let (persisted, other) = try fetchInOtherContext(fixture)
        persisted.name = "合成種目A改"
        try other.save()

        // 前提: 保存済みの定義は新しい名前になっている
        XCTAssertEqual(try fetchFixtureExercise(fixture, in: ModelContext(fixture.container)).name, "合成種目A改")

        switch try fetchFixtureExercise(fixture, in: fixture.context).name {
        case "合成種目A改":
            // 呼び出し元contextも最新: 両方の種目が最新の定義で入る
            let catalog = try AIWorkoutCatalog.make(in: fixture.context)
            XCTAssertEqual(Set(catalog.exercises.map(\.id)), [fixture.exercise.id, normal.id])
            XCTAssertEqual(catalog.exercise(id: fixture.exercise.id)?.name, "合成種目A改")
            XCTAssertEqual(catalog.exercise(id: fixture.exercise.id)?.metricSnapshots, WorkoutEntryDraft(exercise: persisted).metricSnapshots)
            XCTAssertEqual(catalog.exercise(id: normal.id)?.name, normal.name)
        case "合成種目A":
            // 呼び出し元contextが古いまま: 全体が明示エラーになる
            assertCatalogFailsWholeForOutdatedLocalDefinition(fixture, forbiddenTexts: ["合成種目A", "合成種目A改", normal.name])
        case let name:
            XCTFail("前提: 呼び出し元contextの名前は変更前か変更後のどちらかであること: \(name)")
        }
    }

    // 正常な種目と、別contextで単位を変えて保存した（localのcached単位が古い）種目が共存するときは、カタログ全体を明示エラーにする
    func testCatalogFailsWholeWhenLocalUnitIsOutdatedByAnotherContext() throws {
        let fixture = try makeFixture()
        let normal = try XCTUnwrap(addExercises(fixture, count: 1).first)
        // 前提: 変更前は両方の種目が送れる（正常な種目そのものはエラーの原因にならない）
        XCTAssertEqual(try Set(AIWorkoutCatalog.make(in: fixture.context).exercises.map(\.id)), [fixture.exercise.id, normal.id])

        let (persisted, other) = try fetchInOtherContext(fixture)
        let persistedReps = try XCTUnwrap(persisted.metrics.first { $0.id == fixture.reps.id })
        persistedReps.unit = "レップ"
        try other.save()

        // 前提: 保存済みの定義は新しい単位で、呼び出し元contextのcached定義は古い単位のまま。
        // 前提が崩れたら古い定義の経路を確かめられないので、黙って通さず失敗させる
        let stored = try fetchFixtureExercise(fixture, in: ModelContext(fixture.container))
        XCTAssertEqual(stored.metrics.first { $0.id == fixture.reps.id }?.unit, "レップ")
        let local = try fetchFixtureExercise(fixture, in: fixture.context)
        guard local.metrics.first(where: { $0.id == fixture.reps.id })?.unit == "回" else {
            return XCTFail("前提: 呼び出し元contextのcached単位が古いままであること")
        }

        assertCatalogFailsWholeForOutdatedLocalDefinition(fixture, forbiddenTexts: ["合成種目A", normal.name])
    }

    // MARK: - 厳格なデコード

    func testDecodeRejectsUnknownFieldsAtEveryLevel() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        var extraValue = value(fixture.weight, "60")
        extraValue["note"] = "x"
        let cases: [[String: Any]] = [
            ["kind": "createWorkout", "day": pastDay, "entries": [["exerciseID": id, "sets": standardSets(fixture)]], "delete": true],
            ["kind": "createWorkout", "day": pastDay, "entries": [["exerciseID": id, "sets": standardSets(fixture), "exerciseName": "合成種目A"]]],
            ["kind": "createWorkout", "day": pastDay, "entries": [["exerciseID": id, "sets": [["values": [value(fixture.reps, "10")], "rest": 60]]]]],
            ["kind": "createWorkout", "day": pastDay, "entries": [["exerciseID": id, "sets": [["values": [extraValue, value(fixture.reps, "10")]]]]]],
        ]
        for object in cases {
            XCTAssertThrowsError(try AIWorkoutProposal.decode(from: JSONSerialization.data(withJSONObject: object))) { error in
                XCTAssertEqual(error as? AIWorkoutProposalError, .malformed)
            }
        }
    }

    func testDecodeRejectsWrongTypesMissingFieldsAndInvalidIDs() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        let numericValue: [String: Any] = ["metricID": fixture.weight.id.uuidString, "value": 60, "unit": "kg"]
        let cases: [Any] = [
            ["kind": "createWorkout", "day": pastDay, "entries": [["exerciseID": id, "sets": [["values": [numericValue]]]]]],
            ["kind": "createWorkout", "entries": [["exerciseID": id, "sets": standardSets(fixture)]]],
            ["kind": "createWorkout", "day": pastDay, "entries": [["exerciseID": "not-a-uuid", "sets": standardSets(fixture)]]],
            ["kind": "createWorkout", "day": pastDay, "entries": [["exerciseID": id, "sets": [["values": [["metricID": fixture.weight.id.uuidString, "value": "60"]]]]]]],
            [["kind": "createWorkout"]],
        ]
        for object in cases {
            XCTAssertThrowsError(try AIWorkoutProposal.decode(from: JSONSerialization.data(withJSONObject: object))) { error in
                XCTAssertEqual(error as? AIWorkoutProposalError, .malformed)
            }
        }
        XCTAssertThrowsError(try AIWorkoutProposal.decode(from: Data("今日ベンチプレス".utf8))) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .malformed)
        }
    }

    // MARK: - 実装上の安全上限

    // 上限検証用に、2つの必須項目（小数可の重量・整数の回数）を持つ合成種目を追加する
    private func addExercises(_ fixture: Fixture, count: Int) throws -> [Exercise] {
        let exercises = (0..<count).map { index in
            Exercise(name: "合成上限種目\(index)", metrics: [
                MetricDefinition(name: "重量", unit: "kg", allowsDecimal: true, isRequired: true, sortOrder: 0),
                MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 1),
            ])
        }
        for exercise in exercises { fixture.context.insert(exercise) }
        try fixture.context.save()
        return exercises
    }

    private func sortedMetrics(_ exercise: Exercise) -> [MetricDefinition] {
        exercise.metrics.sorted { $0.sortOrder < $1.sortOrder }
    }

    private func randomValue(_ text: String = "1", unit: String = "kg") -> [String: Any] {
        ["metricID": UUID().uuidString, "value": text, "unit": unit]
    }

    func testProposalAtEveryCountLimitBecomesReview() throws {
        let fixture = try makeFixture()
        let others = try addExercises(fixture, count: AIWorkoutProposalLimits.maxEntries - 1)
        // 20種目×50セット×2項目 = 値の総数の上限ちょうど
        var entries: [[String: Any]] = [["exerciseID": fixture.exercise.id.uuidString, "sets": standardSets(fixture, count: AIWorkoutProposalLimits.maxSetsPerEntry)]]
        for exercise in others {
            let metrics = sortedMetrics(exercise)
            let set: [String: Any] = ["values": [value(metrics[0], "60"), value(metrics[1], "10")]]
            entries.append(["exerciseID": exercise.id.uuidString, "sets": Array(repeating: set, count: AIWorkoutProposalLimits.maxSetsPerEntry)])
        }
        XCTAssertEqual(entries.count * AIWorkoutProposalLimits.maxSetsPerEntry * 2, AIWorkoutProposalLimits.maxTotalValues)

        let review = try makeReview(fixture, proposal: AIWorkoutProposal.decode(from: proposalData(entries: entries))).review

        XCTAssertEqual(review.entries.count, AIWorkoutProposalLimits.maxEntries)
        XCTAssertTrue(review.entries.allSatisfy { $0.sets.count == AIWorkoutProposalLimits.maxSetsPerEntry })
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    func testRejectsCountsOverLimitsAsRecoverableError() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        let oneSet = standardSets(fixture, count: 1)

        try assertRejected(fixture, .limitExceeded(.entries)) {
            try proposalData(entries: (0...AIWorkoutProposalLimits.maxEntries).map { _ in ["exerciseID": UUID().uuidString, "sets": oneSet] })
        }
        try assertRejected(fixture, .limitExceeded(.setsPerEntry)) {
            try proposalData(entries: [["exerciseID": id, "sets": standardSets(fixture, count: AIWorkoutProposalLimits.maxSetsPerEntry + 1)]])
        }
        try assertRejected(fixture, .limitExceeded(.valuesPerSet)) {
            try proposalData(entries: [["exerciseID": id, "sets": [["values": (0...AIWorkoutProposalLimits.maxValuesPerSet).map { _ in randomValue() }]]]])
        }
        // 各配列は上限内でも、値の総数が上限を1つ超える候補
        var entries: [[String: Any]] = (0..<AIWorkoutProposalLimits.maxEntries).map { _ in
            ["exerciseID": UUID().uuidString, "sets": Array(repeating: ["values": [randomValue(), randomValue()]], count: AIWorkoutProposalLimits.maxSetsPerEntry)]
        }
        var sets = try XCTUnwrap(entries[0]["sets"] as? [[String: Any]])
        sets[0] = ["values": [randomValue(), randomValue(), randomValue()]]
        entries[0]["sets"] = sets
        try assertRejected(fixture, .limitExceeded(.totalValues)) { try proposalData(entries: entries) }

        // 上限超過は失敗のまま止まらず、上限内の候補で依頼し直せば確認用draftを作れる
        XCTAssertEqual(try makeReview(fixture).review.state, .pending)
    }

    func testValueAndUnitLengthLimits() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        let atLimit = String(repeating: "0", count: AIWorkoutProposalLimits.maxValueBytes - 2) + "60"
        let review = try makeReview(fixture, proposal: AIWorkoutProposal.decode(from: proposalData(entries: [["exerciseID": id, "sets": [["values": [value(fixture.weight, atLimit), value(fixture.reps, "10")]]]]]))).review
        XCTAssertEqual(review.entries.first?.sets.first?.values[fixture.weight.id], atLimit)

        try assertRejected(fixture, .limitExceeded(.valueLength)) {
            try proposalData(entries: [["exerciseID": id, "sets": [["values": [value(fixture.weight, "0" + atLimit), value(fixture.reps, "10")]]]]])
        }
        // マルチバイト文字はUTF-8のバイト数で数える（"あ"は3バイト）
        let longUnit = String(repeating: "あ", count: 21) + "xx"
        XCTAssertEqual(longUnit.utf8.count, AIWorkoutProposalLimits.maxUnitBytes + 1)
        try assertRejected(fixture, .limitExceeded(.unitLength)) {
            try proposalData(entries: [["exerciseID": id, "sets": [["values": [value(fixture.weight, "60", unit: longUnit), value(fixture.reps, "10")]]]]])
        }
    }

    // 上限ちょうど（UTF-8で64バイト）の単位。"あ"は3バイト
    private let unitAtLimit = String(repeating: "あ", count: 21) + "x"

    private func makeMetrics(_ count: Int) -> [MetricDefinition] {
        (0..<count).map { MetricDefinition(name: "項目\($0)", unit: "回", allowsDecimal: false, isRequired: false, sortOrder: $0) }
    }

    // 上限ちょうどの種目はカタログに入り、送った種目の正しい候補が上限で拒否されない
    func testCatalogSendsExercisesAtLimitsAndTheyAreRecordable() throws {
        let fixture = try makeFixture()
        XCTAssertEqual(unitAtLimit.utf8.count, AIWorkoutProposalLimits.maxUnitBytes)
        let manyAtLimit = Exercise(name: "合成項目上限", metrics: makeMetrics(AIWorkoutProposalLimits.maxValuesPerSet))
        let longUnit = Exercise(name: "合成単位上限", metrics: [MetricDefinition(name: "量", unit: unitAtLimit, allowsDecimal: false, isRequired: true, sortOrder: 0)])
        for exercise in [manyAtLimit, longUnit] { fixture.context.insert(exercise) }
        try fixture.context.save()

        // リクエストを始めると、その時点のカタログがIDに固定される
        let request = try CoordinatedRequest(in: fixture.context)
        XCTAssertEqual(Set(request.catalog.exercises.map(\.id)), [fixture.exercise.id, manyAtLimit.id, longUnit.id])

        // 上限ちょうどの種目は候補として記録できる
        let allValues = sortedMetrics(manyAtLimit).map { value($0, "1") }
        let unitMetric = try XCTUnwrap(longUnit.metrics.first)
        let proposal = try AIWorkoutProposal.decode(from: proposalData(entries: [
            ["exerciseID": manyAtLimit.id.uuidString, "sets": [["values": allValues]]],
            ["exerciseID": longUnit.id.uuidString, "sets": [["values": [value(unitMetric, "3")]]]],
        ]))
        let review = try makeReview(fixture, proposal: proposal, request: request).review
        XCTAssertEqual(review.entries.count, 2)
    }

    // カタログ作成が上限超過の明示エラーになり、一部の種目だけのカタログも返らないことを確かめる
    private func assertCatalogOverLimit(
        _ fixture: Fixture,
        exerciseIDs: [UUID],
        items: Set<AIWorkoutProposalLimits.Item>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var catalog: AIWorkoutCatalog?
        XCTAssertThrowsError(catalog = try AIWorkoutCatalog.make(in: fixture.context), file: file, line: line) { error in
            // IDは実装と同じくuuidString順に並ぶ
            let expected = AIWorkoutProposalError.catalogExerciseOverLimit(exerciseIDs: exerciseIDs.sorted { $0.uuidString < $1.uuidString }, items: items)
            XCTAssertEqual(error as? AIWorkoutProposalError, expected, "\(error)", file: file, line: line)
            // メッセージには件数と超えた上限の値だけが入り、超えていない上限の説明は入らない。
            // 単体テストの起動では表示言語が英語になるため、日英それぞれ言語を明示して確かめる
            let proposalError = error as? AIWorkoutProposalError
            // 訳が欠落している言語は、文言の中身を確かめない（警告）
            let japaneseLocalizer = Localizer(language: .japanese, showsMissingKeys: true)
            let japanese = proposalError?.errorDescription(localizer: japaneseLocalizer) ?? ""
            if LocalizationAssertion.isComparable(japanese, localizer: japaneseLocalizer, file: file, line: line) {
                XCTAssertTrue(japanese.contains("\(exerciseIDs.count)件"), japanese, file: file, line: line)
                XCTAssertEqual(japanese.contains("\(AIWorkoutProposalLimits.maxValuesPerSet)個を超える"), items.contains(.valuesPerSet), japanese, file: file, line: line)
                XCTAssertEqual(japanese.contains("\(AIWorkoutProposalLimits.maxUnitBytes)バイトを超える"), items.contains(.unitLength), japanese, file: file, line: line)
            }
            let englishLocalizer = Localizer(language: .english, showsMissingKeys: true)
            let english = proposalError?.errorDescription(localizer: englishLocalizer) ?? ""
            if LocalizationAssertion.isComparable(english, localizer: englishLocalizer, file: file, line: line) {
                XCTAssertTrue(english.hasPrefix("\(exerciseIDs.count) registered exercise"), english, file: file, line: line)
                XCTAssertEqual(english.contains("more than \(AIWorkoutProposalLimits.maxValuesPerSet) active metrics"), items.contains(.valuesPerSet), english, file: file, line: line)
                XCTAssertEqual(english.contains("longer than \(AIWorkoutProposalLimits.maxUnitBytes) bytes in UTF-8"), items.contains(.unitLength), english, file: file, line: line)
            }
            // 種目のIDは文に入れない
            for id in exerciseIDs {
                XCTAssertFalse(japanese.contains(id.uuidString) || english.contains(id.uuidString), file: file, line: line)
            }
        }
        XCTAssertNil(catalog, file: file, line: line)
        XCTAssertFalse(fixture.context.hasChanges, file: file, line: line)
    }

    // 正常な種目が複数あっても、有効な記録項目が上限+1個の種目が1つあれば一覧全体を失敗させる
    func testCatalogFailsWholeWhenOneExerciseHasTooManyMetrics() throws {
        let fixture = try makeFixture()
        _ = try addExercises(fixture, count: 2)
        let tooMany = Exercise(name: "合成項目超過", metrics: makeMetrics(AIWorkoutProposalLimits.maxValuesPerSet + 1))
        fixture.context.insert(tooMany)
        try fixture.context.save()

        assertCatalogOverLimit(fixture, exerciseIDs: [tooMany.id], items: [.valuesPerSet])
    }

    // 正常な種目が複数あっても、UTF-8で上限+1バイトの単位を持つ種目が1つあれば一覧全体を失敗させる
    func testCatalogFailsWholeWhenOneExerciseHasTooLongUnit() throws {
        let fixture = try makeFixture()
        _ = try addExercises(fixture, count: 2)
        let overUnit = unitAtLimit + "x"
        XCTAssertEqual(overUnit.utf8.count, AIWorkoutProposalLimits.maxUnitBytes + 1)
        let longUnit = Exercise(name: "合成単位超過", metrics: [
            MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 0),
            MetricDefinition(name: "量", unit: overUnit, allowsDecimal: false, isRequired: false, sortOrder: 1),
        ])
        fixture.context.insert(longUnit)
        try fixture.context.save()

        assertCatalogOverLimit(fixture, exerciseIDs: [longUnit.id], items: [.unitLength])
    }

    // 種類の違う超過が別々の種目にあれば、両方のIDと両方の上限をまとめて返す
    func testCatalogReportsAllOverLimitExercisesAndItems() throws {
        let fixture = try makeFixture()
        _ = try addExercises(fixture, count: 2)
        let tooMany = Exercise(name: "合成項目超過", metrics: makeMetrics(AIWorkoutProposalLimits.maxValuesPerSet + 1))
        let longUnit = Exercise(name: "合成単位超過", metrics: [MetricDefinition(name: "量", unit: unitAtLimit + "x", allowsDecimal: false, isRequired: true, sortOrder: 0)])
        for exercise in [tooMany, longUnit] { fixture.context.insert(exercise) }
        try fixture.context.save()

        assertCatalogOverLimit(fixture, exerciseIDs: [tooMany.id, longUnit.id], items: [.valuesPerSet, .unitLength])
    }

    // 複数の正常な種目と並べても、上限ちょうど（16項目・64バイトの単位）の種目では一覧作成に成功する
    func testCatalogWithMultipleExercisesSucceedsAtExactLimits() throws {
        let fixture = try makeFixture()
        let others = try addExercises(fixture, count: 2)
        let manyAtLimit = Exercise(name: "合成項目上限", metrics: makeMetrics(AIWorkoutProposalLimits.maxValuesPerSet))
        let longUnit = Exercise(name: "合成単位上限", metrics: [
            MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 0),
            MetricDefinition(name: "量", unit: unitAtLimit, allowsDecimal: false, isRequired: false, sortOrder: 1),
        ])
        for exercise in [manyAtLimit, longUnit] { fixture.context.insert(exercise) }
        try fixture.context.save()

        let catalog = try AIWorkoutCatalog.make(in: fixture.context)

        XCTAssertEqual(Set(catalog.exercises.map(\.id)), Set([fixture.exercise.id, manyAtLimit.id, longUnit.id] + others.map(\.id)))
        XCTAssertEqual(catalog.exercise(id: manyAtLimit.id)?.metrics.count, AIWorkoutProposalLimits.maxValuesPerSet)
        XCTAssertEqual(catalog.exercise(id: longUnit.id)?.metrics.map(\.unit), ["回", unitAtLimit])
    }

    func testRawResponseOverByteLimitIsRejectedBeforeParsing() throws {
        let fixture = try makeFixture()
        let base = try proposalData(entries: [["exerciseID": fixture.exercise.id.uuidString, "sets": standardSets(fixture)]])
        // JSONとして正しい候補を空白で埋めて、大きさだけで判定されることを確かめる
        let padded = { (size: Int) in base + Data(repeating: UInt8(ascii: " "), count: size - base.count) }

        XCTAssertNoThrow(try AIWorkoutProposal.decode(from: padded(AIWorkoutProposalLimits.maxResponseBytes)))
        try assertRejected(fixture, .limitExceeded(.responseSize)) { padded(AIWorkoutProposalLimits.maxResponseBytes + 1) }
        // JSONでもない巨大なデータも、解析エラー(malformed)ではなく大きさの上限で拒否する
        try assertRejected(fixture, .limitExceeded(.responseSize)) { Data(repeating: UInt8(ascii: "["), count: AIWorkoutProposalLimits.maxResponseBytes + 1) }
    }

    // バイト数の上限が他の上限と整合していること: 各上限いっぱいの候補を整形・\uXXXXエスケープ付きで書いても収まる
    func testWorstCaseProposalWithinCountLimitsFitsByteLimit() throws {
        let longestValue = "1234567890123456.123"
        XCTAssertEqual(longestValue.utf8.count, AIWorkoutProposalLimits.maxValueBytes)
        let unit = String(repeating: "あ", count: AIWorkoutProposalLimits.maxUnitBytes / 3)
        let set: [String: Any] = ["values": [randomValue(longestValue, unit: unit), randomValue(longestValue, unit: unit)]]
        let entries: [[String: Any]] = (0..<AIWorkoutProposalLimits.maxEntries).map { _ in
            ["exerciseID": UUID().uuidString, "sets": Array(repeating: set, count: AIWorkoutProposalLimits.maxSetsPerEntry)]
        }
        let pretty = try JSONSerialization.data(withJSONObject: ["kind": "createWorkout", "day": pastDay, "entries": entries], options: [.prettyPrinted])
        let escaped = Data(try XCTUnwrap(String(data: pretty, encoding: .utf8)).replacingOccurrences(of: "あ", with: "\\u3042").utf8)

        XCTAssertLessThanOrEqual(escaped.count, AIWorkoutProposalLimits.maxResponseBytes)
        let proposal = try AIWorkoutProposal.decode(from: escaped)
        XCTAssertEqual(proposal.entries.flatMap(\.sets).flatMap(\.values).count, AIWorkoutProposalLimits.maxTotalValues)
        XCTAssertEqual(proposal.entries.first?.sets.first?.values.first?.unit, unit)
    }

    // MARK: - 検証と確認用draft

    func testValidProposalBecomesPendingReviewWithoutTouchingStore() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)

        XCTAssertEqual(review.state, .pending)
        XCTAssertEqual(request.status, .reviewing)
        XCTAssertEqual(review.dayString, pastDay)
        XCTAssertEqual(review.entries.count, 1)
        let entry = try XCTUnwrap(review.entries.first)
        XCTAssertEqual(entry.exerciseID, fixture.exercise.id)
        XCTAssertEqual(entry.exerciseName, "合成種目A")
        XCTAssertEqual(entry.sets.count, 3)
        for set in entry.sets {
            XCTAssertEqual(set.values[fixture.weight.id], "60")
            XCTAssertEqual(set.values[fixture.reps.id], "10")
            XCTAssertNil(set.values[fixture.memo.id])
        }
        XCTAssertNil(review.validationMessage())
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    func testRejectsUnsupportedKind() throws {
        let fixture = try makeFixture()
        try assertRejected(fixture, .unsupportedKind) {
            try proposalData(kind: "renameExercise", entries: [["exerciseID": fixture.exercise.id.uuidString, "sets": standardSets(fixture)]])
        }
    }

    func testRejectsInvalidAndFutureDays() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        for day in ["2026-02-30", "2026-1-15", "20260115", "2026-01-15T00:00:00", " 2026-01-15", "今日"] {
            try assertRejected(fixture, .invalidDay) {
                try proposalData(day: day, entries: [["exerciseID": id, "sets": standardSets(fixture)]])
            }
        }
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 23)))
        try assertRejected(fixture, .futureDay, now: now) {
            try proposalData(day: "2026-01-16", entries: [["exerciseID": id, "sets": standardSets(fixture)]])
        }
    }

    func testRejectsEmptyEntriesDuplicateExerciseAndEmptySets() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        try assertRejected(fixture, .emptyEntries) { try proposalData(entries: []) }
        try assertRejected(fixture, .duplicateExercise) {
            try proposalData(entries: [["exerciseID": id, "sets": standardSets(fixture)], ["exerciseID": id, "sets": standardSets(fixture)]])
        }
        try assertRejected(fixture, .emptySets) { try proposalData(entries: [["exerciseID": id, "sets": []]]) }
    }

    func testRejectsUnknownExerciseAndExerciseOutsideCatalog() throws {
        let fixture = try makeFixture()
        try assertRejected(fixture, .unknownExercise) {
            try proposalData(entries: [["exerciseID": UUID().uuidString, "sets": standardSets(fixture)]])
        }
        // カタログ送信（リクエスト開始）後に作られた種目は、AIへ送っていないため拒否する
        let request = try CoordinatedRequest(in: fixture.context)
        let later = Exercise(name: "合成種目B", metrics: [MetricDefinition(name: "回数", unit: "回", allowsDecimal: false, isRequired: true, sortOrder: 0)])
        fixture.context.insert(later)
        try fixture.context.save()
        let laterMetric = try XCTUnwrap(later.metrics.first)
        try assertRejected(fixture, .unknownExercise, request: request) {
            try proposalData(entries: [["exerciseID": later.id.uuidString, "sets": [["values": [value(laterMetric, "5")]]]]])
        }
    }

    func testRejectsUnknownMetricInactiveMetricAndDuplicateMetric() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        let foreign: [String: Any] = ["metricID": UUID().uuidString, "value": "1", "unit": "kg"]
        try assertRejected(fixture, .unknownMetric) {
            try proposalData(entries: [["exerciseID": id, "sets": [["values": [value(fixture.weight, "60"), value(fixture.reps, "10"), foreign]]]]])
        }
        try assertRejected(fixture, .duplicateMetric) {
            try proposalData(entries: [["exerciseID": id, "sets": [["values": [value(fixture.weight, "60"), value(fixture.weight, "70"), value(fixture.reps, "10")]]]]])
        }
        // 別種目の項目IDを流用した候補も未知項目として拒否する
        let other = Exercise(name: "合成種目C", metrics: [MetricDefinition(name: "距離", unit: "km", allowsDecimal: true, isRequired: false, sortOrder: 0)])
        fixture.context.insert(other)
        try fixture.context.save()
        let otherMetric = try XCTUnwrap(other.metrics.first)
        try assertRejected(fixture, .unknownMetric) {
            try proposalData(entries: [["exerciseID": id, "sets": [["values": [value(fixture.weight, "60"), value(fixture.reps, "10"), value(otherMetric, "1")]]]]])
        }
    }

    func testRejectsUnitMismatchWithoutConversion() throws {
        let fixture = try makeFixture()
        try assertRejected(fixture, .unitMismatch) {
            try proposalData(entries: [["exerciseID": fixture.exercise.id.uuidString, "sets": [["values": [value(fixture.weight, "135", unit: "lb"), value(fixture.reps, "10")]]]]])
        }
    }

    func testRejectsInvalidValuesWithoutRounding() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        let invalid: [(MetricDefinition, String)] = [
            (fixture.weight, "-1"), (fixture.weight, "60.1234"), (fixture.weight, ""), (fixture.weight, " 60"),
            (fixture.weight, "1e2"), (fixture.weight, "６０"), (fixture.reps, "10.5"), (fixture.reps, "abc"),
        ]
        for (metric, text) in invalid {
            let other = metric === fixture.weight ? value(fixture.reps, "10") : value(fixture.weight, "60")
            try assertRejected(fixture, .invalidValue) {
                try proposalData(entries: [["exerciseID": id, "sets": [["values": [value(metric, text), other]]]]])
            }
        }
    }

    func testRejectsMissingRequiredValueButAllowsOmittedOptionalValue() throws {
        let fixture = try makeFixture()
        let id = fixture.exercise.id.uuidString
        try assertRejected(fixture, .missingRequiredValue) {
            try proposalData(entries: [["exerciseID": id, "sets": [["values": [value(fixture.weight, "60")]]]]])
        }
        let proposal = try AIWorkoutProposal.decode(from: proposalData(entries: [["exerciseID": id, "sets": [["values": [value(fixture.weight, "0"), value(fixture.reps, "0"), value(fixture.memo, "2")]]]]]))
        let review = try makeReview(fixture, proposal: proposal).review
        XCTAssertEqual(review.entries.first?.sets.first?.values[fixture.memo.id], "2")
    }

    func testRejectsArchivedOrChangedDefinitionAfterCatalogWasSent() throws {
        let mutations: [(Exercise, ModelContext) throws -> Void] = [
            { exercise, context in exercise.isArchived = true; try context.save() },
            { exercise, context in exercise.name = "合成種目A改"; try context.save() },
            { exercise, context in exercise.metrics.first(where: { $0.name == "回数" })?.unit = "レップ"; try context.save() },
            { exercise, context in exercise.metrics.first(where: { $0.name == "補助" })?.isRequired = true; try context.save() },
            { exercise, context in exercise.metrics.first(where: { $0.name == "補助" })?.isActive = false; try context.save() },
            { exercise, context in context.delete(exercise); try context.save() },
        ]
        for mutate in mutations {
            let fixture = try makeFixture()
            let request = try CoordinatedRequest(in: fixture.context)
            let other = ModelContext(fixture.container)
            let exerciseID = fixture.exercise.id
            let persisted = try XCTUnwrap(other.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == exerciseID })).first)
            try mutate(persisted, other)
            try assertRejected(fixture, .staleDefinition, request: request) {
                try proposalData(entries: [["exerciseID": exerciseID.uuidString, "sets": standardSets(fixture)]])
            }
        }
    }

    func testValidationRefusesContextWithUnsavedChanges() throws {
        let fixture = try makeFixture()
        let request = try CoordinatedRequest(in: fixture.context)
        let proposal = try standardProposal(fixture)
        fixture.exercise.name = "未保存の名前"
        XCTAssertThrowsError(try request.review(proposal, in: fixture.context, calendar: calendar)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .unsavedContext)
        }
        XCTAssertEqual(request.status, .awaitingResponse)
        XCTAssertEqual(fixture.exercise.name, "未保存の名前")
    }

    // MARK: - 承認・キャンセル・二重保存
    // 承認はすべて coordinator.approve を通す（review.approve は fileprivate でテストから呼べない）

    func testApproveSavesThroughV1BoundaryExactlyOnce() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)

        let workout = try request.approve(in: fixture.context)

        XCTAssertEqual(review.state, .saved(workoutID: workout.id))
        XCTAssertEqual(request.status, .saved(workoutID: workout.id))
        let saved = try XCTUnwrap(ModelContext(fixture.container).fetch(FetchDescriptor<Workout>()).first)
        XCTAssertEqual(saved.id, workout.id)
        XCTAssertEqual(saved.day, pastDay)
        let record = try XCTUnwrap(saved.records.first)
        XCTAssertEqual(record.exerciseID, fixture.exercise.id)
        XCTAssertEqual(record.sets.count, 3)
        for set in record.sets {
            XCTAssertEqual(set.values.first { $0.metricID == fixture.weight.id }?.scaledValue, 60_000)
            XCTAssertEqual(set.values.first { $0.metricID == fixture.reps.id }?.scaledValue, 10_000)
            let memo = try XCTUnwrap(set.values.first { $0.metricID == fixture.memo.id })
            XCTAssertNil(memo.scaledValue)
        }

        assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try request.approve(in: fixture.context) }
        XCTAssertEqual(review.state, .saved(workoutID: workout.id))
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    // MARK: - 実施日のカレンダー

    // 日付の比較に使うタイムゾーン。実行環境に依存させず、地域のタイムゾーンとして固定する
    private var tokyo: TimeZone { TimeZone(identifier: "Asia/Tokyo")! }

    // 既存の画面（MainView）と同じ組み立てのグレゴリオ暦。候補の "yyyy-MM-dd" が本来指す日を求める基準にする
    private var mainViewCalendar: Calendar { WorkoutCalendarLogic.calendar(timeZone: tokyo) }

    // 確認画面(AIWorkoutProposalReviewForm.dayText)と同じ書式で、指定したカレンダーで日付を表示する。
    // ロケールだけは実行環境に依存させないよう固定する
    private func displayedDay(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = Locale(identifier: "ja_JP")
        return date.formatted(style)
    }

    // 入力のカレンダーを渡して候補「2026-01-15」を既存のcoordinator経路で確認・承認し、
    // review・保存済みWorkout・既存画面のグレゴリオ暦のいずれから見ても 2026-01-15 であることを確かめる
    private func assertProposalDayIsGregorian(inputCalendar: Calendar, file: StaticString = #filePath, line: UInt = #line) throws {
        let fixture = try makeFixture()
        let gregorian = mainViewCalendar
        // 候補の日付が本来指す日（グレゴリオ暦・Asia/Tokyo の 2026-01-15 0:00）
        let expectedDay = try XCTUnwrap(gregorian.date(from: DateComponents(year: 2026, month: 1, day: 15)), file: file, line: line)
        // 未来日判定は2026-01-15より後の固定日時で行う
        let now = try XCTUnwrap(gregorian.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 12)), file: file, line: line)

        let request = try CoordinatedRequest(in: fixture.context)
        let review = try request.review(standardProposal(fixture), in: fixture.context, calendar: inputCalendar, now: now)

        // review: 文字列表現だけでなく、保持している日時そのものがグレゴリオ暦の 2026-01-15 であること
        XCTAssertEqual(review.dayString, pastDay, file: file, line: line)
        XCTAssertEqual(gregorian.startOfDay(for: review.day), expectedDay, "reviewの日時が別の日を指している", file: file, line: line)
        XCTAssertEqual(WorkoutCalendarLogic.dayKey(review.day, calendar: gregorian), pastDay, file: file, line: line)
        // 確認画面の表示が、グレゴリオ暦で表示した 2026-01-15 と同じになること
        XCTAssertEqual(displayedDay(review.day, calendar: review.calendar), displayedDay(expectedDay, calendar: gregorian), file: file, line: line)

        let workout = try request.approve(in: fixture.context)

        // 新しいcontextから読み直した保存済みの値で確かめる
        let workoutID = workout.id
        let saved = try XCTUnwrap(ModelContext(fixture.container).fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.id == workoutID })).first, file: file, line: line)
        XCTAssertEqual(saved.day, pastDay, file: file, line: line)
        XCTAssertEqual(saved.day, review.dayString, "確認画面で示した日と保存された日が一致しない", file: file, line: line)
        // 既存画面と同じグレゴリオ暦で保存済みの日を読むと、reviewが保持している日と同じ日になること
        let storedDay = try XCTUnwrap(WorkoutValueEditing.date(from: saved.day, calendar: gregorian), file: file, line: line)
        XCTAssertEqual(storedDay, gregorian.startOfDay(for: review.day), file: file, line: line)
        XCTAssertEqual(try workoutCount(fixture), 1, file: file, line: line)
    }

    // 入力のカレンダーが仏暦でも、候補「2026-01-15」は仏暦2026年（西暦1483年）ではなく
    // グレゴリオ暦の2026-01-15として確認・保存されること
    func testBuddhistInputCalendarStillReviewsAndSavesGregorianDay() throws {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = tokyo
        // 前提: 仏暦では同じ年の数字が別の年を指す（ここが崩れると、このテストは食い違いを検出できない）
        let buddhistDate = try XCTUnwrap(buddhist.date(from: DateComponents(year: 2026, month: 1, day: 15)))
        XCTAssertNotEqual(mainViewCalendar.component(.year, from: buddhistDate), 2026)

        try assertProposalDayIsGregorian(inputCalendar: buddhist)
    }

    // 対照: 通常のグレゴリオ暦を渡した場合も同じ結果になること（既存の挙動を変えていないことの確認）
    func testGregorianInputCalendarReviewsAndSavesSameDay() throws {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = tokyo
        try assertProposalDayIsGregorian(inputCalendar: gregorian)
    }

    // 仏暦のcalendarを渡しても、未来日の判定はグレゴリオ暦で行うこと。
    // 仏暦で解釈すると 2026-12-31 は西暦1483年の過去日になり、通ってしまう
    func testBuddhistInputCalendarRejectsGregorianFutureDay() throws {
        let fixture = try makeFixture()
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = tokyo
        let now = try XCTUnwrap(mainViewCalendar.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 12)))

        let request = try CoordinatedRequest(in: fixture.context)
        let proposal = try AIWorkoutProposal.decode(from: proposalData(day: "2026-12-31", entries: [["exerciseID": fixture.exercise.id.uuidString, "sets": standardSets(fixture)]]))
        XCTAssertThrowsError(try request.review(proposal, in: fixture.context, calendar: buddhist, now: now)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .futureDay, "\(error)")
        }
        XCTAssertEqual(request.status, .awaitingResponse)
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    // 仏暦のcalendarを渡しても、そのタイムゾーンは日付の境界にそのまま使われること。
    // 同じ時刻（UTCの 2026-01-15 15:30）が、Asia/Tokyo では 2026-01-16、UTC では 2026-01-15 になる
    func testBuddhistInputCalendarKeepsItsTimeZoneForDayBoundary() throws {
        var utcGregorian = Calendar(identifier: .gregorian)
        utcGregorian.timeZone = TimeZone(identifier: "UTC")!
        let now = try XCTUnwrap(utcGregorian.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 15, minute: 30)))
        let nextDay = "2026-01-16"

        // Asia/Tokyo の仏暦: 今日は 2026-01-16 なので受け付け、reviewもその日を指す
        let tokyoFixture = try makeFixture()
        var tokyoBuddhist = Calendar(identifier: .buddhist)
        tokyoBuddhist.timeZone = tokyo
        let tokyoRequest = try CoordinatedRequest(in: tokyoFixture.context)
        let tokyoProposal = try AIWorkoutProposal.decode(from: proposalData(day: nextDay, entries: [["exerciseID": tokyoFixture.exercise.id.uuidString, "sets": standardSets(tokyoFixture)]]))
        let review = try tokyoRequest.review(tokyoProposal, in: tokyoFixture.context, calendar: tokyoBuddhist, now: now)
        XCTAssertEqual(review.dayString, nextDay)
        XCTAssertEqual(review.calendar.identifier, .gregorian)
        XCTAssertEqual(review.calendar.timeZone, tokyo)
        XCTAssertEqual(WorkoutCalendarLogic.dayKey(review.day, calendar: mainViewCalendar), nextDay)

        // UTC の仏暦: 今日はまだ 2026-01-15 なので未来日として拒否する
        let utcFixture = try makeFixture()
        var utcBuddhist = Calendar(identifier: .buddhist)
        utcBuddhist.timeZone = TimeZone(identifier: "UTC")!
        let utcRequest = try CoordinatedRequest(in: utcFixture.context)
        let utcProposal = try AIWorkoutProposal.decode(from: proposalData(day: nextDay, entries: [["exerciseID": utcFixture.exercise.id.uuidString, "sets": standardSets(utcFixture)]]))
        XCTAssertThrowsError(try utcRequest.review(utcProposal, in: utcFixture.context, calendar: utcBuddhist, now: now)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .futureDay, "\(error)")
        }
        XCTAssertEqual(utcRequest.status, .awaitingResponse)
        XCTAssertEqual(try workoutCount(utcFixture), 0)
    }

    func testReentrantApproveDuringSaveIsRejected() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)
        var nestedError: Error?

        try request.approve(in: fixture.context) { context in
            // 保存処理中の連打を想定して、persistの中から再度承認する
            XCTAssertEqual(review.state, .saving)
            XCTAssertThrowsError(try request.approve(in: context)) { nestedError = $0 }
            try context.save()
        }

        XCTAssertEqual(nestedError as? AIWorkoutProposalReviewError, .inProgress)
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    // reviewの cancel は確認画面から直接呼べる（保存はしないため公開している）。キャンセル後は coordinator からの承認も通らない
    func testCancelLeavesStoreUnchangedAndBlocksLaterApproval() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)

        try review.cancel()

        XCTAssertEqual(review.state, .cancelled)
        XCTAssertEqual(request.status, .cancelled)
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
        assertCoordinatorError(.cancelled) { try request.approve(in: fixture.context) }
        XCTAssertThrowsError(try review.setValue("70", exerciseID: fixture.exercise.id, setID: review.entries[0].sets[0].id, metricID: fixture.weight.id)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalReviewError, .notEditable)
        }
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    func testCancelAfterSaveIsRejectedAndKeepsSavedState() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)
        let workout = try request.approve(in: fixture.context)

        XCTAssertThrowsError(try review.cancel()) { error in
            XCTAssertEqual(error as? AIWorkoutProposalReviewError, .notEditable)
        }
        XCTAssertEqual(review.state, .saved(workoutID: workout.id))
        XCTAssertEqual(request.status, .saved(workoutID: workout.id))
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    // 確認画面での値の修正（reviewの setValue）は公開したまま。修正後の値が coordinator 経由の承認で保存される
    func testEditedValuesAreRevalidatedAndSaved() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)
        let setIDs = review.entries[0].sets.map(\.id)

        try review.setValue("62.5", exerciseID: fixture.exercise.id, setID: setIDs[1], metricID: fixture.weight.id)
        try review.setValue("3", exerciseID: fixture.exercise.id, setID: setIDs[2], metricID: fixture.memo.id)
        XCTAssertNil(review.validationMessage())
        let workout = try request.approve(in: fixture.context)

        let saved = try XCTUnwrap(ModelContext(fixture.container).fetch(FetchDescriptor<Workout>()).first { $0.id == workout.id })
        let sets = try XCTUnwrap(saved.records.first?.sets.sorted { $0.sortOrder < $1.sortOrder })
        XCTAssertEqual(sets.map { set in set.values.first { $0.metricID == fixture.weight.id }?.scaledValue }, [60_000, 62_500, 60_000])
        XCTAssertEqual(sets[2].values.first { $0.metricID == fixture.memo.id }?.scaledValue, 3_000)
    }

    func testInvalidEditIsRejectedOnApprovalAndCanBeFixed() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)
        let setID = review.entries[0].sets[0].id

        for invalid in ["-5", "10.5", ""] {
            try review.setValue(invalid, exerciseID: fixture.exercise.id, setID: setID, metricID: fixture.reps.id)
            XCTAssertNotNil(review.validationMessage())
            XCTAssertThrowsError(try request.approve(in: fixture.context)) { error in
                guard case WorkoutCreationV1Error.invalidEntries = error else { return XCTFail("invalidEntriesで拒否されること: \(error)") }
            }
            XCTAssertEqual(review.state, .pending)
            XCTAssertEqual(request.status, .reviewing)
            XCTAssertFalse(fixture.context.hasChanges)
            XCTAssertEqual(try workoutCount(fixture), 0)
        }

        try review.setValue("8", exerciseID: fixture.exercise.id, setID: setID, metricID: fixture.reps.id)
        try request.approve(in: fixture.context)
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    func testEditingUnknownTargetsIsRejected() throws {
        let fixture = try makeFixture()
        let review = try makeReview(fixture).review
        let setID = review.entries[0].sets[0].id
        let attempts: [(UUID, UUID, UUID)] = [
            (UUID(), setID, fixture.weight.id),
            (fixture.exercise.id, UUID(), fixture.weight.id),
            (fixture.exercise.id, setID, UUID()),
        ]
        for (exerciseID, targetSetID, metricID) in attempts {
            XCTAssertThrowsError(try review.setValue("1", exerciseID: exerciseID, setID: targetSetID, metricID: metricID)) { error in
                XCTAssertEqual(error as? AIWorkoutProposalReviewError, .unknownField)
            }
        }
        XCTAssertEqual(review.entries[0].sets[0].values[fixture.weight.id], "60")
    }

    func testDefinitionChangeDuringReviewRejectsApproval() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)
        let other = ModelContext(fixture.container)
        let exerciseID = fixture.exercise.id
        let persisted = try XCTUnwrap(other.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == exerciseID })).first)
        persisted.metrics.append(MetricDefinition(name: "距離", unit: "m", allowsDecimal: true, isRequired: true, sortOrder: 3))
        try other.save()

        XCTAssertThrowsError(try request.approve(in: fixture.context)) { error in
            guard case WorkoutCreationV1Error.staleDefinition = error else { return XCTFail("staleDefinitionで拒否されること: \(error)") }
        }
        XCTAssertEqual(review.state, .pending)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    func testPersistFailureRollsBackAndAllowsSingleRetry() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)
        enum InjectedPersistenceError: Error { case expected }

        XCTAssertThrowsError(try request.approve(in: fixture.context) { _ in throw InjectedPersistenceError.expected }) { error in
            guard case InjectedPersistenceError.expected = error else { return XCTFail("注入した永続化エラーが返ること: \(error)") }
        }
        XCTAssertEqual(review.state, .pending)
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)

        let workout = try request.approve(in: fixture.context)
        assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try request.approve(in: fixture.context) }
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    // MARK: - リクエスト単位の一元管理（coordinator）

    private func standardData(_ fixture: Fixture, day: String? = nil) throws -> Data {
        try proposalData(day: day, entries: [["exerciseID": fixture.exercise.id.uuidString, "sets": standardSets(fixture)]])
    }

    private func coordinatedReview(_ coordinator: AIWorkoutProposalCoordinator, _ requestID: UUID, _ fixture: Fixture, data: Data) throws -> AIWorkoutProposalReview {
        try coordinator.review(for: requestID, proposal: AIWorkoutProposal.decode(from: data), in: fixture.context, calendar: calendar)
    }

    private func assertCoordinatorError<T>(_ expected: AIWorkoutProposalCoordinatorError, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> T) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertEqual(error as? AIWorkoutProposalCoordinatorError, expected, "\(error)", file: file, line: line)
        }
    }

    // 同じIDに同じ応答が再送されても同じreviewを返し、保存成功後は再生成も再承認もできない
    func testCoordinatorReturnsSameReviewAndBlocksResaveForSameRequest() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        XCTAssertEqual(coordinator.status(of: request.id), .awaitingResponse)
        let data = try standardData(fixture)

        let first = try coordinatedReview(coordinator, request.id, fixture, data: data)
        // 確認中の修正は、同じ応答が再送されても失われない
        try first.setValue("62.5", exerciseID: fixture.exercise.id, setID: first.entries[0].sets[0].id, metricID: fixture.weight.id)
        let resent = try coordinatedReview(coordinator, request.id, fixture, data: data)
        XCTAssertTrue(first === resent)
        XCTAssertEqual(resent.entries[0].sets[0].values[fixture.weight.id], "62.5")
        XCTAssertEqual(coordinator.status(of: request.id), .reviewing)

        let workout = try coordinator.approve(request.id, in: fixture.context)
        XCTAssertEqual(coordinator.status(of: request.id), .saved(workoutID: workout.id))

        assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try coordinatedReview(coordinator, request.id, fixture, data: data) }
        assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try coordinator.approve(request.id, in: fixture.context) }
        assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try coordinator.cancel(request.id) }
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    // 異なるリクエストIDは、応答の内容が同じでも別の依頼として独立に記録できる
    func testCoordinatorRecordsSameContentIndependentlyForDifferentRequests() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let data = try standardData(fixture)
        let firstRequest = try coordinator.beginRequest(in: fixture.context)
        let secondRequest = try coordinator.beginRequest(in: fixture.context)
        XCTAssertNotEqual(firstRequest.id, secondRequest.id)

        let firstReview = try coordinatedReview(coordinator, firstRequest.id, fixture, data: data)
        let secondReview = try coordinatedReview(coordinator, secondRequest.id, fixture, data: data)
        XCTAssertFalse(firstReview === secondReview)

        let firstWorkout = try coordinator.approve(firstRequest.id, in: fixture.context)
        XCTAssertEqual(coordinator.status(of: secondRequest.id), .reviewing)
        let secondWorkout = try coordinator.approve(secondRequest.id, in: fixture.context)

        XCTAssertNotEqual(firstWorkout.id, secondWorkout.id)
        XCTAssertEqual(try workoutCount(fixture), 2)
    }

    // 同じIDに異なる応答が渡されたら、reviewの作成前・作成後・検証失敗後のいずれでも拒否する
    func testCoordinatorRejectsDifferentResponseForSameRequest() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let data = try standardData(fixture)
        let otherDay = try standardData(fixture, day: "2026-01-14")

        // reviewの作成後
        let request = try coordinator.beginRequest(in: fixture.context)
        let review = try coordinatedReview(coordinator, request.id, fixture, data: data)
        assertCoordinatorError(.conflictingResponse) { try coordinatedReview(coordinator, request.id, fixture, data: otherDay) }
        XCTAssertTrue(try coordinatedReview(coordinator, request.id, fixture, data: data) === review)

        // 検証に失敗した後も、最初の応答に固定されて差し替えられない
        let failed = try coordinator.beginRequest(in: fixture.context)
        let mismatched = try proposalData(entries: [["exerciseID": fixture.exercise.id.uuidString, "sets": [["values": [value(fixture.weight, "135", unit: "lb"), value(fixture.reps, "10")]]]]])
        XCTAssertThrowsError(try coordinatedReview(coordinator, failed.id, fixture, data: mismatched)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .unitMismatch)
        }
        XCTAssertEqual(coordinator.status(of: failed.id), .awaitingResponse)
        assertCoordinatorError(.conflictingResponse) { try coordinatedReview(coordinator, failed.id, fixture, data: data) }

        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    // 検証の失敗後は、同じ応答で試し直せる
    func testCoordinatorAllowsRetryWithSameResponseAfterValidationFailure() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        let data = try standardData(fixture)

        // 実施日(2026-01-15)より前の「今日」で検証して未来日として失敗させ、その後に本来の今日で試し直す
        let earlier = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 14, hour: 12)))
        XCTAssertThrowsError(try coordinator.review(for: request.id, proposal: AIWorkoutProposal.decode(from: data), in: fixture.context, calendar: calendar, now: earlier)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .futureDay)
        }
        XCTAssertEqual(coordinator.status(of: request.id), .awaitingResponse)

        let review = try coordinatedReview(coordinator, request.id, fixture, data: data)
        XCTAssertEqual(review.state, .pending)
        _ = try coordinator.approve(request.id, in: fixture.context)
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    // 保存の失敗後は確認中に戻って同じreviewで再試行でき、成功は1回だけ
    func testCoordinatorPersistFailureAllowsRetryAndSavesOnce() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        let data = try standardData(fixture)
        let review = try coordinatedReview(coordinator, request.id, fixture, data: data)
        enum InjectedPersistenceError: Error { case expected }

        XCTAssertThrowsError(try coordinator.approve(request.id, in: fixture.context) { _ in throw InjectedPersistenceError.expected }) { error in
            guard case InjectedPersistenceError.expected = error else { return XCTFail("注入した永続化エラーが返ること: \(error)") }
        }
        XCTAssertEqual(coordinator.status(of: request.id), .reviewing)
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
        // 失敗後に再送されても作り直さない
        XCTAssertTrue(try coordinatedReview(coordinator, request.id, fixture, data: data) === review)

        let workout = try coordinator.approve(request.id, in: fixture.context)
        XCTAssertEqual(coordinator.status(of: request.id), .saved(workoutID: workout.id))
        assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try coordinator.approve(request.id, in: fixture.context) }
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    // 保存処理中の連打・再送は、同じreviewのまま inProgress で拒否される
    func testCoordinatorReentrantApproveAndResendDuringSave() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        let data = try standardData(fixture)
        let review = try coordinatedReview(coordinator, request.id, fixture, data: data)
        var nestedError: Error?
        var nestedReview: AIWorkoutProposalReview?

        _ = try coordinator.approve(request.id, in: fixture.context) { context in
            nestedReview = try self.coordinatedReview(coordinator, request.id, fixture, data: data)
            XCTAssertThrowsError(try coordinator.approve(request.id, in: context)) { nestedError = $0 }
            XCTAssertThrowsError(try coordinator.cancel(request.id)) { error in
                XCTAssertEqual(error as? AIWorkoutProposalReviewError, .notEditable)
            }
            try context.save()
        }

        XCTAssertTrue(nestedReview === review)
        XCTAssertEqual(nestedError as? AIWorkoutProposalReviewError, .inProgress)
        XCTAssertEqual(try workoutCount(fixture), 1)
    }

    // キャンセルしたIDは、応答の前後どちらでも終了し、後からの応答・承認を受け付けない
    func testCoordinatorCancelEndsRequestBeforeAndAfterResponse() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let data = try standardData(fixture)

        // 応答前のキャンセル
        let early = try coordinator.beginRequest(in: fixture.context)
        try coordinator.cancel(early.id)
        XCTAssertEqual(coordinator.status(of: early.id), .cancelled)
        assertCoordinatorError(.cancelled) { try coordinatedReview(coordinator, early.id, fixture, data: data) }
        assertCoordinatorError(.cancelled) { try coordinator.approve(early.id, in: fixture.context) }

        // 確認中のキャンセル。何度呼んでもよい
        let late = try coordinator.beginRequest(in: fixture.context)
        let review = try coordinatedReview(coordinator, late.id, fixture, data: data)
        try coordinator.cancel(late.id)
        try coordinator.cancel(late.id)
        XCTAssertEqual(review.state, .cancelled)
        XCTAssertEqual(coordinator.status(of: late.id), .cancelled)
        assertCoordinatorError(.cancelled) { try coordinatedReview(coordinator, late.id, fixture, data: data) }
        assertCoordinatorError(.cancelled) { try coordinator.approve(late.id, in: fixture.context) }

        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    // リクエスト後に別contextで定義が変わったら、review作成時・承認時のどちらでも保存しない。
    // 再試行しても通らないが、キャンセルしてそのIDを終了させることはできる
    func testCoordinatorDefinitionConflictBlocksSaveAndCanBeCancelled() throws {
        let changeUnit: (Fixture) throws -> Void = { fixture in
            let (persisted, other) = try self.fetchInOtherContext(fixture)
            let repsID = fixture.reps.id
            persisted.metrics.first(where: { $0.id == repsID })?.unit = "レップ"
            try other.save()
        }

        // review作成前に変わった場合: IDに固定されたカタログと食い違うので、同じ応答で試し直しても拒否される
        let before = try makeFixture()
        let beforeCoordinator = AIWorkoutProposalCoordinator()
        let beforeRequest = try beforeCoordinator.beginRequest(in: before.context)
        try changeUnit(before)
        let data = try standardData(before)
        for _ in 0..<2 {
            XCTAssertThrowsError(try coordinatedReview(beforeCoordinator, beforeRequest.id, before, data: data)) { error in
                XCTAssertEqual(error as? AIWorkoutProposalError, .staleDefinition)
            }
        }
        try beforeCoordinator.cancel(beforeRequest.id)
        XCTAssertEqual(beforeCoordinator.status(of: beforeRequest.id), .cancelled)
        XCTAssertEqual(try workoutCount(before), 0)

        // 確認中に変わった場合: 承認は拒否され、確認中のまま残る
        let during = try makeFixture()
        let duringCoordinator = AIWorkoutProposalCoordinator()
        let duringRequest = try duringCoordinator.beginRequest(in: during.context)
        _ = try coordinatedReview(duringCoordinator, duringRequest.id, during, data: standardData(during))
        try changeUnit(during)
        XCTAssertThrowsError(try duringCoordinator.approve(duringRequest.id, in: during.context)) { error in
            guard case WorkoutCreationV1Error.staleDefinition = error else { return XCTFail("staleDefinitionで拒否されること: \(error)") }
        }
        XCTAssertEqual(duringCoordinator.status(of: duringRequest.id), .reviewing)
        try duringCoordinator.cancel(duringRequest.id)
        XCTAssertEqual(duringCoordinator.status(of: duringRequest.id), .cancelled)
        XCTAssertEqual(try workoutCount(during), 0)
    }

    // 発行していないID・reviewのないIDは拒否する。別のcoordinatorのIDも知らないIDとして扱う（管理は共有されない）
    func testCoordinatorRejectsUnknownRequestAndApprovalWithoutReview() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let data = try standardData(fixture)
        let unknown = UUID()

        XCTAssertNil(coordinator.status(of: unknown))
        assertCoordinatorError(.unknownRequest) { try coordinatedReview(coordinator, unknown, fixture, data: data) }
        assertCoordinatorError(.unknownRequest) { try coordinator.approve(unknown, in: fixture.context) }
        assertCoordinatorError(.unknownRequest) { try coordinator.cancel(unknown) }

        let request = try coordinator.beginRequest(in: fixture.context)
        assertCoordinatorError(.noReview) { try coordinator.approve(request.id, in: fixture.context) }
        assertCoordinatorError(.unknownRequest) { try coordinatedReview(AIWorkoutProposalCoordinator(), request.id, fixture, data: data) }
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    // reviewの承認は coordinator.approve からしかできない（review.approve は fileprivate）。
    // 外から直接呼べる review.cancel の結果は coordinator の状態に反映され、そのIDでは作り直しも承認もできない
    func testCoordinatorTreatsDirectReviewCancelAsCancelled() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        let data = try standardData(fixture)
        let review = try coordinatedReview(coordinator, request.id, fixture, data: data)

        try review.cancel()

        XCTAssertEqual(coordinator.status(of: request.id), .cancelled)
        assertCoordinatorError(.cancelled) { try coordinatedReview(coordinator, request.id, fixture, data: data) }
        assertCoordinatorError(.cancelled) { try coordinator.approve(request.id, in: fixture.context) }
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    // MARK: - リクエストとstore（container）の結び付き

    // fixtureとは別のin-memory containerに、種目・項目のIDと定義がまったく同じ合成種目を作る。
    // 定義の比較だけでは見分けられない「別のstore」を用意して、containerの取り違えを確かめるため
    private func makeTwinFixture(of fixture: Fixture) throws -> Fixture {
        let schema = Schema(versionedSchema: MeleteSchemaV1.self)
        let configuration = ModelConfiguration("AIWorkoutProposalTwinMemory-\(UUID())", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let twinMetrics = [fixture.weight, fixture.reps, fixture.memo].map { source in
            let metric = MetricDefinition(name: source.name, unit: source.unit, allowsDecimal: source.allowsDecimal, isRequired: source.isRequired, sortOrder: source.sortOrder)
            metric.id = source.id
            return metric
        }
        let exercise = Exercise(name: fixture.exercise.name, metrics: twinMetrics)
        exercise.id = fixture.exercise.id
        context.insert(exercise)
        try context.save()
        return Fixture(container: container, context: context, exercise: exercise, weight: twinMetrics[0], reps: twinMetrics[1], memo: twinMetrics[2])
    }

    // 前提: 2つのstoreは別のcontainerで、どちらから作ってもカタログは同じ（定義の比較では取り違えに気付けない）。
    // 前提が崩れたら、containerの検査ではなく定義の食い違いで拒否されてしまうので、黙って通さず失敗させる
    private func assertTwinIsIndistinguishableByDefinition(_ fixture: Fixture, _ twin: Fixture, catalog: AIWorkoutCatalog, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(fixture.container === twin.container, "前提: 別のcontainerであること", file: file, line: line)
        XCTAssertEqual(twin.exercise.id, fixture.exercise.id, file: file, line: line)
        XCTAssertEqual(try AIWorkoutCatalog.make(in: twin.context), catalog, "前提: 別storeのカタログが同じ内容であること", file: file, line: line)
    }

    // 別のstoreのcontextを渡したときに、他のケース（未発行ID・応答の食い違い・保存済み・review未作成など）で代用されず、
    // 明示エラー storeMismatch で拒否されることを確かめる
    private func assertRejectedAsDifferentStore<T>(file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> T) {
        XCTAssertThrowsError(try body(), "リクエストを始めたstoreとは別のstoreのcontextを拒否すること", file: file, line: line) { error in
            XCTAssertEqual(error as? AIWorkoutProposalCoordinatorError, .storeMismatch, "\(error)", file: file, line: line)
        }
        XCTAssertFalse((AIWorkoutProposalCoordinatorError.storeMismatch.errorDescription ?? "").isEmpty, file: file, line: line)
    }

    // beginRequestとは別のstoreのcontextでreviewを求めたら、IDと定義が同じでも拒否し、reviewを作らない。
    // 拒否の後も、リクエストを始めたstoreでは同じ応答から通常どおりreviewを作って保存できる
    func testCoordinatorRejectsReviewInDifferentStoreWithSameIDs() throws {
        let fixture = try makeFixture()
        let twin = try makeTwinFixture(of: fixture)
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        try assertTwinIsIndistinguishableByDefinition(fixture, twin, catalog: request.catalog)
        let data = try standardData(fixture)

        assertRejectedAsDifferentStore { try coordinatedReview(coordinator, request.id, twin, data: data) }

        // 提案（review）は作られず、どちらのstoreにも何も挿入・保存されない
        XCTAssertEqual(coordinator.status(of: request.id), .awaitingResponse)
        XCTAssertFalse(twin.context.hasChanges)
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertEqual(try workoutCount(twin), 0)
        XCTAssertEqual(try workoutCount(fixture), 0)
        // 承認もreview未作成のまま拒否される（別storeで作られたreviewが残っていない）
        assertCoordinatorError(.noReview) { try coordinator.approve(request.id, in: fixture.context) }

        // 正しいstoreでは同じ応答で試し直せ、保存先もそのstoreだけになる
        let review = try coordinatedReview(coordinator, request.id, fixture, data: data)
        XCTAssertEqual(review.state, .pending)
        let workout = try coordinator.approve(request.id, in: fixture.context)
        XCTAssertEqual(coordinator.status(of: request.id), .saved(workoutID: workout.id))
        XCTAssertEqual(try workoutCount(fixture), 1)
        XCTAssertEqual(try workoutCount(twin), 0)
    }

    // review作成後に別のstoreのcontextで承認しようとしたら、IDと定義が同じでも拒否し、どちらのstoreにも保存しない。
    // reviewは確認中のまま残り、リクエストを始めたstoreでは1回だけ保存できる
    func testCoordinatorRejectsApprovalInDifferentStoreWithSameIDs() throws {
        let fixture = try makeFixture()
        let twin = try makeTwinFixture(of: fixture)
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        try assertTwinIsIndistinguishableByDefinition(fixture, twin, catalog: request.catalog)
        let review = try coordinatedReview(coordinator, request.id, fixture, data: standardData(fixture))

        // 保存処理(persist)まで進んだら取り違えを見逃しているので、呼ばれたこと自体を記録する
        var persistCalled = false
        assertRejectedAsDifferentStore {
            try coordinator.approve(request.id, in: twin.context) { context in
                persistCalled = true
                try context.save()
            }
        }

        XCTAssertFalse(persistCalled, "別storeへの保存処理を始めないこと")
        XCTAssertEqual(review.state, .pending)
        XCTAssertEqual(coordinator.status(of: request.id), .reviewing)
        XCTAssertFalse(twin.context.hasChanges)
        XCTAssertEqual(try workoutCount(twin), 0)
        XCTAssertEqual(try workoutCount(fixture), 0)

        // 正しいstoreでは保存でき、別storeには何も残らない
        let workout = try coordinator.approve(request.id, in: fixture.context)
        XCTAssertEqual(coordinator.status(of: request.id), .saved(workoutID: workout.id))
        XCTAssertEqual(try workoutCount(fixture), 1)
        XCTAssertEqual(try workoutCount(twin), 0)
        // 保存後に別storeから承認しても拒否され、二重に保存されない
        // （containerの照合は状態の確認より先に行うので、保存済みでも storeMismatch になる）
        assertRejectedAsDifferentStore { try coordinator.approve(request.id, in: twin.context) }
        XCTAssertEqual(try workoutCount(twin), 0)
    }

    // 同じcontainerであれば、beginRequest・review・approveをそれぞれ別のcontextで行ってもよい。
    // 未保存の変更があるcontextを拒否する既存の規則は、同じcontainerの別contextでもそのまま働く
    func testCoordinatorAllowsDifferentContextsOfSameContainerAndKeepsDirtyGuard() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        let proposal = try AIWorkoutProposal.decode(from: standardData(fixture))

        // 未保存の変更がある別context（同じcontainer）では、review作成を unsavedContext で拒否する
        let dirtyReviewContext = ModelContext(fixture.container)
        dirtyReviewContext.insert(Exercise(name: "合成未保存種目", metrics: []))
        XCTAssertThrowsError(try coordinator.review(for: request.id, proposal: proposal, in: dirtyReviewContext, calendar: calendar)) { error in
            XCTAssertEqual(error as? AIWorkoutProposalError, .unsavedContext, "\(error)")
        }
        XCTAssertEqual(coordinator.status(of: request.id), .awaitingResponse)

        // 未保存の変更がない別context（同じcontainer）では、reviewを作れる
        let reviewContext = ModelContext(fixture.container)
        let review = try coordinator.review(for: request.id, proposal: proposal, in: reviewContext, calendar: calendar)
        XCTAssertEqual(review.state, .pending)
        XCTAssertTrue(try coordinator.review(for: request.id, proposal: proposal, in: fixture.context, calendar: calendar) === review)

        // 未保存の変更がある別context（同じcontainer）では、承認をV1保存境界の unsavedContext で拒否する
        let dirtyApproveContext = ModelContext(fixture.container)
        dirtyApproveContext.insert(Exercise(name: "合成未保存種目", metrics: []))
        XCTAssertThrowsError(try coordinator.approve(request.id, in: dirtyApproveContext)) { error in
            guard case WorkoutCreationV1Error.unsavedContext = error else { return XCTFail("unsavedContextで拒否されること: \(error)") }
        }
        XCTAssertEqual(review.state, .pending)
        XCTAssertEqual(try workoutCount(fixture), 0)

        // 未保存の変更がない3つ目のcontext（同じcontainer）で承認でき、1件だけ保存される
        let approveContext = ModelContext(fixture.container)
        let workout = try coordinator.approve(request.id, in: approveContext)
        XCTAssertEqual(coordinator.status(of: request.id), .saved(workoutID: workout.id))
        XCTAssertEqual(try workoutCount(fixture), 1)
        XCTAssertFalse(fixture.context.hasChanges)
    }

    // MARK: - coordinatorを迂回できないことと、その範囲
    //
    // 受け入れ条件はコンパイルで表す: AIWorkoutProposalValidation.makeReview と AIWorkoutProposalReview.approve は
    // fileprivate なので、@testable import していてもこのテストファイル（や UI のファイル）から呼ぶとコンパイルエラーになる。
    // そのため「coordinatorを通さずにreviewを作る・承認する」テストはもう書けず、以下では公開API（coordinator）だけで
    // 二重作成と別storeの拒否を確かめる。
    // 範囲外（防げないこと）: coordinatorを複数作った場合の互いの重複と、アプリ再起動後の同じ応答の再送は防げない
    // （別coordinatorのIDが unknownRequest になることは testCoordinatorRejectsUnknownRequestAndApprovalWithoutReview で確かめている）

    // 同じcoordinatorで、IDと定義がまったく同じ2つのstoreにそれぞれリクエストを始めても、各IDは自分のstoreにだけ結び付く。
    // review作成・承認のどちらでも、相手のstoreのcontextは保存処理を始める前に拒否され、各storeにちょうど1件ずつ保存される
    func testEachRequestIsBoundToItsOwnStoreEvenWithIdenticalIDs() throws {
        let fixture = try makeFixture()
        let twin = try makeTwinFixture(of: fixture)
        let coordinator = AIWorkoutProposalCoordinator()
        let fixtureRequest = try coordinator.beginRequest(in: fixture.context)
        let twinRequest = try coordinator.beginRequest(in: twin.context)
        try assertTwinIsIndistinguishableByDefinition(fixture, twin, catalog: fixtureRequest.catalog)
        XCTAssertEqual(twinRequest.catalog, fixtureRequest.catalog, "前提: 2つのリクエストのカタログが同じ内容であること")
        let data = try standardData(fixture)

        // review作成: 相手のstoreのcontextでは作れない
        assertRejectedAsDifferentStore { try coordinatedReview(coordinator, fixtureRequest.id, twin, data: data) }
        assertRejectedAsDifferentStore { try coordinatedReview(coordinator, twinRequest.id, fixture, data: data) }
        XCTAssertEqual(coordinator.status(of: fixtureRequest.id), .awaitingResponse)
        XCTAssertEqual(coordinator.status(of: twinRequest.id), .awaitingResponse)

        let fixtureReview = try coordinatedReview(coordinator, fixtureRequest.id, fixture, data: data)
        let twinReview = try coordinatedReview(coordinator, twinRequest.id, twin, data: data)
        XCTAssertFalse(fixtureReview === twinReview)

        // 承認: 相手のstoreのcontextでは、保存処理(persist)に進まずに拒否される
        var persistCalled = false
        assertRejectedAsDifferentStore {
            try coordinator.approve(fixtureRequest.id, in: twin.context) { context in
                persistCalled = true
                try context.save()
            }
        }
        assertRejectedAsDifferentStore {
            try coordinator.approve(twinRequest.id, in: fixture.context) { context in
                persistCalled = true
                try context.save()
            }
        }
        XCTAssertFalse(persistCalled, "別storeへの保存処理を始めないこと")
        XCTAssertEqual(fixtureReview.state, .pending)
        XCTAssertEqual(twinReview.state, .pending)
        XCTAssertFalse(fixture.context.hasChanges)
        XCTAssertFalse(twin.context.hasChanges)
        XCTAssertEqual(try workoutCount(fixture), 0)
        XCTAssertEqual(try workoutCount(twin), 0)

        // それぞれ自分のstoreでは1回ずつ保存できる
        let fixtureWorkout = try coordinator.approve(fixtureRequest.id, in: fixture.context)
        let twinWorkout = try coordinator.approve(twinRequest.id, in: twin.context)
        XCTAssertEqual(coordinator.status(of: fixtureRequest.id), .saved(workoutID: fixtureWorkout.id))
        XCTAssertEqual(coordinator.status(of: twinRequest.id), .saved(workoutID: twinWorkout.id))
        XCTAssertEqual(try workoutCount(fixture), 1)
        XCTAssertEqual(try workoutCount(twin), 1)

        // 保存後に相手のstoreから承認しても拒否され、どちらも2件目は保存されない
        assertRejectedAsDifferentStore { try coordinator.approve(fixtureRequest.id, in: twin.context) }
        assertRejectedAsDifferentStore { try coordinator.approve(twinRequest.id, in: fixture.context) }
        XCTAssertEqual(try workoutCount(fixture), 1)
        XCTAssertEqual(try workoutCount(twin), 1)
    }

    // 同じstoreの別々のcontext（例: 別の画面）から同じリクエストに同じ応答を渡しても、reviewは1つだけ作られ、保存も1件だけ。
    // 保存後は、どのcontextから応答を再送・承認しても alreadySaved で拒否される
    func testSameRequestFromSeveralContextsOfSameStoreCreatesOneReviewAndSavesOnce() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        let data = try standardData(fixture)
        let firstContext = ModelContext(fixture.container)
        let secondContext = ModelContext(fixture.container)

        let fromFirst = try coordinator.review(for: request.id, proposal: AIWorkoutProposal.decode(from: data), in: firstContext, calendar: calendar)
        let fromSecond = try coordinator.review(for: request.id, proposal: AIWorkoutProposal.decode(from: data), in: secondContext, calendar: calendar)
        XCTAssertTrue(fromFirst === fromSecond, "同じリクエストではcontextが違ってもreviewを作り直さないこと")

        let workout = try coordinator.approve(request.id, in: firstContext)
        XCTAssertEqual(try workoutCount(fixture), 1)

        for context in [firstContext, secondContext, fixture.context] {
            assertCoordinatorError(.alreadySaved(workoutID: workout.id)) {
                try coordinator.review(for: request.id, proposal: AIWorkoutProposal.decode(from: data), in: context, calendar: calendar)
            }
            assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try coordinator.approve(request.id, in: context) }
        }
        XCTAssertEqual(fromFirst.state, .saved(workoutID: workout.id))
        XCTAssertEqual(coordinator.status(of: request.id), .saved(workoutID: workout.id))
        XCTAssertEqual(try workoutCount(fixture), 1)
        XCTAssertFalse(secondContext.hasChanges)
        XCTAssertFalse(fixture.context.hasChanges)
    }

    // 同じ応答が何度も届く（再送・再生成で同じ内容が返る）たびに、それぞれ別に読み込んでreviewを求め、そのたびに承認を試みても、
    // reviewは最初の1つだけで、保存はちょうど1件。2回目以降の承認は、エラーの種類まで決めて拒否されることを確かめる
    func testRepeatedSameResponseForOneRequestCreatesOneReviewAndSavesOnce() throws {
        let fixture = try makeFixture()
        let coordinator = AIWorkoutProposalCoordinator()
        let request = try coordinator.beginRequest(in: fixture.context)
        let data = try standardData(fixture)

        // 1回目: reviewを作って承認する
        let first = try coordinatedReview(coordinator, request.id, fixture, data: data)
        // 承認前の再送は同じreviewを返す（作り直さない）
        XCTAssertTrue(try coordinatedReview(coordinator, request.id, fixture, data: data) === first)
        let workout = try coordinator.approve(request.id, in: fixture.context)

        // 2回目・3回目: 同じ応答が届いても、reviewの作成も承認も alreadySaved で拒否される
        for _ in 0..<2 {
            assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try coordinatedReview(coordinator, request.id, fixture, data: data) }
            assertCoordinatorError(.alreadySaved(workoutID: workout.id)) { try coordinator.approve(request.id, in: fixture.context) }
        }

        XCTAssertEqual(first.state, .saved(workoutID: workout.id))
        XCTAssertEqual(coordinator.status(of: request.id), .saved(workoutID: workout.id))
        XCTAssertEqual(try workoutCount(fixture), 1)
        XCTAssertFalse(fixture.context.hasChanges)
    }

    func testCoordinatorErrorDescriptionsAreLocalizedWithoutSyntheticIdentifiers() {
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let syntheticID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let expected: [(AIWorkoutProposalCoordinatorError, String, String, String)] = [
            (.unknownRequest, "workoutProposal.error.unknownRequest", "This request could not be found. Please try again.", "この依頼は見つかりませんでした。もう一度依頼してください。"),
            (.conflictingResponse, "workoutProposal.error.conflictingResponse", "A different workout proposal was received for this request, so it was not loaded. Please try again.", "同じ依頼に対して異なる記録候補を受け取ったため、読み込みませんでした。もう一度依頼してください。"),
            (.alreadySaved(workoutID: syntheticID), "workoutProposal.error.alreadySaved", "The workout for this request has already been saved.", "この依頼の記録は保存済みです。"),
            (.cancelled, "workoutProposal.error.cancelled", "This request has been cancelled.", "この依頼はキャンセルされています。"),
            (.noReview, "workoutProposal.error.noReview", "There is no workout proposal to review yet.", "確認する記録候補がまだありません。"),
            (.storeMismatch, "workoutProposal.error.storeMismatch", "The request was started with a different data store, so the operation was stopped. Please try again.", "依頼を始めたときとは別の保存先が指定されたため、処理を中止しました。もう一度依頼してください。")
        ]

        XCTAssertEqual(expected.count, 6)
        for (error, key, en, ja) in expected {
            LocalizationAssertion.equal(error.errorDescription(localizer: english) ?? "", en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(error.errorDescription(localizer: japanese) ?? "", ja, key: key, language: .japanese, localizer: japanese)
            XCTAssertFalse(error.errorDescription(localizer: english)?.contains(syntheticID.uuidString) ?? true, "synthetic ID must not appear")
            XCTAssertFalse(error.errorDescription(localizer: japanese)?.contains(syntheticID.uuidString) ?? true, "synthetic ID must not appear")
        }
    }

    // MARK: - 記録候補・確認のエラー文の日英（AI運動候補の画面に出る文）

    // caseの名前。switchを網羅させているので、caseを追加するとここがコンパイルエラーになり、下の期待値の追加漏れに気づける
    private static func caseName(_ error: AIWorkoutProposalError) -> String {
        switch error {
        case .unsavedContext: "unsavedContext"
        case .malformed: "malformed"
        case .unsupportedKind: "unsupportedKind"
        case .invalidDay: "invalidDay"
        case .futureDay: "futureDay"
        case .emptyEntries: "emptyEntries"
        case .duplicateExercise: "duplicateExercise"
        case .unknownExercise: "unknownExercise"
        case .staleDefinition: "staleDefinition"
        case .emptySets: "emptySets"
        case .unknownMetric: "unknownMetric"
        case .duplicateMetric: "duplicateMetric"
        case .unitMismatch: "unitMismatch"
        case .invalidValue: "invalidValue"
        case .missingRequiredValue: "missingRequiredValue"
        case .newExerciseMismatch: "newExerciseMismatch"
        case .invalidNewExercise: "invalidNewExercise"
        case .newExerciseNameExists: "newExerciseNameExists"
        case .limitExceeded: "limitExceeded"
        case .catalogExerciseOverLimit: "catalogExerciseOverLimit"
        case .catalogDefinitionInconsistent: "catalogDefinitionInconsistent"
        case .unknownWorkout: "unknownWorkout"
        case .staleRecord: "staleRecord"
        case .unknownRecordTarget: "unknownRecordTarget"
        case .duplicateValueChange: "duplicateValueChange"
        case .emptyChange: "emptyChange"
        case .exerciseUnavailableForAddition: "exerciseUnavailableForAddition"
        }
    }

    private static func caseName(_ item: AIWorkoutProposalLimits.Item) -> String {
        switch item {
        case .responseSize: "responseSize"
        case .entries: "entries"
        case .setsPerEntry: "setsPerEntry"
        case .valuesPerSet: "valuesPerSet"
        case .totalValues: "totalValues"
        case .valueLength: "valueLength"
        case .unitLength: "unitLength"
        case .nameLength: "nameLength"
        case .newExerciseMetrics: "newExerciseMetrics"
        }
    }

    private static func caseName(_ error: AIWorkoutProposalReviewError) -> String {
        switch error {
        case .notEditable: "notEditable"
        case .unknownField: "unknownField"
        case .inProgress: "inProgress"
        case .alreadySaved: "alreadySaved"
        case .cancelled: "cancelled"
        case .storeMismatch: "storeMismatch"
        case .unsupportedOperation: "unsupportedOperation"
        }
    }

    // 文に入っている数字（14日・16個・64バイト）は、期待値に直接書いている。上限の値が変わったら期待値も見直す
    func testLimitValuesUsedInMessagesAreUnchanged() {
        XCTAssertEqual(AIWorkoutProposalLimits.recentWorkoutDays, 14)
        XCTAssertEqual(AIWorkoutProposalLimits.maxValuesPerSet, 16)
        XCTAssertEqual(AIWorkoutProposalLimits.maxUnitBytes, 64)
    }

    // すべてのcase（関連値のあるcaseは関連値ごと）について、日英それぞれ独立に書いた期待値と一致することを確かめる
    func testProposalErrorDescriptionsAreLocalizedForEveryCase() {
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let expected: [(AIWorkoutProposalError, String, String)] = [
            (.unsavedContext, "There are unsaved changes. Save them first, then try again.", "未保存の変更があります。先に保存してからやり直してください。"),
            (.malformed, "The AI's workout proposal couldn't be read.", "AIの記録候補を読み取れませんでした。"),
            (.unsupportedKind, "This type of operation isn't supported.", "この種類の操作には対応していません。"),
            (.invalidDay, "The workout date couldn't be read.", "実施日を読み取れませんでした。"),
            (.futureDay, "Workouts can't be recorded for a future date.", "未来の日付は記録できません。"),
            (.emptyEntries, "No exercises to record are included.", "記録する種目が含まれていません。"),
            (.duplicateExercise, "The same exercise appears more than once.", "同じ種目が重複しています。"),
            (.unknownExercise, "It didn't match any registered exercise.", "登録済みの種目に当てはまりませんでした。"),
            (.staleDefinition, "An exercise or metric has changed. Please try again.", "種目または記録項目が変更されています。もう一度依頼してください。"),
            (.emptySets, "No sets are included.", "セットが含まれていません。"),
            (.unknownMetric, "It includes a metric that the exercise doesn't have.", "種目にない記録項目が含まれています。"),
            (.duplicateMetric, "The same metric appears more than once in a single set.", "同じ記録項目が1つのセットに重複しています。"),
            (.unitMismatch, "The unit doesn't match the metric. No conversion was made and saving was stopped.", "単位が記録項目と一致しません。換算せずに保存を中止しました。"),
            (.invalidValue, "It includes a value that isn't a valid number of 0 or more.", "0以上の有効な数値ではない値が含まれています。"),
            (.missingRequiredValue, "A value for a required metric is missing.", "必須の記録項目の値が足りません。"),
            (.newExerciseMismatch, "The new exercise doesn't match how it's used in the workout. Please try again.", "新しい種目の指定が記録と対応していません。もう一度依頼してください。"),
            (.invalidNewExercise, "The new exercise's name, metrics, or units couldn't be read (for example, a blank field or duplicate metric names). Please try again.",
             "新しい種目の名前・記録項目・単位を読み取れませんでした（空欄や項目名の重複など）。もう一度依頼してください。"),
            (.newExerciseNameExists, "An exercise with the same name already exists (including archived exercises). Use the registered exercise, or check it on the Exercises screen.",
             "同じ名前の種目がすでにあります（アーカイブ済みを含む）。登録済みの種目を使うか、種目の画面で確認してください。"),
            (.catalogDefinitionInconsistent, "An exercise or metric was changed elsewhere, so the exercise list to send to the AI couldn't be created. Reopen the screen and try again.",
             "種目または記録項目が別の場所で変更されたため、AIに送る種目一覧を作れませんでした。画面を開き直してからやり直してください。"),
            (.unknownWorkout, "No matching workout was found in the records from the last 14 days. Edit older records on the Records screen.",
             "直近14日の記録に、当てはまる運動記録が見つかりませんでした。それより前の記録は、記録画面で編集してください。"),
            (.staleRecord, "The target workout was changed or deleted elsewhere. Please try again.", "対象の運動記録が別の場所で変更されたか、削除されています。もう一度依頼してください。"),
            (.unknownRecordTarget, "The specified set, exercise record, or value wasn't found in the target workout. Please try again.",
             "対象の運動記録に、指定されたセット・種目記録・値が見つかりませんでした。もう一度依頼してください。"),
            (.duplicateValueChange, "The same value is changed more than once. Please try again.", "同じ値の修正が重複しています。もう一度依頼してください。"),
            (.emptyChange, "No changes are included.", "変更する内容が含まれていません。"),
            (.exerciseUnavailableForAddition, "Sets can't be added to archived exercises or to exercises without active metrics.",
             "アーカイブ済みの種目や、有効な記録項目がない種目にはセットを追加できません。"),
        ]
        // 関連値のあるcase（limitExceeded・catalogExerciseOverLimit）は下の別のテストで関連値ごとに確かめる
        let covered = Set(expected.map { Self.caseName($0.0) }).union(["limitExceeded", "catalogExerciseOverLimit"])
        XCTAssertEqual(covered.count, 27, "AIWorkoutProposalError のすべてのcaseを確かめること")
        XCTAssertEqual(expected.count, 25)
        for (error, en, ja) in expected {
            let key = "workoutProposal.proposalError.\(Self.caseName(error))"
            LocalizationAssertion.equal(error.errorDescription(localizer: english) ?? "", en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(error.errorDescription(localizer: japanese) ?? "", ja, key: key, language: .japanese, localizer: japanese)
        }
    }

    func testLimitExceededMessageNamesEveryItemInBothLanguages() {
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let items: [(AIWorkoutProposalLimits.Item, String, String)] = [
            (.responseSize, "response size", "応答の大きさ"),
            (.entries, "number of exercises", "種目の数"),
            (.setsPerEntry, "number of sets per exercise", "1種目あたりのセット数"),
            (.valuesPerSet, "number of values per set", "1セットあたりの値の数"),
            (.totalValues, "total number of values", "値の総数"),
            (.valueLength, "value length", "値の長さ"),
            (.unitLength, "unit length", "単位の長さ"),
            (.nameLength, "name length", "名前の長さ"),
            (.newExerciseMetrics, "number of metrics for the new exercise", "新しい種目の記録項目の数"),
        ]
        XCTAssertEqual(Set(items.map { Self.caseName($0.0) }).count, 9, "Item のすべてのcaseを確かめること")
        for (item, enLabel, jaLabel) in items {
            LocalizationAssertion.equal(item.label(localizer: english), enLabel, localizer: english)
            LocalizationAssertion.equal(item.label(localizer: japanese), jaLabel, localizer: japanese)
            let error = AIWorkoutProposalError.limitExceeded(item)
            LocalizationAssertion.equal(error.errorDescription(localizer: english), "The \(enLabel) in the AI's workout proposal exceeded this feature's implementation safety limit (not a limit on how much you can record), so it was not loaded. Split the request and try again.", localizer: english)
            LocalizationAssertion.equal(error.errorDescription(localizer: japanese), "AIの記録候補の\(jaLabel)が、この機能の実装上の安全上限（記録できる量の仕様ではありません）を超えたため、読み込みませんでした。内容を分けて依頼し直してください。", localizer: japanese)
        }
    }

    // 件数（1件・複数件）と、超えた上限の組み合わせごとに全文を確かめる。種目IDは文に入れない
    func testCatalogOverLimitMessageUsesCountAndReasonsInBothLanguages() {
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let one = [UUID(uuidString: "11111111-2222-3333-4444-555555555555")!]
        let two = one + [UUID(uuidString: "66666666-7777-8888-9999-AAAAAAAAAAAA")!]
        let enAction = "Sending without some exercises could make the AI mistake them for unregistered exercises, so sending was stopped. Review the metrics or units of those exercises."
        let jaAction = "一部の種目を除いて送ると未登録の種目と誤認されるおそれがあるため、送信を中止しました。該当する種目の記録項目または単位を見直してください。"
        let cases: [([UUID], Set<AIWorkoutProposalLimits.Item>, String, String)] = [
            (one, [.valuesPerSet],
             "1 registered exercise exceeds an implementation safety limit (not a metric specification) for exercise definitions sent to the AI (more than 16 active metrics). ",
             "登録済みの種目のうち1件が、AIへ送る種目定義の実装上の安全上限（記録項目の仕様ではありません）を超えています（有効な記録項目が16個を超える）。"),
            (one, [.unitLength],
             "1 registered exercise exceeds an implementation safety limit (not a metric specification) for exercise definitions sent to the AI (a unit longer than 64 bytes in UTF-8). ",
             "登録済みの種目のうち1件が、AIへ送る種目定義の実装上の安全上限（記録項目の仕様ではありません）を超えています（単位がUTF-8で64バイトを超える）。"),
            (two, [.unitLength, .valuesPerSet],
             "2 registered exercises exceed an implementation safety limit (not a metric specification) for exercise definitions sent to the AI (more than 16 active metrics; a unit longer than 64 bytes in UTF-8). ",
             "登録済みの種目のうち2件が、AIへ送る種目定義の実装上の安全上限（記録項目の仕様ではありません）を超えています（有効な記録項目が16個を超える、単位がUTF-8で64バイトを超える）。"),
        ]
        for (ids, items, enHead, jaHead) in cases {
            let error = AIWorkoutProposalError.catalogExerciseOverLimit(exerciseIDs: ids, items: items)
            let en = error.errorDescription(localizer: english)
            let ja = error.errorDescription(localizer: japanese)
            LocalizationAssertion.equal(en, enHead + enAction, localizer: english)
            LocalizationAssertion.equal(ja, jaHead + jaAction, localizer: japanese)
            for id in ids {
                XCTAssertFalse(en.contains(id.uuidString) || ja.contains(id.uuidString))
            }
        }
    }

    // 複数形と引数の型（%lld に Int を渡す）を、実際のcatalogから取り出して確かめる。
    // 実際の文では日数は14のままなので、1（英語の単数）もここで確かめる
    func testPluralEntriesResolveFromTheRealCatalog() {
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let keys = ["workoutProposal.proposalError.unknownWorkout", "workoutProposal.proposalError.catalogOverLimit.summary",
                    "workoutProposal.proposalError.catalogOverLimit.reason.valuesPerSet",
                    "workoutProposal.proposalError.catalogOverLimit.reason.unitLength"]
        for key in keys {
            LocalizationAssertion.warnIfMissing(key: key, language: .english, localizer: english)
            LocalizationAssertion.warnIfMissing(key: key, language: .japanese, localizer: japanese)
        }
        LocalizationAssertion.equal(english.format("workoutProposal.proposalError.unknownWorkout", 1),
                                    "No matching workout was found in the records from the last 1 day. Edit older records on the Records screen.",
                                    key: "workoutProposal.proposalError.unknownWorkout", language: .english, localizer: english)
        LocalizationAssertion.equal(english.format("workoutProposal.proposalError.unknownWorkout", 14),
                                    "No matching workout was found in the records from the last 14 days. Edit older records on the Records screen.",
                                    key: "workoutProposal.proposalError.unknownWorkout", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.format("workoutProposal.proposalError.unknownWorkout", 1),
                                    "直近1日の記録に、当てはまる運動記録が見つかりませんでした。それより前の記録は、記録画面で編集してください。",
                                    key: "workoutProposal.proposalError.unknownWorkout", language: .japanese, localizer: japanese)
        LocalizationAssertion.equal(english.format("workoutProposal.proposalError.catalogOverLimit.summary", 1),
                                    "1 registered exercise exceeds an implementation safety limit (not a metric specification) for exercise definitions sent to the AI",
                                    key: "workoutProposal.proposalError.catalogOverLimit.summary", language: .english, localizer: english)
        LocalizationAssertion.equal(english.format("workoutProposal.proposalError.catalogOverLimit.summary", 3),
                                    "3 registered exercises exceed an implementation safety limit (not a metric specification) for exercise definitions sent to the AI",
                                    key: "workoutProposal.proposalError.catalogOverLimit.summary", language: .english, localizer: english)
        LocalizationAssertion.equal(japanese.format("workoutProposal.proposalError.catalogOverLimit.summary", 3),
                                    "登録済みの種目のうち3件が、AIへ送る種目定義の実装上の安全上限（記録項目の仕様ではありません）を超えています",
                                    key: "workoutProposal.proposalError.catalogOverLimit.summary", language: .japanese, localizer: japanese)
    }

    func testReviewErrorDescriptionsAreLocalizedForEveryCase() {
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let expected: [(AIWorkoutProposalReviewError, String, String, String)] = [
            (.notEditable, "workoutProposal.reviewError.notEditable", "This proposal can't be changed because it is no longer under review.", "この候補は確認中ではないため変更できません。"),
            (.unknownField, "workoutProposal.reviewError.unknownField", "The field you tried to edit isn't in this proposal.", "修正しようとした項目が候補にありません。"),
            (.inProgress, "workoutProposal.reviewError.inProgress", "Saving is in progress.", "保存処理中です。"),
            (.alreadySaved, "workoutProposal.reviewError.alreadySaved", "This proposal has already been saved.", "この候補は保存済みです。"),
            (.cancelled, "workoutProposal.reviewError.cancelled", "This proposal has been cancelled.", "この候補はキャンセルされています。"),
            (.storeMismatch, "workoutProposal.reviewError.storeMismatch", "A different data store was specified than when the review started, so saving was stopped.",
             "確認を始めたときとは別の保存先が指定されたため、保存を中止しました。"),
            (.unsupportedOperation, "workoutProposal.reviewError.unsupportedOperation", "This proposal can't be saved this way.", "この候補はこの方法では保存できません。"),
        ]
        XCTAssertEqual(Set(expected.map { Self.caseName($0.0) }).count, 7, "AIWorkoutProposalReviewError のすべてのcaseを確かめること")
        for (error, key, en, ja) in expected {
            LocalizationAssertion.equal(error.errorDescription(localizer: english) ?? "", en, key: key, language: .english, localizer: english)
            LocalizationAssertion.equal(error.errorDescription(localizer: japanese) ?? "", ja, key: key, language: .japanese, localizer: japanese)
        }
    }

    // 実際の検証の経路で出たエラーの文。チャット画面は AIWorkoutChatError.proposal を通して、起動時の表示言語の文を出す
    func testRealValidationFailuresProduceLocalizedMessages() throws {
        let fixture = try makeFixture()
        let english = Localizer(language: .english, showsMissingKeys: true)
        let japanese = Localizer(language: .japanese, showsMissingKeys: true)
        let id = fixture.exercise.id.uuidString

        // 未来の日付（実施日は検証時の「今」より後）
        let futureRequest = try CoordinatedRequest(in: fixture.context)
        let futureData = try proposalData(day: "2026-01-16", entries: [["exerciseID": id, "sets": standardSets(fixture)]])
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 12)))
        var futureError: AIWorkoutProposalError?
        XCTAssertThrowsError(try futureRequest.review(AIWorkoutProposal.decode(from: futureData), in: fixture.context, calendar: calendar, now: now)) {
            futureError = $0 as? AIWorkoutProposalError
        }
        XCTAssertEqual(futureError, .futureDay)
        LocalizationAssertion.equal(futureError?.errorDescription(localizer: english), "Workouts can't be recorded for a future date.", localizer: english)
        LocalizationAssertion.equal(futureError?.errorDescription(localizer: japanese), "未来の日付は記録できません。", localizer: japanese)

        // 1種目あたりのセット数の上限超過（読み込みの段階で止まる）
        var limitError: AIWorkoutProposalError?
        XCTAssertThrowsError(try AIWorkoutProposal.decode(from: proposalData(entries: [["exerciseID": id, "sets": standardSets(fixture, count: AIWorkoutProposalLimits.maxSetsPerEntry + 1)]]))) {
            limitError = $0 as? AIWorkoutProposalError
        }
        XCTAssertEqual(limitError, .limitExceeded(.setsPerEntry))
        LocalizationAssertion.equal(limitError?.errorDescription(localizer: japanese), "AIの記録候補の1種目あたりのセット数が、この機能の実装上の安全上限（記録できる量の仕様ではありません）を超えたため、読み込みませんでした。内容を分けて依頼し直してください。", localizer: japanese)
        LocalizationAssertion.equal(limitError?.errorDescription(localizer: english), "The number of sets per exercise in the AI's workout proposal exceeded this feature's implementation safety limit (not a limit on how much you can record), so it was not loaded. Split the request and try again.", localizer: english)

        // チャット画面のエラー表示は、この型の文をそのまま使う（起動時の表示言語）
        for error in [futureError, limitError].compactMap({ $0 }) {
            XCTAssertEqual(AIWorkoutChatError.proposal(error).errorDescription, error.errorDescription(localizer: L10n.current))
        }
        XCTAssertEqual(futureRequest.status, .awaitingResponse)
        XCTAssertEqual(try workoutCount(fixture), 0)
    }

    // 保存処理中の再承認・取消で出る確認のエラーを、実際の承認の経路で日英それぞれ確かめる
    func testReentrantReviewErrorsDuringSaveAreLocalized() throws {
        let fixture = try makeFixture()
        let (request, review) = try makeReview(fixture)
        var approveError: Error?
        var cancelError: Error?

        try request.approve(in: fixture.context) { context in
            XCTAssertEqual(review.state, .saving)
            XCTAssertThrowsError(try request.approve(in: context)) { approveError = $0 }
            XCTAssertThrowsError(try review.cancel()) { cancelError = $0 }
            try context.save()
        }

        let inProgress = try XCTUnwrap(approveError as? AIWorkoutProposalReviewError)
        let notEditable = try XCTUnwrap(cancelError as? AIWorkoutProposalReviewError)
        XCTAssertEqual(inProgress, .inProgress)
        XCTAssertEqual(notEditable, .notEditable)
        LocalizationAssertion.equal(inProgress.errorDescription(localizer: Localizer(language: .english, showsMissingKeys: true)), "Saving is in progress.", localizer: Localizer(language: .english, showsMissingKeys: true))
        LocalizationAssertion.equal(inProgress.errorDescription(localizer: Localizer(language: .japanese, showsMissingKeys: true)), "保存処理中です。", localizer: Localizer(language: .japanese, showsMissingKeys: true))
        LocalizationAssertion.equal(notEditable.errorDescription(localizer: Localizer(language: .english, showsMissingKeys: true)), "This proposal can't be changed because it is no longer under review.", localizer: Localizer(language: .english, showsMissingKeys: true))
        LocalizationAssertion.equal(notEditable.errorDescription(localizer: Localizer(language: .japanese, showsMissingKeys: true)), "この候補は確認中ではないため変更できません。", localizer: Localizer(language: .japanese, showsMissingKeys: true))
        XCTAssertEqual(try workoutCount(fixture), 1)
    }
}
