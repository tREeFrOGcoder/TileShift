import CoreGraphics
import Foundation
import ImageIO
import Vision

struct TileDecodeRequest {
    let photo: PhotoItem
    let targetPixelSize: CGSize
    let screenMaxDimension: Int
    let enableFaceFraming: Bool
}

struct DecodedTile {
    let photo: PhotoItem
    let image: CGImage
    let focusPoint: CGPoint
    let useAspectFillGravity: Bool
    let estimatedBytes: Int
}

/// Bounded-concurrency ImageIO thumbnail decoder with optional lightweight Vision face framing.
final class ImagePipeline {
    private static let permits = DispatchSemaphore(value: 2)
    private let decodeQueue: OperationQueue
    private let lock = NSLock()

    private var faceCache: [URL: CGPoint] = [:]
    private var faceCacheOrder: [URL] = []
    private let maxFaceCacheEntries = 1024

    init(maxConcurrency: Int = 2) {
        let queue = OperationQueue()
        queue.name = "io.github.tileshift.decode"
        queue.maxConcurrentOperationCount = max(1, min(maxConcurrency, 4))
        queue.qualityOfService = .userInitiated
        self.decodeQueue = queue
    }

    func cancelAll() {
        decodeQueue.cancelAllOperations()
    }

    /// Computes the smallest long-edge pixel dimension that fills `targetPixelSize` at 1:1 native sharpness.
    static func requiredMaxPixelSize(
        photo: PhotoItem,
        targetPixelSize: CGSize,
        screenMaxDimension: Int
    ) -> Int {
        let slotW = max(64.0, Double(targetPixelSize.width))
        let slotH = max(64.0, Double(targetPixelSize.height))
        let slotAspect = slotW / slotH
        let photoAspect = max(0.1, photo.aspect)

        let requiredLongEdge: Double
        if photoAspect > slotAspect {
            // Photo is wider than slot: height fits slotH, width extends to slotH * photoAspect.
            requiredLongEdge = max(slotH * photoAspect, slotH)
        } else {
            // Photo is taller than slot: width fits slotW, height extends to slotW / photoAspect.
            requiredLongEdge = max(slotW, slotW / photoAspect)
        }

        let origLongEdge = max(photo.pixelWidth, photo.pixelHeight)
        let cap = max(512, screenMaxDimension)
        return min(origLongEdge, min(cap, max(256, Int(ceil(requiredLongEdge)))))
    }

    func decodeBatch(
        _ requests: [TileDecodeRequest],
        completion: @escaping ([DecodedTile?]) -> Void
    ) {
        guard !requests.isEmpty else {
            DispatchQueue.main.async { completion([]) }
            return
        }

        let group = DispatchGroup()
        let resultsLock = NSLock()
        var results = [DecodedTile?](repeating: nil, count: requests.count)

        for (index, req) in requests.enumerated() {
            group.enter()
            let op = BlockOperation()
            op.addExecutionBlock { [weak self, weak op] in
                Self.permits.wait()
                defer { Self.permits.signal() }
                guard op?.isCancelled == false else { return }
                guard let self = self else { return }
                let decoded = autoreleasepool { self.decodeSync(req) }
                resultsLock.lock()
                results[index] = decoded
                resultsLock.unlock()
            }
            op.completionBlock = { group.leave() }
            op.qualityOfService = .userInitiated
            decodeQueue.addOperation(op)
        }

        group.notify(queue: .main) {
            completion(results)
        }
    }

    func decodeSync(_ req: TileDecodeRequest) -> DecodedTile? {
        let maxPixel = Self.requiredMaxPixelSize(
            photo: req.photo,
            targetPixelSize: req.targetPixelSize,
            screenMaxDimension: req.screenMaxDimension
        )

        let sourceOptions: CFDictionary =
            [
                kCGImageSourceShouldCache: false
            ] as CFDictionary
        guard let src = PhotoScanner.openImage(req.photo.url, options: sourceOptions) else {
            return nil
        }

        let thumbOptions: CFDictionary =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions) else {
            return nil
        }

        let focus = req.enableFaceFraming ? detectOrFetchFaceCenter(for: req.photo.url, imageSource: src) : nil
        return DecodedTile(
            photo: req.photo, image: cgImage,
            focusPoint: focus ?? CGPoint(x: 0.5, y: 0.5),
            useAspectFillGravity: focus == nil,
            estimatedBytes: cgImage.bytesPerRow * cgImage.height)
    }

    /// Runs Vision face detection on a thumbnail up to 384 pixels and caches result.
    /// Returns normalized focus point in top-left origin [0..1] x [0..1].
    private func detectOrFetchFaceCenter(for url: URL, imageSource: CGImageSource) -> CGPoint? {
        lock.lock()
        if let cached = faceCache[url] {
            lock.unlock()
            return cached.x >= 0 ? cached : nil
        }
        lock.unlock()

        let tinyOptions: CFDictionary =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 384,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary

        guard let tiny = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, tinyOptions) else {
            return nil
        }

        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: tiny, orientation: .up, options: [:])
        var focus = CGPoint(x: -1, y: -1)

        if (try? handler.perform([request])) != nil,
            let observations = request.results, !observations.isEmpty
        {
            // Compute area-weighted face centroid (Vision uses bottom-left origin).
            var sumX: CGFloat = 0
            var sumY: CGFloat = 0
            var totalArea: CGFloat = 0
            for obs in observations {
                let box = obs.boundingBox
                let area = max(box.width * box.height, 0.0001)
                sumX += box.midX * area
                sumY += box.midY * area
                totalArea += area
            }
            if totalArea > 0 {
                // Convert Vision bottom-left Y to top-left CALayer contentsRect Y.
                focus = CGPoint(x: sumX / totalArea, y: 1.0 - (sumY / totalArea))
            }
        }

        lock.lock()
        if faceCache[url] == nil {
            faceCacheOrder.append(url)
            if faceCacheOrder.count > maxFaceCacheEntries {
                let oldest = faceCacheOrder.removeFirst()
                faceCache.removeValue(forKey: oldest)
            }
        }
        faceCache[url] = focus
        lock.unlock()

        return focus.x >= 0 ? focus : nil
    }

    static func aspectFillContentsRect(
        imageSize: CGSize,
        slotSize: CGSize,
        normalizedFocusTopLeft: CGPoint
    ) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, slotSize.width > 0, slotSize.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let imgAspect = imageSize.width / imageSize.height
        let slotAspect = slotSize.width / slotSize.height

        if imgAspect > slotAspect {
            // Crop horizontally; full height kept.
            let cropW = slotAspect / imgAspect
            let x = min(max(normalizedFocusTopLeft.x - cropW * 0.5, 0.0), 1.0 - cropW)
            return CGRect(x: x, y: 0.0, width: cropW, height: 1.0)
        } else {
            // Crop vertically; full width kept.
            let cropH = imgAspect / slotAspect
            let y = min(max(normalizedFocusTopLeft.y - cropH * 0.5, 0.0), 1.0 - cropH)
            return CGRect(x: 0.0, y: y, width: 1.0, height: cropH)
        }
    }
}
