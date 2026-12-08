import Foundation
import Compression
import CoreML

/// Manages optional downloadable CoreML models stored outside the app bundle
/// under `~/Library/Application Support/LeafClear PDF/Models/`.
/// Downloads the compiled PP-DocLayoutV4 model archive from `Models/` in the GitHub repository (`main`).
final class ModelManager: NSObject, URLSessionDownloadDelegate {
    static let shared = ModelManager()
    static let didChangeNotification = Notification.Name("LeafClearModelManagerDidChange")

    static let layoutModelName = "PPDocLayoutV4.mlmodelc"
    static let githubRepo = "akira304moto/LeafClearPDF"
    static let releaseAssetName = "PPDocLayoutV4-mlmodelc.zip"

    static var layoutModelDownloadURL: URL {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "LeafClearLayoutModelURL") as? String,
           let url = URL(string: raw) {
            return url
        }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "github.com"
        comps.path = "/\(githubRepo)/raw/main/Models/\(releaseAssetName)"
        return comps.url!
    }

    enum State: Equatable {
        case notInstalled
        case downloading(progress: Double, receivedBytes: Int64, totalBytes: Int64)
        case installing
        case installed(sizeBytes: Int64)
        case failed(String)
    }

    private let stateLock = NSLock()
    private var _state: State = .notInstalled
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var downloadCancelled = false
    private var lastProgressNotifyTime: CFAbsoluteTime = 0
    private var lastProgressNotifiedFrac: Double = -1

    var state: State {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _state
    }

    static var modelsDirectoryOverride: URL? = nil

    static var modelsDirectory: URL {
        if let override = modelsDirectoryOverride { return override }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("LeafClear PDF", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    static var layoutModelURL: URL {
        modelsDirectory.appendingPathComponent(layoutModelName, isDirectory: true)
    }

    static var activeInstalledModelURL: URL? {
        isValidModelDirectory(layoutModelURL) ? layoutModelURL : nil
    }

    var isInstalledInAppSupport: Bool {
        Self.activeInstalledModelURL != nil
    }

    private override init() {
        super.init()
        refreshState()
    }

    private func setState(_ newState: State) {
        stateLock.lock()
        _state = newState
        stateLock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    func refreshState(force: Bool = false) {
        if !force {
            stateLock.lock()
            let busy: Bool
            switch _state {
            case .downloading, .installing: busy = true
            default: busy = false
            }
            stateLock.unlock()
            if busy { return }
        }

        if let activeURL = Self.activeInstalledModelURL {
            let bytes = Self.directorySize(at: activeURL)
            setState(.installed(sizeBytes: bytes))
        } else {
            setState(.notInstalled)
        }
    }

    func startDownload(from customURL: URL? = nil) {
        stateLock.lock()
        if case .downloading = _state {
            stateLock.unlock()
            return
        }
        if case .installing = _state {
            stateLock.unlock()
            return
        }
        downloadCancelled = false
        lastProgressNotifyTime = 0
        lastProgressNotifiedFrac = -1
        stateLock.unlock()

        let targetURL = customURL ?? Self.layoutModelDownloadURL
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = true
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 1800
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)

        stateLock.lock()
        self.session?.invalidateAndCancel()
        self.session = s
        self.downloadTask = nil
        stateLock.unlock()

        setState(.downloading(progress: 0, receivedBytes: 0, totalBytes: 0))

        let task = s.downloadTask(with: targetURL)
        stateLock.lock()
        self.downloadTask = task
        stateLock.unlock()
        task.resume()
    }

    func cancelDownload() {
        stateLock.lock()
        downloadCancelled = true
        let task = downloadTask
        downloadTask = nil
        session?.invalidateAndCancel()
        session = nil
        stateLock.unlock()
        task?.cancel()
        refreshState(force: true)
    }

    func importLocalModel(from sourceURL: URL) {
        stateLock.lock()
        switch _state {
        case .downloading, .installing:
            stateLock.unlock()
            return
        default:
            break
        }
        _state = .installing
        stateLock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let ext = sourceURL.pathExtension.lowercased()
                if ext == "zip" {
                    try self.installFromZip(sourceURL)
                } else if ext == "mlmodelc", Self.isValidModelDirectory(sourceURL) {
                    try self.installFromDirectory(sourceURL)
                } else if ext == "mlpackage", Self.isValidMLPackageDirectory(sourceURL) {
                    try self.installFromMLPackage(sourceURL)
                } else if let foundC = Self.findModelDirectory(in: sourceURL) {
                    try self.installFromDirectory(foundC)
                } else if let foundP = Self.findMLPackageDirectory(in: sourceURL) {
                    try self.installFromMLPackage(foundP)
                } else {
                    throw NSError(
                        domain: "LeafClearPDF.ModelManager",
                        code: 10,
                        userInfo: [NSLocalizedDescriptionKey: "Select a .mlmodelc, .mlpackage, or .zip containing PP-DocLayoutV4"]
                    )
                }
                VisionIntelligence.reloadLayoutModel()
                VisionIntelligence.warmUpInBackground()
                let bytes = Self.directorySize(at: Self.layoutModelURL)
                self.setState(.installed(sizeBytes: bytes))
            } catch {
                self.setState(.failed(error.localizedDescription))
            }
        }
    }

    func removeInstalledModel() {
        if FileManager.default.fileExists(atPath: Self.layoutModelURL.path) {
            try? FileManager.default.removeItem(at: Self.layoutModelURL)
        }
        VisionIntelligence.reloadLayoutModel()
        refreshState()
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 0
        let prog = expected > 0 ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(expected))) : 0.0
        let now = CFAbsoluteTimeGetCurrent()

        stateLock.lock()
        guard self.downloadTask === downloadTask, !downloadCancelled else {
            stateLock.unlock()
            return
        }
        let shouldNotify = (now - lastProgressNotifyTime >= 0.05)
            || (abs(prog - lastProgressNotifiedFrac) >= 0.01)
            || (expected > 0 && totalBytesWritten >= expected)
        _state = .downloading(progress: prog, receivedBytes: totalBytesWritten, totalBytes: expected)
        if shouldNotify {
            lastProgressNotifyTime = now
            lastProgressNotifiedFrac = prog
        }
        stateLock.unlock()

        if shouldNotify {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        stateLock.lock()
        let isCurrent = (self.downloadTask === downloadTask) && !downloadCancelled
        stateLock.unlock()
        guard isCurrent else { return }

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            setState(.failed("HTTP \(http.statusCode)"))
            return
        }

        let tmpZip = FileManager.default.temporaryDirectory
            .appendingPathComponent("LeafClearModel-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: tmpZip)
        } catch {
            setState(.failed(error.localizedDescription))
            return
        }

        setState(.installing)
        defer { try? FileManager.default.removeItem(at: tmpZip) }

        do {
            try installFromZip(tmpZip)
            VisionIntelligence.reloadLayoutModel()
            VisionIntelligence.warmUpInBackground()
            let bytes = Self.directorySize(at: Self.layoutModelURL)
            setState(.installed(sizeBytes: bytes))
        } catch {
            setState(.failed(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        stateLock.lock()
        let isCurrentTask = (downloadTask === task)
        if !isCurrentTask {
            stateLock.unlock()
            return
        }
        downloadTask = nil
        let finishedSession = self.session
        self.session = nil
        let cancelled = downloadCancelled
        stateLock.unlock()

        finishedSession?.finishTasksAndInvalidate()

        if let err = error as NSError? {
            if cancelled || (err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled) {
                refreshState(force: true)
            } else {
                setState(.failed(err.localizedDescription))
            }
        }
    }

    // MARK: - Native ZIP Extractor & Model Installation

    static func extractZipArchive(_ zipURL: URL, to destDir: URL) throws {
        let data = try Data(contentsOf: zipURL, options: .mappedIfSafe)
        try extractZipData(data, to: destDir)
    }

    private func installFromZip(_ zipURL: URL) throws {
        let fm = FileManager.default
        let stageDir = fm.temporaryDirectory.appendingPathComponent("LeafClearModelStage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageDir) }

        try Self.extractZipArchive(zipURL, to: stageDir)

        if let foundModel = Self.findModelDirectory(in: stageDir) {
            try installFromDirectory(foundModel)
        } else if let foundPackage = Self.findMLPackageDirectory(in: stageDir) {
            try installFromMLPackage(foundPackage)
        } else {
            throw NSError(
                domain: "LeafClearPDF.ModelManager",
                code: 21,
                userInfo: [NSLocalizedDescriptionKey: "PPDocLayoutV4 .mlmodelc or .mlpackage not found in archive"]
            )
        }
    }

    private func installFromMLPackage(_ packageURL: URL) throws {
        let compiledURL = try MLModel.compileModel(at: packageURL)
        defer { try? FileManager.default.removeItem(at: compiledURL) }
        try installFromDirectory(compiledURL)
    }

    private static func extractZipData(_ data: Data, to destDir: URL) throws {
        let fm = FileManager.default
        let count = data.count
        guard count >= 22 else {
            throw NSError(domain: "LeafClearPDF.ModelManager", code: 22, userInfo: [NSLocalizedDescriptionKey: "Invalid ZIP archive"])
        }

        func readU16(_ off: Int) -> UInt16 {
            UInt16(data[off]) | (UInt16(data[off + 1]) << 8)
        }
        func readU32(_ off: Int) -> UInt32 {
            UInt32(data[off]) | (UInt32(data[off + 1]) << 8) | (UInt32(data[off + 2]) << 16) | (UInt32(data[off + 3]) << 24)
        }

        let minOff = max(0, count - 65557)
        var eocdOff = -1
        for i in stride(from: count - 22, through: minOff, by: -1) {
            if readU32(i) == 0x06054b50 {
                eocdOff = i
                break
            }
        }
        guard eocdOff >= 0 else {
            throw NSError(domain: "LeafClearPDF.ModelManager", code: 23, userInfo: [NSLocalizedDescriptionKey: "ZIP central directory not found"])
        }

        let totalEntries = Int(readU16(eocdOff + 10))
        var cdOff = Int(readU32(eocdOff + 16))
        let destStandard = destDir.standardizedFileURL.path
        let destPrefix = destStandard.hasSuffix("/") ? destStandard : destStandard + "/"

        for _ in 0..<totalEntries {
            guard cdOff + 46 <= count, readU32(cdOff) == 0x02014b50 else {
                throw NSError(domain: "LeafClearPDF.ModelManager", code: 24, userInfo: [NSLocalizedDescriptionKey: "Corrupt ZIP central directory"])
            }
            let method = readU16(cdOff + 10)
            let compSize = Int(readU32(cdOff + 20))
            let uncompSize = Int(readU32(cdOff + 24))
            let nameLen = Int(readU16(cdOff + 28))
            let extraLen = Int(readU16(cdOff + 30))
            let commentLen = Int(readU16(cdOff + 32))
            let localOff = Int(readU32(cdOff + 42))

            let nameStart = cdOff + 46
            guard nameStart + nameLen <= count else { break }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLen))
            let entryName = String(data: nameData, encoding: .utf8) ?? ""
            cdOff = nameStart + nameLen + extraLen + commentLen

            if entryName.isEmpty || entryName.hasPrefix("__MACOSX/") {
                continue
            }
            let components = entryName.split(separator: "/", omittingEmptySubsequences: true)
            if entryName.hasPrefix("/") || components.contains("..") {
                throw NSError(domain: "LeafClearPDF.ModelManager", code: 29, userInfo: [NSLocalizedDescriptionKey: "Unsafe ZIP path: \(entryName)"])
            }

            let outURL = destDir.appendingPathComponent(entryName).standardizedFileURL
            guard outURL.path == destStandard || outURL.path.hasPrefix(destPrefix) else {
                throw NSError(domain: "LeafClearPDF.ModelManager", code: 29, userInfo: [NSLocalizedDescriptionKey: "Unsafe ZIP path outside destination: \(entryName)"])
            }

            if entryName.hasSuffix("/") {
                try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
                continue
            }

            try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard localOff + 30 <= count, readU32(localOff) == 0x04034b50 else {
                throw NSError(domain: "LeafClearPDF.ModelManager", code: 25, userInfo: [NSLocalizedDescriptionKey: "Corrupt ZIP local header"])
            }
            let lNameLen = Int(readU16(localOff + 26))
            let lExtraLen = Int(readU16(localOff + 28))
            let payloadStart = localOff + 30 + lNameLen + lExtraLen
            let payloadEnd = payloadStart + compSize
            guard payloadEnd <= count else {
                throw NSError(domain: "LeafClearPDF.ModelManager", code: 26, userInfo: [NSLocalizedDescriptionKey: "Truncated ZIP entry"])
            }

            if method == 0 {
                let slice = data.subdata(in: payloadStart..<payloadEnd)
                try slice.write(to: outURL, options: .atomic)
            } else if method == 8 {
                if uncompSize == 0 {
                    try Data().write(to: outURL, options: .atomic)
                } else {
                    var outBuf = Data(count: uncompSize)
                    let decoded = outBuf.withUnsafeMutableBytes { dstRaw -> Int in
                        guard let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                        return data.withUnsafeBytes { srcRaw -> Int in
                            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                            return compression_decode_buffer(
                                dstPtr,
                                uncompSize,
                                srcBase.advanced(by: payloadStart),
                                compSize,
                                nil,
                                COMPRESSION_ZLIB
                            )
                        }
                    }
                    guard decoded == uncompSize else {
                        throw NSError(domain: "LeafClearPDF.ModelManager", code: 27, userInfo: [NSLocalizedDescriptionKey: "Failed to inflate \(entryName)"])
                    }
                    try outBuf.write(to: outURL, options: .atomic)
                }
            } else {
                throw NSError(domain: "LeafClearPDF.ModelManager", code: 28, userInfo: [NSLocalizedDescriptionKey: "Unsupported ZIP method \(method)"])
            }
        }
    }

    private func installFromDirectory(_ sourceModelDir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.modelsDirectory, withIntermediateDirectories: true)
        let dest = Self.layoutModelURL
        let backup = Self.modelsDirectory.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: backup) }
        try fm.copyItem(at: sourceModelDir, to: backup)
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: backup)
        } else {
            try fm.moveItem(at: backup, to: dest)
        }
    }

    private static func findModelDirectory(in root: URL) -> URL? {
        if isValidModelDirectory(root) { return root }
        let direct = root.appendingPathComponent(layoutModelName, isDirectory: true)
        if isValidModelDirectory(direct) { return direct }
        if let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            for item in items {
                if item.pathExtension.lowercased() == "mlmodelc" && isValidModelDirectory(item) {
                    return item
                }
                let nested = item.appendingPathComponent(layoutModelName, isDirectory: true)
                if isValidModelDirectory(nested) { return nested }
            }
        }
        return nil
    }

    private static func findMLPackageDirectory(in root: URL) -> URL? {
        if isValidMLPackageDirectory(root) { return root }
        if let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            for item in items {
                if item.pathExtension.lowercased() == "mlpackage" && isValidMLPackageDirectory(item) {
                    return item
                }
                if let sub = try? FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: [.isDirectoryKey]) {
                    if let hit = sub.first(where: { $0.pathExtension.lowercased() == "mlpackage" && isValidMLPackageDirectory($0) }) {
                        return hit
                    }
                }
            }
        }
        return nil
    }

    static func isValidModelDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let mil = url.appendingPathComponent("model.mil").path
        let core = url.appendingPathComponent("coremldata.bin").path
        return FileManager.default.fileExists(atPath: mil) || FileManager.default.fileExists(atPath: core)
    }

    static func isValidMLPackageDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let manifest = url.appendingPathComponent("Manifest.json").path
        return FileManager.default.fileExists(atPath: manifest)
    }

    static func directorySize(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey]), let sz = vals.fileSize {
                total += Int64(sz)
            }
        }
        return total
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }
}
