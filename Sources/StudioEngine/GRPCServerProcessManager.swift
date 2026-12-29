import Darwin
import DrawThingsWire
import Foundation
import GRPC
import NIO

/// Manages the lifecycle of Atelier's private, standalone open-source `gRPCServerCLI` background process.
///
/// Guarantees:
/// - Bound strictly to loopback (`127.0.0.1`) on an ephemeral free local port with `--no-tls --no-response-compression`.
/// - Zero reliance on the closed-source Draw Things app.
/// - Cleanly shuts down the child server when Atelier terminates or when configuration changes.
/// - Auto-restarts cleanly if the GPU process ever exits unexpectedly.
public actor GRPCServerProcessManager {
    public struct EndpointInfo: Sendable, Equatable {
        public let host: String
        public let port: Int
        public let pid: Int32
        public let modelsDirectory: String
        public let weightsCacheGB: Int
    }

    public enum ManagerError: Error, LocalizedError, Sendable {
        case binaryNotFound(String)
        case modelsDirectoryNotFound(String)
        case noFreePortAvailable
        case startupFailed(String)
        case startupTimedOut(String)

        public var errorDescription: String? {
            switch self {
            case .binaryNotFound(let path):
                return "Open-source gRPCServerCLI binary not found at: \(path)"
            case .modelsDirectoryNotFound(let path):
                return "Models directory not found at: \(path)"
            case .noFreePortAvailable:
                return "Could not allocate a free local TCP port on 127.0.0.1."
            case .startupFailed(let detail):
                return "Local engine server failed to start: \(detail)"
            case .startupTimedOut(let detail):
                return "Local engine server did not become ready in time. \(detail)"
            }
        }
    }

    private var binaryPath: String
    private var modelsDirectoryPath: String
    private var weightsCacheGB: Int

    private var serverProcess: Process?
    private var currentPort: Int?
    private var recentLogs: [String] = []
    private let maxLogLines = 80
    private var eventLoopGroup: MultiThreadedEventLoopGroup?
    private var channel: GRPCChannel?

    public init(
        binaryPath: String,
        modelsDirectoryPath: String,
        weightsCacheGB: Int = 8
    ) {
        self.binaryPath = binaryPath
        self.modelsDirectoryPath = modelsDirectoryPath
        self.weightsCacheGB = max(0, min(64, weightsCacheGB))
    }

    deinit {
        if let proc = serverProcess, proc.isRunning {
            proc.terminate()
        }
    }

    public func updateConfiguration(
        binaryPath: String,
        modelsDirectoryPath: String,
        weightsCacheGB: Int
    ) async {
        let clampedCache = max(0, min(64, weightsCacheGB))
        let changed = (self.binaryPath != binaryPath)
            || (self.modelsDirectoryPath != modelsDirectoryPath)
            || (self.weightsCacheGB != clampedCache)
        self.binaryPath = binaryPath
        self.modelsDirectoryPath = modelsDirectoryPath
        self.weightsCacheGB = clampedCache
        if changed && serverProcess != nil {
            await shutdown()
        }
    }

    public func currentConfiguration() -> (binaryPath: String, modelsDirectoryPath: String, weightsCacheGB: Int) {
        (binaryPath, modelsDirectoryPath, weightsCacheGB)
    }

    public func recentServerLogs() -> [String] {
        recentLogs
    }

    public func isRunning() -> Bool {
        guard let proc = serverProcess else { return false }
        return proc.isRunning
    }

    public func activeEndpoint() -> EndpointInfo? {
        guard let proc = serverProcess, proc.isRunning, let port = currentPort else { return nil }
        return EndpointInfo(
            host: "127.0.0.1",
            port: port,
            pid: proc.processIdentifier,
            modelsDirectory: modelsDirectoryPath,
            weightsCacheGB: weightsCacheGB
        )
    }

    /// Ensures the local `gRPCServerCLI` process is running, responsive to `Echo`, and returns a connected gRPC client.
    public func ensureClient() async throws -> (client: ImageGenerationServiceNIOClient, endpoint: EndpointInfo) {
        if let proc = serverProcess, proc.isRunning, let port = currentPort, let ch = channel {
            let client = ImageGenerationServiceNIOClient(channel: ch)
            if await probeEcho(client: client) {
                return (
                    client,
                    EndpointInfo(
                        host: "127.0.0.1",
                        port: port,
                        pid: proc.processIdentifier,
                        modelsDirectory: modelsDirectoryPath,
                        weightsCacheGB: weightsCacheGB
                    )
                )
            }
            // Stale or unresponsive server — restart cleanly
            await shutdown()
        }

        try await launchAndWaitForReady()

        guard let proc = serverProcess, proc.isRunning, let port = currentPort, let ch = channel else {
            let tail = recentLogs.suffix(8).joined(separator: "\n")
            throw ManagerError.startupFailed(tail.isEmpty ? "Server exited unexpectedly." : tail)
        }

        let client = ImageGenerationServiceNIOClient(channel: ch)
        return (
            client,
            EndpointInfo(
                host: "127.0.0.1",
                port: port,
                pid: proc.processIdentifier,
                modelsDirectory: modelsDirectoryPath,
                weightsCacheGB: weightsCacheGB
            )
        )
    }

    /// Explicitly restarts the local `gRPCServerCLI` server (clears cached GPU weights and starts fresh).
    public func restart() async throws -> EndpointInfo {
        await shutdown()
        let (_, endpoint) = try await ensureClient()
        return endpoint
    }

    /// Cleanly terminates the child server process and closes the gRPC channel/event loop.
    public func shutdown() async {
        if let ch = channel {
            try? await ch.close().get()
            channel = nil
        }
        if let group = eventLoopGroup {
            try? await group.shutdownGracefully()
            eventLoopGroup = nil
        }
        if let proc = serverProcess {
            if proc.isRunning {
                proc.terminate()
                // Wait up to 2 seconds for graceful SIGTERM exit before SIGKILL
                let deadline = Date().addingTimeInterval(2.0)
                while proc.isRunning && Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
            serverProcess = nil
        }
        currentPort = nil
    }

    // MARK: - Private Launch & Health Probe

    private func launchAndWaitForReady() async throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binaryPath) else {
            throw ManagerError.binaryNotFound(binaryPath)
        }
        guard fm.fileExists(atPath: modelsDirectoryPath) else {
            throw ManagerError.modelsDirectoryNotFound(modelsDirectoryPath)
        }

        let port = try Self.allocateFreeLocalPort()
        recentLogs.removeAll(keepingCapacity: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = [
            modelsDirectoryPath,
            "--address", "127.0.0.1",
            "--port", String(port),
            "--no-tls",
            "--no-response-compression",
            "--no-file-upload",
            "--weights-cache", String(weightsCacheGB)
        ]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading

        do {
            try proc.run()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
        } catch {
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            try? outHandle.close()
            try? errHandle.close()
            throw ManagerError.startupFailed(error.localizedDescription)
        }

        serverProcess = proc
        currentPort = port

        // Continuously drain stdout/stderr so pipes never fill and block gRPCServerCLI.
        startDraining(handle: outHandle)
        startDraining(handle: errHandle)

        // Create gRPC channel to 127.0.0.1:port with 1 GiB max receive message length
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let ch = try GRPCChannelPool.with(
            target: .host("127.0.0.1", port: port),
            transportSecurity: .plaintext,
            eventLoopGroup: group
        ) { config in
            config.maximumReceiveMessageLength = 1024 * 1024 * 1024
        }
        self.eventLoopGroup = group
        self.channel = ch

        let client = ImageGenerationServiceNIOClient(channel: ch)

        // Poll Echo RPC until server finishes binding & initializing tokenizers (typically 0.5–3s).
        let deadline = Date().addingTimeInterval(25.0)
        while Date() < deadline {
            if !proc.isRunning {
                let tail = recentLogs.suffix(10).joined(separator: "\n")
                await shutdown()
                throw ManagerError.startupFailed(
                    "gRPCServerCLI exited with status \(proc.terminationStatus). \(tail)"
                )
            }
            if await probeEcho(client: client) {
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
        }

        let tail = recentLogs.suffix(10).joined(separator: "\n")
        await shutdown()
        throw ManagerError.startupTimedOut(tail)
    }

    private func probeEcho(client: ImageGenerationServiceNIOClient) async -> Bool {
        var req = EchoRequest()
        req.name = "Atelier"
        let opts = CallOptions(timeLimit: .timeout(.seconds(3)))
        let call = client.echo(req, callOptions: opts)
        do {
            _ = try await call.response.get()
            return true
        } catch {
            return false
        }
    }

    private func appendLog(_ text: String) {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }
        recentLogs.append(contentsOf: lines)
        if recentLogs.count > maxLogLines {
            recentLogs.removeFirst(recentLogs.count - maxLogLines)
        }
    }

    private nonisolated func startDraining(handle: FileHandle) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if let str = String(data: chunk, encoding: .utf8), !str.isEmpty {
                    Task { await self?.appendLog(str) }
                }
            }
            try? handle.close()
        }
    }

    /// Binds an ephemeral socket to `127.0.0.1:0`, reads the OS-assigned port, closes it, and returns the port.
    public static func allocateFreeLocalPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ManagerError.noFreePortAvailable
        }
        defer { close(fd) }

        var opt: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &opt, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw ManagerError.noFreePortAvailable
        }

        var assignedAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &assignedAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &addrLen)
            }
        }
        guard nameResult == 0 else {
            throw ManagerError.noFreePortAvailable
        }
        return Int(UInt16(bigEndian: assignedAddr.sin_port))
    }
}
