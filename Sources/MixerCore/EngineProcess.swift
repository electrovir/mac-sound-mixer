import Foundation

/// What the app sends its engine process.
enum EngineCommand: Codable {
    case apply([String: EngineSpec])
    case forgetAll
}

/// What the engine process sends back: an engine's error, `nil` once it works.
struct EngineReport: Codable {
    var key: String
    var message: String?
}

/// Runs the tap engines in a child process and forwards `EngineHost` calls to it.
///
/// A process that dies while running a muting tap's audio leaves the tapped app muted until that
/// app restarts its own audio, even after Core Audio removes the tap. Force Quit cannot be
/// intercepted, so the engines live in a child process instead: however the app goes away, the
/// child's standard input closes and it stops every engine before exiting.
public final class EngineProcess: @unchecked Sendable {
    /// Starts this executable as the engine process instead of the app.
    public static let argument = "--engine-process"
    /// Logs diagnostics to standard error, in the app and in the engine process.
    public static let logArgument = "--log"

    private let queue = DispatchQueue(label: "com.electrovir.mac-sound-mixer.engine-process")
    /** Queue only. */
    private var process: Process?
    /** Queue only. */
    private var input: FileHandle?
    /** Queue only. Resent to a restarted engine process. */
    private var lastSpecs: [String: EngineSpec] = [:]
    /** Queue only. */
    private var isStopped = false
    private let onError: @MainActor @Sendable (String, String?) -> Void

    /// `onError` is called on the main queue with an error message per engine key, `nil` once it
    /// works.
    public init(onError: @escaping @MainActor @Sendable (String, String?) -> Void) {
        self.onError = onError
        /** Writing to an engine process that already exited must fail instead of killing the app. */
        signal(SIGPIPE, SIG_IGN)
        queue.async { [self] in
            launch()
        }
    }

    public func apply(_ specs: [String: EngineSpec]) {
        queue.async { [self] in
            lastSpecs = specs
            send(.apply(specs))
        }
    }

    /// After coreaudiod restarts, every tap and aggregate is already gone, and the child process's
    /// own Core Audio client state may be stale. Tell it to forget its objects, close its input so
    /// it exits without destroying stale ids, and launch a fresh engine process once coreaudiod
    /// has had a moment to settle.
    public func restartAfterServiceRestart() {
        queue.async { [self] in
            guard !isStopped else {
                return
            }
            let oldProcess = process
            send(.forgetAll)
            try? input?.close()
            input = nil
            process = nil
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                /** It got `.forgetAll` and lost its input a second ago, so still running means it is stuck. */
                if let oldProcess, oldProcess.isRunning {
                    kill(oldProcess.processIdentifier, SIGKILL)
                }
                launch()
            }
        }
    }

    /// Stops every engine and waits for the engine process to exit, so the apps play normally
    /// before this returns.
    public func stopAll() {
        let process = queue.sync {
            isStopped = true
            try? input?.close()
            input = nil
            return self.process
        }
        let deadline = Date(timeIntervalSinceNow: 2)
        while process?.isRunning == true, Date() < deadline {
            usleep(10_000)
        }
    }

    private func launch() {
        /** A crash relaunch and a service-restart relaunch can both be pending; the first one wins. */
        guard !isStopped, process == nil, let executableURL = Bundle.main.executableURL else {
            return
        }
        let process = Process()
        process.executableURL = executableURL
        process.arguments = [Self.argument] + CommandLine.arguments.filter {
            $0 == Self.logArgument
        }
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.terminationHandler = { [weak self] ended in
            guard let self else {
                return
            }
            queue.async {
                self.handleExit(of: ended)
            }
        }
        do {
            try process.run()
        } catch {
            let onError = onError
            DispatchQueue.main.async {
                onError(EnginePlan.masterKey, "Could not start the engine process: \(error)")
            }
            return
        }
        self.process = process
        input = inputPipe.fileHandleForWriting
        let reports = outputPipe.fileHandleForReading
        let onError = onError
        Task.detached {
            for try await line in reports.bytes.lines {
                guard let report = try? JSONDecoder().decode(EngineReport.self, from: Data(line.utf8)) else {
                    continue
                }
                await onError(report.key, report.message)
            }
        }
        send(.apply(lastSpecs))
    }

    private func handleExit(of ended: Process) {
        guard ended === process else {
            return
        }
        process = nil
        input = nil
        queue.asyncAfter(deadline: .now() + 1) { [self] in
            launch()
        }
    }

    private func send(_ command: EngineCommand) {
        if let input {
            Self.writeLine(command, to: input)
        }
    }

    /// The framing both pipes use: one JSON value per line.
    private static func writeLine(_ value: some Encodable, to handle: FileHandle) {
        guard let data = try? JSONEncoder().encode(value) else {
            return
        }
        try? handle.write(contentsOf: data + [UInt8(ascii: "\n")])
    }

    /// The engine process: runs an `EngineHost` on the commands read from standard input until it
    /// closes, then stops every engine and exits.
    public static func runChild() -> Never {
        signal(SIGPIPE, SIG_IGN)
        CrashStop.install()
        let host = EngineHost { key, message in
            writeLine(EngineReport(key: key, message: message), to: .standardOutput)
        }
        if CommandLine.arguments.contains(logArgument) {
            logStats(host)
        }
        Thread.detachNewThread {
            while let line = readLine() {
                guard let command = try? JSONDecoder().decode(EngineCommand.self, from: Data(line.utf8)) else {
                    continue
                }
                switch command {
                    case let .apply(specs):
                        host.apply(specs)
                    case .forgetAll:
                        host.forgetAll()
                }
            }
            host.stopAll()
            exit(0)
        }
        dispatchMain()
    }

    /** Diagnostics for running the app from a terminal with `--log`. */
    private static func logStats(_ host: EngineHost) {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler {
            let engines = host.takeStats().map { key, stats in
                "\(key): callbacks=\(stats.callbacks) gaps=\(stats.inputTimeGaps) in=\(String(format: "%.4f", stats.inputRMS)) out=\(String(format: "%.4f", stats.outputRMS))"
            }
            try? FileHandle.standardError.write(contentsOf: Data("[\(Date())] engines=\(engines)\n".utf8))
            /** Keeps the timer alive: nothing else holds it, and a released timer never fires. */
            _ = timer
        }
        timer.resume()
    }
}
