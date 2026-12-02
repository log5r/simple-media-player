import SwiftUI

extension EnvironmentValues {
    @Entry var usesPhoneLayout = false
    @Entry var usesDividedDisplay = false
    #if os(iOS)
    @Entry var libraryBottomInset: CGFloat = 0
    @Entry var usesDuoOpenLandscapePanel = false
    @Entry var usesTouchControls = true
    #else
    @Entry var usesTouchControls = false
    #endif
}

extension View {
    func platformEditorFrame(width: CGFloat, height: CGFloat? = nil) -> some View {
        #if os(iOS)
        frame(maxWidth: width, maxHeight: height)
        #else
        frame(width: width, height: height)
        #endif
    }
}

enum EditorLayoutMetrics {
    #if os(iOS)
    static let minimumScrollHeight: CGFloat = 0
    static let mediaInfoHeight: CGFloat = 720
    #else
    static let minimumScrollHeight: CGFloat = 420
    static let mediaInfoHeight: CGFloat = 600
    #endif
}
