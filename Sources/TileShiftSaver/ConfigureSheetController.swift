import AppKit
import Foundation

@objc(TSConfigureSheetController)
final class ConfigureSheetController: NSObject {
    private let config: TileShiftConfig

    private lazy var sheetWindow: NSPanel = buildWindow()
    private lazy var grantPanel = buildGrantPanel()
    private let grantStatus = NSTextField(wrappingLabelWithString: "")
    private var zh: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") == true }

    private var folderLabel: NSTextField!
    private var photoCountLabel: NSTextField!
    private var holdSlider: NSSlider!
    private var holdValueLabel: NSTextField!
    private var transitionSlider: NSSlider!
    private var transitionValueLabel: NSTextField!
    private var gapSlider: NSSlider!
    private var gapValueLabel: NSTextField!
    private var shuffleCheckbox: NSButton!
    private var faceFramingCheckbox: NSButton!

    private var pendingFolderURL: URL?
    private var didResetFolder = false

    init(config: TileShiftConfig) {
        self.config = config
        super.init()
    }

    var window: NSWindow {
        if config.linkedID != nil {
            let panel = grantPanel
            grantStatus.stringValue =
                zh
                ? "如果屏保读不到照片，请在这里重新选择同一个文件夹。播放和图集设置可在 TileShift 应用内更改。"
                : "If the saver cannot read your photos, choose the same folder here to grant read access. Change playback and sources in TileShift."
            return panel
        }
        let panel = sheetWindow
        refreshUI()
        return panel
    }

