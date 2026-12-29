import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// This recognizer observes a touch and immediately fails recognition.
// Tabs, scrolling, keyboard handling and buttons retain their normal gestures.
@MainActor private final class TouchObserver: UIGestureRecognizer {
    var onTouch: (() -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch?()
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}

@MainActor struct InteractionObserver: UIViewRepresentable {
    let onTouch: () -> Void

    final class Attachment: UIView {
        private let observer = TouchObserver(target: nil, action: nil)

        init(onTouch: @escaping () -> Void) {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            observer.cancelsTouchesInView = false
            observer.delaysTouchesBegan = false
            observer.delaysTouchesEnded = false
            observer.onTouch = onTouch
        }

        required init?(coder: NSCoder) { return nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(observer)
        }

        func update(onTouch: @escaping () -> Void) {
            observer.onTouch = onTouch
        }

        func detach() {
            observer.view?.removeGestureRecognizer(observer)
        }
    }

    func makeUIView(context: Context) -> Attachment {
        Attachment(onTouch: onTouch)
    }

    func updateUIView(_ uiView: Attachment, context: Context) {
        uiView.update(onTouch: onTouch)
    }

    static func dismantleUIView(_ uiView: Attachment, coordinator: ()) {
        uiView.detach()
    }
}
