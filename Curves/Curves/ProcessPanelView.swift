import SwiftUI
import SwiftData
import AppKit
import PhotoCatalog
import RawEngine

/// The Process panel — the app's export section, shown beside the session grid (toggled from the
/// toolbar or ⌘E). One general border/crop setting with a live preview on one photo, a list of
/// outputs (each a preset written to a folder, several per export), a drag-and-drop file-name
/// builder, and the export button. Its settings persist across launches (`ProcessSettings`).
///
/// Reads `store.selection`/`store.filteredAssets` for the preview and counts — fine here: this is
/// its own small view, so a selection click re-runs only this body, never `ContentView`'s.
struct ProcessPanelView: View {
    @Bindable var store: DetailStore
    @Query(sort: \ExportPreset.sortIndex) private var customPresets: [ExportPreset]
    @Environment(ColorSchemeStore.self) private var uiColors

    @State private var settings = ProcessSettings.load()
    @State private var scope: ExportScope = .selection
    @State private var isShowingPresetManager = false

    private var presets: [ExportSettings] {
        BuiltInExportPresets.all + customPresets.map(\.settings)
    }

    var body: some View {
        let previewAsset = store.filteredAssets.first { store.selection.contains($0.id) } ?? store.filteredAssets.first
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ProcessPreview(asset: previewAsset, finishing: settings.finishing)
                    finishingSection
                    outputsSection
                    NamingEditor(tokens: $settings.naming, exampleAsset: previewAsset, examplePreset: settings.outputs.first?.presetName ?? "")
                    photosSection
                }
                .padding(16)
            }
            footer
        }
        .frame(maxHeight: .infinity)
        .background(uiColors.sidebarBackground)
        .onChange(of: settings) { _, newValue in newValue.save() }
        .sheet(isPresented: $isShowingPresetManager) { ExportPresetManagerSheet() }
        .alert("Export", isPresented: Binding(
            get: { store.processExport.resultMessage != nil },
            set: { if !$0 { store.processExport.resultMessage = nil } }
        )) {
            Button("OK") { store.processExport.resultMessage = nil }
        } message: {
            Text(store.processExport.resultMessage ?? "")
        }
    }

    private var header: some View {
        HStack {
            Text("Process")
                .font(.scoutieSans("ScoutieSans-SemiBold", size: 15, relativeTo: .headline))
            Spacer()
            Button {
                store.isProcessPanelOpen = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close Process (⌘E)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: Finishing

    private var finishingSection: some View {
        section("Border & Crop") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Aspect", selection: $settings.finishing.aspect) {
                    ForEach(FinishingAspect.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if settings.finishing.aspect != .original {
                    HStack(spacing: 16) {
                        Picker("Fit", selection: $settings.finishing.padInsteadOfCrop) {
                            Text("Crop").tag(false)
                            Text("Pad").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 140)
                        .help("Crop cuts the photo to the ratio; Pad keeps the whole photo and fills the rest with the border color")
                        Toggle("Match each photo's orientation", isOn: $settings.finishing.matchOrientation)
                            .font(.caption)
                    }
                }

                HStack(spacing: 12) {
                    Text("Border")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    Slider(value: $settings.finishing.borderPercent, in: 0...15, step: 0.5)
                    Text(settings.finishing.borderPercent == 0 ? "None" : "\(settings.finishing.borderPercent.formatted(.number.precision(.fractionLength(0...1))))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                    Picker("Color", selection: $settings.finishing.borderIsWhite) {
                        Text("White").tag(true)
                        Text("Black").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 120)
                }
            }
        }
    }

    // MARK: Outputs

    private var outputsSection: some View {
        section("Outputs") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach($settings.outputs) { $output in
                    OutputRow(output: $output, presets: presets) {
                        settings.outputs.removeAll { $0.id == output.id }
                    }
                }
                HStack {
                    Button {
                        settings.outputs.append(ProcessOutput(presetName: presets.first?.name ?? "Lossless", destination: .sessionSubfolder(name: "Export")))
                    } label: {
                        Label("Add Output", systemImage: "plus")
                    }
                    Spacer()
                    Button("Manage Presets…") { isShowingPresetManager = true }
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Photos

    private var photosSection: some View {
        section("Photos") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Photos", selection: $scope) {
                    Text("Selected (\(store.selection.count))").tag(ExportScope.selection)
                    Text("All in View (\(store.filteredAssets.count))").tag(ExportScope.all)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Toggle("Skip rejected photos", isOn: $settings.skipRejected)
                Toggle("Show in Finder when done", isOn: $settings.revealWhenDone)
            }
            .font(.caption)
        }
    }

    // MARK: Footer

    private var footer: some View {
        let photoCount = assetsToExport().count
        let outputCount = settings.outputs.filter(\.isEnabled).count
        return VStack(spacing: 8) {
            if let progress = store.processExport.progress {
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                Text("\(progress.completed) of \(progress.total) files")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    store.processExport.run(assets: assetsToExport(), settings: settings, presets: presets)
                } label: {
                    Text("Export \(photoCount) Photo\(photoCount == 1 ? "" : "s") to \(outputCount) Output\(outputCount == 1 ? "" : "s")")
                }
                .buttonStyle(FilledActionButtonStyle(isEnabled: photoCount > 0 && outputCount > 0))
                .disabled(photoCount == 0 || outputCount == 0)
            }
        }
        .padding(16)
    }

    private func assetsToExport() -> [PhotoAsset] {
        let base: [PhotoAsset]
        switch scope {
        case .selection: base = store.filteredAssets.filter { store.selection.contains($0.id) }
        case .all: base = store.filteredAssets
        }
        return settings.skipRejected ? base.filter { $0.flag != .reject } : base
    }
}

