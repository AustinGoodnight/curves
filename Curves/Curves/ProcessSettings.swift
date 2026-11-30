import Foundation
import AppKit
import PhotoCatalog
import RawEngine

// The Process panel's persistent configuration (`ProcessSettings`) and the export run it drives
// (`ProcessExportController`). Stored as one JSON blob in `UserDefaults` — it's a handful of
// app-wide preferences, not library data, so it stays out of the SwiftData store.

// MARK: - Finishing

/// The aspect ratios offered for crop/pad. Width:height as written ("4:5" is portrait).
enum FinishingAspect: String, Codable, CaseIterable, Identifiable {
    case original
    case square
    case fourFive
    case threeTwo
    case sixteenNine
    case nineSixteen

    var id: Self { self }

    var label: String {
        switch self {
        case .original: return "Original"
        case .square: return "1:1"
        case .fourFive: return "4:5"
        case .threeTwo: return "3:2"
        case .sixteenNine: return "16:9"
        case .nineSixteen: return "9:16"
        }
    }

    var ratio: CGFloat? {
        switch self {
        case .original: return nil
        case .square: return 1
        case .fourFive: return 4.0 / 5.0
        case .threeTwo: return 3.0 / 2.0
        case .sixteenNine: return 16.0 / 9.0
        case .nineSixteen: return 9.0 / 16.0
        }
    }
}

/// The general border/crop setting — one for the whole panel, applied to every output that has
/// `ProcessOutput.applyFinishing` on (so a full-res archive output can skip it).
struct FinishingSettings: Codable, Equatable {
    var aspect: FinishingAspect = .original
    /// `true` = pad the canvas out to the aspect with the border color; `false` = crop.
    var padInsteadOfCrop = false
    var matchOrientation = true
    /// Percent of the photo's longer edge, 0–15.
    var borderPercent: Double = 0
    var borderIsWhite = true

    var engineValue: ExportFinishing {
        ExportFinishing(
            aspect: aspect.ratio,
            matchOrientation: matchOrientation,
            aspectMode: padInsteadOfCrop ? .pad : .crop,
            borderFraction: CGFloat(borderPercent / 100),
            borderIsWhite: borderIsWhite
        )
    }
}

// MARK: - Outputs

/// Where one output writes. A plain folder is kept as a bookmark so it survives renames/moves.
enum OutputDestination: Codable, Equatable {
    /// A subfolder next to each photo's original file (the session folder, for most sessions).
    case sessionSubfolder(name: String)
    case folder(path: String, bookmark: Data?)

    var label: String {
        switch self {
        case .sessionSubfolder(let name): return "Session folder / \(name)"
        case .folder(let path, _): return (path as NSString).abbreviatingWithTildeInPath
        }
    }

    func url(for asset: PhotoAsset) -> URL {
        switch self {
        case .sessionSubfolder(let name):
            return asset.resolvedURL().deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        case .folder(let path, let bookmark):
            if let bookmark {
                var isStale = false
                if let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                    return url
                }
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }
}

/// One export target: a preset (format/quality/size) written to one destination. Several run in
/// one go — e.g. "Instagram → ~/Pictures/IG" plus "Lossless → session folder / Full Res".
struct ProcessOutput: Codable, Equatable, Identifiable {
    var id = UUID()
    var isEnabled = true
    /// Matches an `ExportSettings.name` — a built-in preset or a saved `ExportPreset`.
    var presetName: String
    var destination: OutputDestination
    var applyFinishing = true
}

// MARK: - Naming

/// One block of a file-name template. Metadata blocks resolve per photo; `.text` is literal.
struct NamingToken: Codable, Equatable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case originalName, session, scene, date, time, sequence, camera, lens, iso, aperture, shutter, focalLength, rating, preset, text
    }

    var id = UUID()
    var kind: Kind
    var text = ""

    var label: String {
        kind == .text ? (text.isEmpty ? "Text" : text) : kind.label
    }
}

extension NamingToken.Kind {
    var label: String {
        switch self {
        case .originalName: return "Original Name"
        case .session: return "Session"
        case .scene: return "Scene"
        case .date: return "Date"
        case .time: return "Time"
        case .sequence: return "Sequence #"
        case .camera: return "Camera"
        case .lens: return "Lens"
        case .iso: return "ISO"
        case .aperture: return "Aperture"
        case .shutter: return "Shutter"
        case .focalLength: return "Focal Length"
        case .rating: return "Rating"
        case .preset: return "Preset"
        case .text: return "Text"
        }
    }

    /// What the chip shows as an example in the palette.
    var example: String {
        switch self {
        case .originalName: return "DSC00341"
        case .session: return "Argentym"
        case .scene: return "Encore"
        case .date: return "2026-10-23"
        case .time: return "21-14-05"
        case .sequence: return "001"
        case .camera: return "ILCE-7CM2"
        case .lens: return "FE 35mm F1.8"
        case .iso: return "ISO3200"
        case .aperture: return "f1.8"
        case .shutter: return "1-125s"
        case .focalLength: return "35mm"
        case .rating: return "5star"
        case .preset: return "Instagram"
        case .text: return "_"
        }
    }
}

