import AppKit
import DiskdiaryCore
import SwiftUI

/// Settings → About: what DiskDiary is, its version, author, licence and links.
struct AboutTab: View {
    @Environment(AppModel.self) private var model

    static let homepage = "https://github.com/InfinityFactory/diskdiary"

    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    private var appVersion: String { info["CFBundleShortVersionString"] as? String ?? "?" }
    private var build: String { info["CFBundleVersion"] as? String ?? "?" }
    private var copyright: String { info["NSHumanReadableCopyright"] as? String ?? "" }
    /// The engine's version; shown when it differs from the app's (a damaged install).
    private var cliVersion: String? { model.status?.version }

    /// One line to paste into a bug report.
    private var versionLine: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let cli = cliVersion.map { $0 == appVersion ? "" : ", diskdiary \($0)" } ?? ""
        return "DiskDiary \(appVersion) (build \(build))\(cli), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .center, spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("DiskDiary").font(.title.weight(.semibold))
                        Text("Versioned backups of your folders, disks and iPhone, as dated folders you can open in Finder.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                LabeledContent("Version") {
                    HStack(spacing: 8) {
                        Text("\(appVersion) (build \(build))").textSelection(.enabled)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(versionLine, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy the version of DiskDiary and macOS, for a bug report")
                        .accessibilityLabel("Copy version info")
                    }
                }
                if let cli = cliVersion, cli != appVersion {
                    LabeledContent("diskdiary command") { Text(cli).textSelection(.enabled) }
                }
                LabeledContent("Author") { Text("Infinity Factory") }
                if !copyright.isEmpty {
                    LabeledContent("Copyright") { Text(copyright).multilineTextAlignment(.trailing) }
                }
            }
            if Updater.shared.enabled { updates }
            Section("Licence") {
                Text("DiskDiary is free software: you can use, study, share and change it under the GNU General Public License, version 3 only. It comes with no warranty.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("The name DiskDiary and its logo are not covered by the GPL.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Backups are made by rsync (GPL v3); iPhone backups use libimobiledevice (LGPL v2.1).")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Links") {
                link("Website", Self.homepage)
                link("What's new", Self.homepage + "/blob/main/CHANGELOG.md")
                link("Report a problem", Self.homepage + "/issues")
                link("Licence", Self.homepage + "/blob/main/LICENSE")
                link("Name and logo", Self.homepage + "/blob/main/TRADEMARKS.md")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var updates: some View {
        @Bindable var u = Updater.shared
        Section("Updates") {
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Check for updates automatically", isOn: $u.automatic)
                Text("About once a day DiskDiary asks GitHub which version is the latest. Nothing about you or your backups is sent.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Group {
                    if u.checking {
                        Text("Checking…")
                    } else if let e = u.checkError {
                        Text(e).foregroundStyle(.orange)
                    } else if let v = u.available {
                        Text("DiskDiary \(v) is available.")
                    } else if let t = u.lastChecked {
                        Text("DiskDiary is up to date (checked \(t.formatted(.relative(presentation: .named)))).")
                    } else {
                        Text("Not checked yet.")
                    }
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if u.available != nil {
                    Button("Update…") { u.update(backupRunning: model.anyRunning) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Check Now") { Task { await u.check(explicit: true) } }
                        .disabled(u.checking)
                }
            }
            Text(u.homebrewPrefix != nil
                 ? "Installed with Homebrew: the update runs brew upgrade diskdiary and builds the new app, in Terminal."
                 : "The update runs DiskDiary's installer in Terminal, which builds the new version on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func link(_ title: String, _ url: String) -> some View {
        LabeledContent(title) {
            if let u = URL(string: url) { Link("Open", destination: u).help(url) }
        }
    }
}
