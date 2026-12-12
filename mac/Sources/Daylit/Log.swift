// What the app decided and did: ~/Library/Logs/Daylit/daylit.log (also stdout with DAYLIT_DEBUG=1).
import Foundation

let DEBUG = ProcessInfo.processInfo.environment["DAYLIT_DEBUG"] == "1"
/// Debug detail: stdout only, with DAYLIT_DEBUG=1.
func log(_ s: @autoclosure () -> String) { if DEBUG { print("[daylit] " + s()); fflush(stdout) } }

/// What the app decided and did, in ~/Library/Logs/Daylit/daylit.log (also stdout with DAYLIT_DEBUG=1).
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Daylit/daylit.log")
    static let q = DispatchQueue(label: "log")
    static let fmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()
    /// Waits until every line written so far is in the file: the app exits right after its last line when it quits.
    static func flush() { q.sync {} }

    static func write(_ msg: String) {
        log(msg)
        let line = fmt.string(from: Date()) + " " + msg + "\n"
        q.async {
            let fm = FileManager.default
            let folder = url.deletingLastPathComponent()
            let old = url.appendingPathExtension("old")
            let folderMode: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            let fileMode: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: folderMode)
                // Tighten permissions on logs made by earlier versions before appending or rotating.
                try fm.setAttributes(folderMode, ofItemAtPath: folder.path)
                // A locked rotated log must not stop appends to the current log.
                if fm.fileExists(atPath: old.path) { try? fm.setAttributes(fileMode, ofItemAtPath: old.path) }
                if fm.fileExists(atPath: url.path) {
                    try fm.setAttributes(fileMode, ofItemAtPath: url.path)
                    if let size = (try fm.attributesOfItem(atPath: url.path))[.size] as? Int, size > 512 * 1024 {
                        try? fm.removeItem(at: old); try? fm.moveItem(at: url, to: old)
                    }
                }
                if !fm.fileExists(atPath: url.path) {
                    guard fm.createFile(atPath: url.path, contents: nil, attributes: fileMode) else { return }
                }
                let h = try FileHandle(forWritingTo: url)
                defer { try? h.close() }
                try h.seekToEnd()
                try h.write(contentsOf: Data(line.utf8))
            } catch {
                // Skip the line if the log cannot be kept private or written.
            }
        }
    }
}
