import Foundation

/// Appends timestamped lines to ~/Library/Logs/Moco/session-<start time>.log.
/// The file is only created once there is something to write.
final class SessionLog {
    private var handle: FileHandle?
    private var failed = false
    private let started = Date()
    private let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    func write(_ line: String) {
        if handle == nil, !failed { open() }
        guard let handle, let data = "\(stamp.string(from: Date())) \(line)\n".data(using: .utf8) else { return }
        try? handle.write(contentsOf: data)
    }

    private func open() {
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            failed = true
            return
        }
        let folder = library.appendingPathComponent("Logs/Moco", isDirectory: true)
        let name = DateFormatter()
        name.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appendingPathComponent("session-\(name.string(from: started)).log")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try FileHandle(forWritingTo: url)
        } catch {
            failed = true
        }
    }
}
