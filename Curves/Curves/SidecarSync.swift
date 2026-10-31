import Foundation
import PhotoCatalog
import SwiftData

/// Builds and writes `asset`'s `.curve` sidecar, plus its scene/stack's `.scene`/`.stack` manifest
/// if it belongs to one. The one shared implementation behind both `EditHistory`'s debounced
/// value-edit write (`EditHistory.writeSidecars(for:)` calls straight through to this) and every
/// *structural* mutation site — stage add/delete/rename, version save/restore, rating/flag/color
/// label, scene/stack membership changes — which write immediately rather than waiting on
/// `EditHistory`'s 400ms settle, matching how those sites already bypass it for undo-history
/// purposes (`scheduleRender(..., history: nil)`).
@MainActor
func persistSidecars(for asset: PhotoAsset) {
    let curve = CurveSidecar(capturing: asset)
    let curveURL = asset.sidecarURL()
    Task { await SidecarWriter.shared.write(curve, to: curveURL) }

    if let scene = asset.scene, let session = asset.session {
        persistSidecar(for: scene, session: session)
    }
    if let stack = asset.stack, let session = asset.session {
        persistSidecar(for: stack, session: session)
    }
}

@MainActor
func persistSidecars(for assets: some Sequence<PhotoAsset>) {
    for asset in assets { persistSidecars(for: asset) }
}

@MainActor
func persistSidecar(for scene: PhotoScene, session: Session) {
    let sidecar = SceneSidecar(capturing: scene)
    let url = session.sceneManifestURL(sceneID: scene.id)
    Task { await SidecarWriter.shared.write(sidecar, to: url) }
}

@MainActor
func persistSidecar(for stack: PhotoStack, session: Session) {
    let sidecar = StackSidecar(capturing: stack)
    let url = session.stackManifestURL(stackID: stack.id)
    Task { await SidecarWriter.shared.write(sidecar, to: url) }
}

/// Deletes a scene/stack's manifest file from disk — callers must capture `session` (and, for
/// scenes, the member list they still need to update) *before* calling `modelContext.delete(...)`
/// on the row: a `.nullify` delete rule clears `photos`/`session` the instant the row is deleted, so
/// anything read from the model after that point is already gone.
@MainActor
func deleteSidecarManifest(for scene: PhotoScene, session: Session) {
    try? FileManager.default.removeItem(at: session.sceneManifestURL(sceneID: scene.id))
}

@MainActor
func deleteSidecarManifest(for stack: PhotoStack, session: Session) {
    try? FileManager.default.removeItem(at: session.stackManifestURL(stackID: stack.id))
}

/// A new, unedited `PhotoAsset` on the same file as `source` — same session and EXIF readouts,
/// `copyIndex` set so its sidecar and thumbnails stay apart from every other asset on that file.
/// Shared by "Duplicate Photo" and `CacheRebuilder`, which recreates copies from their
/// `.copyN.curve` sidecars. Inserts but doesn't save.
@MainActor
func makeCopyAsset(of source: PhotoAsset, copyIndex: Int, session: Session, context: ModelContext) -> PhotoAsset {
    let copy = PhotoAsset(
        filePath: source.filePath, bookmarkData: source.bookmarkData,
        fileName: source.fileName, fileExtension: source.fileExtension, session: session,
        importDate: source.importDate, captureDate: source.captureDate, fileSize: source.fileSize,
        pixelWidth: source.pixelWidth, pixelHeight: source.pixelHeight,
        cameraModel: source.cameraModel, lensModel: source.lensModel, iso: source.iso,
        shutterSpeed: source.shutterSpeed, aperture: source.aperture, focalLength: source.focalLength
    )
    copy.copyIndex = copyIndex
    context.insert(copy)
    return copy
}

/// "Duplicate Photo": a new asset on the same file carrying a full copy of `source`'s edit — base
/// fields (crop, white balance, spot/object removal…), rating/flag/label, its single stage and
/// every custom/mask stage — so the two can then be edited independently. A stacked photo's shared
/// stack stages are copied onto the duplicate as its *own* stages; the duplicate isn't stacked.
/// It stays in `source`'s scene (scene stages are shared by design). Version history isn't copied:
/// the duplicate starts its own.
@MainActor
func duplicatePhoto(_ source: PhotoAsset, context: ModelContext) -> PhotoAsset? {
    guard let session = source.session else { return nil }
    let siblings = (session.photos ?? []).filter { $0.filePath == source.filePath }
    let copy = makeCopyAsset(
        of: source, copyIndex: (siblings.map(\.copyIndex).max() ?? 0) + 1, session: session, context: context
    )

    AssetBaseFieldSnapshot(capturing: source).apply(to: copy)
    copy.ratingRaw = source.ratingRaw
    copy.flagRaw = source.flagRaw
    copy.colorLabelRaw = source.colorLabelRaw
    copy.scene = source.scene

    let sourceSingle = source.singleStage
    StageFieldSnapshot(capturing: sourceSingle).apply(to: copy.singleStage)
    copy.singleStage.isEnabled = sourceSingle.isEnabled
    for sourceStage in source.customStages {
        let stage = Stage(kind: sourceStage.kind, name: sourceStage.name, asset: copy, sortIndex: sourceStage.sortIndex)
        context.insert(stage)
        StageFieldSnapshot(capturing: sourceStage).apply(to: stage)
        stage.isEnabled = sourceStage.isEnabled
    }

    // Until the duplicate is first rendered, show the source's edited thumbnail rather than the
    // file's as-shot preview — they look identical at this point.
    if let thumbnail = ThumbnailCache.shared.image(for: source.cacheKey) {
        ThumbnailCache.shared.setImage(thumbnail, for: copy.cacheKey)
    }

    try? context.save()
    persistSidecars(for: copy)
    return copy
}

/// Removes a duplicate made by `duplicatePhoto(_:context:)` — the asset, its own stages (cascade)
/// and its `.copyN.curve` sidecar, so a library rebuild doesn't bring it back. Never deletes an
/// original (`copyIndex == 0`); the file itself is never touched.
@MainActor
func deleteDuplicate(_ copy: PhotoAsset, context: ModelContext) {
    guard copy.copyIndex > 0 else { return }
    let sidecar = copy.sidecarURL()
    let scene = copy.scene, session = copy.session
    context.delete(copy)
    try? context.save()
    try? FileManager.default.removeItem(at: sidecar)
    if let scene, let session { persistSidecar(for: scene, session: session) }
}
