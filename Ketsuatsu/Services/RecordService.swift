import Foundation
import SwiftData

/// 記録の保存・削除と、それに伴うヘルスケア連携をまとめる。
/// 画面側から永続化とヘルスケアの手順が見えないようにするのが目的。
@MainActor
enum RecordService {

    struct ImportSummary: Equatable {
        var imported: Int
        var skipped: Int
    }

    /// ヘルスケアへまとめて書き出した結果。
    struct ExportSummary: Equatable {
        /// 書き出して、書き出したことを端末にも保存できた件数
        var exported: Int
        /// 書き出せなかった件数（次の書き出しの対象に残る）
        var failed: Int
    }

    enum RecordServiceError: LocalizedError {
        case importNotSaved

        var errorDescription: String? {
            switch self {
            case .importNotSaved:
                return "取り込んだ記録を端末に保存できませんでした。記録は追加していません。iPhone の空き容量を確認してから、もう一度取り込んでください。"
            }
        }
    }

    /// 記録の削除の結果。
    enum DeleteOutcome: Equatable {
        case deleted
        /// 端末の記録は消えたが、ヘルスケアに書き出したサンプルを消せなかった
        case healthKitSampleRemains
        /// 端末に保存できなかった。記録もヘルスケアのサンプルも残っている
        case notSaved
    }

    /// ヘルスケアへの書き出し・削除・取り込み。テストで差し替えられる。
    static var healthKit: HealthKitAccess = HealthKitService.shared

    /// 変更を端末に保存する処理。テストで保存の失敗を再現するために差し替えられる。
    static var saveContext: (ModelContext) throws -> Void = { try $0.save() }

    /// 評価のお願いを出してよいか判定する処理（引数は保存に成功した通算件数）。テストで差し替えられる。
    static var requestReview: @MainActor (Int) -> Void = { ReviewPrompter.requestIfAppropriate(completedEntries: $0) }

    /// 変更を端末に保存し、保存できたかを返す。失敗を握りつぶさず、呼び出し側で利用者に伝える（仕様書 4-2）。
    private static func persist(_ context: ModelContext) -> Bool {
        do {
            try saveContext(context)
            return true
        } catch {
            #if DEBUG
            print("RecordService: 変更の保存に失敗しました: \(error)")
            #endif
            return false
        }
    }

    // MARK: - 作成・更新・削除

    /// 1 件を記録する（手入力・写真 1 枚）。
    /// 分析イベントは、永続保存（`context.save()`）に成功した場合だけ送る。
    /// - Parameter reading: 写真から読み取った結果（写真 1 枚のとき）。読み取りが合っていたかの計測に使う。
    /// - Returns: 追加した記録と、端末に保存できたか（`persisted`）。値が足りず記録を作れなかったときは nil。
    ///   `persisted` が false のときは記録を追加していない（`record` は nil）。同じ下書きでもう一度呼べば保存し直せる。
    @discardableResult
    static func create(
        from draft: BPDraft,
        reading: BPParseResult? = nil,
        context: ModelContext,
        settings: AppSettings
    ) async -> (record: BPRecord?, persisted: Bool)? {
        guard let result = await insert(draft, context: context, settings: settings) else { return nil }
        if result.persisted {
            if draft.source == .photo {
                logPhotoReadingSaved(draft, reading: reading, method: .photo)
            }
            logEntryCompleted(method: draft.source == .photo ? .photo : .manual, persistedCount: 1)
        }
        return result
    }

    /// 写真のまとめて記録で、選ばれた記録を順に保存し、それぞれを永続保存できたかを `entries` と同じ順で返す。
    /// 完了のイベントは 1 回のまとめて記録につき 1 回だけ送る（件数は record_count）。
    /// 読み取りが合っていたかのイベントは、保存できた写真 1 枚ごとに送る。
    @discardableResult
    static func createBatch(
        from entries: [(draft: BPDraft, reading: BPParseResult?)],
        context: ModelContext,
        settings: AppSettings
    ) async -> [Bool] {
        var persisted: [Bool] = []
        for entry in entries {
            let isPersisted = await insert(entry.draft, context: context, settings: settings)?.persisted ?? false
            persisted.append(isPersisted)
            if isPersisted {
                logPhotoReadingSaved(entry.draft, reading: entry.reading, method: .photoBatch)
            }
        }
        let persistedCount = persisted.filter { $0 }.count
        if persistedCount > 0 {
            // 一部を保存できなかったときは、その知らせの直後に評価をお願いしない（仕様書 2-20）。
            logEntryCompleted(
                method: .photoBatch,
                persistedCount: persistedCount,
                asksForReview: persistedCount == entries.count
            )
        }
        return persisted
    }

