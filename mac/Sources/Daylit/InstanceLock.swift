// A per-user lock that only one Daylit process can hold. The normal single-instance check goes by the bundle identifier,
// so an executable started outside the app bundle slips past it; two processes must never both write the screen-off
// recovery file or answer `Daylit --display`. The lock is released by the system when the process ends, crash included.
import Foundation

enum InstanceLock {
    nonisolated(unsafe) private static var fd: Int32 = -1

    /// True when this process now holds the lock (or already did).
    static func take() -> Bool {
        if fd >= 0 { return true }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Daylit")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = open(dir.appendingPathComponent("daylit.lock").path, O_CREAT | O_RDWR, 0o600)
        guard f >= 0 else { return false }
        guard flock(f, LOCK_EX | LOCK_NB) == 0 else { close(f); return false }
        fd = f
        return true
    }
}
