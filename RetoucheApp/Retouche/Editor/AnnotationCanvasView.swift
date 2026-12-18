import AppKit
import RetoucheCore
import SwiftUI

/// The capture, fitted to the space it has, with its shapes. A drag draws with the current tool;
/// a drag on a shape moves it, on a handle of the selected shape resizes it. Delete removes the selection.
struct AnnotationCanvasView: View {
    @Bindable var model: EditorModel
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geometry in
            let size = fittedSize(in: geometry.size)
            ZStack {
                Image(decorative: model.pending.image, scale: model.pending.scale)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)

                Canvas { context, canvasSize in
                    draw(in: &context, width: canvasSize.width, height: canvasSize.height)
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .gesture(dragGesture(size: size))
                .onHover { inside in
                    if inside { NSCursor.crosshair.push() } else { NSCursor.pop() }
                }
            }
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            guard model.canvas.selectedID != nil else { return .ignored }
            model.canvas.removeSelected()
            return .handled
        }
    }

    /// The capture's size in points, scaled down to fit, never up.
    private func fittedSize(in available: CGSize) -> CGSize {
        let image = model.pending.pointSize
        guard image.width > 0, image.height > 0 else { return .zero }
        let factor = min(available.width / image.width, available.height / image.height, 1)
        return CGSize(width: (image.width * factor).rounded(.down), height: (image.height * factor).rounded(.down))
    }

    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let w = Double(size.width), h = Double(size.height)
                if !isDragging {
                    isDragging = true
                    model.canvas.mouseDown(at: point(value.startLocation), width: w, height: h, tool: model.tool)
                }
                model.canvas.mouseDragged(to: point(value.location), width: w, height: h)
            }
            .onEnded { value in
                isDragging = false
                if let created = model.canvas.mouseUp(
                    at: point(value.location), width: Double(size.width), height: Double(size.height)
                ) {
                    model.focusRequest = created
                }
            }
    }

    private func point(_ location: CGPoint) -> Point2D {
        Point2D(x: Double(location.x), y: Double(location.y))
    }

    // MARK: - Drawing

    private func draw(in context: inout GraphicsContext, width: Double, height: Double) {
        for (index, item) in model.canvas.items.enumerated() {
            draw(item.shape.layout(width: width, height: height), number: index + 1,
                 selected: item.id == model.canvas.selectedID, in: &context)
        }
        if let preview = model.canvas.preview(width: width, height: height) {
            draw(preview.layout(width: width, height: height), number: model.canvas.items.count + 1,
                 selected: false, in: &context)
        }
        for handle in model.canvas.handles(width: width, height: height) {
            let rect = CGRect(x: handle.point.x - 4, y: handle.point.y - 4, width: 8, height: 8)
            context.fill(Path(rect), with: .color(.white))
            context.stroke(Path(rect), with: .color(Self.accent), lineWidth: 1.5)
        }
    }

    static let accent = Color(
        .sRGB, red: AnnotationStyle.color.red, green: AnnotationStyle.color.green, blue: AnnotationStyle.color.blue
    )

    private func draw(_ layout: ShapeLayout, number: Int, selected: Bool, in context: inout GraphicsContext) {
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
        context.stroke(path, with: .color(Self.accent), style: style)

        let badge = CGRect(
            x: layout.badgeCenter.x - layout.badgeRadius, y: layout.badgeCenter.y - layout.badgeRadius,
            width: layout.badgeRadius * 2, height: layout.badgeRadius * 2
        )
        context.fill(Path(ellipseIn: badge), with: .color(Self.accent))
        context.stroke(Path(ellipseIn: badge), with: .color(.white), lineWidth: 1.5)
        context.draw(
            Text("\(number)").font(.system(size: AnnotationStyle.badgeFontSize, weight: .bold)).foregroundStyle(.white),
            at: CGPoint(x: layout.badgeCenter.x, y: layout.badgeCenter.y)
        )
    }
}