    /// 記録を追加して保存する。`persisted` は `context.save()` が成功したかどうか。
    /// 失敗したら追加を取り消す（残しておくと、もう一度保存したときに同じ記録が 2 件になる）。入力は呼び出し側の画面が持っている。
    private static func insert(
        _ draft: BPDraft,
        context: ModelContext,
        settings: AppSettings
    ) async -> (record: BPRecord?, persisted: Bool)? {
        guard let systolic = draft.systolic, let diastolic = draft.diastolic else { return nil }

        // 起動時に引き継ぎ済みのはずだが、まだなら、この記録を加える前の状態から引き継ぐ。
        establishAnalyticsBaseline(context: context)

        let record = BPRecord(
            measuredAt: draft.measuredAt,
            systolic: systolic,
            diastolic: diastolic,
            pulse: draft.pulse,
            slot: draft.slot,
            arm: draft.arm,
            source: draft.source,
            note: draft.note,
            tookMedication: draft.tookMedication,
            photoData: settings.savePhotoWithRecord ? draft.photoData : nil
        )
        context.insert(record)

        guard persist(context) else {
            context.delete(record)
            return (nil, false)
        }
        await exportToHealthKit(record, context: context, settings: settings)
        return (record, true)
    }

    /// 計測開始時点の基準値（既存の記録件数）を一度だけ記録する。起動してデータを開いた直後に呼ぶ（仕様書 4-7）。
    /// 3 件目の判定の引き継ぎと、ユーザープロパティ `had_data_at_start` の設定を兼ねる。
    static func establishAnalyticsBaseline(context: ModelContext) {
        let migrated = EntryMilestoneTracker().migrateIfNeeded {
            existingEntryCount(context: context)
        }
        if let existing = migrated {
            AppAnalytics.setHadDataAtStart(existing > 0)
        }
    }

    /// ヘルスケアから取り込んだものを除いた、保存済みの記録件数。
    private static func existingEntryCount(context: ModelContext) -> Int {
        let healthKitRaw = RecordSource.healthKit.rawValue
        let descriptor = FetchDescriptor<BPRecord>(
            predicate: #Predicate<BPRecord> { $0.sourceRaw != healthKitRaw }
        )
        return (try? context.fetchCount(descriptor)) ?? 0
    }

    /// 写真から読み取った記録について、読み取りが保存された値と合っていたかを送る。
    /// 送るのは区分だけで、値は含めない（`PhotoReadingOutcome`）。
    /// 書き出しを待っている間に記録が消されていることがあるので、記録ではなく、保存した下書きの値と比べる（監査 Fa6f7336076）。
    private static func logPhotoReadingSaved(_ draft: BPDraft, reading: BPParseResult?, method: AppAnalytics.EntryMethod) {
        guard let systolic = draft.systolic, let diastolic = draft.diastolic else { return }
        let outcome = PhotoReadingOutcome(
            result: reading,
            systolic: systolic,
            diastolic: diastolic,
            pulse: draft.pulse
        )
        AppAnalytics.photoReadingSaved(outcome, method: method)
    }

    /// 保存に成功した記録について、完了イベントと 3 件目の到達イベントを送る。
    /// 送るのは記録方法と件数だけで、血圧値・脈拍・メモなどの内容は含めない。
    private static func logEntryCompleted(
        method: AppAnalytics.EntryMethod,
        persistedCount: Int,
        asksForReview: Bool = true
    ) {
        AppAnalytics.entryCompleted(method, recordCount: persistedCount)
        let tracker = EntryMilestoneTracker()
        if tracker.addCompletedEntries(persistedCount) {
            AppAnalytics.thirdEntryCompleted()
        }
        // 記録が 5 件たまった後で、iOS 標準の評価画面をお願いする（ReviewPromptPolicy の条件つき）。
        if asksForReview {
            requestReview(tracker.completedEntries)
        }
    }

