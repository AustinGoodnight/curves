import Foundation
import Observation
import PhotoCatalog
import SwiftData

// MARK: - Clip payloads

/// One copied stage — its kind/name/enabled state plus every field (mask included). Pasting it
/// always *adds* a new stage to the target rather than overwriting one, same "never overwrite,
/// always append" shape as applying a `Preset` (`StagesSidebarView.applyPreset(_:)`).
struct StageClip: Codable, Sendable {
    var kindRaw: Int
    var name: String
    var isEnabled: Bool
    var fields: StageFieldSnapshot

    /// What the pasted copy becomes. Scene/Single are structural (exactly one per owner, see
    /// `Stage`'s doc comment), so a copy of either lands as a plain `.custom` stage; every
    /// user-managed kind keeps its own kind, so a pasted gradient stays re-adjustable.
    var pastedKind: StageKind {
        let kind = StageKind(rawValue: kindRaw) ?? .custom
        return kind.isUserManaged ? kind : .custom
    }
}

/// A whole photo's edit — its Single stage, every custom/mask stage (kept separate, not flattened,
/// so masks stay paired with the adjustments they limit), and the asset-level fields that aren't
/// per-stage. Deliberately leaves out crop/straighten and spot/object removal: those are tied to
/// one frame's composition and content, not a look you'd carry to another shot. The Scene stage is
/// left out too — it's shared by every photo in the scene, and the target already has its own (or
/// none).
struct AllEditsClip: Codable, Sendable {
    var singleStage: StageFieldSnapshot
    var customStages: [StageClip]
    var exposure: Double?
    var boostAmount: Double?
    var neutralTemperature: Double?
    var neutralTint: Double?
    var whiteBalanceEnabled: Bool
    var sharpnessAmount: Double?
    var denoiseAmount: Double?
    var detailEnabled: Bool
    var lensCorrectionEnabled: Bool
    var lensCorrectionIntensity: Double?
}

enum EditClip: Codable, Sendable {
    case stage(StageClip)
    case allEdits(AllEditsClip)
}

/// A clip plus where it came from, for the slot chips' labels/tooltips.
struct EditClipEntry: Codable, Sendable {
    var clip: EditClip
    var sourceFileName: String
    var createdDate: Date

    /// "Stage “Warm Fade” from A7C05978.ARW" / "All edits from A7C05978.ARW".
    var summary: String {
        switch clip {
        case .stage(let stage): "Stage \u{201C}\(stage.name)\u{201D} from \(sourceFileName)"
        case .allEdits: "All edits from \(sourceFileName)"
        }
    }

    var symbolName: String {
        switch clip {
        case .stage: "square.on.square"
        case .allEdits: "square.stack.3d.up"
        }
    }
}

// MARK: - Clipboard + numbered slots

/// The editor's copy/paste: one unnamed clipboard (Copy Stage / Copy All Edits → Paste) plus nine
/// numbered slots — little quick-saves of an edit to paste back by number, lighter than naming a
/// `Preset` and meant for the "these twenty shots from the same light get the same treatment"
/// workflow. App-wide (one shared instance) so a copy made on one photo pastes onto any other, and
/// persisted to `~/Library/Application Support/Curves/editSlots.json` so slots survive relaunch —
/// same location/shape convention as `PresetBackup`/`KnownSessionFolders`.
@MainActor
@Observable
final class EditClipboard {
    static let shared = EditClipboard()
    static let slotNumbers = Array(1...9)

    private(set) var clipboard: EditClipEntry?
    private(set) var slots: [Int: EditClipEntry] = [:]

    private struct File: Codable {
        var clipboard: EditClipEntry?
        var slots: [Int: EditClipEntry]
    }

