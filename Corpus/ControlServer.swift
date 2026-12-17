import Foundation

final class ControlServer {
    private let source: DispatchSourceRead

    init(control: LocalControl = LocalControl(), handler: @escaping @MainActor @Sendable (CLIRequest) throws -> String) throws {
        let listener = try control.listen()
        let fd = listener.fileDescriptor
        let queue = DispatchQueue(label: "dev.corpus.control", qos: .userInitiated)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            let handle = FileHandle(fileDescriptor: client, closeOnDealloc: true)
            do {
                try LocalControl.configure(handle, timeout: 2)
                let request = try LocalControl.receive(CLIRequest.self, from: handle)
                DispatchQueue.main.async {
                    let reply: CLIReply
                    do { reply = CLIReply(message: try handler(request)) }
                    catch { reply = CLIReply(success: false, message: error.localizedDescription) }
                    queue.async { try? LocalControl.send(reply, to: handle) }
                }
            } catch { try? handle.close() }
        }
        source.setCancelHandler {
            unlink(control.path)
            try? listener.close()
        }
        source.resume()
    }

    deinit { source.cancel() }
}
