import Foundation

/// Host mode, for the Add to Firefox button. Firefox starts the helper as
/// `LavaductHelper <host manifest> <add-on id>` for each message the button
/// sends, writes the message to stdin and reads one framed reply from stdout.
/// stdout carries that reply and nothing else; diagnostics belong on stderr,
/// which Firefox shows in its browser console.
///
/// Installs and removals don't wait here: they hand the app a
/// `lavaduct://store/…` link, and the page follows them by polling progress,
/// which comes from the status file the app writes. Nothing in this mode
/// opens a window.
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

    /// Hands the link to the app in the background, leaving Firefox in front.
    /// When the helper sits in an app bundle the link goes to that app, never
    /// another copy LaunchServices might pick.
    private static func launch(_ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var arguments = ["-g"]
        if let app = appBundle() { arguments += ["-a", app.path] }
        process.arguments = arguments + [url.absoluteString]
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw UserError("Couldn't open Lavaduct: \(error.localizedDescription)")
        }
        let output = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let reason = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw UserError("Couldn't open Lavaduct: \(reason.isEmpty ? "open exited with \(process.terminationStatus)" : reason)")
        }
    }

    /// …/Lavaduct.app/Contents/Helpers/LavaductHelper → …/Lavaduct.app
    private static func appBundle() -> URL? {
        guard let helper = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : nil
    }
}
