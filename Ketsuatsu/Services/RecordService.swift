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

    /// ヘルスケアへの書き出しと削除。テストで差し替えられる。
    static var healthKit: HealthKitWriting = HealthKitService.shared

    /// 変更を端末に保存する処理。テストで保存の失敗を再現するために差し替えられる。
    static var saveContext: (ModelContext) throws -> Void = { try $0.save() }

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
    ///   `persisted` が false でも記録は一覧に表示されるが、アプリを終了すると消えることがある。
    @discardableResult
    static func create(
        from draft: BPDraft,
        reading: BPParseResult? = nil,
        context: ModelContext,
        settings: AppSettings
    ) async -> (record: BPRecord, persisted: Bool)? {
        guard let result = await insert(draft, context: context, settings: settings) else { return nil }
        if result.persisted {
            if draft.source == .photo {
                logPhotoReadingSaved(result.record, reading: reading, method: .photo)
            }
            logEntryCompleted(method: draft.source == .photo ? .photo : .manual, persistedCount: 1)
        }
        return result
    }

    /// 写真のまとめて記録で、選ばれた記録を順に保存し、永続保存できた件数を返す。
    /// 完了のイベントは 1 回のまとめて記録につき 1 回だけ送る（件数は record_count）。
    /// 読み取りが合っていたかのイベントは、保存できた写真 1 枚ごとに送る。
    @discardableResult
    static func createBatch(
        from entries: [(draft: BPDraft, reading: BPParseResult?)],
        context: ModelContext,
        settings: AppSettings
    ) async -> Int {
        var persistedCount = 0
        for entry in entries {
            if let result = await insert(entry.draft, context: context, settings: settings), result.persisted {
                persistedCount += 1
                logPhotoReadingSaved(result.record, reading: entry.reading, method: .photoBatch)
            }
        }
        if persistedCount > 0 {
            logEntryCompleted(method: .photoBatch, persistedCount: persistedCount)
        }
        return persistedCount
    }

    /// 記録を追加して保存する。`persisted` は `context.save()` が成功したかどうか。
    /// 失敗してもコンテキストには残る（従来どおり画面には表示され、自動保存の対象になる）。
    private static func insert(
        _ draft: BPDraft,
        context: ModelContext,
        settings: AppSettings
    ) async -> (record: BPRecord, persisted: Bool)? {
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

        let persisted = persist(context)

        // ヘルスケアへ書き出したら、その UUID も端末に保存する（保存しないと、次の起動で「未書き出し」に見え、
        // 「ヘルスケアへ書き出す」で同じ記録をもう一度書き出してしまう。監査 F4424760821）。
        if await syncToHealthKitIfNeeded(record, settings: settings) {
            _ = persist(context)
        }
        return (record, persisted)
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
    private static func logPhotoReadingSaved(_ record: BPRecord, reading: BPParseResult?, method: AppAnalytics.EntryMethod) {
        let outcome = PhotoReadingOutcome(
            result: reading,
            systolic: record.systolic,
            diastolic: record.diastolic,
            pulse: record.pulse
        )
        AppAnalytics.photoReadingSaved(outcome, method: method)
    }

    /// 保存に成功した記録について、完了イベントと 3 件目の到達イベントを送る。
    /// 送るのは記録方法と件数だけで、血圧値・脈拍・メモなどの内容は含めない。
    private static func logEntryCompleted(method: AppAnalytics.EntryMethod, persistedCount: Int) {
        AppAnalytics.entryCompleted(method, recordCount: persistedCount)
        let tracker = EntryMilestoneTracker()
        if tracker.addCompletedEntries(persistedCount) {
            AppAnalytics.thirdEntryCompleted()
        }
        // 記録が 5 件たまった後で、iOS 標準の評価画面をお願いする（ReviewPromptPolicy の条件つき）。
        ReviewPrompter.requestIfAppropriate(completedEntries: tracker.completedEntries)
    }

    /// 記録を書き換えて保存する。
    /// - Returns: 端末に保存できたか。false のときは、画面に「変更を保存できませんでした」と出す。
    @discardableResult
    static func update(_ record: BPRecord, with draft: BPDraft, context: ModelContext, settings: AppSettings) async -> Bool {
        guard let systolic = draft.systolic, let diastolic = draft.diastolic else { return false }

        record.measuredAt = draft.measuredAt
        record.systolic = systolic
        record.diastolic = diastolic
        record.pulse = draft.pulse
        record.slot = draft.slot
        record.arm = draft.arm
        record.note = draft.note
        record.tookMedication = draft.tookMedication
        record.photoData = settings.savePhotoWithRecord ? draft.photoData : nil
        record.touch()
        let saved = persist(context)

        // ヘルスケア側は更新できないので、書き出し済みなら消して書き直す。
        // 消せなかったときは UUID を残し、書き直しもしない（古いサンプルが残ったまま新しいサンプルを足すと、
        // ヘルスケアに同じ測定が 2 件並ぶ。監査 F81ae12118e）。次に編集したときに、もう一度消してから書き直す。
        var healthKitChanged = false
        if let uuid = record.healthKitUUID {
            do {
                try await healthKit.delete(uuidString: uuid)
                record.healthKitUUID = nil
                healthKitChanged = true
                await syncToHealthKitIfNeeded(record, settings: settings)
            } catch {
                #if DEBUG
                print("RecordService: ヘルスケアの古いサンプルを消せなかったため、書き直しを見送りました: \(error)")
                #endif
            }
        } else {
            healthKitChanged = await syncToHealthKitIfNeeded(record, settings: settings)
        }
        guard healthKitChanged else { return saved }
        // ヘルスケアの UUID を書き換えたぶんも保存する。最後の保存の結果が、端末に残っている状態。
        return persist(context) && saved
    }

    /// 記録を 1 件削除する。
    /// - Returns: 削除を端末に保存できたか。false のときは、画面に「削除を保存できませんでした」と出す。
    @discardableResult
    static func delete(_ record: BPRecord, context: ModelContext) async -> Bool {
        if let uuid = record.healthKitUUID {
            try? await healthKit.delete(uuidString: uuid)
        }
        context.delete(record)
        return persist(context)
    }

    /// すべての記録を削除する。
    /// - Returns: 削除を端末に保存できたか（記録を読み出せなかったときも false）。
    @discardableResult
    static func deleteAll(context: ModelContext) async -> Bool {
        let descriptor = FetchDescriptor<BPRecord>()
        guard let records = try? context.fetch(descriptor) else { return false }
        for record in records {
            if let uuid = record.healthKitUUID {
                try? await healthKit.delete(uuidString: uuid)
            }
            context.delete(record)
        }
        return persist(context)
    }

    // MARK: - ヘルスケア

    /// 設定でヘルスケア連携が有効なら書き出し、UUID を記録に入れる。
    /// - Returns: 書き出して UUID を入れたか（入れたら呼び出し側で保存する）。
    @discardableResult
    private static func syncToHealthKitIfNeeded(_ record: BPRecord, settings: AppSettings) async -> Bool {
        guard settings.healthKitSyncEnabled, healthKit.canWrite else { return false }
        guard let uuid = try? await healthKit.save(
            systolic: record.systolic,
            diastolic: record.diastolic,
            pulse: record.pulse,
            date: record.measuredAt
        ) else { return false }
        record.healthKitUUID = uuid
        return true
    }

    /// 書き出しが済んでいない記録をまとめてヘルスケアへ送る。
    @discardableResult
    static func exportPendingToHealthKit(context: ModelContext, settings: AppSettings) async -> Int {
        guard healthKit.canWrite else { return 0 }
        let descriptor = FetchDescriptor<BPRecord>(
            predicate: #Predicate<BPRecord> { $0.healthKitUUID == nil },
            sortBy: [SortDescriptor(\.measuredAt)]
        )
        guard let records = try? context.fetch(descriptor) else { return 0 }

        var exported = 0
        for record in records where record.source != .healthKit {
            if let uuid = try? await healthKit.save(
                systolic: record.systolic,
                diastolic: record.diastolic,
                pulse: record.pulse,
                date: record.measuredAt
            ) {
                record.healthKitUUID = uuid
                exported += 1
            }
        }
        try? context.save()
        return exported
    }

    /// ヘルスケアの血圧データを取り込む。すでに同じ内容がある場合は飛ばす。
    static func importFromHealthKit(
        context: ModelContext,
        since startDate: Date,
        settings: AppSettings
    ) async throws -> ImportSummary {
        let readings = try await HealthKitService.shared.importReadings(since: startDate)
        guard !readings.isEmpty else { return ImportSummary(imported: 0, skipped: 0) }

        let existing = (try? context.fetch(FetchDescriptor<BPRecord>())) ?? []
        let existingUUIDs = Set(existing.compactMap(\.healthKitUUID))

        var imported = 0
        var skipped = 0

        for reading in readings {
            let identifier = reading.id.uuidString
            if existingUUIDs.contains(identifier) {
                skipped += 1
                continue
            }
            // UUID が違っても、ほぼ同時刻で同じ値なら重複とみなす。
            let isDuplicate = existing.contains { record in
                abs(record.measuredAt.timeIntervalSince(reading.date)) < 60
                    && record.systolic == reading.systolic
                    && record.diastolic == reading.diastolic
            }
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
            imported += 1
        }

        try? context.save()
        return ImportSummary(imported: imported, skipped: skipped)
    }
}
