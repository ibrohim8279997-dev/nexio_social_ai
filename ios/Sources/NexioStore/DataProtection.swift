import Foundation

/// iOS Data Protection for the database and the media files.
///
/// The class is "complete until first user authentication": the files are encrypted with a key tied to the passcode,
/// unreadable after a restart until the owner unlocks the phone once, and readable afterwards, so scheduled work that
/// runs while the screen is locked can still open them. "Complete" protection would break that, so it is not used.
public enum DataProtection {
    public static let level = FileProtectionType.completeUntilFirstUserAuthentication

    /// Sets the class on a file or folder. New files created inside a protected folder inherit it.
    @discardableResult
    public static func apply(to url: URL) -> Bool {
        (try? FileManager.default.setAttributes([.protectionKey: level], ofItemAtPath: url.path)) != nil
    }

    /// Protects the folder and the database files already in it (the `-wal` and `-shm` files exist while it is open).
    public static func protectStore(at directory: URL) {
        apply(to: directory)
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(NexioDatabase.fileName) {
            apply(to: directory.appendingPathComponent(name))
        }
    }

    /// The class a file reports, or nil where the system does not report one (the Simulator often does not).
    public static func level(of url: URL) -> FileProtectionType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.protectionKey] as? FileProtectionType
    }
}
