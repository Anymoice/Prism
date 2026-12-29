import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Pure CoreGraphics + ImageIO image crop, resize, privacy EXIF stripping, and batch format conversion engine.
public enum ImageProcessingService {
    /// Crops (`normalizedCropRect` in top-left `0...1` coordinates) and optionally resizes `cgImage` to `(targetWidth, targetHeight)`.
    public static func cropAndResize(
        cgImage: CGImage,
        normalizedCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
        targetWidth: Int? = nil,
        targetHeight: Int? = nil
    ) -> CGImage? {
        let clampedNorm = CGRect(
            x: min(max(normalizedCropRect.origin.x, 0), 0.98),
            y: min(max(normalizedCropRect.origin.y, 0), 0.98),
            width: min(max(normalizedCropRect.width, 0.02), 1.0 - min(max(normalizedCropRect.origin.x, 0), 0.98)),
            height: min(max(normalizedCropRect.height, 0.02), 1.0 - min(max(normalizedCropRect.origin.y, 0), 0.98))
        )

        let pxRect = CGRect(
            x: round(clampedNorm.origin.x * CGFloat(cgImage.width)),
            y: round(clampedNorm.origin.y * CGFloat(cgImage.height)),
            width: max(round(clampedNorm.width * CGFloat(cgImage.width)), 1),
            height: max(round(clampedNorm.height * CGFloat(cgImage.height)), 1)
        )

        guard let cropped = cgImage.cropping(to: pxRect) else { return nil }
        let outW = max(targetWidth ?? cropped.width, 1)
        let outH = max(targetHeight ?? cropped.height, 1)
        if outW == cropped.width && outH == cropped.height {
            return cropped
        }

        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cropped
        }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return ctx.makeImage()
    }

    /// Exports `cgImage` to `PNG / JPEG / HEIC / WebP`, optionally stripping GPS, serial number, and camera EXIF metadata.
    public static func exportImage(
        cgImage: CGImage,
        to outputURL: URL,
        format: CaptureExportFormat,
        quality: Double = 0.88,
        stripPrivacyEXIF: Bool = true,
        originalProperties: [CFString: Any]? = nil
    ) -> Bool {
        if format == .webp {
            guard let data = CaptureInlineRenderer.encode(cgImage, format: .webp) else { return false }
            do {
                try data.write(to: outputURL, options: .atomic)
                return true
            } catch {
                return false
            }
        }

        let utIdentifier: CFString
        switch format {
        case .png: utIdentifier = UTType.png.identifier as CFString
        case .jpeg: utIdentifier = UTType.jpeg.identifier as CFString
        case .heic: utIdentifier = UTType.heic.identifier as CFString
        case .webp: utIdentifier = UTType.webP.identifier as CFString
        }

        guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, utIdentifier, 1, nil) else {
            return false
        }

        var props: [CFString: Any] = [:]
        if !stripPrivacyEXIF, let originalProperties {
            for (k, v) in originalProperties {
                props[k] = v
            }
        } else {
            // Explicitly strip GPS, Exif, TIFF user/device metadata
            props[kCGImagePropertyGPSDictionary] = kCFNull
        }
        if format != .png {
            props[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0.1), 1.0)
        }

        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

// MARK: - Inline Image Crop, Resize & Privacy EXIF Strip Sheet

public struct ImageCropResizeSheet: View {
    let sourceURL: URL?
    let sourceImage: NSImage
    let onSaved: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    enum CropRatio: String, CaseIterable, Identifiable {
        case free = "自由裁切"
        case square = "1 : 1"
        case widescreen = "16 : 9"
        case classic = "4 : 3"

        var id: String { rawValue }
    }

    @State private var normalizedCrop = CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
    @State private var dragStart: CGPoint?
    @State private var cropRatio: CropRatio = .free
    @State private var targetWidth: Int = 800
    @State private var targetHeight: Int = 600
    @State private var lockAspectRatio: Bool = true
    @State private var exportFormat: CaptureExportFormat = .png
    @State private var stripEXIF: Bool = true
    @State private var quality: Double = 0.9

