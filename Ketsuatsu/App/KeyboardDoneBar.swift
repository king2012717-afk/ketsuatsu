#if os(iOS)
import UIKit

/// キーボードの上に「完了」ボタンを出す。押すとキーボードを閉じる（入れた文字は消さない）。
///
/// 数字のキーボードには改行キーが無く、長文の欄では改行キーが改行になるので、閉じる手段をいつも置く。
/// 画面ごとに `.toolbar` を付けると、出なかったり二重に出たりするため、アプリ全体で1か所にまとめる。
/// アプリの起動時に1回だけ `start()` を呼ぶ。確認の小さな画面（アラート）の欄には付けない。
@MainActor
final class KeyboardDoneBar: NSObject {
    static let shared = KeyboardDoneBar()

    private var isStarted = false
    /// 自分のバー（前後の欄へ移るボタン付き）を持つ画面が開いている数。あるときは重ねて付けない。
    var screensWithOwnBar = 0

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBeginEditing(_:)),
                           name: UITextField.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(didBeginEditing(_:)),
                           name: UITextView.textDidBeginEditingNotification, object: nil)
    }

    @objc private func didBeginEditing(_ notification: Notification) {
        guard screensWithOwnBar == 0 else { return }
        if let field = notification.object as? UITextField {
            guard needsBar(field, current: field.inputAccessoryView) else { return }
            field.inputAccessoryView = makeBar()
            field.reloadInputViews()
        } else if let view = notification.object as? UITextView {
            guard needsBar(view, current: view.inputAccessoryView) else { return }
            view.inputAccessoryView = makeBar()
            view.reloadInputViews()
        }
    }

    /// すでにバーが付いている欄と、アラートの中の欄には付けない。
    private func needsBar(_ input: UIView, current: UIView?) -> Bool {
        if current is UIToolbar { return false }
        var responder: UIResponder? = input
        while let next = responder {
            if next is UIAlertController { return false }
            responder = next.next
        }
        return true
    }

    private func makeBar() -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.autoresizingMask = .flexibleWidth
        let done = UIBarButtonItem(title: "完了", style: .plain,
                                   target: self, action: #selector(closeKeyboard))
        done.accessibilityLabel = "キーボードを閉じる"
        bar.items = [UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), done]
        return bar
    }

    @objc private func closeKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
#endif
