import Combine
import Foundation

@MainActor
protocol OllamaServerProcess: AnyObject {
    var isRunning: Bool { get }
    var exitStatus: Int32 { get }
    func run() throws
    func terminate()
}

@MainActor
private final class LocalOllamaProcess: OllamaServerProcess {
    private let process = Process()

    init(executable: URL) {
        process.executableURL = executable
        process.arguments = ["serve"]
        var environment = ProcessInfo.processInfo.environment
        environment["OLLAMA_HOST"] = "127.0.0.1:11434"
        environment["OLLAMA_NO_CLOUD"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    var isRunning: Bool { process.isRunning }
    var exitStatus: Int32 { process.terminationStatus }
    func run() throws { try process.run() }
    func terminate() { if process.isRunning { process.terminate() } }
}

@MainActor
public final class OllamaRuntime: ObservableObject {
    @Published public private(set) var isRunning = false
    @Published public private(set) var isOwned = false
    @Published public private(set) var isChanging = false
    @Published public private(set) var problem: String?

    public var status: String {
        if isChanging { return "Updating Ollama..." }
        if isRunning { return isOwned ? "Running · started by Jev" : "Running · managed outside Jev" }
        return isOwned ? "Not responding · started by Jev" : "Stopped"
    }

    private var ownedProcess: OllamaServerProcess?
    private let healthCheck: () async throws -> Bool
    private let makeProcess: () throws -> OllamaServerProcess
    private let attempts: Int
    private let interval: Duration
    private var revision = 0

    public convenience init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1
        configuration.timeoutIntervalForResource = 2
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: RuntimeNoRedirects(), delegateQueue: nil)
        self.init(healthCheck: {
            do {
                let (data, response) = try await session.data(from: URL(string: "http://127.0.0.1:11434/api/version")!)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw JevError.runtime("Port 11434 did not return an Ollama health response. Check the service using that port.")
                }
                struct Version: Decodable { let version: String }
                guard let version = try? JSONDecoder().decode(Version.self, from: data), !version.version.isEmpty else {
                    throw JevError.runtime("Port 11434 returned an invalid Ollama version. Check the local service.")
                }
                return true
            } catch let error as URLError where [.cannotConnectToHost, .networkConnectionLost, .timedOut].contains(error.code) {
                return false
            }
        }, makeProcess: {
            let candidates = [
                "/opt/homebrew/bin/ollama", "/usr/local/bin/ollama",
                "/Applications/Ollama.app/Contents/Resources/ollama"
            ]
            guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                throw JevError.runtime("Ollama is not installed in a supported location. Install Ollama, then click Start Ollama again.")
            }
            return LocalOllamaProcess(executable: URL(fileURLWithPath: path))
        })
    }

    init(
        healthCheck: @escaping () async throws -> Bool,
        makeProcess: @escaping () throws -> OllamaServerProcess,
        attempts: Int = 50, interval: Duration = .milliseconds(100)
    ) {
        self.healthCheck = healthCheck
        self.makeProcess = makeProcess
        self.attempts = attempts
        self.interval = interval
    }

    public func refresh() async {
        guard !isChanging else { return }
        let snapshot = revision
        do {
            let healthy = try await healthCheck()
            guard !isChanging, revision == snapshot else { return }
            if let process = ownedProcess, !process.isRunning {
                problem = "Jev's Ollama process exited (status \(process.exitStatus)). Click Start Ollama to retry."
                ownedProcess = nil
                isOwned = false
            }
            isRunning = healthy
        } catch {
            guard !isChanging, revision == snapshot else { return }
            isRunning = false
            problem = error.localizedDescription
        }
    }

    public func ensureRunning() async throws {
        guard !isChanging else { throw JevError.runtime("Ollama is already starting or stopping. Please wait.") }
        isChanging = true
        revision += 1
        problem = nil
        defer { isChanging = false }
        do {
            try Task.checkCancellation()
            if let process = ownedProcess, !process.isRunning {
                ownedProcess = nil
                isOwned = false
            }
            if try await healthCheck() {
                isRunning = true
                return
            }
            isRunning = false
            guard ownedProcess == nil else {
                throw JevError.runtime("Jev's Ollama is not responding. Stop Ollama, then start it again.")
            }
            let process = try makeProcess()
            try Task.checkCancellation()
            try process.run()
            ownedProcess = process
            isOwned = true
            for _ in 0..<attempts {
                try Task.checkCancellation()
                guard process.isRunning else {
                    throw JevError.runtime("Ollama exited during startup (status \(process.exitStatus)). Check port 11434 and your Ollama installation.")
                }
                if try await healthCheck(), process.isRunning {
                    isRunning = true
                    return
                }
                try await Task.sleep(for: interval)
            }
            throw JevError.runtime("Ollama did not become ready in time. Stop Ollama and try again.")
        } catch {
            // A cancelled or failed start must not leave an untracked server behind.
            if let process = ownedProcess {
                process.terminate()
                if !process.isRunning { ownedProcess = nil; isOwned = false }
            }
            isRunning = false
            if !(error is CancellationError) { problem = error.localizedDescription }
            throw error
        }
    }

    public func stop() async throws {
        guard !isChanging else { throw JevError.runtime("Ollama is already starting or stopping. Please wait.") }
        guard let process = ownedProcess else {
            throw JevError.runtime("This Ollama was not started by Jev. Stop it using the app, terminal, or service that started it.")
        }
        isChanging = true
        revision += 1
        problem = nil
        defer { isChanging = false }
        process.terminate()
        for _ in 0..<attempts {
            if !process.isRunning {
                ownedProcess = nil
                isOwned = false
                await updateAfterStop()
                return
            }
            try await Task.sleep(for: interval)
        }
        let error = JevError.runtime("Ollama has not exited yet. Jev still owns the process; try Stop Ollama again.")
        problem = error.localizedDescription
        throw error
    }

    private func updateAfterStop() async {
        do { isRunning = try await healthCheck() }
        catch {
            isRunning = false
            problem = error.localizedDescription
        }
    }

    public func shutdown() {
        ownedProcess?.terminate()
    }
}

private final class RuntimeNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
