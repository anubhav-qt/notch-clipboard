import AppKit
import SwiftUI

/// Pure frame math for both the floating hover preview and the clicked full-panel image expansion.
enum ImagePreviewLayout {
    static let hoverMaxImageSize = CGSize(width: 210, height: 180)
    static let hoverCardPadding: CGFloat = 5
    static let hoverCursorOffset: CGFloat = 14
    static let panelMargin: CGFloat = 12
    static let expandedHorizontalPadding: CGFloat = 18
    static let expandedBottomPadding: CGFloat = 16

    static func safeTop(notchHeight: CGFloat) -> CGFloat {
        max(17, notchHeight + 10)
    }

    /// Fits an image's aspect ratio cleanly inside a bounding box without rounding jumps.
    static func aspectFit(imageSize: CGSize, in bounds: CGSize) -> CGSize {
        let safeW = max(1, imageSize.width)
        let safeH = max(1, imageSize.height)
        let boundW = max(1, bounds.width)
        let boundH = max(1, bounds.height)
        let scale = min(boundW / safeW, boundH / safeH)
        return CGSize(width: safeW * scale, height: safeH * scale)
    }

    /// Exact aspect-fitted image frame centered inside a source rect (e.g. a 42x42 thumbnail box).
    static func fittedRect(imageSize: CGSize, inside container: CGRect) -> CGRect {
        let size = aspectFit(imageSize: imageSize, in: container.size)
        return CGRect(
            x: container.midX - size.width / 2,
            y: container.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    /// Places the hover preview right beside the cursor while keeping every pixel inside the panel below the notch.
    static func hoverFrame(imageSize: CGSize, cursor: CGPoint, panelSize: CGSize, notchHeight: CGFloat) -> CGRect {
        let top = safeTop(notchHeight: notchHeight)
        let minX = panelMargin
        let maxX = max(minX + 40, panelSize.width - panelMargin)
        let maxY = max(top + 40, panelSize.height - panelMargin)

        let pad = hoverCardPadding * 2
        let maxImageW = min(hoverMaxImageSize.width, max(24, maxX - minX - pad))
        let maxImageH = min(hoverMaxImageSize.height, max(24, maxY - top - pad))
        let fitted = aspectFit(imageSize: imageSize, in: CGSize(width: maxImageW, height: maxImageH))
        let cardW = fitted.width + pad
        let cardH = fitted.height + pad

        var x = cursor.x + hoverCursorOffset
        if x + cardW > maxX {
            x = cursor.x - hoverCursorOffset - cardW
        }
        x = min(max(x, minX), max(minX, maxX - cardW))

        var y = cursor.y - cardH / 2
        y = min(max(y, top), max(top, maxY - cardH))

        return CGRect(x: x.rounded(), y: y.rounded(), width: cardW, height: cardH)
    }

    /// Centers the clicked expanded image across the expanded notch clipboard area below the notch.
    static func expandedFrame(imageSize: CGSize, panelSize: CGSize, notchHeight: CGFloat) -> CGRect {
        let top = safeTop(notchHeight: notchHeight) + 2
        let availW = max(80, panelSize.width - expandedHorizontalPadding * 2)
        let availH = max(80, panelSize.height - top - expandedBottomPadding)
        let fitted = aspectFit(imageSize: imageSize, in: CGSize(width: availW, height: availH))
        let x = (panelSize.width - fitted.width) / 2
        let y = top + (availH - fitted.height) / 2
        return CGRect(x: x.rounded(), y: y.rounded(), width: fitted.width, height: fitted.height)
    }
}

/// Floating hover preview anchored next to the cursor inside the panel. Vanishes immediately on click.
struct ImageHoverPreviewOverlay: View {
    let model: ClipboardModel
    @ObservedObject var hoverPreview: HoverPreviewState

    var body: some View {
        GeometryReader { proxy in
            if model.expandedImage == nil,
               let hovered = hoverPreview.current,
               let image = model.previewImage(id: hovered.clipID) {
                let frame = ImagePreviewLayout.hoverFrame(
                    imageSize: image.size,
                    cursor: hovered.cursor,
                    panelSize: proxy.size,
                    notchHeight: model.notchHeight
                )
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(
                        width: max(1, frame.width - ImagePreviewLayout.hoverCardPadding * 2),
                        height: max(1, frame.height - ImagePreviewLayout.hoverCardPadding * 2)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .padding(ImagePreviewLayout.hoverCardPadding)
                    .frame(width: frame.width, height: frame.height)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.menu))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.55), radius: 14, y: 6)
                    .position(x: frame.midX, y: frame.midY)
                    .allowsHitTesting(false)
                    .transaction { $0.animation = nil }
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Smoothly expands the clicked small thumbnail to fill the panel area below the notch
/// while the rest of the panel blurs and shifts aside, then contracts cleanly back.
struct ImageExpandedOverlay: View {
    @ObservedObject var model: ClipboardModel
    let expanded: ExpandedImagePreview

    static let expandAnimation: Animation = .spring(response: 0.38, dampingFraction: 1.0)
    static let collapseAnimation: Animation = .spring(response: 0.34, dampingFraction: 1.0)

    private var progress: CGFloat {
        if let override = model.imageExpandProgressOverride {
            return override
        }
        return model.isImageExpanded ? 1 : 0
    }

    var body: some View {
        GeometryReader { proxy in
            if let image = model.previewImage(id: expanded.clipID) {
                let target = ImagePreviewLayout.expandedFrame(
                    imageSize: image.size,
                    panelSize: proxy.size,
                    notchHeight: model.notchHeight
                )
                let fallbackSource = CGRect(
                    x: proxy.size.width / 2 - 21,
                    y: proxy.size.height / 2 - 21,
                    width: 42,
                    height: 42
                )
                let sourceBox = expanded.sourceRect.width > 0 && expanded.sourceRect.height > 0 ? expanded.sourceRect : fallbackSource
                let source = ImagePreviewLayout.fittedRect(imageSize: image.size, inside: sourceBox)

                ExpandedImageStage(
                    image: image,
                    source: source,
                    target: target,
                    progress: progress,
                    onDismiss: dismiss
                )
                .animation(
                    model.imageExpandProgressOverride == nil
                        ? (model.isImageExpanded ? Self.expandAnimation : Self.collapseAnimation)
                        : nil,
                    value: model.isImageExpanded
                )
                .onAppear {
                    guard model.imageExpandProgressOverride == nil else { return }
                    DispatchQueue.main.async {
                        guard model.expandedImage == expanded else { return }
                        withAnimation(Self.expandAnimation) {
                            model.isImageExpanded = true
                        }
                    }
                }
            }
        }
    }

    private func dismiss() {
        withAnimation(Self.collapseAnimation) {
            model.collapseExpandedImage()
        } completion: {
            model.finishCollapsingExpandedImage()
        }
    }
}

/// Animatable interpolation from the small thumbnail rect to the full expanded panel rect.
private struct ExpandedImageStage: View, Animatable {
    let image: NSImage
    let source: CGRect
    let target: CGRect
    var progress: CGFloat
    let onDismiss: () -> Void

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        a + (b - a) * progress
    }

    var body: some View {
        let clamped = min(max(progress, 0), 1)
        let width = max(1, lerp(source.width, target.width))
        let height = max(1, lerp(source.height, target.height))
        let midX = lerp(source.midX, target.midX)
        let midY = lerp(source.midY, target.midY)
        let radius = max(1, lerp(7, 13))

        ZStack {
            // Transparent hit target so clicking anywhere around the image contracts it cleanly.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
                .accessibilityLabel("Close expanded image")

            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14 * Double(clamped)), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.55 * Double(clamped)), radius: 22 * clamped, y: 10 * clamped)
                .position(x: midX, y: midY)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
                .accessibilityLabel("Expanded image preview")
        }
    }
}

