// Modified for MoveSnek by CLOUDUH, 2026. See NOTICE.
import Darwin
import Foundation
import OSLog

/// Defines app log level values.
enum AppLogLevel: String, CaseIterable, Identifiable, Comparable {
    case debug
    case info
    case warning
    case error

    var id: String { rawValue }

    var label: String {
        switch self {
        case .debug: "Debug"
        case .info: "Info"
        case .warning: "Warning"
        case .error: "Error"
        }
    }

    var shortLabel: String {
        switch self {
        case .debug: "DEBUG"
        case .info: "INFO"
        case .warning: "WARN"
        case .error: "ERROR"
        }
    }

    private var rank: Int {
        switch self {
        case .debug: 0
        case .info: 1
        case .warning: 2
        case .error: 3
        }
    }

    static func < (lhs: AppLogLevel, rhs: AppLogLevel) -> Bool { lhs.rank < rhs.rank }
}

/// Coordinates app log behavior.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()
    static let levelDefaultsKey = "openSnek.logLevel"
    static let defaultLevel: AppLogLevel = .warning
    static let mainLogFileName = "open-snek.log"

    static var logsDirectoryURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/OpenSnek", isDirectory: true) }

    private let queue = DispatchQueue(label: "open.snek.log", qos: .utility)
    private let logger = Logger(subsystem: "open.snek.mac", category: "runtime")
    private let fileURL: URL
    private let maxBytes: Int64 = 2_000_000
    private let pendingLock = NSLock()
    private var pendingLines: [String] = []
    private var droppedLineCount = 0
    private var drainScheduled = false
    private static let maximumPendingLines = 256
    private static let maximumLineBytes = 4_096

    private init() {
        let logsDir = Self.logsDirectoryURL
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        fileURL = logsDir.appendingPathComponent(Self.mainLogFileName)
        if !FileManager.default.fileExists(atPath: fileURL.path) { FileManager.default.createFile(atPath: fileURL.path, contents: nil) }
    }

    static var currentLevel: AppLogLevel {
        get {
            guard let raw = UserDefaults.standard.string(forKey: levelDefaultsKey), let level = AppLogLevel(rawValue: raw) else { return defaultLevel }
            return level
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: levelDefaultsKey) }
    }

    static func updateLevel(_ level: AppLogLevel, resetLog: Bool = true) {
        currentLevel = level
        if resetLog { shared.resetFileSynchronously() }
        shared.write(level: .warning, source: "App", message: "log level changed to \(level.shortLabel)")
    }

    static func clear() { shared.resetFileSynchronously() }

    static func clearAllFiles(fileManager: FileManager = .default, logsDirectoryURL: URL = logsDirectoryURL) throws {
        if fileManager.fileExists(atPath: logsDirectoryURL.path) {
            let contents = try fileManager.contentsOfDirectory(at: logsDirectoryURL, includingPropertiesForKeys: nil)
            for entry in contents { try fileManager.removeItem(at: entry) }
        } else {
            try fileManager.createDirectory(at: logsDirectoryURL, withIntermediateDirectories: true)
        }

        _ = fileManager.createFile(atPath: logsDirectoryURL.appendingPathComponent(mainLogFileName).path, contents: nil)
    }

    static func event(_ source: String, _ message: @autoclosure () -> String) { shared.write(level: .info, source: source, message: message()) }

    static func info(_ source: String, _ message: @autoclosure () -> String) { shared.write(level: .info, source: source, message: message()) }

    static func warning(_ source: String, _ message: @autoclosure () -> String) { shared.write(level: .warning, source: source, message: message()) }

    static func error(_ source: String, _ message: @autoclosure () -> String) { shared.write(level: .error, source: source, message: message()) }

    static func debug(_ source: String, _ message: @autoclosure () -> String) { shared.write(level: .debug, source: source, message: message()) }

    static var path: String { shared.fileURL.path }

    private func write(level: AppLogLevel, source: String, message: @autoclosure () -> String) {
        guard level >= Self.currentLevel else { return }
        let entry = "\(timestamp()) [\(level.shortLabel)] [\(source)] \(message())"
        let line = (String(bytes: entry.utf8.prefix(Self.maximumLineBytes), encoding: .utf8) ?? "\(timestamp()) [\(level.shortLabel)] [App] Entry exceeds the log size limit.") + "\n"
        logger.log("\(line, privacy: .public)")

        let shouldDrain = pendingLock.withLock {
            if pendingLines.count < Self.maximumPendingLines { pendingLines.append(line) } else { droppedLineCount &+= 1 }
            guard !drainScheduled else { return false }
            drainScheduled = true
            return true
        }
        if shouldDrain { queue.async { self.drain() } }
    }

    private func drain() {
        let (batch, dropped) = pendingLock.withLock {
            let snapshot = (pendingLines, droppedLineCount)
            pendingLines = []
            droppedLineCount = 0
            return snapshot
        }
        var text = batch.joined()
        if dropped > 0 { text += "\(timestamp()) [WARN] [App] Log queue full, omitted \(dropped) entries.\n" }
        if !text.isEmpty { append(Data(text.utf8)) }
        let needsAnotherDrain = pendingLock.withLock {
            if pendingLines.isEmpty { drainScheduled = false }
            return drainScheduled
        }
        if needsAnotherDrain { queue.async { self.drain() } }
    }

    private func append(_ data: Data) {
        withLogFile { descriptor in
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { return }
            if info.st_size + Int64(data.count) > maxBytes { guard ftruncate(descriptor, 0) == 0 else { return } }
            try? FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: data)
        }
    }

    private func resetFileSynchronously() {
        queue.sync {
            pendingLock.withLock {
                pendingLines.removeAll()
                droppedLineCount = 0
            }
            withLogFile { _ = ftruncate($0, 0) }
        }
    }

    private func withLogFile(_ operation: (Int32) -> Void) {
        // The editor and service share this file. Keep rotation and append atomic across both.
        let descriptor = open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { return }
        operation(descriptor)
    }

    private func timestamp() -> String { String(format: "%.3f", Date().timeIntervalSince1970) }
}
