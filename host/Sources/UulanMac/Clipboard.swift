import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import UulanAppleCore

/// 从本机剪贴板采集到的原始图片负载：主线程只取字节，转 PNG 放到后台队列执行。
enum ClipboardImagePayload {
    /// 剪贴板已直接包含 PNG 字节流，无需重编码。
    case png(Data)
    /// 剪贴板为 TIFF / JPEG 等其他格式，需在后台队列无损转为 PNG。
    case raw(Data)

    func toPNG() -> Data? {
        switch self {
        case let .png(data):
            return ClipboardImageCodec.isPNG(data) ? data : ClipboardImageCodec.toPNG(data)
        case let .raw(data):
            return ClipboardImageCodec.toPNG(data)
        }
    }
}

/// 剪贴板图片编解码工具（基于 ImageIO，保留 Retina 原生像素尺寸与 DPI）。
enum ClipboardImageCodec {
    private static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    static func isPNG(_ data: Data) -> Bool {
        data.count >= pngMagic.count && data.prefix(pngMagic.count).elementsEqual(pngMagic)
    }

    /// 将 TIFF / JPEG / PNG 等任意受支持的图片数据无损转为 PNG。
    static func toPNG(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        if isPNG(data) { return data }
        return transcode(data, to: UTType.png.identifier as CFString)
    }

    /// 将 PNG 转为 TIFF，供极少数只读 `.tiff` 的传统 AppKit 应用按需读取。
    static func pngToTIFF(_ png: Data) -> Data? {
        guard !png.isEmpty else { return nil }
        return transcode(png, to: UTType.tiff.identifier as CFString)
    }

    private static func transcode(_ data: Data, to uti: CFString) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out as CFMutableData, uti, 1, nil) else { return nil }
        var props: [CFString: Any] = [:]
        if let srcProps = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            if let dpiW = srcProps[kCGImagePropertyDPIWidth] { props[kCGImagePropertyDPIWidth] = dpiW }
            if let dpiH = srcProps[kCGImagePropertyDPIHeight] { props[kCGImagePropertyDPIHeight] = dpiH }
        }
        CGImageDestinationAddImage(dst, cg, props.isEmpty ? nil : (props as CFDictionary))
        guard CGImageDestinationFinalize(dst) else { return nil }
        return out as Data
    }
}

/// 剪贴板 PNG 分片重组器（与 Rust 端 ClipImageRx 协议完全一致）。
struct ClipImageReassembler {
    private var imageId: UInt32 = 0
    private var total = 0
    private var buf = Data()

    mutating func reset() {
        imageId = 0
        total = 0
        buf.removeAll(keepingCapacity: false)
    }

    /// 喂入一条 `CLIP_IMAGE` 载荷（不含首字节 format），拼齐且 PNG 魔数合法后返回完整字节。
    mutating func push(_ payload: [UInt8]) -> Data? {
        var r = Reader(payload)
        guard let id = r.u32(),
              let total32 = r.u32(),
              let offset32 = r.u32()
        else {
            reset()
            return nil
        }
        let total = Int(total32)
        let offset = Int(offset32)
        let chunkLen = r.remaining
        guard id != 0,
              total > 0,
              total <= P.clipImageMax,
              chunkLen > 0,
              chunkLen <= P.clipImageChunk,
              offset >= 0,
              offset <= total - chunkLen
        else {
            reset()
            return nil
        }
        if offset == 0 {
            imageId = id
            self.total = total
            buf = Data(capacity: min(total, 4 << 20))
        }
        guard imageId == id, self.total == total, buf.count == offset else {
            reset()
            return nil
        }
        buf.append(contentsOf: r.b[r.pos...])
        if buf.count == self.total {
            let done = buf
            reset()
            return ClipboardImageCodec.isPNG(done) ? done : nil
        }
        return nil
    }
}

/// 按需为剪贴板图片提供 `.tiff` 格式（主格式 `.png` 已直接写入，避免无谓占用内存）。
private final class LazyTiffPasteboardProvider: NSObject, NSPasteboardItemDataProvider {
    private let pngData: Data

