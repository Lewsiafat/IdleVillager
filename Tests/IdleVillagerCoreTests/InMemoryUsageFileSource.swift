import Foundation
import IdleVillagerCore

/// 供單元測試使用的記憶體內 `UsageFileSource` 實作。
///
/// 不碰觸真實磁碟，並記錄每次 `readBytes` 的目標路徑與起始位元組位移，
/// 方便測試驗證「未變動不重讀」與「檔案長大只讀新增區段」的增量讀取行為。
final class InMemoryUsageFileSource: UsageFileSource, @unchecked Sendable {
    struct ReadCall: Equatable, Sendable {
        var url: URL
        var offset: UInt64
    }

    private struct StoredFile {
        var data: Data
        var modificationDate: Date?
    }

    private let lock = NSLock()
    private var directories: Set<String> = []
    private var files: [URL: StoredFile] = [:]
    private var recordedReads: [ReadCall] = []

    init(directories: [URL] = []) {
        for directory in directories {
            self.directories.insert(Self.normalizedDirectoryPath(directory))
        }
    }

    func createDirectory(_ directory: URL) {
        lock.lock()
        directories.insert(Self.normalizedDirectoryPath(directory))
        lock.unlock()
    }

    func removeDirectory(_ directory: URL) {
        let prefix = Self.normalizedDirectoryPath(directory)
        lock.lock()
        directories.remove(prefix)
        for url in Array(files.keys) where Self.isUnder(url, directoryPath: prefix) {
            files.removeValue(forKey: url)
        }
        lock.unlock()
    }

    func writeFile(at url: URL, content: String, modificationDate: Date?) {
        writeFile(at: url, data: Data(content.utf8), modificationDate: modificationDate)
    }

    func writeFile(at url: URL, data: Data, modificationDate: Date?) {
        let normalized = url.standardizedFileURL
        lock.lock()
        files[normalized] = StoredFile(data: data, modificationDate: modificationDate)
        lock.unlock()
    }

    func appendToFile(at url: URL, content: String, modificationDate: Date?) {
        let normalized = url.standardizedFileURL
        lock.lock()
        var existing = files[normalized]?.data ?? Data()
        existing.append(Data(content.utf8))
        files[normalized] = StoredFile(data: existing, modificationDate: modificationDate)
        lock.unlock()
    }

    func removeFile(at url: URL) {
        let normalized = url.standardizedFileURL
        lock.lock()
        files.removeValue(forKey: normalized)
        lock.unlock()
    }

    func fileData(at url: URL) -> Data? {
        let normalized = url.standardizedFileURL
        lock.lock()
        defer { lock.unlock() }
        return files[normalized]?.data
    }

    var readCalls: [ReadCall] {
        lock.lock()
        defer { lock.unlock() }
        return recordedReads
    }

    func clearReadCalls() {
        lock.lock()
        recordedReads.removeAll()
        lock.unlock()
    }

    func listFiles(in directory: URL, matching filter: UsageFileFilter) -> [UsageFileEntry]? {
        let dirPath = Self.normalizedDirectoryPath(directory)
        lock.lock()
        defer { lock.unlock() }

        guard directories.contains(dirPath) else {
            return nil
        }

        var entries: [UsageFileEntry] = []
        for (url, stored) in files {
            guard Self.isUnder(url, directoryPath: dirPath) else { continue }
            guard filter.matches(url: url, modificationDate: stored.modificationDate) else { continue }
            entries.append(
                UsageFileEntry(
                    url: url,
                    fileSize: UInt64(stored.data.count),
                    modificationDate: stored.modificationDate
                )
            )
        }
        return entries.sorted { $0.url.path < $1.url.path }
    }

    func readBytes(from url: URL, startingAt offset: UInt64) -> Data? {
        let normalized = url.standardizedFileURL
        lock.lock()
        defer { lock.unlock() }

        recordedReads.append(ReadCall(url: normalized, offset: offset))
        guard let stored = files[normalized] else {
            return nil
        }
        if offset >= UInt64(stored.data.count) {
            return Data()
        }
        let startIndex = stored.data.index(stored.data.startIndex, offsetBy: Int(offset))
        return Data(stored.data[startIndex..<stored.data.endIndex])
    }

    private static func normalizedDirectoryPath(_ directory: URL) -> String {
        let path = directory.standardizedFileURL.path
        return path.hasSuffix("/") ? path : path + "/"
    }

    private static func isUnder(_ url: URL, directoryPath: String) -> Bool {
        url.standardizedFileURL.path.hasPrefix(directoryPath)
    }
}
