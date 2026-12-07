import AppKit
import SwiftUI
import ProgressCore

// The floating panel and the observable model its SwiftUI view reads.

final class PanelModel: ObservableObject {
    @Published var display = Display()
    @Published var notes: [Note] = []
    @Published var mini = false
    @Published var details = true
    @Published var showAllNotes = false
    @Published var undoAvailable = false
}

struct LivePanelView: View {
    @ObservedObject var model: PanelModel
    let actions: PanelActions

    var body: some View {
        PanelView(display: model.display, notes: model.notes, mini: model.mini, details: model.details,
                  showAllNotes: model.showAllNotes, undoAvailable: model.undoAvailable, actions: actions)
    }
}

/// A hosting view that takes the first click even though the panel is never key.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return true
    }
}

/// Borderless, non-activating, always on top. Dragging anywhere moves it;
/// a double-click toggles the mini bar.
final class FloatingPanel: NSPanel {
    weak var controller: AppController?
    private var dragStartMouse = NSPoint.zero
    private var dragStartOrigin = NSPoint.zero
    private var dragging = false
    private var mouseIsDown = false

    override var canBecomeKey: Bool { return false }
    override var canBecomeMain: Bool { return false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            mouseIsDown = true
            dragging = false
            dragStartMouse = NSEvent.mouseLocation
            dragStartOrigin = frame.origin
            if event.clickCount == 2 {
                controller?.toggleMini()
            }
        case .leftMouseDragged:
            if mouseIsDown {
                let p = NSEvent.mouseLocation
                let dx = p.x - dragStartMouse.x
                let dy = p.y - dragStartMouse.y
                if dragging || abs(dx) > 2 || abs(dy) > 2 {
                    dragging = true
                    setFrameOrigin(NSPoint(x: dragStartOrigin.x + dx, y: dragStartOrigin.y + dy))
                    return
                }
            }
        case .leftMouseUp:
            mouseIsDown = false
            if dragging {
                dragging = false
                controller?.panelMoved()
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }
}
