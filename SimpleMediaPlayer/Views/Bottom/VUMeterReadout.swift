import SwiftUI

enum VUMeterReadout {
    private static let window = CGRect(x: 7.5, y: 76.5, width: 36, height: 14)
    private static let amber = LEDColorValue.resolved("#FFB350").color
    private static let font = Font.custom(TimeDisplayStyle.sevenSegment.fontName, fixedSize: 10.5)

    static func drawWindow(in context: inout GraphicsContext) {
        let lip = Path(roundedRect: window.offsetBy(dx: 0, dy: 0.65), cornerRadius: 1)
        context.fill(lip, with: .color(LEDColorValue.resolved("#FFFBCD").color.opacity(0.6)))
        context.fill(Path(roundedRect: window, cornerRadius: 1), with: .color(LEDColorValue.resolved("#302E25").color))

        let well = window.insetBy(dx: 1, dy: 1)
        context.fill(
            Path(roundedRect: well, cornerRadius: 0.55),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: LEDColorValue.resolved("#35271E").color, location: 0),
                    .init(color: LEDColorValue.resolved("#1C1410").color, location: 0.55),
                    .init(color: LEDColorValue.resolved("#171A17").color, location: 1)
                ]),
                startPoint: CGPoint(x: well.minX, y: well.minY),
                endPoint: CGPoint(x: well.minX + well.width * 0.2, y: well.maxY)
            )
        )
    }

    static func draw(value: Int, in context: inout GraphicsContext) {
        let magnitude = String(value.magnitude)
        let signWidth: CGFloat = value == 0 ? 0 : 7.3
        let center = CGPoint(x: window.midX + signWidth / 2, y: window.midY)
        let ghost = Text(verbatim: String(repeating: "8", count: magnitude.count))
            .font(font).foregroundStyle(amber.opacity(0.065))
        context.draw(ghost, at: center)
        let digits = context.resolve(Text(verbatim: magnitude).font(font).foregroundStyle(amber))
        context.draw(digits, at: center)

        // 同梱の7セグフォントには「+」がないため、両方の符号を同じ太さで描く。
        guard value != 0 else { return }
        let digitWidth = digits.measure(in: window.size).width
        let signX = window.midX - digitWidth / 2
        let horizontal = CGRect(x: signX - 2.1, y: center.y - 0.6, width: 4.2, height: 1.2)
        context.fill(Path(horizontal), with: .color(amber))
        if value > 0 {
            let vertical = CGRect(x: signX - 0.6, y: center.y - 2.1, width: 1.2, height: 4.2)
            context.fill(Path(vertical), with: .color(amber))
        }
    }
}