    init(pngData: Data) {
        self.pngData = pngData
        super.init()
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let tiff = ClipboardImageCodec.pngToTIFF(pngData) else { return }
        item.setData(tiff, forType: .tiff)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
}

/// Two-way clipboard sync: plain text, images (PNG) and file announcements both ways.
/// Polls NSPasteboard (macOS has no change notification) and strictly guards against loopback
/// via `changeCount` and `ownFiles`.
final class ClipboardSync {
    private let pb: NSPasteboard
    private let send: (String) -> Void
    private let sendImage: ((ClipboardImagePayload) -> Void)?
    private let sendFiles: (([String]) -> Void)?
    private let onWithdrawLocalFiles: (() -> Void)?
    private let onLocalOverwrite: (() -> Void)?
    private var timer: Timer?
    private var lastChange = 0
    /// The change count of files offered from the other side (staged for the session), or -1.
    private var ownFiles = -1
    /// Whether the most recent local copy we announced was a file list.
    private var announcedLocalFiles = false
    /// 持有当前写入图片的按需 TIFF 提供者，直至剪贴板被下次更新覆盖。
    private var imageProvider: LazyTiffPasteboardProvider?
    private let stopLock = NSLock()
    private var stopped = false
    static let maxBytes = 1 << 20 - 64

    private static let finderNodeRefType = NSPasteboard.PasteboardType("com.apple.finder.noderef")
    private static let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, jpegType]
    private static let richTextOrTableTypes: Set<NSPasteboard.PasteboardType> = [
        .rtf,
        .rtfd,
        .tabularText,
        NSPasteboard.PasteboardType("com.microsoft.Excel.biff12"),
        NSPasteboard.PasteboardType("com.microsoft.Excel.biff8"),
        NSPasteboard.PasteboardType("com.apple.iWork.TSPNativeData"),
    ]

    private var isStopped: Bool {
        stopLock.lock()
        defer { stopLock.unlock() }
        return stopped
    }

    init(
        pasteboard: NSPasteboard = .general,
        send: @escaping (String) -> Void,
        sendImage: ((ClipboardImagePayload) -> Void)? = nil,
        sendFiles: (([String]) -> Void)? = nil,
        onWithdrawLocalFiles: (() -> Void)? = nil,
        onLocalOverwrite: (() -> Void)? = nil
    ) {
        self.pb = pasteboard
        self.send = send
        self.sendImage = sendImage
        self.sendFiles = sendFiles
        self.onWithdrawLocalFiles = onWithdrawLocalFiles
        self.onLocalOverwrite = onLocalOverwrite
    }

