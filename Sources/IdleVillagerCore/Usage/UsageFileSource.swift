import Foundation

/// 描述單一用量紀錄檔的中繼資料，由 `UsageFileSource` 回傳。
public struct UsageFileEntry: Hashable, Sendable {
    public var url: URL
    public var fileSize: UInt64
    public var modificationDate: Date?

    public init(url: URL, fileSize: UInt64, modificationDate: Date? = nil) {
        self.url = url
        self.fileSize = fileSize
        self.modificationDate = modificationDate
    }
}

/// 篩選用量紀錄檔的條件（檔名前綴、副檔名與修改時間下限）。
public struct UsageFileFilter: Hashable, Sendable {
    public var filenamePrefix: String?
    public var pathExtension: String?
    public var modifiedSince: Date?

    public init(
        filenamePrefix: String? = nil,
        pathExtension: String? = nil,
        modifiedSince: Date? = nil
    ) {
        self.filenamePrefix = filenamePrefix
        self.pathExtension = pathExtension
        self.modifiedSince = modifiedSince
    }

    /// 判斷指定檔案與修改時間是否符合篩選條件。
    public func matches(url: URL, modificationDate: Date?) -> Bool {
        if let pathExtension, url.pathExtension != pathExtension {
            return false
        }
        if let filenamePrefix, !url.lastPathComponent.hasPrefix(filenamePrefix) {
            return false
        }
        if let modifiedSince, let modificationDate, modificationDate < modifiedSince {
            return false
        }
        return true
    }
}

/// 用量檔案來源介面（Seam）：隔離目錄列舉與位元組區段讀取的檔案系統 I/O。
///
/// 正式環境由 App 層的 `FileSystemUsageFileSource` 實作，測試可注入記憶體實作；
/// Core 內的用量 Provider 與增量快取皆透過此介面讀取，不直接呼叫 `FileManager` 或 `FileHandle`。
public protocol UsageFileSource: Sendable {
    /// 列出指定根目錄下符合條件的一般檔案；若根目錄不存在或不是目錄，回傳 `nil`。
    func listFiles(in directory: URL, matching filter: UsageFileFilter) -> [UsageFileEntry]?

    /// 從指定檔案的 `offset` 位元組起讀取至檔尾；若檔案無法開啟或讀取失敗，回傳 `nil`。
    func readBytes(from url: URL, startingAt offset: UInt64) -> Data?
}

/// 供 `ClaudeUsageProvider` 與 `CodexUsageProvider` 共用的位元組位移增量檔案快取。
///
/// 每個檔案記錄上次的大小、修改時間、最後一個完整換行位元組位移（`byteOffset`），
/// 以及完整換行區段與尚未換行尾部的各自解析狀態。檔案長大時只從 `byteOffset` 往後讀取新增位元組；
/// 檔案未變動時完全不讀檔；檔案被截斷或重寫時從頭讀取；檔案消失時清除快取。
struct IncrementalUsageFileCache<State: Sendable>: Sendable {
    struct Entry: Sendable {
        var fileSize: UInt64
        var modificationDate: Date?
        /// 已解析完畢、以換行結尾的最後位元組位移。
        var byteOffset: UInt64
        /// 來自完整換行區段的累積狀態。
        var completeState: State
        /// 來自尚未換行尾部的狀態（下次增量讀取時會被重新解析並覆蓋）。
        var trailingState: State?
    }

    private(set) var entries: [URL: Entry] = [:]
    private(set) var cachedDayStart: Date?

    mutating func removeAll() {
        entries.removeAll()
    }

    /// 跨日時對所有快取項目執行裁剪，避免昨日資料殘留在記憶體中。
    mutating func pruneIfDayChanged(
        dayStart: Date,
        prune: (inout State, Date) -> Void
    ) {
        guard cachedDayStart != dayStart else { return }
        cachedDayStart = dayStart

        for (url, var entry) in entries {
            prune(&entry.completeState, dayStart)
            if var trailing = entry.trailingState {
                prune(&trailing, dayStart)
                entry.trailingState = trailing
            }
            entries[url] = entry
        }
    }

