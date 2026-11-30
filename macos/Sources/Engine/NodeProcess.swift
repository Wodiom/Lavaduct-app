import Darwin
import Foundation

// Runs the bundled Node with the lavaduct engine, persist.mjs or npm, streaming
// their output line by line, with cancel and timeout.

// MARK: - Runtime

/// Bundled runtime inside the app: Resources/node/node, Resources/node/npm/bin/npm-cli.js,
/// Resources/firefox/persist.mjs, Resources/store-button, as fetch-node.sh,
/// build-persist.sh and build-store-button.sh lay them out.
struct Runtime: Sendable {
    var node: URL?
    var npm: URL?
    var persist: URL?
    var storeButton: URL?

    static func locate(bundle: Bundle = .main) -> Runtime {
        locate(resources: bundle.resourceURL)
    }

    /// The runtime in `resources`. A dev build that skipped fetch-node falls
    /// back to a Node on PATH.
    static func locate(resources: URL?) -> Runtime {
        func file(_ rel: String) -> URL? {
            guard let url = resources?.appendingPathComponent(rel, isDirectory: false), isFile(url) else { return nil }
            return url
        }
        let node = file("node/node") ?? findOnPath("node")
        let npm = file("node/npm/bin/npm-cli.js") ?? node.flatMap { node -> URL? in
            // A system Node keeps npm beside itself, in lib/node_modules/npm.
            let bin = node.resolvingSymlinksInPath().deletingLastPathComponent()
            return [bin.appendingPathComponent("../lib/node_modules/npm/bin/npm-cli.js").standardizedFileURL,
                    bin.appendingPathComponent("node_modules/npm/bin/npm-cli.js")]
                .first(where: isFile)
        }
        let button = resources?.appendingPathComponent("store-button", isDirectory: true)
        return Runtime(node: node,
                       npm: npm,
                       persist: file("firefox/persist.mjs"),
                       storeButton: button.flatMap { isFile($0.appendingPathComponent("manifest.json")) ? $0 : nil })
    }
}

/// `name` on PATH.
func findOnPath(_ name: String) -> URL? {
    guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
    return path.split(separator: ":", omittingEmptySubsequences: true)
        .map { URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent(name) }
        .first(where: isFile)
}

private func isFile(_ url: URL) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
}

// MARK: - Running

/// Which pipe a line came from.
enum ProcessStream: Sendable {
    case stdout, stderr
}

/// A process to start.
struct ProcessSpec: Sendable {
    var executable: URL
    var args: [String]
    var cwd: URL?
    var env: [String: String] = [:]

    /// `node <script> <args…>`.
    static func node(_ node: URL, script: URL, args: [String]) -> ProcessSpec {
        ProcessSpec(executable: node, args: [script.path] + args, cwd: nil)
    }
}

/// How a run is watched.
struct Watch {
    /// Stopped and reported as `Ending.timedOut` past this.
    var timeout: TimeInterval? = nil
    /// Stopped and reported as `Ending.cancelled` once this fires.
    var cancel: CancellationToken? = nil
    /// Keep stdout as bytes instead of streaming it as lines. Persist answers
    /// with one JSON document there.
    var captureStdout = false
}

struct Finished {
    var ending: Ending
    /// stdout when `Watch.captureStdout` was set, else empty.
    var stdout: Data
}

/// A process that couldn't start, worded like the OS error it is.
struct ProcessStartError: LocalizedError {
    let code: Int32
    var errorDescription: String? { "\(String(cString: strerror(code))) (os error \(code))" }
}

/// Start `spec` and stream its lines, ANSI colour removed, to `onLine` in
/// the order they arrive, one call at a time. Returns once the process has
/// exited and both pipes are drained, or after it was stopped for a cancel or
/// the timeout. A stop takes the whole process group, so nothing the engine
/// started outlives it.
func runProcess(_ spec: ProcessSpec, watch: Watch,
                onLine: @escaping @Sendable (ProcessStream, String) -> Void) async throws -> Finished {
    let run = try SpawnedRun(spec: spec)
    return await withCheckedContinuation { (done: CheckedContinuation<Finished, Never>) in
        run.watch(watch, onLine: onLine) { done.resume(returning: $0) }
    }
}

/// One started process, its pipes and how it ends.
private final class SpawnedRun: @unchecked Sendable {
    let pid: pid_t
    private let stdoutFd: Int32
    private let stderrFd: Int32

    private let lock = NSLock()
    private var stopped: Ending?
    private var finished = false
    private let lineLock = NSLock()
    private let exited = DispatchSemaphore(value: 0)

    init(spec: ProcessSpec) throws {
        var out: [Int32] = [-1, -1]
        var err: [Int32] = [-1, -1]
        guard pipe(&out) == 0 else { throw ProcessStartError(code: errno) }
        guard pipe(&err) == 0 else {
            let code = errno
            close(out[0]); close(out[1])
            throw ProcessStartError(code: code)
        }
        // Nothing else this app starts may inherit these ends, or a pipe
        // would stay open for as long as that other process runs.
        for fd in out + err { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)
        if let cwd = spec.cwd {
            posix_spawn_file_actions_addchdir_np(&actions, cwd.path)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // A group of its own, so a stop reaches everything it started; every
        // other descriptor closed; default signal handling and an empty mask.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                     | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)

        var environment = ProcessInfo.processInfo.environment
        // Plain lines: the log is read, not shown in a terminal.
        environment["NO_COLOR"] = "1"
        environment["FORCE_COLOR"] = "0"
        for (key, value) in spec.env { environment[key] = value }

        let argv: [UnsafeMutablePointer<CChar>?] = ([spec.executable.path] + spec.args).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, spec.executable.path, &actions, &attributes, argv, envp)
        close(out[1])
        close(err[1])
        guard result == 0 else {
            close(out[0])
            close(err[0])
            throw ProcessStartError(code: result)
        }
        self.pid = pid
        stdoutFd = out[0]
        stderrFd = err[0]
    }