    private static var fileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("Curves", isDirectory: true).appendingPathComponent("editSlots.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL), let file = try? JSONDecoder().decode(File.self, from: data) {
            clipboard = file.clipboard
            slots = file.slots
        }
    }

    func setClipboard(_ entry: EditClipEntry) {
        clipboard = entry
        save()
    }

    func store(_ entry: EditClipEntry, inSlot slot: Int) {
        slots[slot] = entry
        save()
    }

    func clearSlot(_ slot: Int) {
        slots[slot] = nil
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(File(clipboard: clipboard, slots: slots)) else { return }
        try? FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

// MARK: - Capture

/// `stage`'s own values as a clip. Copying the Single stage folds the photo's decode-time exposure
/// (`PhotoAsset.editExposure`, which the Single stage's Exposure slider drives — see
/// `Stage.editExposure`'s doc comment) into the copy as a per-stage EV offset, so the pasted stage
/// carries the exposure the user actually saw on it.
func captureStageClip(_ stage: Stage, asset: PhotoAsset, defaultExposure: Double) -> EditClipEntry {
    var fields = StageFieldSnapshot(capturing: stage)
    if stage.kind == .single {
        fields.editExposure = combinedExposure(fields.editExposure, assetExposureOffset(asset, defaultExposure: defaultExposure))
    }
    let name = stage.kind == .single ? "Single" : stage.kind == .scene ? "Scene" : stage.name
    let clip = StageClip(kindRaw: stage.kindRaw, name: name, isEnabled: stage.isEnabled, fields: fields)
    return EditClipEntry(clip: .stage(clip), sourceFileName: asset.fileName, createdDate: Date())
}

func captureAllEditsClip(_ asset: PhotoAsset) -> EditClipEntry {
    let clip = AllEditsClip(
        singleStage: StageFieldSnapshot(capturing: asset.singleStage),
        customStages: asset.customStages.map {
            StageClip(kindRaw: $0.kindRaw, name: $0.name, isEnabled: $0.isEnabled, fields: StageFieldSnapshot(capturing: $0))
        },
        exposure: asset.editExposure,
        boostAmount: asset.editBoostAmount,
        neutralTemperature: asset.editNeutralTemperature,
        neutralTint: asset.editNeutralTint,
        whiteBalanceEnabled: asset.editWhiteBalanceEnabled,
        sharpnessAmount: asset.editSharpnessAmount,
        denoiseAmount: asset.editDenoiseAmount,
        detailEnabled: asset.editDetailEnabled,
        lensCorrectionEnabled: asset.editLensCorrectionEnabled,
        lensCorrectionIntensity: asset.editLensCorrectionIntensity
    )
    return EditClipEntry(clip: .allEdits(clip), sourceFileName: asset.fileName, createdDate: Date())
}

/// `asset`'s decode-time exposure as an offset from the as-shot default, in stops — the shape a
/// per-stage `Stage.editExposure` takes. `nil` when untouched.
func assetExposureOffset(_ asset: PhotoAsset, defaultExposure: Double) -> Double? {
    asset.editExposure.map { $0 - defaultExposure }
}

/// Sums two optional EV offsets, `nil` when the result is no change at all.
func combinedExposure(_ a: Double?, _ b: Double?) -> Double? {
    let total = (a ?? 0) + (b ?? 0)
    return total == 0 ? nil : total
}

// MARK: - Paste

/// Creates a new user-managed stage on `asset`, appended after its existing custom stages — owned
/// by `asset.stack` instead of `asset` itself when stacked, the same routing every "Add … Stage"
/// action in `StagesSidebarView` uses. Not inserted yet; the caller fills it in and inserts it.
func makeAppendedStage(kind: StageKind, name: String, on asset: PhotoAsset) -> Stage {
    let nextIndex = (asset.customStages.map(\.sortIndex).max() ?? -1) + 1
    if let stack = asset.stack {
        return Stage(kind: kind, name: name, stack: stack, sortIndex: nextIndex)
    }
    return Stage(kind: kind, name: name, asset: asset, sortIndex: nextIndex)
}

/// Dehaze only renders while the asset-level "Detail" group switch is on (see
/// `PhotoAsset.editDetailEnabled`) — and that switch is auto-managed, off until the group has
/// values. A preset/paste that brings Dehaze onto a photo with nothing in its Detail group would
/// otherwise land with that part silently bypassed, so turn the group on in exactly that case. A
/// photo whose Detail group already has values keeps whatever bypass state the user chose.
func enableDetailIfNeeded(for stage: Stage, on asset: PhotoAsset) {
    guard let dehaze = stage.editDehazeAmount, dehaze != 0, !asset.editDetailEnabled,
          asset.editSharpnessAmount == nil, asset.editDenoiseAmount == nil else { return }
    asset.editDetailEnabled = true
}

/// Applies `entry` to `asset` and returns the stage the editor should select afterwards. A copied
/// stage is appended as a new stage. "All edits" *replaces* the target's look — its Single stage
/// values, its asset-level fields, and its custom/mask stages (removed, then recreated from the
/// copy) — since appending a whole second look on top of an existing one would double it up.
@discardableResult
func pasteEditClip(_ entry: EditClipEntry, onto asset: PhotoAsset, context: ModelContext) -> Stage {
    switch entry.clip {
    case .stage(let clip):
        // A pasted Single/Scene becomes a custom stage — name it after where it came from so it
        // doesn't sit in the list looking like a second "Single".
        let isStructural = !(StageKind(rawValue: clip.kindRaw) ?? .custom).isUserManaged
        let name = isStructural ? "\(clip.name) from \(entry.sourceFileName)" : clip.name
        let stage = makeAppendedStage(kind: clip.pastedKind, name: name, on: asset)
        clip.fields.apply(to: stage)
        stage.isEnabled = clip.isEnabled
        context.insert(stage)
        enableDetailIfNeeded(for: stage, on: asset)
        return stage

    case .allEdits(let clip):
        asset.editExposure = clip.exposure
        asset.editBoostAmount = clip.boostAmount
        asset.editNeutralTemperature = clip.neutralTemperature
        asset.editNeutralTint = clip.neutralTint
        asset.editWhiteBalanceEnabled = clip.whiteBalanceEnabled
        asset.editSharpnessAmount = clip.sharpnessAmount
        asset.editDenoiseAmount = clip.denoiseAmount
        asset.editDetailEnabled = clip.detailEnabled
        asset.editLensCorrectionEnabled = clip.lensCorrectionEnabled
        asset.editLensCorrectionIntensity = clip.lensCorrectionIntensity

        let single = asset.singleStage
        clip.singleStage.apply(to: single)
        for existing in asset.customStages {
            context.delete(existing)
        }
        for (index, stageClip) in clip.customStages.enumerated() {
            let stage: Stage
            if let stack = asset.stack {
                stage = Stage(kind: stageClip.pastedKind, name: stageClip.name, stack: stack, sortIndex: index)
            } else {
                stage = Stage(kind: stageClip.pastedKind, name: stageClip.name, asset: asset, sortIndex: index)
            }
            stageClip.fields.apply(to: stage)
            stage.isEnabled = stageClip.isEnabled
            context.insert(stage)
        }
        // Flush the deletes now, so the stage list the caller rebuilds right after this (via
        // `activeStageStack(for:)`) can't still see the replaced stages.
        try? context.save()
        return single
    }
}
