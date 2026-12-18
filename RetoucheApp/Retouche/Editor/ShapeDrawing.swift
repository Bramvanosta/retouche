import RetoucheCore
import SwiftUI

/// Draws a remark's shape and its numbered badge on screen, as the renderer draws them on the images.
enum ShapeDrawing {
    static let accent = Color(
        .sRGB, red: AnnotationStyle.color.red, green: AnnotationStyle.color.green, blue: AnnotationStyle.color.blue
    )

    static func draw(_ layout: ShapeLayout, number: Int, selected: Bool, in context: inout GraphicsContext) {
        var path = Path()
        switch layout.figure {
        case let .rect(rect):
            path.addRect(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
        case let .arrow(from, to, wings):
            path.move(to: CGPoint(x: from.x, y: from.y))
            path.addLine(to: CGPoint(x: to.x, y: to.y))
            for wing in wings {
                path.move(to: CGPoint(x: to.x, y: to.y))
                path.addLine(to: CGPoint(x: wing.x, y: wing.y))
            }
        case let .pin(center, ringRadius, stemFrom):
            path.addEllipse(in: CGRect(x: center.x - ringRadius, y: center.y - ringRadius,
                                       width: ringRadius * 2, height: ringRadius * 2))
            let dx = center.x - stemFrom.x, dy = center.y - stemFrom.y
            let length = max(hypot(dx, dy), 0.0001)
            let stop = max(length - ringRadius, 0) / length
            path.move(to: CGPoint(x: stemFrom.x, y: stemFrom.y))
            path.addLine(to: CGPoint(x: stemFrom.x + dx * stop, y: stemFrom.y + dy * stop))
        case .window:
            break
        }
        let style = StrokeStyle(lineWidth: layout.lineWidth, lineCap: .round, lineJoin: .round)
        var halo = style
        halo.lineWidth += selected ? 5 : 2
        context.stroke(path, with: .color(.white.opacity(selected ? 1 : 0.85)), style: halo)
        context.stroke(path, with: .color(accent), style: style)

        let badge = CGRect(
            x: layout.badgeCenter.x - layout.badgeRadius, y: layout.badgeCenter.y - layout.badgeRadius,
            width: layout.badgeRadius * 2, height: layout.badgeRadius * 2
        )
        context.fill(Path(ellipseIn: badge), with: .color(accent))
        context.stroke(Path(ellipseIn: badge), with: .color(.white), lineWidth: 1.5)
        context.draw(
            Text("\(number)").font(.system(size: AnnotationStyle.badgeFontSize, weight: .bold)).foregroundStyle(.white),
            at: CGPoint(x: layout.badgeCenter.x, y: layout.badgeCenter.y)
        )
    }
}
