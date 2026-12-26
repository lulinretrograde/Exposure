import AppKit

/// Single source for the editor's keyboard map: the canvas, menus and the help overlay all read it.
enum KeyBindings {
    struct Entry { let context: String; let keys: String; let effect: String }

    static let tools: [(Tool, String)] = [
        (.select, "V"), (.arrow, "X"), (.line, "N"), (.rect, "R"), (.oval, "O"), (.text, "T"),
        (.freehand, "F"), (.highlighter, "H"), (.spotlight, "S"), (.counter, "C"), (.magnifier, "M"),
    ]

    static func tool(forKey k: String) -> Tool? { tools.first { $0.1.lowercased() == k }?.0 }

    static let table: [Entry] = [
        Entry(context: "Zoom", keys: "⌘0 / ⌘1 / ⌘2", effect: "100 % / fit / zoom to selection"),
        Entry(context: "Zoom", keys: "⌘+ ⌘− ⇧+ ⇧−, pinch, wheel", effect: "zoom in steps"),
        Entry(context: "Zoom", keys: "Z+click, Z+drag", effect: "zoom to point / rectangle"),
        Entry(context: "Zoom", keys: "Q / W", effect: "jump to top-left / bottom-right selection corner"),
        Entry(context: "Pan", keys: "right-drag, Space+drag, trackpad", effect: "move the view"),
        Entry(context: "Selection", keys: "← ↑ → ↓, ⇧ for 10 px", effect: "move selection or object"),
        Entry(context: "Selection", keys: "⌘ + arrows", effect: "resize by 1 px (⇧ 10 px)"),
        Entry(context: "Selection", keys: "[ ]  (⇧ for 10 px)", effect: "grow / shrink all round"),
        Entry(context: "Selection", keys: "A", effect: "auto-adjust to content; click an edge to adjust only it"),
        Entry(context: "Selection", keys: "⌥ while dragging", effect: "smart select (balanced margins)"),
        Entry(context: "Selection", keys: "⌘+click", effect: "select a solid object"),
        Entry(context: "Selection", keys: "↩ / ⌫ / B", effect: "crop / erase / pixelate (⇧ = text only)"),
        Entry(context: "Selection", keys: "⌘O", effect: "OCR the selection"),
        Entry(context: "Selection", keys: "I", effect: "imprint selection size"),
        Entry(context: "Selection", keys: "P", effect: "pin the selection"),
        Entry(context: "Measure", keys: "hold 1 / 2 (+ arrows)", effect: "vertical / horizontal ruler; click imprints"),
        Entry(context: "Measure", keys: "⌥ while measuring; wheel", effect: "outer size; sensitivity"),
        Entry(context: "Measure", keys: "⌘↩ on a ruler", effect: "turn into double arrow"),
        Entry(context: "Guides", keys: "hold ⌥S / ⌥D", effect: "vertical / horizontal guide; click imprints"),
        Entry(context: "Colour", keys: "⇥ / ⇧⇥ / C", effect: "pixel / darkest nearby (text) / selection average"),
        Entry(context: "Colour", keys: "⌥+click contrast", effect: "WCAG 2.0 ↔ APCA"),
        Entry(context: "Tools", keys: tools.map { "\($0.1) \($0.0.title)" }.joined(separator: ", "), effect: "choose tool (Esc = select)"),
        Entry(context: "Objects", keys: "⌥+drag", effect: "duplicate"),
        Entry(context: "Objects", keys: "double-click arrow", effect: "cycle head shape"),
        Entry(context: "Objects", keys: "⌘R", effect: "re-roll hand-drawn style"),
        Entry(context: "Objects", keys: "1 to 9 on spotlight", effect: "darkness"),
        Entry(context: "Objects", keys: "5 on overlay", effect: "50 % opacity for before/after"),
        Entry(context: "Objects", keys: "digits on counter", effect: "set value 0 to 99"),
        Entry(context: "Freehand", keys: "⌘↩ / ⌥↑ ⌥↓", effect: "stroke variability / smoothing"),
        Entry(context: "Image", keys: "⇧⌘R", effect: "rasterize (merge overlays and annotations)"),
        Entry(context: "Output", keys: "⇧⌘C, Esc", effect: "copy PNG (Esc behaviour in settings)"),
        Entry(context: "Output", keys: "⌘S / ⇧⌘S", effect: "save / save as"),
        Entry(context: "Output", keys: "⌘E or F2", effect: "upload"),
        Entry(context: "Area capture", keys: "L / hold Z / ⌘ / WASD / ⇧ / R / Space Space", effect: "loupe / 10× / slow / nudge / square / ratio / legacy mode"),
        Entry(context: "Help", keys: "?", effect: "this overlay"),
    ]
}

/// Floating panel listing `KeyBindings.table`.
final class HelpOverlay {
    static let shared = HelpOverlay()
    private var panel: NSPanel?

    func toggle(over window: NSWindow?) {
        if let p = panel, p.isVisible { p.orderOut(nil); return }
        let text = NSMutableAttributedString()
        let ctxFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let keyFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        var last = ""
        for e in KeyBindings.table {
            if e.context != last {
                text.append(NSAttributedString(string: (last.isEmpty ? "" : "\n") + e.context.uppercased() + "\n",
                                               attributes: [.font: ctxFont, .foregroundColor: NSColor.secondaryLabelColor]))
                last = e.context
            }
            let row = NSMutableParagraphStyle()
            row.tabStops = [NSTextTab(textAlignment: .left, location: 230)]
            row.headIndent = 230
            text.append(NSAttributedString(string: e.keys + "\t", attributes: [.font: keyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: row]))
            text.append(NSAttributedString(string: e.effect + "\n", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: row]))
        }
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 600))
        tv.isEditable = false
        tv.drawsBackground = false
        tv.textStorage?.setAttributedString(text)
        tv.textContainerInset = NSSize(width: 16, height: 16)
        let scroll = NSScrollView(frame: tv.frame)
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.titled, .closable, .utilityWindow, .hudWindow],
                        backing: .buffered, defer: false)
        p.title = "Exposure Shortcuts"
        p.contentView = scroll
        p.isFloatingPanel = true
        if let w = window { p.setFrameOrigin(NSPoint(x: w.frame.midX - 260, y: w.frame.midY - 300)) } else { p.center() }
        p.makeKeyAndOrderFront(nil)
        panel = p
    }
}
