import AppKit

extension Studio {
    func say(_ text: String, error: Bool = false) {
        notice.stringValue = text
        notice.textColor = error ? .systemOrange : accent
    }
    func confirm(_ title: String, _ body: String, _ ok: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: t("取消", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
    func setBusy(_ active: Bool) {
        busy = active
        refreshControls()
        cancel.isHidden = !active || importJob == nil
        progress.isHidden = cancel.isHidden
        [reset, shuffle, face].forEach { $0.isEnabled = !active }
        sliders.forEach { $0.isEnabled = !active }
        quality.isEnabled = !active
    }
    @objc func save() {
        guard !busy else { return }
        if profile.setID.isEmpty {
            addAlbum()
            return
        }
        if !privateMode {
            switchMode()
            return
        }
        guard metric("activeTileCount") > 0, pending == nil else {
            say(t("请等待预览加载，或先选择可用的照片目录。", "Wait for the preview or choose a readable folder."), error: true)
            return
        }
        if !installer.upToDate {
            installNow()
            guard installer.upToDate else { return }
        }
        let desired = profile
        setBusy(true)
        say(t("正在检查图集并保存…", "Checking and saving…"))
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result = Result { try library.apply(desired) }
            DispatchQueue.main.async { [self] in
                if case .success = result { current = desired }
                setBusy(false)
                switch result {
                case .success:
                    say(
                        t(
                            "已保存。下次启动 TileShift 屏保时生效，可以退出本应用。首次使用请在系统设置中选择 TileShift。",
                            "Saved for the next session. You can quit this app. Select TileShift once in System Settings."
                        ))
                case .failure:
                    say(
                        t(
                            "未应用。请检查所选文件夹和“图片”目录的权限。",
                            "Nothing applied. Check access to the selected folder and Pictures."), error: true)
                }
            }
        }
    }
    @objc func addAlbum() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.title = t("选择一个照片文件夹", "Choose a photo folder")
        panel.prompt = t("选择", "Choose")
        panel.message = t(
            "默认直接读取原图，包含所有可读子文件夹。选择后会显示预览，点「应用到屏保」才会生效。",
            "Reads originals in place, including subfolders. Choosing a folder shows a private preview. Apply when ready."
        )
        let copy = NSButton(
            checkboxWithTitle: t(
                "创建独立快照（可选，不跟随原目录变化）",
                "Create an independent snapshot (optional, no live updates)"), target: nil, action: nil)
        copy.state = .off
        copy.sizeToFit()
        panel.accessoryView = copy
        panel.isAccessoryViewDisclosed = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.importFolder(url, snapshot: copy.state == .on)
        }
    }
    func importFolder(_ url: URL, snapshot: Bool = false) {
        let job = Progress(totalUnitCount: 1)
        importJob = job
        setBusy(true)
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        say(t("正在读取文件头…", "Reading image headers…"))
        let permitted = url.startAccessingSecurityScopedResource()
        func finish() {
            if permitted { url.stopAccessingSecurityScopedResource() }
            importJob = nil
            progress.stopAnimation(nil)
            setBusy(false)
        }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let photos = PhotoScanner.scanDirectory(url, firstOnly: !snapshot, cancelled: { job.isCancelled })
            if !snapshot {
                let result = Result { () -> Album in
                    guard !photos.isEmpty, !job.isCancelled else { throw LibraryError.empty }
                    return try library.linkFolder(url)
                }
                DispatchQueue.main.async { [self] in
                    finish()
                    switch result {
                    case .success(let item):
                        privateMode = true
                        profile.setID = item.id
                        refreshControls()
                        rebuild()
                        say(
                            t(
                                "已引用原文件夹，未复制照片。请确认子文件夹也适合展示，再点「应用到屏保」。",
                                "Linked in place. Review the preview and subfolders before clicking Apply."))
                    case .failure:
                        if !job.isCancelled {
                            say(
                                t(
                                    "没有可读取的照片。请检查文件夹和“图片”目录权限。",
                                    "No accessible photos. Check folder and Pictures permissions."), error: true
                            )
                        }
                    }
                }
                return
            }
            let total = photos.reduce(Int64(0)) {
                $0 + Int64((try? $1.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            let size = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            DispatchQueue.main.async { [self] in
                guard !job.isCancelled else {
                    finish()
                    return
                }
                guard !photos.isEmpty else {
                    finish()
                    say(t("未找到可读取的照片。", "No readable photos found."), error: true)
                    return
                }
                let body = t(
                    "包含子文件夹，原文件共 \(size)。优先 APFS 克隆，无法克隆时会复制。快照保存在本机的“图片”目录，不跟随原目录变化。导入后预览，点应用才会换屏保。",
                    "Including subfolders, \(size) of source files. Uses APFS clones where available, otherwise copies files. A local snapshot in Pictures does not follow later source changes. Review it before applying."
                )
                guard
                    confirm(
                        t("导入 \(photos.count) 张照片？", "Import \(photos.count) photos?"), body, t("导入", "Import"))
                else {
                    finish()
                    return
                }
                progress.stopAnimation(nil)
                progress.isIndeterminate = false
                progress.minValue = 0
                progress.maxValue = Double(photos.count)
                progress.doubleValue = 0
                say(t("正在建立本地图集…", "Creating local album…"))
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    let result = Result {
                        try library.importSet(
                            name: url.lastPathComponent, photos: photos, cancelled: { job.isCancelled },
                            progress: { n in
                                if n % 5 == 0 || n == photos.count {
                                    DispatchQueue.main.async { [self] in progress.doubleValue = Double(n) }
                                }
                            })
                    }
                    DispatchQueue.main.async { [self] in
                        finish()
                        if case .success(let item) = result {
                            privateMode = true
                            profile.setID = item.id
                            refreshControls()
                            rebuild()
                            say(
                                t(
                                    "已导入 \(photos.count) 张。确认预览后，点「应用到屏保」。",
                                    "Imported \(photos.count) photos. Review the preview, then click Apply."))
                        } else {
                            say(
                                job.isCancelled
                                    ? t("已取消导入。", "Import cancelled.")
                                    : t(
                                        "导入失败，原图未改动。请检查可用磁盘空间和读取权限。",
                                        "Import failed. Check storage and permissions. Originals are unchanged."
                                    ), error: true)
                        }
                    }
                }
            }
        }
    }
    @objc func cancelImport() { importJob?.cancel() }
    @objc func showFolder() {
        guard privateMode else { return }
        do {
            NSWorkspace.shared.open(try library.folder(profile.setID))
        } catch { say(t("无法打开此目录。", "Could not open folder."), error: true) }
    }
    @objc func trashAlbum() {
        guard privateMode, !busy else { return }
        do {
            try library.ensureRemovable(profile.setID)
            let linked = Album.isLink(profile.setID)
            guard
                linked
                    ? confirm(
                        t("取消此文件夹的引用？", "Forget this folder?"),
                        t(
                            "只移除 TileShift 中的记录，原文件夹和照片都会保留。",
                            "Only the saved reference is removed. All original files stay in place."),
                        t("取消引用", "Forget"))
                    : confirm(
                        t("移到废纸篓？", "Move album to Trash?"),
                        t(
                            "仅移除这个图集的本地快照，包括你在其中添加的文件。导入来源不受影响。",
                            "Moves this local snapshot, including files added to it, to Trash. The original import folder stays intact."
                        ), t("移到废纸篓", "Move to Trash"))
            else { return }
            releasePlayer()
            try library.trash(profile.setID)
            profile.setID = current?.setID ?? ""
            refreshControls()
            rebuild()
        } catch {
            rebuild()
            say(t("无法移除。请先切换并应用其他图集。", "Apply another album before removing this one."), error: true)
        }
    }

    func refreshInstall() {
        if installer.upToDate {
            button(install, t("屏保已安装", "Installed"), "checkmark.circle")
            install.isEnabled = false
        } else {
            button(
                install, installer.installed ? t("更新屏保", "Update Saver") : t("安装屏保", "Install Saver"),
                "arrow.down.circle")
            install.isEnabled = !busy
        }
    }
    @objc func installNow() {
        guard !busy, !installer.upToDate else { return }
        guard
            confirm(
                t("安装 TileShift 屏保？", "Install TileShift?"),
                t(
                    "只安装到当前用户。已有版本会自动备份。不修改系统的锁屏时间或壁纸。",
                    "Installs for this user and backs up any previous version. Leaves wallpaper and lock timing untouched."
                ), t("安装", "Install"))
        else { return }
        do {
            try installer.install()
            refreshInstall()
            say(
                t(
                    "已安装。请在系统设置的屏幕保护程序中选 TileShift。",
                    "Installed. Choose TileShift as your screen saver in System Settings."))
        } catch {
            say(t("安装失败，请检查文件权限与签名。", "Installation failed. Check permissions and signing."), error: true)
        }
    }
    @objc func openSettings() {
        if !NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!)
        {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        }
        say(
            t(
                "在墙纸或屏幕保护程序中选 TileShift。空闲时长在「锁定屏幕」里调整。",
                "Choose TileShift under Wallpaper or Screen Saver. Adjust the idle time in Lock Screen."))
    }
    @objc func openBackups() {
        if !NSWorkspace.shared.open(installer.backups) { say(t("还没有旧版备份。", "No previous version saved.")) }
    }
    @objc func instructions() {
        let alert = NSAlert()
        alert.messageText = t("使用 TileShift", "Using TileShift")
        alert.informativeText = t(
            """
            1. 公开演示只用自绘图。按 ⌘D 切换图集，按 ⌘F 全屏。
            2. 点「选文件夹」直接引用原图。屏保每次启动会读取子文件夹。受限目录可在系统的屏保选项里再次授权，或选文件夹时勾选「创建独立快照」。
            3. 调好效果，点「应用到屏保」。在系统设置中选择 TileShift。之后可以关闭应用，无需设置登录项。调整闲置时间请到「锁定屏幕」。
            4. 更新时旧插件会备份。在 TileShift 菜单查看备份。卸载前先切换到系统其他屏保，再移出 ~/Library/Screen Savers/TileShift.saver。图集单独保留。
            """,
            """
            1. Demo uses artwork only. ⌘D switches modes. ⌘F enters full screen.
            2. Choose a folder to read originals and subfolders on every start. If access is limited, authorize it in saver options or select the optional snapshot checkbox.
            3. Apply the preview, select TileShift in System Settings once, and quit this app. No login item is needed. Adjust idle time under Lock Screen.
            4. The TileShift menu reveals previous versions. To uninstall, select a different screen saver and move ~/Library/Screen Savers/TileShift.saver out of its folder. Your albums are kept.
            """)
        alert.beginSheetModal(for: window)
    }
}