    /// 依最新列出的檔案清單同步快取：未變更者跳過、長大者增量讀取、新檔或截斷者從頭讀取、消失者移除。
    mutating func sync(
        files: [UsageFileEntry],
        fileSource: any UsageFileSource,
        makeInitialState: (URL) -> State,
        applyChunk: (inout State, Data, URL) -> Void
    ) {
        var seenURLs: Set<URL> = []
        seenURLs.reserveCapacity(files.count)

        for file in files {
            let url = file.url.standardizedFileURL
            seenURLs.insert(url)
            updateEntry(
                for: file,
                normalizedURL: url,
                fileSource: fileSource,
                makeInitialState: makeInitialState,
                applyChunk: applyChunk
            )
        }

        for cachedURL in entries.keys where !seenURLs.contains(cachedURL) {
            entries.removeValue(forKey: cachedURL)
        }
    }

    /// 依穩定路徑順序將所有快取項目轉為呼叫端需要的結果陣列。
    func mapSortedEntries<T>(_ transform: (URL, State, State?) -> T) -> [T] {
        entries
            .sorted { $0.key.path < $1.key.path }
            .map { url, entry in
                transform(url, entry.completeState, entry.trailingState)
            }
    }

    private mutating func updateEntry(
        for file: UsageFileEntry,
        normalizedURL url: URL,
        fileSource: any UsageFileSource,
        makeInitialState: (URL) -> State,
        applyChunk: (inout State, Data, URL) -> Void
    ) {
        if var existing = entries[url] {
            if existing.fileSize == file.fileSize,
               existing.modificationDate == file.modificationDate
            {
                return
            }

            if file.fileSize >= existing.fileSize, existing.byteOffset <= file.fileSize {
                guard let chunk = fileSource.readBytes(from: url, startingAt: existing.byteOffset) else {
                    return
                }
                let split = Self.splitAtLastNewline(chunk)
                if !split.complete.isEmpty {
                    applyChunk(&existing.completeState, split.complete, url)
                    existing.byteOffset += UInt64(split.completeByteCount)
                }

                if split.trailing.isEmpty {
                    existing.trailingState = nil
                } else {
                    var trailing = makeInitialState(url)
                    applyChunk(&trailing, split.trailing, url)
                    existing.trailingState = trailing
                }

                existing.fileSize = file.fileSize
                existing.modificationDate = file.modificationDate
                entries[url] = existing
                return
            }
        }

        // 新檔案或檔案被截斷／重寫：從頭讀取並建立快取。
        guard let data = fileSource.readBytes(from: url, startingAt: 0) else {
            entries.removeValue(forKey: url)
            return
        }

        let split = Self.splitAtLastNewline(data)
        var complete = makeInitialState(url)
        if !split.complete.isEmpty {
            applyChunk(&complete, split.complete, url)
        }

        var trailing: State?
        if !split.trailing.isEmpty {
            var trailingState = makeInitialState(url)
            applyChunk(&trailingState, split.trailing, url)
            trailing = trailingState
        }

        entries[url] = Entry(
            fileSize: file.fileSize,
            modificationDate: file.modificationDate,
            byteOffset: UInt64(split.completeByteCount),
            completeState: complete,
            trailingState: trailing
        )
    }

    private static func splitAtLastNewline(_ data: Data) -> (complete: Data, trailing: Data, completeByteCount: Int) {
        guard let lastNewlineIndex = data.lastIndex(of: 0x0A) else {
            return (Data(), data, 0)
        }
        let splitIndex = data.index(after: lastNewlineIndex)
        let complete = Data(data[data.startIndex..<splitIndex])
        let trailing = Data(data[splitIndex..<data.endIndex])
        return (complete, trailing, complete.count)
    }
}
