import Darwin
import Foundation

enum Quality: String, Codable, CaseIterable { case economy, balanced, full }
struct PlaybackProfile: Codable, Equatable {
    var setID = "default"
    var hold = 7.0
    var glide = 2.4
    var gap = 10.0
    var shuffle = true
    var face = false
    var quality: Quality = .balanced
    var valid: Bool {
        (setID == "default" || Album.isLink(setID) || UUID(uuidString: setID)?.uuidString == setID)
            && (3...20).contains(hold)
            && (1...4.5).contains(glide) && (0...24).contains(gap)
    }
}
struct PreviewRequest: Codable {
    let folder: URL
    let profile: PlaybackProfile
}
struct Album: Codable {
    let id: String
    let title: String
    let created: Date
    static func isLink(_ id: String) -> Bool {
        let key = String(id.dropFirst(5))
        return id.hasPrefix("link-") && UUID(uuidString: key)?.uuidString == key
    }
    var isLink: Bool { Self.isLink(id) }
}

// A reference never contains image data or a transferable permission. Keep it
// separate from snapshots so forgetting one cannot touch the selected directory.
struct FolderReference: Codable {
    let album: Album
    let path: String
    let fileID: UInt64
    let volumeID: String?

    init(_ url: URL, album: Album) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), url.path != "/", !url.path.utf8.contains(0),
            !url.pathComponents.contains(".."), !url.pathComponents.contains(".")
        else { throw LibraryError.unsafe }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw LibraryError.missing }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0 else { throw LibraryError.missing }
        self.album = album
        path = url.path
        fileID = metadata.st_ino
        volumeID = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    func resolve() throws -> URL {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let found = try FolderReference(url, album: album)
        guard found.path == path, found.fileID == fileID, volumeID == found.volumeID else {
            throw LibraryError.missing
        }
        return url
    }
}
enum LibraryError: Error { case invalid, missing, active, empty, unchanged, unsafe, cancelled }

// The screen saver and app can have separate preferences and sandbox containers.
// A profile contains only validated values and an opaque local album identifier.
struct PhotoLibrary {
    let pictures: URL
    static var home: URL {
        if let pw = getpwuid(getuid()), let p = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: p), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
    init(pictures: URL = Self.home.appendingPathComponent("Pictures", isDirectory: true)) {
        let parent = pictures.deletingLastPathComponent()
        if let canonical = realpath(parent.path, nil) {
            defer { free(canonical) }
            self.pictures = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
                .appendingPathComponent(pictures.lastPathComponent, isDirectory: true)
        } else {
            self.pictures = pictures
        }
    }
    var defaultFolder: URL { pictures.appendingPathComponent("TileShift", isDirectory: true) }
    var base: URL { pictures.appendingPathComponent(".TileShift", isDirectory: true) }
    var albums: URL { base.appendingPathComponent("sets", isDirectory: true) }
    var links: URL { base.appendingPathComponent("links", isDirectory: true) }
    func referenceURL(_ id: String) throws -> URL {
        guard Album.isLink(id) else { throw LibraryError.invalid }
        try checked(base, directory: true)
        try checked(links, directory: true)
        return links.appendingPathComponent(id + ".json")
    }
    func reference(_ id: String) throws -> FolderReference {
        let item = try read(FolderReference.self, at: referenceURL(id))
        guard item.album.id == id else { throw LibraryError.invalid }
        return item
    }
    var activeURL: URL { base.appendingPathComponent("active-v1.json") }
    func checked(_ url: URL, directory: Bool) throws {
        var s = stat()
        guard lstat(url.path, &s) == 0,
            (s.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG),
            s.st_uid == getuid()
        else { throw LibraryError.unsafe }
    }
    func folder(_ id: String) throws -> URL {
        if Album.isLink(id) { return try reference(id).resolve() }
        if id == "default" {
            try checked(defaultFolder, directory: true)
            return defaultFolder
        }
        guard UUID(uuidString: id)?.uuidString == id else { throw LibraryError.invalid }
        let dir = albums.appendingPathComponent(id, isDirectory: true)
        for part in [base, albums, dir] { try checked(part, directory: true) }
        return dir
    }
    func read<T: Decodable>(_ type: T.Type, at url: URL) throws -> T {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw LibraryError.missing }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(), s.st_size <= 16384,
            let data = try h.read(upToCount: 16385), data.count <= 16384
        else { throw LibraryError.unsafe }
        return try JSONDecoder().decode(type, from: data)
    }
    func load() throws -> PlaybackProfile? {
        var s = stat()
        if lstat(base.path, &s) != 0 && errno == ENOENT { return nil }
        try checked(base, directory: true)
        if lstat(activeURL.path, &s) != 0 && errno == ENOENT { return nil }
        let profile = try read(PlaybackProfile.self, at: activeURL)
        guard profile.valid else { throw LibraryError.invalid }
        return profile
    }
}