    private func onMain(_ f: @escaping () -> Void) {
        if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) }
    }

    func start(checkExistingFiles: Bool = false, skipChangeCount: Int = -1) {
        onMain { [weak self] in
            guard let self, !self.isStopped else { return }
            self.lastChange = self.pb.changeCount
            if checkExistingFiles {
                self.announceExistingFilesIfAny(skipChangeCount: skipChangeCount)
            }
            self.timer?.invalidate()
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.poll() }
            RunLoop.main.add(t, forMode: .common)
            self.timer = t
        }
    }

    func checkExistingFilesNow(skipChangeCount: Int = -1) {
        onMain { [weak self] in
            guard let self else { return }
            self.lastChange = self.pb.changeCount
            self.announceExistingFilesIfAny(skipChangeCount: skipChangeCount)
        }
    }

    private func announceExistingFilesIfAny(skipChangeCount: Int) {
        guard let sendFiles,
              lastChange != ownFiles,
              lastChange != skipChangeCount,
              let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty
        else { return }
        announcedLocalFiles = true
        sendFiles(urls.map(\.path))
    }

    func stop() {
        stopLock.lock()
        stopped = true
        stopLock.unlock()
        onMain { [weak self] in
            guard let self else { return }
            self.timer?.invalidate()
            self.timer = nil
            // Pasted / offered files were staged for the session, which is over: they are gone.
            if self.ownFiles >= 0 && self.pb.changeCount == self.ownFiles {
                self.pb.clearContents()
            }
            self.ownFiles = -1
            self.announcedLocalFiles = false
            self.imageProvider = nil
        }
    }

    /// Synchronously checks the pasteboard on the main thread (e.g. on window activation or before paste).
    func checkNow() {
        onMain { [weak self] in
            self?.poll()
        }
    }

    var isOwnFilesActive: Bool {
        ownFiles >= 0 && pb.changeCount == ownFiles
    }

    private func poll() {
        guard !isStopped else { return }
        let cc = pb.changeCount
        guard cc != lastChange else { return }
        lastChange = cc
        // Never inspect pasteboard objects if this change was our own RemoteClipFilesOffer,
        // otherwise readObjects would trigger NSPasteboardItemDataProvider prematurely.
        if cc == ownFiles { return }
        ownFiles = -1
        imageProvider = nil
        onLocalOverwrite?()

        let items = pb.pasteboardItems ?? []
        let hasFinderRef = items.contains { $0.types.contains(Self.finderNodeRefType) }
        let directPng = pb.data(forType: .png).flatMap { $0.isEmpty ? nil : $0 }

        // Finder 复制的文件（含 .png 图片文件）优先走文件剪贴板以保留文件名；
        // 但若是非 Finder 工具（如截图软件）同时写入了临时 fileURL 与 PNG 位图，则优先走图片剪贴板。
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty,
           (hasFinderRef || directPng == nil || sendImage == nil) {
            if let sendFiles {
                announcedLocalFiles = true
                sendFiles(urls.map(\.path))
            } else if announcedLocalFiles {
                announcedLocalFiles = false
                onWithdrawLocalFiles?()
            }
            return
        }

        if let sendImage, let imagePayload = extractImage(items: items, directPng: directPng) {
            announcedLocalFiles = false
            sendImage(imagePayload)
            return
        }

        if let s = pb.string(forType: .string), !s.isEmpty, s.utf8.count <= ClipboardSync.maxBytes {
            announcedLocalFiles = false
            send(s)
            return
        }
        if announcedLocalFiles {
            announcedLocalFiles = false
            onWithdrawLocalFiles?()
        }
    }

    /// 识别剪贴板是否以图片为主（避免将 Excel / Numbers / Word 复制表格时附带的 TIFF 预览误判为图片）。
    private func extractImage(items: [NSPasteboardItem], directPng: Data?) -> ClipboardImagePayload? {
        let payload: ClipboardImagePayload?
        if let png = directPng {
            payload = .png(png)
        } else if let tiff = pb.data(forType: .tiff), !tiff.isEmpty {
            payload = .raw(tiff)
        } else if let jpeg = pb.data(forType: Self.jpegType), !jpeg.isEmpty {
            payload = .raw(jpeg)
        } else {
            return nil
        }

        let text = pb.string(forType: .string)
        guard let text, !text.isEmpty else {
            return payload
        }
        // 同时存在非空纯文本时：若带有富文本/表格类型，优先保留文本同步（如 Excel / Numbers 复制表格）
        let allTypes = Set(items.flatMap(\.types))
        if !allTypes.isDisjoint(with: Self.richTextOrTableTypes) {
            return nil
        }
        if directPng != nil {
            return payload
        }
        if let firstTypes = items.first?.types,
           let imgIdx = firstTypes.firstIndex(where: { Self.imageTypes.contains($0) }),
           let strIdx = firstTypes.firstIndex(of: .string),
           imgIdx < strIdx {
            return payload
        }
        return nil
    }

    /// Text that arrived from the other side.
    func apply(_ text: String) {
        onMain { [weak self] in
            guard let self else { return }
            self.imageProvider = nil
            self.pb.clearContents()
            self.pb.setString(text, forType: .string)
            self.lastChange = self.pb.changeCount
            self.ownFiles = -1
            self.announcedLocalFiles = false
        }
    }

    /// 对端同步过来的 PNG 图片：直接写入 `.png`，并按需提供 `.tiff` 兼容老应用，严格防回环。
    func applyImage(_ pngData: Data) {
        guard !pngData.isEmpty, ClipboardImageCodec.isPNG(pngData) else { return }
        onMain { [weak self] in
            self?.writeImageNow(pngData)
        }
    }

    fileprivate func writeImageNow(_ pngData: Data) {
        let item = NSPasteboardItem()
        let provider = LazyTiffPasteboardProvider(pngData: pngData)
        item.setData(pngData, forType: .png)
        item.setDataProvider(provider, forTypes: [.tiff])
        pb.clearContents()
        pb.writeObjects([item])
        imageProvider = provider
        lastChange = pb.changeCount
        ownFiles = -1
        announcedLocalFiles = false
    }

    fileprivate func pollNowForTest() {
        poll()
    }

    fileprivate func syncLastChangeForTest() {
        lastChange = pb.changeCount
    }

    /// Main thread, right after we wrote the pasteboard ourselves: not a copy to sync. `stagedFiles`:
    /// files offered from the other side, taken off the pasteboard again when the session ends.
    func markOwn(stagedFiles: Bool = false) {
        imageProvider = nil
        lastChange = pb.changeCount
        if stagedFiles {
            ownFiles = lastChange
            announcedLocalFiles = false
        }
    }
}

