import Foundation
import ScreenSaver

struct ResolvedPhotoFolder {
    let url: URL
    let sourceLabel: String
    let stopAccess: () -> Void
}

final class TileShiftConfig {
    static let moduleName = "io.github.tileshift.saver"
    static let didChangeNotification = Notification.Name("TileShiftConfigDidChange")

    private enum Keys {
        static let folderBookmarkData = "folderBookmarkData"
        static let selectedFolderPath = "selectedFolderPath"
        static let linkedGrant = "linkedFolderGrant"
        static let holdDuration = "holdDuration"
        static let transitionDuration = "transitionDuration"
        static let tileGap = "tileGap"
        static let shufflePhotos = "shufflePhotos"
        static let enableFaceFraming = "enableFaceFraming"
    }

    private let defaults: UserDefaults

    private let library: PhotoLibrary
    private let ignoreDisk: Bool
    private var profile: PlaybackProfile?
    private var failed = false
    var preview: PreviewRequest?
    var managed: Bool { profile != nil || failed }
    var linkedID: String? {
        guard let id = profile?.setID, Album.isLink(id) else { return nil }
        return id
    }
    var quality: Quality { preview?.profile.quality ?? profile?.quality ?? .balanced }
    func refresh() {
        failed = false
        profile = nil
        guard preview == nil, !ignoreDisk else { return }
        do { profile = try library.load() } catch { failed = true }
    }

    init(library: PhotoLibrary? = nil) {
        self.library = library ?? PhotoLibrary()
        self.ignoreDisk =
            library == nil && (getenv("TILESHIFT_TEST_MODE") != nil || getenv("TILESHIFT_PHOTO_DIR") != nil)
        if getenv("TILESHIFT_TEST_MODE") != nil {
            self.defaults = UserDefaults(suiteName: "io.github.tileshift.test." + UUID().uuidString)!
        } else if Bundle.main.bundleIdentifier == "io.github.tileshift.preview"
            || Bundle.main.executableURL?.lastPathComponent == "TileShiftHost"
        {
            self.defaults = UserDefaults(suiteName: "io.github.tileshift.preview")!
        } else {
            self.defaults = ScreenSaverDefaults(forModuleWithName: Self.moduleName) ?? UserDefaults.standard
        }
        self.defaults.register(defaults: [
            Keys.holdDuration: 7.0,
            Keys.transitionDuration: 2.4,
            Keys.tileGap: 10.0,
            Keys.shufflePhotos: true,
            Keys.enableFaceFraming: false,
        ])
        refresh()
    }

    private var folderBookmarkData: Data? { defaults.data(forKey: Keys.folderBookmarkData) }
    var selectedFolderPath: String? { defaults.string(forKey: Keys.selectedFolderPath) }

    var holdDuration: Double {
        get {
            preview?.profile.hold ?? profile?.hold
                ?? min(max(defaults.double(forKey: Keys.holdDuration), 3.0), 20.0)
        }
        set {
            defaults.set(min(max(newValue, 3.0), 20.0), forKey: Keys.holdDuration)
            defaults.synchronize()
        }
    }

    var transitionDuration: Double {
        get {
            preview?.profile.glide ?? profile?.glide
                ?? min(max(defaults.double(forKey: Keys.transitionDuration), 1.0), 4.5)
        }
        set {
            defaults.set(min(max(newValue, 1.0), 4.5), forKey: Keys.transitionDuration)
            defaults.synchronize()
        }
    }

    var tileGap: Double {
        get {
            preview?.profile.gap ?? profile?.gap ?? min(max(defaults.double(forKey: Keys.tileGap), 0.0), 24.0)
        }
        set {
            defaults.set(min(max(newValue, 0.0), 24.0), forKey: Keys.tileGap)
            defaults.synchronize()
        }
    }

    var shufflePhotos: Bool {
        get { preview?.profile.shuffle ?? profile?.shuffle ?? defaults.bool(forKey: Keys.shufflePhotos) }
        set {
            defaults.set(newValue, forKey: Keys.shufflePhotos)
            defaults.synchronize()
        }
    }

    /// Face detection is OFF by default to eliminate unnecessary Vision/CPU overhead.
    var enableFaceFraming: Bool {
        get { preview?.profile.face ?? profile?.face ?? defaults.bool(forKey: Keys.enableFaceFraming) }
        set {
            defaults.set(newValue, forKey: Keys.enableFaceFraming)
            defaults.synchronize()
        }
    }

