import CoreImage
import CoreImage.CIFilterBuiltins

struct PeakingSettings: Equatable {
    enum Tint: String, CaseIterable, Identifiable {
        case red, yellow, white
        var id: String { rawValue }
        var components: (CGFloat, CGFloat, CGFloat) {
            switch self {
            case .red: return (1, 0.15, 0.15)
            case .yellow: return (1, 0.9, 0.1)
            case .white: return (1, 1, 1)
            }
        }
    }

    var enabled = true
    /// 0...1: how strong an edge must be before it is marked.
    var threshold: Double = 0.3
    var tint: Tint = .red
}

/// Focus peaking: marks strong edges, which is where the image is sharp.
enum Peaking {
    static func apply(to image: CIImage, settings: PeakingSettings) -> CIImage {
        guard settings.enabled else { return image }
        let edges = CIFilter.edges()
        edges.inputImage = image
        edges.intensity = 4
        guard let edgeImage = edges.outputImage else { return image }

        let gray = CIFilter.maximumComponent()
        gray.inputImage = edgeImage
        guard let strength = gray.outputImage else { return image }

        // Edge strength becomes the overlay's opacity; everything under the threshold drops out.
        let gain: CGFloat = 6
        let (r, g, b) = settings.tint.components
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = strength
        matrix.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        matrix.aVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        matrix.biasVector = CIVector(x: r, y: g, z: b, w: -gain * CGFloat(settings.threshold))
        guard let tinted = matrix.outputImage else { return image }

        let clamp = CIFilter.colorClamp()
        clamp.inputImage = tinted
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        guard let overlay = clamp.outputImage else { return image }

        return overlay.cropped(to: image.extent).composited(over: image)
    }
}
