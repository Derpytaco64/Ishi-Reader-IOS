import ReadiumNavigator
import SwiftUI
import UIKit

/// Puts Readium's navigator into the SwiftUI hierarchy.
///
/// Thin on purpose. Everything that can fail or needs deciding happens in `ReaderViewModel`,
/// which hands a finished navigator here; this exists only because the navigator is a
/// `UIViewController` and SwiftUI needs it wrapped.
struct EPUBNavigatorView: UIViewControllerRepresentable {

    let navigator: EPUBNavigatorViewController

    func makeUIViewController(context: Context) -> ReaderHostController {
        ReaderHostController(navigator: navigator)
    }

    func updateUIViewController(_ controller: ReaderHostController, context: Context) {}
}

/// A parent view controller for the navigator.
///
/// It would work as a child of SwiftUI's own hosting controller with nothing in between, but the
/// toolkit's guide calls for a host and Phase 4 is why: custom text-selection menu items dispatch
/// through the responder chain to `@objc` methods on the controller *wrapping* the navigator, so
/// highlight and note actions need something here to land on. Introduced now rather than during
/// annotations so the view hierarchy does not change underneath that work.
final class ReaderHostController: UIViewController {

    private let navigator: EPUBNavigatorViewController

    init(navigator: EPUBNavigatorViewController) {
        self.navigator = navigator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ReaderHostController is never loaded from a nib")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)
    }
}
