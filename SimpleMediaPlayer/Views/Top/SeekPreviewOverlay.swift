import SwiftUI

nonisolated struct SeekPreviewAnchor: PreferenceKey {
    let slider: Anchor<CGRect>
    let image: CGImage
    let seconds: TimeInterval

    static var defaultValue: Self? { nil }

    static func reduce(value: inout Self?, nextValue: () -> Self?) {
        value = nextValue() ?? value
    }
}

/// Draw above the library or deck, outside any clipped slider row and scrolling panes.
struct SeekPreviewOverlay: ViewModifier {
    func body(content: Content) -> some View {
        content.overlayPreferenceValue(SeekPreviewAnchor.self) { preview in
            if let preview {
                GeometryReader { proxy in
                    let slider = proxy[preview.slider]
                    let bounds = CGRect(origin: .zero, size: proxy.size)
                    #if os(iOS)
                    let reserved = DeckReservedRegions.activeFrames(in: proxy)
                    let regions = DeckSafeRegions.frames(in: bounds, avoiding: reserved)
                    #else
                    let regions = [bounds]
                    #endif
                    if let region = regions.max(by: { overlap($0, slider) < overlap($1, slider) }),
                       region.intersects(slider) {
                        let above = slider.minY - region.minY
                        let below = region.maxY - slider.maxY
                        let useTop = above >= 160 || above >= below
                        let center = min(max(slider.midX, region.minX + 90), region.maxX - 90)
                        SeekPreviewImage(image: preview.image, seconds: preview.seconds)
                            .frame(width: 0, height: 0, alignment: useTop ? .bottom : .top)
                            .offset(x: region.width < 180 ? region.midX : center,
                                    y: useTop ? slider.minY - 6 : slider.maxY + 6)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true) // The slider already reads out the exact position.
            }
        }
    }

    private func overlap(_ region: CGRect, _ slider: CGRect) -> CGFloat {
        let frame = region.intersection(slider)
        return frame.width * frame.height
    }
}

struct SeekPreviewImage: View {
    let image: CGImage
    let seconds: TimeInterval

    var body: some View {
        VStack(spacing: 4) {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(width: 160, height: 90)
            Text(seconds.mediaTime).font(.footnote.monospacedDigit())
        }
        .fixedSize()
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(radius: 4)
    }
}
