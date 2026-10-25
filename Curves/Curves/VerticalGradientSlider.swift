import AppKit
import SwiftUI

/// A vertical fader whose full track is always painted with a fixed 3-stop gradient (cool→neutral
/// →warm, or green→neutral→magenta) rather than a value-driven fill — the color itself communicates
/// direction before the reader even looks at the number, matching how Lightroom/Capture One paint
/// their own White Balance sliders. Unlike `MinimalSlider` there's no separate filled segment,
/// since the whole track's color already encodes position; the thumb is just a thin bar riding on
/// top. Bottom of the track is `range.lowerBound`, top is `range.upperBound`.
///
/// Double-click and Shift-drag work the same way as `MinimalSlider` — see its doc comment for why
/// double-click writes a literal number rather than clearing the field, and why Shift-fine-drag is
/// computed from the previous drag event rather than the gesture's start.
struct VerticalGradientSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let gradient: Gradient
    var resetValue: Double? = nil
    /// `false` (default) draws the thin full-width bar described above. `true` swaps in the same
    /// rotated-square diamond `MinimalSlider`'s `.diamond` thumb style uses, for faders opting into
    /// that look (Chr/Vib/Sat in `ColorBalanceBarView`) instead of the bar.
    var diamondThumb: Bool = false

    @State private var previousDragY: CGFloat? = nil
    /// Where inside the thumb the drag grabbed it, so the thumb doesn't jump its own center to the
    /// pointer on mouse-down — 0 for a click on the bare track, which still jumps there.
    @State private var grabOffset: CGFloat = 0
    /// This control's identity as an arrow-key nudge target — see `ControlNudge`.
    @State private var nudgeID = UUID()
    /// Optional so a preview/gallery host without the app's color store still renders.
    @Environment(ColorSchemeStore.self) private var uiColors: ColorSchemeStore?

    private let trackWidth: CGFloat = 18
    private let thumbHeight: CGFloat = 6
    /// Matches `MinimalSlider`'s own diamond sizing exactly (`thumbDiameter * 0.72`, where
    /// `thumbDiameter` there is 14) so the shape reads identically wherever it's used.
    private let diamondSide: CGFloat = 14 * 0.72
    private let fineFactor: CGFloat = 0.2
    /// A little larger than the thumb itself, so a grab near its edge still counts as grabbing it.
    private let thumbGrabRadius: CGFloat = 10

    private var nudge: ControlNudge.Handler {
        ControlNudge.linearHandler(value: $value, range: range)
    }

    var body: some View {
        let isNudgeTarget = ControlNudge.shared.activeID == nudgeID
        let _ = ControlNudge.shared.refresh(nudgeID, handler: nudge)
        GeometryReader { geo in
            let height = geo.size.height
            let thumbY = (1 - fraction(for: value)) * height

            ZStack(alignment: .top) {
                // A hairline border on the track itself — without it, a gradient whose end color
                // sits close to `Color.sidebarBackground` (e.g. `detailIntensity`'s dark-gray
                // bottom stop) visually blends into the background near that end, reading as a
                // shorter track than a vivid-end gradient's (e.g. `colorIntensity`'s reds/blues)
                // even though both render at the exact same `frame(height:)`. The border keeps
                // every fader's full top/bottom extent equally legible regardless of which
                // gradient it uses.
                RoundedRectangle(cornerRadius: trackWidth / 2)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    .background(
                        LinearGradient(gradient: gradient, startPoint: .bottom, endPoint: .top)
                            .clipShape(RoundedRectangle(cornerRadius: trackWidth / 2))
                    )

                if diamondThumb {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.white)
                        .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(Color.black.opacity(0.18), lineWidth: 0.75))
                        .frame(width: diamondSide, height: diamondSide)
                        .rotationEffect(.degrees(45))
                        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                        .nudgeRing(isNudgeTarget, diameter: diamondSide, color: uiColors?.accentColor ?? .accentColor)
                        .offset(y: thumbY - diamondSide / 2)
                } else {
                    RoundedRectangle(cornerRadius: thumbHeight / 2)
                        .fill(Color.white)
                        .frame(width: trackWidth + 6, height: thumbHeight)
                        .shadow(radius: 1)
                        .nudgeRing(isNudgeTarget, diameter: thumbHeight, color: uiColors?.accentColor ?? .accentColor)
                        .offset(y: thumbY - thumbHeight / 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if previousDragY == nil {
                            ControlNudge.shared.activate(nudgeID, handler: nudge)
                            let thumbY = (1 - fraction(for: value)) * height
                            let offset = thumbY - drag.startLocation.y
                            grabOffset = abs(offset) <= thumbGrabRadius ? offset : 0
                        }
                        if NSEvent.modifierFlags.contains(.shift), let previousDragY {
                            let deltaFraction = ((previousDragY - drag.location.y) / height) * fineFactor
                            let newFraction = min(max(fraction(for: value) + deltaFraction, 0), 1)
                            value = range.lowerBound + Double(newFraction) * (range.upperBound - range.lowerBound)
                        } else {
                            let f = min(max(1 - (drag.location.y + grabOffset) / height, 0), 1)
                            value = range.lowerBound + Double(f) * (range.upperBound - range.lowerBound)
                        }
                        previousDragY = drag.location.y
                    }
                    .onEnded { _ in previousDragY = nil }
            )
            // `.simultaneousGesture`, not `.onTapGesture` — see `MinimalSlider`'s doc comment on
            // its own reset gesture for why an exclusive tap recognizer never sees the double-
            // click when a zero-`minimumDistance` `DragGesture` is already attached.
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    value = resetValue ?? (range.contains(0) ? 0 : range.lowerBound)
                }
            )
        }
        .frame(width: trackWidth)
        .onDisappear { ControlNudge.shared.deactivate(nudgeID) }
    }

    private func fraction(for v: Double) -> CGFloat {
        guard range.upperBound > range.lowerBound else { return 0 }
        return CGFloat((v - range.lowerBound) / (range.upperBound - range.lowerBound))
    }
}

