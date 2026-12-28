import AppKit
import SwiftUI

// MARK: - AppKit Liquid Glass Floating Panel (macOS 26+)

/// Borderless translucent NSPanel whose root backdrop is a native macOS 26 `NSGlassEffectView`.
/// Pre-measures `NSHostingView` and assigns it directly to `glassView.contentView` before mounting
/// onto the panel to guarantee WindowServer refraction and avoid AttributeGraph layout races.
@MainActor
open class LiquidGlassPanel: NSPanel {
    public let glassView: NSGlassEffectView

    public init<Content: View>(
        contentRect: NSRect,
        cornerRadius: CGFloat = 20,
        glassStyle: NSGlassEffectView.Style = .regular,
        tintColor: NSColor? = nil,
        activatesApp: Bool = false,
        level: NSWindow.Level = .floating,
        @ViewBuilder rootView: () -> Content
    ) {
        var mask: NSWindow.StyleMask = [.borderless, .fullSizeContentView]
        if !activatesApp {
            mask.insert(.nonactivatingPanel)
        }

        let hosting = NSHostingView(rootView: rootView())
        hosting.sizingOptions = []
        let fitting = hosting.fittingSize
        let resolvedRect = NSRect(
            origin: contentRect.origin,
            size: NSSize(
                width: max(contentRect.width, fitting.width),
                height: max(contentRect.height, fitting.height)
            )
        )
        hosting.frame = NSRect(origin: .zero, size: resolvedRect.size)
        hosting.autoresizingMask = [.width, .height]

        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: resolvedRect.size))
        glass.autoresizingMask = [.width, .height]
        glass.cornerRadius = cornerRadius
        glass.style = glassStyle
        if let tintColor {
            glass.tintColor = tintColor
        }
        glass.contentView = hosting
        self.glassView = glass

        super.init(
            contentRect: resolvedRect,
            styleMask: mask,
            backing: .buffered,
            defer: false
        )

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = level
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.isMovableByWindowBackground = true
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.contentView = glass
    }

    public func updateContent<Content: View>(@ViewBuilder _ rootView: () -> Content) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            let hosting = NSHostingView(rootView: rootView())
            hosting.sizingOptions = []
            hosting.frame = glassView.bounds
            hosting.autoresizingMask = [.width, .height]
            glassView.contentView = hosting
        }
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }
}

// MARK: - AppKit NSGlassEffectView Bridge for SwiftUI

public struct AppKitGlassSurface<Content: View>: NSViewRepresentable {
    public var cornerRadius: CGFloat
    public var style: NSGlassEffectView.Style
    public var tintColor: NSColor?
    public let content: Content

    public init(
        cornerRadius: CGFloat = 16,
        style: NSGlassEffectView.Style = .regular,
        tintColor: NSColor? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.style = style
        self.tintColor = tintColor
        self.content = content()
    }

    public func makeNSView(context: Context) -> NSGlassEffectView {
        let glass = NSGlassEffectView(frame: .zero)
        glass.cornerRadius = cornerRadius
        glass.style = style
        glass.tintColor = tintColor

        let hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        glass.contentView = hosting
        return glass
    }

    public func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        nsView.cornerRadius = cornerRadius
        nsView.style = style
        nsView.tintColor = tintColor
        if let hosting = nsView.contentView as? NSHostingView<Content> {
            hosting.rootView = content
        }
    }
}

// MARK: - SwiftUI Liquid Glass Ergonomic Modifiers (macOS 26+ with Accessibility Compliance)

private struct AccessiblePrismGlassCardModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let cornerRadius: CGFloat
    let tint: Color?
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency || contrast == .increased {
            content
                .background(
                    shape
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .overlay(
                            shape.strokeBorder(
                                Color(nsColor: .separatorColor).opacity(contrast == .increased ? 0.9 : 0.5),
                                lineWidth: contrast == .increased ? 1.5 : 1.0
                            )
                        )
                )
        } else {
            let glass: Glass = {
                var g: Glass = .regular
                if let tint { g = g.tint(tint) }
                if interactive { g = g.interactive() }
                return g
            }()
            content.glassEffect(glass, in: shape)
        }
    }
}

private struct AccessiblePrismGlassCapsuleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let tint: Color?
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content
                .background(
                    Capsule()
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .overlay(
                            Capsule().strokeBorder(
                                Color(nsColor: .separatorColor).opacity(contrast == .increased ? 0.9 : 0.5),
                                lineWidth: contrast == .increased ? 1.5 : 1.0
                            )
                        )
                )
        } else {
            let glass: Glass = {
                var g: Glass = .clear
                if let tint { g = g.tint(tint) }
                if interactive { g = g.interactive() }
                return g
            }()
            content.glassEffect(glass, in: .capsule)
        }
    }
}

public extension View {
    /// Applies native macOS 26 Liquid Glass rounded card material AFTER layout modifiers,
    /// automatically respecting macOS "Reduce Transparency" and "Increase Contrast" settings.
    func prismGlassCard(
        cornerRadius: CGFloat = 16,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(AccessiblePrismGlassCardModifier(cornerRadius: cornerRadius, tint: tint, interactive: interactive))
    }

    /// Applies lightweight `.clear` Liquid Glass capsule for HUD pills and window top bars,
    /// automatically respecting macOS "Reduce Transparency" and "Increase Contrast" settings.
    func prismClearGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(AccessiblePrismGlassCapsuleModifier(tint: tint, interactive: interactive))
    }
}