    func watch(_ watch: Watch, onLine: @escaping @Sendable (ProcessStream, String) -> Void,
               completion: @escaping @Sendable (Finished) -> Void) {
        let group = DispatchGroup()
        let emit: @Sendable (ProcessStream, String) -> Void = { [lineLock] stream, line in
            lineLock.withLock { onLine(stream, stripAnsi(line)) }
        }
        let captured = CapturedOutput()

        group.enter()
        Thread { [stdoutFd] in
            if watch.captureStdout {
                captured.data = readAll(stdoutFd)
            } else {
                readLines(stdoutFd) { emit(.stdout, $0) }
            }
            close(stdoutFd)
            group.leave()
        }.start()

        group.enter()
        Thread { [stderrFd] in
            readLines(stderrFd) { emit(.stderr, $0) }
            close(stderrFd)
            group.leave()
        }.start()

        let status = ExitStatus()
        group.enter()
        Thread { [pid, exited] in
            var raw: Int32 = 0
            while waitpid(pid, &raw, 0) == -1 && errno == EINTR {}
            status.code = exitCode(raw)
            exited.signal()
            group.leave()
        }.start()

        watch.cancel?.onCancel { [weak self] in self?.stop(.cancelled) }
        if let timeout = watch.timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in self?.stop(.timedOut) }
        }

        group.notify(queue: .global()) { [self] in
            let ending: Ending = lock.withLock {
                finished = true
                return stopped ?? .exited(status.code)
            }
            completion(Finished(ending: ending, stdout: captured.data))
        }
    }

    /// Ask the process group to end, then force it after a grace period, so
    /// the engine gets the chance to wind down on its own.
    private func stop(_ ending: Ending) {
        let first: Bool = lock.withLock {
            guard stopped == nil, !finished else { return false }
            stopped = ending
            return true
        }
        guard first else { return }
        let group = -pid
        DispatchQueue.global().async { [exited] in
            kill(group, SIGTERM)
            if exited.wait(timeout: .now() + 3) == .success { exited.signal() }
            // Whatever didn't end by now, the leader's children included, is forced.
            kill(group, SIGKILL)
        }
    }
}

private final class CapturedOutput: @unchecked Sendable { var data = Data() }
private final class ExitStatus: @unchecked Sendable { var code: Int32 = -1 }

/// The exit code; a process killed by a signal reads as `128 + signal`, the
/// shell's convention.
private func exitCode(_ status: Int32) -> Int32 {
    let signal = status & 0x7f
    if signal == 0 { return (status >> 8) & 0xff }
    if signal != 0x7f { return 128 + signal }
    return -1
}

private func readChunks(_ fd: Int32, _ body: (Data) -> Void) {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
            body(Data(buffer[0..<count]))
        } else if count == -1 && errno == EINTR {
            continue
        } else {
            return
        }
    }
}

private func readAll(_ fd: Int32) -> Data {
    var data = Data()
    readChunks(fd) { data.append($0) }
    return data
}

/// Each line without its line ending, the last one even when no newline ends it.
private func readLines(_ fd: Int32, _ line: (String) -> Void) {
    var pending = Data()
    func emit(_ bytes: Data) {
        var bytes = bytes[...]
        while let last = bytes.last, last == 0x0A || last == 0x0D { bytes = bytes.dropLast() }
        line(String(decoding: bytes, as: UTF8.self))
    }
    readChunks(fd) { chunk in
        pending.append(chunk)
        while let newline = pending.firstIndex(of: 0x0A) {
            emit(pending[pending.startIndex...newline])
            pending.removeSubrange(pending.startIndex...newline)
        }
    }
    if !pending.isEmpty { emit(pending) }
}

// MARK: - Reading the CLI's lines

/// Remove the CSI escape sequences the CLI colours its output with.
func stripAnsi(_ line: String) -> String {
    guard line.contains("\u{1b}[") else { return line }
    var out = ""
    out.reserveCapacity(line.count)
    var chars = line.unicodeScalars.makeIterator()
    var peeked: Unicode.Scalar?
    func next() -> Unicode.Scalar? {
        if let p = peeked { peeked = nil; return p }
        return chars.next()
    }
    while let c = next() {
        if c == "\u{1b}" {
            let following = next()
            if following == "[" {
                // Parameters and intermediates run until a final byte in @…~.
                while let n = next() {
                    if ("@"..."~").contains(n) { break }
                }
                continue
            }
            out.unicodeScalars.append(c)
            peeked = following
        } else {
            out.unicodeScalars.append(c)
        }
    }
    return out
}

/// The CLI's own failure text, recognised by the `✗` it prefixes errors
/// with. Nil for anything else, so progress lines never pass for a reason.
func errorReason(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("✗") else { return nil }
    let text = trimmed.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}

/// A conversion's phase, as far as a Firefox run goes: the CLI prints
/// unpacking and staging lines; installing is the app's own step when it
/// hands the add-on to persist.
enum CLIPhase: Comparable {
    case extracting, staging

    /// The phase a stripped CLI line moves a Firefox run to, if any.
    static func detect(_ line: String) -> CLIPhase? {
        if line.contains("Extracting ") { return .extracting }
        if line.contains("Loaded \"") || line.contains("Staging clean") { return .staging }
        return nil
    }
}
