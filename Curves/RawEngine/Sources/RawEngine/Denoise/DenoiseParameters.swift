import Foundation

/// Parameters for noise reduction. On RAWs this drives `CIRAWFilter`'s own luminance/color noise
/// reduction during decode (`RawImageRenderer.apply(_:)`); other formats fall back to a weaker
/// post-decode `CINoiseReduction` pass.
public struct DenoiseParameters: Equatable, Sendable {
    /// 0 = the decoder's as-shot noise reduction (same as `nil` at the `RawBaseParameters.denoise`
    /// level), 1 = maximum. Values in between ramp linearly from the as-shot amounts to 1.
    public var amount: Double

    public init(amount: Double = 0) {
        self.amount = amount
    }

    public static let none = DenoiseParameters()
}
