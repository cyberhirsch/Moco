import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The demo rig's camera feed: a test scene with objects at different distances.
/// Slide, pan and tilt shift the view with parallax; objects blur with their distance
/// from the focus position, so focus peaking has something real to find.
/// GAP(cam-liveview): replaced by the camera's live view.
@MainActor
final class FeedRenderer: ObservableObject {
    @Published var frame: CGImage?
    private let context = CIContext()
    private let extent = CGRect(x: 0, y: 0, width: 640, height: 360)

    private struct Prop {
        let rect: CGRect
        /// 0 = nearest, 1 = farthest; in focus when the focus position equals this.
        let depth: Double
        let dark: CIColor
        let light: CIColor
        let check: CGFloat
    }

    private let props: [Prop] = [
        Prop(rect: CGRect(x: 40, y: 150, width: 130, height: 150), depth: 0.9,
             dark: CIColor(red: 0.20, green: 0.24, blue: 0.30), light: CIColor(red: 0.34, green: 0.40, blue: 0.47), check: 13),
        Prop(rect: CGRect(x: 430, y: 140, width: 150, height: 170), depth: 0.8,
             dark: CIColor(red: 0.26, green: 0.22, blue: 0.30), light: CIColor(red: 0.44, green: 0.38, blue: 0.50), check: 17),
        Prop(rect: CGRect(x: 250, y: 90, width: 140, height: 170), depth: 0.5,
             dark: CIColor(red: 0.50, green: 0.40, blue: 0.22), light: CIColor(red: 0.80, green: 0.68, blue: 0.42), check: 11),
        Prop(rect: CGRect(x: 150, y: 20, width: 100, height: 130), depth: 0.2,
             dark: CIColor(red: 0.42, green: 0.22, blue: 0.16), light: CIColor(red: 0.70, green: 0.42, blue: 0.30), check: 9),
    ]

    /// Shows a frame from a real camera, scaled down for the panel, with peaking on top.
    func show(_ image: CIImage, peaking: PeakingSettings) {
        let scale = min(1, 1280 / max(image.extent.width, 1))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let output = Peaking.apply(to: small, settings: peaking)
        frame = context.createCGImage(output, from: small.extent)
    }

    /// `slide` 0...1 along the rail, `pan` and `tilt` -1...1 of their range, `focus` 0...1.
    func render(slide: Double, pan: Double, tilt: Double, focus: Double, peaking: PeakingSettings) {
        var image = CIImage(color: CIColor(red: 0.10, green: 0.11, blue: 0.13)).cropped(to: extent)
        let floor = CIImage(color: CIColor(red: 0.16, green: 0.17, blue: 0.19))
            .cropped(to: CGRect(x: 0, y: 0, width: extent.width, height: 110 + CGFloat(tilt) * 40))
        image = floor.composited(over: image)

        for prop in props {
            let nearness = 1.2 - prop.depth
            let dx = CGFloat(-(slide - 0.5) * 260 * nearness - pan * 220)
            let dy = CGFloat(tilt * 90)
            let rect = prop.rect.offsetBy(dx: dx, dy: dy)

            let board = CIFilter.checkerboardGenerator()
            board.center = CGPoint(x: rect.minX, y: rect.minY)
            board.color0 = prop.dark
            board.color1 = prop.light
            board.width = Float(prop.check)
            board.sharpness = 1
            guard var layer = board.outputImage?.cropped(to: rect) else { continue }
            let blur = abs(prop.depth - focus) * 16
            if blur > 0.4 {
                layer = layer.applyingGaussianBlur(sigma: blur)
            }
            image = layer.composited(over: image)
        }

        let output = Peaking.apply(to: image.cropped(to: extent), settings: peaking)
        frame = context.createCGImage(output, from: extent)
    }
}
