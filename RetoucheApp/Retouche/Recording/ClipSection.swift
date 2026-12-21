import RetoucheCore
import SwiftUI

/// The last seconds before the capture, in the editor: look through them, drop steps, or leave it all out.
struct ClipSection: View {
    @Bindable var model: EditorModel
    let clip: RecordedClip
    @State private var position = 0.0

    var body: some View {
        Section {
            Toggle("Add the last \(Int(clip.duration.rounded())) seconds", isOn: $model.includesClip)
                .disabled(!model.canvas.hidden.isEmpty)
            if model.savesClip {
                if let frame = clip.frames.last(where: { $0.at <= position - 0.0001 }) ?? clip.frames.first,
                   let image = NSImage(data: frame.jpeg) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    Slider(value: $position, in: min(clip.frames.first?.at ?? -1, -0.1)...0) { Text("Time") }
                        .labelsHidden()
                        .accessibilityLabel("Time in the clip")
                }
                ForEach(Array(model.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline) {
                        Text(step.at.formatted(.number.precision(.fractionLength(1))) + " s")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                        Text(step.text)
                        Spacer(minLength: 0)
                        Button {
                            model.steps.remove(at: index)
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove this step")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { position = step.at }
                }
            }
        } header: {
            Text("What Happened Before")
        } footer: {
            if !model.canvas.hidden.isEmpty {
                Text("Left out: the clip would show what you hid on the capture.")
            } else if model.savesClip {
                Text("Check that nothing private shows. Claude gets the key moments as images, and the steps; never what you typed.")
            }
        }
    }
}
