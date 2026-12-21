import AppKit
import RetoucheCore
import SwiftUI

/// The capture, fitted to the space it has, with its shapes. A drag draws with the current tool;
/// a drag on a shape moves it, on a handle of the selected shape resizes it. Delete removes the selection.
struct AnnotationCanvasView: View {
    @Bindable var model: EditorModel
    @State private var isDragging = false
    @FocusState private var isFocused: Bool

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
        .focused($isFocused)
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
                    // A click on a shape selects it: Delete then removes it, not text in a note.
                    if model.canvas.selectedID != nil { isFocused = true }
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
        let preview = model.canvas.preview(width: width, height: height)
        for area in model.canvas.hidden.map(\.shape) + (model.canvas.isHiding ? [preview].compactMap { $0 } : []) {
            hide(area, in: &context, width: width, height: height)
        }
        for (index, item) in model.canvas.items.enumerated() {
            ShapeDrawing.draw(item.shape.layout(width: width, height: height), number: index + 1,
                              selected: item.id == model.canvas.selectedID, in: &context)
        }
        if let preview, !model.canvas.isHiding {
            ShapeDrawing.draw(preview.layout(width: width, height: height), number: model.canvas.items.count + 1,
                              selected: false, in: &context)
        }
        for handle in model.canvas.handles(width: width, height: height) {
            let rect = CGRect(x: handle.point.x - 4, y: handle.point.y - 4, width: 8, height: 8)
            context.fill(Path(rect), with: .color(.white))
            context.stroke(Path(rect), with: .color(ShapeDrawing.accent), lineWidth: 1.5)
        }
    }

    /// The mosaic the saved image gets.
    private func hide(_ area: RetoucheCore.Shape, in context: inout GraphicsContext, width: Double, height: Double) {
        let average = Redaction.averageColor(of: area, in: model.pending.image)
        let unit = width / max(Double(model.pending.pointSize.width), 1)
        for cell in Redaction.cells(for: area, width: width, height: height, unit: unit) {
            // A hair larger, so no line of the capture shows between two cells.
            let rect = CGRect(x: cell.rect.x, y: cell.rect.y, width: cell.rect.width, height: cell.rect.height)
            context.fill(Path(rect.insetBy(dx: -0.25, dy: -0.25)), with: .color(Color(cgColor: Redaction.color(average, shade: cell.shade))))
        }
    }
}
