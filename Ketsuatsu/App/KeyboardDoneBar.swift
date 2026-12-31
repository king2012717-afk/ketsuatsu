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
    /// いま入力中の欄（バーを付けたものだけ）
    private weak var activeInput: UIResponder?

    /// 数字の欄が並ぶ画面で、前後の欄へ移る仕組み。あるあいだ、数字の欄のバーに上下の矢印も出す。
    struct FieldMover {
        let owner: UUID
        /// その向き（-1 は前、1 は次）に移れる欄があるか
        let canMove: @MainActor (Int) -> Bool
        let move: @MainActor (Int) -> Void
    }
    private var fieldMover: FieldMover?

    func setFieldMover(_ mover: FieldMover) {
        fieldMover = mover
    }

    /// 付けた画面のものだけを外す（次の画面が先に付けていたら触らない）。
    func removeFieldMover(owner: UUID) {
        if fieldMover?.owner == owner { fieldMover = nil }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBeginEditing(_:)),
                           name: UITextField.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(didBeginEditing(_:)),
                           name: UITextView.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardDidShow),
                           name: UIResponder.keyboardDidShowNotification, object: nil)
    }

    @objc private func didBeginEditing(_ notification: Notification) {
        if let field = notification.object as? UITextField {
            guard needsBar(field, current: field.inputAccessoryView) else { return }
            field.inputAccessoryView = makeBar(for: field)
            field.reloadInputViews()
            activeInput = field
        } else if let view = notification.object as? UITextView {
            guard needsBar(view, current: view.inputAccessoryView) else { return }
            view.inputAccessoryView = makeBar()
            view.reloadInputViews()
            activeInput = view
        }
    }

    /// 画面が開く動きの途中で入力が始まると、付けたバーが出ないことがある。
    /// キーボードが出きったときに見えていなければ、1回だけ付け直す。
    @objc private func keyboardDidShow() {
        guard let input = activeInput, input.isFirstResponder else { return }
        activeInput = nil
        guard input.inputAccessoryView?.window == nil else { return }
        if let field = input as? UITextField {
            field.inputAccessoryView = makeBar(for: field)
        } else if let view = input as? UITextView {
            view.inputAccessoryView = makeBar()
        }
        input.reloadInputViews()
    }

    /// すでにバーが付いている欄と、アラートの中の欄には付けない。
    private func needsBar(_ input: UIView, current: UIView?) -> Bool {
        // 数字の欄は、入るたびに矢印の押せる・押せないを合わせて作り直す
        if current is UIToolbar, !(fieldMover != nil && (input as? UITextField)?.keyboardType == .numberPad) { return false }
        var responder: UIResponder? = input
        while let next = responder {
            if next is UIAlertController { return false }
            responder = next.next
        }
        return true
    }

    private func makeBar(for field: UITextField? = nil) -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.autoresizingMask = .flexibleWidth
        let done = UIBarButtonItem(title: "完了", style: .plain,
                                   target: self, action: #selector(closeKeyboard))
        done.accessibilityLabel = "キーボードを閉じる"
        var items = [UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), done]
        if let mover = fieldMover, field?.keyboardType == .numberPad {
            let previous = UIBarButtonItem(image: UIImage(systemName: "chevron.up"), style: .plain,
                                           target: self, action: #selector(moveToPreviousField))
            previous.accessibilityLabel = "前の欄へ"
            let next = UIBarButtonItem(image: UIImage(systemName: "chevron.down"), style: .plain,
                                       target: self, action: #selector(moveToNextField))
            next.accessibilityLabel = "次の欄へ"
            items = [previous, next] + items
            // どの欄に入ったかが画面の側に伝わってから合わせる
            DispatchQueue.main.async {
                previous.isEnabled = mover.canMove(-1)
                next.isEnabled = mover.canMove(1)
            }
        }
        bar.items = items
        return bar
    }

    @objc private func moveToPreviousField() {
        fieldMover?.move(-1)
    }

    @objc private func moveToNextField() {
        fieldMover?.move(1)
    }

    @objc private func closeKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
#endif