/// Files copied on the remote computer, offered lazily on a Mac pasteboard: one item per
/// copied file or folder, whose file URL is fetched on demand into a staged folder when pasted.
/// Shared by both the Mac viewer (H->C) and the Mac host (C->H).
final class RemoteClipFilesOffer: NSObject, NSPasteboardItemDataProvider {
    let clipId: UInt32
    let items: [NSPasteboardItem]
    private let fetcher: (UInt32) -> Result<[String], ViewerError>
    private let onFetched: ((UInt32, [String]) -> Void)?
    private let onError: (String) -> Void
    private let lock = NSLock()
    private var fetching = false
    private var withdrawn = false
    private var attempt = 0
    private var cachedPaths: [String]?
    private var lastErrorAt: TimeInterval = 0

    /// Asks clipboard managers not to read (and so fetch) what was only copied (nspasteboard.org).
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    init(
        clipId: UInt32,
        count: Int,
        preCachedPaths: [String]? = nil,
        fetcher: @escaping (UInt32) -> Result<[String], ViewerError>,
        onFetched: ((UInt32, [String]) -> Void)? = nil,
        onError: @escaping (String) -> Void
    ) {
        self.clipId = clipId
        self.cachedPaths = preCachedPaths
        self.fetcher = fetcher
        self.onFetched = onFetched
        self.onError = onError
        self.items = (0..<count).map { _ in NSPasteboardItem() }
        super.init()
        for it in items {
            it.setDataProvider(self, forTypes: [.fileURL])
            it.setData(Data(), forType: Self.transientType)
        }
    }

    func withdraw() {
        lock.lock()
        withdrawn = true
        lock.unlock()
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .fileURL,
              let i = items.firstIndex(where: { $0 === item }),
              let paths = fetch(),
              i < paths.count
        else { return }
        item.setString(URL(fileURLWithPath: paths[i]).absoluteString, forType: .fileURL)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}

    /// Fetches the copied items on demand (or returns cached staged paths immediately on repeat paste).
    func fetch() -> [String]? {
        var shouldStart = false
        var waitGen = 0
        lock.lock()
        if withdrawn {
            lock.unlock()
            return nil
        }
        if let paths = cachedPaths, !paths.isEmpty,
           paths.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) {
            lock.unlock()
            return paths
        }
        cachedPaths = nil
        let now = Date().timeIntervalSince1970
        // Multiple NSPasteboardItems are queried sequentially within a single paste action:
        // do not re-trigger fetch or duplicate errors for items 1..N after item 0 just failed.
        if !fetching && lastErrorAt > 0 && (now - lastErrorAt) < 1.5 {
            lock.unlock()
            return nil
        }
        if !fetching {
            fetching = true
            attempt += 1
            shouldStart = true
        }
        waitGen = attempt
        lock.unlock()

