import AVFoundation
import AppKit
import CoreLocation
import ExecutionPolicy
import SwiftUI

enum PermissionStatus: String {
    case allowed = "Allowed"
    case notRequested = "Not requested"
    case inactive = "Not active"
    case denied = "Denied"
    case restricted = "Restricted"
    case unknown = "Unknown"

    init(developerTools status: EPDeveloperToolStatus) {
        self = switch status {
        case .authorized: .allowed
        case .notDetermined: .notRequested
        // macOS also returns denied for missing entries and old signing identities.
        case .denied: .inactive
        case .restricted: .restricted
        @unknown default: .unknown
        }
    }

    init(media status: AVAuthorizationStatus) {
        self = switch status {
        case .authorized: .allowed
        case .notDetermined: .notRequested
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .unknown
        }
    }

    init(location status: CLAuthorizationStatus) {
        self = switch status {
        case .authorizedAlways: .allowed
        case .notDetermined: .notRequested
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .unknown
        }
    }
}

enum SystemPermission: String, CaseIterable {
    case developerTools = "Developer Tools"
    case localNetwork = "Local Network"
    case appManagement = "App Management"
    case folders = "Files and Folders"
    case fullDisk = "Full Disk Access"
    case camera = "Camera"
    case microphone = "Microphone"
    case location = "Location Services"

    var settingsURL: URL? {
        let pane = switch self {
        case .developerTools: "DevTools"
        case .localNetwork: "LocalNetwork"
        case .appManagement: "AppBundles"
        case .folders: "FilesAndFolders"
        case .fullDisk: "AllFiles"
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .location: "LocationServices"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")
    }

    @MainActor func openSettings() -> Bool {
        guard let settingsURL else { return false }
        return NSWorkspace.shared.open(settingsURL)
    }

    func canRegister(_ status: PermissionStatus?) -> Bool {
        self == .developerTools && status == .notRequested
    }

    @MainActor var status: PermissionStatus? {
        switch self {
        case .developerTools: .init(developerTools: EPDeveloperTool().authorizationStatus)
        case .camera: .init(media: AVCaptureDevice.authorizationStatus(for: .video))
        case .microphone: .init(media: AVCaptureDevice.authorizationStatus(for: .audio))
        case .location: .init(location: CLLocationManager().authorizationStatus)
        // No supported preflight. Don't try to access protected files as a test.
        case .localNetwork, .appManagement, .folders, .fullDisk: nil
        }
    }
}

@MainActor
struct DeveloperToolsSetup {
    var status: () -> PermissionStatus? = { SystemPermission.developerTools.status }
    var request: @MainActor () async -> Bool = { await EPDeveloperTool().requestAccess() }
    var openSettings: () -> Bool = { SystemPermission.developerTools.openSettings() }

    func needsApproval() async -> Bool {
        let current = status()
        // Re-registering a stale entry can switch off an existing approval.
        // Recheck even if the UI last saw an undetermined status.
        guard SystemPermission.developerTools.canRegister(current) else { return current == .inactive }
        return !(await request())
    }
}

struct DeveloperToolsTip: View {
    let finish: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hammer").foregroundStyle(.secondary)
            Text("Turn on CorpusLab in Developer Tools to run blocked builds.")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open Settings…") { finish(true) }
                .accessibilityLabel("Open Developer Tools in System Settings")
            Button { finish(false) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Developer Tools tip")
        }
        .padding(.horizontal, 10)
    }
}

struct PermissionSettings: View {
    @State private var statuses: [SystemPermission: PermissionStatus] = [:]
    @State private var registering = false
    @State private var failed: SystemPermission?

    var body: some View {
        Form {
            Section("Network") {
                row(.localNetwork, "Connect to local websites, development servers and SSH hosts on your network.")
            }
            Section("Terminal") {
                row(.developerTools, "Run local builds that macOS would otherwise block.")
                row(.appManagement, "Only for commands that update or remove other apps.")
                row(.folders, "Manage access to protected folders and volumes.")
                row(.fullDisk, "Only for tools that need access to all protected files.")
            }
            Section("Websites") {
                row(.camera)
                row(.microphone)
                row(.location)
                Text("Websites still need your approval. Manage site requests in Profiles.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func row(_ permission: SystemPermission, _ detail: String? = nil) -> some View {
        let status = statuses[permission]
        let setup = permission.canRegister(status)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(permission.rawValue)
                Spacer()
                if let status {
                    Text(status.rawValue)
                        .foregroundStyle(status == .allowed ? Color.green : Color.secondary)
                }
                Button(setup ? "Request Access…" : "Open…") {
                    if setup { setUpDeveloperTools() }
                    else { open(permission) }
                }
                .disabled(registering && permission == .developerTools)
                .accessibilityLabel("Open \(permission.rawValue) in System Settings")
            }
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            if permission == .developerTools, status == .inactive {
                Text("Turn on CorpusLab in System Settings. If it’s already on, remove the old entry, add this copy of CorpusLab and reopen it.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Show This Copy in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                .controlSize(.small)
            } else if setup {
                Text("In System Settings, turn on CorpusLab under Developer Tools.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if failed == permission {
                Text("Open System Settings → Privacy & Security → \(permission.rawValue).")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func refresh() {
        for permission in SystemPermission.allCases { statuses[permission] = permission.status }
    }

    private func setUpDeveloperTools() {
        registering = true
        failed = nil
        Task {
            let needsApproval = await DeveloperToolsSetup().needsApproval()
            registering = false
            refresh()
            if needsApproval { open(.developerTools) }
        }
    }

    private func open(_ permission: SystemPermission) {
        failed = permission.openSettings() ? nil : permission
    }
}
