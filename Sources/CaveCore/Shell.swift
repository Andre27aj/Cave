import Foundation

public struct ProcessResult: Sendable {
    public let status: Int32
    public let output: String
}

public enum CaveError: LocalizedError, Sendable {
    case wineNotFound
    case commandFailed(String, Int32, String)
    case downloadFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case installerRequired(String)
    case executableNotFound(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .wineNotFound:
            return "Wine est introuvable. Installe-le depuis l'onglet Réglages."
        case let .commandFailed(cmd, status, output):
            let tail = output.split(separator: "\n").suffix(6).joined(separator: "\n")
            return "« \(cmd) » a échoué (code \(status)).\n\(tail)"
        case let .downloadFailed(msg):
            return "Téléchargement impossible : \(msg)"
        case let .checksumMismatch(expected, actual):
            return "Empreinte SHA-256 inattendue (attendue \(expected.prefix(12))…, reçue \(actual.prefix(12))…)."
        case let .installerRequired(name):
            return "Cette recette demande que tu fournisses toi-même l'installeur de \(name)."
        case let .executableNotFound(path):
            return "Exécutable introuvable après installation : \(path)"
        case let .invalid(msg):
            return msg
        }
    }
}

/// Tampon thread-safe pour collecter la sortie d'un process.
final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    private let log: FileHandle?

    init(log: FileHandle?) { self.log = log }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        log?.write(chunk)
    }

    var string: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

enum Shell {
    static func openLog(_ url: URL?) -> FileHandle? {
        guard let url else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        let handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        return handle
    }

    /// Lance un process et attend sa fin. La sortie est capturée et, si demandé, ajoutée à un fichier log.
    @discardableResult
    static func run(
        _ executable: URL,
        _ arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        log: URL? = nil,
        check: Bool = false
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }

        let logHandle = openLog(log)
        logHandle?.write(Data("\n$ \(executable.lastPathComponent) \(arguments.joined(separator: " "))  [\(Date())]\n".utf8))
        let buffer = OutputBuffer(log: logHandle)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { buffer.append(chunk) }
        }

        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            process.terminationHandler = { p in cont.resume(returning: p.terminationStatus) }
            do { try process.run() } catch { cont.resume(throwing: error) }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        if !rest.isEmpty { buffer.append(rest) }
        try? logHandle?.close()

        let result = ProcessResult(status: status, output: buffer.string)
        if check && status != 0 {
            throw CaveError.commandFailed(([executable.lastPathComponent] + arguments).joined(separator: " "), status, result.output)
        }
        return result
    }
}
