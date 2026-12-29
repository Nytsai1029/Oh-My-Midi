import Foundation
import OMMGrand

/// Makes pictures of the piano for cameras that the app ships none for: a rough one at once, better ones as they are ready.
public final class Darkroom: @unchecked Sendable {
    public static let shared = Darkroom()

    struct Order: Hashable {
        var view: View
        var width: Int, height: Int
        var samples: Int
        var hasLid = false
        /// Names the files of this order. The leading number changes whenever the model or the light does.
        var name: String {
            let v = view
            let numbers = [v.eye.x, v.eye.y, v.eye.z, v.right.x, v.right.y, v.up.x, v.up.y, v.up.z, v.spread.x, v.spread.y].map { String(Int(($0 * 10_000).rounded())) }
            return "2_" + (numbers + ["\(width)x\(height)", "\(samples)"] + (hasLid ? ["lid"] : [])).joined(separator: "_")
        }
    }

    private let queue = DispatchQueue(label: "darkroom", qos: .userInitiated)
    private let lock = NSLock()
    private var wanted: Order?, isRunning = false
    private var newest: (order: Order, pictures: GrandPictures, isComplete: Bool)?
    /// Used only on the queue.
    private var studio: Studio?
    private var lastUse = Date.distantPast

    /// Share of the current picture that is done, or nil when nothing is developing. Called on the main thread.
    public var onProgress: ((Double?) -> Void)?

