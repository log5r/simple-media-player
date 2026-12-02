#if os(iOS)
import SwiftUI

struct AdaptiveBottomPanelView: View {
    let player: PlayerViewModel
    let selectedItem: MediaItem?
    let queue: [MediaItem]
    let playItem: (MediaItem) -> Void
    let requestSaveCopy: (MediaItem) -> Void
    let layout: BottomPanelLayout
    let availableWidth: CGFloat?
    let usesDuoOpenLandscapePanel: Bool

    @AppStorage(AppSettingsKey.ledPanelSide) private var sideRaw = AppSettingsDefault.ledPanelSide
    @AppStorage(AppSettingsKey.ledPanelCorner) private var cornerRaw = AppSettingsDefault.ledPanelCorner
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesDividedDisplay) private var usesDividedDisplay
    @Environment(\.libraryBottomInset) private var bottomInset
    @State private var measuredWidth: CGFloat = 0
    @State private var dividedControlWidth: CGFloat?
    @State private var measuredSeekHeight: CGFloat = 0

    private var panelSide: LEDPanelSide { LEDPanelSide(rawValue: sideRaw) ?? .right }
    private var panelCorner: LEDPanelCorner { LEDPanelCorner(rawValue: cornerRaw) ?? .adaptive }
    private var palette: BottomPanelPalette { BottomPanelPalette(colorScheme: colorScheme) }
    private var width: CGFloat { max(1, availableWidth ?? measuredWidth) }
    private var seekHeight: CGFloat {
        usesDuoOpenLandscapePanel ? max(BottomPanelMetrics.controlHeight, measuredSeekHeight) : 0
    }
    private var showsSeparateOutputControls: Bool { usesDividedDisplay && !usesDuoOpenLandscapePanel }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(x: 0, y: seekHeight, width: proxy.size.width,
                                height: max(0, proxy.size.height - seekHeight))
            let displaySide: LEDPanelSide = DeckReservedRegions.displayDivision(in: proxy) != nil ? .right : panelSide
            let reservedFrames = DeckReservedRegions.activeFrames(in: proxy)
            let placement = AdaptiveBottomPanelPlacement.make(
                in: bounds, avoiding: reservedFrames, side: displaySide, layout: layout
            )
            let regionControlWidth = placement.controlWidthForVerticalDivision(
                in: bounds, divisionFrames: DeckReservedRegions.activeDivisionFrames(in: proxy)
            )
            ZStack(alignment: .topLeading) {
                if usesDuoOpenLandscapePanel { seekBar(in: placement.seekRange) }
                GeometryReader { displayProxy in
                    let displayFrame = placement.displayFrame(
                        in: bounds, extendingTo: displayProxy.size, avoiding: reservedFrames
                    )
                    positionedDisplay(in: displayFrame, side: displaySide)
                }
                .ignoresSafeArea(.container, edges: usesDuoOpenLandscapePanel ? [.trailing, .bottom] : [])
                controls(in: placement.controls)
                    .frame(width: placement.controls.width, height: placement.controls.height)
                    .contentShape(Rectangle())
                    .clipped()
                    #if DEBUG
                    .modifier(DuoPanelRegionDiagnostics(regionID: "expandedControlsRegion"))
                    #endif
                    .offset(x: placement.controls.minX, y: placement.controls.minY)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Panel Content")
                    .accessibilityIdentifier("expandedControlsRegion")
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredWidth = $0 }
            .onChange(of: regionControlWidth, initial: true) { _, value in dividedControlWidth = value }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Now Playing")
            .accessibilityIdentifier("expandedBottomPanel")
        }
        .frame(height: AdaptiveBottomPanelMetrics.height(width: width, layout: layout,
                                                       dividedControlWidth: dividedControlWidth,
                                                       showsOutputControls: showsSeparateOutputControls) + seekHeight)
        // On the open Duo the read-only lamps can occupy the strip below the controls.
        .padding(.bottom, usesDuoOpenLandscapePanel && layout == .ledHalf
                 ? -min(bottomInset, AdaptiveBottomPanelMetrics.indicatorSectionHeight) : 0)
        .background(palette.panelBackground)
        .overlay(alignment: .top) { Rectangle().fill(palette.panelTopStroke).frame(height: 1) }
    }

    private func seekBar(in range: Range<CGFloat>) -> some View {
        SeekBarView(player: player, drawsOnPanel: true)
            .frame(width: range.upperBound - range.lowerBound)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredSeekHeight = $0 }
            .offset(x: range.lowerBound)
    }

    private func positionedDisplay(in region: CGRect, side: LEDPanelSide) -> some View {
        display(in: region, side: side)
            .frame(width: region.width, height: region.height)
            .clipped()
            #if DEBUG
            .modifier(DuoPanelRegionDiagnostics(regionID: "expandedLEDRegion"))
            #endif
            .offset(x: region.minX, y: region.minY)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Display")
            .accessibilityIdentifier("expandedLEDRegion")
    }

    private func display(in region: CGRect, side: LEDPanelSide) -> some View {
        let displayHeight = max(1, region.height - 17)
        return LEDBezelPlate(corner: panelCorner, side: side, palette: palette) { shape in
            LEDDisplayView(
                player: player, height: displayHeight,
                visualizerHeight: layout == .classic ? 40 : max(20, displayHeight - 95), cornerShape: shape,
                alignsContentToBottom: layout == .ledHalf && displayHeight >= 130,
                informationScale: layout == .ledHalf && displayHeight >= 130 ? 1.2 : 1,
                emphasizesTitle: layout == .ledHalf, auxiliaryInformationScale: 1,
                layout: displayHeight < 100 ? .phoneStrip : .standard
            )
        }
        #if DEBUG
        .modifier(DuoPanelRegionDiagnostics(regionID: "expandedLEDPlate"))
        #endif
        .padding(AdaptiveBottomPanelMetrics.displayPadding)
    }

    private func controls(in region: CGRect) -> some View {
        ScrollView([.horizontal, .vertical]) {
            AdaptiveBottomControlsView(
                player: player, selectedItem: selectedItem, queue: queue, palette: palette,
                width: max(AdaptiveBottomPanelMetrics.minimumControlWidth, region.width),
                layout: layout, playItem: playItem, requestSaveCopy: requestSaveCopy,
                showsOutputControls: showsSeparateOutputControls, usesDeckVolumeRow: usesDuoOpenLandscapePanel
            )
        }
        .scrollIndicators(.hidden)
    }
}

#endif