// MARK: - Preview

/// One photo with the current border/crop applied — the thumbnail (cached, or decoded at a
/// moderate size), finished off the main thread whenever the photo or setting changes.
private struct ProcessPreview: View {
    let asset: PhotoAsset?
    let finishing: FinishingSettings
    @Environment(ColorSchemeStore.self) private var uiColors
    @State private var image: CGImage?

    private struct Key: Equatable {
        let path: String?
        let finishing: FinishingSettings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(uiColors.workspaceBackground)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
                        .padding(16)
                } else {
                    Text(asset == nil ? "No photo to preview" : "Loading preview…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 300)
            if let asset {
                Text("Preview: \(asset.fileName)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: Key(path: asset?.cacheKey, finishing: finishing)) {
            guard let asset else { image = nil; return }
            let path = asset.cacheKey
            let url = asset.resolvedURL()
            let cached = ThumbnailCache.shared.image(for: path)
            let quarterTurns = asset.editOrientationQuarterTurns ?? 0
            let engine = finishing.engineValue
            let finished = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let source = cached ?? ThumbnailProvider.thumbnail(for: url, maxPixelSize: 1024, quarterTurns: quarterTurns) else { return nil }
                return engine.apply(to: source)
            }.value
            guard !Task.isCancelled else { return }
            image = finished
        }
    }
}

// MARK: - Output row

private struct OutputRow: View {
    @Binding var output: ProcessOutput
    let presets: [ExportSettings]
    var onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle("", isOn: $output.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                Menu {
                    ForEach(presets) { preset in
                        Button(preset.name) { output.presetName = preset.name }
                    }
                } label: {
                    Text(output.presetName)
                        .font(.subheadline.weight(.semibold))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                if !presets.contains(where: { $0.name == output.presetName }) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .help("This preset no longer exists — pick another")
                }
                Spacer()
                if presets.first(where: { $0.name == output.presetName })?.copiesOriginal == true {
                    Text("Unedited copy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Copies the camera's JPG as-is — no edits, border, crop, or re-encode. RAW photos use their matching JPG and are skipped if there isn't one.")
                } else {
                    Toggle("Border & crop", isOn: $output.applyFinishing)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
                Button(action: onRemove) {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Remove output")
            }
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                destinationControl
                Spacer(minLength: 0)
            }
            .font(.caption)
        }
        .padding(10)
        .opacity(output.isEnabled ? 1 : 0.55)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
    }

    @ViewBuilder private var destinationControl: some View {
        switch output.destination {
        case .sessionSubfolder(let name):
            Text("Session folder /")
                .foregroundStyle(.secondary)
            TextField("Export", text: Binding(
                get: { name },
                set: { output.destination = .sessionSubfolder(name: FileNamer.sanitize($0)) }
            ))
            .textFieldStyle(.plain)
            .frame(maxWidth: 140)
            destinationMenu
        case .folder:
            Text(output.destination.label)
                .lineLimit(1)
                .truncationMode(.middle)
            destinationMenu
        }
    }

