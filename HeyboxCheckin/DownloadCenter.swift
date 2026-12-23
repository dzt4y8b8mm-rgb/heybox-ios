import Foundation

/// 下载目录里的一个文件。
struct DownloadItem: Identifiable {
    var id: String { url.path }
    let url: URL
    let sizeText: String
    let date: Date

    var name: String { url.lastPathComponent }

    var dateText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

/// 应用内下载的 IPA 都放 `Documents/Downloads`，文件 App 里也能看到（已开 UIFileSharingEnabled）。
enum DownloadStore {

    static var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base
    }

    static func items() -> [DownloadItem] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )) ?? []

        return urls.compactMap { url -> DownloadItem? in
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true { return nil }
            let size = values?.fileSize ?? 0
            let date = values?.contentModificationDate ?? Date.distantPast
            return DownloadItem(url: url, sizeText: byteText(size), date: date)
        }
        .sorted { $0.date > $1.date }
    }

    /// 同名文件不覆盖，自动加 `-2`、`-3`。
    static func uniqueURL(for name: String) -> URL {
        let safe = name.isEmpty ? "download.ipa" : name
        var candidate = directory.appendingPathComponent(safe)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            candidate = directory.appendingPathComponent(next)
            index += 1
            if index > 999 { break }
        }
        return candidate
    }

    static func delete(_ item: DownloadItem) {
        try? FileManager.default.removeItem(at: item.url)
    }

    static func byteText(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB]
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

/// 应用内下载器。进度、完成回调都回到主线程。
final class DownloadCenter: NSObject, ObservableObject {

    static let shared = DownloadCenter()

    struct Active: Equatable {
        var name: String
        /// 0…1；-1 表示服务器没给总长度，只能显示转圈。
        var progress: Double
    }

    @Published private(set) var active: Active?
    @Published private(set) var storedCount = 0

    private var session: URLSession!
    private var task: URLSessionDownloadTask?
    private var targetName = ""
    private var finished: Result<URL, Error>?
    private var onFinish: ((Result<URL, Error>) -> Void)?

    private override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        refreshStoredCount()
    }

    var isDownloading: Bool { active != nil }

    func refreshStoredCount() {
        storedCount = DownloadStore.items().count
    }

    func download(from url: URL, filename: String? = nil, completion: ((Result<URL, Error>) -> Void)? = nil) {
        guard active == nil else {
            completion?(.failure(NSError(domain: "盒签", code: -1, userInfo: [NSLocalizedDescriptionKey: "已经在下一个了，等它下完"])))
            return
        }
        let raw = filename ?? url.lastPathComponent
        targetName = raw.isEmpty ? "download.ipa" : raw
        onFinish = completion
        finished = nil
        active = Active(name: targetName, progress: -1)

        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("HeyboxCheckin-iOS", forHTTPHeaderField: "User-Agent")
        let t = session.downloadTask(with: request)
        task = t
        LogStore.info("download", "开始下载 \(targetName)")
        t.resume()
    }

    func cancel() {
        guard task != nil else { return }
        LogStore.warn("download", "取消下载 \(targetName)")
        task?.cancel()
    }
}

extension DownloadCenter: URLSessionDownloadDelegate {

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let progress: Double
        if totalBytesExpectedToWrite > 0 {
            progress = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        } else {
            progress = -1
        }
        if var current = active {
            current.progress = progress
            active = current
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // 这个临时文件在回调返回后就被系统删掉，必须当场搬走。
        do {
            let destination = DownloadStore.uniqueURL(for: targetName)
            try FileManager.default.moveItem(at: location, to: destination)
            finished = .success(destination)
        } catch {
            finished = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let callback = onFinish
        onFinish = nil
        active = nil
        self.task = nil

        if let error {
            LogStore.warn("download", "下载失败 \(error.localizedDescription)")
            callback?(.failure(error))
            finished = nil
            return
        }
        if let finished {
            if case .success(let url) = finished {
                LogStore.info("download", "下载完成 \(url.lastPathComponent)")
            }
            callback?(finished)
        }
        finished = nil
        refreshStoredCount()
    }
}
