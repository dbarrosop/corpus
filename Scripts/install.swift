import AppKit
import CoreServices
import Foundation

guard CommandLine.arguments.count == 3, !CommandLine.arguments[2].isEmpty else {
    fputs("Usage: swift Scripts/install.swift CorpusLab.app INSTALL_DIR\n", stderr)
    exit(1)
}

let files = FileManager.default
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let target = directory.appendingPathComponent("CorpusLab.app")

do {
    guard Bundle(url: source)?.bundleIdentifier == "dev.corpus.chromium" else {
        fputs("Expected a CorpusLab app at \(source.path)\n", stderr)
        exit(1)
    }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let updating = files.fileExists(atPath: target.path)
    if updating {
        // Chromium may need to launch more matching helpers while it runs.
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "dev.corpus.chromium")
        if running.contains(where: { $0.bundleURL?.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path }) {
            fputs("Quit CorpusLab before replacing \(target.path)\n", stderr)
            exit(1)
        }
        let attributes = try files.attributesOfItem(atPath: target.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              Bundle(url: target)?.bundleIdentifier == "dev.corpus.chromium" else {
            fputs("Refusing to replace an unrelated file or symlink at \(target.path)\n", stderr)
            exit(1)
        }
    }

    // Stage on the destination volume. Never merge stale files into a signed
    // bundle or remove the installed copy before the new copy is complete.
    let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                appropriateFor: directory, create: true)
    defer { try? files.removeItem(at: staging) }
    let copy = staging.appendingPathComponent("CorpusLab.app")
    try files.copyItem(at: source, to: copy)
    if updating {
        _ = try files.replaceItemAt(target, withItemAt: copy, options: .usingNewMetadataOnly)
    } else {
        try files.moveItem(at: copy, to: target)
    }
    print("Installed \(target.path)")
    // Refresh the installed copy's URL handlers without changing the user's defaults.
    let status = LSRegisterURL(target as CFURL, true)
    if status != noErr {
        fputs("Launch Services registration failed (\(status)). Open the installed app to register it.\n", stderr)
    }
} catch {
    fputs("Failed to install \(target.path): \(error.localizedDescription)\n", stderr)
    exit(1)
}