    /// Where Open Image Denoise lives: inside the packaged app, or beside a development build.
    private static var denoiser: URL? {
        let places = [Bundle.main.resourceURL?.appending(path: "Denoiser/lib"), URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/denoiser/lib")]
        return places.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.appending(path: "libOpenImageDenoise.2.dylib").path) }
    }
    private static let shelf = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "io.github.nytsai1029.ohmymidi/Grand")

    /// The studio, set up for an order, or left as it was for the last one.
    private func open(_ order: Order? = nil) -> Studio {
        lastUse = Date()
        let studio = studio ?? Studio(shader: GrandPictures.assets.appending(path: "Trace.metal"), denoiser: Self.denoiser)
        self.studio = studio
        if let order { studio.hasLid = order.hasLid }
        return studio
    }

    // MARK: On screen

    /// Asks for a view and returns the best picture so far, which may still show the last one asked for.
    func show(_ order: Order, gpu: RenderContext) -> GrandPictures? {
        lock.lock(); defer { lock.unlock() }
        if wanted != order {
            wanted = order
            if !isRunning { isRunning = true; queue.async { self.work(gpu) } }
        }
        return newest?.pictures
    }

    /// The camera is about to be moved.
    public func warm() { queue.async { try? self.open().warm() } }

    /// The picture is no longer on screen: stop working on it and let go of its memory.
    func leave() {
        lock.lock(); defer { lock.unlock() }
        wanted = nil
        newest = nil
    }

    private func isStale(_ order: Order) -> Bool { lock.lock(); defer { lock.unlock() }; return wanted != order }
    private func deliver(_ order: Order, _ pictures: GrandPictures, isComplete: Bool) {
        lock.lock(); defer { lock.unlock() }
        if wanted != nil { newest = (order, pictures, isComplete) }
    }
    private func report(_ progress: Double?) { DispatchQueue.main.async { self.onProgress?(progress) } }

    private func work(_ gpu: RenderContext) {
        while true {
            lock.lock()
            guard let order = wanted, newest?.order != order || newest?.isComplete != true else {
                isRunning = false
                lock.unlock()
                report(nil)
                // The model is large, so put it away after a quiet while.
                queue.asyncAfter(deadline: .now() + 30) { if Date().timeIntervalSince(self.lastUse) > 25 { self.studio?.rest() } }
                return
            }
            lock.unlock()
            if let ready = stored(order, gpu) { deliver(order, ready, isComplete: true); continue }
            do {
                let studio = open(order)
                let small = 420.0 / Double(min(order.width, order.height)), width = Int(Double(order.width) * small) / 4 * 4, height = Int(Double(order.height) * small) / 4 * 4
                deliver(order, try GrandPictures(studio.preview(order.view, width: width, height: height), gpu: gpu), isComplete: false)
                // While the camera is being moved there is always a newer order; only a resting one is worth developing.
                for _ in 0..<15 where !isStale(order) { usleep(20_000) }
                if isStale(order) { continue }
                report(0)
                var stage = 0
                let done = try studio.develop(order.view, width: order.width, height: order.height, samples: order.samples, budget: 130_000, isCancelled: { self.isStale(order) }) { negative, share in
                    // Only versions that bring something new are worth copying to the GPU.
                    let now = (negative.bare == nil ? 0 : 1) + (negative.down == nil ? 0 : 1)
                    if share < 0.4 || now > stage, let pictures = try? GrandPictures(negative, gpu: gpu) { self.deliver(order, pictures, isComplete: false) }
                    stage = now
                    self.report(share)
                }
                lastUse = Date()
                guard let done else { continue }
                deliver(order, try GrandPictures(done, gpu: gpu), isComplete: true)
                report(nil)
                store(done, order)
                try studio.warm()
            } catch {
                NSLog("The piano could not be photographed: \(error.localizedDescription)")
                lock.lock(); wanted = nil; lock.unlock()
            }
        }
    }

    // MARK: Stills and export

    /// The finished pictures of a view, however long they take. Large ones report how far they are. Nil when they were cancelled.
    func develop(_ order: Order, gpu: RenderContext, isCancelled: @escaping () -> Bool = { false }) throws -> GrandPictures? {
        lock.lock()
        if let newest, newest.isComplete, newest.order == order { lock.unlock(); return newest.pictures }
        lock.unlock()
        // The picture for the screen may be under way before this one, so whoever waits here has to be able to leave the queue.
        let task = Task(), done = DispatchSemaphore(value: 0)
        queue.async {
            task.result = Result { task.isAbandoned ? nil : try self.make(order, gpu: gpu) { task.isAbandoned } }
            done.signal()
        }
        while done.wait(timeout: .now() + 0.05) == .timedOut {
            if isCancelled() { task.isAbandoned = true; return nil }
        }
        return try task.result.get()
    }

    private final class Task: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isAbandoned: Bool {
            get { lock.lock(); defer { lock.unlock() }; return flag }
            set { lock.lock(); flag = newValue; lock.unlock() }
        }
        /// Read only after the queue has signalled that it is there.
        var result = Result<GrandPictures?, Error>.success(nil)
    }

    private func make(_ order: Order, gpu: RenderContext, isCancelled: () -> Bool) throws -> GrandPictures? {
        if let ready = stored(order, gpu) { return ready }
        let studio = open(order), isLarge = order.width * order.height > 1_000_000
        defer { lastUse = Date(); if isLarge { report(nil) } }
        guard let negative = try studio.develop(order.view, width: order.width, height: order.height, samples: order.samples, isCancelled: isCancelled, progress: { if isLarge { self.report($1) } })
        else { return nil }
        if isLarge { store(negative, order) }
        return try GrandPictures(negative, gpu: gpu)
    }

    // MARK: Shelf

    private func stored(_ order: Order, _ gpu: RenderContext) -> GrandPictures? {
        let folder = Self.shelf.appending(path: order.name)
        guard FileManager.default.fileExists(atPath: folder.appending(path: "plan.json").path), let pictures = try? GrandPictures(folder: folder, small: false, gpu: gpu) else { return nil }
        if pictures.cover == nil, let cover = try? open(order).cover(pictures.sheet) {
            pictures.cover(with: cover, gpu: gpu)
            try? (Data(cover) as NSData).compressed(using: .lzfse).write(to: folder.appending(path: "cover.bin"))
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
        return pictures
    }

    private func store(_ negative: Negative, _ order: Order) {
        let files = FileManager.default, folder = Self.shelf.appending(path: order.name), draft = Self.shelf.appending(path: "draft-\(UUID().uuidString)")
        do {
            // Written aside and moved into place, so a half-written set is never found.
            try negative.write(to: draft)
            try? files.removeItem(at: folder)
            try files.moveItem(at: draft, to: folder)
        } catch { try? files.removeItem(at: draft) }
        // Keep the twenty most recent; each takes about 10 MB.
        let all = (try? files.contentsOfDirectory(at: Self.shelf, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let old = all.sorted { a, b in
            func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
            return date(a) > date(b)
        }.dropFirst(20)
        for url in old { try? files.removeItem(at: url) }
    }
}