        if shouldStart {
            let cid = clipId
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let r = fetcher(cid)
                lock.lock()
                let stillMine = (attempt == waitGen) && !withdrawn
                if stillMine {
                    switch r {
                    case let .success(paths) where !paths.isEmpty:
                        cachedPaths = paths
                        lastErrorAt = 0
                    case .success:
                        lastErrorAt = Date().timeIntervalSince1970
                    case .failure:
                        lastErrorAt = Date().timeIntervalSince1970
                    }
                }
                fetching = false
                lock.unlock()
                switch r {
                case let .success(paths) where !paths.isEmpty:
                    if stillMine { onFetched?(cid, paths) }
                case .success:
                    if stillMine {
                        DispatchQueue.main.async { self.onError("没有可粘贴的文件") }
                    }
                case let .failure(err):
                    if stillMine {
                        log("clip \(cid): fetch failed: \(err)")
                        DispatchQueue.main.async { self.onError(err.description) }
                    }
                }
            }
        }

        while true {
            lock.lock()
            let done = !fetching
            let isWithdrawn = withdrawn
            let paths = cachedPaths
            lock.unlock()
            if isWithdrawn { return nil }
            if done { return paths }
            if Thread.isMainThread {
                if let app = NSApp, app.isRunning {
                    while let ev = app.nextEvent(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged],
                                                  until: nil, inMode: .default, dequeue: true) {
                        app.sendEvent(ev)
                    }
                }
                if !RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.03)) {
                    Thread.sleep(forTimeInterval: 0.02)
                }
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }
}