    private var sourceCG: CGImage? {
        if let sourceURL,
           let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            return cg
        }
        return sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("裁剪、改尺寸与抹除隐私 EXIF", systemImage: "crop.rotate")
                    .font(.headline)
                Spacer()
                Picker("比例", selection: $cropRatio) {
                    ForEach(CropRatio.allCases) { r in
                        Text(r.rawValue).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
                .onChange(of: cropRatio) { _, newVal in
                    applyRatioPreset(newVal)
                }

                Button("重置选区") {
                    normalizedCrop = CGRect(x: 0, y: 0, width: 1, height: 1)
                    syncPixelFieldsFromCrop()
                }
                .controlSize(.small)
            }

            // Interactive Crop Canvas
            GeometryReader { geo in
                let imgSize = fittedImageFrame(in: geo.size)
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                    ZStack(alignment: .topLeading) {
                        Image(nsImage: sourceImage)
                            .resizable()
                            .frame(width: imgSize.width, height: imgSize.height)

                        let cropBox = CGRect(
                            x: normalizedCrop.minX * imgSize.width,
                            y: normalizedCrop.minY * imgSize.height,
                            width: normalizedCrop.width * imgSize.width,
                            height: normalizedCrop.height * imgSize.height
                        )

                        Rectangle()
                            .strokeBorder(Color.cyan, lineWidth: 2)
                            .background(Color.cyan.opacity(0.12))
                            .frame(width: cropBox.width, height: cropBox.height)
                            .position(x: cropBox.midX, y: cropBox.midY)
                    }
                    .frame(width: imgSize.width, height: imgSize.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { val in
                                if dragStart == nil { dragStart = val.startLocation }
                                guard let s = dragStart else { return }
                                let x0 = min(max(min(s.x, val.location.x) / imgSize.width, 0), 0.96)
                                let y0 = min(max(min(s.y, val.location.y) / imgSize.height, 0), 0.96)
                                let x1 = min(max(max(s.x, val.location.x) / imgSize.width, x0 + 0.04), 1.0)
                                let y1 = min(max(max(s.y, val.location.y) / imgSize.height, y0 + 0.04), 1.0)
                                normalizedCrop = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                                syncPixelFieldsFromCrop()
                            }
                            .onEnded { _ in
                                dragStart = nil
                            }
                    )
                }
            }
            .frame(height: 300)

            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("宽(px):")
                        .font(.caption)
                    TextField("宽度", value: $targetWidth, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 78)
                        .onChange(of: targetWidth) { _, newW in
                            if lockAspectRatio, let cg = sourceCG {
                                let baseW = max(normalizedCrop.width * CGFloat(cg.width), 1)
                                let baseH = max(normalizedCrop.height * CGFloat(cg.height), 1)
                                targetHeight = max(Int(round(CGFloat(newW) * (baseH / baseW))), 1)
                            }
                        }
                }

                HStack(spacing: 6) {
                    Text("高(px):")
                        .font(.caption)
                    TextField("高度", value: $targetHeight, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 78)
                }

                Toggle("锁定比例", isOn: $lockAspectRatio)
                    .font(.caption)

                Button("50%") { scaleCurrentDimensions(0.5) }.controlSize(.mini)
                Button("100%") { syncPixelFieldsFromCrop() }.controlSize(.mini)

                Spacer()

                Picker("格式", selection: $exportFormat) {
                    ForEach(CaptureExportFormat.allCases) { fmt in
                        Text(fmt.rawValue).tag(fmt)
                    }
                }
                .frame(width: 120)
            }

            HStack {
                Toggle("抹除 GPS 定位、设备序列号与拍摄隐私 EXIF", isOn: $stripEXIF)
                    .font(.caption.weight(.medium))

                Spacer()

                Button("取消") { dismiss() }

                Button("复制结果") {
                    guard let cg = sourceCG,
                          let processed = ImageProcessingService.cropAndResize(
                              cgImage: cg,
                              normalizedCropRect: normalizedCrop,
                              targetWidth: targetWidth,
                              targetHeight: targetHeight
                          ) else { return }
                    let ns = NSImage(cgImage: processed, size: NSSize(width: processed.width, height: processed.height))
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([ns])
                    dismiss()
                }

                Button("另存图片...") {
                    saveProcessedImage()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 660)
        .onAppear {
            syncPixelFieldsFromCrop()
        }
    }

    private func fittedImageFrame(in container: CGSize) -> CGSize {
        let w = max(sourceImage.size.width, 1)
        let h = max(sourceImage.size.height, 1)
        let scale = min((container.width - 16) / w, (container.height - 16) / h)
        return CGSize(width: max(w * scale, 40), height: max(h * scale, 40))
    }

    private func syncPixelFieldsFromCrop() {
        guard let cg = sourceCG else { return }
        targetWidth = max(Int(round(normalizedCrop.width * CGFloat(cg.width))), 1)
        targetHeight = max(Int(round(normalizedCrop.height * CGFloat(cg.height))), 1)
    }

    private func scaleCurrentDimensions(_ factor: Double) {
        targetWidth = max(Int(round(Double(targetWidth) * factor)), 1)
        targetHeight = max(Int(round(Double(targetHeight) * factor)), 1)
    }

    private func applyRatioPreset(_ ratio: CropRatio) {
        guard let cg = sourceCG else { return }
        let imgAspect = CGFloat(cg.width) / CGFloat(max(cg.height, 1))
        let desired: CGFloat?
        switch ratio {
        case .free: desired = nil
        case .square: desired = 1.0
        case .widescreen: desired = 16.0 / 9.0
        case .classic: desired = 4.0 / 3.0
        }
        guard let desired else { return }
        let normRatio = desired / imgAspect
        if normRatio <= 1.0 {
            let w = normRatio
            normalizedCrop = CGRect(x: (1.0 - w) / 2, y: 0, width: w, height: 1.0)
        } else {
            let h = 1.0 / normRatio
            normalizedCrop = CGRect(x: 0, y: (1.0 - h) / 2, width: 1.0, height: h)
        }
        syncPixelFieldsFromCrop()
    }

    private func saveProcessedImage() {
        guard let cg = sourceCG,
              let processed = ImageProcessingService.cropAndResize(
                  cgImage: cg,
                  normalizedCropRect: normalizedCrop,
                  targetWidth: targetWidth,
                  targetHeight: targetHeight
              ) else { return }

        let save = NSSavePanel()
        let base = sourceURL?.deletingPathExtension().lastPathComponent ?? "PrismImage"
        save.nameFieldStringValue = "\(base)-Edited.\(exportFormat.fileExtension)"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        var origProps: [CFString: Any]? = nil
        if !stripEXIF, let sourceURL, let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) {
            origProps = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        }
        if ImageProcessingService.exportImage(
            cgImage: processed,
            to: outURL,
            format: exportFormat,
            quality: quality,
            stripPrivacyEXIF: stripEXIF,
            originalProperties: origProps
        ) {
            onSaved(outURL)
            dismiss()
        }
    }
}

