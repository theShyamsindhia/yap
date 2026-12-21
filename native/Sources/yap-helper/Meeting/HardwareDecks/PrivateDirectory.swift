import Foundation

// MARK: - A folder only this user can read

/// Opens a folder this Mac's user alone may read, and says no to anything else standing in its
/// place. Checks are made on the open descriptor, not on the path, so what was checked is what
/// is used.
enum PrivateDirectory {
    /// A descriptor on the folder at `url`, for the caller to close; nil unless it is a real
    /// folder (never a link) owned by this user. One others could read is tightened to 0700,
    /// however long it has been there. With `create`, it is made when nothing is there.
    static func openDescriptor(_ url: URL, create: Bool) -> Int32? {
        if create {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            // Never follows a link at `url`: with one there, even a dangling one, this fails.
            guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else { return nil }
        }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & 0o7777 == 0o700 || fchmod(descriptor, 0o700) == 0
        else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Makes sure of the folder at `url`, as `openDescriptor` does, and closes it again.
    static func secure(_ url: URL, create: Bool) -> Bool {
        guard let descriptor = openDescriptor(url, create: create) else { return false }
        close(descriptor)
        return true
    }
}
