import AppKit
import ScreenSaver

extension Studio {
    func refreshControls() {
        sourceChoice.selectedSegment = privateMode ? 1 : 0
        context.stringValue =
            privateMode ? t("仅在本机预览", "Local preview") : t("自绘样图 · 无私人照片", "Original artwork only")
        album.removeAllItems()
        choices = []
        let linked = Album.isLink(profile.setID)
        let selected = !profile.setID.isEmpty
        if privateMode {
            if !selected {
                choices.append("")
                album.addItem(withTitle: t("请选择照片文件夹", "Choose a photo folder"))
            }
            if current?.setID == "default" || profile.setID == "default" {
                choices.append("default")
                album.addItem(withTitle: "Pictures/TileShift" + (current?.setID == "default" ? "  ✓" : ""))
            }
            for set in library.sets() {
                choices.append(set.id)
                let suffix = set.id == current?.setID ? "  ✓" : ""
                // Duplicate names must not merge popup entries.
                let prefix = set.isLink ? t("引用 · ", "Folder · ") : t("快照 · ", "Copy · ")
                let menu = NSMenuItem(title: prefix + set.title + suffix, action: nil, keyEquivalent: "")
                album.menu?.addItem(menu)
            }
            if !choices.contains(profile.setID) {
                choices.append(profile.setID)
                album.menu?.addItem(
                    NSMenuItem(title: t("不可用的图集", "Missing album"), action: nil, keyEquivalent: ""))
            }
            album.selectItem(at: choices.firstIndex(of: profile.setID) ?? 0)
        } else {
            choices = ["demo"]
            album.addItem(withTitle: t("山与海  ·  14 张插画", "Land & Sea  ·  14 illustrations"))
        }
        album.isEnabled = privateMode && !busy
        add.isEnabled = !busy
        remove.isEnabled =
            privateMode && selected && !busy && profile.setID != "default" && profile.setID != current?.setID
        remove.toolTip =
            linked
            ? t("取消引用，原图保留", "Forget this folder without touching its files")
            : t("移除独立快照", "Remove the snapshot")
        reveal.isEnabled = privateMode && selected && !busy
        apply.isEnabled = !busy
        sourceChoice.isEnabled = !busy
        language.isEnabled = !busy
        full.isEnabled = !busy
        install.isEnabled = !busy && !installer.upToDate
        apply.title =
            !selected
            ? t("选择照片文件夹…", "Choose Photo Folder…")
            : (privateMode ? t("应用到屏保", "Apply to Screen Saver") : t("选择我的图集", "Choose My Album"))
        status.stringValue =
            privateMode
            ? (!selected
                ? t("直接读原图 · 包含子文件夹", "Reads originals and subfolders")
                : profile == current
                    ? t("已保存 · 下次启动屏保时读取", "Saved for next start")
                    : t("预览中 · 尚未应用", "Preview only · not applied"))
            : t("演示不会修改屏保", "Demo leaves your screen saver unchanged")
        if !busy {
            notice.stringValue =
                privateMode
                ? (!selected || linked || profile.setID == "default"
                    ? t(
                        "直接读取所选文件夹及子文件夹。下次启动屏保时更新。若系统限制访问，可在屏保选项中授权或另建快照。",
                        "Reads originals and subfolders on each start. If access is restricted, grant it in saver options or choose a snapshot."
                    )
                    : t(
                        "独立快照不会跟随原目录更新。点「打开」可在访达中增减照片。",
                        "A snapshot is independent. Use Finder to change its contents."))
                : t(
                    "公开演示只使用随附的插画。按空格暂停，按 → 切换，按 Esc 退出全屏。",
                    "Demo uses only bundled artwork. Space pauses, → advances and Esc exits full screen.")
            notice.textColor = .secondaryLabelColor
        }
        for (s, n) in zip(sliders, [profile.hold, profile.glide, profile.gap]) { s.doubleValue = n }
        quality.selectedSegment = Quality.allCases.firstIndex(of: profile.quality) ?? 1
        shuffle.state = profile.shuffle ? .on : .off
        face.state = profile.face ? .on : .off
        updateValues()
        updateStats()
    }
    func updateValues() {
        for (i, n) in [profile.hold, profile.glide, profile.gap].enumerated() {
            values[i].stringValue = i == 2 ? "\(Int(n)) pt" : String(format: "%.1f s", n)
        }
        switch profile.quality {
        case .economy:
            qualityHint.stringValue = t(
                "解码尺寸约为均衡的 72%，更省内存。", "72% of the balanced dimensions. Uses less memory.")
        case .balanced:
            qualityHint.stringValue = t(
                "按入场尺寸解码，滑动时可能稍微放大。", "Sizes images for their first tile. A wider tile may scale up slightly.")
        case .full:
            qualityHint.stringValue = t(
                "预留滑动放大的像素，适合高分屏。", "Keeps extra pixels when a tile grows. Uses more memory.")
        }
        button(play, paused ? t("播放", "Play") : t("暂停", "Pause"), paused ? "play.fill" : "pause.fill")
    }
    @objc func changeLanguage() {
        guard !busy else { return }
        zh.toggle()
        if !testing { UserDefaults.standard.set(zh ? "zh" : "en", forKey: "studioLanguage") }
        localize()
        refreshControls()
    }
    @objc func switchMode() {
        guard !busy else { return }
        sourceChoice.selectedSegment = privateMode ? 0 : 1
        selectMode()
    }
    @objc func selectMode() {
        guard !busy else { return }
        privateMode = sourceChoice.selectedSegment == 1
        refreshControls()
        rebuild()
    }
    @objc func selectAlbum() {
        guard privateMode, !busy, choices.indices.contains(album.indexOfSelectedItem) else { return }
        profile.setID = choices[album.indexOfSelectedItem]
        refreshControls()
        rebuild()
    }
    @objc func resetOptions() {
        let id = profile.setID
        profile = PlaybackProfile()
        profile.setID = id
        refreshControls()
        rebuild()
    }
    @objc func adjust() {
        profile.hold = (sliders[0].doubleValue * 10).rounded() / 10
        profile.glide = (sliders[1].doubleValue * 10).rounded() / 10
        profile.gap = sliders[2].doubleValue.rounded()
        profile.quality = Quality.allCases[max(0, quality.selectedSegment)]
        profile.face = face.state == .on
        profile.shuffle = shuffle.state == .on
        updateValues()
        if privateMode { status.stringValue = t("预览中 · 尚未应用", "Preview only · not applied") }
        pending?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.rebuild() }
        pending = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: task)
    }
    func releasePlayer() {
        pending?.cancel()
        pending = nil
        if paused { player?.perform(NSSelectorFromString("setPreviewPaused:"), with: NSNumber(value: false)) }
        player?.stopAnimation()
        player?.removeFromSuperview()
        player = nil
        paused = false
        stage.subviews.forEach { $0.removeFromSuperview() }
        stats.stringValue = ""
    }
    func rebuild() {
        releasePlayer()
        updateValues()
        guard !suspended else { return }
        do {
            let url = privateMode ? try library.folder(profile.setID) : demoURL
            var settings = profile
            if !privateMode { settings.setID = "default" }
            let req = PreviewRequest(folder: url, profile: settings)
            let view = try loadSaverView(bundlePath: source.path, frame: stage.bounds, isPreview: false)
            let selector = NSSelectorFromString("configurePreview:")
            guard view.responds(to: selector) else { throw LibraryError.invalid }
            view.perform(selector, with: try JSONEncoder().encode(req) as NSData)
            view.autoresizingMask = [.width, .height]
            stage.addSubview(view)
            player = view
            view.startAnimation()
            updateStats()
        } catch {
            let text = NSTextField(
                wrappingLabelWithString: profile.setID.isEmpty
                    ? t(
                        "选择照片文件夹即可预览\n默认直接读取原图，包含子文件夹。",
                        "Choose a folder to preview.\nReads originals, including subfolders.")
                    : t(
                        "无法读取图集\n请重新连接磁盘，或重新选择文件夹。",
                        "Folder unavailable.\nReconnect the drive or choose a folder again."))
            text.frame = stage.bounds.insetBy(dx: 25, dy: 0)
            text.alignment = .center
            text.frame.size.height = 60
            text.frame.origin.y = (stage.bounds.height - 60) / 2
            text.autoresizingMask = [.width, .minYMargin, .maxYMargin]
            text.textColor = .secondaryLabelColor
            stage.addSubview(text)
        }
    }
    func metric(_ name: String) -> Int {
        guard let player, player.responds(to: NSSelectorFromString(name)) else { return 0 }
        return player.value(forKey: name) as? Int ?? 0
    }
    func updateStats() {
        guard !suspended else { return }
        let n = metric("loadedPhotoCount")
        let size = Double(metric("imageBufferBytes")) / 1_048_576
        let s = String(format: "%.1f MiB", size)
        let text = n > 0 ? (zh ? "\(n) 张  ·  图像缓存 \(s)" : "\(n) photos  ·  \(s) buffers") : ""
        if stats.stringValue != text { stats.stringValue = text }
        stats.toolTip = t(
            "只计算当前预览图像的缓冲估算，包含预取。整个进程的占用更高。",
            "Image buffer estimate for this preview, including prefetch. Total process memory is higher.")
    }
    @objc func togglePlay() {
        guard let player else { return }
        paused.toggle()
        player.perform(NSSelectorFromString("setPreviewPaused:"), with: NSNumber(value: paused))
        updateValues()
    }
    @objc func nextPhoto() {
        if paused { togglePlay() }
        player?.perform(NSSelectorFromString("forceAdvanceTransitionForTesting"))
    }
    @objc func toggleFull() {
        guard !busy else { return }
        window.toggleFullScreen(nil)
    }
    func windowWillEnterFullScreen(_ n: Notification) {
        immersive = true
        layout()
    }
    func windowDidExitFullScreen(_ n: Notification) {
        immersive = false
        layout()
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        immersive = false
        layout()
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        coverWork?.cancel()
        guard window != nil else { return }
        if window.occlusionState.contains(.visible) {
            if suspended && !window.isMiniaturized {
                suspended = false
                rebuild()
            }
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.window.occlusionState.contains(.visible), !self.suspended else { return }
            self.suspended = true
            self.releasePlayer()
        }
        coverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
    func windowDidMiniaturize(_ note: Notification) {
        suspended = true
        releasePlayer()
    }
    func windowDidDeminiaturize(_ note: Notification) {
        suspended = false
        rebuild()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if busy {
            cancelImport()
            return .terminateCancel
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ note: Notification) {
        infoTimer?.invalidate()
        coverWork?.cancel()
        releasePlayer()
    }
}
