import XCTest
@testable import Lavaduct

/// Lines a run delivered, gathered from its reader threads.
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(ProcessStream, String)] = []
    func add(_ stream: ProcessStream, _ line: String) { lock.withLock { all.append((stream, line)) } }
    var seen: [(ProcessStream, String)] { lock.withLock { all } }
    func contains(_ stream: ProcessStream, _ line: String) -> Bool { seen.contains { $0.0 == stream && $0.1 == line } }
}

private final class Pid: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: Int32?
    var value: Int32? {
        get { lock.withLock { pid } }
        set { lock.withLock { pid = newValue } }
    }
}

final class NodeProcessTests: XCTestCase {
    private var dir: URL!

    override func setUp() { dir = TempDir.make() }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// A Node script that prints the given lines the way the CLI does.
    private func script(_ body: String) throws -> URL {
        let url = dir.appendingPathComponent("fake-cli.mjs")
        try body.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func node() throws -> URL {
        guard let node = Runtime.locate().node else { throw XCTSkip("no node to run the fake CLI with") }
        return node
    }

    func testFirefoxRunMovesThroughUnpackingAndConverting() {
        XCTAssertEqual(CLIPhase.detect("› Extracting Dark Reader.crx …"), .extracting)
        XCTAssertEqual(CLIPhase.detect("✓ Loaded \"Dark Reader\" (MV3)"), .staging)
        XCTAssertEqual(CLIPhase.detect("› Staging clean extension assets …"), .staging)
        // The app sets installing itself.
        XCTAssertNil(CLIPhase.detect("✓ Installed → /profiles/a"))
    }

    func testErrorReasonIsOnlyACrossLine() {
        XCTAssertEqual(errorReason("✗ The extension is ad-hoc"), "The extension is ad-hoc")
        XCTAssertEqual(errorReason("  ✗   spaced  "), "spaced")
        XCTAssertNil(errorReason("✗"))
        XCTAssertNil(errorReason("✓ Done."))
        XCTAssertNil(errorReason("› Staging clean extension assets …"))
    }

    func testStripsColourCodes() {
        XCTAssertEqual(stripAnsi("\u{1b}[31m✗\u{1b}[0m failed"), "✗ failed")
        XCTAssertEqual(stripAnsi("\u{1b}[1;32m✓ ok\u{1b}[39;22m"), "✓ ok")
        XCTAssertEqual(stripAnsi("plain"), "plain")
        XCTAssertEqual(stripAnsi("cut off \u{1b}[3"), "cut off ")
    }

    func testFindsTheBundledRuntimeInTheResourcesFolder() throws {
        let resources = dir.appendingPathComponent("Resources")
        for file in ["node/node", "node/npm/bin/npm-cli.js", "firefox/persist.mjs", "store-button/manifest.json"] {
            let url = resources.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        let runtime = Runtime.locate(resources: resources)
        XCTAssertEqual(runtime.node?.path, resources.appendingPathComponent("node/node").path)
        XCTAssertEqual(runtime.npm?.path, resources.appendingPathComponent("node/npm/bin/npm-cli.js").path)
        XCTAssertEqual(runtime.persist?.path, resources.appendingPathComponent("firefox/persist.mjs").path)
        XCTAssertEqual(runtime.storeButton?.path, resources.appendingPathComponent("store-button").path)
    }

    func testStreamsBothPipesLineByLine() async throws {
        let node = try node()
        let cli = try script("""
            console.log("› Extracting Dark Reader.crx …");
            console.error("\\u001b[31m✗\\u001b[0m warning on stderr");
            process.stdout.write("no trailing newline");
            process.exitCode = 3;
            """)
        let lines = Lines()
        let done = try await runProcess(.node(node, script: cli, args: ["--browser", "firefox"]), watch: Watch()) {
            lines.add($0, $1)
        }
        XCTAssertEqual(done.ending, .exited(3))
        XCTAssertTrue(lines.contains(.stdout, "› Extracting Dark Reader.crx …"))
        XCTAssertTrue(lines.contains(.stderr, "✗ warning on stderr"))
        XCTAssertTrue(lines.contains(.stdout, "no trailing newline"))
    }

    func testCapturesStdoutWholeAndStreamsStderr() async throws {
        let node = try node()
        let cli = try script(#"console.error("✓ Kept"); console.log(JSON.stringify({ok: true}));"#)
        let lines = Lines()
        let done = try await runProcess(.node(node, script: cli, args: []), watch: Watch(captureStdout: true)) {
            lines.add($0, $1)
        }
        XCTAssertEqual(done.ending, .exited(0))
        XCTAssertEqual(String(decoding: done.stdout, as: UTF8.self), "{\"ok\":true}\n")
        XCTAssertEqual(lines.seen.map(\.0), [.stderr])
        XCTAssertEqual(lines.seen.map(\.1), ["✓ Kept"])
    }

    func testCancelStopsTheRunAndItsChildren() async throws {
        let node = try node()
        // A parent that runs the real work as a child.
        let cli = try script("""
            import { spawn } from "node:child_process";
            const child = spawn(process.execPath, ["-e", "console.log('child ' + process.pid); setInterval(() => {}, 1000)"], { stdio: "inherit" });
            setInterval(() => {}, 1000);
            """)
        let cancel = CancellationToken()
        let childPid = Pid()
        let started = Date()
        let done = try await runProcess(.node(node, script: cli, args: []), watch: Watch(cancel: cancel)) { _, line in
            if line.hasPrefix("child ") {
                childPid.value = Int32(line.dropFirst("child ".count))
                cancel.cancel()
            }
        }
        XCTAssertEqual(done.ending, .cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        let pid = try XCTUnwrap(childPid.value, "the child printed its pid")
        XCTAssertFalse(processAlive(pid), "the engine child outlived the cancel")
    }

    func testTimeoutStopsARunThatHangs() async throws {
        let node = try node()
        let cli = try script("setInterval(() => {}, 1000);")
        let done = try await runProcess(.node(node, script: cli, args: []), watch: Watch(timeout: 0.3)) { _, _ in }
        XCTAssertEqual(done.ending, .timedOut)
    }

    func testAProgramThatIsntThereFailsToStart() async {
        await XCTAssertThrowsErrorAsync(
            try await runProcess(ProcessSpec(executable: dir.appendingPathComponent("missing"), args: [], cwd: nil),
                                 watch: Watch()) { _, _ in })
    }

    /// A zombie still answers kill(0) until reaped, but its parent is gone too,
    /// so give launchd a moment to reap it.
    private func processAlive(_ pid: Int32) -> Bool {
        for _ in 0..<50 {
            if kill(pid, 0) != 0 { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }
}

final class EngineUpdaterTests: XCTestCase {
    private var dir: URL!

    override func setUp() { dir = TempDir.make() }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testSemverComparesNumerically() {
        XCTAssertTrue(semverLess("0.1.5", "0.1.6"))
        XCTAssertTrue(semverLess("1.9.0", "1.10.0"))
        XCTAssertFalse(semverLess("2.0.0", "2.0.0"))
        XCTAssertFalse(semverLess("2.0.1", "2.0.0"))
        XCTAssertFalse(semverLess("2.0.0-beta.1", "2.0.0"), "prerelease tags are dropped")
        XCTAssertTrue(semverLess("2", "2.0.1"))
        XCTAssertTrue(semverLess("0", EngineText.minimumEngine), "an engine with no version counts as older")
    }

    func testTheGateSaysWhyFirefoxCantConvertYet() {
        func gate(_ installed: String?, _ updated: Bool) -> String? {
            do {
                try engineGate(installed: installed, updated: updated)
                return nil
            } catch {
                return (error as? UserError)?.message ?? "\(error)"
            }
        }
        XCTAssertNil(gate("0.1.6", false))
        XCTAssertNil(gate("0.2.0", true))
        XCTAssertEqual(gate(nil, false), EngineText.engineMissing)
        XCTAssertEqual(gate("0.1.5", true), EngineText.newerEngineUnavailable)
        XCTAssertEqual(gate("0.1.5", false), EngineText.newerEngineOffline)
    }

    func testVersionMarkerIsTrimmedAndEmptyMeansNone() throws {
        XCTAssertNil(EngineUpdater.installedVersion(in: dir))
        try "2.0.0\n".write(to: dir.appendingPathComponent("version.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(EngineUpdater.installedVersion(in: dir), "2.0.0")
        try "  \n".write(to: dir.appendingPathComponent("version.txt"), atomically: true, encoding: .utf8)
        XCTAssertNil(EngineUpdater.installedVersion(in: dir))
    }

    private func runtimeWithNpm() throws -> Runtime {
        let runtime = Runtime.locate()
        guard runtime.node != nil, runtime.npm != nil else { throw XCTSkip("no node and npm to install with") }
        return runtime
    }

    /// Installs a pack made on the spot with the bundled npm, then finds it current.
    func testInstallsALocalPackAndThenFindsItCurrent() async throws {
        let runtime = try runtimeWithNpm()
        let src = dir.appendingPathComponent("src/package")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("dist"), withIntermediateDirectories: true)
        try #"{"name":"@wodiom/lavaduct","version":"0.1.9","bin":{"lavaduct":"dist/cli.js"}}"#
            .write(to: src.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "console.log('fake lavaduct')\n"
            .write(to: src.appendingPathComponent("dist/cli.js"), atomically: true, encoding: .utf8)
        let pack = dir.appendingPathComponent("lavaduct-0.1.9.tgz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", pack.path, "-C", dir.appendingPathComponent("src").path, "package"]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)

        let engine = EngineUpdater(dir: dir.appendingPathComponent("data/cli"), runtime: runtime)
        engine.pack = pack
        let latest = try await engine.latestVersion()
        XCTAssertEqual(latest, "0.1.9")
        let lines = Lines()
        let outcome = try await engine.update { lines.add(.stderr, $0) }
        XCTAssertEqual(outcome, .installed("0.1.9"), "\(lines.seen.map(\.1))")
        XCTAssertEqual(engine.installedVersion(), "0.1.9")
        XCTAssertNotNil(engine.script())
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("data/cli.work").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("data/cli.new").path))
        let again = try await engine.update { _ in }
        XCTAssertEqual(again, .current("0.1.9"))
    }

    /// On a first launch the data folder doesn't exist yet when npm is asked
    /// for the latest version, and npm runs inside it.
    func testNpmRunsBeforeTheDataFolderExists() async throws {
        let runtime = try runtimeWithNpm()
        let engine = EngineUpdater(dir: dir.appendingPathComponent("data/cli"), runtime: runtime)
        let out = try await engine.npm(["--version"], timeout: 60) { _ in }
        XCTAssertFalse(out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// A swap waits for the conversion that holds the engine.
    func testAnUpdateWaitsForTheRunningConversion() async throws {
        let lock = AsyncRWLock()
        let order = Lines()
        let reading = TestNotify()
        let release = TestNotify()
        let reader = Task {
            await lock.withRead {
                order.add(.stdout, "read")
                reading.notifyOne()
                await release.notified()
                order.add(.stdout, "read done")
            }
        }
        await reading.notified()
        let writer = Task { await lock.withWrite { order.add(.stdout, "write") } }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(order.seen.map(\.1), ["read"])
        release.notifyOne()
        await reader.value
        await writer.value
        XCTAssertEqual(order.seen.map(\.1), ["read", "read done", "write"])
    }
}
