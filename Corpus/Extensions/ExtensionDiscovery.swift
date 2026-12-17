import Foundation
import Security

struct ExtensionInstallation: Equatable, Sendable {
    let url: URL
    let identifier: String
    let team: String
    let codeHash: Data
    let build: String

    // Safari websites address extensions by their signed bundle and team IDs.
    // WebKit also uses this string as a storage directory component.
    var safariIdentifier: String? {
        let bundleCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        let teamCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        guard !identifier.isEmpty, !team.isEmpty,
              identifier.unicodeScalars.allSatisfy(bundleCharacters.contains),
              team.unicodeScalars.allSatisfy(teamCharacters.contains) else { return nil }
        let value = "\(identifier) (\(team))"
        return value.utf8.count <= 255 ? value : nil
    }
}

enum ExtensionDiscovery {
    struct Result: Sendable {
        var installations: [ExtensionInstallation] = []
        var issues: [String] = []
    }

    static func scan() async -> Result {
        await Task.detached(priority: .utility) {
            let folders = FileManager.default.urls(for: .applicationDirectory,
                                                    in: [.userDomainMask, .localDomainMask, .systemDomainMask])
            var result = Result()
            for url in candidates(in: folders) {
                if let installation = verify(url) { result.installations.append(installation) }
                else { result.issues.append("\(url.lastPathComponent): could not verify the extension’s signature.") }
            }
            return result
        }.value
    }

    /// Look inside installed application packages only. Never enumerate
    /// Safari's containers or load the executable code of an app or plug-in.
    static func candidates(in folders: [URL]) -> [URL] {
        let files = FileManager.default
        var found = Set<URL>()
        for folder in folders {
            let root = folder.resolvingSymlinksInPath()
            guard let apps = files.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let app as URL in apps {
                if apps.level > 4 { apps.skipDescendants(); continue }
                guard app.pathExtension.lowercased() == "app" else { continue }
                apps.skipDescendants()
                let contents = app.appendingPathComponent("Contents", isDirectory: true)
                let plugins = contents.appendingPathComponent("PlugIns", isDirectory: true)
                guard directory(app), directory(contents), directory(plugins),
                      let items = try? files.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles) else { continue }
                for url in items where url.pathExtension.lowercased() == "appex" {
                    guard info(url) != nil else { continue }
                    found.insert(url.resolvingSymlinksInPath())
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func directory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func info(_ url: URL) -> [String: Any]? {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let file = contents.appendingPathComponent("Info.plist")
        guard directory(url), directory(contents),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isSymbolicLink != true, values.isRegularFile == true, (values.fileSize ?? 0) <= 1_048_576,
              let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let point = plist["NSExtension"] as? [String: Any],
              point["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension" else { return nil }
        return plist
    }

    /// Validate the actual .appex and its sealed resources, not just a
    /// self-reported team ID from Info.plist or an enclosing app's signature.
    static func verify(_ url: URL) -> ExtensionInstallation? {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSRestrictSymlinks)
        guard let plist = info(url),
              let id = plist["CFBundleIdentifier"] as? String, !id.isEmpty,
              let version = plist["CFBundleVersion"] as? String, !version.isEmpty,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let signature = information as? [String: Any],
              signature[kSecCodeInfoIdentifier as String] as? String == id,
              let team = signature[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let codeHash = signature[kSecCodeInfoUnique as String] as? Data, !codeHash.isEmpty else { return nil }
        return ExtensionInstallation(url: url, identifier: id, team: team, codeHash: codeHash, build: version)
    }
}
