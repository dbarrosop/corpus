import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || ["help", "-h", "--help"].contains(arguments[0]) {
    print("""
    Usage: corpus list
           corpus workspace NAME
           corpus project [FOLDER]
           corpus open URL [--right | --below]
           corpus terminal [FOLDER] [--right | --below]

    Opens a workspace by name (creating it if needed), or a tab or split in
    the current workspace. Without a split option, open reuses a matching URL
    in the current profile. Project and terminal paths default to the caller's
    directory. No shell command arguments are accepted.
    """)
    exit(0)
}

func connection() throws -> FileHandle {
    let control = LocalControl()
    do { return try control.connect() }
    catch let error as POSIXError where error.code == .ECONNREFUSED || error.code == .ENOENT {
        let app = Bundle.main.executableURL!.resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("CorpusLab.app")
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        launch.arguments = FileManager.default.fileExists(atPath: app.path) ? [app.path] : ["-b", "dev.corpus.chromium"]
        try launch.run()
        launch.waitUntilExit()
        guard launch.terminationStatus == 0 else { throw POSIXError(.ENOENT) }
        for _ in 0..<150 {
            if let handle = try? control.connect() { return handle }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw POSIXError(.ETIMEDOUT)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("corpus: \(message)\n".utf8))
    exit(1)
}

do {
    let handle = try connection()
    let request = CLIRequest(arguments: arguments, directory: FileManager.default.currentDirectoryPath)
    try LocalControl.send(request, to: handle)
    let reply = try LocalControl.receive(CLIReply.self, from: handle)
    if !reply.success { fail(reply.message) }
    if !reply.message.isEmpty { print(reply.message) }
} catch {
    fail(error.localizedDescription)
}
