import AppKit
import QuartzCore
import ScreenSaver

private final class ActiveTileNode {
    let photo: PhotoItem
    let decodedTile: DecodedTile
    let layer: CALayer
    var currentFrame: CGRect

    init(photo: PhotoItem, decodedTile: DecodedTile, layer: CALayer, frame: CGRect) {
        self.photo = photo
        self.decodedTile = decodedTile
        self.layer = layer
        self.currentFrame = frame
    }
}

private struct PreparedRowShift {
    let plan: RowShiftPlan
    let incomingTiles: [DecodedTile]
}

@objc(TileShiftView)
public final class TileShiftView: ScreenSaverView {
    private let config = TileShiftConfig()
    private let pipeline = ImagePipeline(maxConcurrency: 2)
    private let choreographer = LayoutChoreographer()

    private var ribbonLayer: CALayer!
    private var rowContainerLayers: [CALayer] = []
    private var statusLayer: CATextLayer?
    private var sheetController: ConfigureSheetController?

    private var deck: PhotoDeck?
    private var stopFolderAccess: (() -> Void)?
    private var activeRows: [[ActiveTileNode]] = []
    private var shiftTimer: DispatchWorkItem?
    private var prefetchTimer: DispatchWorkItem?
    private var retryTimer: DispatchWorkItem?
    private var resizeTimer: DispatchWorkItem?
    private var consecutiveFailures = 0
    private var skippedURLs = Set<URL>()

    private var preparedShift: PreparedRowShift?
    private var isPrefetching = false
    private var isAnimatingShift = false
    private var pendingShiftOnPrefetchComplete = false
    private var hasBootstrapped = false
    private var lastLayoutSize: CGSize = .zero
    private var generation: Int = 0

