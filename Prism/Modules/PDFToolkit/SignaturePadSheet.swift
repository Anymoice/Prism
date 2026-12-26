import AppKit
import PDFKit
import SwiftUI

/// Native Trackpad / Mouse Handwritten Signature Pad for stamping crisp vector `.ink` annotations onto PDF pages.
public struct SignaturePadSheet: View {
    public let onInsertSignature: ([[CGPoint]], CGSize, NSColor) -> Void
    public let onCancel: () -> Void

    @State private var strokes: [[CGPoint]] = []
    @State private var currentStroke: [CGPoint] = []
    @State private var inkColor: NSColor = .black
    @State private var padSize: CGSize = CGSize(width: 460, height: 190)

    private let colorChoices: [(String, NSColor)] = [
        ("深黑", .black),
        ("墨蓝", NSColor(red: 0.08, green: 0.24, blue: 0.62, alpha: 1)),
        ("朱红", NSColor(red: 0.78, green: 0.14, blue: 0.16, alpha: 1))
    ]

    public init(
        onInsertSignature: @escaping ([[CGPoint]], CGSize, NSColor) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onInsertSignature = onInsertSignature
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("手写签名板（触控板 / 鼠标绘制矢量笔迹）", systemImage: "signature")
                    .font(.headline)
                Spacer()
                HStack(spacing: 8) {
                    ForEach(colorChoices, id: \.0) { label, nsColor in
                        Button {
                            inkColor = nsColor
                        } label: {
                            Circle()
                                .fill(Color(nsColor: nsColor))
                                .frame(width: 16, height: 16)
                                .overlay(
                                    Circle().stroke(Color.accentColor, lineWidth: inkColor == nsColor ? 2.5 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(label)
                    }
                }
            }

            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1)
                        )

                    if strokes.isEmpty && currentStroke.isEmpty {
                        Text("在此区域使用触控板或鼠标签写姓名")
                            .font(.subheadline)
                            .foregroundStyle(.gray.opacity(0.6))
                    }

                    Canvas { ctx, _ in
                        let all = strokes + (currentStroke.isEmpty ? [] : [currentStroke])
                        for pts in all where pts.count >= 2 {
                            var path = Path()
                            path.move(to: pts[0])
                            for pt in pts.dropFirst() {
                                path.addLine(to: pt)
                            }
                            ctx.stroke(
                                path,
                                with: .color(Color(nsColor: inkColor)),
                                style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
                            )
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                padSize = geo.size
                                if currentStroke.isEmpty {
                                    currentStroke = [value.startLocation, value.location]
                                } else {
                                    currentStroke.append(value.location)
                                }
                            }
                            .onEnded { _ in
                                if currentStroke.count >= 2 {
                                    strokes.append(currentStroke)
                                }
                                currentStroke = []
                            }
                    )
                }
            }
            .frame(width: 460, height: 190)

            HStack {
                Button("清空重签") {
                    strokes.removeAll()
                    currentStroke.removeAll()
                }
                .buttonStyle(.glass)
                .disabled(strokes.isEmpty)

                Spacer()

                Button("取消") {
                    onCancel()
                }
                .buttonStyle(.glass)

                Button("插入到当前 PDF 页面") {
                    onInsertSignature(strokes, padSize, inkColor)
                }
                .buttonStyle(.glassProminent)
                .disabled(strokes.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
