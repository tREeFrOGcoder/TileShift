import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PhotoItem: Equatable, Hashable {
    let url: URL
    let pixelWidth: Int
    let pixelHeight: Int
    let aspect: Double

    var layoutAspect: Double { min(16.0 / 9.0, max(9.0 / 16.0, aspect)) }
}

enum PhotoScanner {
    /// Static extension whitelist checked before UTType so image discovery never depends on
    /// LaunchServices (lsd) Mach lookups inside restricted sandboxes or headless CI runners.
    private static let knownImageExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "png", "heic", "heif", "avif", "webp",
        "tif", "tiff", "gif", "bmp", "jp2",
        "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw",
    ]

    static func isSupportedImageURL(_ url: URL) -> Bool {
        let ext = url.pathExtension
        guard !ext.isEmpty else { return false }
        if knownImageExtensions.contains(ext.lowercased()) {
            return true
        }
        guard let utType = UTType(filenameExtension: ext) else { return false }
        return utType.conforms(to: .image)
    }

    // Combine concurrent requests for the same folder only while scanning.
    // Subsequent sessions always see current directory contents.
    private static let scanLock = NSLock()
    private static var waiting = [URL: [([PhotoItem]) -> Void]]()
    static func scan(_ directory: URL, completion: @escaping ([PhotoItem]) -> Void) {
        scanLock.lock()
        let running = waiting[directory] != nil
        waiting[directory, default: []].append(completion)
        scanLock.unlock()
        guard !running else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = scanDirectory(directory)
            scanLock.lock()
            let callbacks = waiting.removeValue(forKey: directory) ?? []
            scanLock.unlock()
            DispatchQueue.main.async { callbacks.forEach { $0(result) } }
        }
    }
    /// Examine headers and exclude symlinks, packages, and non-regular files.
    static func scanDirectory(_ directory: URL, firstOnly: Bool = false, cancelled: () -> Bool = { false })
        -> [PhotoItem]
    {
        guard let info = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            info.isDirectory == true, info.isSymbolicLink != true
        else { return [] }
        guard let absolute = realpath(directory.path, nil) else { return [] }
        defer { free(absolute) }
        let resolvedDir = URL(fileURLWithPath: String(cString: absolute), isDirectory: true)
        guard
            let enumerator = FileManager.default.enumerator(
                at: resolvedDir,
                includingPropertiesForKeys: [.isRegularFileKey, .isPackageKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
        else {
            return []
        }

        var items: [PhotoItem] = []
        items.reserveCapacity(256)

        let headerOptions: CFDictionary =
            [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false,
            ] as CFDictionary

        for case let fileURL as URL in enumerator {
            if cancelled() { return [] }
            guard isSupportedImageURL(fileURL),
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true
            else { continue }
            guard let item = autoreleasepool(invoking: { inspectHeader(at: fileURL, options: headerOptions) })
            else { continue }
            items.append(item)
            if firstOnly { return items }
        }
        return items.sorted { $0.url.path < $1.url.path }
    }

    // Use the same descriptor for validation and ImageIO. A link swapped into
    // the path after scanning must not redirect a later decode outside the folder.
    static func openImage(_ url: URL, options: CFDictionary, headerOnly: Bool = false) -> CGImageSource? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { withExtendedLifetime(handle) {} }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
            metadata.st_size > 0
        else { return nil }
        // JPEG dimensions and EXIF normally fit in the prefix. Copy only that
        // prefix during discovery. A long APP segment falls back to full input.
        let size = Int(metadata.st_size)
        let jpeg = ["jpg", "jpeg", "jpe"].contains(url.pathExtension.lowercased())
        if headerOnly && jpeg, let data = try? handle.read(upToCount: 128 * 1024),
            let image = CGImageSourceCreateWithData(data as CFData, options),
            let info = CGImageSourceCopyPropertiesAtIndex(image, 0, options) as? [CFString: Any],
            info[kCGImagePropertyPixelWidth] != nil, info[kCGImagePropertyPixelHeight] != nil
        {
            return image
        }
        // Keep compressed bytes in a bounded, independently releasable allocation.
        // Reading into anonymous memory avoids SIGBUS on files truncated mid-read.
        if size <= 64 * 1024 * 1024,
            let region = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
            region != MAP_FAILED
        {
            let bytes = NSData(bytesNoCopy: region, length: size, deallocator: { p, n in munmap(p, n) })
            var offset = 0
            while offset < size {
                let n = pread(fd, region.advanced(by: offset), size - offset, off_t(offset))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return nil }
                offset += n
            }
            return CGImageSourceCreateWithData(bytes, options)
        }
        let owner = Unmanaged.passRetained(handle)
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0, getBytePointer: nil,
            releaseBytePointer: nil,
            getBytesAtPosition: { raw, buffer, offset, count in
                guard let raw else { return 0 }
                let file = Unmanaged<FileHandle>.fromOpaque(raw).takeUnretainedValue()
                var n = 0
                repeat { n = pread(file.fileDescriptor, buffer, count, offset) } while n < 0 && errno == EINTR
                return max(n, 0)
            },
            releaseInfo: { raw in
                if let raw { Unmanaged<FileHandle>.fromOpaque(raw).release() }
            })
        guard
            let provider = CGDataProvider(
                directInfo: owner.toOpaque(), size: metadata.st_size,
                callbacks: &callbacks)
        else {
            owner.release()
            return nil
        }
        return CGImageSourceCreateWithDataProvider(provider, options)
    }

    static func inspectHeader(at url: URL, options: CFDictionary) -> PhotoItem? {
        guard let src = openImage(url, options: options, headerOnly: true),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, options) as? [CFString: Any],
            var width = props[kCGImagePropertyPixelWidth] as? Int,
            var height = props[kCGImagePropertyPixelHeight] as? Int,
            width >= 64, height >= 64
        else {
            return nil
        }

        // EXIF orientations 5..8 rotate the image by 90/270 degrees.
        if let orientation = props[kCGImagePropertyOrientation] as? Int, orientation >= 5 && orientation <= 8 {
            swap(&width, &height)
        }

        let aspect = Double(width) / Double(height)
        return PhotoItem(url: url, pixelWidth: width, pixelHeight: height, aspect: aspect)
    }
}

/// A bounded queue. A peek never consumes the deck or duplicates a visible URL.
final class PhotoDeck {
    private var queue: [PhotoItem]
    private let shuffleEnabled: Bool
    private var leftInCycle: Int
    let rowCount: Int
    let maxTileAspect: Double
    var totalCount: Int { queue.count }

    init(items: [PhotoItem], shuffle: Bool) {
        queue = shuffle ? items.shuffled() : items
        shuffleEnabled = shuffle
        leftInCycle = items.count
        maxTileAspect = items.contains { $0.aspect < 1 } ? 1.62 : 1.85
        rowCount = items.count < 5 || items.allSatisfy { $0.aspect < 1 } ? 1 : 2
    }

    func peekSequential(count: Int, excluding excluded: Set<URL>) -> [PhotoItem] {
        guard count > 0 else { return [] }
        return Array(queue.lazy.filter { !excluded.contains($0.url) }.prefix(count))
    }

    func consume(_ items: [PhotoItem]) {
        for item in items {
            guard let i = queue.firstIndex(where: { $0.url == item.url }) else { continue }
            queue.append(queue.remove(at: i))
            leftInCycle -= 1
            if leftInCycle == 0 {
                if shuffleEnabled { queue.shuffle() }
                leftInCycle = queue.count
            }
        }
    }
}