    private func buildGrantPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 170),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = zh ? "TileShift 文件夹权限" : "TileShift Folder Access"
        grantStatus.frame = NSRect(x: 22, y: 67, width: 476, height: 78)
        panel.contentView?.addSubview(grantStatus)
        let grant = NSButton(
            title: zh ? "授权文件夹…" : "Grant Access…", target: self, action: #selector(grantAccess))
        let forget = NSButton(
            title: zh ? "清除授权记录" : "Forget Grant", target: self, action: #selector(clearGrant))
        let done = NSButton(title: zh ? "完成" : "Done", target: self, action: #selector(finishGrant))
        done.keyEquivalent = "\r"
        let controls = NSStackView(views: [grant, forget, NSView(), done])
        controls.frame = NSRect(x: 16, y: 16, width: 488, height: 36)
        panel.contentView?.addSubview(controls)
        return panel
    }
    @objc private func grantAccess() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.beginSheetModal(for: grantPanel) { [weak self] result in
            guard let self, result == .OK, let url = picker.url else { return }
            do {
                try self.config.authorizeLinkedFolder(url)
                self.grantStatus.stringValue = self.zh ? "已保存只读授权。" : "Read-only bookmark saved."
                NotificationCenter.default.post(name: TileShiftConfig.didChangeNotification, object: nil)
            } catch {
                self.grantStatus.stringValue =
                    self.zh
                    ? "请选择已应用的原文件夹。授权受限时，可在 TileShift 中选择独立快照。"
                    : "Choose the original folder applied in TileShift. If access is restricted, try a snapshot in the app."
            }
        }
    }
    @objc private func clearGrant() {
        config.clearGrant()
        grantStatus.stringValue = zh ? "已清除屏保授权记录。" : "Saved bookmark removed."
        NotificationCenter.default.post(name: TileShiftConfig.didChangeNotification, object: nil)
    }
    @objc private func finishGrant() {
        if let parent = grantPanel.sheetParent { parent.endSheet(grantPanel) } else { grantPanel.orderOut(nil) }
    }

    private func buildWindow() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "TileShift Settings"
        panel.isFloatingPanel = false

        let root = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        root.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = root

        let titleLabel = makeLabel("TileShift", font: .boldSystemFont(ofSize: 16))
        let subtitleLabel = makeLabel(
            "Only the folder you select and its subfolders are used.",
            font: .systemFont(ofSize: 11),
            color: .secondaryLabelColor
        )

        let folderTitle = makeLabel("Photo Folder:", font: .systemFont(ofSize: 13, weight: .medium))
        folderLabel = makeLabel("", font: .systemFont(ofSize: 12), color: .labelColor)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        photoCountLabel = makeLabel("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)

        let chooseButton = NSButton(
            title: "Choose Folder…", target: self, action: #selector(chooseFolderClicked))
        let autoButton = NSButton(title: "Clear Selection", target: self, action: #selector(resetFolderClicked))
        let folderButtonStack = NSStackView(views: [chooseButton, autoButton])
        folderButtonStack.orientation = .horizontal
        folderButtonStack.spacing = 8

        let holdRow = makeSliderRow(
            title: "Hold Interval:",
            minValue: 3.0,
            maxValue: 20.0,
            action: #selector(sliderChanged),
            sliderOut: &holdSlider,
            valueLabelOut: &holdValueLabel
        )
        let transitionRow = makeSliderRow(
            title: "Glide Duration:",
            minValue: 1.0,
            maxValue: 4.5,
            action: #selector(sliderChanged),
            sliderOut: &transitionSlider,
            valueLabelOut: &transitionValueLabel
        )
        let gapRow = makeSliderRow(
            title: "Photo Gap:",
            minValue: 0.0,
            maxValue: 24.0,
            action: #selector(sliderChanged),
            sliderOut: &gapSlider,
            valueLabelOut: &gapValueLabel
        )

        shuffleCheckbox = NSButton(checkboxWithTitle: "Shuffle photos", target: nil, action: nil)
        faceFramingCheckbox = NSButton(
            checkboxWithTitle: "Favor faces when cropping (on-device Vision)",
            target: nil,
            action: nil
        )

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancelButton.keyEquivalent = "\u{1b}"
        let okButton = NSButton(title: "OK", target: self, action: #selector(okClicked))
        okButton.keyEquivalent = "\r"

        let actionRow = NSStackView(views: [NSView(), cancelButton, okButton])
        actionRow.orientation = .horizontal
        actionRow.spacing = 10

        let stack = NSStackView(views: [
            titleLabel,
            subtitleLabel,
            makeSeparator(),
            folderTitle,
            folderLabel,
            photoCountLabel,
            folderButtonStack,
            makeSeparator(),
            holdRow,
            transitionRow,
            gapRow,
            shuffleCheckbox,
            faceFramingCheckbox,
            makeSeparator(),
            actionRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            holdRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            transitionRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            gapRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            actionRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            folderLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])

        return panel
    }

    private func makeLabel(_ text: String, font: NSFont, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    private func makeSliderRow(
        title: String,
        minValue: Double,
        maxValue: Double,
        action: Selector,
        sliderOut: inout NSSlider!,
        valueLabelOut: inout NSTextField!
    ) -> NSStackView {
        let titleField = makeLabel(title, font: .systemFont(ofSize: 12))
        titleField.widthAnchor.constraint(equalToConstant: 96).isActive = true

        let slider = NSSlider(
            value: minValue, minValue: minValue, maxValue: maxValue, target: self, action: action)
        slider.isContinuous = true

        let valueField = makeLabel(
            "", font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), color: .secondaryLabelColor)
        valueField.alignment = .right
        valueField.widthAnchor.constraint(equalToConstant: 52).isActive = true

        sliderOut = slider
        valueLabelOut = valueField

        let row = NSStackView(views: [titleField, slider, valueField])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func refreshUI() {
        pendingFolderURL = nil
        didResetFolder = false

        folderLabel.stringValue = config.selectedFolderPath ?? "No folder selected"
        photoCountLabel.stringValue = "Missing folders are retried automatically."

        holdSlider.doubleValue = config.holdDuration
        transitionSlider.doubleValue = config.transitionDuration
        gapSlider.doubleValue = config.tileGap
        shuffleCheckbox.state = config.shufflePhotos ? .on : .off
        faceFramingCheckbox.state = config.enableFaceFraming ? .on : .off
        updateSliderLabels()
    }

    private func updateSliderLabels() {
        holdValueLabel.stringValue = String(format: "%.1fs", holdSlider.doubleValue)
        transitionValueLabel.stringValue = String(format: "%.2fs", transitionSlider.doubleValue)
        gapValueLabel.stringValue = String(format: "%.0f pt", gapSlider.doubleValue)
    }

    @objc private func sliderChanged() {
        updateSliderLabels()
    }

    @objc private func chooseFolderClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Photo Folder"
        panel.directoryURL = PhotoLibrary.home.appendingPathComponent(
            "Pictures", isDirectory: true)

        panel.beginSheetModal(for: sheetWindow) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.pendingFolderURL = url
            self.didResetFolder = false
            self.folderLabel.stringValue = url.path
            self.photoCountLabel.stringValue = "Press OK to use this folder."
        }
    }

    @objc private func resetFolderClicked() {
        pendingFolderURL = nil
        didResetFolder = true
        folderLabel.stringValue = "No folder selected"
        photoCountLabel.stringValue = "Press OK to clear your selection."
    }

    @objc private func cancelClicked() {
        closeSheet()
    }

    @objc private func okClicked() {
        if let url = pendingFolderURL {
            do {
                try config.saveUserSelectedFolder(url)
            } catch {
                photoCountLabel.stringValue = "Cannot save access. Choose another folder or use TileShift."
                return
            }
        } else if didResetFolder {
            config.clearSelectedFolder()
        }
        config.holdDuration = holdSlider.doubleValue
        config.transitionDuration = transitionSlider.doubleValue
        config.tileGap = gapSlider.doubleValue
        config.shufflePhotos = (shuffleCheckbox.state == .on)
        config.enableFaceFraming = (faceFramingCheckbox.state == .on)

        NotificationCenter.default.post(name: TileShiftConfig.didChangeNotification, object: nil)
        closeSheet()
    }

    private func closeSheet() {
        if let parent = sheetWindow.sheetParent {
            parent.endSheet(sheetWindow)
        } else {
            sheetWindow.orderOut(nil)
        }
    }
}
