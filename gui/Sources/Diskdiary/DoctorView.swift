import AppKit
import DiskdiaryCore
import SwiftUI

/// `diskdiary doctor`: the problems in the setup, each with what fixes it.
struct DoctorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var result: Result<DoctorReport, AppError>?
    @State private var working: String?
    @State private var changesJob: JobRef?
    @State private var problemsJob: JobRef?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Setup check").font(.headline)
            switch result {
            case nil:
                HStack { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 200)
            case .failure(let e):
                Text(e.message).foregroundStyle(.orange).frame(maxWidth: .infinity, minHeight: 200)
            case .success(let r) where r.problems.isEmpty:
                ContentUnavailableView("No problems found", systemImage: "checkmark.seal",
                                       description: Text("Agents, permissions, backup disks and options look right."))
                    .frame(minHeight: 200)
            case .success(let r):
                List(r.problems) { p in row(p) }
                    .frame(minHeight: 260)
            }
            HStack {
                Button("Check Again") { Task { await load() } }.disabled(result == nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 600)
        .task { await load() }
        .sheet(item: $changesJob) { ref in ChangesView(job: ref.id).environment(model) }
        .sheet(item: $problemsJob) { ref in VerifyProblemsView(job: ref.id, inSheet: true).environment(model) }
    }

    private func row(_ p: DoctorReport.Problem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(p.level)).foregroundStyle(color(p.level)).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.job.isEmpty ? p.title : "\(p.job): \(p.title)").fontWeight(.medium)
                Text(p.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !p.fix.isEmpty {
                    Text(p.fix).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer()
            if let label = p.actionLabel {
                Button(label) {
                    switch p.action {
                    case "changes": changesJob = JobRef(id: p.job)
                    case "verify_problems": problemsJob = JobRef(id: p.job)
                    default:
                        working = p.id
                        Task {
                            await model.fix(p)
                            working = nil
                            await load()
                        }
                    }
                }
                .controlSize(.small)
                .disabled(working != nil)
            }
        }
        .padding(.vertical, 3)
    }

    private func load() async {
        result = nil
        result = await model.doctor()
    }

    private func icon(_ level: String) -> String {
        switch level {
        case "error": "xmark.octagon.fill"
        case "warning": "exclamationmark.triangle.fill"
        default: "info.circle"
        }
    }

    private func color(_ level: String) -> Color {
        switch level {
        case "error": .red
        case "warning": .orange
        default: .secondary
        }
    }
}

private struct JobRef: Identifiable { let id: String }