extension Gradient {
    /// Bottom = cool (low Kelvin reading on the slider), top = warm — matches
    /// `RawBaseParameters.neutralTemperature`'s 2000...12000 range. Endpoints keep systemBlue/
    /// systemOrange's hues but render at `Color.controlSpectrumSaturation`/`.controlSpectrumBrightness`
    /// (see `normalizedVividness()`'s doc comment) instead of those colors' own native saturation/
    /// brightness, so this reads at the same vividness as every other spectrum control in the bar.
    static let neutralTemperature = Gradient(stops: [
        .init(color: Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255).normalizedVividness(), location: 0),
        .init(color: Color(red: 154 / 255, green: 154 / 255, blue: 156 / 255), location: 0.35),
        .init(color: Color(red: 255 / 255, green: 159 / 255, blue: 10 / 255).normalizedVividness(), location: 1),
    ])
    /// Bottom = green, top = magenta — matches `RawBaseParameters.neutralTint`'s -150...150 range.
    static let neutralTint = Gradient(stops: [
        .init(color: Color(red: 48 / 255, green: 209 / 255, blue: 88 / 255).normalizedVividness(), location: 0),
        .init(color: Color(red: 154 / 255, green: 154 / 255, blue: 156 / 255), location: 0.5),
        .init(color: Color(red: 255 / 255, green: 45 / 255, blue: 210 / 255).normalizedVividness(), location: 1),
    ])
    /// Bottom-to-top red → green → blue — a more vivid experiment for Chroma/Vibrance/Saturation
    /// than the earlier muted-to-vivid single-hue version. Not meant to encode direction/meaning
    /// the way `neutralTemperature`/`neutralTint` do; it's decorative, just something more
    /// colorful for these three "more colorfulness" sliders to sit next to.
    static let colorIntensity = Gradient(stops: [
        .init(color: Color(red: 255 / 255, green: 69 / 255, blue: 58 / 255).normalizedVividness(), location: 0),
        .init(color: Color(red: 48 / 255, green: 209 / 255, blue: 88 / 255).normalizedVividness(), location: 0.5),
        .init(color: Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255).normalizedVividness(), location: 1),
    ])
}