// MARK: - Batch Image Format Converter, Long-Edge Resizer & EXIF Sanitizer Sheet

public struct ImageBatchConverterSheet: View {
    @State private var inputURLs: [URL]
    @State private var targetFormat: CaptureExportFormat = .webp
    @State private var quality: Double = 0.86
    @State private var maxLongEdge: Int = 0 // 0 = keep original resolution
    @State private var stripPrivacyEXIF: Bool = true
    @State private var isConverting: Bool = false
    @State private var progressFraction: Double = 0
    @State private var statusText: String = ""
    @Environment(\.dismiss) private var dismiss

    public init(initialURLs: [URL] = []) {
        _inputURLs = State(initialValue: initialURLs)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("批量图片格式转换、瘦身与隐私 EXIF 清理", systemImage: "photo.stack.fill")
                    .font(.headline)
                Spacer()
                Button("添加图片...") {
                    pickMoreImages()
                }
                .controlSize(.small)
                Button("清空列表") {
                    inputURLs.removeAll()
                }
                .controlSize(.small)
                .disabled(inputURLs.isEmpty || isConverting)
            }

            List {
                ForEach(inputURLs, id: \.self) { url in
                    HStack {
                        Image(systemName: "photo")
                            .foregroundStyle(.cyan)
                        Text(url.lastPathComponent)
                            .lineLimit(1)
                        Spacer()
                        Text(url.pathExtension.uppercased())
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 210)
            .dropDestination(for: URL.self) { dropped, _ in
                for u in dropped where !inputURLs.contains(u) {
                    inputURLs.append(u)
                }
                return true
            }

            HStack(spacing: 14) {
                Picker("输出格式", selection: $targetFormat) {
                    ForEach(CaptureExportFormat.allCases) { fmt in
                        Text(fmt.rawValue).tag(fmt)
                    }
                }
                .frame(width: 155)

                Picker("长边上限", selection: $maxLongEdge) {
                    Text("保持原分辨率").tag(0)
                    Text("最大 2560 px").tag(2560)
                    Text("最大 1920 px").tag(1920)
                    Text("最大 1280 px").tag(1280)
                }
                .frame(width: 175)

                if targetFormat != .png {
                    HStack(spacing: 4) {
                        Text("质量 \(Int(quality * 100))%")
                            .font(.caption.monospacedDigit())
                        Slider(value: $quality, in: 0.45...1.0, step: 0.05)
                            .frame(width: 90)
                    }
                }
            }

            Toggle("自动抹除所有输出图片的 GPS 坐标、相机序列号与隐私 EXIF", isOn: $stripPrivacyEXIF)
                .font(.caption.weight(.medium))

            if isConverting {
                ProgressView(value: progressFraction)
            }
            if !statusText.isEmpty {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("共 \(inputURLs.count) 张待处理图片（支持直接拖入图片）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
                Button("选择输出目录并开始批量转换") {
                    runBatchConversion()
                }
                .buttonStyle(.borderedProminent)
                .disabled(inputURLs.isEmpty || isConverting)
            }
        }
        .padding(20)
        .frame(width: 640)
    }

    private func pickMoreImages() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK {
            for u in panel.urls where !inputURLs.contains(u) {
                inputURLs.append(u)
            }
        }
    }

