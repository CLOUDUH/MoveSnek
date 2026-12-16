// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Foundation
import Network

/// Describes background service transport failures.
enum BackgroundServiceTransportError: LocalizedError {
    case connectionClosed
    case invalidLength
    case missingPayload
    case listenerUnavailable
    case timedOut

    var errorDescription: String? {
        switch self {
        case .connectionClosed: return "Background service connection closed unexpectedly"
        case .invalidLength: return "Background service returned an invalid message"
        case .missingPayload: return "Background service request was missing its payload"
        case .listenerUnavailable: return "Background service listener did not publish a port"
        case .timedOut: return "Background service connection timed out"
        }
    }
}

/// Coordinates background service resume gate behavior.
final class BackgroundServiceResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var hasResumed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !hasResumed else { return false }
        hasResumed = true
        return true
    }
}

/// Defines background service transport values.
enum BackgroundServiceTransport {
    private static let clientQueue = DispatchQueue(label: "io.opensnek.service.client")
    private static let maxFrameLength = 8 * 1024 * 1024

    static func listenerParameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        return parameters
    }

    static func clientParameters() -> NWParameters { .tcp }

    static func awaitReady(listener: NWListener) async throws -> NWEndpoint.Port {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let queue = DispatchQueue(label: "io.opensnek.service.listener")
                let gate = BackgroundServiceResumeGate()
                listener.stateUpdateHandler = { [weak listener] state in
                    let result: Result<NWEndpoint.Port, Error>
                    switch state {
                    case .ready: if let port = listener?.port { result = .success(port) } else { result = .failure(BackgroundServiceTransportError.listenerUnavailable) }
                    case .waiting(let error), .failed(let error): result = .failure(error)
                    case .cancelled: result = .failure(BackgroundServiceTransportError.connectionClosed)
                    default: return
                    }
                    guard gate.claim() else { return }
                    listener?.stateUpdateHandler = nil
                    continuation.resume(with: result)
                }
                listener.start(queue: queue)
                if Task.isCancelled, gate.claim() {
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            listener.cancel()
        }
    }

    static func awaitReady(connection: NWConnection) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let gate = BackgroundServiceResumeGate()
                connection.stateUpdateHandler = { [weak connection] state in
                    let result: Result<Void, Error>
                    switch state {
                    case .ready: result = .success(())
                    // The peer is a local process. If its endpoint is absent, the
                    // coordinator must rediscover it instead of waiting on this connection.
                    case .waiting(let error), .failed(let error): result = .failure(error)
                    case .cancelled: result = .failure(BackgroundServiceTransportError.connectionClosed)
                    default: return
                    }
                    guard gate.claim() else { return }
                    connection?.stateUpdateHandler = nil
                    continuation.resume(with: result)
                }
                connection.start(queue: Self.clientQueue)
                if Task.isCancelled, gate.claim() {
                    connection.stateUpdateHandler = nil
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    static func sendFrame(_ payload: Data, over connection: NWConnection) async throws {
        guard payload.count <= maxFrameLength else { throw BackgroundServiceTransportError.invalidLength }
        var framed = Data()
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { header in framed.append(contentsOf: header) }
        framed.append(payload)

        let message = framed
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in connection.send(content: message, completion: .contentProcessed { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }) }
        } onCancel: {
            connection.cancel()
        }
    }

    static func receiveFrame(from connection: NWConnection, maximumLength: Int? = nil) async throws -> Data {
        let header = try await receiveExactly(4, from: connection)
        let length = header.reduce(UInt32(0)) { partial, byte in (partial << 8) | UInt32(byte) }
        guard length <= min(maxFrameLength, maximumLength ?? maxFrameLength) else { throw BackgroundServiceTransportError.invalidLength }

        if length == 0 { return Data() }

        return try await receiveExactly(Int(length), from: connection)
    }

    /// Bounds stalled network phases without imposing a short timeout on hardware operations.
    static func withDeadline<Value: Sendable>(_ duration: Duration, operation: @Sendable @escaping () async throws -> Value) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(for: duration)
                throw BackgroundServiceTransportError.timedOut
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw BackgroundServiceTransportError.connectionClosed }
            return value
        }
    }

    private static func receiveExactly(_ count: Int, from connection: NWConnection) async throws -> Data {
        guard count >= 0 else { throw BackgroundServiceTransportError.invalidLength }

        var buffer = Data()
        while buffer.count < count {
            let chunk = try await receiveChunk(maximumLength: count - buffer.count, from: connection)
            buffer.append(chunk)
        }
        return buffer
    }

    private static func receiveChunk(maximumLength: Int, from connection: NWConnection) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                        return
                    }
                    if isComplete { continuation.resume(throwing: BackgroundServiceTransportError.connectionClosed) } else { continuation.resume(throwing: BackgroundServiceTransportError.invalidLength) }
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }
}
