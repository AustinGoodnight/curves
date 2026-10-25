import SwiftUI
import PhotoCatalog
import RawEngine

/// Exposure, Color Balance RGB's Contrast slider, Filmic RGB, and RGB Curve controls — a genuine
/// separate `View` type (not a computed property on `EditorView`) so dragging any one of these
/// sliders only re-diffs this cluster, not the color wheels, Temp/Tint/Chroma/Vibrance/Saturation/
/// Sharp/Dehaze faders, or Color Zones curve living in `ColorBalanceBarView`. See
/// `EditorRenderCoordinator`'s doc comment for why that split matters. White Balance, the Color
/// Balance wheels, Chroma, Vibrance, Filmic's Saturation, Sharpness, and Dehaze all live in
/// `ColorBalanceBarView` instead, as vertical faders next to the wheels — the sidebar/bar split
/// was never a strict module boundary; Contrast is the one Color Balance RGB field that stayed
/// here.
struct EditorSidebarView: View {
    let asset: PhotoAsset
    /// The stage currently selected in `StagesSidebarView` — the four kernel-module controls
    /// below (Color Balance RGB's Contrast, Filmic RGB, RGB Curve) read/write this stage's own
    /// values, blank-slate per stage. Detail stays bound to `asset` directly since it's a base
    /// param shared by the whole composite; Exposure is per-stage (see `exposureBinding`).
    let stage: Stage
    /// Cached active stage list, threaded through to `scheduleRender` — see
    /// `EditorView.activeStages`'s doc comment for why this isn't recomputed here.
    let activeStages: [Stage]
    let coordinator: EditorRenderCoordinator
    let history: EditHistory
    /// When on, this whole sidebar shows `LUTBrowserSidebar` instead of its controls.
    @Binding var isBrowsingLUTs: Bool
    @Environment(ColorSchemeStore.self) private var uiColors
    @AppStorage(AppSettingsKey.developerMode) private var developerMode = false
    /// Thumbnail renders for the Developer Mode "Film Simulation Styles" concepts — only ever
    /// populated while that panel is on screen.
    @State private var lutPreviewStore = LUTPreviewStore()
    /// The Curve section's Presets panel (header button) — expanded or not.
    @State private var isShowingCurvePresets = false
    /// Which of the stage's two stacked curves the Curve section is editing (header's 1|2).
    @State private var selectedCurve = 1
    /// Shared with `CurveWorkbench` (same key) — the header button flips it, the workbench lays out
    /// by it.
    @AppStorage(CurveWorkbench.collapsedKey) private var isCurveCollapsed = false

    /// Purely local UI state, not persisted: reopening the editor always starts closed, since
    /// "most of the time I leave it at default" was the whole reason for hiding these behind a
    /// dropdown in the first place.
    @State private var isToneMapperPopoverPresented = false

    /// The RGB Curve graph's height, proportional to the sidebar's current width so it grows/
    /// shrinks as the split is dragged instead of staying a fixed 260pt regardless of available
    /// room. `- 32` accounts for `body`'s `.padding()` (16pt each side); `0.65` keeps the curve
    /// closer to square than the full width would (a curve editor reads worse very wide and
    /// short); clamped to a sane range so a narrow or very wide sidebar doesn't produce something
    /// unusably short or absurdly tall.
    private func rgbCurveHeight(for sidebarWidth: CGFloat) -> CGFloat {
        min(max((sidebarWidth - 32) * 0.65, 200), 420)
    }

    var body: some View {
        // `GeometryReader` wrapping everything, read directly inline (`geo.size.width` below)
        // rather than round-tripped through a `PreferenceKey`/`.onPreferenceChange` — that
        // pattern has a background-measurement/one-frame-lag pitfall that left `rgbCurveHeight`
        // pinned to its initial value while the sidebar visibly resized around it. Reading
        // `geo.size.width` directly has no such lag: it's live for every layout pass, including
        // mid-drag on `HSplitView`'s divider.
        GeometryReader { geo in
            if isBrowsingLUTs {
                LUTBrowserSidebar(
                    actions: lutActions,
                    onRefresh: { prepareLUTPreviews() },
                    onClose: { isBrowsingLUTs = false }
                )
                .onAppear { prepareLUTPreviews() }
                .onChange(of: asset.filePath) { _, _ in prepareLUTPreviews() }
            } else {
                sidebarContent(width: geo.size.width)
            }
        }
        .frame(minWidth: 320, idealWidth: 420, maxWidth: 640)
    }

