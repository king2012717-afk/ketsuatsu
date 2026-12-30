import Foundation

/// 記録を端末に保存できなかったときに出す文面。
///
/// 保存に失敗したら `RecordService` が変更を取り消すので、記録は元のまま、入力した内容は画面に残っている。
/// そのことと、まず確かめること（空き容量）を伝える。
enum SaveFailureMessage: Equatable, Identifiable {
    /// 新しい記録（手入力・写真 1 枚）
    case create
    /// 記録の編集
    case edit
    /// 記録 1 件の削除
    case delete
    /// すべての記録の削除
    case deleteAll
    /// 記録は削除できたが、ヘルスケアに書き出したぶんを消せなかった
    case healthKitSampleRemains
    /// まとめて記録で、保存できなかった件数
    case batch(unsavedCount: Int)

    var id: String { title + message }

    /// 知らせ（アラート）が閉じる動きを待つ時間。閉じきる前に次の知らせを出すと、SwiftUI は何も出さない。
    static let alertDismissalDelay = Duration.milliseconds(600)

    var title: String {
        switch self {
        case .create, .batch: return "記録を保存できませんでした"
        case .edit: return "変更を保存できませんでした"
        case .delete, .deleteAll: return "削除を保存できませんでした"
        case .healthKitSampleRemains: return "ヘルスケアの記録が残っています"
        }
    }

    var message: String {
        let advice = "iPhone の空き容量を確認してから、もう一度お試しください。"
        switch self {
        case .create:
            return "記録はまだ保存されていません。入力した内容はこの画面に残っています。" + advice
        case .edit:
            return "記録は変更前のままです。入力した内容はこの画面に残っています。" + advice
        case .delete:
            return "記録は削除されずに残っています。" + advice
        case .deleteAll:
            return "記録は 1 件も削除されずに残っています。" + advice
        case .healthKitSampleRemains:
            return "このアプリの記録は削除しましたが、ヘルスケアに書き出した記録の一部またはすべてを削除できませんでした。必要なときは「ヘルスケア」App から削除してください。"
        case .batch(let unsavedCount):
            return "\(unsavedCount) 件を端末に保存できませんでした。保存できなかった記録は、選んだままこの画面に残っています。" + advice
        }
    }
}

extension RecordService.DeleteOutcome {
    /// 削除のあとに知らせること（何も問題がなければ nil）。
    func failureMessage(notSaved: SaveFailureMessage) -> SaveFailureMessage? {
        switch self {
        case .deleted: return nil
        case .healthKitSampleRemains: return .healthKitSampleRemains
        case .notSaved: return notSaved
        }
    }
}
