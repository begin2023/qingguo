import AVFoundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

actor LocalThumbnailStore {
    static let shared = LocalThumbnailStore()

    private enum JoinResult {
        case owner
        case result(CGImage?)
    }

    private struct InFlight {
        var owner: UUID
        var waiters: [UUID: CheckedContinuation<JoinResult, Never>] = [:]
        var waiterOrder: [UUID] = []
    }

    private let directory = URL.cachesDirectory.appending(path: "Guoguo/LocalThumbnails", directoryHint: .isDirectory)
    private let concurrencyLimit = 2
    private var active = 0
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var waiterOrder: [UUID] = []
    private var inFlight: [String: InFlight] = [:]

    private var memoryLimit = 8 * Limits.mb
    private var memoryCost = 0
    private var memory: [String: CGImage] = [:]
    private var memoryOrder: [String] = []
    private var failures: [String: Date] = [:]
    private var writesSinceTrim = 0

    var cost: Int { memoryCost }

    func resize(megabytes: Int) {
        memoryLimit = max(0, min(128, megabytes)) * Limits.mb
        trimMemory()
    }

    func image(for video: LocalVideo) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = cacheKey(for: video)
        if let image = memoryImage(for: key) { return image }
        let diskURL = cacheURL(for: key)
        if let image = loadDiskImage(at: diskURL) {
            cacheInMemory(image, for: key)
            touch(diskURL)
            return image
        }
        if let failedAt = failures[key], Date().timeIntervalSince(failedAt) < 300 { return nil }

        let requestID = UUID()
        switch await join(key, requestID) {
        case .result(let image):
            return image
        case .owner:
            break
        }

        guard await acquire() else {
            cancelOwnership(key, requestID)
            return nil
        }
        defer { release() }
        guard !Task.isCancelled else {
            cancelOwnership(key, requestID)
            return nil
        }
        if let image = memoryImage(for: key) {
            complete(key, requestID, image: image)
            return image
        }
        if let image = loadDiskImage(at: diskURL) {
            cacheInMemory(image, for: key)
            touch(diskURL)
            complete(key, requestID, image: image)
            return image
        }

        do {
            let image = try await Self.generateFrame(from: video.url)
            saveDiskImage(image, at: diskURL)
            cacheInMemory(image, for: key)
            failures.removeValue(forKey: key)
            complete(key, requestID, image: image)
            return image
        } catch {
            if Task.isCancelled || error is CancellationError {
                cancelOwnership(key, requestID)
                return nil
            }
            failures[key] = Date()
            if failures.count > 500 {
                failures = Dictionary(uniqueKeysWithValues: failures.sorted { $0.value > $1.value }.prefix(250)
                    .map { ($0.key, $0.value) })
            }
            Diagnostics.record("local.thumbnail.failed", ["path": video.url.lastPathComponent], error: error)
            complete(key, requestID, image: nil)
            return nil
        }
    }

    func trimDisk(maxBytes: Int = 256 * Limits.mb) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)
        ) else { return }
        var entries = urls.compactMap { url -> (url: URL, size: Int, date: Date)? in
            guard url.pathExtension == "jpg", let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries {
            guard total > maxBytes else { break }
            if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                total -= entry.size
            }
        }
    }

    private func cacheKey(for video: LocalVideo) -> String {
        let data = Data(video.thumbnailID.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func cacheURL(for key: String) -> URL {
        directory.appending(path: key + ".jpg")
    }

    private func memoryImage(for key: String) -> CGImage? {
        guard let image = memory[key] else { return nil }
        memoryOrder.removeAll { $0 == key }
        memoryOrder.append(key)
        return image
    }

    private func cacheInMemory(_ image: CGImage, for key: String) {
        if let old = memory.removeValue(forKey: key) {
            memoryCost -= old.bytesPerRow * old.height
        }
        let cost = image.bytesPerRow * image.height
        guard cost <= memoryLimit else { return }
        memory[key] = image
        memoryOrder.removeAll { $0 == key }
        memoryOrder.append(key)
        memoryCost += cost
        trimMemory()
    }

    private func trimMemory() {
        while memoryCost > memoryLimit, let oldest = memoryOrder.first {
            memoryOrder.removeFirst()
            if let image = memory.removeValue(forKey: oldest) {
                memoryCost -= image.bytesPerRow * image.height
            }
        }
    }

    private func loadDiskImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return image
    }

    private func saveDiskImage(_ image: CGImage, at url: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
            ) else { return }
            CGImageDestinationAddImage(
                destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
            )
            guard CGImageDestinationFinalize(destination) else { return }
            try (data as Data).write(to: url, options: .atomic)
            touch(url)
            writesSinceTrim += 1
            if writesSinceTrim >= 64 {
                writesSinceTrim = 0
                trimDisk()
            }
        } catch {
            Diagnostics.record("local.thumbnail.save.failed", error: error)
        }
    }

    private func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func join(_ key: String, _ requestID: UUID) async -> JoinResult {
        if inFlight[key] == nil {
            inFlight[key] = InFlight(owner: requestID)
            return .owner
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || inFlight[key] == nil {
                    continuation.resume(returning: .result(nil))
                } else {
                    inFlight[key]?.waiters[requestID] = continuation
                    inFlight[key]?.waiterOrder.append(requestID)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(key, requestID) }
        }
    }

    private func cancelWaiter(_ key: String, _ requestID: UUID) {
        guard var entry = inFlight[key],
              let continuation = entry.waiters.removeValue(forKey: requestID) else { return }
        entry.waiterOrder.removeAll { $0 == requestID }
        inFlight[key] = entry
        continuation.resume(returning: .result(nil))
    }

    private func complete(_ key: String, _ owner: UUID, image: CGImage?) {
        guard let entry = inFlight[key], entry.owner == owner else { return }
        inFlight.removeValue(forKey: key)
        for requestID in entry.waiterOrder {
            entry.waiters[requestID]?.resume(returning: .result(image))
        }
    }

    private func cancelOwnership(_ key: String, _ owner: UUID) {
        guard var entry = inFlight[key], entry.owner == owner else { return }
        while let next = entry.waiterOrder.first {
            entry.waiterOrder.removeFirst()
            if let continuation = entry.waiters.removeValue(forKey: next) {
                entry.owner = next
                inFlight[key] = entry
                continuation.resume(returning: .owner)
                return
            }
        }
        inFlight.removeValue(forKey: key)
    }

    private func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if active < concurrencyLimit {
            active += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters[id] = continuation
                    waiterOrder.append(id)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let continuation = waiters.removeValue(forKey: id) else { return }
        waiterOrder.removeAll { $0 == id }
        continuation.resume(returning: false)
    }

    private func release() {
        while let id = waiterOrder.first {
            waiterOrder.removeFirst()
            if let continuation = waiters.removeValue(forKey: id) {
                continuation.resume(returning: true)
                return
            }
        }
        active = max(0, active - 1)
    }

    private nonisolated static func generateFrame(from url: URL) async throws -> CGImage {
        do {
            return try await generateAVFrame(from: url)
        } catch {
            if error is CancellationError { throw error }
            let output = FileManager.default.temporaryDirectory
                .appending(path: "guoguo-thumbnail-\(UUID().uuidString).jpg")
            defer { try? FileManager.default.removeItem(at: output) }
            try await LocalRemux.thumbnail(from: url, to: output)
            let data = try Data(contentsOf: output)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw error
            }
            return image
        }
    }

    private nonisolated static func generateAVFrame(from url: URL) async throws -> CGImage {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let position = duration.isFinite && duration > 0 ? min(duration * 0.1, 5) : 0
        let generator = ImageGenerator(asset: asset)
        generator.value.appliesPreferredTrackTransform = true
        generator.value.maximumSize = CGSize(width: 720, height: 960)
        generator.value.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.value.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let (image, _) = try await withTaskCancellationHandler {
            try await generator.value.image(at: CMTime(seconds: position, preferredTimescale: 600))
        } onCancel: {
            generator.cancel()
        }
        return image
    }
}

private final class ImageGenerator: @unchecked Sendable {
    let value: AVAssetImageGenerator

    init(asset: AVAsset) {
        value = AVAssetImageGenerator(asset: asset)
    }

    func cancel() {
        value.cancelAllCGImageGeneration()
    }
}
