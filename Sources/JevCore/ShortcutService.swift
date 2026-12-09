import Foundation
import Darwin

@MainActor
public enum ShortcutService {
    public static func list() async throws -> [String] {
        let output = try await ProcessJob().run(
            executable: URL(fileURLWithPath: "/usr/bin/shortcuts"), arguments: ["list"], captureOutput: true
        )
        return String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map(String.init).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public static func run(name: String) async throws {
        guard !name.isEmpty, !name.hasPrefix("-"), name.count <= 200,
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw JevError.invalidDecision("Invalid Shortcut name.")
        }
        _ = try await ProcessJob().run(
            executable: URL(fileURLWithPath: "/usr/bin/shortcuts"),
            arguments: ["run", name], captureOutput: false
        )
    }
}

@MainActor
final class ProcessJob {
    private let process = Process()
    private var continuation: CheckedContinuation<Int32, Error>?
    private var timeout: Task<Void, Never>?

    func run(
        executable: URL, arguments: [String], captureOutput: Bool, timeoutSeconds: Double = 60
    ) async throws -> Data {
        try Task.checkCancellation()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = captureOutput ? Pipe() : nil
        if let pipe { process.standardOutput = pipe }
        else { process.standardOutput = FileHandle.nullDevice }
        let reader = pipe.map { pipe in
            Task.detached(priority: .utility) { () -> (Data, Bool) in
                var output = Data()
                var overflow = false
                while true {
                    let chunk = pipe.fileHandleForReading.readData(ofLength: 4096)
                    if chunk.isEmpty { break }
                    let remaining = 65_536 - output.count
                    output.append(chunk.prefix(remaining))
                    if chunk.count > remaining { overflow = true }
                }
                pipe.fileHandleForReading.closeFile()
                return (output, overflow)
            }
        }
        process.terminationHandler = { [weak self] process in
            Task { @MainActor in self?.complete(.success(process.terminationStatus)) }
        }
        do {
            let status = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    self.continuation = continuation
                    do {
                        try process.run()
                        // The parent must close its writer so the reader sees EOF after process exit.
                        pipe?.fileHandleForWriting.closeFile()
                        timeout = Task { [weak self] in
                            do { try await Task.sleep(for: .seconds(timeoutSeconds)) } catch { return }
                            self?.cancel(JevError.runtime("The Shortcut command timed out. Remaining steps were cancelled."))
                        }
                        if Task.isCancelled { cancel(CancellationError()) }
                    } catch {
                        pipe?.fileHandleForWriting.closeFile()
                        complete(.failure(error))
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.cancel(CancellationError()) }
            }
            guard status == 0 else {
                throw JevError.runtime("Shortcuts exited with status \(status). Open the Shortcuts app to inspect the workflow; remaining steps did not run.")
            }
            let (data, overflow) = await reader?.value ?? (Data(), false)
            guard !overflow else {
                throw JevError.runtime("The Shortcut list is too large (limit: 64 KiB).")
            }
            return data
        } catch {
            _ = await reader?.value
            throw error
        }
    }

    private func complete(_ result: Result<Int32, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        continuation.resume(with: result)
    }

    private func cancel(_ error: Error) {
        if process.isRunning {
            process.terminate()
            let process = process
            Task {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            }
        }
        complete(.failure(error))
    }
}
