import Foundation

/// 入力途中の測定値。新規作成・編集・写真からの読み取りで共通して使う。
struct BPDraft: Equatable {
    var measuredAt: Date = Date()
    var systolic: Int?
    var diastolic: Int?
    var pulse: Int?
    var slot: MeasurementSlot = MeasurementSlot.inferred(from: Date())
    var arm: MeasurementArm = .unspecified
    var note: String = ""
    var tookMedication: Bool = false
    var source: RecordSource = .manual
    var photoData: Data?
    /// 測定日時に写真の撮影日時を使っているか（画面での説明に使う）。
    var usesPhotoCaptureDate = false

    /// 保存できる状態かどうか。
    var isValid: Bool {
        guard let systolic, let diastolic, isPulseValid else { return false }
        return BPValueRange.isPlausible(systolic: systolic, diastolic: diastolic)
    }

    /// 脈拍は空欄でもよい。入れたときは、あり得る範囲かを確かめる（監査 Fb3e2abf3a9）。
    private var isPulseValid: Bool { pulse.map { BPValueRange.pulse.contains($0) } ?? true }

    var validationMessage: String? {
        guard let systolic else { return "収縮期（上）を入力してください。" }
        guard let diastolic else { return "拡張期（下）を入力してください。" }
        guard BPValueRange.systolic.contains(systolic) else { return "収縮期の値を確認してください。" }
        guard BPValueRange.diastolic.contains(diastolic) else { return "拡張期の値を確認してください。" }
        guard systolic > diastolic else { return "収縮期は拡張期より大きい値を入力してください。" }
        guard isPulseValid else { return "脈拍の値を確認してください。" }
        return nil
    }

    init(measuredAt: Date = Date(), arm: MeasurementArm = .unspecified) {
        self.measuredAt = measuredAt
        self.slot = MeasurementSlot.inferred(from: measuredAt)
        self.arm = arm
    }

    /// 既存の記録を編集するための下書きを作る。
    init(record: BPRecord) {
        measuredAt = record.measuredAt
        systolic = record.systolic
        diastolic = record.diastolic
        pulse = record.pulse
        slot = record.slot
        arm = record.arm
        note = record.note
        tookMedication = record.tookMedication
        source = record.source
        photoData = record.photoData
    }

    /// 写真の読み取り結果から下書きを作る。
    ///
    /// `capturedAt` に写真の撮影日時を渡すと、それを測定日時として使う。
    /// あとから写真を選んで記録する場合でも、実際に測った時刻で残せるようにするため。
    init(
        parseResult: BPParseResult,
        photoData: Data?,
        capturedAt: Date? = nil,
        arm: MeasurementArm = .unspecified
    ) {
        let measuredAt = capturedAt ?? Date()
        self.measuredAt = measuredAt
        self.slot = MeasurementSlot.inferred(from: measuredAt)
        self.arm = arm
        self.systolic = parseResult.systolic
        self.diastolic = parseResult.diastolic
        self.pulse = parseResult.pulse
        self.source = .photo
        self.photoData = photoData
        self.usesPhotoCaptureDate = capturedAt != nil
    }
}