    private var destinationMenu: some View {
        Menu {
            Button("Choose Folder…") { chooseFolder() }
            Button("Inside Session Folder") { output.destination = .sessionSubfolder(name: "Export") }
        } label: {
            Text("Change")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        output.destination = .folder(path: url.path, bookmark: try? url.bookmarkData(options: [.minimalBookmark]))
    }
}

// MARK: - Naming

/// The file-name builder: drag blocks from the palette into the template (or click one to add it
/// at the end), drag template blocks to reorder, × to remove. Text blocks are edited in place.
private struct NamingEditor: View {
    @Binding var tokens: [NamingToken]
    let exampleAsset: PhotoAsset?
    let examplePreset: String
    @Environment(ColorSchemeStore.self) private var uiColors
    @State private var isAppendTargeted = false

    private static let addPrefix = "curves-add:"
    private static let movePrefix = "curves-move:"

    var body: some View {
        section("File Name") {
            VStack(alignment: .leading, spacing: 10) {
                FlowLayout(spacing: 6) {
                    ForEach(tokens) { token in
                        templateChip(token)
                    }
                    appendTarget
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25)))

                if let exampleAsset {
                    Text("\(FileNamer.name(for: exampleAsset, tokens: tokens, sequence: 1, presetName: examplePreset)).jpg")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                FlowLayout(spacing: 6) {
                    ForEach(NamingToken.Kind.allCases, id: \.self) { kind in
                        paletteChip(kind)
                    }
                    paletteText("_")
                    paletteText("-")
                }
            }
        }
    }

    private func templateChip(_ token: NamingToken) -> some View {
        HStack(spacing: 4) {
            if token.kind == .text {
                TextField("text", text: textBinding(for: token.id))
                    .textFieldStyle(.plain)
                    .font(.caption.weight(.semibold))
                    .frame(width: max(18, CGFloat(token.text.count) * 7 + 6))
            } else {
                Text(token.kind.label)
                    .font(.caption.weight(.semibold))
            }
            Button {
                tokens.removeAll { $0.id == token.id }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(token.kind == .text ? Color.white.opacity(0.08) : uiColors.accentColor.opacity(0.3)))
        .draggable(Self.movePrefix + token.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            handleDrop(items, before: token.id)
        }
    }

    private var appendTarget: some View {
        Text(tokens.isEmpty ? "Drag blocks here" : "+")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .overlay(
                Capsule()
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(isAppendTargeted ? uiColors.accentColor : Color.white.opacity(0.2))
            )
            .dropDestination(for: String.self) { items, _ in
                handleDrop(items, before: nil)
            } isTargeted: { isAppendTargeted = $0 }
    }

    private func paletteChip(_ kind: NamingToken.Kind) -> some View {
        Text(kind.label)
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .help("e.g. \(kind.example) — drag into the name, or click to add")
            .onTapGesture { tokens.append(NamingToken(kind: kind, text: kind == .text ? "_" : "")) }
            .draggable(Self.addPrefix + kind.rawValue + (kind == .text ? ":_" : ""))
    }

    private func paletteText(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .help("A literal “\(text)” — drag into the name, or click to add")
            .onTapGesture { tokens.append(NamingToken(kind: .text, text: text)) }
            .draggable(Self.addPrefix + "text:" + text)
    }

    private func textBinding(for id: UUID) -> Binding<String> {
        Binding(
            get: { tokens.first { $0.id == id }?.text ?? "" },
            set: { newValue in
                guard let index = tokens.firstIndex(where: { $0.id == id }) else { return }
                tokens[index].text = FileNamer.sanitize(newValue)
            }
        )
    }

    /// `before == nil` appends. Payloads: "curves-add:<kind>[:<text>]" or "curves-move:<uuid>".
    private func handleDrop(_ items: [String], before: UUID?) -> Bool {
        guard let payload = items.first else { return false }
        var token: NamingToken
        if payload.hasPrefix(Self.movePrefix) {
            guard let id = UUID(uuidString: String(payload.dropFirst(Self.movePrefix.count))),
                  let index = tokens.firstIndex(where: { $0.id == id }), id != before else { return false }
            token = tokens.remove(at: index)
        } else if payload.hasPrefix(Self.addPrefix) {
            let parts = payload.dropFirst(Self.addPrefix.count).split(separator: ":", maxSplits: 1).map(String.init)
            guard let kind = parts.first.flatMap(NamingToken.Kind.init(rawValue:)) else { return false }
            token = NamingToken(kind: kind, text: parts.count > 1 ? parts[1] : "")
        } else {
            return false
        }
        if let before, let index = tokens.firstIndex(where: { $0.id == before }) {
            tokens.insert(token, at: index)
        } else {
            tokens.append(token)
        }
        return true
    }
}

/// Left-to-right wrapping layout for the naming chips.
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: bounds.minY + row.y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row(y: current.y + current.height + spacing)
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
