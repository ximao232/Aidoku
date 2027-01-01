//
//  SourceActor.swift
//  Aidoku
//

import Foundation

actor SourceActor {

    var source: Source
    private let exec: WasmSerialExecutor

    enum SourceError: Error, LocalizedError {
        case vmNotLoaded
        case missingValue
        case vmCallFailed(String)
        case vmTimeout
        case cancelled

        var errorDescription: String? {
            switch self {
            case .vmNotLoaded: return "源虚拟机未加载"
            case .missingValue: return "源返回的数据为空或格式异常"
            case .vmCallFailed(let fn): return "源函数调用失败: \(fn)"
            case .vmTimeout: return "源响应超时（已自动重置排队任务，可重试）"
            case .cancelled: return "操作已取消"
            }
        }
    }

    init(source: Source) {
        self.source = source
        self.exec = WasmSerialExecutor()
    }

    nonisolated func cancelPending() {
        exec.cancelPending()
    }

    func initialize() async throws {
        let store = source.globalStore
        try await exec.run { () -> Void in
            _ = try store.vm.call("initialize")
        }
    }

    func getMangaList(filters: [FilterBase], page: Int = 1) async throws -> MangaPageResult {
        let store = source.globalStore
        return try await exec.run {
            let filterDescriptor = store.storeStdValue(filters)
            defer { store.removeStdValue(filterDescriptor) }
            let desc = try store.vm.call("get_manga_list", filterDescriptor, Int32(page))
            guard desc >= 0, let result = store.readStdValue(desc) as? MangaPageResult else {
                store.removeStdValue(desc)
                throw SourceError.vmCallFailed("get_manga_list")
            }
            store.removeStdValue(desc)
            return result
        }
    }

    func getMangaListing(listing: Listing, page: Int = 1) async throws -> MangaPageResult {
        let store = source.globalStore
        return try await exec.run {
            let listingDescriptor = store.storeStdValue(listing)
            defer { store.removeStdValue(listingDescriptor) }
            let desc = try store.vm.call("get_manga_listing", listingDescriptor, Int32(page))
            guard desc >= 0, let result = store.readStdValue(desc) as? MangaPageResult else {
                store.removeStdValue(desc)
                throw SourceError.vmCallFailed("get_manga_listing")
            }
            store.removeStdValue(desc)
            return result
        }
    }

    func getMangaDetails(manga: Manga) async throws -> Manga {
        let store = source.globalStore
        return try await exec.run {
            let mangaDescriptor = store.storeStdValue(manga)
            defer { store.removeStdValue(mangaDescriptor) }
            let resultDesc = try store.vm.call("get_manga_details", mangaDescriptor)
            guard resultDesc >= 0, let manga = store.readStdValue(resultDesc) as? Manga else {
                store.removeStdValue(resultDesc)
                throw SourceError.missingValue
            }
            store.removeStdValue(resultDesc)
            return manga
        }
    }

    func getChapterList(manga: Manga) async throws -> [Chapter] {
        let store = source.globalStore
        return try await exec.run {
            let mangaDescriptor = store.storeStdValue(manga)
            defer { store.removeStdValue(mangaDescriptor) }
            store.chapterCounter = 0
            store.currentManga = manga.id
            let desc: Int32
            do {
                desc = try store.vm.call("get_chapter_list", mangaDescriptor)
            } catch {
                store.chapterCounter = 0
                throw error
            }
            store.chapterCounter = 0
            guard desc >= 0, var chapters = store.readStdValue(desc) as? [Chapter] else {
                store.removeStdValue(desc)
                throw SourceError.vmCallFailed("get_chapter_list")
            }
            store.removeStdValue(desc)
            for i in 0..<chapters.count { chapters[i].mangaId = manga.id }
            return chapters
        }
    }

    func getPageList(chapter: Chapter) async throws -> [Page] {
        let store = source.globalStore
        return try await exec.run {
            let chapterDescriptor = store.storeStdValue(chapter)
            defer { store.removeStdValue(chapterDescriptor) }
            let desc = try store.vm.call("get_page_list", chapterDescriptor)
            guard desc >= 0, var pages = store.readStdValue(desc) as? [Page] else {
                store.removeStdValue(desc)
                throw SourceError.vmCallFailed("get_page_list")
            }
            store.removeStdValue(desc)
            for i in 0..<pages.count { pages[i].chapterId = chapter.id }
            return pages
        }
    }

    func getImageRequest(url: String) async throws -> WasmRequestObject {
        let store = source.globalStore
        return try await exec.run {
            store.requestsPointer += 1
            var request = WasmRequestObject(id: store.requestsPointer)
            guard !url.isEmpty else { return request }
            request.URL = url
            request.headers["User-Agent"] = WasmNet.defaultUserAgent
            if let u = URL(string: url),
               let cookies = HTTPCookie.requestHeaderFields(with: HTTPCookieStorage.shared.cookies(for: u) ?? [])["Cookie"] {
                request.headers["Cookie"] = cookies
            }
            store.requests[store.requestsPointer] = request
            try? store.vm.call("modify_image_request", Int32(request.id))
            guard let req = store.requests[request.id] else { throw SourceError.missingValue }
            store.requests.removeValue(forKey: request.id)
            return req
        }
    }

    func handleUrl(url: String) async throws -> DeepLink {
        let store = source.globalStore
        return try await exec.run {
            let urlDescriptor = store.storeStdValue(url)
            defer { store.removeStdValue(urlDescriptor) }
            let desc = try store.vm.call("handle_url", urlDescriptor)
            guard desc >= 0, let deepLink = store.readStdValue(desc) as? DeepLink else {
                store.removeStdValue(desc)
                throw SourceError.missingValue
            }
            store.removeStdValue(desc)
            if let manga = deepLink.manga { deepLink.chapter?.mangaId = manga.id }
            return deepLink
        }
    }

    func handleNotification(notification: String) {
        let store = source.globalStore
        Task {
            _ = try? await exec.run {
                let d = store.storeStdValue(notification)
                try? store.vm.call("handle_notification", d)
                store.removeStdValue(d)
            }
        }
    }
}

// ---------- 串行执行器：VM 调用放到专用 GCD 串行队列（不占 Swift 协作线程池）；超时后跳过排队积压任务 ----------

final class WasmSerialExecutor: @unchecked Sendable {
    private let lock = NSLock()
    private var epoch = 0
    private let queue = DispatchQueue(label: "wasm.exec.serial", qos: .userInitiated)

    func cancelPending() {
        lock.lock()
        epoch += 1
        lock.unlock()
    }

    func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        lock.lock()
        let myEpoch = epoch
        lock.unlock()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            let once = WasmOnceCont<T>(cont)
            queue.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stale = (self.epoch != myEpoch)
                self.lock.unlock()
                if stale {
                    once.finish(.failure(SourceActor.SourceError.cancelled))
                    return
                }
                do { once.finish(.success(try work())) } catch { once.finish(.failure(error)) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 35) { [weak self, weak once] in
                guard let once else { return }
                self?.cancelPending()
                once.finish(.failure(SourceActor.SourceError.vmTimeout))
            }
        }
    }
}

final class WasmOnceCont<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Error>?

    init(_ c: CheckedContinuation<T, Error>) { self.cont = c }

    func finish(_ r: Result<T, Error>) {
        lock.lock()
        guard let c = cont else { lock.unlock(); return }
        cont = nil
        lock.unlock()
        switch r {
        case .success(let v): c.resume(returning: v)
        case .failure(let e): c.resume(throwing: e)
        }
    }
}
