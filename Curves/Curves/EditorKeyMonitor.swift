import AppKit
import Observation
import PhotoCatalog
import SwiftUI

/// Two editor keyboard behaviors that don't fit SwiftUI's focus-based `.onKeyPress` — neither the
/// hovered filmstrip thumbnail nor the last-dragged slider ever holds keyboard focus — so both run
/// off one app-local `keyDown` monitor instead (`EditorKeyMonitor.installIfNeeded()`):
///
/// - **Filmstrip hover culling** (`FilmstripHover`): while the pointer is over a thumbnail in the
///   editor's filmstrip, the grid's culling keys act on *that* photo — 0–5 rate, P pick, R/X
///   reject, U unflag.
/// - **Arrow-key nudging** (`ControlNudge`): after you drag (or click) a slider, fader, knob, or
///   color wheel, the arrow keys keep nudging it — 1% of its range per press, ⇧ for 10%, ⌥ for
///   0.1%. It stays the target until you touch a different control or it leaves the screen.
///
/// Both stand down whenever a text field is being typed in, and neither touches keys with ⌘ or ⌃
/// held, so menu shortcuts and the clipboard/slot shortcuts (`EditClipboardShortcuts`) still win.
@MainActor
enum EditorKeyMonitor {
    private static var monitor: Any?

    static func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }
    }

    /// `true` when the event was consumed.
    private static func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.isDisjoint(with: [.command, .control]) else { return false }
        if NSApp.keyWindow?.firstResponder is NSText { return false }

        if let direction = arrowDirection(event.keyCode) {
            let scale = modifiers.contains(.shift) ? 10 : modifiers.contains(.option) ? 0.1 : 1
            return ControlNudge.shared.nudge(dx: direction.dx, dy: direction.dy, scale: scale, in: event.window)
        }
        if event.keyCode == 53 { // Escape — drop the nudge target, but let Escape keep its meaning.
            ControlNudge.shared.clear()
            return false
        }
        // Only when the pointer is over the window receiving the key — a culling key typed in
        // Settings shouldn't rate the photo under the pointer in the editor window behind it.
        guard modifiers.isDisjoint(with: [.option, .shift]), let window = event.window,
              NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber,
              let characters = event.charactersIgnoringModifiers?.lowercased() else { return false }
        return FilmstripHover.shared.handle(characters)
    }

    private static func arrowDirection(_ keyCode: UInt16) -> (dx: Int, dy: Int)? {
        switch keyCode {
        case 123: return (-1, 0)
        case 124: return (1, 0)
        case 125: return (0, 1)
        case 126: return (0, -1)
        default: return nil
        }
    }
}

// MARK: - Filmstrip hover culling

/// Which filmstrip thumbnail is under the pointer right now — set/cleared by `FilmstripThumbnail`'s
/// `.onHover`. Deliberately not `@Observable`: nothing renders from it, it's only read when a key
/// arrives, so hovering across the strip never invalidates any view.
@MainActor
final class FilmstripHover {
    static let shared = FilmstripHover()
    private weak var hovered: PhotoAsset?

    func setHovering(_ asset: PhotoAsset, _ isHovering: Bool) {
        EditorKeyMonitor.installIfNeeded()
        if isHovering {
            hovered = asset
        } else if hovered === asset {
            hovered = nil
        }
    }

    /// Same keys and toggle behavior as the grid (`CullingGridView.handleKeyPress`), plus X for
    /// reject (Lightroom's key for it).
    func handle(_ characters: String) -> Bool {
        guard let asset = hovered else { return false }
        if let rating = Int(characters), (0...5).contains(rating) {
            asset.rating = rating
        } else {
            switch characters {
            case "p": asset.flag = asset.flag == .pick ? .none : .pick
            case "r", "x": asset.flag = asset.flag == .reject ? .none : .reject
            case "u": asset.flag = .none
            default: return false
            }
        }
        persistSidecars(for: asset)
        return true
    }
}

// MARK: - Arrow-key nudging

/// The control the arrow keys currently nudge — whichever one was dragged or clicked last. Each
/// control owns a stable `UUID` (`@State`), claims the target on mouse-down (`activate`), and
/// re-hands its *current* handler on every body pass while it's the target (`refresh`) — its
/// binding is rebuilt whenever its parent re-renders (e.g. a different stage gets selected), and a
/// handler captured once at mouse-down would keep writing to whatever stage was selected back then.
/// `activeID` is observed so the targeted control can draw its focus ring.
@MainActor
@Observable
final class ControlNudge {
    static let shared = ControlNudge()

    /// `(dx, dy, scale)` — dx/dy are ±1 per arrow (screen axes: right = +x, down = +y), `scale`
    /// multiplies the control's base step (⇧ = 10, ⌥ = 0.1).
    typealias Handler = (_ dx: Int, _ dy: Int, _ scale: Double) -> Void

    private(set) var activeID: UUID?
    @ObservationIgnored private var handler: Handler?
    /// The window the target control lives in — the key window at mouse-down, since a click makes
    /// its window key. Arrows typed into any other window (Settings) are left alone.
    @ObservationIgnored private weak var window: NSWindow?

    func activate(_ id: UUID, handler: @escaping Handler) {
        EditorKeyMonitor.installIfNeeded()
        if activeID != id { activeID = id }
        self.handler = handler
        window = NSApp.keyWindow
    }

    func refresh(_ id: UUID, handler: @escaping Handler) {
        if activeID == id { self.handler = handler }
    }

    func deactivate(_ id: UUID) {
        guard activeID == id else { return }
        clear()
    }

    func clear() {
        activeID = nil
        handler = nil
        window = nil
    }

    func nudge(dx: Int, dy: Int, scale: Double, in eventWindow: NSWindow?) -> Bool {
        guard let handler, let window, eventWindow === window else { return false }
        handler(dx, dy, scale)
        return true
    }

    /// The handler every one-value control uses: right/up increase, left/down decrease, by 1% of
    /// `range` per press (times `scale`), clamped to `range`.
    static func linearHandler(value: Binding<Double>, range: ClosedRange<Double>) -> Handler {
        { dx, dy, scale in
            let steps = Double(dx - dy)
            let step = (range.upperBound - range.lowerBound) / 100 * scale
            value.wrappedValue = min(max(value.wrappedValue + steps * step, range.lowerBound), range.upperBound)
        }
    }
}

extension View {
    /// A thin accent ring marking the arrow-key nudge target — drawn on a control's thumb.
    func nudgeRing(_ isActive: Bool, diameter: CGFloat, color: Color) -> some View {
        overlay {
            if isActive {
                Circle()
                    .stroke(color, lineWidth: 1.5)
                    .frame(width: diameter + 6, height: diameter + 6)
                    .allowsHitTesting(false)
            }
        }
    }
}
