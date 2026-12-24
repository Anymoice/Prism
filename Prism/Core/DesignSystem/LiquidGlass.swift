import AppKit
import SwiftUI

// MARK: - AppKit Liquid Glass Floating Panel (macOS 26+)

/// Borderless translucent NSPanel whose root backdrop is a native macOS 26 `NSGlassEffectView`.
/// Pre-measures `NSHostingView` and assigns it directly to `glassView.contentView` before mounting
/// onto the panel to guarantee WindowServer refraction and avoid AttributeGraph layout races.
@MainActor
public final class LiquidGlassPanel: NSPanel {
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
            mask.insert(.nonActivatingPanel)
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

// MARK: - SwiftUI Liquid Glass Ergonomic Modifiers (macOS 26+)

public extension View {
    /// Applies native macOS 26 Liquid Glass rounded card material AFTER layout modifiers.
    /// Never stack another `.prismGlassCard` inside this view (No Glass-on-Glass).
    func prismGlassCard(
        cornerRadius: CGFloat = 16,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        var glass: Glass = .regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return self.glassEffect(glass, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// Applies lightweight `.clear` Liquid Glass capsule for HUD pills and floating toolbars.
    func prismClearGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        var glass: Glass = .clear
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return self.glassEffect(glass, in: .capsule)
    }
}
