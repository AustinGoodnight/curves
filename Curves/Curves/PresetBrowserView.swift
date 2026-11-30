import SwiftUI
import SwiftData
import PhotoCatalog

/// The reusable-preset library, listed below the Stages edit tree in `StagesSidebarView`. A genuine
/// separate `View` type (not inline in `StagesSidebarView.body`) — same isolation reasoning as
/// `FilmSimulationPicker`. Fetches its lists itself, re-fetching only when
/// `PresetLibraryChanges.generation` moves, rather than holding an `@Query`: SwiftData re-fires an
/// `@Query` on *any* model mutation, so the old query-backed body re-ran on every editor slider
/// tick even though no preset had changed.
///
/// Used twice, one per `Scope`: `.session` lists the "Keep Within Session" presets saved for the
/// open photo's session (`sessionID`), `.global` lists every global preset. Each is its own sidebar
/// section, session presets above. Presets scoped to other sessions are filtered out in the fetch
/// predicate itself. Global presets are grouped by `PresetFolder`; folders are created and
/// presets filed into them from Settings > Presets (`PresetManagerView`). Grouping here is done in
/// `body` directly: it's a pass over the (small, user-curated) preset list, never over
/// `allAssets`, so it's outside what `docs/PERFORMANCE.md` performance rules are about.
///
/// Applying a preset (tapping its row) always adds a new **stage** to the currently-open photo —
/// see `Preset`'s doc comment for why it's never a scene.
struct PresetBrowserView: View {
    enum Scope {
        /// Only presets kept within `sessionID`'s session.
        case session
        /// Only global presets, grouped by folder.
        case global
    }

    var onApply: (Preset) -> Void

    let sessionID: UUID?
    let scope: Scope
    @State private var presets: [Preset] = []
    @State private var folders: [PresetFolder] = []
    @Environment(\.modelContext) private var modelContext

    @State private var renamingPreset: Preset?
    @State private var renameText = ""

    init(scope: Scope, sessionID: UUID?, onApply: @escaping (Preset) -> Void) {
        self.onApply = onApply
        self.sessionID = sessionID
        self.scope = scope
    }

    private func reload() {
        let sessionID = sessionID
        let predicate: Predicate<Preset>
        switch scope {
        case .session:
            guard sessionID != nil else { presets = []; folders = []; return }
            predicate = #Predicate { $0.sessionID != nil && $0.sessionID == sessionID }
        case .global:
            predicate = #Predicate { $0.sessionID == nil }
        }
        presets = (try? modelContext.fetch(FetchDescriptor<Preset>(predicate: predicate, sortBy: [SortDescriptor(\.name)]))) ?? []
        folders = scope == .global
            ? (try? modelContext.fetch(FetchDescriptor<PresetFolder>(sortBy: [SortDescriptor(\.name)]))) ?? []
            : []
    }

    var body: some View {
        // A preset deleted elsewhere (Settings' preset manager) bumps the generation, which re-runs
        // this body one pass *before* `.task` re-fetches — skip the deleted rows for that pass
        // rather than reading fields off a deleted model.
        let presets = presets.filter { !$0.isDeleted && $0.modelContext != nil }
        let folders = folders.filter { !$0.isDeleted && $0.modelContext != nil }
        Group {
            if presets.isEmpty {
                Text(scope == .session ? "No Presets Saved in This Session" : "No Presets Saved")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if scope == .session {
                ForEach(presets) { row(for: $0) }
            } else {
                let globalPresets = presets
                ForEach(folders) { folder in
                    let contents = globalPresets.filter { $0.folder?.id == folder.id }
                    if !contents.isEmpty {
                        DisclosureGroup {
                            ForEach(contents) { row(for: $0) }
                        } label: {
                            Label(folder.name, systemImage: "folder")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(globalPresets.filter { $0.folder == nil }) { row(for: $0) }
            }
        }
        .task(id: TaskKey(generation: PresetLibraryChanges.shared.generation, sessionID: sessionID)) { reload() }
        .alert("Rename Preset", isPresented: Binding(
            get: { renamingPreset != nil },
            set: { if !$0 { renamingPreset = nil } }
        )) {
            TextField("Preset Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    renamingPreset?.name = trimmed
                    PresetBackup.write(context: modelContext)
                }
            }
        }
    }

    /// Re-fetch when the library changes *or* the open photo moves to another session.
    private struct TaskKey: Equatable {
        let generation: Int
        let sessionID: UUID?
    }

    private func row(for preset: Preset) -> some View {
        Button {
            onApply(preset)
        } label: {
            HStack(spacing: 4) {
                if preset.isDefault {
                    Image(systemName: "star.fill")
                        .foregroundStyle(.secondary)
                        .imageScale(.small)
                }
                Text(preset.name)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(presetSummary(preset))
        .contextMenu {
            // Every new photo's `.single` stage starts pre-populated from whichever
            // preset has this flag — see `StageFieldSnapshot.applyDefaultIfAvailable(to:
            // context:)`. Toggling it here (rather than only via `StagesSidebarView`'s
            // "Save as Default Stage") is what lets the user pick an *existing* preset
            // as the default, or turn the current one off without replacing it.
            Button(preset.isDefault ? "Remove as Default Stage" : "Set as Default Stage") {
                toggleDefault(preset)
            }
            Button("Rename…") { beginRename(preset) }
            Button("Delete", role: .destructive) {
                presets.removeAll { $0.id == preset.id }
                modelContext.delete(preset)
                PresetBackup.write(context: modelContext)
            }
        }
    }

    private func beginRename(_ preset: Preset) {
        renamingPreset = preset
        renameText = preset.name
    }

    /// At most one preset is ever the default — clears the flag on every other one first, matching
    /// `StagesSidebarView.saveAsDefaultStage(_:)`'s own invariant. Fetches rather than walking
    /// `presets`, since the current default may be scoped to a different session and so filtered
    /// out of this view's query.
    private func toggleDefault(_ preset: Preset) {
        let turningOn = !preset.isDefault
        let defaults = FetchDescriptor<Preset>(predicate: #Predicate { $0.isDefault })
        for other in (try? modelContext.fetch(defaults)) ?? [] {
            other.isDefault = false
        }
        preset.isDefault = turningOn
        PresetBackup.write(context: modelContext)
    }
}

/// "Includes: Exposure, White Balance" — the tooltip/secondary line describing which asset-level
/// fields a preset carries on top of its stage values. Shared with `PresetManagerView`.
func presetSummary(_ preset: Preset) -> String {
    var parts: [String] = []
    if preset.includesExposure { parts.append("Exposure") }
    if preset.includesWhiteBalance { parts.append("White Balance") }
    return parts.isEmpty ? "Stage adjustments only" : "Stage adjustments + " + parts.joined(separator: ", ")
}
