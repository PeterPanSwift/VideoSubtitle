//
//  ContentView.swift
//  VideoSubtitle
//

import SwiftUI
import AVKit
import UniformTypeIdentifiers

extension UTType {
    /// SubRip 字幕檔（在 Info.plist 以 imported type 宣告）。
    static let srt = UTType(importedAs: "com.peter.VideoSubtitle.srt")
}

struct ContentView: View {
    /// 檔案選擇器的目標：同一個 fileImporter 依目標切換允許的檔案類型
    /// （同一條 view 鏈掛多個 fileImporter 在 macOS 上會無法顯示）。
    private enum ImportTarget {
        case video
        case subtitles
        case folder

        var contentTypes: [UTType] {
            switch self {
            case .video: [.movie, .video]
            case .subtitles: [.srt, .plainText, .text]
            case .folder: [.folder]
            }
        }
    }

    @State private var model = PlayerModel()
    @State private var importTarget: ImportTarget = .video
    @State private var isImporterPresented = false

    private func beginImport(_ target: ImportTarget) {
        importTarget = target
        isImporterPresented = true
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            content
                .navigationTitle("影片字幕播放器")
                .toolbarTitleDisplayMode(.inline)
                .toolbar { toolbarContent }
                .fileImporter(
                    isPresented: $isImporterPresented,
                    allowedContentTypes: importTarget.contentTypes
                ) { result in
                    guard case .success(let url) = result else { return }
                    switch importTarget {
                    case .video: model.loadVideo(from: url)
                    case .subtitles: model.loadSubtitles(from: url)
                    case .folder: model.authorizeSubtitleFolder(url)
                    }
                }
                .alert("發生錯誤", isPresented: $model.isShowingError) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(model.errorMessage ?? "")
                }
        }
        #if os(macOS)
        .frame(minWidth: 700, minHeight: 500)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if model.hasVideo {
            VStack(spacing: 0) {
                playerArea

                PlaybackStatusBar(
                    videoFileName: model.videoFileName ?? "",
                    subtitleFileName: model.subtitleFileName,
                    subtitlesAutoLoaded: model.subtitlesAutoLoaded,
                    cueCount: model.cues.count,
                    offset: model.subtitleOffset,
                    onAuthorizeFolder: { beginImport(.folder) }
                )
            }
        } else {
            ContentUnavailableView {
                Label("尚未選擇影片", systemImage: "film")
            } description: {
                Text("選擇一部影片，同資料夾的同名 SRT 字幕檔會自動載入，也可以手動選擇字幕。")
            } actions: {
                Button("選擇影片") {
                    beginImport(.video)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    /// 影片播放區。macOS 用 AVPlayerView（SwiftUI 的 VideoPlayer 在 macOS 上
    /// 版面異常且部分組態會當機），以 ZStack 疊字幕；iOS 維持 VideoPlayer 的
    /// videoOverlay（字幕會墊在播放控制列之下）。
    private var playerArea: some View {
        #if os(macOS)
        ZStack {
            MacPlayerView(player: model.player)
            SubtitleOverlay(text: model.subtitlesEnabled ? model.currentCue?.text : nil)
        }
        .background(.black)
        #else
        VideoPlayer(player: model.player) {
            SubtitleOverlay(text: model.subtitlesEnabled ? model.currentCue?.text : nil)
        }
        .background(.black)
        #endif
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("載入影片", systemImage: "film") {
                beginImport(.video)
            }
            Button("載入字幕", systemImage: "captions.bubble") {
                beginImport(.subtitles)
            }
            subtitleSettingsMenu
        }
    }

    private var subtitleSettingsMenu: some View {
        @Bindable var model = model
        return Menu {
            Toggle("顯示字幕", isOn: $model.subtitlesEnabled)
            Section("自動偵測") {
                Button("授權影片資料夾…", systemImage: "folder.badge.plus") {
                    beginImport(.folder)
                }
            }
            Section("字幕時間位移") {
                Button("延後 0.5 秒", systemImage: "plus") {
                    model.subtitleOffset += 0.5
                }
                Button("提前 0.5 秒", systemImage: "minus") {
                    model.subtitleOffset -= 0.5
                }
                if model.subtitleOffset != 0 {
                    Button("重設位移（目前 \(model.subtitleOffset.formatted(.number.sign(strategy: .always()))) 秒）", systemImage: "arrow.counterclockwise") {
                        model.subtitleOffset = 0
                    }
                }
            }
        } label: {
            Label("字幕設定", systemImage: "gearshape")
        }
    }
}

#if os(macOS)
/// macOS 的播放器：直接包 AVKit 的 AVPlayerView，版面會填滿可用空間。
private struct MacPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
    }
}
#endif

/// 疊在影片上的字幕層。
private struct SubtitleOverlay: View {
    let text: String?

    var body: some View {
        VStack {
            Spacer()
            if let text {
                Text(text)
                    .font(.system(size: 20, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 1, x: 0, y: 1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 36)
        .allowsHitTesting(false)
    }
}

/// 影片下方的狀態列：檔名、字幕數與時間位移。
private struct PlaybackStatusBar: View {
    let videoFileName: String
    let subtitleFileName: String?
    let subtitlesAutoLoaded: Bool
    let cueCount: Int
    let offset: TimeInterval
    let onAuthorizeFolder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(videoFileName, systemImage: "film")
                .lineLimit(1)
            if let subtitleFileName {
                Label {
                    Text("\(subtitleFileName)（\(subtitlesAutoLoaded ? "自動載入，" : "")\(cueCount) 則字幕\(offsetDescription)）")
                        .lineLimit(1)
                } icon: {
                    Image(systemName: "captions.bubble")
                }
            } else {
                HStack(spacing: 8) {
                    Label("尚未載入字幕。可點「載入字幕」手動選擇；或授權影片資料夾，之後會自動載入同名 SRT 檔。", systemImage: "captions.bubble")
                        .foregroundStyle(.secondary)
                    Button("授權資料夾…") {
                        onAuthorizeFolder()
                    }
                    .font(.footnote)
                }
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var offsetDescription: String {
        guard offset != 0 else { return "" }
        return "，位移 \(offset.formatted(.number.sign(strategy: .always()))) 秒"
    }
}

#Preview {
    ContentView()
}
