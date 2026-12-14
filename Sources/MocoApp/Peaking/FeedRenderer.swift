import CoreImage
import SwiftUI

/// Turns camera frames into the picture shown in the feed panel, with focus peaking on top.
@MainActor
final class FeedRenderer: ObservableObject {
    /// Nil while there is no picture to show.
    @Published var frame: CGImage?
    private let context = CIContext()

    /// Shows a frame from a camera, scaled down for the panel.
    func show(_ image: CIImage, peaking: PeakingSettings) {
        let scale = min(1, 1280 / max(image.extent.width, 1))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let output = Peaking.apply(to: small, settings: peaking)
        frame = context.createCGImage(output, from: small.extent)
    }

    func clear() {
        if frame != nil { frame = nil }
    }
}
