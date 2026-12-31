import AppKit
import Foundation

struct Installer {
    let home: URL
    let source: URL
    let fm = FileManager.default
    var savers: URL { home.appendingPathComponent("Library/Screen Savers") }
    var destination: URL { savers.appendingPathComponent("TileShift.saver") }
    var backups: URL { home.appendingPathComponent("Library/Application Support/TileShift/Backups") }
    var installed: Bool { fm.fileExists(atPath: destination.path) }
    var upToDate: Bool {
        let rel = "Contents/MacOS/TileShift"
        return installed
            && fm.contentsEqual(
                atPath: source.appendingPathComponent(rel).path,
                andPath: destination.appendingPathComponent(rel).path)
    }
    func verify(_ url: URL) throws {
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        t.arguments = ["--verify", "--deep", "--strict", "--all-architectures", url.path]
        try t.run()
        t.waitUntilExit()
        guard t.terminationStatus == 0 else { throw LibraryError.unsafe }
    }
    func install() throws {
        try verify(source)
        try fm.createDirectory(at: savers, withIntermediateDirectories: true)
        if let attrs = try? fm.attributesOfItem(atPath: destination.path) {
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw LibraryError.unsafe }
        }
        let staging = savers.appendingPathComponent(".stage-" + UUID().uuidString)
        try fm.createDirectory(
            at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let staged = staging.appendingPathComponent("TileShift.saver")
        try fm.copyItem(at: source, to: staged)
        try verify(staged)
        let parent = backups.appendingPathComponent(UUID().uuidString)
        let old = parent.appendingPathComponent("TileShift.saver")
        if installed {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try fm.moveItem(at: destination, to: old)
        }
        do { try fm.moveItem(at: staged, to: destination) } catch {
            if fm.fileExists(atPath: old.path) && !installed { try fm.moveItem(at: old, to: destination) }
            throw error
        }
    }
}
