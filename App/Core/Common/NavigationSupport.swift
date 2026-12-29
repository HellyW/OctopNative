import SwiftUI
import UIKit

/// Sets the enclosing navigation item's back-button display mode to
/// minimal (chevron only, no previous-title text) so pushed pages
/// with a custom identity header don't show "会话" next to the
/// chevron. SwiftUI has no direct API for this on iOS 17; the
/// system back button itself stays, keeping edge-swipe pop alive.
struct MinimalBackButton: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isHidden = true
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        DispatchQueue.main.async {
            controller.navigationController?.topViewController?
                .navigationItem.backButtonDisplayMode = .minimal
            controller.parent?.navigationItem.backButtonDisplayMode = .minimal
        }
    }
}

extension View {
    func minimalBackButtonTitle() -> some View {
        background(MinimalBackButton().frame(width: 0, height: 0))
    }
}
