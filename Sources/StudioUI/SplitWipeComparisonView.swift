import AppKit
import StudioExtensions
import SwiftUI

/// Pure geometry helper for pixel-aligned split-wipe comparisons so mask width, divider line,
/// drag hit-testing, and slider position always match 1:1 regardless of image aspect ratio or window size.
public struct SplitWipeLayout: Equatable, Sendable {
    public let fittedSize: CGSize
    public let contentSize: CGSize
    public let clampedRatio: CGFloat
    public let wipeX: CGFloat

    public static func compute(
        imageSize: CGSize,
        containerSize: CGSize,
        padding: CGFloat = 12,
        zoomScale: CGFloat = 1.0,
        splitRatio: CGFloat
    ) -> SplitWipeLayout {
        let avail = CGSize(
            width: max(80, containerSize.width - padding * 2),
            height: max(80, containerSize.height - padding * 2)
        )
        let baseFit = EditMarkupRenderer.aspectFitRect(imageSize: imageSize, containerSize: avail)
        let safeZoom = max(0.25, min(5.0, zoomScale))
        let fitted = CGSize(
            width: max(1, (baseFit.width * safeZoom).rounded()),
            height: max(1, (baseFit.height * safeZoom).rounded())
        )
        let content = CGSize(
            width: max(containerSize.width, fitted.width + padding * 2),
            height: max(containerSize.height, fitted.height + padding * 2)
        )
        let clamped = max(0.0, min(1.0, splitRatio))
        return SplitWipeLayout(
            fittedSize: fitted,
            contentSize: content,
            clampedRatio: clamped,
            wipeX: fitted.width * clamped
        )
    }

    public static func ratio(forDragX x: CGFloat, fittedWidth: CGFloat) -> CGFloat {
        guard fittedWidth > 0 else { return 0.5 }
        return max(0.0, min(1.0, x / fittedWidth))
    }
}

/// Reusable pixel-aligned Split Wipe comparison view shared by Compare and Edit Studio.
public struct SplitWipeComparisonView<LeftOverlay: View>: View {
    public let leftImage: NSImage
    public let rightImage: NSImage
    public let leftLabel: String
    public let rightLabel: String
    @Binding public var splitRatio: CGFloat
    public var zoomScale: CGFloat
    @ViewBuilder public let leftOverlay: (CGSize) -> LeftOverlay

    public init(
        leftImage: NSImage,
        rightImage: NSImage,
        leftLabel: String,
        rightLabel: String,
        splitRatio: Binding<CGFloat>,
        zoomScale: CGFloat = 1.0,
        @ViewBuilder leftOverlay: @escaping (CGSize) -> LeftOverlay
    ) {
        self.leftImage = leftImage
        self.rightImage = rightImage
        self.leftLabel = leftLabel
        self.rightLabel = rightLabel
        self._splitRatio = splitRatio
        self.zoomScale = zoomScale
        self.leftOverlay = leftOverlay
    }

    public var body: some View {
        GeometryReader { geo in
            let sliderBarHeight: CGFloat = 34
            let imageContainer = CGSize(
                width: geo.size.width,
                height: max(80, geo.size.height - sliderBarHeight)
            )
            let layout = SplitWipeLayout.compute(
                imageSize: rightImage.size,
                containerSize: imageContainer,
                padding: 12,
                zoomScale: zoomScale,
                splitRatio: splitRatio
            )
            let sliderWidth = min(max(180, layout.fittedSize.width), max(180, geo.size.width - 140))

            VStack(spacing: 4) {
                ScrollView([.horizontal, .vertical], showsIndicators: zoomScale > 1.01) {
                    ZStack {
                        ZStack(alignment: .topLeading) {
                            // Full Right (Candidate / After) image underneath
                            Image(nsImage: rightImage)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: layout.fittedSize.width, height: layout.fittedSize.height)

                            // Clipped Left (Baseline / Before) image on the left side of wipeX
                            ZStack(alignment: .topLeading) {
                                Image(nsImage: leftImage)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: layout.fittedSize.width, height: layout.fittedSize.height)

                                leftOverlay(layout.fittedSize)
                            }
                            .frame(width: layout.fittedSize.width, height: layout.fittedSize.height, alignment: .topLeading)
                            .mask(
                                HStack(spacing: 0) {
                                    Rectangle().frame(width: layout.wipeX)
                                    Spacer(minLength: 0)
                                }
                                .frame(width: layout.fittedSize.width, height: layout.fittedSize.height)
                            )

                            // Vertical divider line + centered drag handle
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: 2, height: layout.fittedSize.height)
                                .shadow(color: .black.opacity(0.6), radius: 2)
                                .offset(x: layout.wipeX - 1)

                            Circle()
                                .fill(Color.white)
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Image(systemName: "arrow.left.and.right")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.black)
                                )
                                .shadow(radius: 3)
                                .offset(x: layout.wipeX - 14, y: layout.fittedSize.height * 0.5 - 14)

                            // Corner badges
                            Text(leftLabel)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.65), in: Capsule())
                                .foregroundStyle(.white)
                                .padding(8)

                            HStack {
                                Spacer()
                                Text(rightLabel)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.65), in: Capsule())
                                    .foregroundStyle(.white)
                                    .padding(8)
                            }
                            .frame(width: layout.fittedSize.width)
                        }
                        .frame(width: layout.fittedSize.width, height: layout.fittedSize.height, alignment: .topLeading)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { val in
                                    splitRatio = SplitWipeLayout.ratio(
                                        forDragX: val.location.x,
                                        fittedWidth: layout.fittedSize.width
                                    )
                                }
                        )
                    }
                    .frame(width: layout.contentSize.width, height: layout.contentSize.height)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Synchronized slider aligned directly underneath the fitted image width
                HStack(spacing: 8) {
                    Text(leftLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Slider(value: $splitRatio, in: 0.0...1.0)
                        .frame(width: sliderWidth)
                    Text(rightLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(Int((layout.clampedRatio * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: 34, alignment: .trailing)
                }
                .frame(height: sliderBarHeight)
                .padding(.bottom, 4)
            }
        }
    }
}

public extension SplitWipeComparisonView where LeftOverlay == EmptyView {
    init(
        leftImage: NSImage,
        rightImage: NSImage,
        leftLabel: String,
        rightLabel: String,
        splitRatio: Binding<CGFloat>,
        zoomScale: CGFloat = 1.0
    ) {
        self.init(
            leftImage: leftImage,
            rightImage: rightImage,
            leftLabel: leftLabel,
            rightLabel: rightLabel,
            splitRatio: splitRatio,
            zoomScale: zoomScale,
            leftOverlay: { _ in EmptyView() }
        )
    }
}
