import RetoucheCore
import SwiftUI

/// Sorts a remark, in the editor and in the review window: bug or impression, category, priority.
/// One small menu, so it stays out of the way of a remark that needs none of it.
struct TriageMenu: View {
    @Binding var triage: RemarkTriage

    var body: some View {
        Menu {
            Picker("Kind", selection: $triage.nature) {
                Text("Not Set").tag(RemarkNature?.none)
                ForEach(RemarkNature.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            Picker("Category", selection: $triage.category) {
                Text("Not Set").tag(RemarkCategory?.none)
                ForEach(RemarkCategory.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            Picker("Priority", selection: priority) {
                ForEach(RemarkPriority.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if !triage.isEmpty {
                Divider()
                Button("Clear") { triage = RemarkTriage() }
            }
        } label: {
            Label(title, systemImage: triage.priority == .high ? "exclamationmark.circle" : "tag")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .font(.callout)
        .fixedSize()
        .help("A bug is fixed; for an impression, Claude proposes options first. High priorities come first.")
        .accessibilityLabel("Sort the remark: \(title)")
    }

    private var title: String {
        triage.labels.isEmpty ? "Sort" : triage.labels.joined(separator: " · ")
    }

    /// Normal is the default: choosing it leaves nothing set.
    private var priority: Binding<RemarkPriority> {
        Binding(get: { triage.priority ?? .normal }, set: { triage.priority = $0 == .normal ? nil : $0 })
    }
}