    // Diagnostic metrics exposed for TileShiftHost automated tests & benchmarks.
    @objc public private(set) var totalCompletedTransitions: Int = 0
    @objc public var activeTileCount: Int {
        activeRows.reduce(0) { $0 + $1.count }
    }
    // An estimate of CGImage row storage, including prefetch, not process or GPU memory.
    @objc public var imageBufferBytes: Int {
        var bytes = preparedShift?.incomingTiles.reduce(0) { $0 + $1.estimatedBytes } ?? 0
        for row in rowContainerLayers {
            for tile in row.sublayers ?? [] {
                if let contents = tile.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
                    let image = contents as! CGImage
                    bytes += image.bytesPerRow * image.height
                }
            }
        }
        return bytes
    }
    @objc public var showsEmptyState: Bool { statusLayer != nil }
    @objc public var loadedPhotoCount: Int { deck?.totalCount ?? 0 }

    public override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        // Transitions are driven by Core Animation and one-shot timers.
        animationTimeInterval = 60.0

        wantsLayer = true
        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor.black.cgColor
        rootLayer.masksToBounds = true
        rootLayer.actions = Self.disabledLayerActions()
        layer = rootLayer

        let ribbon = CALayer()
        ribbon.backgroundColor = NSColor.black.cgColor
        ribbon.masksToBounds = true
        ribbon.actions = Self.disabledLayerActions()
        rootLayer.addSublayer(ribbon)
        ribbonLayer = ribbon

        var rows: [CALayer] = []
        for _ in 0..<2 {
            let rowLayer = CALayer()
            rowLayer.backgroundColor = NSColor.black.cgColor
            rowLayer.masksToBounds = true
            rowLayer.actions = Self.disabledLayerActions()
            ribbon.addSublayer(rowLayer)
            rows.append(rowLayer)
        }
        rowContainerLayers = rows

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleConfigChanged),
            name: TileShiftConfig.didChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        teardownSession()
    }

    @objc public func configurePreview(_ data: Data) {
        guard !isAnimating, let req = try? JSONDecoder().decode(PreviewRequest.self, from: data),
            req.folder.isFileURL, req.profile.valid
        else { return }
        config.preview = req
    }
    private var previewPaused = false
    @objc public func setPreviewPaused(_ flag: NSNumber) {
        guard config.preview != nil, let layer, previewPaused != flag.boolValue else { return }
        previewPaused = flag.boolValue
        if previewPaused {
            shiftTimer?.cancel()
            prefetchTimer?.cancel()
            pendingShiftOnPrefetchComplete = false
            let now = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = now
        } else {
            let pausedAt = layer.timeOffset
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
            layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - pausedAt
            if !isAnimatingShift && activeTileCount > 0 { scheduleNextCycle() }
        }
    }
    public override var hasConfigureSheet: Bool { !config.managed || config.linkedID != nil }

    public override var configureSheet: NSWindow? {
        guard hasConfigureSheet else { return nil }
        if sheetController == nil {
            sheetController = ConfigureSheetController(config: config)
        }
        return sheetController?.window
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLayerScale()
        if isAnimating {
            bootstrapIfReady()
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard isAnimating else { return }
        if !hasBootstrapped {
            bootstrapIfReady()
        } else if newSize != lastLayoutSize {
            scheduleResize()
        }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateLayerScale()
        if isAnimating && hasBootstrapped { scheduleResize() }
    }

    private func scheduleResize() {
        lastLayoutSize = bounds.size
        resizeTimer?.cancel()
        resizeTimer = later(0.15) { $0.reloadAndRestart() }
    }

    public override func layout() {
        super.layout()
        if isAnimating { bootstrapIfReady() }
    }

    public override func startAnimation() {
        config.refresh()
        super.startAnimation()
        updateLayerScale()
        bootstrapIfReady()
    }

    public override func stopAnimation() {
        if previewPaused { setPreviewPaused(false) }
        super.stopAnimation()
        teardownSession()
    }

    public override func animateOneFrame() {}

    public override func keyDown(with event: NSEvent) {
        if let chars = event.charactersIgnoringModifiers, let first = chars.unicodeScalars.first {
            // Right arrow steps to next silky row glide immediately; any other key exits screen saver.
            if first.value == 0xF703 {
                triggerNextShiftNow()
                return
            }
        }
        super.keyDown(with: event)
    }

    @objc public func forceAdvanceTransitionForTesting() {
        triggerNextShiftNow()
    }

    @objc private func handleConfigChanged() {
        reloadAndRestart()
    }

    private func reloadAndRestart() {
        config.refresh()
        let wasAnimating = isAnimating
        teardownSession()
        if wasAnimating {
            bootstrapIfReady()
        }
    }

    private func teardownSession() {
        generation += 1
        for timer in [shiftTimer, prefetchTimer, retryTimer, resizeTimer] { timer?.cancel() }
        shiftTimer = nil
        prefetchTimer = nil
        retryTimer = nil
        resizeTimer = nil
        consecutiveFailures = 0
        skippedURLs.removeAll()
        pipeline.cancelAll()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hideStatusMessage()
        // An interrupted shift has incoming layers that are not in activeRows yet.
        for row in rowContainerLayers {
            for tile in row.sublayers ?? [] {
                tile.removeAllAnimations()
                tile.contents = nil
                tile.removeFromSuperlayer()
            }
        }
        CATransaction.commit()
        activeRows.removeAll()
        preparedShift = nil
        isPrefetching = false
        isAnimatingShift = false
        pendingShiftOnPrefetchComplete = false
        hasBootstrapped = false

        stopFolderAccess?()
        stopFolderAccess = nil
        deck = nil
    }

    private func effectiveScale() -> CGFloat {
        if let s = window?.backingScaleFactor, s > 0 {
            return s
        }
        if let s = NSScreen.main?.backingScaleFactor, s > 0 {
            return s
        }
        return 2.0
    }

    private func effectiveGap() -> CGFloat {
        let raw = CGFloat(config.tileGap)
        return min(isPreview ? raw * 0.35 : raw, bounds.width / 32, bounds.height / 12)
    }

    private func effectiveCornerRadius() -> CGFloat {
        return isPreview ? 2.5 : 8.0
    }

    private func screenMaxPixelDimension() -> Int {
        let scale = effectiveScale()
        let maxW = bounds.width * scale
        let maxH = bounds.height * scale
        let physicalMax = Int(ceil(max(maxW, maxH)))
        if isPreview {
            return max(512, min(physicalMax, 1200))
        }
        return max(1920, min(physicalMax, 5120))
    }

    private func updateLayerScale() {
        let scale = effectiveScale()
        layer?.contentsScale = scale
        ribbonLayer?.contentsScale = scale
        for rowLayer in rowContainerLayers {
            rowLayer.contentsScale = scale
        }
    }

    private func later(_ seconds: Double, _ work: @escaping (TileShiftView) -> Void) -> DispatchWorkItem {
        let session = generation
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.generation == session else { return }
            work(self)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }

    private func layoutRowContainers() {
        let frames = LayoutChoreographer.rowFrames(
            in: bounds.size, count: deck?.rowCount ?? 2, gap: effectiveGap())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ribbonLayer?.frame = bounds
        for (index, row) in rowContainerLayers.enumerated() {
            row.isHidden = index >= frames.count
            if !row.isHidden { row.frame = frames[index] }
        }
        CATransaction.commit()
    }

    private func bootstrapIfReady() {
        guard !hasBootstrapped, bounds.width >= 16, bounds.height >= 16 else { return }
        hasBootstrapped = true
        lastLayoutSize = bounds.size
        layoutRowContainers()
        let session = generation
        let resolve = config.folderResolver()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let resolved = resolve()
            PhotoScanner.scan(resolved.url) { [weak self] scanned in
                guard let self, self.generation == session else {
                    resolved.stopAccess()
                    return
                }
                self.stopFolderAccess = resolved.stopAccess
                self.loadInitialScreen(scanned)
            }
        }
    }

    private func frames(_ photos: [PhotoItem], in index: Int) -> [CGRect] {
        let row = rowContainerLayers[index].bounds
        return LayoutChoreographer.justifiedTileFrames(
            for: photos, rowWidth: row.width,
            rowHeight: row.height, gap: effectiveGap(), scale: effectiveScale(),
            maxTileAspect: deck?.maxTileAspect ?? 1.62)
    }

    private func loadInitialScreen(_ photos: [PhotoItem]) {
        let items = photos.filter { !skippedURLs.contains($0.url) }
        guard !items.isEmpty else {
            showStatusMessage(
                config.linkedID != nil
                    ? "Folder unavailable or empty.\nCheck access in TileShift or saver options."
                    : "No readable photos found.\nChoose a folder in TileShift.")
            retryTimer = later(5) { $0.reloadAndRestart() }
            return
        }
        let deck = PhotoDeck(items: items, shuffle: config.shufflePhotos)
        self.deck = deck
        layoutRowContainers()
        let session = generation
        let rows = choreographer.planInitialRows(deck: deck, viewSize: bounds.size, gap: effectiveGap())
        var requests = [TileDecodeRequest]()
        for (i, row) in rows.enumerated() {
            let rects = frames(row, in: i)
            requests += zip(row, rects).map {
                makeDecodeRequest(photo: $0.0, frame: $0.1, rowHeight: rowContainerLayers[i].bounds.height)
            }
        }
        pipeline.decodeBatch(requests) { [weak self] results in
            guard let self, self.generation == session else { return }
            let decoded = results.compactMap { $0 }
            if decoded.count != requests.count {
                for i in results.indices where results[i] == nil {
                    self.skippedURLs.insert(requests[i].photo.url)
                }
                self.retryTimer = self.later(0.5) { $0.loadInitialScreen(items) }
                return
            }
            var start = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.activeRows = rows.enumerated().map { i, row in
                self.frames(row, in: i).map { frame in
                    let node = self.makeTileNode(tile: decoded[start], frame: frame)
                    start += 1
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = 0
                    fade.toValue = 1
                    fade.duration = 0.65
                    self.rowContainerLayers[i].addSublayer(node.layer)
                    node.layer.add(fade, forKey: "fade")
                    return node
                }
            }
            CATransaction.commit()
            self.scheduleNextCycle()
        }
    }

    private func scheduleNextCycle() {
        shiftTimer?.cancel()
        prefetchTimer?.cancel()
        guard !previewPaused, loadedPhotoCount > activeTileCount else { return }
        let hold = config.holdDuration
        prefetchTimer = later(max(0.2, hold - 3)) { $0.prefetchNextShiftIfNeeded() }
        shiftTimer = later(hold) { $0.triggerNextShiftNow() }
    }

    private func prefetchNextShiftIfNeeded() {
        guard preparedShift == nil, !isPrefetching, !isAnimatingShift, let deck,
            let plan = choreographer.planNextShift(
                rows: activeRows.map { $0.map(\.photo) },
                deck: deck, viewSize: bounds.size, gap: effectiveGap())
        else { return }
        retryTimer?.cancel()
        isPrefetching = true
        let session = generation
        let incomingRects = frames(plan.finalRowPhotos, in: plan.rowIndex).suffix(plan.incomingPhotos.count)
        let requests = zip(plan.incomingPhotos, incomingRects).map {
            makeDecodeRequest(
                photo: $0.0, frame: $0.1, rowHeight: rowContainerLayers[plan.rowIndex].bounds.height)
        }
        pipeline.decodeBatch(requests) { [weak self] results in
            guard let self, self.generation == session else { return }
            self.isPrefetching = false
            let tiles = results.compactMap { $0 }
            guard tiles.count == requests.count else {
                self.consecutiveFailures += 1
                self.retryTimer = self.later(1) { view in
                    if view.consecutiveFailures >= 3 {
                        view.reloadAndRestart()
                    } else {
                        view.prefetchNextShiftIfNeeded()
                    }
                }
                return
            }
            self.consecutiveFailures = 0
            self.preparedShift = PreparedRowShift(plan: plan, incomingTiles: tiles)
            if self.pendingShiftOnPrefetchComplete { self.commitPreparedShift() }
        }
    }

    private func triggerNextShiftNow() {
        guard !isAnimatingShift, activeTileCount > 0, loadedPhotoCount > activeTileCount else { return }
        if preparedShift != nil {
            commitPreparedShift()
        } else {
            pendingShiftOnPrefetchComplete = true
            prefetchNextShiftIfNeeded()
        }
    }

    private func commitPreparedShift() {
        guard let prepared = preparedShift, !isAnimatingShift else { return }
        preparedShift = nil
        shiftTimer?.cancel()
        prefetchTimer?.cancel()
        retryTimer?.cancel()
        pendingShiftOnPrefetchComplete = false
        isAnimatingShift = true

        let currentGen = generation
        let rowIndex = prepared.plan.rowIndex
        let rowLayer = rowContainerLayers[rowIndex]
        let gap = effectiveGap()
        let duration = config.transitionDuration
        let existingNodes = activeRows[rowIndex]
        let retiringNodes = Array(existingNodes.prefix(prepared.plan.retireCount))
        let stayingNodes = Array(existingNodes.dropFirst(prepared.plan.retireCount))
        let newFrames = frames(prepared.plan.finalRowPhotos, in: rowIndex)
        let leftShift = (retiringNodes.last?.currentFrame.maxX ?? 0) + gap
        let rightShift = rowLayer.bounds.width - newFrames[stayingNodes.count].minX + gap

        var incomingNodes: [ActiveTileNode] = []
        incomingNodes.reserveCapacity(prepared.incomingTiles.count)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (offset, tile) in prepared.incomingTiles.enumerated() {
            let targetFrame = newFrames[stayingNodes.count + offset]
            let startFrame = targetFrame.offsetBy(dx: rightShift, dy: 0)
            let node = makeTileNode(tile: tile, frame: startFrame)
            rowLayer.addSublayer(node.layer)
            incomingNodes.append(node)
        }
        CATransaction.commit()

        let easing = CAMediaTimingFunction(controlPoints: 0.42, 0, 0.43, 1)

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self = self, self.generation == currentGen else { return }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for retired in retiringNodes {
                retired.layer.contents = nil
                retired.layer.removeAllAnimations()
                retired.layer.removeFromSuperlayer()
            }
            CATransaction.commit()

            self.activeRows[rowIndex] = stayingNodes + incomingNodes
            self.totalCompletedTransitions += 1
            self.isAnimatingShift = false
            self.scheduleNextCycle()
        }

        // Clip outgoing layers before removing them at completion.
        for retired in retiringNodes {
            let fromFrame = retired.currentFrame
            let toFrame = fromFrame.offsetBy(dx: -leftShift, dy: 0)
            animateTile(
                node: retired, fromFrame: fromFrame, toFrame: toFrame, duration: duration, easing: easing)
        }

        for (idx, staying) in stayingNodes.enumerated() {
            let fromFrame = staying.currentFrame
            let toFrame = newFrames[idx]
            animateTile(
                node: staying, fromFrame: fromFrame, toFrame: toFrame, duration: duration, easing: easing)
        }

        for (offset, incoming) in incomingNodes.enumerated() {
            let fromFrame = incoming.currentFrame
            let toFrame = newFrames[stayingNodes.count + offset]
            animateTile(
                node: incoming, fromFrame: fromFrame, toFrame: toFrame, duration: duration, easing: easing)
        }

        CATransaction.commit()
    }

    private func animateTile(
        node: ActiveTileNode,
        fromFrame: CGRect,
        toFrame: CGRect,
        duration: Double,
        easing: CAMediaTimingFunction
    ) {
        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = NSValue(point: CGPoint(x: fromFrame.midX, y: fromFrame.midY))
        position.toValue = NSValue(point: CGPoint(x: toFrame.midX, y: toFrame.midY))
        let bounds = CABasicAnimation(keyPath: "bounds")
        bounds.fromValue = NSValue(rect: CGRect(origin: .zero, size: fromFrame.size))
        bounds.toValue = NSValue(rect: CGRect(origin: .zero, size: toFrame.size))
        var animations = [position, bounds]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        node.layer.frame = toFrame
        node.currentFrame = toFrame
        if node.layer.contentsGravity == .resize {
            let crop = CABasicAnimation(keyPath: "contentsRect")
            crop.fromValue = NSValue(rect: node.layer.contentsRect)
            node.layer.contentsRect = focusedRect(node.decodedTile, toFrame)
            crop.toValue = NSValue(rect: node.layer.contentsRect)
            animations.append(crop)
        }
        CATransaction.commit()
        animations.forEach { $0.duration = duration }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.timingFunction = easing
        node.layer.add(group, forKey: "tileshift.glide")
    }

    private func makeDecodeRequest(photo: PhotoItem, frame: CGRect, rowHeight: CGFloat) -> TileDecodeRequest {
        let height = rowHeight * effectiveScale()
        let width = min(
            bounds.width * effectiveScale(),
            height * min(deck?.maxTileAspect ?? 1.62, photo.layoutAspect / 0.85))
        let target: CGSize
        switch config.quality {
        case .full: target = CGSize(width: width, height: height)
        case .balanced, .economy:
            let scale = effectiveScale() * (config.quality == .economy ? 0.72 : 1)
            target = CGSize(width: ceil(frame.width * scale), height: ceil(frame.height * scale))
        }
        return TileDecodeRequest(
            photo: photo, targetPixelSize: target,
            screenMaxDimension: screenMaxPixelDimension(), enableFaceFraming: config.enableFaceFraming)
    }

    private func focusedRect(_ tile: DecodedTile, _ frame: CGRect) -> CGRect {
        ImagePipeline.aspectFillContentsRect(
            imageSize: CGSize(width: tile.image.width, height: tile.image.height),
            slotSize: frame.size, normalizedFocusTopLeft: tile.focusPoint)
    }

    private func makeTileNode(tile: DecodedTile, frame: CGRect) -> ActiveTileNode {
        let scale = effectiveScale()
        let tileLayer = CALayer()
        tileLayer.bounds = CGRect(origin: .zero, size: frame.size)
        tileLayer.position = CGPoint(x: frame.midX, y: frame.midY)
        tileLayer.backgroundColor = NSColor.black.cgColor
        tileLayer.contentsScale = scale
        tileLayer.cornerRadius = effectiveCornerRadius()
        tileLayer.cornerCurve = .continuous
        tileLayer.masksToBounds = true
        tileLayer.minificationFilter = .trilinear
        tileLayer.magnificationFilter = .linear
        tileLayer.actions = Self.disabledLayerActions()
        tileLayer.contents = tile.image
        if tile.photo.aspect != tile.photo.layoutAspect {
            tileLayer.contentsGravity = .resizeAspect
        } else if tile.useAspectFillGravity {
            tileLayer.contentsGravity = .resizeAspectFill
        } else {
            tileLayer.contentsGravity = .resize
            tileLayer.contentsRect = focusedRect(tile, frame)
        }
        return ActiveTileNode(photo: tile.photo, decodedTile: tile, layer: tileLayer, frame: frame)
    }

    private func showStatusMessage(_ text: String) {
        if statusLayer == nil {
            let layer = CATextLayer()
            layer.alignmentMode = .center
            layer.foregroundColor = NSColor.white.withAlphaComponent(0.85).cgColor
            layer.fontSize = isPreview ? 10 : 20
            layer.isWrapped = true
            layer.contentsScale = effectiveScale()
            ribbonLayer.addSublayer(layer)
            statusLayer = layer
        }
        statusLayer?.string = text
        statusLayer?.frame = CGRect(
            x: 24,
            y: max(0, bounds.height * 0.5 - 40),
            width: max(40, bounds.width - 48),
            height: 80
        )
    }

    private func hideStatusMessage() {
        statusLayer?.removeFromSuperlayer()
        statusLayer = nil
    }

    private static func disabledLayerActions() -> [String: CAAction] {
        let null = NSNull()
        return [
            "bounds": null,
            "position": null,
            "frame": null,
            "contents": null,
            "contentsRect": null,
            "sublayers": null,
            "transform": null,
            "cornerRadius": null,
        ]
    }
}
