import AppKit
import DiskdiaryCore
import SwiftUI

/// The result of the last `diskdiary verify` of a job: what was checked and
/// the files whose backup copy is damaged or can't be read.
struct VerifyProblemsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let job: String
    /// Shown as a sheet (with a Done button) rather than in its own window.
    var inSheet = false

    var body: some View {
        let j = model.status?.jobs.first { $0.name == job }
        VStack(alignment: .leading, spacing: 10) {
            Text("Last check of \(job)").font(.headline)
            if let v = j?.verify {
                Text(v.summary(now: Int(Date().timeIntervalSince1970)))
                    .foregroundStyle(v.bad > 0 ? .orange : .secondary)
                Text("Snapshot \(v.snapshot), \(v.files) file\(v.files == 1 ? "" : "s") compared\(v.snapshotOnly ? " on the backup disk only" : " with the source").")
                    .font(.callout).foregroundStyle(.secondary)
                if v.problems.isEmpty {
                    ContentUnavailableView("No damaged files", systemImage: "checkmark.seal",
                                           description: Text("Every file checked reads back the same as it was backed up."))
                        .frame(minHeight: 160)
                } else {
                    List(v.problems) { p in row(p, v, j!) }
                        .frame(minHeight: 220)
                    Text("Backups copy a file only when its size or date changes, so a damaged copy stays as it is. Where the original is fine, save it again (or touch it in Terminal) and the next backup copies it afresh.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ContentUnavailableView("Not checked yet", systemImage: "questionmark.folder",
                                       description: Text("Use Verify Whole Backup… in the job's menu."))
                    .frame(minHeight: 160)
            }
            if inSheet {
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            }
        }
        .padding(16)
        .frame(minWidth: 520)
    }

    private func row(_ p: VerifyResult.Problem, _ v: VerifyResult, _ j: JobStatus) -> some View {
        HStack(alignment: .top) {
            Image(systemName: p.kind == "corrupted" ? "exclamationmark.triangle.fill" : "eye.slash")
                .foregroundStyle(.orange).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.path).lineLimit(1).truncationMode(.middle).help(p.path)
                Text(p.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Backup Copy") { reveal(j.dest + "/" + v.snapshot + "/" + p.path) }
                .controlSize(.small).disabled(!j.destAvailable)
            Button("Original") { reveal(j.source + "/" + p.path) }
                .controlSize(.small)
        }
    }

    private func reveal(_ path: String) {
        let u = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        else { NSWorkspace.shared.activateFileViewerSelecting([u.deletingLastPathComponent()]) }
    }
}
