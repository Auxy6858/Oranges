import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
}

private final class LockedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private let logHandle: FileHandle?

    init(logHandle: FileHandle?) {
        self.logHandle = logHandle
    }

    func appendStdout(_ chunk: Data) {
        lock.withLock {
            stdout.append(chunk)
            try? logHandle?.write(contentsOf: chunk)
        }
    }

    func appendStderr(_ chunk: Data) {
        lock.withLock {
            stderr.append(chunk)
            try? logHandle?.write(contentsOf: chunk)
        }
    }

    func snapshot() -> (stdout: Data, stderr: Data) {
        lock.withLock { (stdout, stderr) }
    }
}

public enum ProcessRunner {
    @discardableResult
    public static func run(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        logFile: URL? = nil,
        streamOutput: Bool = false
    ) throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let logHandle: FileHandle?
        if let logFile {
            let fm = FileManager.default
            try fm.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: logFile.path) {
                fm.createFile(atPath: logFile.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: logFile)
            try handle.seekToEnd()
            let header = "=== Oranges launch: \(ISO8601DateFormatter().string(from: Date())) ===\n"
                + "\(executable.path) \(arguments.joined(separator: " "))\n"
            if let data = header.data(using: .utf8) {
                try? handle.write(contentsOf: data)
            }
            logHandle = handle
        } else {
            logHandle = nil
        }

        defer {
            try? logHandle?.close()
        }

        let buffer = LockedBuffer(logHandle: logHandle)

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            buffer.appendStdout(chunk)
            if streamOutput {
                FileHandle.standardOutput.write(chunk)
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            buffer.appendStderr(chunk)
            if streamOutput {
                FileHandle.standardError.write(chunk)
            }
        }

        try process.run()
        process.waitUntilExit()

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        if !remainingOut.isEmpty {
            buffer.appendStdout(remainingOut)
            if streamOutput { FileHandle.standardOutput.write(remainingOut) }
        }

        let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        if !remainingErr.isEmpty {
            buffer.appendStderr(remainingErr)
            if streamOutput { FileHandle.standardError.write(remainingErr) }
        }

        let captured = buffer.snapshot()
        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(data: captured.stdout, encoding: .utf8) ?? "",
            stderr: String(data: captured.stderr, encoding: .utf8) ?? ""
        )
    }
}
