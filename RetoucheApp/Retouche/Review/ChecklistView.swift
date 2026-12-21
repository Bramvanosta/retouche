import AppKit
import KeyboardShortcuts
import RetoucheCore
import SwiftUI

/// The items of a checklist, in the review window's list.
struct ChecklistItemList: View {
    @Bindable var model: ReviewModel
    let checklist: Checklist

    var body: some View {
        List(selection: $model.selectedItemID) {
            if let summary = checklist.summary {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
                    .selectionDisabled()
            }
            ForEach(checklist.items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    CheckResultIcon(result: item.result)
                    Text(item.text)
                        .foregroundStyle(item.result == .skipped ? .secondary : .primary)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 3)
                .tag(item.id)
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    model.archive(checklist)
                } label: {
                    Label("Put Away", systemImage: "archivebox")
                }
                .help("Put this checklist away: its remarks stay")
            }
        }
    }
}

struct CheckResultIcon: View {
    let result: CheckResult?

    var body: some View {
        let (symbol, color): (String, Color) = switch result {
        case .passed: ("checkmark.circle.fill", .green)
        case .failed: ("xmark.circle.fill", .red)
        case .skipped: ("minus.circle.fill", .gray)
        case nil: ("circle", .secondary)
        }
        Image(systemName: symbol)
            .foregroundStyle(color)
            .accessibilityLabel(result?.label ?? "To check")
    }
}

/// One item: how to check it, what the user found, the remark that says what failed.
struct ChecklistItemView: View {
    let model: ReviewModel
    let checklist: Checklist
    let item: ChecklistItem

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(item.text)
                        .font(.title2.weight(.semibold))
                        .textSelection(.enabled)
                    if let how = item.how {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("How to Check").font(.headline)
                            Text(how).textSelection(.enabled)
                        }
                    }
                    if let url = item.url, let link = URL(string: url), ["http", "https"].contains(link.scheme) {
                        Link(destination: link) { Label(url, systemImage: "safari") }
                    }
                    if item.result == .failed { failure }
                    if let source = checklist.source {
                        Text("Written from \(source), \(checklist.createdAt.formatted(.relative(presentation: .named)))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            actionBar
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
        }
    }

    @ViewBuilder
    private var failure: some View {
        if let remark = model.failedRemark {
            Button {
                model.reveal(remark.id)
            } label: {
                HStack {
                    Text(remark.id).font(.system(.body, design: .monospaced)).fontWeight(.semibold)
                    StatusBadge(status: remark.remark.status)
                    Text(remark.remark.note).lineLimit(1)
                }
            }
            .help("Show the remark")
        } else {
            let shortcut = KeyboardShortcuts.getShortcut(for: .newRemark).map { "\($0)" }
            Label(
                shortcut.map { "To tell Claude what failed, click the window and press \($0): the next new remark goes with this item." }
                    ?? "To tell Claude what failed, set a capture shortcut in Settings, then capture the window: the next new remark goes with this item.",
                systemImage: "camera.viewfinder"
            )
        }
    }

    private var actionBar: some View {
        HStack {
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            if item.result != nil {
                Button("Clear") { model.check(nil) }
            }
            Spacer()
            Button("Skip") { model.check(.skipped) }
            Button("Failed") { model.check(.failed) }
            Button("Passed") { model.check(.passed) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
        }
    }
}
