import AppKit

extension Studio {
    func checkApplication() {
        guard testing, installer.home.lastPathComponent.hasPrefix("studio-test-"),
            installer.home.deletingLastPathComponent().standardizedFileURL.path
                == FileManager.default.temporaryDirectory.standardizedFileURL.path
        else { exit(2) }
        var failures = [String]()
        func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
        func wait(_ test: () -> Bool) {
            let end = CACurrentMediaTime() + 5
            while !test() && CACurrentMediaTime() < end { CFRunLoopRunInMode(.defaultMode, 0.02, false) }
        }
        do {
            wait { metric("activeTileCount") > 0 }
            check(
                metric("loadedPhotoCount") == 14 && !privateMode && choices.count == 1, "not private demo first"
            )
            check(stage.bounds.width > 520 && stage.bounds.height > 350, "preview size")
            check(!apply.frame.intersects(status.frame), "status occluded")
            if let dest = ProcessInfo.processInfo.environment["TILESHIFT_STUDIO_PROOF"],
                metric("loadedPhotoCount") == 14, !privateMode
            {
                func export(_ suffix: String) throws {
                    let original = zh
                    zh = suffix == "zh"
                    localize()
                    refreshControls()
                    root.layoutSubtreeIfNeeded()
                    if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                        root.cacheDisplay(in: root.bounds, to: rep)
                        let url = URL(fileURLWithPath: dest + "-" + suffix + ".png")
                        try rep.representation(using: .png, properties: [:])?.write(
                            to: url, options: .withoutOverwriting)
                    }
                    zh = original
                }
                try export("zh")
                try export("en")
                localize()
                refreshControls()
            }
            togglePlay()
            check(player?.layer?.speed == 0, "pause")
            togglePlay()
            check(player?.layer?.speed == 1, "resume")
            for _ in 0..<2 {
                changeLanguage()
                window.layoutIfNeeded()
                check(
                    install.frame.minX > title.frame.maxX && panel.bounds.contains(apply.frame), "panel bounds")
                check(!shuffle.frame.intersects(face.frame), "toggles overlap")
            }
            let version = try PhotoLibrary(pictures: library.pictures).load()
            check(version == nil, "preview should not apply settings")
            check(profile.setID.isEmpty, "fresh app silently selected a private folder")
            try installer.install()
            check(installer.upToDate, "install into fixture home")
            let photos = PhotoScanner.scanDirectory(demoURL)
            let fixture = installer.home.appendingPathComponent("Originals")
            let inner = fixture.appendingPathComponent("a/b")
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: photos[0].url, to: inner.appendingPathComponent("fixture.jpg"))
            switchMode()
            check(privateMode && player == nil && !remove.isEnabled && !reveal.isEnabled, "empty selection")
            importFolder(fixture)
            wait { !busy && metric("activeTileCount") > 0 }
            let linked = profile.setID
            check(Album.isLink(linked) && metric("loadedPhotoCount") == 1 && remove.isEnabled, "default link")
            check(!FileManager.default.fileExists(atPath: library.albums.path), "default created snapshot")
            let unsaved = try library.load()
            check(unsaved == nil, "preview linked folder silently applied")
            save()
            wait { !busy }
            let linkedSaved = try library.load()
            check(linkedSaved?.setID == linked && !remove.isEnabled, "link did not persist")
            switchMode()
            let imported = try library.importSet(name: "Private fixture", photos: Array(photos.prefix(8)))
            profile.setID = imported.id
            switchMode()
            wait { metric("activeTileCount") > 0 }
            check(privateMode && metric("loadedPhotoCount") == 8, "selection")
            save()
            wait { !busy }
            let loaded = try PhotoLibrary(pictures: library.pictures).load()
            check(loaded?.setID == imported.id && !remove.isEnabled, "apply and reopen")
            switchMode()
            wait { metric("activeTileCount") > 0 }
            check(album.numberOfItems == 1 && metric("loadedPhotoCount") == 14, "switch back to demo")
            let saved = try library.load()
            check(saved == loaded, "demo changed profile")
            windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
            check(player == nil, "minimized view")
            windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification))
            wait { metric("activeTileCount") > 0 }
            check(metric("loadedPhotoCount") == 14, "restore demo")
            windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification))
            let until = CACurrentMediaTime() + 1.35
            wait { CACurrentMediaTime() >= until }
            check(player == nil, "covered window retains preview")
        } catch { failures.append("App test error \(error)") }
        releasePlayer()
        try? FileManager.default.removeItem(at: installer.home)
        print(
            failures.isEmpty
                ? "App controls, demo isolation, install, album and saved selection passed"
                : failures.joined(separator: " | "))
        exit(failures.isEmpty ? 0 : 1)
    }
}