    private func runBatchConversion() {
        let folderPicker = NSOpenPanel()
        folderPicker.canChooseFiles = false
        folderPicker.canChooseDirectories = true
        folderPicker.canCreateDirectories = true
        folderPicker.prompt = "导出到该目录"
        guard folderPicker.runModal() == .OK, let outDir = folderPicker.url else { return }

        let urls = inputURLs
        let fmt = targetFormat
        let q = quality
        let maxEdge = maxLongEdge
        let strip = stripPrivacyEXIF

        isConverting = true
        progressFraction = 0.05
        statusText = "正在批量转换 \(urls.count) 张图片..."

        Task { @MainActor in
            var successCount = 0
            for (idx, url) in urls.enumerated() {
                let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                        return false
                    }
                    var finalCG = cg
                    if maxEdge > 0 && max(cg.width, cg.height) > maxEdge {
                        let scale = Double(maxEdge) / Double(max(cg.width, cg.height))
                        let nw = max(Int(round(Double(cg.width) * scale)), 1)
                        let nh = max(Int(round(Double(cg.height) * scale)), 1)
                        if let resized = ImageProcessingService.cropAndResize(cgImage: cg, targetWidth: nw, targetHeight: nh) {
                            finalCG = resized
                        }
                    }
                    let origProps = strip ? nil : (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
                    let stem = url.deletingPathExtension().lastPathComponent
                    let outFile = outDir.appendingPathComponent("\(stem).\(fmt.fileExtension)")
                    return ImageProcessingService.exportImage(
                        cgImage: finalCG,
                        to: outFile,
                        format: fmt,
                        quality: q,
                        stripPrivacyEXIF: strip,
                        originalProperties: origProps
                    )
                }.value
                if ok { successCount += 1 }
                progressFraction = Double(idx + 1) / Double(max(urls.count, 1))
                statusText = "已完成 \(idx + 1) / \(urls.count) 张..."
            }
            isConverting = false
            statusText = "批量转换完成：成功导出 \(successCount) / \(urls.count) 张为 \(fmt.rawValue)"
            NSWorkspace.shared.open(outDir)
        }
    }
}
