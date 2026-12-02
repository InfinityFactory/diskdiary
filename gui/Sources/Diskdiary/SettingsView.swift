import AppKit
import DiskdiaryCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            JobsTab().tabItem { Label("Jobs", systemImage: "externaldrive") }
            KeepalivesTab().tabItem { Label("Keepalives", systemImage: "waveform.path.ecg") }
            GeneralTab().tabItem { Label("General", systemImage: "gearshape") }
            AboutTab().tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(minWidth: 720, minHeight: 560)
    }
}

// MARK: - shared list + editor layout

/// A list of section names on the left, an editor on the right, Save/Revert below.
struct SectionEditorShell<Editor: View>: View {
    let names: [String]
    @Binding var selection: String?
    let dirty: Bool
    let error: String?
    let saving: Bool
    let add: () -> Void
    let remove: () -> Void
    let save: () -> Void
    let revert: () -> Void
    let emptyTitle: String
    /// More ways to add, offered in a menu on + next to the plain "add".
    var addMore: [(label: String, action: () -> Void)] = []
    @ViewBuilder let editor: () -> Editor

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(names, id: \.self, selection: $selection) { Text($0) }
                Divider()
                HStack(spacing: 2) {
                    if addMore.isEmpty {
                        Button(action: add) { Image(systemName: "plus").frame(width: 22, height: 18) }
                            .help("Add")
                    } else {
                        Menu {
                            Button("New Backup", action: add)
                            ForEach(addMore.indices, id: \.self) { i in Button(addMore[i].label, action: addMore[i].action) }
                        } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Add")
                    }
                    Button(action: remove) { Image(systemName: "minus").frame(width: 22, height: 18) }
                        .disabled(selection == nil)
                        .help("Delete")
                    Spacer()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(6)
            }
            .frame(width: 180)
            Divider()
            VStack(spacing: 0) {
                if selection != nil {
                    editor()
                    Divider()
                    HStack {
                        if let error {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange).font(.callout)
                                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if saving { ProgressView().controlSize(.small) }
                        Button("Revert", action: revert).disabled(!dirty || saving)
                        Button("Save", action: save)
                            .keyboardShortcut("s")
                            .buttonStyle(.borderedProminent)
                            .disabled(!dirty || saving)
                    }
                    .padding(12)
                } else {
                    ContentUnavailableView(emptyTitle, systemImage: "sidebar.left",
                                           description: Text("Select one on the left, or add one with +."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

func uniqueName(_ base: String, existing: [String]) -> String {
    if !existing.contains(base) { return base }
    var i = 2
    while existing.contains("\(base)\(i)") { i += 1 }
    return "\(base)\(i)"
}

/// A path shown as text with a "Choose…" button.
struct PathField: View {
    let title: String
    @Binding var path: String
    let message: String
    var canCreate = false
    var transform: (String) -> String = { $0 }

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField(title, text: $path, prompt: Text("/Volumes/…"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                Button("Choose…") {
                    if let p = Alerts.chooseFolder(message: message, start: path, canCreate: canCreate) {
                        path = transform(p)
                    }
                }
            }
        }
    }
}

struct NumberField: View {
    let title: String
    @Binding var value: String
    let placeholder: String
    var suffix: String = ""

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, text: $value, prompt: Text(placeholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                if !suffix.isEmpty { Text(suffix).foregroundStyle(.secondary) }
            }
        }
    }
}

// MARK: - jobs

struct JobsTab: View {
    @Environment(AppModel.self) private var model
    @State private var doc = IniDocument(text: "")
    @State private var names: [String] = []
    @State private var selection: String?
    @State private var current: String?
    @State private var draft = JobConfig(name: "")
    @State private var original = JobConfig(name: "")
    @State private var isNew = false
    @State private var error: String?
    @State private var saving = false
    @State private var showIPhone = false
    /// [photos NAME] sections, listed with the jobs (they share names).
    @State private var photoNames: [String] = []
    @State private var pdraft = PhotosConfig(name: "")
    @State private var poriginal = PhotosConfig(name: "")
    @State private var showPhotos = false

    private var isPhotos: Bool { current.map { photoNames.contains($0) } ?? false }
    private var dirty: Bool { isNew || (isPhotos ? pdraft != poriginal : draft != original) }

    var body: some View {
        SectionEditorShell(
            names: names, selection: $selection, dirty: dirty,
            error: error, saving: saving,
            add: add, remove: remove, save: save, revert: { load(current) },
            emptyTitle: "No job selected",
            addMore: [("New iPhone Backup…", { if !isNew { showIPhone = true } }),
                      ("New Photo Import…", { if !isNew { showPhotos = true } })]
        ) {
            if isPhotos {
                PhotosEditor(cfg: $pdraft)
            } else {
                JobEditor(job: $draft, isNew: isNew)
            }
        }
        .sheet(isPresented: $showIPhone) {
            IPhoneJobSheet(existing: names) { reload(select: $0) }.environment(model)
        }
        .sheet(isPresented: $showPhotos) {
            PhotosJobSheet(existing: names) { reload(select: $0) }.environment(model)
        }
        .onAppear { reload(select: selection) }
        .onChange(of: selection) { _, new in
            guard new != current else { return }
            if dirty && !Alerts.confirm(title: "Discard your changes to \"\(current ?? draft.name)\"?",
                                                                 text: "They haven't been saved.", ok: "Discard") {
                selection = current
                return
            }
            if isNew, let c = current { names.removeAll { $0 == c }; isNew = false }
            load(new)
        }
    }

    private func reload(select: String?) {
        doc = model.loadDocument()
        photoNames = doc.sections(.photos)
        names = doc.sections(.job) + photoNames
        let s = select.flatMap { names.contains($0) ? $0 : nil } ?? names.first
        isNew = false
        current = s
        selection = s
        load(s)
    }

    private func load(_ name: String?) {
        current = name
        error = nil
        guard let name else { return }
        if isNew { draft = JobConfig(name: name); original = draft; return }
        if photoNames.contains(name) {
            pdraft = PhotosConfig(from: doc, name: name)
            poriginal = pdraft
            return
        }
        draft = JobConfig(from: doc, name: name)
        original = draft
    }

    private func add() {
        if isNew { return }
        let n = uniqueName("backup", existing: names)
        names.append(n)
        isNew = true
        current = n
        selection = n
        draft = JobConfig(name: n)
        original = draft
        error = nil
    }

    private func remove() {
        guard let name = current else { return }
        if isNew {
            names.removeAll { $0 == name }
            isNew = false
            reload(select: nil)
            return
        }
        if isPhotos {
            guard Alerts.confirm(title: "Delete the photo import \"\(name)\"?",
                                 text: "It is removed from the configuration. The photos and videos already in the folder are not touched.",
                                 ok: "Delete") else { return }
            var d = model.loadDocument()
            d.removeSection(.init(.photos, name))
            write(d, select: nil)
            return
        }
        guard Alerts.confirm(title: "Delete the job \"\(name)\"?",
                             text: "It is removed from the configuration. Snapshots already on the backup disk are not touched.",
                             ok: "Delete") else { return }
        var d = model.loadDocument()
        d.removeSection(.init(.job, name))
        write(d, select: nil)
    }

    private func save() {
        if isPhotos { savePhotos(); return }
        let problems = draft.problems()
        if let p = problems.first { error = p; return }
        var d = model.loadDocument()
        if isNew && d.hasJobNamed(draft.name) {
            error = "A job called \"\(draft.name)\" already exists."
            return
        }
        var toWrite = draft
        if !isNew, draft.name == original.name, d.hasSection(.init(.job, draft.name)) {
            toWrite = draft.changes(since: original, appliedTo: JobConfig(from: d, name: draft.name))
        }
        toWrite.write(to: &d)
        write(d, select: draft.name)
    }

    private func savePhotos() {
        if let p = pdraft.problems().first { error = p; return }
        var d = model.loadDocument()
        var toWrite = pdraft
        if d.hasSection(.init(.photos, pdraft.name)) {
            toWrite = pdraft.changes(since: poriginal, appliedTo: PhotosConfig(from: d, name: pdraft.name))
        }
        toWrite.write(to: &d)
        write(d, select: pdraft.name)
    }

    private func write(_ d: IniDocument, select: String?) {
        saving = true
        error = nil
        Task {
            do {
                try await model.save(d)
                saving = false
                reload(select: select)
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }
}

struct JobEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var job: JobConfig
    let isNew: Bool
    /// The volume picked as destination, while the path is still the one
    /// derived from it (so renaming a new job can update it).
    @State private var pickedVolume: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    TextField("Name", text: $job.name, prompt: Text("photos"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .disabled(!isNew)
                        .frame(maxWidth: 220)
                }
                if job.isIPhone {
                    LabeledContent("Back up") {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(iphoneName)
                            Text(job.device).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Picker("How", selection: $job.iphoneMode) {
                        Text("Snapshots of Finder's backups").tag("finder")
                        Text("Directly, with libimobiledevice").tag("direct")
                    }
                } else {
                    PathField(title: "Back up", path: $job.source, message: "Choose the disk or folder to back up")
                    if let why = FullDiskAccess.reason(source: job.source) { FullDiskAccessNote(reason: why) }
                }
                PathField(title: "To", path: $job.dest,
                          message: "Choose an empty folder on the backup disk, or the disk itself",
                          canCreate: true, transform: destination)
                if !isNew, let st = model.status?.jobs.first(where: { $0.name == job.name }),
                   let sp = st.destSpotlight, sp != "unknown" {
                    LabeledContent("Spotlight on the backup disk") {
                        HStack(spacing: 8) {
                            Text(sp == "on" ? "Indexing" : "Off").foregroundStyle(.secondary)
                            Button(sp == "on" ? "Turn Off…" : "Turn On…") { model.setSpotlight(st, on: sp != "on") }
                                .controlSize(.small)
                        }
                    }
                    .help("Spotlight indexing every snapshot slows backups down and fills search results with old copies. Changing it asks for an administrator password.")
                }
            } header: {
                Text("What and where")
            } footer: {
                Text(isNew
                     ? "Choosing a whole disk as the destination uses the folder diskdiary/\(job.name) on it. The name can't be changed later."
                     : "The name is stored on the backup disk, so it can't be changed.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if job.isIPhone {
                Section("iPhone") {
                    if job.iphoneMode == "finder" {
                        DeleteSourceToggle(on: $job.deleteSource)
                        Text("A snapshot is taken after Finder has finished a backup and nothing changed for a few minutes. DiskDiary needs Full Disk Access to read Finder's backups.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("The iPhone is backed up when it is connected (with a cable, or on the same Wi-Fi once it was set up for it) and unlocked. The first time, tap Trust on the iPhone.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
            Section("Exclude") {
                TextEditor(text: Binding(
                    get: { job.excludes.joined(separator: "\n") },
                    set: { job.excludes = $0.components(separatedBy: "\n") }))
                    .font(.body.monospaced())
                    .frame(height: 60)
                Text("One rsync pattern per line, e.g. /Caches/ or *.tmp. A leading / means the top of the source.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Also skip macOS housekeeping folders (.Spotlight-V100, .fseventsd, .Trashes, …)",
                       isOn: $job.defaultExcludes)
                Toggle("Skip caches (Library/Caches, .Trash, .cache, Xcode DerivedData, *.tmp, …)",
                       isOn: $job.skipCaches)
                Toggle("Skip items that apps mark as not to be backed up, like Time Machine does",
                       isOn: $job.skipBackupExcluded)
                Text("Apps set this mark on files they can download or rebuild. DiskDiary finds them with Spotlight, so it only works on a source disk that Spotlight indexes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            }

            Section {
                NumberField(title: "Last", value: $job.keepLast, placeholder: d("keep_last"), suffix: "snapshots")
                NumberField(title: "Hourly", value: $job.keepHourly, placeholder: d("keep_hourly"), suffix: "hours")
                NumberField(title: "Daily", value: $job.keepDaily, placeholder: d("keep_daily"), suffix: "days")
                NumberField(title: "Weekly", value: $job.keepWeekly, placeholder: d("keep_weekly"), suffix: "weeks")
                NumberField(title: "Monthly", value: $job.keepMonthly, placeholder: d("keep_monthly"), suffix: "months")
                NumberField(title: "Yearly", value: $job.keepYearly, placeholder: d("keep_yearly"), suffix: "years")
            } header: {
                Text("Keep")
            } footer: {
                Text("The newest snapshots are always kept, plus the newest one of each recent hour, day, week, month and year. Older ones are deleted. Empty fields use the default shown; 0 turns a rule off.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Automatic backups") {
                Toggle("Back up automatically when the disks are connected", isOn: $job.auto)
                NumberField(title: "At most every", value: $job.minInterval, placeholder: job.defaultValue("min_interval"), suffix: "minutes")
                    .disabled(!job.auto)
                NumberField(title: "Check a 5% sample every", value: $job.verifyEvery, placeholder: d("verify_every"), suffix: "days")
                    .disabled(!job.auto)
                    .help("After an automatic backup, read back a random 5% of the files and compare them with the source. 0 turns it off.")
            }

            Section {
                DisclosureGroup("Advanced") {
                    if !job.isIPhone { uuidField("Source volume UUID", $job.sourceUUID, path: job.source) }
                    uuidField("Destination volume UUID", $job.destUUID, path: job.dest)
                    NumberField(title: "Keep free on destination", value: $job.minFreeGB, placeholder: "off", suffix: "GB")
                    NumberField(title: "Refuse a backup that lost more than", value: $job.maxShrink, placeholder: d("max_shrink"), suffix: "% of the files")
                        .help("A source that is mounted but nearly empty (a failing disk, another disk with the same name) is not saved as a snapshot. 0 turns this off.")
                    Toggle("Allow a destination on an internal disk", isOn: $job.allowInternal)
                    if !job.isIPhone {
                        Toggle("Also copy disks mounted inside the source", isOn: $job.crossMounts)
                            .help("Only matters when the source is a whole disk: other disks mounted inside it are left out unless this is on.")
                    }
                    LabeledContent("Extra rsync options") {
                        TextField("rsync options", text: $job.rsyncOptions, prompt: Text("--perms --hard-links"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                }
                // Shown also with Advanced closed: these can damage the backups.
                ForEach(model.status?.jobs.first { $0.name == job.name }?.optionWarnings ?? [], id: \.self) { w in
                    Label("rsync option \(w)", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: job.name) { old, new in
            guard isNew, let v = pickedVolume, job.dest == volumeDest(v, old) else { return }
            job.dest = volumeDest(v, new)
        }
    }

    private func d(_ key: String) -> String { job.defaultValue(key) }

    private var iphoneName: String {
        let n = model.status?.jobs.first { $0.name == job.name }?.iphone?.deviceName ?? ""
        return n.isEmpty ? "iPhone" : n
    }

    /// A whole volume (/Volumes/NAME) becomes /Volumes/NAME/diskdiary/JOB.
    /// If the name changes afterwards, the path follows it (new jobs only).
    private func destination(_ picked: String) -> String {
        if URL(fileURLWithPath: picked).deletingLastPathComponent().path == "/Volumes" {
            pickedVolume = picked
            return volumeDest(picked, job.name)
        }
        pickedVolume = nil
        return picked
    }

    private func volumeDest(_ volume: String, _ name: String) -> String {
        URL(fileURLWithPath: volume).appendingPathComponent("diskdiary").appendingPathComponent(name).path
    }

    private func uuidField(_ title: String, _ value: Binding<String>, path: String) -> some View {
        LabeledContent(title) {
            HStack {
                TextField(title, text: value, prompt: Text("any volume"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                Button("Use current") {
                    if let u = Volume.uuid(for: Paths.existingAncestor(path)) { value.wrappedValue = u }
                    else { Alerts.show(title: "Volume not available", text: "Connect the disk for \(path) first.") }
                }
                .disabled(path.isEmpty)
            }
        }
        .help("Only back up when the volume has this UUID. Protects against a different disk mounted under the same name.")
    }
}

// MARK: - keepalives

struct KeepalivesTab: View {
    @Environment(AppModel.self) private var model
    @State private var names: [String] = []
    @State private var selection: String?
    @State private var current: String?
    @State private var draft = KeepaliveConfig(name: "")
    @State private var original = KeepaliveConfig(name: "")
    @State private var isNew = false
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Some USB enclosures spin their disks down after a few idle minutes, whatever macOS says. A keepalive writes a tiny hidden file to the volume regularly so that doesn't happen. It works on its own: automatic backups can be on or off.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                AgentSwitch(agent: .keepalive)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            SectionEditorShell(
                names: names, selection: $selection, dirty: isNew || draft != original,
                error: error, saving: saving,
                add: add, remove: remove, save: save, revert: { load(current) },
                emptyTitle: "No keepalive selected"
            ) {
                Form {
                    LabeledContent("Name") {
                        TextField("Name", text: $draft.name).labelsHidden().textFieldStyle(.roundedBorder)
                            .disabled(!isNew).frame(maxWidth: 220)
                    }
                    PathField(title: "Volume", path: $draft.volume, message: "Choose the disk to keep awake")
                    NumberField(title: "Every", value: $draft.interval, placeholder: "60", suffix: "seconds")
                    LabeledContent("Volume UUID") {
                        HStack {
                            TextField("UUID", text: $draft.volumeUUID, prompt: Text("any volume"))
                                .labelsHidden().textFieldStyle(.roundedBorder).font(.body.monospaced())
                            Button("Use current") {
                                if let u = Volume.uuid(for: draft.volume) { draft.volumeUUID = u }
                                else { Alerts.show(title: "Volume not available", text: "Connect \(draft.volume) first.") }
                            }
                            .disabled(draft.volume.isEmpty)
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .onAppear { reload(select: selection) }
        .onChange(of: selection) { _, new in
            guard new != current else { return }
            if (isNew || draft != original) && !Alerts.confirm(title: "Discard your changes?", text: "They haven't been saved.", ok: "Discard") {
                selection = current
                return
            }
            if isNew, let c = current { names.removeAll { $0 == c }; isNew = false }
            load(new)
        }
    }

    private func reload(select: String?) {
        let doc = model.loadDocument()
        names = doc.sections(.keepalive)
        let s = select.flatMap { names.contains($0) ? $0 : nil } ?? names.first
        isNew = false
        current = s
        selection = s
        load(s)
    }

    private func load(_ name: String?) {
        current = name
        error = nil
        guard let name else { return }
        draft = isNew ? KeepaliveConfig(name: name) : KeepaliveConfig(from: model.loadDocument(), name: name)
        original = draft
    }

    private func add() {
        if isNew { return }
        let n = uniqueName("disk", existing: names)
        names.append(n)
        isNew = true
        current = n
        selection = n
        draft = KeepaliveConfig(name: n)
        original = draft
    }

    private func remove() {
        guard let name = current else { return }
        if isNew { names.removeAll { $0 == name }; isNew = false; reload(select: nil); return }
        guard Alerts.confirm(title: "Delete the keepalive \"\(name)\"?", text: "The disk will be allowed to spin down again after you turn automatic backups off and on.", ok: "Delete") else { return }
        var d = model.loadDocument()
        d.removeSection(.init(.keepalive, name))
        write(d, select: nil)
    }

    private func save() {
        if let p = draft.problems().first { error = p; return }
        var d = model.loadDocument()
        if isNew && d.hasSection(.init(.keepalive, draft.name)) { error = "\"\(draft.name)\" already exists."; return }
        draft.write(to: &d)
        write(d, select: draft.name)
    }

    private func write(_ d: IniDocument, select: String?) {
        saving = true
        error = nil
        Task {
            do {
                try await model.save(d)
                saving = false
                reload(select: select)
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - agents

/// On/off state of one launchd agent, with the button that changes it.
struct AgentSwitch: View {
    @Environment(AppModel.self) private var model
    let agent: AppModel.Agent
    @State private var working = false

    private var isOn: Bool? {
        guard let a = model.status?.agents else { return nil }
        return agent == .auto ? a.auto : a.keepalive
    }

    var body: some View {
        HStack {
            Text(agent == .auto ? "Status" : "Keepalive")
            Spacer()
            switch isOn {
            case true?:
                Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case false?:
                Text("Off").foregroundStyle(.secondary)
            case nil:
                Text("Unknown").foregroundStyle(.secondary)
            }
            if working { ProgressView().controlSize(.small) }
            Button(isOn == true ? "Turn Off" : "Turn On") {
                working = true
                Task {
                    if isOn == true { await model.uninstall(agent) } else { await model.install(agent) }
                    working = false
                }
            }
            .disabled(working || isOn == nil)
        }
    }
}

// MARK: - general

struct GeneralTab: View {
    @Environment(AppModel.self) private var model
    @State private var global = GlobalConfig()
    @State private var original = GlobalConfig()
    @State private var error: String?
    @State private var working = false
    @State private var loginItem = false
    @State private var showDoctor = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                HStack {
                    Text("Look for problems: permissions, agents, leftovers on the backup disks, risky options, a disk filling up.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Check Setup…") { showDoctor = true }
                }
            } header: {
                Text("Setup")
            }

            Section("Backups") {
                Toggle("Show notifications when a backup finishes or fails", isOn: $global.notify)
                LabeledContent("rsync") {
                    TextField("rsync", text: $global.rsync, prompt: Text("Homebrew's rsync"))
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
                LabeledContent("Log folder") {
                    TextField("Log folder", text: $global.logDir, prompt: Text("~/Library/Logs/diskdiary"))
                        .labelsHidden().textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Keep rsync's output of each backup (advanced)", isOn: $global.rsyncLog)
                    Text("Lists every file rsync copies, live in each job's rsync Output window and in rsync/JOB.log in the log folder (the last 20 MB of each backup). Costs little: rsync writes it itself.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if let error { Text(error).foregroundStyle(.orange).font(.callout) }
                    Spacer()
                    Button("Revert") { global = original; error = nil }.disabled(global == original)
                    Button("Save") { save() }.buttonStyle(.borderedProminent).disabled(global == original || working)
                }
            }

            Section {
                AgentSwitch(agent: .auto)
            } header: {
                Text("Automatic backups")
            } footer: {
                Text("Backs up when a disk is connected, at most once per job's interval, for jobs set to back up automatically. Runs through DiskDiary and follows the app when you move or update it (open it once). Keepalives are turned on separately, in the Keepalives tab.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                let needing = (model.status?.jobs ?? []).filter { j in
                    j.kind == "iphone" ? j.iphone?.mode != "direct"
                                       : FullDiskAccess.reason(source: j.source) != nil
                }.map(\.name)
                if needing.isEmpty {
                    Text("No job needs Full Disk Access. DiskDiary asks for it only for a job that backs up the whole disk, your home folder, or another folder macOS protects (Mail, Messages, the Photos library), and for snapshots of Finder's iPhone backups.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text((needing.count == 1 ? "The job \(needing[0]) backs up" : "The jobs \(needing.joined(separator: ", ")) back up")
                         + " folders macOS protects, so DiskDiary needs Full Disk Access for them. Automatic backups run through the app, so the permission is DiskDiary's.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    FullDiskAccessNote(reason: nil)
                }
            } header: {
                Text("Permissions")
            }

            Section("App") {
                Toggle("Open DiskDiary at login", isOn: $loginItem)
                    .onChange(of: loginItem) { _, v in
                        if v != model.launchAtLogin { model.launchAtLogin = v }
                        loginItem = model.launchAtLogin
                    }
                @Bindable var m = model
                Toggle("Show in the Dock", isOn: $m.showInDock)
                Text("Otherwise DiskDiary only appears in the Dock while one of its windows is open.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Configuration") {
                    HStack {
                        Text(model.configPath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Show") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.configPath)])
                        }
                        .disabled(!FileManager.default.fileExists(atPath: model.configPath))
                    }
                }
                LabeledContent("diskdiary command") {
                    HStack {
                        Text(model.customCLIPath.isEmpty ? "Built in" : model.customCLIPath)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") {
                            if let p = Alerts.chooseFile(message: "Choose the diskdiary program") { model.customCLIPath = p }
                        }
                        if !model.customCLIPath.isEmpty { Button("Use built-in") { model.customCLIPath = "" } }
                    }
                }
                LabeledContent("Backups from another Mac") {
                    Button("Find on Connected Disks…") {
                        Task { await model.offerFoundBackups(explicit: true) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showDoctor) { DoctorView().environment(model) }
        .onAppear {
            global = GlobalConfig(from: model.loadDocument())
            original = global
            loginItem = model.launchAtLogin
        }
    }

    private func act(_ f: @escaping () async -> Void) {
        working = true
        Task { await f(); working = false }
    }

    private func save() {
        var d = model.loadDocument()
        global.write(to: &d)
        working = true
        error = nil
        Task {
            do {
                try await model.save(d)
                original = global
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

/// A short note on why a job needs Full Disk Access, with the way to give
/// it when DiskDiary doesn't have it yet. REASON nil: only the state.
struct FullDiskAccessNote: View {
    let reason: String?
    @State private var granted = FullDiskAccess.granted

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if granted {
                Label(reason.map { "Uses Full Disk Access: \($0)" } ?? "DiskDiary has Full Disk Access.", systemImage: "checkmark.shield")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label(reason.map { "Needs Full Disk Access: \($0) Without it, those folders are left out." }
                      ?? "DiskDiary doesn't have Full Disk Access yet.", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.orange)
                HStack {
                    Button("Open Full Disk Access Settings") { Self.openSettings() }.controlSize(.small)
                    Button("Check Again") { granted = FullDiskAccess.granted }.controlSize(.small)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            granted = FullDiskAccess.granted
        }
    }

    static func openSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") {
            NSWorkspace.shared.open(u)
        }
    }
}