/// Crisp spatial parting without blur: shifts surrounding items aside as the image expands,
/// and glides them smoothly back into place when it contracts.
struct SpatialPartingModifier: ViewModifier, Animatable {
    var progress: CGFloat
    let offsetX: CGFloat
    let offsetY: CGFloat
    let scaleDelta: CGFloat
    let fadeSpeed: Double
    let anchor: UnitPoint

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = min(max(progress, 0), 1)
        let rawOpacity = max(0, 1 - Double(p) * fadeSpeed)
        let smoothOpacity = rawOpacity * rawOpacity * (3 - 2 * rawOpacity)
        content
            .scaleEffect(1 - scaleDelta * p, anchor: anchor)
            .offset(x: offsetX * p, y: offsetY * p)
            .opacity(smoothOpacity)
    }
}

extension View {
    func spatialPart(
        progress: CGFloat,
        offsetX: CGFloat = 0,
        offsetY: CGFloat = 0,
        scaleDelta: CGFloat = 0.02,
        fadeSpeed: Double = 1.0,
        anchor: UnitPoint = .center
    ) -> some View {
        modifier(
            SpatialPartingModifier(
                progress: progress,
                offsetX: offsetX,
                offsetY: offsetY,
                scaleDelta: scaleDelta,
                fadeSpeed: fadeSpeed,
                anchor: anchor
            )
        )
    }
}