enum FileNamer {
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH-mm-ss"
        return f
    }()

    /// The base file name (no extension) for one photo. `sequence` is 1-based within the export.
    /// Falls back to the original name when the template is empty or resolves to nothing.
    @MainActor
    static func name(for asset: PhotoAsset, tokens: [NamingToken], sequence: Int, presetName: String) -> String {
        let parts = tokens.map { value(of: $0, asset: asset, sequence: sequence, presetName: presetName) }
        let joined = sanitize(parts.joined())
        return joined.isEmpty ? value(of: NamingToken(kind: .originalName), asset: asset, sequence: sequence, presetName: presetName) : joined
    }

    @MainActor
    private static func value(of token: NamingToken, asset: PhotoAsset, sequence: Int, presetName: String) -> String {
        switch token.kind {
        // A duplicate gets its own suffix so exporting both doesn't overwrite one with the other.
        case .originalName: return asset.copyIndex == 0 ? asset.baseFileName : "\(asset.baseFileName)-copy\(asset.copyIndex)"
        case .session: return asset.session?.name ?? ""
        case .scene: return asset.scene?.name ?? ""
        case .date: return asset.captureDate.map(dateFormatter.string(from:)) ?? ""
        case .time: return asset.captureDate.map(timeFormatter.string(from:)) ?? ""
        case .sequence: return String(format: "%03d", sequence)
        case .camera: return asset.cameraModel
        case .lens: return asset.lensModel
        case .iso: return asset.iso > 0 ? "ISO\(asset.iso)" : ""
        case .aperture: return asset.apertureDisplay.replacingOccurrences(of: "/", with: "")
        case .shutter: return asset.shutterSpeedDisplay.replacingOccurrences(of: "/", with: "-")
        case .focalLength: return asset.focalLengthDisplay
        case .rating: return asset.rating > 0 ? "\(asset.rating)star" : ""
        case .preset: return presetName
        case .text: return token.text
        }
    }

    /// Strips characters Finder/APFS won't take (or that read as paths).
    static func sanitize(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\\0").union(.newlines).union(.controlCharacters)
        return name.components(separatedBy: illegal).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Settings

struct ProcessSettings: Codable, Equatable {
    var outputs: [ProcessOutput] = [
        ProcessOutput(presetName: "90% JPG", destination: .sessionSubfolder(name: "Export"))
    ]
    var finishing = FinishingSettings()
    var naming: [NamingToken] = [NamingToken(kind: .originalName)]
    var skipRejected = true
    var revealWhenDone = true

    private static let key = "processSettings"

    static func load() -> ProcessSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(ProcessSettings.self, from: data) else { return ProcessSettings() }
        return settings
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

// MARK: - Export run

/// Runs a Process export and holds its progress. Owned by `DetailStore` (not the panel's own
/// `@State`) so a running export keeps reporting even if the grid pane is rebuilt underneath it.
@Observable
final class ProcessExportController {
    private(set) var progress: (completed: Int, total: Int)?
    var resultMessage: String?

    var isRunning: Bool { progress != nil }

    private struct OutputPlan {
        let settingsName: String
        let format: ExportFormat
        let fileExtension: String
        let maxLongEdge: CGFloat?
        let finishing: ExportFinishing
        let copiesOriginal: Bool
    }

    private struct Job {
        let baseParams: RawBaseParameters
        let stageParams: [StageParameters]
        let sourceURL: URL
        /// The camera JPG to copy for "copy original" outputs: the source itself when it's a JPG,
        /// else a sibling JPG of the same shot, else `nil` (those outputs skip this photo).
        let originalJPG: URL?
        /// One per enabled output, in order: (folder, file name with extension).
        let targets: [(folder: URL, fileName: String)]
    }

    /// Each photo is rendered once at the largest size any output needs, then cropped/bordered/
    /// resized/encoded per output — so adding an Instagram output next to a full-res one costs an
    /// encode, not a second RAW render.
    @MainActor
    func run(assets: [PhotoAsset], settings: ProcessSettings, presets: [ExportSettings]) {
        guard !isRunning else { return }
        let outputs = settings.outputs.filter(\.isEnabled).compactMap { output -> (ProcessOutput, ExportSettings)? in
            guard let preset = presets.first(where: { $0.name == output.presetName }) else { return nil }
            return (output, preset)
        }
        let photos = settings.skipRejected ? assets.filter { $0.flag != .reject } : assets
        guard !outputs.isEmpty, !photos.isEmpty else { return }

        let plans = outputs.map { output, preset in
            OutputPlan(
                settingsName: preset.name,
                format: preset.exportFormat,
                fileExtension: preset.fileExtension,
                maxLongEdge: preset.maxLongEdge.map { CGFloat($0) },
                finishing: output.applyFinishing && !preset.copiesOriginal ? settings.finishing.engineValue : .none,
                copiesOriginal: preset.copiesOriginal
            )
        }
        // Two outputs landing in the same folder with the same extension would overwrite each
        // other — suffix those with their preset name.
        var seen: [String: Int] = [:]
        for (output, preset) in outputs {
            seen["\(output.destination.label)|\(preset.fileExtension)", default: 0] += 1
        }

        let jobs = photos.enumerated().map { index, asset -> Job in
            let targets = zip(outputs, plans).map { pair, plan -> (URL, String) in
                let (output, preset) = pair
                var base = FileNamer.name(for: asset, tokens: settings.naming, sequence: index + 1, presetName: preset.name)
                if (seen["\(output.destination.label)|\(preset.fileExtension)"] ?? 0) > 1 {
                    base += "-\(FileNamer.sanitize(preset.name))"
                }
                return (output.destination.url(for: asset), "\(base).\(plan.fileExtension)")
            }
            let sourceURL = asset.resolvedURL()
            return Job(
                baseParams: rawBaseParameters(for: asset),
                stageParams: activeStageStack(for: asset).map { stageParameters(for: $0, detailEnabled: asset.editDetailEnabled) },
                sourceURL: sourceURL,
                originalJPG: plans.contains(where: \.copiesOriginal) ? Self.originalJPG(for: sourceURL) : nil,
                targets: targets
            )
        }
        // Full resolution if any rendered output wants it; otherwise the largest capped size.
        let renderedPlans = plans.filter { !$0.copiesOriginal }
        let needsRender = !renderedPlans.isEmpty
        let renderLongEdge: CGFloat? = renderedPlans.contains { $0.maxLongEdge == nil } ? nil : renderedPlans.compactMap(\.maxLongEdge).max()
        let reveal = settings.revealWhenDone
        let total = jobs.count * plans.count
        progress = (0, total)

        Task {
            let result = await Task.detached(priority: .userInitiated) { [plans] () -> (Int, Int, Int, [URL]) in
                var succeeded = 0
                var failed = 0
                var skipped = 0
                var folders: [URL] = []
                var completed = 0
                let context = RawImageRenderer.makeBatchContext()
                for job in jobs {
                    let renderer = RawImageRenderer(context: context)
                    let rendered = needsRender && renderer.load(url: job.sourceURL)
                        ? renderer.renderFullResolution(baseParams: job.baseParams, stageStack: job.stageParams, maxLongEdge: renderLongEdge)
                        : nil
                    for (plan, target) in zip(plans, job.targets) {
                        var ok = false
                        if plan.copiesOriginal {
                            if let original = job.originalJPG {
                                let destination = target.folder.appendingPathComponent(target.fileName)
                                do {
                                    try FileManager.default.createDirectory(at: target.folder, withIntermediateDirectories: true)
                                    if destination.standardizedFileURL != original.standardizedFileURL {
                                        if FileManager.default.fileExists(atPath: destination.path) {
                                            try FileManager.default.removeItem(at: destination)
                                        }
                                        try FileManager.default.copyItem(at: original, to: destination)
                                    }
                                    ok = true
                                    if !folders.contains(target.folder) { folders.append(target.folder) }
                                } catch {
                                    ok = false
                                }
                                if ok { succeeded += 1 } else { failed += 1 }
                            } else {
                                skipped += 1
                            }
                        } else if let rendered, var image = plan.finishing.apply(to: rendered) {
                            if let maxLongEdge = plan.maxLongEdge {
                                image = ExportFinishing.downscale(image, maxLongEdge: maxLongEdge) ?? image
                            }
                            do {
                                try FileManager.default.createDirectory(at: target.folder, withIntermediateDirectories: true)
                                try ExportPipeline.write(image, format: plan.format, to: target.folder.appendingPathComponent(target.fileName))
                                ok = true
                                if !folders.contains(target.folder) { folders.append(target.folder) }
                            } catch {
                                ok = false
                            }
                        }
                        if !plan.copiesOriginal { if ok { succeeded += 1 } else { failed += 1 } }
                        completed += 1
                        let done = completed
                        await MainActor.run { self.progress = (done, total) }
                    }
                }
                return (succeeded, failed, skipped, folders)
            }.value
            progress = nil
            let (succeeded, failed, skipped, folders) = result
            var message = failed == 0
                ? "Exported \(succeeded) file\(succeeded == 1 ? "" : "s")."
                : "Exported \(succeeded), failed \(failed)."
            if skipped > 0 {
                message += " Skipped \(skipped) with no camera JPG."
            }
            resultMessage = message
            if reveal, !folders.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(folders)
            }
        }
    }

    private static let jpgExtensions: Set<String> = ["jpg", "jpeg"]

    /// The photo's own file when it's a JPG; otherwise a JPG beside it with the same base name
    /// (the camera's half of a RAW+JPG pair), matched case-insensitively.
    private static func originalJPG(for source: URL) -> URL? {
        if jpgExtensions.contains(source.pathExtension.lowercased()) { return source }
        let folder = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent
        for ext in ["JPG", "jpg", "JPEG", "jpeg"] {
            let candidate = folder.appendingPathComponent(base).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}