    func saveUserSelectedFolder(_ url: URL) throws {
        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(bookmark, forKey: Keys.folderBookmarkData)
        defaults.set(url.path, forKey: Keys.selectedFolderPath)
        defaults.synchronize()
    }

    func clearSelectedFolder() {
        defaults.removeObject(forKey: Keys.folderBookmarkData)
        defaults.removeObject(forKey: Keys.selectedFolderPath)
        defaults.synchronize()
    }

    // Optional authorization is created and consumed by the saver host itself.
    // Studio's signing identity and sandbox are independent of the system host.
    func validateLinkedFolder(_ url: URL) throws {
        guard let id = linkedID, try library.load()?.setID == id,
            let real = realpath(url.path, nil)
        else { throw LibraryError.invalid }
        defer { free(real) }
        guard try library.folder(id).path == String(cString: real) else { throw LibraryError.invalid }
    }

    func authorizeLinkedFolder(_ url: URL) throws {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        try validateLinkedFolder(url)
        guard let id = linkedID else { throw LibraryError.invalid }
        let data = try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(["id": id, "bookmark": data], forKey: Keys.linkedGrant)
        defaults.synchronize()
    }

    func clearGrant() {
        defaults.removeObject(forKey: Keys.linkedGrant)
        defaults.synchronize()
    }

    // Freeze the selection on the UI thread before a background scan.
    func folderResolver() -> () -> ResolvedPhotoFolder {
        let selection = profile
        let invalid = failed
        let request = preview
        return { [self] in resolvePhotoDirectory(profile: selection, failed: invalid, preview: request) }
    }
    func resolvePhotoDirectory() -> ResolvedPhotoFolder { folderResolver()() }
    private func resolvePhotoDirectory(profile: PlaybackProfile?, failed: Bool, preview: PreviewRequest?)
        -> ResolvedPhotoFolder
    {
        let missing = ResolvedPhotoFolder(
            url: URL(fileURLWithPath: "/dev/null"), sourceLabel: "Unavailable", stopAccess: {})
        if let preview {
            return ResolvedPhotoFolder(url: preview.folder, sourceLabel: "Preview", stopAccess: {})
        }
        if failed { return missing }
        if let profile {
            if Album.isLink(profile.setID),
                let grant = defaults.dictionary(forKey: Keys.linkedGrant),
                grant["id"] as? String == profile.setID, let bookmark = grant["bookmark"] as? Data
            {
                var stale = false
                if let scoped = try? URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withSecurityScope, .withoutUI, .withoutMounting],
                    relativeTo: nil, bookmarkDataIsStale: &stale),
                    scoped.startAccessingSecurityScopedResource()
                {
                    if let folder = try? library.folder(profile.setID),
                        scoped.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path
                    {
                        return ResolvedPhotoFolder(
                            url: folder, sourceLabel: "Authorized",
                            stopAccess: { scoped.stopAccessingSecurityScopedResource() })
                    }
                    scoped.stopAccessingSecurityScopedResource()
                }
            }
            guard let folder = try? library.folder(profile.setID) else { return missing }
            return ResolvedPhotoFolder(url: folder, sourceLabel: "TileShift", stopAccess: {})
        }
        // A missing explicit source stays missing. Never search other photo folders.
        if let raw = getenv("TILESHIFT_PHOTO_DIR") {
            let path = String(cString: raw)
            let url = URL(fileURLWithPath: path.isEmpty ? "/dev/null" : path, isDirectory: true)
            return ResolvedPhotoFolder(url: url, sourceLabel: "Test folder", stopAccess: {})
        }
        if let data = folderBookmarkData {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale)
            {
                let started = url.startAccessingSecurityScopedResource()
                return ResolvedPhotoFolder(
                    url: url, sourceLabel: "Selected folder",
                    stopAccess: {
                        if started { url.stopAccessingSecurityScopedResource() }
                    })
            }
            return ResolvedPhotoFolder(
                url: URL(fileURLWithPath: "/dev/null"), sourceLabel: "Unavailable", stopAccess: {})
        }
        if let path = selectedFolderPath, !path.isEmpty {
            return ResolvedPhotoFolder(
                url: URL(fileURLWithPath: path, isDirectory: true), sourceLabel: "Selected folder",
                stopAccess: {})
        }
        return missing
    }
}
