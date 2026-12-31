import AppKit
import QuartzCore
import ScreenSaver

final class StudioPane: NSView {
    override var isFlipped: Bool { true }
    var resize: (() -> Void)?
    override func layout() {
        super.layout()
        resize?()
    }
}

final class Studio: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let source: URL
    let demoURL: URL
    let library: PhotoLibrary
    let installer: Installer
    let testing: Bool
    var zh: Bool
    var profile = PlaybackProfile()
    var current: PlaybackProfile?
    var window: NSWindow!
    let root = StudioPane()
    let panel = StudioPane()
    let stage = NSView()
    var player: ScreenSaverView?
    var infoTimer: Timer?
    var pending: DispatchWorkItem?
    var coverWork: DispatchWorkItem?
    var privateMode = false
    var paused = false
    var suspended = false
    var busy = false
    var immersive = false
    var choices = [String]()
    var importJob: Progress?
    var labels = [NSTextField](), values = [NSTextField](), sliders = [NSSlider]()
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "TileShift")
    let install = NSButton()
    let system = NSButton()
    let language = NSButton()
    let help = NSButton()
    let sourceChoice = NSSegmentedControl()
    let context = NSTextField(labelWithString: "")
    let play = NSButton()
    let advance = NSButton()
    let full = NSButton()
    let stats = NSTextField(labelWithString: "")
    let notice = NSTextField(wrappingLabelWithString: "")
    let albumTitle = NSTextField(labelWithString: "")
    let album = NSPopUpButton()
    let add = NSButton()
    let reveal = NSButton()
    let remove = NSButton()
    let line = NSBox()
    let motion = NSTextField(labelWithString: "")
    let reset = NSButton()
    let qualityTitle = NSTextField(labelWithString: "")
    let quality = NSSegmentedControl()
    let qualityHint = NSTextField(wrappingLabelWithString: "")
    let shuffle = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let face = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let apply = NSButton()
    let status = NSTextField(labelWithString: "")
    let progress = NSProgressIndicator()
    var cancel = NSButton()
    let accent = NSColor(srgbRed: 0.35, green: 0.82, blue: 0.72, alpha: 1)

    init(source: URL, demo: URL, home: URL = PhotoLibrary.home, testing: Bool = false) {
        self.source = source
        self.demoURL = demo
        self.testing = testing
        library = PhotoLibrary(pictures: home.appendingPathComponent("Pictures"))
        installer = Installer(home: home, source: source)
        zh =
            (UserDefaults.standard.string(forKey: "studioLanguage")
                ?? (Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "zh" : "en")) == "zh"
        super.init()
    }
    func t(_ cn: String, _ en: String) -> String { zh ? cn : en }
    func applicationDidFinishLaunching(_ n: Notification) {
        let rect = NSRect(x: 0, y: 0, width: 1120, height: 670)
        window = NSWindow(
            contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
            defer: false)
        window.title = "TileShift"
        window.delegate = self
        window.contentMinSize = CGSize(width: 950, height: 630)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.066, green: 0.078, blue: 0.092, alpha: 1)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        root.frame = rect
        window.contentView = root
        root.wantsLayer = true
        root.layer?.backgroundColor = window.backgroundColor.cgColor
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 20
        panel.layer?.backgroundColor = NSColor(srgbRed: 0.115, green: 0.132, blue: 0.15, alpha: 1).cgColor
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
        stage.wantsLayer = true
        stage.layer?.masksToBounds = true
        stage.layer?.backgroundColor = NSColor.black.cgColor
        icon.image = NSApp.applicationIconImage
        line.boxType = .separator
        for v in [
            icon, title, install, system, language, help, sourceChoice, context, stage, play, advance, full,
            stats, notice, panel, progress, cancel,
        ] as [NSView] { root.addSubview(v) }
        for v in [
            albumTitle, album, add, reveal, remove, line, motion, reset, qualityTitle, quality, qualityHint,
            shuffle, face, apply, status,
        ] as [NSView] { panel.addSubview(v) }
        for (lo, hi) in [(3.0, 20.0), (1.0, 4.5), (0.0, 24.0)] {
            let control = NSSlider(
                value: lo, minValue: lo, maxValue: hi, target: self, action: #selector(adjust))
            control.isContinuous = true
            control.trackFillColor = accent
            sliders.append(control)
            let text = NSTextField(labelWithString: "")
            let val = NSTextField(labelWithString: "")
            labels.append(text)
            values.append(val)
            val.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            val.alignment = .right
            val.textColor = accent
            panel.addSubview(control)
            panel.addSubview(text)
            panel.addSubview(val)
        }
        for (control, action) in [
            (install, #selector(installNow)), (system, #selector(openSettings)),
            (language, #selector(changeLanguage)), (help, #selector(instructions)),
            (play, #selector(togglePlay)), (advance, #selector(nextPhoto)), (full, #selector(toggleFull)),
            (add, #selector(addAlbum)), (reveal, #selector(showFolder)), (remove, #selector(trashAlbum)),
            (reset, #selector(resetOptions)), (apply, #selector(save)), (cancel, #selector(cancelImport)),
        ] {
            control.bezelStyle = .rounded
            control.target = self
            control.action = action
            control.imagePosition = .imageLeading
        }
        for b in [face, shuffle] {
            b.target = self
            b.action = #selector(adjust)
        }
        for seg in [sourceChoice, quality] {
            seg.segmentStyle = .rounded
            seg.trackingMode = .selectOne
            seg.target = self
            seg.selectedSegmentBezelColor = NSColor(srgbRed: 0.10, green: 0.47, blue: 0.43, alpha: 1)
        }
        sourceChoice.segmentCount = 2
        quality.segmentCount = 3
        sourceChoice.action = #selector(selectMode)
        quality.action = #selector(adjust)
        album.target = self
        album.action = #selector(selectAlbum)
        album.lineBreakMode = .byTruncatingMiddle
        album.font = .systemFont(ofSize: 13)
        for b in [install, system, language, help, play, advance, full, add, reveal, remove, reset] {
            b.bezelStyle = .rounded
            b.controlSize = .regular
        }
        title.font = .systemFont(ofSize: 23, weight: .semibold)
        for field in [albumTitle, qualityTitle, motion] {
            field.font = .systemFont(ofSize: 14, weight: .semibold)
        }
        for field in [status, qualityHint, stats, notice, context] {
            field.font = .systemFont(ofSize: 12)
            field.textColor = .secondaryLabelColor
        }
        context.textColor = accent
        context.alignment = .right
        stats.alignment = .right
        status.alignment = .center
        notice.maximumNumberOfLines = 2
        qualityHint.maximumNumberOfLines = 2
        apply.controlSize = .large
        apply.bezelColor = NSColor(srgbRed: 0.08, green: 0.45, blue: 0.39, alpha: 1)
        apply.font = .systemFont(ofSize: 14, weight: .semibold)
        progress.isHidden = true
        cancel.isHidden = true
        progress.isIndeterminate = false
        root.resize = { [weak self] in self?.layout() }
        layout()
        current = try? library.load()
        profile = current ?? PlaybackProfile()
        if current == nil { profile.setID = "" }
        localize()
        refreshControls()
        window.center()
        if !testing {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        rebuild()
        if !testing {
            infoTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.updateStats()
            }
        } else {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [self] _ in self.checkApplication() }
        }
    }

    func layout() {
        let w = root.bounds.width
        let h = root.bounds.height
        for v in root.subviews where v !== stage && v !== progress && v !== cancel { v.isHidden = immersive }
        stage.layer?.cornerRadius = immersive ? 0 : 16
        if immersive {
            stage.frame = root.bounds
            return
        }
        let side: CGFloat = 316
        let x = w - side - 22
        let space = x - 48
        icon.frame = NSRect(x: 19, y: 2, width: 46, height: 46)
        title.frame = NSRect(x: 71, y: 9, width: 208, height: 32)
        install.frame = NSRect(x: w - 512, y: 8, width: 154, height: 32)
        system.frame = NSRect(x: w - 353, y: 8, width: 155, height: 32)
        help.frame = NSRect(x: w - 193, y: 8, width: 89, height: 32)
        language.frame = NSRect(x: w - 98, y: 8, width: 76, height: 32)
        sourceChoice.frame = NSRect(x: 23, y: 65, width: 249, height: 32)
        context.frame = NSRect(x: 278, y: 71, width: space - 255, height: 20)
        let height = h - 222
        stage.frame = NSRect(x: 24, y: 111, width: space, height: height)
        play.frame = NSRect(x: 20, y: h - 100, width: 88, height: 32)
        advance.frame = NSRect(x: 110, y: h - 100, width: 96, height: 32)
        full.frame = NSRect(x: 208, y: h - 100, width: 105, height: 32)
        stats.frame = NSRect(x: 320, y: h - 93, width: space - 299, height: 20)
        notice.frame = NSRect(x: 24, y: h - 57, width: space, height: 43)
        progress.frame = NSRect(x: 24, y: h - 31, width: space - 115, height: 16)
        cancel.frame = NSRect(x: space - 65, y: h - 42, width: 90, height: 30)
        let ph = h - 82
        panel.frame = NSRect(x: x, y: 60, width: side, height: ph)
        let width = side - 40
        albumTitle.frame = NSRect(x: 20, y: 17, width: width, height: 20)
        album.frame = NSRect(x: 16, y: 42, width: width + 8, height: 30)
        add.frame = NSRect(x: 15, y: 75, width: 111, height: 30)
        reveal.frame = NSRect(x: 125, y: 75, width: 97, height: 30)
        remove.frame = NSRect(x: 221, y: 75, width: 80, height: 30)
        line.frame = NSRect(x: 20, y: 115, width: width, height: 1)
        motion.frame = NSRect(x: 20, y: 132, width: 140, height: 22)
        reset.frame = NSRect(x: 194, y: 126, width: 107, height: 30)
        for i in 0..<3 {
            let y = 165 + CGFloat(i) * 36
            labels[i].frame = NSRect(x: 20, y: y, width: 56, height: 20)
            sliders[i].frame = NSRect(x: 80, y: y - 2, width: 153, height: 24)
            values[i].frame = NSRect(x: 235, y: y, width: 61, height: 20)
        }
        qualityTitle.frame = NSRect(x: 20, y: 280, width: width, height: 22)
        quality.frame = NSRect(x: 17, y: 305, width: width + 6, height: 29)
        qualityHint.frame = NSRect(x: 20, y: 340, width: width, height: 36)
        shuffle.frame = NSRect(x: 18, y: 384, width: width, height: 21)
        face.frame = NSRect(x: 18, y: 411, width: width, height: 21)
        status.frame = NSRect(x: 16, y: ph - 86, width: width + 8, height: 21)
        apply.frame = NSRect(x: 13, y: ph - 62, width: width + 14, height: 46)
    }
    func button(_ b: NSButton, _ label: String, _ symbol: String) {
        b.title = label
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    func localize() {
        let menu = NSMenu()
        let appItem = menu.addItem(withTitle: "TileShift", action: nil, keyEquivalent: "")
        let main = NSMenu()
        func command(_ name: String, _ sel: Selector, _ key: String) {
            main.addItem(withTitle: name, action: sel, keyEquivalent: key).target = self
        }
        command(t("使用帮助", "How to use TileShift"), #selector(instructions), "?")
        command(t("在访达中查看备份", "Show backups in Finder"), #selector(openBackups), "")
        command(t("切换演示与图集", "Switch Demo / My Albums"), #selector(switchMode), "d")
        command(t("窗口全屏演示", "Full Screen"), #selector(toggleFull), "f")
        main.addItem(.separator())
        main.addItem(
            withTitle: t("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w")
        main.addItem(
            withTitle: t("退出 TileShift", "Quit TileShift"), action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        appItem.submenu = main
        NSApp.mainMenu = menu
        language.title = t("EN", "中文")
        button(system, t("系统设置", "System Settings"), "gearshape")
        button(help, t("帮助", "Help"), "questionmark.circle")
        sourceChoice.setLabel(t("公开演示", "Demo"), forSegment: 0)
        sourceChoice.setLabel(t("我的图集", "My Albums"), forSegment: 1)
        sourceChoice.setWidth(116, forSegment: 0)
        sourceChoice.setWidth(126, forSegment: 1)
        button(advance, t("下一组", "Next"), "forward.end.fill")
        button(full, t("全屏", "Full Screen"), "arrow.up.left.and.arrow.down.right")
        albumTitle.stringValue = t("照片来源", "Photo source")
        button(add, t("选文件夹", "Choose…"), "folder.badge.plus")
        button(reveal, t("打开", "Finder"), "folder")
        button(remove, t("移除", "Remove"), "minus.circle")
        motion.stringValue = t("播放节奏", "Playback")
        reset.title = t("恢复默认", "Reset")
        for (label, value) in zip(labels, [t("停留", "Hold"), t("滑动", "Glide"), t("间距", "Gap")]) {
            label.stringValue = value
        }
        qualityTitle.stringValue = t("画质与内存", "Image quality")
        for (i, label) in [t("节能", "Eco"), t("均衡", "Balanced"), t("清晰", "Sharp")].enumerated() {
            quality.setLabel(label, forSegment: i)
            quality.setWidth(91, forSegment: i)
        }
        shuffle.title = t("随机播放", "Shuffle")
        face.title = t("优先保留人脸（本机识别）", "Favor faces with on-device Vision")
        cancel.title = t("取消", "Cancel")
        refreshInstall()
    }
}
