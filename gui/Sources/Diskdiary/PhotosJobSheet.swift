import AppKit
import DiskdiaryCore
import SwiftUI

/// The iPhones to offer for a photo import: "Any iPhone", those connected
/// by cable now (ImageCaptureCore), and those this Mac knows from Finder
/// backups and libimobiledevice (the same list as New iPhone Backup…).
struct PhotoDeviceChoices: Equatable {
    var choices: [(udid: String, label: String)] = [("", "Any iPhone connected by cable")]

    static func == (a: Self, b: Self) -> Bool { a.choices.map(\.udid) == b.choices.map(\.udid) }

    @MainActor
    static func load(_ model: AppModel, keep: String) async -> PhotoDeviceChoices {
        var r = PhotoDeviceChoices()
        var seen: Set<String> = [""]
        func add(_ udid: String, _ label: String) {
            let k = ICCPhotoDevice.normalized(udid)
            guard !k.isEmpty, !seen.contains(k) else { return }
            seen.insert(k)
            r.choices.append((udid, label))
        }
        for d in await ICCPhotoDevice.list() { add(d.udid, "\(d.name) (connected)") }
        if case .success(let rep) = await model.iphoneDevices() {
            for c in rep.connected { add(c.udid, c.name.isEmpty ? c.udid : c.name) }
            for b in rep.finder { add(b.udid, b.name.isEmpty ? b.udid : b.name) }
        }
        if !seen.contains(ICCPhotoDevice.normalized(keep)) { r.choices.append((keep, keep)) }
        return r
    }
}

/// Settings → Jobs → + → New Photo Import…: which iPhone, which folder.
struct PhotosJobSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Names already in the configuration (jobs and photo imports share them).
    let existing: [String]
    let added: (String) -> Void

    @State private var cfg = PhotosConfig(name: "")
    @State private var devices: PhotoDeviceChoices?
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Text("DiskDiary copies the photos and videos from the iPhone into a folder whenever the iPhone is connected with a cable and unlocked, like Image Capture does. Each item is copied once: the folder keeps a list of what was imported.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } header: { Text("New photo import") }

                Section {
                    PhotoDevicePicker(device: $cfg.device, devices: devices)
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
                        TextField("Name", text: $cfg.name, prompt: Text("photos"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                    }
                    PathField(title: "Into", path: $cfg.folder,
                              message: "Choose the folder for the photos and videos", canCreate: true)
                    Toggle("A folder for each year", isOn: $cfg.byYear)
                    Text(cfg.byYear ? "Items go into 2025, 2026, … by the date they were taken."
                                    : "All items go into the one folder, with their names from the iPhone.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section { DeleteFromDeviceToggle(on: $cfg.deleteFromDevice) }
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
                Button("Add Import") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || cfg.folder.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 560, height: 620)
        .task {
            cfg.name = uniqueName("photos", existing: existing)
            cfg.folder = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Pictures/iPhone").path
            await load()
        }
    }

    private func load() async {
        devices = nil
        devices = await PhotoDeviceChoices.load(model, keep: cfg.device)
    }

    private func save() {
        if let p = cfg.problems().first { error = p; return }
        var d = model.loadDocument()
        if d.hasSection(.init(.job, cfg.name)) || d.hasSection(.init(.photos, cfg.name)) {
            error = "A job called \"\(cfg.name)\" already exists."
            return
        }
        cfg.write(to: &d)
        saving = true
        error = nil
        Task {
            do {
                try await model.save(d)
                saving = false
                added(cfg.name)
                dismiss()
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }
}

struct PhotoDevicePicker: View {
    @Binding var device: String
    let devices: PhotoDeviceChoices?

    var body: some View {
        if let devices {
            Picker("iPhone", selection: $device) {
                ForEach(devices.choices, id: \.udid) { c in Text(c.label).tag(c.udid) }
            }
            Text(device.isEmpty
                 ? "Whichever iPhone is connected is imported. With several iPhones, choose one, or add an import for each."
                 : "Only this iPhone is imported. The first time, unlock it and tap Trust when it asks.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

/// The delete_from_device switch. Turning it on asks twice: once about
/// what it does, once about iCloud Photos.
struct DeleteFromDeviceToggle: View {
    @Binding var on: Bool

    var body: some View {
        Toggle("Delete from the iPhone what was imported before", isOn: Binding(
            get: { on },
            set: { new in
                if !new { on = false; return }
                guard Alerts.confirm(
                    title: "Delete photos and videos from the iPhone?",
                    text: "After each import DiskDiary deletes from the iPhone the items that an earlier import copied and that are still in the folder, unchanged (checked byte by byte against what was copied). Items copied in the same import are kept until the next one. The folder then holds the only copy on this Mac: back it up too.",
                    ok: "Continue") else { return }
                guard Alerts.confirm(
                    title: "This also deletes them from iCloud Photos",
                    text: "If iCloud Photos is on for the iPhone, deleting an item on the iPhone deletes it from iCloud and from every device signed in to the same Apple Account. Turn this on only if the folder is where you keep your photos.",
                    ok: "Delete After Import") else { return }
                on = true
            }))
        Text(on
             ? "On: items imported by an earlier import are deleted from the iPhone (and from iCloud Photos, if it is on). An item is kept on the iPhone if its copy is missing or changed."
             : "Off: the iPhone keeps everything; only new items are copied.")
            .font(.caption).foregroundStyle(on ? .orange : .secondary)
            .fixedSize(horizontal: false, vertical: true)
        Text("With iCloud Photos and \u{201C}Optimise iPhone Storage\u{201D}, the iPhone may hold only small copies of older items: those can't be imported until the iPhone downloads them (Settings → Photos → Download and Keep Originals). If the folder gets JPG and MOV files instead of HEIC and HEVC, set the iPhone to keep originals: Settings → Photos → Transfer to Mac or PC → Keep Originals.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Editing an existing [photos NAME] in Settings → Jobs.
struct PhotosEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var cfg: PhotosConfig
    @State private var devices: PhotoDeviceChoices?

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    Text(cfg.name)
                }
                PhotoDevicePicker(device: $cfg.device, devices: devices)
                PathField(title: "Into", path: $cfg.folder,
                          message: "Choose the folder for the photos and videos", canCreate: true)
                Toggle("A folder for each year", isOn: $cfg.byYear)
            } header: {
                HStack {
                    Text("Photo import")
                    Spacer()
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Look for iPhones again")
                }
            } footer: {
                Text("The folder keeps the list of what was imported (.diskdiary-photos.json). If you choose another folder, everything is imported again into it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Photos already in the folder") {
                Toggle("Compare their contents", isOn: $cfg.compareContents)
                Text(cfg.compareContents
                     ? "On: a file with the same name is taken as the copy only if its bytes are the same. Every new item is downloaded to compare it, which is slow for a large library."
                     : "Off: a file with the same name, size and date taken is taken as the copy without downloading the item. Before an item is deleted from the iPhone, it is always compared byte by byte.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section { DeleteFromDeviceToggle(on: $cfg.deleteFromDevice) }

            Section("Automatic imports") {
                Toggle("Import automatically when the iPhone is connected", isOn: $cfg.auto)
                NumberField(title: "At most every", value: $cfg.minInterval,
                            placeholder: PhotosConfig.defaultMinInterval, suffix: "minutes")
                    .disabled(!cfg.auto)
                Text("DiskDiary looks for the iPhone every 15 minutes, as for disks. Import Now in the menu imports at once.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: cfg.name) { await load() }
    }

    private func load() async {
        devices = nil
        devices = await PhotoDeviceChoices.load(model, keep: cfg.device)
    }
}