    private func sidebarContent(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Whole-image readout, not an editable control — no `section()` reset/enabled
                // chrome, just a plain caption label, matching how the per-module histogram
                // backdrops (`CurveEditorControl`'s) are captioned nowhere at all since they sit
                // behind a graph that's already self-explanatory; this needs the label since nothing
                // else on screen explains what it's showing.
                //
                // Color Graph (`ColorDensityWheel`) used to share this row — pulled out for now
                // (not deleted: `ColorDensityWheel.swift` is untouched, still a working, reusable
                // component) so Histogram can take the full row width and grow, instead of the two
                // splitting it.
                // Histogram / Waveform / Vectorscope / Zones, one at a time — see `PhotoDataPanel`.
                PhotoDataPanel(coordinator: coordinator)
                // Exposure (per stage — see `exposureBinding`) and Contrast (a Color Balance RGB
                // field, per-stage) sit together as the basic tone controls.
                section(nil) {
                    // `trackStyle: .hairline, thumbShape: .diamond` — the "Hairline · Diamond"
                    // style picked from the comparison row below, now live on the real controls.
                    slider(
                        "Exposure", value: exposureBinding,
                        range: -4...4, resetValue: exposureResetValue,
                        ticks: [-4, -3, -2, -1, 0, 1, 2, 3, 4], trackStyle: .hairline, thumbShape: .diamond
                    )
                    // Contrast's "Ramp Mapping" visualization (from the Developer Mode comparison in
                    // `ImageAwareControls.swift`), without its gradient ramps — just the lines
                    // joining each tone to where contrast moves it, pivoting on middle grey — plus
                    // this photo's own darkest/brightest tones, which also move with Exposure.
                    ContrastRampMapping(
                        value: contrastBinding, showsRamps: false,
                        histogram: coordinator.luminanceHistogram, stats: coordinator.toneStats
                    )
                }
                // Developer Mode only — photo-aware Exposure and White Balance candidates from
                // `ImageAwareControls.swift`, bound to the real fields and fed live render data, so
                // they can be judged on actual photos.
                if developerMode {
                    devComparisonPanel("Exposure Styles") {
                        styleOption("A · Clip-Warning Ends") {
                            ExposureClipEndsSlider(
                                value: exposureBinding, range: -4...4,
                                resetValue: exposureResetValue, stats: coordinator.toneStats
                            )
                        }
                        styleOption("B · Histogram Track") {
                            ExposureHistogramTrack(
                                value: exposureBinding, range: -4...4, resetValue: exposureResetValue,
                                histogram: coordinator.luminanceHistogram, stats: coordinator.toneStats
                            )
                        }
                        styleOption("C · Scrub + Sparkline") {
                            ExposureScrubSparkline(
                                value: exposureBinding, range: -4...4, resetValue: exposureResetValue,
                                histogram: coordinator.luminanceHistogram, stats: coordinator.toneStats
                            )
                        }
                    }
                    devComparisonPanel("Contrast Styles") {
                        styleOption("A · Pivot Line (drag up/down, ⇧ = fine)") {
                            ContrastPivotGraph(value: contrastBinding, histogram: coordinator.luminanceHistogram)
                        }
                        styleOption("B · Tone Spread") {
                            ContrastToneSpread(value: contrastBinding, histogram: coordinator.luminanceHistogram)
                        }
                        styleOption("C · Ramp Mapping") {
                            ContrastRampMapping(value: contrastBinding)
                        }
                    }
                    devComparisonPanel("Detail Styles") {
                        styleOption("A · Knobs + Close-Up (drag a knob)") {
                            DetailStyleLayout(style: .knobsCloseUp, bindings: detailBindings, previewImage: coordinator.previewImage)
                        }
                        styleOption("B · Hairline Rows") {
                            DetailStyleLayout(style: .hairlineRows, bindings: detailBindings, previewImage: coordinator.previewImage)
                        }
                        styleOption("C · Strength Steps") {
                            DetailStyleLayout(style: .strengthSteps, bindings: detailBindings, previewImage: coordinator.previewImage)
                        }
                        styleOption("D · Close-Up Header") {
                            DetailStyleLayout(style: .closeUpHeader, bindings: detailBindings, previewImage: coordinator.previewImage)
                        }
                    }
                    devComparisonPanel("Color Intensity Knob Layouts") {
                        Text("Visualization on top, rotary knobs below — all drive the real controls.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        styleOption("A · Scope + Bipolar Knobs") {
                            IntensityKnobLayout(style: .scopeBipolar, bindings: colorIntensityBindings,
                                                vectorscope: coordinator.vectorscopeImage, photoColor: dominantPhotoColor(coordinator.toneStats))
                        }
                        styleOption("B · Response Curve + Bipolar Knobs") {
                            IntensityKnobLayout(style: .curveBipolar, bindings: colorIntensityBindings,
                                                vectorscope: coordinator.vectorscopeImage, photoColor: dominantPhotoColor(coordinator.toneStats))
                        }
                        styleOption("C · Before/After Swatches + Tinted-Ring Knobs") {
                            IntensityKnobLayout(style: .swatchesTinted, bindings: colorIntensityBindings,
                                                vectorscope: coordinator.vectorscopeImage, photoColor: dominantPhotoColor(coordinator.toneStats))
                        }
                        styleOption("D · Scope + Classic Knobs") {
                            IntensityKnobLayout(style: .scopeClassic, bindings: colorIntensityBindings,
                                                vectorscope: coordinator.vectorscopeImage, photoColor: dominantPhotoColor(coordinator.toneStats))
                        }
                    }
                    devComparisonPanel("Color Intensity Styles") {
                        Text("All five drive the real Chroma / Vibrance / Saturation below.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        styleOption("1 · Response Curve (muted → vivid)") {
                            IntensityResponseCurve(bindings: colorIntensityBindings)
                        }
                        styleOption("2 · Photo-Color Tracks") {
                            IntensityPhotoTracks(bindings: colorIntensityBindings, photoColor: dominantPhotoColor(coordinator.toneStats))
                        }
                        styleOption("3 · Scope-Linked") {
                            IntensityScopeLinked(bindings: colorIntensityBindings, vectorscope: coordinator.vectorscopeImage)
                        }
                        styleOption("4 · Bipolar Rows") {
                            IntensityBipolarRows(bindings: colorIntensityBindings)
                        }
                        styleOption("5 · Intensity Pad (x = vibrance, y = saturation)") {
                            IntensityPad(bindings: colorIntensityBindings, photoColor: dominantPhotoColor(coordinator.toneStats))
                        }
                    }
                    devComparisonPanel("Curve Editor Styles") {
                        Text("All six edit the real RGB curve below.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        styleOption("1 · Region Sliders") {
                            CurveRegionSliders(points: curvePointsBinding, histogram: coordinator.luminanceHistogram)
                        }
                        styleOption("2 · Targeted Drag (hover a tone, drag up/down; double-click resets)") {
                            CurveTargetedDrag(points: curvePointsBinding, histogram: coordinator.luminanceHistogram)
                        }
                        styleOption("3 · Zone Grid") {
                            CurveZoneGrid(points: curvePointsBinding, histogram: coordinator.luminanceHistogram)
                        }
                        styleOption("4 · Ramp Preview") {
                            CurveRampPreview(points: curvePointsBinding, histogram: coordinator.luminanceHistogram)
                        }
                        styleOption("5 · Refined Points") {
                            CurveRefinedPoints(points: curvePointsBinding, histogram: coordinator.luminanceHistogram)
                        }
                        styleOption("6 · Presets + Amount") {
                            CurvePresets(points: curvePointsBinding, histogram: coordinator.luminanceHistogram)
                        }
                    }
                    devComparisonPanel("Film Simulation Styles") {
                        HStack {
                            Text("Previews use a snapshot of this photo without its LUT.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Button {
                                prepareLUTPreviews()
                            } label: {
                                Label("Refresh", systemImage: "arrow.clockwise").font(.caption2)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        styleOption("1 · Contact Sheet") { LUTContactSheet(actions: lutActions) }
                        styleOption("2 · Hover Preview List (hover = preview on photo, click = keep)") {
                            LUTHoverPreviewList(actions: lutActions)
                        }
                        styleOption("3 · Filmstrip + Strength") { LUTFilmstripStrength(actions: lutActions) }
                        styleOption("4 · Crossfade A ⟷ B") { LUTCrossfade(actions: lutActions) }
                        styleOption("5 · Blend Pad (x = A↔B, y = strength)") { LUTBlendPad(actions: lutActions) }
                        styleOption("6 · Split Compare") { LUTSplitCompare(actions: lutActions) }
                        styleOption("7 · Film Roll Shuffle (drag / ‹ › to shuffle; the middle roll loads)") {
                            LUTFilmRollShuffle(actions: lutActions)
                        }
                    }
                    .onAppear { prepareLUTPreviews() }
                    .onChange(of: asset.filePath) { _, _ in prepareLUTPreviews() }
                    devComparisonPanel("White Balance Styles") {
                        styleOption("A · As-Shot Marker") {
                            WhiteBalanceAsShotSliders(
                                temperature: temperatureBinding, tint: tintBinding,
                                asShotTemperature: coordinator.renderer.defaultNeutralTemperature,
                                asShotTint: coordinator.renderer.defaultNeutralTint
                            )
                        }
                        styleOption("B · Cast Meter") {
                            WhiteBalanceCastMeter(
                                temperature: temperatureBinding, tint: tintBinding,
                                asShotTemperature: coordinator.renderer.defaultNeutralTemperature,
                                asShotTint: coordinator.renderer.defaultNeutralTint,
                                stats: coordinator.toneStats
                            )
                        }
                    }
                }
                // Filmic and AgX are alternative tone mappers for the same pipeline slot (see
                // `RawImageRenderer.applyStage(_:to:)`), so a single 3-way picker replaces what
                // used to be Filmic's own bespoke on/off button — "choose one of the other" reads
                // more honestly as one picker than two independently-toggleable rows that happen
                // to fight over the same slot. The picker is `ToneMapperCurveCarousel` (chosen from
                // the Developer Mode comparison of `ToneMapperPickerStyles.swift`) — the selected
                // mode's tone curve, with ‹ › to step between them. The chevron popover pattern is unchanged
                // (same "hide it, most of the time I leave it at default" reasoning as before),
                // just showing whichever module's sliders match the current picker selection.
                VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Tone Mapping", enabled: nil)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        // No background of its own — this row's recessed fill below is the box.
                        ToneMapperCurveCarousel(selection: toneMapperBinding, drawsBackground: false)

                        if toneMapper(for: stage) != .off {
                            Button {
                                isToneMapperPopoverPresented = true
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .popover(isPresented: $isToneMapperPopoverPresented) {
                                if toneMapper(for: stage) == .filmic {
                                    let d = FilmicRGBParameters.darktableDefault
                                    VStack(alignment: .leading, spacing: 10) {
                                        slider(
                                            "White EV", value: stageBind(\.editFilmicWhitePointSource, fallback: d.whitePointSource, module: filmicGate),
                                            range: 2...8, resetValue: d.whitePointSource,
                                            ticks: [2, 3, 4, 5, 6, 7, 8]
                                        )
                                        slider(
                                            "Black EV", value: stageBind(\.editFilmicBlackPointSource, fallback: d.blackPointSource, module: filmicGate),
                                            range: -14 ... -2, resetValue: d.blackPointSource,
                                            ticks: [-14, -12, -10, -8, -6, -4, -2]
                                        )
                                        slider(
                                            "Contrast", value: stageBind(\.editFilmicContrast, fallback: d.contrast, module: filmicGate),
                                            range: 0.5...2, resetValue: d.contrast,
                                            ticks: [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
                                        )
                                        slider(
                                            "Latitude", value: stageBind(\.editFilmicLatitude, fallback: d.latitude, module: filmicGate),
                                            range: 0.01...80, resetValue: d.latitude,
                                            ticks: [0, 20, 40, 60, 80]
                                        )
                                        slider(
                                            "Balance", value: stageBind(\.editFilmicBalance, fallback: d.balance, module: filmicGate),
                                            range: -50...50, resetValue: d.balance,
                                            ticks: [-50, -25, 0, 25, 50]
                                        )
                                    }
                                    .padding()
                                    .frame(width: 260)
                                } else {
                                    let d = AgXParameters.darktableDefault
                                    VStack(alignment: .leading, spacing: 10) {
                                        slider(
                                            "White EV", value: stageBind(\.editAgXWhitePointSource, fallback: d.whiteRelativeEV, module: agxGate),
                                            range: 2...12, resetValue: d.whiteRelativeEV,
                                            ticks: [2, 4, 6, 8, 10, 12]
                                        )
                                        slider(
                                            "Black EV", value: stageBind(\.editAgXBlackPointSource, fallback: d.blackRelativeEV, module: agxGate),
                                            range: -16 ... -2, resetValue: d.blackRelativeEV,
                                            ticks: [-16, -12, -8, -4, -2]
                                        )
                                        slider(
                                            "Contrast", value: stageBind(\.editAgXContrast, fallback: d.contrast, module: agxGate),
                                            range: 1...6, resetValue: d.contrast,
                                            ticks: [1, 2, 3, 4, 5, 6]
                                        )
                                        slider(
                                            "Slope", value: stageBind(\.editAgXSlope, fallback: d.lookSlope, module: agxGate),
                                            range: 0...2, resetValue: d.lookSlope,
                                            ticks: [0, 0.5, 1, 1.5, 2]
                                        )
                                        slider(
                                            "Lift", value: stageBind(\.editAgXLift, fallback: d.lookLift, module: agxGate),
                                            range: -0.5...0.5, resetValue: d.lookLift,
                                            ticks: [-0.5, -0.25, 0, 0.25, 0.5]
                                        )
                                        slider(
                                            "Brightness", value: stageBind(\.editAgXBrightness, fallback: d.lookBrightness, module: agxGate),
                                            range: 0.25...4, resetValue: d.lookBrightness,
                                            ticks: [0.25, 1, 2, 3, 4]
                                        )
                                        slider(
                                            "Saturation", value: stageBind(\.editAgXSaturation, fallback: d.lookSaturation, module: agxGate),
                                            range: 0...2, resetValue: d.lookSaturation,
                                            ticks: [0, 0.5, 1, 1.5, 2]
                                        )
                                        slider(
                                            "Hue Preservation", value: stageBind(\.editAgXHueMix, fallback: d.lookHueMixRatio, module: agxGate),
                                            range: 0...1, resetValue: d.lookHueMixRatio,
                                            ticks: [0, 0.25, 0.5, 0.75, 1]
                                        )
                                    }
                                    .padding()
                                    .frame(width: 260)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
                // `uiColors.recessedTrackBackground` — the same fixed dark fill every slider track
                // and the Curve graph use, so this row reads as one more recessed panel in the same
                // family instead of its own, differently-styled control. The carousel
                // itself carries the on/off/which-module signal now, so there's no separate
                // foreground-color toggle state to apply to the row as a whole.
                .background(uiColors.recessedTrackBackground, in: RoundedRectangle(cornerRadius: 8))
                }
                // Developer Mode only — every candidate visualization from
                // `ToneMapperPickerStyles.swift`, all live and bound to the same selection, so one
                // can be picked. (Also shown in the Component Gallery.)
                if developerMode {
                    devComparisonPanel("Tone Mapper Styles") {
                        styleOption("1 · Sliding Pill") { ToneMapperSlidingPill(selection: toneMapperBinding) }
                        styleOption("2 · Curve Tiles") { ToneMapperCurveTiles(selection: toneMapperBinding) }
                        styleOption("3 · Rolloff Strips") { ToneMapperRolloffStrips(selection: toneMapperBinding) }
                        styleOption("4 · Underline Tabs") { ToneMapperUnderlineTabs(selection: toneMapperBinding) }
                        styleOption("5 · Stoplight Dots") { ToneMapperStoplightDots(selection: toneMapperBinding) }
                        styleOption("6 · Curve Carousel") { ToneMapperCurveCarousel(selection: toneMapperBinding) }
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    // One flowing row — "Curve", the 1|2 curve switcher, reset and compact toggle on
                    // the left; Presets and the module toggle on the right; "Preserve Color" between
                    // them, collapsing to just its dot (with a tooltip) when the sidebar is too narrow
                    // for the label. (It used to be pinned dead-center in a ZStack, which stopped
                    // fitting once the 1|2 switcher joined the left cluster.)
                    HStack(spacing: 4) {
                        sectionTitle("Curve", enabled: stageBoolBind(\.editRGBCurveEnabled))
                        curveSwitcher
                        resetButton(disabled: !rgbCurveHasAdjustments(stage), action: {
                            resetRGBCurve(stage)
                            scheduleRender(for: asset, activeStages: activeStages, coordinator: coordinator, history: history)
                        })
                        Button {
                            isCurveCollapsed.toggle()
                        } label: {
                            Image(systemName: isCurveCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(isCurveCollapsed ? "Show the full curve editor" : "Compact curve — just the graph")
                        Spacer(minLength: 6)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                Text("Preserve Color")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                StoplightToggle(isOn: preserveColorsBinding)
                            }
                            StoplightToggle(isOn: preserveColorsBinding)
                                .help("Preserve Color")
                        }
                        Spacer(minLength: 6)
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { isShowingCurvePresets.toggle() }
                        } label: {
                            HStack(spacing: 3) {
                                Text("Presets").font(.caption)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                                    .rotationEffect(.degrees(isShowingCurvePresets ? 180 : 0))
                            }
                            .foregroundStyle(isShowingCurvePresets ? Color.primary : Color.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                isShowingCurvePresets ? Color.white.opacity(0.12) : Color.clear,
                                in: Capsule()
                            )
                            .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .help("Start from a common curve shape")
                        StoplightToggle(isOn: stageBoolBind(\.editRGBCurveEnabled))
                    }
                    if isShowingCurvePresets {
                        CurvePresetChips(points: curvePointsBinding)
                            .id(selectedCurve)
                            .padding(10)
                            .background(uiColors.recessedTrackBackground, in: RoundedRectangle(cornerRadius: 8))
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    // Targeted Drag (or Refined Points) on the Zone Grid, with the Ramp Preview under
                    // it — see `CurveWorkbench`. Same write path as before via `curvePointsBinding`.
                    CurveWorkbench(
                        points: curvePointsBinding, histogram: coordinator.luminanceHistogram,
                        height: rgbCurveHeight(for: width)
                    )
                    .id(selectedCurve)
                    // A precise numeric nudge, separate from dragging the graph's own bottom-left
                    // endpoint — small range ("slightly") since this is meant for a fine trim, not
                    // a replacement for Filmic's much wider Black EV control.
                    slider(
                        "Black Lift Precise", value: stageBind(\.editRGBCurveBlackLift, fallback: 0, module: rgbCurveGate),
                        range: 0...0.15, resetValue: 0, ticks: [0, 0.05, 0.1, 0.15]
                    )
                    // Chroma / Vibrance / Saturation — layout C's knobs from the Developer Mode
                    // comparison (`ColorIntensityConcepts.swift`), without its before/after swatches:
                    // three knobs whose rings shade grey → the photo's own color. Same fields and module syncing as before
                    // (`colorIntensityBindings`); no on/off switch — `balanceGate`/`colorBalanceGate`
                    // auto-sync.
                    IntensityKnobLayout(
                        style: .swatchesTinted, bindings: colorIntensityBindings,
                        vectorscope: nil, photoColor: dominantPhotoColor(coordinator.toneStats),
                        showsVisualization: false
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    .background(uiColors.recessedTrackBackground, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.top, 4)
                    // Sharpness / Dehaze / Denoise / Lens — "Close-Up Header" from the Developer Mode
                    // comparison (`DetailStyles.swift`): these effects are invisible at fit-to-window
                    // size, so a close-up of the live render sits above four hairline sliders, its spot
                    // picked with stoplight dots (Detail / Smooth / Corner, found automatically) and
                    // jumping to whichever control is being dragged. Same fields, `detailGate` syncing
                    // and lens on/off-at-zero behavior as before (`detailBindings`).
                    DetailStyleLayout(style: .closeUpHeader, bindings: detailBindings, previewImage: coordinator.previewImage)
                        .padding(.top, 8)
                }
            }
            .padding()
        }
        .background(uiColors.sidebarBackground)
        .toggleStyle(.switch)
        .disabled(!coordinator.isReady)
    }

    /// The Off/Filmic/AgX selection — shared by the segmented `Picker` and every candidate style in
    /// the "Tone Mapper Styles" comparison panel.
    private var toneMapperBinding: Binding<ToneMapper> {
        Binding(
            get: { toneMapper(for: stage) },
            set: { newValue in
                setToneMapper(stage, to: newValue)
                scheduleRender(for: asset, activeStages: activeStages, coordinator: coordinator, history: history)
            }
        )
    }

    /// A Developer Mode comparison panel — dashed outline so it reads as "not part of the real UI".
    private func devComparisonPanel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle(title, enabled: nil)
            content()
        }
        .padding(12)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(Color.white.opacity(0.2))
        )
    }

    /// One labeled candidate inside a `devComparisonPanel`.
    private func styleOption<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            content()
        }
    }

    /// "1 | 2" — which stacked curve the section edits. A small dot under a number marks a curve
    /// that actually has a shape (so a shaped curve 2 is visible while you're on 1, and vice versa);
    /// straight curves aren't rendered at all (`rgbCurveParameters`/`rgbCurve2Parameters`).
    private var curveSwitcher: some View {
        HStack(spacing: 0) {
            ForEach([1, 2], id: \.self) { number in
                let isSelected = selectedCurve == number
                let isShaped = number == 1
                    ? !isIdentityCurve(rgbCurvePoints(for: stage))
                    : !isIdentityCurve(rgbCurve2Points(for: stage))
                Button {
                    selectedCurve = number
                } label: {
                    Text("\(number)")
                        .font(.caption2.weight(isSelected ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .frame(width: 18, height: 16)
                        .background(isSelected ? Color.white.opacity(0.14) : Color.clear, in: Capsule())
                        .overlay(alignment: .bottom) {
                            if isShaped {
                                Circle().fill(uiColors.accentColor).frame(width: 3, height: 3).offset(y: 3)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(number == 1 ? "Curve 1" : "Curve 2 — applied after curve 1")
            }
        }
        .padding(2)
        .background(uiColors.recessedTrackBackground, in: Capsule())
    }

    private var preserveColorsBinding: Binding<Bool> {
        Binding(
            get: { stage.editRGBCurvePreserveColors ?? true },
            set: { newValue in
                let hadAdjustments = rgbCurveGate.hasAdjustments()
                stage.editRGBCurvePreserveColors = newValue
                syncModuleEnabled(rgbCurveGate, hadAdjustments: hadAdjustments)
                scheduleRender(for: asset, activeStages: activeStages, coordinator: coordinator, history: history)
            }
        )
    }

    /// The selected curve's points (1 or 2, per the header switcher) — used by `CurveWorkbench`,
    /// the Presets panel, and the Developer Mode curve concepts (flatten, keep the module switch
    /// synced, render).
    private var curvePointsBinding: Binding<[SIMD2<Double>]> {
        Binding(
            get: { selectedCurve == 2 ? rgbCurve2Points(for: stage) : rgbCurvePoints(for: stage) },
            set: { newPoints in
                let hadAdjustments = rgbCurveGate.hasAdjustments()
                let flat = newPoints.flatMap { [$0.x, $0.y] }
                if selectedCurve == 2 {
                    stage.editRGBCurve2Points = flat
                } else {
                    stage.editRGBCurvePoints = flat
                }
                syncModuleEnabled(rgbCurveGate, hadAdjustments: hadAdjustments)
                scheduleRender(for: asset, activeStages: activeStages, coordinator: coordinator, history: history)
            }
        )
    }

    /// The real Chroma / Vibrance / Saturation bindings (with `balanceGate`/`colorBalanceGate`
    /// module syncing) — for the sidebar's color intensity panel and its Developer Mode concepts.
    private var colorIntensityBindings: ColorIntensityBindings {
        ColorIntensityBindings(
            chroma: stageBind(\.editColorBalanceChromaGlobal, fallback: 0, module: balanceGate, masterModule: colorBalanceGate),
            vibrance: stageBind(\.editColorBalanceVibrance, fallback: 0, module: balanceGate, masterModule: colorBalanceGate),
            saturation: stageBind(
                \.editFilmicSaturation, fallback: FilmicRGBParameters.darktableDefault.saturation,
                module: balanceGate, masterModule: colorBalanceGate
            ),
            saturationDefault: FilmicRGBParameters.darktableDefault.saturation
        )
    }

    /// The real Sharpness / Dehaze / Denoise / Lens bindings (with `detailGate` syncing and lens
    /// on/off-at-zero) — for the sidebar's detail panel and its Developer Mode concepts.
    private var detailBindings: DetailBindings {
        DetailBindings(
            sharpness: coordinator.isReady && coordinator.renderer.isSharpnessSupported
                ? bind(\.editSharpnessAmount, fallback: coordinator.renderer.defaultSharpnessAmount, module: detailGate)
                : nil,
            sharpnessDefault: coordinator.renderer.defaultSharpnessAmount,
            dehaze: stageBind(\.editDehazeAmount, fallback: 0, module: detailGate),
            denoise: bind(\.editDenoiseAmount, fallback: 0, module: detailGate),
            lens: Binding(
                get: { asset.editLensCorrectionEnabled ? (asset.editLensCorrectionIntensity ?? 1) : 0 },
                set: { newValue in
                    asset.editLensCorrectionEnabled = newValue > 0
                    asset.editLensCorrectionIntensity = newValue
                    scheduleRender(for: asset, activeStages: activeStages, coordinator: coordinator, history: history)
                }
            )
        )
    }

    private var lutActions: LUTConceptActions {
        LUTConceptActions(
            asset: asset, stage: stage, activeStages: activeStages, coordinator: coordinator,
            history: history, store: lutPreviewStore
        )
    }

    /// (Re)renders the no-LUT base image the Film Simulation concepts preview against.
    private func prepareLUTPreviews() {
        lutPreviewStore.prepareBase(
            url: asset.resolvedURL(),
            baseParams: rawBaseParameters(for: asset),
            stageStack: activeStages.map { stageParameters(for: $0, detailEnabled: asset.editDetailEnabled) }
        )
    }

    /// Per stage: the Single stage drives the asset's decode-time `CIRAWFilter` exposure (absolute,
    /// resetting to the as-shot default); every other stage drives its own post-decode EV offset
    /// (`Stage.editExposure`, resetting to 0) — see that field's doc comment for why the split.
    private var exposureBinding: Binding<Double> {
        stage.kind == .single
            ? bind(\.editExposure, fallback: coordinator.renderer.defaultExposure)
            : stageBind(\.editExposure, fallback: 0)
    }

    private var exposureResetValue: Double {
        stage.kind == .single ? coordinator.renderer.defaultExposure : 0
    }

    private var contrastBinding: Binding<Double> {
        stageBind(\.editColorBalanceContrast, fallback: 0, module: colorBalanceGate)
    }

    private var temperatureBinding: Binding<Double> {
        bind(\.editNeutralTemperature, fallback: coordinator.renderer.defaultNeutralTemperature, module: whiteBalanceGate)
    }

    private var tintBinding: Binding<Double> {
        bind(\.editNeutralTint, fallback: coordinator.renderer.defaultNeutralTint, module: whiteBalanceGate)
    }

    /// `module`, when passed, keeps that module's own bypass switch synced — same as `stageBind`.
    private func bind(
        _ keyPath: ReferenceWritableKeyPath<PhotoAsset, Double?>, fallback: Double, module: ModuleGate? = nil
    ) -> Binding<Double> {
        Binding(
            get: { asset[keyPath: keyPath] ?? fallback },
            set: { newValue in
                let hadAdjustments = module?.hasAdjustments()
                asset[keyPath: keyPath] = newValue
                if let module, let hadAdjustments {
                    syncModuleEnabled(module, hadAdjustments: hadAdjustments)
                }
                scheduleRender(for: asset, activeStages: activeStages, coordinator: coordinator, history: history)
            }
        )
    }

    /// `module`, when passed, keeps that module's own bypass switch synced to whether it still has
    /// adjustments after this particular field's write — see `syncModuleEnabled`'s doc comment.
    /// `masterModule`, when passed, is synced in addition to `module` — see
    /// `ColorBalanceBarView.stageBind`'s doc comment (the Balance knobs need both their own inner
    /// switch and Color Balance RGB's outer one kept in sync).
    private func stageBind(
        _ keyPath: ReferenceWritableKeyPath<Stage, Double?>, fallback: Double, module: ModuleGate? = nil,
        masterModule: ModuleGate? = nil
    ) -> Binding<Double> {
        Binding(
            get: { stage[keyPath: keyPath] ?? fallback },
            set: { newValue in
                let hadAdjustments = module?.hasAdjustments()
                let hadMasterAdjustments = masterModule?.hasAdjustments()
                stage[keyPath: keyPath] = newValue
                if let module, let hadAdjustments {
                    syncModuleEnabled(module, hadAdjustments: hadAdjustments)
                }
                if let masterModule, let hadMasterAdjustments {
                    syncModuleEnabled(masterModule, hadAdjustments: hadMasterAdjustments)
                }
                scheduleRender(for: asset, activeStages: activeStages, coordinator: coordinator, history: history)
            }
        )
    }

    /// The Color Balance RGB module's own bypass switch has no `StoplightToggle` of its own in the
    /// UI (see `Stage.editColorBalanceEnabled`'s doc comment) — Contrast is the one field gated
    /// only by it (no Wheels/Balance sub-group), so this keeps it in sync purely for the render-cost
    /// savings `syncModuleEnabled` documents, invisibly to the user.
    private var colorBalanceGate: ModuleGate {
        ModuleGate(hasAdjustments: { colorBalanceHasAdjustments(stage) }, setEnabled: { stage.editColorBalanceEnabled = $0 })
    }

    private var filmicGate: ModuleGate {
        ModuleGate(hasAdjustments: { filmicHasAdjustments(stage) }, setEnabled: { stage.editFilmicEnabled = $0 })
    }

    private var agxGate: ModuleGate {
        ModuleGate(hasAdjustments: { agxHasAdjustments(stage) }, setEnabled: { stage.editAgXEnabled = $0 })
    }

    private var balanceGate: ModuleGate {
        ModuleGate(hasAdjustments: { balanceGroupHasAdjustments(stage) }, setEnabled: { stage.editBalanceEnabled = $0 })
    }

    private var whiteBalanceGate: ModuleGate {
        ModuleGate(hasAdjustments: { whiteBalanceHasAdjustments(asset) }, setEnabled: { asset.editWhiteBalanceEnabled = $0 })
    }

    private var detailGate: ModuleGate {
        ModuleGate(
            hasAdjustments: { detailHasAdjustments(asset: asset, stage: stage) },
            setEnabled: { asset.editDetailEnabled = $0 }
        )
    }

    private var rgbCurveGate: ModuleGate {
        ModuleGate(hasAdjustments: { rgbCurveHasAdjustments(stage) }, setEnabled: { stage.editRGBCurveEnabled = $0 })
    }

    private func stageBoolBind(_ keyPath: ReferenceWritableKeyPath<Stage, Bool>) -> Binding<Bool> {
        Binding(
            get: { stage[keyPath: keyPath] },
            set: { newValue in
                stage[keyPath: keyPath] = newValue
                scheduleRender(for: asset, activeStages: activeStages, coordinator: coordinator, history: history)
            }
        )
    }
}
