import Foundation

/// 記録を端末に保存できなかったときに出す文面。
///
/// 保存に失敗しても、アプリを開いている間は画面上の変更が残って見える（あとで自動的に保存されることもある）。
/// ただしアプリを終了すると消えたり元に戻ったりすることがあるので、そのことと、まず確かめること（空き容量）を伝える。
enum SaveFailureMessage: Equatable, Identifiable {
    /// 新しい記録（手入力・写真 1 枚）
    case create
    /// 記録の編集
    case edit
    /// 記録 1 件の削除
    case delete
    /// すべての記録の削除
    case deleteAll
    /// まとめて記録で、保存できなかった件数
    case batch(unsavedCount: Int)

    var id: String { title + message }

    var title: String {
        switch self {
        case .create, .batch: return "記録を保存できませんでした"
        case .edit: return "変更を保存できませんでした"
        case .delete, .deleteAll: return "削除を保存できませんでした"
        }
    }

    var message: String {
        let advice = "iPhone の空き容量を確認してください。"
        switch self {
        case .create:
            return "この記録は履歴に表示されますが、アプリを終了すると消えることがあります。" + advice
        case .edit:
            return "変更した内容は表示されていますが、アプリを終了すると元に戻ることがあります。" + advice
        case .delete:
            return "記録は一覧から消えていますが、アプリを終了すると元に戻ることがあります。" + advice
        case .deleteAll:
            return "記録は一覧から消えていますが、アプリを終了すると一部またはすべてが元に戻ることがあります。" + advice
        case .batch(let unsavedCount):
            return "\(unsavedCount) 件を端末に保存できませんでした。これらの記録は履歴に表示されますが、アプリを終了すると消えることがあります。" + advice
        }
    }
}
