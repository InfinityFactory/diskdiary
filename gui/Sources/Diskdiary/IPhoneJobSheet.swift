import AppKit
import DiskdiaryCore
import SwiftUI

/// Settings → Jobs → + → New iPhone Backup…: pick how, which iPhone and where.
struct IPhoneJobSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Job names already in the configuration.
    let existing: [String]
    /// Called with the new job's name once it is saved.
    let added: (String) -> Void

    @State private var mode = "finder"
    @State private var report: Result<IPhoneDevicesReport, AppError>?
    @State private var device = ""
    @State private var name = ""
    @State private var dest = ""
    @State private var pickedVolume: String?
    @State private var deleteSource = false
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Picker("How", selection: $mode) {
                        Text("Snapshots of Finder's backups").tag("finder")
                        Text("Directly, with libimobiledevice").tag("direct")
                    }
                    .pickerStyle(.radioGroup)
                    Text(mode == "finder"
                         ? "Back up the iPhone in Finder to this Mac as usual. After each backup DiskDiary keeps a snapshot of it on the backup disk, sharing what didn't change with the last one."
                         : "DiskDiary backs up the iPhone itself while it is connected and unlocked, about once a day, with the free libimobiledevice tools. Finder is not involved.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } header: { Text("New iPhone backup") }

                Section {
                    devicePicker
                } header: {
                    HStack {
                        Text("iPhone")
                        Spacer()
                        Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help("Look again")
                    }
                }

                Section("Where") {
                    LabeledContent("Name") {
                        TextField("Name", text: $name, prompt: Text("iphone"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                    }
                    PathField(title: "To", path: $dest,
                              message: "Choose an empty folder on the backup disk, or the disk itself",
                              canCreate: true, transform: destination)
                }

                if mode == "finder" {
                    Section { DeleteSourceToggle(on: $deleteSource) }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.callout)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Job") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || device.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 560, height: 600)
        .task { name = uniqueName("iphone", existing: existing); await load() }
        .onChange(of: mode) { _, _ in pickFirst() }
        .onChange(of: name) { old, new in
            if !JobConfig.isValidName(new) { error = JobConfig(name: new).problems().first }
            else if !JobConfig.isValidName(old) { error = nil }
            guard let v = pickedVolume, dest == volumeDest(v, old) else { return }
            dest = volumeDest(v, new)
        }
    }

    @ViewBuilder private var devicePicker: some View {
        switch report {
        case nil:
            ProgressView().controlSize(.small)
        case .failure(let e):
            Label(e.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .success(let r):
            let choices = r.choices(mode: mode)
            if mode == "finder" && !r.access {
                Text("DiskDiary can't read Finder's backups. Give DiskDiary Full Disk Access, then look again.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Button("Open Full Disk Access settings") { FullDiskAccessNote.openSettings() }
            } else if mode == "direct" && !r.tools {
                Text("Install libimobiledevice first, in Terminal: brew install libimobiledevice. Then look again.")
                    .foregroundStyle(.orange).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if choices.isEmpty {
                Text(mode == "finder"
                     ? "There is no Finder backup on this Mac yet. Connect the iPhone, select it in Finder's sidebar, choose \u{201C}Back up all of the data on your iPhone to this Mac\u{201D} and click Back Up Now. Then look again."
                     : "No iPhone is connected. Connect it with a cable, unlock it, and tap Trust if it asks. Then look again.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("iPhone", selection: $device) {
                    ForEach(choices, id: \.udid) { c in Text(c.label).tag(c.udid) }
                }
                if mode == "finder", let b = r.finder.first(where: { $0.udid == device }), b.encrypted == false {
                    Text("This backup is not encrypted, so passwords, Health data and Wi-Fi settings are left out. To include them, turn on \u{201C}Encrypt local backup\u{201D} in Finder.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func load() async {
        report = await model.iphoneDevices()
        pickFirst()
    }

    /// Keep the chosen iPhone when it is offered in this mode, else the first one.
    private func pickFirst() {
        guard case .success(let r)? = report else { return }
        let ids = r.choices(mode: mode).map(\.udid)
        if !ids.contains(device) { device = ids.first ?? "" }
    }

    private func save() {
        var job = JobConfig(name: name)
        job.isIPhone = true
        job.iphoneMode = mode
        job.device = device
        job.dest = dest
        job.deleteSource = mode == "finder" && deleteSource
        if let p = job.problems().first { error = p; return }
        var d = model.loadDocument()
        if d.hasJobNamed(name) { error = "A job called \"\(name)\" already exists."; return }
        job.write(to: &d)
        saving = true
        error = nil
        Task {
            do {
                try await model.save(d)
                saving = false
                added(name)
                dismiss()
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }

    private func destination(_ picked: String) -> String {
        if URL(fileURLWithPath: picked).deletingLastPathComponent().path == "/Volumes" {
            pickedVolume = picked
            return volumeDest(picked, name)
        }
        pickedVolume = nil
        return picked
    }

    /// Without the name while it is not a valid one ("..", "-x"): the name's error shows instead.
    private func volumeDest(_ volume: String, _ name: String) -> String {
        let base = URL(fileURLWithPath: volume).appendingPathComponent("diskdiary")
        return JobConfig.isValidName(name) ? base.appendingPathComponent(name).path : base.path
    }
}

/// The delete_source switch, with what it means when on.
struct DeleteSourceToggle: View {
    @Binding var on: Bool

    var body: some View {
        Toggle("Delete Finder's copy from this Mac after each snapshot", isOn: $on)
        Text(on
             ? "The snapshot on the backup disk becomes the only copy of the iPhone's backup: if that disk fails, the backup is lost. DiskDiary deletes Finder's copy only after the snapshot finished without warnings, its new files were read back and found identical, and Finder is not writing. To restore, use Prepare for Restore… in the Snapshots window."
             : "Frees the space Finder's backups take on this Mac (often 50–250 GB). Off: Finder keeps its copy and the backup disk has the history.")
            .font(.caption).foregroundStyle(on ? .orange : .secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
