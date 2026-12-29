import Foundation

/// A pending review owns a temporary copy. Canceling the sheet or failing
/// validation must never replace a previously approved package.
final class ExtensionDraft: Sendable {
    let id = UUID()
    let directory: URL

    init(in library: URL) throws {
        directory = library.appendingPathComponent("Review-\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct ExtensionCandidate: Identifiable, Sendable {
    let package: ExtensionPackage
    let draft: ExtensionDraft
    var id: ExtensionSource { package.approval.id }

    func isUpdate(to current: ExtensionApproval) throws -> Bool {
        guard id == current.id else { throw WorkspaceError("This update belongs to a different extension.") }
        if package.approval.digest == current.digest {
            // Let a legacy folder adopt a managed copy on explicit review.
            if case .folder = current.source { return current.snapshot == nil }
            return false
        }
        if current.source.storeID != nil, let installed = current.version.flatMap(ExtensionDiscovery.version),
           let offered = ExtensionDiscovery.version(package.manifest.version) {
            guard !offered.lexicographicallyPrecedes(installed) else {
                throw WorkspaceError("The Web Store returned an older version. The installed version was kept.")
            }
            return installed != offered
        }
        // Unpacked development folders can change without a version bump.
        return true
    }
}

/// Installed files never double as Chromium's writable runtime copies.
struct ExtensionLibrary: Sendable {
    let directory: URL

    init(root: URL) { directory = root.appendingPathComponent("InstalledExtensions", isDirectory: true) }

    func location(_ snapshot: UUID) -> URL {
        directory.appendingPathComponent(snapshot.uuidString, isDirectory: true)
    }

    func review(_ source: ExtensionSource,
                download: @Sendable (String) async throws -> Data = ChromeWebStore.download) async throws -> ExtensionCandidate {
        let draft = try ExtensionDraft(in: directory)
        let package: ExtensionPackage
        if case .webStore(let id) = source {
            let data = try await download(id)
            try ChromeWebStore.unpack(data, id: id, to: draft.directory)
            package = try ExtensionDiscovery.read(source, from: draft.directory)
        } else {
            package = try ExtensionDiscovery.read(source, copyingTo: draft.directory)
        }
        return ExtensionCandidate(package: package, draft: draft)
    }

    func install(_ candidate: ExtensionCandidate, replacing previous: ExtensionApproval?) throws -> ExtensionApproval {
        var record = candidate.package.approval
        record.disabled = previous?.disabled
        let draft = candidate.draft
        if case .folder = record.source {
            // Chromium uses the runtime directory to derive a keyless ID.
            // Keep the first installation's path, including pre-manager IDs.
            record.folderOrigin = previous?.folderOrigin ?? previous?.digest ?? draft.id.uuidString
        }
        try FileManager.default.moveItem(at: draft.directory, to: location(draft.id))
        record.snapshot = draft.id
        return record
    }

    // The app may have quit while a package was awaiting review.
    func clearAbandonedReviews() {
        let files = FileManager.default
        guard let contents = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for item in contents where item.lastPathComponent.hasPrefix("Review-") {
            if UUID(uuidString: String(item.lastPathComponent.dropFirst(7))) != nil { try? files.removeItem(at: item) }
        }
    }

    func discard(_ snapshot: UUID?) {
        if let snapshot { try? FileManager.default.removeItem(at: location(snapshot)) }
    }
}
