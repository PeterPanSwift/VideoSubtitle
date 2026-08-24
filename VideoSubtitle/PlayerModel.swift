//
//  PlayerModel.swift
//  VideoSubtitle
//

import AVFoundation
import Observation

@MainActor
@Observable
final class PlayerModel {
    let player = AVPlayer()

    private(set) var cues: [SubtitleCue] = []
    private(set) var currentCue: SubtitleCue?
    private(set) var videoFileName: String?
    private(set) var subtitleFileName: String?
    private(set) var subtitlesAutoLoaded = false

    var subtitlesEnabled = true

    /// 字幕時間位移（秒）。正值 = 字幕延後顯示，負值 = 提前。
    var subtitleOffset: TimeInterval = 0 {
        didSet { refreshCurrentCue() }
    }

    var errorMessage: String?
    var isShowingError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }

    var hasVideo: Bool { videoFileName != nil }

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var accessedVideoURL: URL?
    @ObservationIgnored private var currentVideoURL: URL?
    @ObservationIgnored private var authorizedFolders: [(url: URL, didStartAccess: Bool)] = []

    private static let folderBookmarksKey = "subtitleFolderBookmarks"

    init() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        #endif

        let interval = CMTime(value: 1, timescale: 10)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                self?.updateCurrentCue(at: time.seconds)
            }
        }

        restoreAuthorizedFolders()
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        accessedVideoURL?.stopAccessingSecurityScopedResource()
        for folder in authorizedFolders where folder.didStartAccess {
            folder.url.stopAccessingSecurityScopedResource()
        }
    }

    // MARK: - 載入

    func loadVideo(from url: URL) {
        accessedVideoURL?.stopAccessingSecurityScopedResource()
        // 沙盒外的檔案（例如「檔案」App 選來的）需要持續持有安全範圍存取權才能播放。
        accessedVideoURL = url.startAccessingSecurityScopedResource() ? url : nil

        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        videoFileName = url.lastPathComponent
        currentVideoURL = url
        currentCue = nil
        autoLoadSubtitles(alongside: url)
        player.play()
    }

    // MARK: - 字幕資料夾授權

    /// 授權一個資料夾（儲存 security-scoped bookmark 供之後的啟動使用），
    /// 讓沙盒外的影片也能自動偵測同資料夾的同名字幕。
    func authorizeSubtitleFolder(_ url: URL) {
        let didStartAccess = url.startAccessingSecurityScopedResource()
        authorizedFolders.append((url, didStartAccess))

        if let bookmark = makeBookmark(for: url) {
            var bookmarks = UserDefaults.standard.array(forKey: Self.folderBookmarksKey) as? [Data] ?? []
            bookmarks.append(bookmark)
            UserDefaults.standard.set(bookmarks, forKey: Self.folderBookmarksKey)
        }

        // 目前的影片還沒有字幕的話，立刻用新到手的權限再偵測一次。
        if subtitleFileName == nil, let currentVideoURL {
            autoLoadSubtitles(alongside: currentVideoURL)
        }
    }

    private func restoreAuthorizedFolders() {
        let bookmarks = UserDefaults.standard.array(forKey: Self.folderBookmarksKey) as? [Data] ?? []
        var validBookmarks: [Data] = []
        var needsSave = false

        for bookmark in bookmarks {
            var isStale = false
            guard let url = resolveBookmark(bookmark, isStale: &isStale) else {
                needsSave = true
                continue
            }
            let didStartAccess = url.startAccessingSecurityScopedResource()
            authorizedFolders.append((url, didStartAccess))
            if isStale, let refreshed = makeBookmark(for: url) {
                validBookmarks.append(refreshed)
                needsSave = true
            } else {
                validBookmarks.append(bookmark)
            }
        }

        if needsSave {
            UserDefaults.standard.set(validBookmarks, forKey: Self.folderBookmarksKey)
        }
    }

    /// macOS 的沙盒需要 security-scoped bookmark（.withSecurityScope）；iOS 的一般 bookmark 就自帶權限。
    private func makeBookmark(for url: URL) -> Data? {
        #if os(macOS)
        if let bookmark = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return bookmark
        }
        #endif
        return try? url.bookmarkData()
    }

    private func resolveBookmark(_ bookmark: Data, isStale: inout Bool) -> URL? {
        #if os(macOS)
        if let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            return url
        }
        #endif
        return try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
    }

    /// 自動載入與影片同資料夾、同主檔名的 SRT 檔。
    /// 找不到或讀不到時靜默略過，使用者仍可手動載入。
    private func autoLoadSubtitles(alongside videoURL: URL) {
        let base = videoURL.deletingPathExtension()
        var candidates = [base.appendingPathExtension("srt"), base.appendingPathExtension("SRT")]
        for sibling in caseInsensitiveSiblingSubtitles(of: videoURL) where !candidates.contains(sibling) {
            candidates.append(sibling)
        }

        for candidate in candidates {
            var parsed = try? SRTParser.parse(fileURL: candidate)
            #if os(macOS)
            // 沙盒擋下直接讀取時，改用 related-item 檔案協調器（搭配 Info.plist 的
            // NSIsRelatedItemType 宣告）要求「與使用者選取的影片同主檔名」檔案的存取權。
            if parsed == nil {
                parsed = readRelatedSubtitles(at: candidate, primary: videoURL)
            }
            #endif
            guard let parsed, !parsed.isEmpty else { continue }
            cues = parsed
            subtitleFileName = candidate.lastPathComponent
            subtitlesAutoLoaded = true
            refreshCurrentCue()
            return
        }
    }

    #if os(macOS)
    /// Related-item 檔案呈現者：宣告「主要檔案（影片）」與「相關檔案（字幕）」的對應，
    /// 讓沙盒在協調讀取時授權同主檔名的字幕檔。
    private nonisolated final class RelatedItemPresenter: NSObject, NSFilePresenter {
        let primaryPresentedItemURL: URL?
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()

        init(primaryItemURL: URL, relatedItemURL: URL) {
            self.primaryPresentedItemURL = primaryItemURL
            self.presentedItemURL = relatedItemURL
        }
    }

    private func readRelatedSubtitles(at subtitleURL: URL, primary videoURL: URL) -> [SubtitleCue]? {
        let presenter = RelatedItemPresenter(primaryItemURL: videoURL, relatedItemURL: subtitleURL)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var cues: [SubtitleCue]?
        var coordinationError: NSError?
        coordinator.coordinate(readingItemAt: subtitleURL, options: .withoutChanges, error: &coordinationError) { url in
            cues = try? SRTParser.parse(fileURL: url)
        }
        return cues
    }
    #endif

    /// 副檔名大小寫混用（例如 Movie.Srt）時，列出資料夾做不分大小寫比對。
    /// 沙盒外的資料夾列不出來就回傳空陣列。
    private func caseInsensitiveSiblingSubtitles(of videoURL: URL) -> [URL] {
        let directory = videoURL.deletingLastPathComponent()
        let baseName = videoURL.deletingPathExtension().lastPathComponent.lowercased()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        return names.compactMap { name in
            let candidate = directory.appendingPathComponent(name)
            guard candidate.pathExtension.lowercased() == "srt",
                  candidate.deletingPathExtension().lastPathComponent.lowercased() == baseName else {
                return nil
            }
            return candidate
        }
    }

    func loadSubtitles(from url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let parsed = try SRTParser.parse(fileURL: url)
            guard !parsed.isEmpty else {
                errorMessage = String(localized: "這個檔案裡找不到任何字幕，請確認它是 SRT 格式。")
                return
            }
            cues = parsed
            subtitleFileName = url.lastPathComponent
            subtitlesAutoLoaded = false
            refreshCurrentCue()
        } catch {
            errorMessage = String(localized: "無法讀取字幕檔：\(error.localizedDescription)")
        }
    }

    // MARK: - 字幕同步

    private func updateCurrentCue(at time: TimeInterval) {
        currentCue = cue(at: time - subtitleOffset)
    }

    private func refreshCurrentCue() {
        updateCurrentCue(at: player.currentTime().seconds)
    }

    /// 以二分搜尋找出涵蓋指定時間的字幕（cues 已依開始時間排序）。
    private func cue(at time: TimeInterval) -> SubtitleCue? {
        var low = 0
        var high = cues.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let candidate = cues[mid]
            if time < candidate.start {
                high = mid - 1
            } else if time > candidate.end {
                low = mid + 1
            } else {
                return candidate
            }
        }
        return nil
    }
}