    /// 記録を書き換えて保存する。
    /// - Returns: 端末に保存できたか。false のときは記録もヘルスケアも元のままで、同じ下書きでもう一度呼べば保存し直せる。
    @discardableResult
    static func update(_ record: BPRecord, with draft: BPDraft, context: ModelContext, settings: AppSettings) async -> Bool {
        guard draft.systolic != nil, draft.diastolic != nil else { return false }

        let original = BPDraft(record: record)
        let originalUpdatedAt = record.updatedAt
        // 「写真も保存する」の設定は、これから読み取る写真のためのもの。編集では見ない
        // （オフにしたあとメモを直しただけで、残してあった写真が消えるため。監査 Fb8bd13917a）。
        apply(draft, to: record)
        record.touch()
        guard persist(context) else {
            apply(original, to: record)
            record.updatedAt = originalUpdatedAt
            return false
        }

        // ヘルスケアから取り込んだ記録の UUID は、ほかのアプリのサンプルのもの。書き直すと同じ測定が 2 件並び、
        // UUID を失うと次の取り込みで元の測定がもう 1 件入るので、ヘルスケアには触らない（監査 Fa5b4a010fb）。
        guard record.source != .healthKit else { return true }

        // ヘルスケア側は更新できないので、書き出し済みなら消して書き直す。
        // 消せなかったときは UUID を残し、書き直しもしない（古いサンプルが残ったまま新しいサンプルを足すと、
        // ヘルスケアに同じ測定が 2 件並ぶ。監査 F81ae12118e）。次に編集したときに、もう一度消してから書き直す。
        if let uuid = record.healthKitUUID {
            do {
                // 心拍数だけが残ったとき（書き込みの許可が無いとき）も、血圧は書き直す。
                try await healthKit.delete(uuidString: uuid)
            } catch {
                #if DEBUG
                print("RecordService: ヘルスケアの古いサンプルを消せなかったため、書き直しを見送りました: \(error)")
                #endif
                return true
            }
            // 待っている間に記録が消されていたら、書き直さない。
            guard !record.isGone else { return true }
            record.healthKitUUID = nil
            _ = persist(context)
        }
        await exportToHealthKit(record, context: context, settings: settings)
        return true
    }

    /// 下書きの内容を記録に入れる。
    private static func apply(_ draft: BPDraft, to record: BPRecord) {
        guard let systolic = draft.systolic, let diastolic = draft.diastolic else { return }
        record.measuredAt = draft.measuredAt
        record.systolic = systolic
        record.diastolic = diastolic
        record.pulse = draft.pulse
        record.slot = draft.slot
        record.arm = draft.arm
        record.note = draft.note
        record.tookMedication = draft.tookMedication
        record.photoData = draft.photoData
    }

    /// 記録を 1 件削除する。
    @discardableResult
    static func delete(_ record: BPRecord, context: ModelContext) async -> DeleteOutcome {
        await delete([record], context: context)
    }

    /// すべての記録を削除する（記録を読み出せなかったときは `.notSaved`）。
    @discardableResult
    static func deleteAll(context: ModelContext) async -> DeleteOutcome {
        guard let records = try? context.fetch(FetchDescriptor<BPRecord>()) else { return .notSaved }
        return await delete(records, context: context)
    }

    /// 端末の削除を先に保存し、保存できたときだけヘルスケアのサンプルを消す（監査 F81ae12118e）。
    /// 逆の順にすると、保存に失敗したときに、端末の記録は残ったままヘルスケアだけが消える。
    private static func delete(_ records: [BPRecord], context: ModelContext) async -> DeleteOutcome {
        let uuids = records.compactMap(\.healthKitUUID)
        for record in records {
            context.delete(record)
        }
        guard persist(context) else {
            // 削除を取り消して記録を戻す（残しておくと、あとの自動保存で消え、ヘルスケアにだけサンプルが残る）。
            context.rollback()
            return .notSaved
        }

        var outcome = DeleteOutcome.deleted
        for uuid in uuids {
            do {
                if try await healthKit.delete(uuidString: uuid) == .heartRateRemains {
                    outcome = .healthKitSampleRemains
                }
            } catch {
                outcome = .healthKitSampleRemains
                #if DEBUG
                print("RecordService: ヘルスケアのサンプルを消せませんでした: \(error)")
                #endif
            }
        }
        return outcome
    }

    // MARK: - ヘルスケア

    /// 設定でヘルスケア連携が有効なら、1 件を書き出す。
    private static func exportToHealthKit(_ record: BPRecord, context: ModelContext, settings: AppSettings) async {
        guard settings.healthKitSyncEnabled, healthKit.canWrite else { return }
        _ = await export(record, context: context)
    }

    private enum ExportResult {
        case exported
        /// ヘルスケアに書き込めなかった
        case notWritten
        /// 書き出したことを端末に保存できなかった
        case notPersisted
        /// 書き出している間に、記録が消された
        case recordGone
    }

