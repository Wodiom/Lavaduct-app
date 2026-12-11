import AppKit

/// Host mode, for the Add to Firefox button. Firefox starts the helper as
/// `LavaductHelper <host manifest> <add-on id>` for each message the button
/// sends, writes the message to stdin and reads one framed reply from stdout.
/// stdout carries that reply and nothing else; diagnostics belong on stderr,
/// which Firefox shows in its browser console.
///
/// Installs and removals hand the app a `lavaduct://store/…` link, and the
/// page follows them by polling progress, which comes from the status file the
/// app writes. Nothing in this mode opens a window.
enum NativeHost {
    /// Answers the one message on stdin and returns the exit code.
    /// `arguments` may or may not start with the program's own path.
    static func run(arguments: [String]) -> Int32 {
        guard NativeMessaging.launchedByFirefox(arguments)
                || NativeMessaging.launchedByFirefox(["LavaductHelper"] + arguments) else {
            FileHandle.standardError.write(Data("usage: LavaductHelper agent\n".utf8))
            return 64
        }
        let message = NativeMessaging.readMessage(readExactly: readStdin)
        let reply = message.map { NativeMessaging.handle($0, config: Paths.platform().config, launch: launch) }
            ?? NativeMessaging.rejection("Malformed request")
        try? FileHandle.standardOutput.write(contentsOf: NativeMessaging.frame(reply))
        return message == nil ? 1 : 0
    }

    /// `count` bytes from stdin, which a pipe can hand over in pieces. Nil if
    /// stdin ends first.
    private static func readStdin(_ count: Int) -> Data? {
        var data = Data()
        while data.count < count {
            guard let chunk = try? FileHandle.standardInput.read(upToCount: count - data.count),
                  !chunk.isEmpty else { return nil }
            data.append(chunk)
        }
        return data
    }

    /// Hands the link to the app in the background, leaving Firefox in front,
    /// then waits until the app has it. The app only runs links this helper
    /// sent without asking, and it checks this process's signature, which it
    /// can't once the helper has exited. When the helper sits in an app bundle
    /// the link goes to that app, never another copy LaunchServices might pick.
    private static func launch(_ url: URL) throws {
        let wait = LinkWait()
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: NativeMessaging.linkReceived, object: nil, queue: .main) { note in
            if note.object as? String == url.absoluteString { wait.received = true }
        }
        defer { center.removeObserver(observer) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let opened: @Sendable (NSRunningApplication?, Error?) -> Void = { _, error in
            guard let error else { return }
            DispatchQueue.main.async { wait.failure = error }
        }
        if let app = appBundle() {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration, completionHandler: opened)
        } else {
            NSWorkspace.shared.open(url, configuration: configuration, completionHandler: opened)
        }
        // A link the app gets after this still arrives; it just asks first.
        let deadline = Date(timeIntervalSinceNow: 10)
        while !wait.received, wait.failure == nil, Date() < deadline {
            RunLoop.main.run(mode: .default, before: deadline)
        }
        if let failure = wait.failure {
            throw UserError("Couldn't open Lavaduct: \(failure.localizedDescription)")
        }
    }

    /// …/Lavaduct.app/Contents/Helpers/LavaductHelper → …/Lavaduct.app
    private static func appBundle() -> URL? {
        guard let helper = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : nil
    }
}

/// Filled on the main thread while `launch` runs the main run loop.
private final class LinkWait: @unchecked Sendable {
    var received = false
    var failure: Error?
}
