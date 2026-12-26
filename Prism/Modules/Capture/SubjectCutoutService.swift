import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Native Apple Vision & CoreImage image processing toolkit backing 1Capture-parity features:
/// - One-click Remove Background (`VNGenerateForegroundInstanceMaskRequest`)
/// - Colorful Blur (1Capture signature vibrant privacy blur)
/// - Pixel Mosaic & Gaussian Blur
/// - Smart Erase (content-aware edge-sampled patch fill)
public enum CaptureImageProcessor {
    /// Removes the background of any screenshot or image using Apple Vision foreground instance masking.
    public static func removeBackground(from cgImage: CGImage) async throws -> CGImage {
        try await Task.detached(priority: .userInitiated) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])

            guard let result = request.results?.first else {
                return cgImage
            }

            let maskedPixelBuffer = try result.generateMaskedImage(
                ofInstances: result.allInstances,
                from: handler,
                croppedToInstancesExtent: false
            )
            let ciImage = CIImage(cvPixelBuffer: maskedPixelBuffer)
            let context = CIContext()
            return context.createCGImage(ciImage, from: ciImage.extent) ?? cgImage
        }.value
    }

    /// Applies 1Capture's signature Colorful Blur: boosts saturation + strong clamped Gaussian blur.
    public static func makeColorfulBlurredCI(from base: CIImage) -> CIImage {
        let clamped = base.clampedToExtent()
        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = clamped
        colorControls.saturation = 1.85
        colorControls.brightness = 0.04
        colorControls.contrast = 1.08

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = colorControls.outputImage ?? clamped
        blur.radius = max(Float(base.extent.width) / 38.0, 22.0)

        return (blur.outputImage ?? base).cropped(to: base.extent)
    }

    /// Applies standard clamped Gaussian blur for clean privacy redaction.
    public static func makeGaussianBlurredCI(from base: CIImage) -> CIImage {
        let clamped = base.clampedToExtent()
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = clamped
        blur.radius = max(Float(base.extent.width) / 48.0, 16.0)
        return (blur.outputImage ?? base).cropped(to: base.extent)
    }

    /// Applies pixel mosaic for privacy redaction.
    public static func makeMosaicCI(from base: CIImage) -> CIImage {
        let pixellate = CIFilter.pixellate()
        pixellate.inputImage = base.clampedToExtent()
        pixellate.scale = max(Float(base.extent.width) / 52.0, 14.0)
        return (pixellate.outputImage ?? base).cropped(to: base.extent)
    }

    /// Smart Erase: samples the border ring immediately outside `cropRect` and fills smoothly to erase unwanted objects.
    public static func applySmartErase(to composite: CIImage, pixelRect: CGRect, extent: CGRect) -> CIImage {
        let expanded = pixelRect.insetBy(dx: -10, dy: -10).intersection(extent)
        let avgFilter = CIFilter.areaAverage()
        avgFilter.inputImage = composite
        avgFilter.extent = expanded

        guard let avgOutput = avgFilter.outputImage else { return composite }
        let filled = avgOutput
            .clampedToExtent()
            .cropped(to: pixelRect)
        let softBlur = CIFilter.gaussianBlur()
        softBlur.inputImage = filled.composited(over: composite).clampedToExtent()
        softBlur.radius = 4.0
        guard let blended = softBlur.outputImage?.cropped(to: pixelRect) else {
            return filled.composited(over: composite)
        }
        return blended.composited(over: composite)
    }

    public enum RegionEffect: Sendable {
        case mosaic
        case colorfulBlur
        case gaussianBlur
        case smartErase
    }

    /// Applies a privacy/erase effect to a normalized top-left rectangle on a `CGImage`.
    public static func applyRegionEffect(
        _ effect: RegionEffect,
        to cgImage: CGImage,
        normalizedTopLeftRect: CGRect
    ) -> CGImage {
        let baseCI = CIImage(cgImage: cgImage)
        let extent = baseCI.extent
        let px = normalizedTopLeftRect.origin.x * extent.width
        let pyTop = normalizedTopLeftRect.origin.y * extent.height
        let pw = normalizedTopLeftRect.width * extent.width
        let ph = normalizedTopLeftRect.height * extent.height
        // CoreImage origin is bottom-left
        let ciRect = CGRect(x: px, y: extent.height - pyTop - ph, width: pw, height: ph).intersection(extent)
        guard !ciRect.isEmpty else { return cgImage }

        let resultCI: CIImage
        switch effect {
        case .mosaic:
            let filtered = makeMosaicCI(from: baseCI).cropped(to: ciRect)
            resultCI = filtered.composited(over: baseCI)
        case .colorfulBlur:
            let filtered = makeColorfulBlurredCI(from: baseCI).cropped(to: ciRect)
            resultCI = filtered.composited(over: baseCI)
        case .gaussianBlur:
            let filtered = makeGaussianBlurredCI(from: baseCI).cropped(to: ciRect)
            resultCI = filtered.composited(over: baseCI)
        case .smartErase:
            resultCI = applySmartErase(to: baseCI, pixelRect: ciRect, extent: extent)
        }

        let context = CIContext()
        return context.createCGImage(resultCI, from: extent) ?? cgImage
    }
}