    /// 1 件をヘルスケアへ書き出し、その UUID を端末に保存する（保存しないと、次の起動で「未書き出し」に見え、
    /// 同じ記録をもう一度書き出してしまう。監査 F4424760821・F8bab58737b）。
    /// UUID を保存できなかったときは、書き出したサンプルを消して「未書き出し」に戻す。
    private static func export(_ record: BPRecord, context: ModelContext) async -> ExportResult {
        guard let uuid = try? await healthKit.save(
            systolic: record.systolic,
            diastolic: record.diastolic,
            pulse: record.pulse,
            date: record.measuredAt
        ) else { return .notWritten }

        // 待っている間に記録が消されたら、値に触らず（触るとアプリが終了することがある）、書いたサンプルを消す（監査 Fa6f7336076）。
        guard !record.isGone else {
            _ = try? await healthKit.delete(uuidString: uuid)
            return .recordGone
        }

        record.healthKitUUID = uuid
        if persist(context) { return .exported }

        // 消すこともできなければ UUID を持ったままにする（アプリを開いている間は二重に書き出さず、次の保存で端末に残る）。
        if (try? await healthKit.delete(uuidString: uuid)) != nil, !record.isGone {
            record.healthKitUUID = nil
        }
        return .notPersisted
    }

    /// 書き出しが済んでいない記録をまとめてヘルスケアへ送る。
    /// 1 件ごとに端末へ保存し、保存できなくなったらそこで止める（途中でアプリが終了しても、二重に書き出さない）。
    @discardableResult
    static func exportPendingToHealthKit(context: ModelContext, settings: AppSettings) async -> ExportSummary {
        let descriptor = FetchDescriptor<BPRecord>(
            predicate: #Predicate<BPRecord> { $0.healthKitUUID == nil },
            sortBy: [SortDescriptor(\.measuredAt)]
        )
        let pending = ((try? context.fetch(descriptor)) ?? []).filter { $0.source != .healthKit }
        guard healthKit.canWrite else { return ExportSummary(exported: 0, failed: pending.count) }

        var exported = 0
        var gone = 0
        for record in pending {
            // 書き出している間に、ほかのタブで消された記録は飛ばす（監査 Fa6f7336076）。
            guard !record.isGone else {
                gone += 1
                continue
            }
            let result = await export(record, context: context)
            if result == .exported { exported += 1 }
            if result == .recordGone { gone += 1 }
            if result == .notPersisted { break }
        }
        return ExportSummary(exported: exported, failed: pending.count - exported - gone)
    }

    /// ヘルスケアの血圧データを取り込む。すでに同じ内容がある場合は飛ばす。
    /// 端末に保存できなかったときは、取り込みを取り消して投げる（監査 F3033de5d1a）。
    static func importFromHealthKit(
        context: ModelContext,
        since startDate: Date,
        settings: AppSettings
    ) async throws -> ImportSummary {
        let readings = try await healthKit.importReadings(since: startDate)
        guard !readings.isEmpty else { return ImportSummary(imported: 0, skipped: 0) }

        // 読み出せないまま進めると、すべて「新しい記録」に見えて二重に取り込むので、失敗はそのまま投げる。
        let existing = try context.fetch(FetchDescriptor<BPRecord>())
        let existingUUIDs = Set(existing.compactMap(\.healthKitUUID))

        // 値ごとの測定日時。今回取り込んだぶんも加えていき、同じ測定が一度に 2 件来ても 1 件だけにする（監査 F7bff165187）。
        struct Pressure: Hashable {
            let systolic: Int
            let diastolic: Int
        }
        var knownDates: [Pressure: [Date]] = [:]
        for record in existing {
            knownDates[Pressure(systolic: record.systolic, diastolic: record.diastolic), default: []].append(record.measuredAt)
        }

        var imported: [BPRecord] = []
        var skipped = 0

        for reading in readings {
            let identifier = reading.id.uuidString
            if existingUUIDs.contains(identifier) {
                skipped += 1
                continue
            }
            // UUID が違っても、ほぼ同時刻で同じ値なら重複とみなす。
            let pressure = Pressure(systolic: reading.systolic, diastolic: reading.diastolic)
            let isDuplicate = knownDates[pressure, default: []].contains { abs($0.timeIntervalSince(reading.date)) < 60 }
            if isDuplicate {
                skipped += 1
                continue
            }

            let record = BPRecord(
                measuredAt: reading.date,
                systolic: reading.systolic,
                diastolic: reading.diastolic,
                pulse: reading.pulse,
                arm: settings.defaultArm,
                source: .healthKit,
                healthKitUUID: identifier
            )
            context.insert(record)
            imported.append(record)
            knownDates[pressure, default: []].append(reading.date)
        }

        guard persist(context) else {
            for record in imported {
                context.delete(record)
            }
            throw RecordServiceError.importNotSaved
        }
        return ImportSummary(imported: imported.count, skipped: skipped)
    }
}
