import SwiftUI
import UIKit

struct EmptyStateView: View {
    let title: String
    let systemImage: String
    var detail: String? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 42, weight: .light))
                .foregroundColor(.secondary)
            Text(title)
                .font(.headline)
                .foregroundColor(.secondary)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The wait surface TrollStore uses: a system `UIAlertController` with a system
/// `UIActivityIndicatorView` in it. This is a real system alert, not a drawn card,
/// so it reads as one of the OS's own progress dialogs. Bound to a `Bool`: while
/// true the alert is presented, when it flips false the alert dismisses itself.
struct SystemWaitAlert: UIViewControllerRepresentable {
    let isPresented: Binding<Bool>
    let text: String

    func makeUIViewController(context: Context) -> Presenter {
        Presenter()
    }

    func updateUIViewController(_ controller: Presenter, context: Context) {
        controller.update(isPresented: isPresented.wrappedValue, text: text)
    }

    static func dismantleUIViewController(_ controller: Presenter, coordinator: Void) {
        controller.invalidate()
    }

    final class Presenter: UIViewController {
        private var shouldShow = false
        private var text = ""
        private var alert: UIAlertController?
        private var transitioning = false
        private var invalidated = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            synchronize()
        }

        func update(isPresented: Bool, text: String) {
            shouldShow = isPresented
            self.text = text
            synchronize()
        }

        func invalidate() {
            invalidated = true
            shouldShow = false
            synchronize()
        }

        private func synchronize() {
            alert?.title = text
            // A fast request may finish while UIKit is still presenting. Keep
            // the latest state and reconcile it when that transition completes.
            guard !transitioning else { return }

            if !shouldShow || invalidated {
                dismissAlert()
                return
            }
            if let alert, alert.presentingViewController != nil { return }
            guard let host = presentationHost() else { return }

            let next = makeAlert()
            alert = next
            transitioning = true
            host.present(next, animated: true) { [weak self, weak next] in
                guard let self else {
                    // SwiftUI can remove the presenter during the animation.
                    next?.dismiss(animated: false)
                    return
                }
                self.transitioning = false
                self.synchronize()
            }
        }

        private func dismissAlert() {
            guard let current = alert else { return }
            guard current.presentingViewController != nil else {
                alert = nil
                return
            }
            transitioning = true
            // UIKit may forward presentation to an ancestor. Dismiss the alert
            // itself, never the empty representable controller or another sheet.
            current.dismiss(animated: false) { [weak self] in
                self?.alert = nil
                self?.transitioning = false
                self?.synchronize()
            }
        }

        private func presentationHost() -> UIViewController? {
            guard viewIfLoaded?.window != nil else { return nil }
            var host: UIViewController = self
            while let parent = host.parent { host = parent }
            while let presented = host.presentedViewController { host = presented }
            if host.isBeingPresented || host.isBeingDismissed {
                host.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.synchronize()
                }
                return nil
            }
            return host
        }

        private func makeAlert() -> UIAlertController {
            // Reserve the native message area for the spinner so it cannot
            // overlap a one-line title or a title that wraps with Dynamic Type.
            let alert = UIAlertController(title: text, message: "\n\n", preferredStyle: .alert)
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.translatesAutoresizingMaskIntoConstraints = false
            spinner.startAnimating()
            alert.view.addSubview(spinner)
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: alert.view.centerXAnchor),
                spinner.bottomAnchor.constraint(equalTo: alert.view.bottomAnchor, constant: -20)
            ])
            return alert
        }
    }
}

/// Shares a file through the system sheet. Wrapped because SwiftUI has no
/// native equivalent that covers iOS 15.
struct ActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
