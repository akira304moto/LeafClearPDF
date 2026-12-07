import Foundation
import Compression
import CoreML

/// Manages optional downloadable CoreML models stored outside the app bundle
/// under `~/Library/Application Support/LeafClear PDF/Models/`.
/// Downloads directly from upstream Hugging Face (`hugging-mac/pp-doclayout-v3-coreml`, Apache 2.0).
final class ModelManager: NSObject, URLSessionDownloadDelegate {
    static let shared = ModelManager()
    static let didChangeNotification = Notification.Name("LeafClearModelManagerDidChange")

    static let layoutModelName = "PPDocLayoutV3.mlmodelc"
    static let hfRepoID = "hugging-mac/pp-doclayout-v3-coreml"

    static var layoutModelDownloadURL: URL {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "LeafClearLayoutModelURL") as? String,
           let url = URL(string: raw) {
            return url
        }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "huggingface.co"
        comps.path = "/\(hfRepoID)"
        return comps.url!
    }

    struct HFFileEntry: Equatable {
        let path: String
        let size: Int64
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
    private var hfDataTask: URLSessionDataTask?
    private var downloadCancelled = false

    // Multi-file Hugging Face download state (guarded by stateLock)
    private var hfQueue: [HFFileEntry] = []
    private var hfIndex: Int = 0
    private var hfBaseResolveURL: URL?
    private var hfStageDir: URL?
    private var hfPrefix: String = ""
    private var hfKind: String = ""
    private var hfTotalBytes: Int64 = 0
    private var hfCompletedBytes: Int64 = 0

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

    var isInstalledInAppSupport: Bool {
        Self.isValidModelDirectory(Self.layoutModelURL)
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

        if isInstalledInAppSupport {
            let bytes = Self.directorySize(at: Self.layoutModelURL)
            setState(.installed(sizeBytes: bytes))
        } else {
            setState(.notInstalled)
        }
    }

    private func resetHFStateLocked() {
        if let dir = hfStageDir {
            try? FileManager.default.removeItem(at: dir)
        }
        hfQueue = []
        hfIndex = 0
        hfBaseResolveURL = nil
        hfStageDir = nil
        hfPrefix = ""
        hfKind = ""
        hfTotalBytes = 0
        hfCompletedBytes = 0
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
        resetHFStateLocked()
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
        self.hfDataTask = nil
        stateLock.unlock()

        setState(.downloading(progress: 0, receivedBytes: 0, totalBytes: 0))

        // Direct ZIP archive URL (including file:// in tests or custom mirror URLs)
        if targetURL.pathExtension.lowercased() == "zip" {
            let task = s.downloadTask(with: targetURL)
            stateLock.lock()
            self.downloadTask = task
            stateLock.unlock()
            task.resume()
            return
        }

        // Upstream Hugging Face repository URL: query tree API and download model files directly
        guard let repoID = Self.extractHuggingFaceRepoID(from: targetURL),
              let treeURL = Self.huggingFaceTreeAPIURL(repoID: repoID),
              let resolveBase = Self.huggingFaceResolveBaseURL(repoID: repoID) else {
            setState(.failed("Invalid model repository URL"))
            return
        }

        let dataTask = s.dataTask(with: treeURL) { [weak self] data, response, error in
            guard let self else { return }
            self.stateLock.lock()
            let cancelled = self.downloadCancelled
            self.hfDataTask = nil
            self.stateLock.unlock()
            if cancelled {
                self.refreshState(force: true)
                return
            }
            if let err = error as NSError? {
                if err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled {
                    self.refreshState(force: true)
                } else {
                    self.setState(.failed(err.localizedDescription))
                }
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                self.setState(.failed("HTTP \(http.statusCode)"))
                return
            }
            guard let data else {
                self.setState(.failed("Empty repository response"))
                return
            }
            do {
                let entries = try Self.parseHuggingFaceTreeJSON(data)
                guard let plan = Self.selectModelFiles(from: entries) else {
                    throw NSError(
                        domain: "LeafClearPDF.ModelManager",
                        code: 31,
                        userInfo: [NSLocalizedDescriptionKey: "No CoreML model (.mlmodelc / .mlpackage / .zip) found in \(repoID)"]
                    )
                }
                if plan.kind == "zip", let zipFile = plan.files.first,
                   let zipURL = Self.resolveFileURL(base: resolveBase, relativePath: zipFile.path) {
                    let task = s.downloadTask(with: zipURL)
                    self.stateLock.lock()
                    if self.downloadCancelled {
                        self.stateLock.unlock()
                        self.refreshState(force: true)
                        return
                    }
                    self.downloadTask = task
                    self.stateLock.unlock()
                    task.resume()
                    return
                }

                let stageDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("LeafClearHF-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)

                let totalBytes = plan.files.reduce(Int64(0)) { $0 + max(0, $1.size) }
                self.stateLock.lock()
                if self.downloadCancelled {
                    self.stateLock.unlock()
                    try? FileManager.default.removeItem(at: stageDir)
                    self.refreshState(force: true)
                    return
                }
                self.hfQueue = plan.files
                self.hfIndex = 0
                self.hfBaseResolveURL = resolveBase
                self.hfStageDir = stageDir
                self.hfPrefix = plan.prefix
                self.hfKind = plan.kind
                self.hfTotalBytes = totalBytes
                self.hfCompletedBytes = 0
                self.stateLock.unlock()

                self.startNextHFFileDownload(session: s)
            } catch {
                self.setState(.failed(error.localizedDescription))
            }
        }
        stateLock.lock()
        self.hfDataTask = dataTask
        stateLock.unlock()
        dataTask.resume()
    }

    private func startNextHFFileDownload(session: URLSession) {
        stateLock.lock()
        if downloadCancelled {
            resetHFStateLocked()
            stateLock.unlock()
            refreshState(force: true)
            return
        }
        guard hfIndex < hfQueue.count, let base = hfBaseResolveURL else {
            let stageDir = hfStageDir
            let prefix = hfPrefix
            let kind = hfKind
            hfStageDir = nil
            hfQueue = []
            hfIndex = 0
            hfBaseResolveURL = nil
            stateLock.unlock()
            if let stageDir {
                finalizeHFMultiFileInstall(stageDir: stageDir, prefix: prefix, kind: kind)
            }
            return
        }
        let entry = hfQueue[hfIndex]
        stateLock.unlock()

        guard let fileURL = Self.resolveFileURL(base: base, relativePath: entry.path) else {
            setState(.failed("Invalid model file path: \(entry.path)"))
            return
        }
        let task = session.downloadTask(with: fileURL)
        stateLock.lock()
        self.downloadTask = task
        stateLock.unlock()
        task.resume()
    }

    private func finalizeHFMultiFileInstall(stageDir: URL, prefix: String, kind: String) {
        setState(.installing)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            defer { try? FileManager.default.removeItem(at: stageDir) }
            do {
                let candidate = stageDir.appendingPathComponent(prefix, isDirectory: true)
                if kind == "mlpackage" {
                    try self.installFromMLPackage(candidate)
                } else {
                    try self.installFromDirectory(candidate)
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

    func cancelDownload() {
        stateLock.lock()
        downloadCancelled = true
        let task = downloadTask
        let dTask = hfDataTask
        downloadTask = nil
        hfDataTask = nil
        session?.invalidateAndCancel()
        session = nil
        resetHFStateLocked()
        stateLock.unlock()
        task?.cancel()
        dTask?.cancel()
        refreshState(force: true)
    }

    func importLocalModel(from sourceURL: URL) {
        setState(.installing)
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
                        userInfo: [NSLocalizedDescriptionKey: "Select a .mlmodelc, .mlpackage, or .zip containing PP-DocLayoutV3"]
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
        let target = Self.layoutModelURL
        if FileManager.default.fileExists(atPath: target.path) {
            try? FileManager.default.removeItem(at: target)
        }
        VisionIntelligence.reloadLayoutModel()
        refreshState()
    }

    // MARK: - Hugging Face Helpers

    static func extractHuggingFaceRepoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), host.contains("huggingface.co") else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        return "\(parts[0])/\(parts[1])"
    }

    static func huggingFaceTreeAPIURL(repoID: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "huggingface.co"
        comps.path = "/api/models/\(repoID)/tree/main"
        comps.queryItems = [URLQueryItem(name: "recursive", value: "true")]
        return comps.url
    }

    static func huggingFaceResolveBaseURL(repoID: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "huggingface.co"
        comps.path = "/\(repoID)/resolve/main"
        return comps.url
    }

    static func resolveFileURL(base: URL, relativePath: String) -> URL? {
        var url = base
        for seg in relativePath.split(separator: "/") {
            url.appendPathComponent(String(seg))
        }
        return url
    }

    static func parseHuggingFaceTreeJSON(_ data: Data) throws -> [HFFileEntry] {
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw NSError(domain: "LeafClearPDF.ModelManager", code: 30, userInfo: [NSLocalizedDescriptionKey: "Invalid Hugging Face tree JSON"])
        }
        var out: [HFFileEntry] = []
        for obj in arr {
            guard (obj["type"] as? String) == "file",
                  let path = obj["path"] as? String,
                  !path.isEmpty else { continue }
            let lfsSize = (obj["lfs"] as? [String: Any])?["size"] as? NSNumber
            let rawSize = obj["size"] as? NSNumber
            let sz = (lfsSize ?? rawSize)?.int64Value ?? 0
            out.append(HFFileEntry(path: path, size: sz))
        }
        return out
    }

    static func selectModelFiles(from entries: [HFFileEntry]) -> (kind: String, prefix: String, files: [HFFileEntry])? {
        // 1. Prefer pre-compiled .mlmodelc directory if present in repo
        if let firstC = entries.first(where: { $0.path.contains(".mlmodelc/") }),
           let range = firstC.path.range(of: ".mlmodelc/") {
            let prefix = String(firstC.path[..<range.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let files = entries.filter { $0.path.hasPrefix(prefix + "/") }
            if !files.isEmpty { return ("mlmodelc", prefix, files) }
        }
        // 2. Otherwise select .mlpackage directory (compiled automatically via MLModel.compileModel)
        if let firstP = entries.first(where: { $0.path.contains(".mlpackage/") }),
           let range = firstP.path.range(of: ".mlpackage/") {
            let prefix = String(firstP.path[..<range.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let files = entries.filter { $0.path.hasPrefix(prefix + "/") }
            if !files.isEmpty { return ("mlpackage", prefix, files) }
        }
        // 3. Otherwise fallback to a .zip archive
        if let zipEntry = entries.first(where: { $0.path.lowercased().hasSuffix(".zip") }) {
            return ("zip", zipEntry.path, [zipEntry])
        }
        return nil
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        stateLock.lock()
        let isMulti = !hfQueue.isEmpty
        let doneBefore = hfCompletedBytes
        let totalAll = hfTotalBytes
        stateLock.unlock()

        if isMulti {
            let received = doneBefore + totalBytesWritten
            let expected = max(totalAll, received)
            let prog = expected > 0 ? min(1.0, max(0.0, Double(received) / Double(expected))) : 0.0
            setState(.downloading(progress: prog, receivedBytes: received, totalBytes: expected))
        } else {
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 0
            let prog = expected > 0 ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(expected))) : 0.0
            setState(.downloading(progress: prog, receivedBytes: totalBytesWritten, totalBytes: expected))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            setState(.failed("HTTP \(http.statusCode)"))
            return
        }

        stateLock.lock()
        let isMulti = !hfQueue.isEmpty && hfIndex < hfQueue.count && hfStageDir != nil
        let entry = isMulti ? hfQueue[hfIndex] : nil
        let stageDir = hfStageDir
        stateLock.unlock()

        if isMulti, let entry, let stageDir {
            let outURL = stageDir.appendingPathComponent(entry.path).standardizedFileURL
            guard outURL.path.hasPrefix(stageDir.standardizedFileURL.path) else {
                setState(.failed("Unsafe path in repository: \(entry.path)"))
                return
            }
            do {
                try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: outURL.path) {
                    try FileManager.default.removeItem(at: outURL)
                }
                try FileManager.default.moveItem(at: location, to: outURL)
                let actualSize = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? entry.size
                stateLock.lock()
                hfCompletedBytes += max(entry.size, actualSize)
                hfIndex += 1
                let received = hfCompletedBytes
                let total = max(hfTotalBytes, received)
                stateLock.unlock()
                let prog = total > 0 ? min(1.0, Double(received) / Double(total)) : 0.0
                setState(.downloading(progress: prog, receivedBytes: received, totalBytes: total))
                startNextHFFileDownload(session: session)
            } catch {
                setState(.failed(error.localizedDescription))
            }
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
        if downloadTask === task {
            downloadTask = nil
        }
        let cancelled = downloadCancelled
        stateLock.unlock()

        if let err = error as NSError? {
            if cancelled || (err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled) {
                refreshState(force: true)
            } else {
                setState(.failed(err.localizedDescription))
            }
        }
    }

    // MARK: - Native ZIP Extractor & Model Installation

    private func installFromZip(_ zipURL: URL) throws {
        let fm = FileManager.default
        let stageDir = fm.temporaryDirectory.appendingPathComponent("LeafClearModelStage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageDir) }

        let data = try Data(contentsOf: zipURL, options: .mappedIfSafe)
        try Self.extractZipData(data, to: stageDir)

        if let foundModel = Self.findModelDirectory(in: stageDir) {
            try installFromDirectory(foundModel)
        } else if let foundPackage = Self.findMLPackageDirectory(in: stageDir) {
            try installFromMLPackage(foundPackage)
        } else {
            throw NSError(
                domain: "LeafClearPDF.ModelManager",
                code: 21,
                userInfo: [NSLocalizedDescriptionKey: "PPDocLayoutV3.mlmodelc / .mlpackage not found in archive"]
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

            if entryName.isEmpty || entryName.hasPrefix("__MACOSX/") || entryName.contains("..") {
                continue
            }

            let outURL = destDir.appendingPathComponent(entryName).standardizedFileURL
            guard outURL.path.hasPrefix(destStandard) else { continue }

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
        try fm.copyItem(at: sourceModelDir, to: backup)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.moveItem(at: backup, to: dest)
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

    private static func directorySize(at url: URL) -> Int64 {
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
