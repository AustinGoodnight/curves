import SwiftUI

/// `StagesSidebarView`'s "Copy & Paste" section — Copy All / Paste for the unnamed clipboard, plus
/// a row of nine numbered slot chips (see `EditClipboard`). Clicking an empty slot saves this
/// photo's whole edit into it; clicking a filled one pastes it. Right-click a slot to overwrite it
/// with all edits or just the selected stage, or to clear it. Its own `View` type so reading
/// `EditClipboard.shared` scopes Observation invalidation to this small section, not the whole
/// stage list.
struct EditSlotsView: View {
    var onCopyAll: () -> Void
    var onPaste: (EditClipEntry) -> Void
    var onStoreAllEdits: (Int) -> Void
    var onStoreSelectedStage: (Int) -> Void
    let selectedStageName: String

    @Environment(ColorSchemeStore.self) private var uiColors
    private let clipboard = EditClipboard.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button(action: onCopyAll) {
                    Label("Copy All", systemImage: "doc.on.doc")
                }
                .help("Copy this photo's edits — every stage plus white balance and detail (⇧⌘C)")
                Button {
                    if let entry = clipboard.clipboard { onPaste(entry) }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .disabled(clipboard.clipboard == nil)
                .help(pasteHelp)
                Spacer()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                ForEach(EditClipboard.slotNumbers, id: \.self) { slot in
                    slotChip(slot)
                }
            }
        }
        .font(.callout)
    }

    private var pasteHelp: String {
        guard let entry = clipboard.clipboard else { return "Nothing copied yet" }
        switch entry.clip {
        case .stage: return "Paste \(entry.summary) as a new stage (⇧⌘V)"
        case .allEdits: return "Replace this photo's edits with \(entry.summary) (⇧⌘V)"
        }
    }

    private func slotChip(_ slot: Int) -> some View {
        let entry = clipboard.slots[slot]
        return Button {
            if let entry {
                onPaste(entry)
            } else {
                onStoreAllEdits(slot)
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Text("\(slot)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .frame(maxWidth: .infinity, minHeight: 22)
                    .foregroundStyle(entry == nil ? Color.secondary : Color.primary)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(entry == nil ? Color.clear : uiColors.accentColor.opacity(0.25))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(
                                entry == nil ? Color.secondary.opacity(0.35) : uiColors.accentColor.opacity(0.6),
                                style: StrokeStyle(lineWidth: 1, dash: entry == nil ? [2, 2] : [])
                            )
                    )
                if case .stage = entry?.clip {
                    // A small dot marks a single-stage slot, so it reads differently from a
                    // whole-edit one at a glance.
                    Circle()
                        .fill(uiColors.accentColor)
                        .frame(width: 4, height: 4)
                        .padding(3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(slotHelp(slot, entry: entry))
        .contextMenu {
            Button("Save All Edits to Slot \(slot)") { onStoreAllEdits(slot) }
            Button("Save Stage \u{201C}\(selectedStageName)\u{201D} to Slot \(slot)") { onStoreSelectedStage(slot) }
            if entry != nil {
                Divider()
                Button("Paste Slot \(slot)") { if let entry { onPaste(entry) } }
                Button("Clear Slot \(slot)", role: .destructive) { clipboard.clearSlot(slot) }
            }
        }
    }

    private func slotHelp(_ slot: Int, entry: EditClipEntry?) -> String {
        guard let entry else { return "Empty — click to save this photo's edits here (⇧⌥\(slot))" }
        return "Slot \(slot): \(entry.summary) — click to paste (⌥\(slot))"
    }
}

/// Invisible buttons carrying the clipboard/slot keyboard shortcuts — ⇧⌘C copy all, ⇧⌘V paste,
/// ⌥1–⌥9 paste a slot, ⇧⌥1–⇧⌥9 save this photo's edits into a slot. Attached as a `.background`
/// of `StagesSidebarView`'s `List` rather than living on `EditSlotsView` itself: that section sits
/// inside the lazily-rendered `List`, so scrolled out of view its buttons (and their shortcuts)
/// wouldn't exist.
struct EditClipboardShortcuts: View {
    var onCopyAll: () -> Void
    var onPaste: (EditClipEntry) -> Void
    var onStoreAllEdits: (Int) -> Void

    var body: some View {
        ZStack {
            Button("Copy All Edits", action: onCopyAll)
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Paste Edits") {
                if let entry = EditClipboard.shared.clipboard { onPaste(entry) }
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            ForEach(EditClipboard.slotNumbers, id: \.self) { slot in
                let key = KeyEquivalent(Character("\(slot)"))
                Button("Paste Slot \(slot)") {
                    if let entry = EditClipboard.shared.slots[slot] { onPaste(entry) }
                }
                .keyboardShortcut(key, modifiers: .option)
                Button("Save to Slot \(slot)") { onStoreAllEdits(slot) }
                    .keyboardShortcut(key, modifiers: [.option, .shift])
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}
