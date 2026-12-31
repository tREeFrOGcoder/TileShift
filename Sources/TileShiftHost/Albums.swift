import Darwin
import Foundation

extension PhotoLibrary {
    private var fm: FileManager { FileManager.default }
    private func prepare(_ dir: URL) throws {
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(
                at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try checked(dir, directory: true)
    }
    private func write<T: Encodable>(_ obj: T, to url: URL) throws {
        let data = try JSONEncoder().encode(obj)
        let temp = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW_ANY, 0o600)
        guard fd >= 0 else { throw LibraryError.unsafe }
        defer { try? fm.removeItem(at: temp) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try h.write(contentsOf: data)
        try h.synchronize()
        try h.close()
        guard rename(temp.path, url.path) == 0 else { throw LibraryError.unsafe }
    }
    func sets() -> [Album] {
        let ids =
            (try? checked(links, directory: true)) != nil
            ? (try? fm.contentsOfDirectory(atPath: links.path)) ?? [] : []
        let linked = ids.compactMap { name -> Album? in
            guard name.hasSuffix(".json") else { return nil }
            return try? reference(String(name.dropLast(5))).album
        }
        return (linked + snapshots()).sorted { $0.created < $1.created }
    }
    private func snapshots() -> [Album] {
        guard (try? checked(base, directory: true)) != nil,
            (try? checked(albums, directory: true)) != nil,
            let ids = try? fm.contentsOfDirectory(atPath: albums.path)
        else { return [] }
        return ids.compactMap { id -> Album? in
            guard !Album.isLink(id), id != "default", let dir = try? folder(id),
                let info = try? read(Album.self, at: dir.appendingPathComponent(".album.json")),
                info.id == id
            else { return nil }
            return info
        }
    }
    func linkFolder(_ url: URL) throws -> Album {
        var st = stat()
        guard url.isFileURL, lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
            let resolved = realpath(url.path, nil)
        else { throw LibraryError.unsafe }
        defer { free(resolved) }
        let canonical = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        let record = Album(
            id: "link-" + UUID().uuidString, title: String(url.lastPathComponent.prefix(80)), created: Date())
        let ref = try FolderReference(canonical, album: record)
        guard ref.fileID == st.st_ino else { throw LibraryError.unsafe }
        try prepare(pictures)
        try prepare(base)
        try prepare(links)
        for old in sets() where old.isLink {
            if let previous = try? reference(old.id), previous.path == ref.path,
                previous.fileID == ref.fileID, previous.volumeID == ref.volumeID
            {
                return old
            }
        }
        try write(ref, to: referenceURL(record.id))
        return record
    }
    func importSet(
        name: String, photos: [PhotoItem], cancelled: () -> Bool = { false }, progress: (Int) -> Void = { _ in }
    ) throws -> Album {
        guard !photos.isEmpty else { throw LibraryError.empty }
        try prepare(pictures)
        try prepare(base)
        try prepare(albums)
        let item = Album(id: UUID().uuidString, title: String(name.prefix(80)), created: Date())
        let staging = albums.appendingPathComponent("." + item.id, isDirectory: true)
        try prepare(staging)
        defer { if fm.fileExists(atPath: staging.path) { try? fm.removeItem(at: staging) } }
        for (i, photo) in photos.enumerated() {
            if cancelled() { throw LibraryError.cancelled }
            let ext = photo.url.pathExtension.lowercased()
            guard ext.count <= 16, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else {
                throw LibraryError.unsafe
            }
            let dest = staging.appendingPathComponent(String(format: "%08d", i)).appendingPathExtension(ext)
            try Self.copyPhoto(photo.url, to: dest)
            progress(i + 1)
        }
        if cancelled() { throw LibraryError.cancelled }
        try write(item, to: staging.appendingPathComponent(".album.json"))
        try fm.moveItem(at: staging, to: albums.appendingPathComponent(item.id))
        return item
    }
    // A clone is independent of its source. If the volume cannot clone, copy only
    // the file bytes from the already validated descriptor, never a link target.
    private static func copyPhoto(_ source: URL, to target: URL) throws {
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw LibraryError.unsafe }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw LibraryError.unsafe }
        if fclonefileat(fd, AT_FDCWD, target.path, UInt32(CLONE_NOOWNERCOPY)) == 0 {
            guard chmod(target.path, 0o600) == 0 else { throw LibraryError.unsafe }
            return
        }
        let dest = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
        guard dest >= 0 else { throw LibraryError.unsafe }
        defer { close(dest) }
        guard fcopyfile(fd, dest, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
    func apply(_ profile: PlaybackProfile) throws {
        guard profile.valid else { throw LibraryError.invalid }
        let path = try folder(profile.setID)
        guard !PhotoScanner.scanDirectory(path, firstOnly: true).isEmpty else { throw LibraryError.empty }
        try prepare(base)
        try write(profile, to: activeURL)
    }
    func ensureRemovable(_ id: String) throws {
        guard try load()?.setID != id else { throw LibraryError.active }
        if Album.isLink(id) {
            _ = try reference(id)
            return
        }
        guard id != "default", let loaded = try? folder(id),
            loaded.deletingLastPathComponent().standardizedFileURL.path == albums.standardizedFileURL.path,
            sets().contains(where: { $0.id == id })
        else { throw LibraryError.unsafe }
    }
    func trash(_ id: String) throws {
        try ensureRemovable(id)
        if Album.isLink(id) {
            let metadata = try referenceURL(id)
            guard unlink(metadata.path) == 0 else { throw LibraryError.unsafe }
            return
        }
        try fm.trashItem(at: folder(id), resultingItemURL: nil)
    }
}
