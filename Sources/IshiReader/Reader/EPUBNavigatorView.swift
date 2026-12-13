import ReadiumNavigator
import ReadiumShared
import SwiftUI
import UIKit

/// Puts Readium's navigator into the SwiftUI hierarchy.
///
/// Thin on purpose. Everything that can fail or needs deciding happens in `ReaderViewModel`,
/// which hands a finished navigator here; this exists only because the navigator is a
/// `UIViewController` and SwiftUI needs it wrapped.
struct EPUBNavigatorView: UIViewControllerRepresentable {

    let navigator: EPUBNavigatorViewController

    /// Called with the whole `Selection` rather than its locator, because the colour card is
    /// anchored to the selection's on-screen rect -- the website's `SelectionPopover` appears at
    /// the selection, and a card in the middle of the screen would be a different affordance.
    var onHighlight: (Selection) -> Void = { _ in }

    var onBookmark: (Locator) -> Void = { _ in }

    /// Takes the selection too: the note editor shows the passage the note is about, which is the
    /// one thing the reader cannot see while a sheet is covering the book.
    var onNote: (Selection) -> Void = { _ in }

    func makeUIViewController(context: Context) -> ReaderHostController {
        ReaderHostController(
            navigator: navigator,
            onHighlight: onHighlight,
            onBookmark: onBookmark,
            onNote: onNote
        )
    }

    /// The closures are rebuilt on every render, each capturing the current model, so the host has
    /// to be handed the new ones -- keeping the originals would pin it to the first render's
    /// capture.
    func updateUIViewController(_ controller: ReaderHostController, context: Context) {
        controller.onHighlight = onHighlight
        controller.onBookmark = onBookmark
        controller.onNote = onNote
    }
}

/// The reader's own items in the text-selection menu.
///
/// **Additive, where Android's are a replacement.** `AnnotationSelectionActionModeCallback`
/// replaces the web view's action mode wholesale, which is why it has to re-add a "Copy" item of
/// its own. The toolkit's iOS hook works the other way: a custom `EditingAction` is inserted into
/// the system edit menu and dispatched through the responder chain, so Copy, Look Up, Translate
/// and Share stay exactly as iOS draws them and only these three are ours. They appear first --
/// `EditingActionsController.buildMenu` inserts custom items `atStartOfMenu: .standardEdit`.
///
/// Their order is Android's: Highlight, Note, Bookmark.
enum ReaderSelectionActions {

    static var all: [EditingAction] {
        EditingAction.defaultActions + [
            EditingAction(title: "Highlight", action: #selector(ReaderHostController.ishiHighlight(_:))),
            EditingAction(title: "Note", action: #selector(ReaderHostController.ishiNote(_:))),
            EditingAction(title: "Bookmark", action: #selector(ReaderHostController.ishiBookmark(_:))),
        ]
    }
}

/// A parent view controller for the navigator.
///
/// It would work as a child of SwiftUI's own hosting controller with nothing in between, but the
/// toolkit's guide calls for a host and Phase 4 is why: custom text-selection menu items dispatch
/// through the responder chain to `@objc` methods on the controller *wrapping* the navigator, so
/// highlight and note actions need something here to land on. Introduced in 3c rather than during
/// annotations so the view hierarchy did not change underneath that work.
final class ReaderHostController: UIViewController {

    private let navigator: EPUBNavigatorViewController

    var onHighlight: (Selection) -> Void
    var onBookmark: (Locator) -> Void
    var onNote: (Selection) -> Void

    init(
        navigator: EPUBNavigatorViewController,
        onHighlight: @escaping (Selection) -> Void = { _ in },
        onBookmark: @escaping (Locator) -> Void = { _ in },
        onNote: @escaping (Selection) -> Void = { _ in }
    ) {
        self.navigator = navigator
        self.onHighlight = onHighlight
        self.onBookmark = onBookmark
        self.onNote = onNote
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

    // MARK: - Selection actions

    /// Read before the selection is cleared, because the rect the card is anchored to goes with
    /// it. Cleared at all because a highlight now covers the passage, and leaving the system's
    /// blue selection on top of it reads as two overlapping states.
    @objc func ishiHighlight(_ sender: Any?) {
        guard let selection = navigator.currentSelection else { return }
        navigator.clearSelection()
        onHighlight(selection)
    }

    @objc func ishiBookmark(_ sender: Any?) {
        guard let selection = navigator.currentSelection else { return }
        navigator.clearSelection()
        onBookmark(selection.locator)
    }

    @objc func ishiNote(_ sender: Any?) {
        guard let selection = navigator.currentSelection else { return }
        navigator.clearSelection()
        onNote(selection)
    }
}