/// macOS 剪贴板图片自测入口（由 `cargo test -p uulan` 调用，使用隔离命名剪贴板，不污染系统剪贴板）。
/// 成功返回 nil；失败返回错误信息 C 字符串（由调用方用 `ls_free` 释放）。
@_cdecl("ls_clipboard_image_selftest")
public func ls_clipboard_image_selftest() -> UnsafeMutablePointer<CChar>? {
    func fail(_ msg: String) -> UnsafeMutablePointer<CChar>? { strdup(msg) }

    // 1. 生成一张 4x3 RGBA 真实测试 PNG（带 144 DPI 模拟 Retina）
    let width = 4, height = 3
    let cs = CGColorSpaceCreateDeviceRGB()
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for i in 0..<(width * height) {
        pixels[i * 4 + 0] = UInt8((i * 20) & 0xFF)
        pixels[i * 4 + 1] = 0x80
        pixels[i * 4 + 2] = 0xC0
        pixels[i * 4 + 3] = 0xFF
    }
    guard let ctx = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let cg = ctx.makeImage() else {
        return fail("无法创建测试 CGImage")
    }
    let rawPngBuf = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(rawPngBuf, UTType.png.identifier as CFString, 1, nil) else {
        return fail("无法创建 PNG 编码器")
    }
    let dpiProps: [CFString: Any] = [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144]
    CGImageDestinationAddImage(dst, cg, dpiProps as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { return fail("无法生成测试 PNG") }
    let samplePng = rawPngBuf as Data
    guard ClipboardImageCodec.isPNG(samplePng) else { return fail("生成的 PNG 魔数校验失败") }

    // 2. 验证 PNG <-> TIFF 往返转码及尺寸保留
    guard let sampleTiff = ClipboardImageCodec.pngToTIFF(samplePng), !sampleTiff.isEmpty else {
        return fail("PNG -> TIFF 转换失败")
    }
    guard let backPng = ClipboardImageCodec.toPNG(sampleTiff), ClipboardImageCodec.isPNG(backPng) else {
        return fail("TIFF -> PNG 转换失败")
    }
    guard let src = CGImageSourceCreateWithData(backPng as CFData, nil),
          let backImg = CGImageSourceCreateImageAtIndex(src, 0, nil),
          backImg.width == width && backImg.height == height
    else {
        return fail("TIFF -> PNG 像素尺寸未保留")
    }

    // 3. 验证 ClipImageReassembler 多片重组与新图打断
    var rx = ClipImageReassembler()
    let bigPng = samplePng + Data(repeating: 0x5A, count: P.clipImageChunk + 321)
    var off = 0
    var reassembled: Data?
    while off < bigPng.count {
        let end = min(off + P.clipImageChunk, bigPng.count)
        var w = Writer(capacity: 12 + (end - off))
        w.u32(1); w.u32(UInt32(bigPng.count)); w.u32(UInt32(off))
        w.raw(bigPng[off..<end])
        reassembled = rx.push(w.bytes)
        off = end
    }
    guard reassembled == bigPng else { return fail("ClipImageReassembler 多片重组结果不匹配") }

    // 4. 隔离命名 NSPasteboard 验证 applyImage 写入与防回环 + 各场景采集优先级
    let pb = NSPasteboard(name: NSPasteboard.Name("uulan.selftest.clipimg.\(getpid()).\(UUID().uuidString)"))
    defer { pb.releaseGlobally() }

    var gotTexts: [String] = []
    var gotImages: [Data] = []
    var gotFiles: [[String]] = []
    let sync = ClipboardSync(
        pasteboard: pb,
        send: { gotTexts.append($0) },
        sendImage: { if let d = $0.toPNG() { gotImages.append(d) } },
        sendFiles: { gotFiles.append($0) }
    )
    sync.syncLastChangeForTest()

    // 4a. writeImageNow 写入 PNG + 懒提供 TIFF，并校验不回环
    sync.writeImageNow(samplePng)
    guard pb.data(forType: .png) == samplePng else { return fail("applyImage 写入的 .png 数据不匹配") }
    guard let lazyTiff = pb.data(forType: .tiff), !lazyTiff.isEmpty else { return fail("applyImage 按需 .tiff 提供失败") }
    guard let nsImg = NSImage(pasteboard: pb), nsImg.representations.first?.pixelsWide == width else {
        return fail("NSImage(pasteboard:) 无法读取写入的图片")
    }
    sync.pollNowForTest()
    guard gotImages.isEmpty && gotTexts.isEmpty && gotFiles.isEmpty else {
        return fail("applyImage 写入后发生回环")
    }

    // 4b. 模拟 iShot 拷贝纯 PNG 截图
    pb.clearContents()
    pb.setData(samplePng, forType: .png)
    sync.pollNowForTest()
    guard gotImages.count == 1 && gotImages[0] == samplePng && gotTexts.isEmpty && gotFiles.isEmpty else {
        return fail("纯 PNG 截图未能触发 sendImage")
    }

    // 4c. 模拟截图软件仅写 TIFF
    gotImages.removeAll()
    pb.clearContents()
    pb.setData(sampleTiff, forType: .tiff)
    sync.pollNowForTest()
    guard gotImages.count == 1 && ClipboardImageCodec.isPNG(gotImages[0]) else {
        return fail("纯 TIFF 截图未能转码并触发 sendImage")
    }

    // 4d. 模拟非 Finder 截图工具同时写临时 fileURL + public.png
    gotImages.removeAll(); gotFiles.removeAll()
    let tmpItem = NSPasteboardItem()
    tmpItem.setString(URL(fileURLWithPath: "/tmp/ishot-temp.png").absoluteString, forType: .fileURL)
    tmpItem.setData(samplePng, forType: .png)
    pb.clearContents()
    pb.writeObjects([tmpItem])
    sync.pollNowForTest()
    guard gotImages.count == 1 && gotFiles.isEmpty else {
        return fail("非 Finder 临时 fileURL + PNG 未优先识别为图片")
    }

    // 4e. 模拟 Finder 复制文件（含 com.apple.finder.noderef）
    gotImages.removeAll(); gotFiles.removeAll()
    let finderItem = NSPasteboardItem()
    finderItem.setString(URL(fileURLWithPath: "/tmp/photo.png").absoluteString, forType: .fileURL)
    finderItem.setData(Data([1, 2, 3]), forType: NSPasteboard.PasteboardType("com.apple.finder.noderef"))
    finderItem.setData(sampleTiff, forType: .tiff)
    pb.clearContents()
    pb.writeObjects([finderItem])
    sync.pollNowForTest()
    guard gotFiles.count == 1 && gotFiles[0] == ["/tmp/photo.png"] && gotImages.isEmpty else {
        return fail("Finder 复制文件未走文件剪贴板")
    }

    // 4f. 模拟 Excel / Numbers 复制表格（同时有 .string + .tabularText + .tiff）
    gotImages.removeAll(); gotTexts.removeAll()
    let excelItem = NSPasteboardItem()
    excelItem.setString("A\tB\n1\t2", forType: .string)
    excelItem.setString("A\tB\n1\t2", forType: .tabularText)
    excelItem.setData(sampleTiff, forType: .tiff)
    pb.clearContents()
    pb.writeObjects([excelItem])
    sync.pollNowForTest()
    guard gotTexts == ["A\tB\n1\t2"] && gotImages.isEmpty else {
        return fail("表格复制被误判为图片而非文本")
    }

    return nil
}
