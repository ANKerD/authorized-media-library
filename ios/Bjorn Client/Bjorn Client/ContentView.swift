import SwiftUI
import AVKit
import AVFoundation
import Combine
import MediaPlayer
#if os(macOS)
import AppKit
private typealias PlatformImage = NSImage
#else
import UIKit
import AVRouting
private typealias PlatformImage = UIImage
#endif

private extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

private struct LibraryRowActions<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .center, spacing: 0) { content }
            .fixedSize(horizontal: true, vertical: false)
            .font(.body)
    }
}

private struct LibraryActionIcon: View {
    let name: String
    var body: some View {
        Image(systemName: name)
            .frame(width: 24, height: 24)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

#if os(macOS)
private struct AirPlayPicker: NSViewRepresentable {
    let player: AVPlayer
    let video: Bool
    var prepare: () -> Void = {}
    func makeCoordinator() -> Coordinator { Coordinator(prepare: prepare) }
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.delegate = context.coordinator
        return view
    }
    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        context.coordinator.prepare = prepare
        view.player = player
    }
    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var prepare: () -> Void
        init(prepare: @escaping () -> Void) { self.prepare = prepare }
        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) { prepare() }
    }
}
#else
private struct AirPlayPicker: UIViewRepresentable {
    let player: AVPlayer
    let video: Bool
    var prepare: () -> Void = {}
    func makeCoordinator() -> Coordinator { Coordinator(prepare: prepare) }
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = .systemGreen
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        context.coordinator.prepare = prepare
        view.prioritizesVideoDevices = video
        view.tintColor = context.environment.colorScheme == .dark ? .white : .label
    }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var prepare: () -> Void
        init(prepare: @escaping () -> Void) { self.prepare = prepare }
        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) { prepare() }
    }
}
#endif

private struct VideoPreview: View {
    private static let images: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.totalCostLimit = 32 * 1_024 * 1_024
        return cache
    }()
    private static let generationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()
    let url: URL
    let revision: String?
    var position: Double? = nil
    @State private var image: PlatformImage?
    @State private var pendingGeneration: Task<Void, Never>?
    @State private var operation: Operation?

    private var cacheKey: NSString { "\(url.absoluteString)|\(revision ?? "")|\(position.map { String($0) } ?? "")" as NSString }

    var body: some View {
        Group {
            if let image { Image(platformImage: image).resizable().scaledToFill().contrast(1.35) }
            else { Rectangle().fill(.quaternary).overlay { Image(systemName: "film").foregroundStyle(.secondary) } }
        }
        .onAppear { scheduleGeneration() }
        .onDisappear { cancelGeneration() }
        .onChange(of: cacheKey as String) { _, _ in
            cancelGeneration(); image = nil
            scheduleGeneration()
        }
    }

    private func scheduleGeneration() {
        guard image == nil else { return }
        if let cached = Self.images.object(forKey: cacheKey) { image = cached; return }
        pendingGeneration = Task(priority: .utility) {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard !Task.isCancelled else { return }
            await generate()
        }
    }

    private func cancelGeneration() {
        pendingGeneration?.cancel(); pendingGeneration = nil
        operation?.cancel(); operation = nil
    }

    private func generate() async {
        guard image == nil else { return }
        if let cached = Self.images.object(forKey: cacheKey) { image = cached; return }
        let asset = AVURLAsset(url: url)
        let seconds: Double
        if let position { seconds = position }
        else {
            let duration = (try? await asset.load(.duration))?.seconds ?? 15
            seconds = duration.isFinite && duration > 0 ? min(duration * 0.2, 300) : 3
        }
        guard !Task.isCancelled else { return }
        let exact = position != nil
        let key = cacheKey as String
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 270)
            if exact { generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero }
            let completed = DispatchSemaphore(value: 0)
            generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 600)) { image, _, _ in
                completed.signal()
                DispatchQueue.main.async {
                    guard self.operation === operation, !operation.isCancelled else { return }
                    if let image {
                        #if os(macOS)
                        self.image = NSImage(cgImage: image, size: .zero)
                        #else
                        self.image = UIImage(cgImage: image)
                        #endif
                        if let result = self.image { Self.images.setObject(result, forKey: key as NSString, cost: image.bytesPerRow * image.height) }
                    }
                    self.operation = nil
                }
            }
            let deadline = Date().addingTimeInterval(15)
            while completed.wait(timeout: .now() + 0.2) == .timedOut {
                if operation.isCancelled || Date() >= deadline { generator.cancelAllCGImageGeneration(); return }
            }
        }
        self.operation = operation
        Self.generationQueue.addOperation(operation)
    }

}

#if os(macOS)
private struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    var nativeControls = false
    var videoGravity: AVLayerVideoGravity = .resizeAspect

    func makeNSView(context: Context) -> PlayerLayerView { PlayerLayerView(player: player) }
    func updateNSView(_ view: PlayerLayerView, context: Context) {
        view.player = player
        (view.layer as? AVPlayerLayer)?.videoGravity = videoGravity
    }

    final class PlayerLayerView: NSView {
        var player: AVPlayer { didSet { (layer as? AVPlayerLayer)?.player = player } }

        init(player: AVPlayer) {
            self.player = player
            super.init(frame: .zero)
            wantsLayer = true
            let playerLayer = AVPlayerLayer(player: player)
            playerLayer.videoGravity = .resizeAspect
            layer = playerLayer
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
}
#else
private struct VideoSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    var nativeControls = false
    var videoGravity: AVLayerVideoGravity = .resizeAspect

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = nativeControls
        controller.speeds = []
        controller.videoGravity = videoGravity
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        controller.showsPlaybackControls = nativeControls
        controller.videoGravity = videoGravity
    }
}
#endif


private enum LibraryFilter: String, CaseIterable {
    case all = "Tudo", music = "Música", video = "Vídeos", podcast = "Podcasts", downloaded = "Baixados"
}

private let speedQuickAccessEnabled = false

private struct PendingBulkDownload: Identifiable {
    let id = UUID()
    let items: [MediaItem]
    let bytes: Int64
}


@MainActor
private final class PlaybackPresentation: ObservableObject {
    @Published private(set) var isPlaying = false
    private weak var player: AVPlayer?
    private var observers: [NSKeyValueObservation] = []

    func observe(_ player: AVPlayer) {
        self.player = player
        observers = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self, weak player] _, _ in
                Task { @MainActor in if let player { self?.refresh(player) } }
            },
            player.observe(\.rate, options: [.initial, .new]) { [weak self, weak player] _, _ in
                Task { @MainActor in if let player { self?.refresh(player) } }
            }
        ]
        refresh(player)
    }

    func refresh(_ player: AVPlayer) {
        guard self.player === player else { return }
        let playing = player.rate != 0 || player.timeControlStatus == .playing
        if isPlaying != playing { isPlaying = playing }
    }
}

struct ContentView: View {
    @StateObject private var cache = MediaCache()
    #if os(macOS)
    @EnvironmentObject private var desktopDelegate: DesktopAppDelegate
    #endif
    @AppStorage("bjorn-import-server-id") private var importServerID = ""
    @AppStorage("api-base") private var apiBase = ""
    @AppStorage("private-server-urls") private var privateURLs = ""
    @AppStorage("quota-mb") private var quotaMB = 0
    @AppStorage("sync-on-wifi") private var syncOnWiFi = true
    @AppStorage("sync-on-cellular") private var syncOnCellular = false
    @AppStorage("installation-identity") private var installationIdentity = ""
    @AppStorage("installation-first-opened-at") private var installationFirstOpenedAt = 0.0
    @State private var player: AVPlayer?
    @State private var playingItem: MediaItem?
    @State private var preloadedItem: AVPlayerItem?
    @State private var preloadedID: String?
    @State private var timeObserver: Any?
    @State private var stateObserver: NSKeyValueObservation?
    @State private var itemObserver: NSKeyValueObservation?
    @State private var playbackRequest = UUID()
    @State private var requestedPlaybackID: String?
    @State private var playbackSource: URL?
    @State private var loadedLocalRevision: String?
    @State private var endObserver: NSObjectProtocol?
    @State private var speed = 1.0
    @State private var airPlaySpeedTask: Task<Void, Never>?
    @State private var preparingSpeed = false
    @State private var playbackTimeScale = 1.0
    @AppStorage("fullscreen-video-zoom") private var fullscreenVideoZoom = false
    @AppStorage("auto-play-next") private var autoPlayNext = true
    @AppStorage("preferred-audio-language") private var preferredAudioLanguage = ""
    @AppStorage("preferred-subtitle-language") private var preferredSubtitleLanguage = "pt-BR"
    @State private var audioTrackGroup: AVMediaSelectionGroup?
    @State private var subtitleTrackGroup: AVMediaSelectionGroup?
    @State private var audioTrackIndex = 0
    @State private var subtitleTrackIndex = -1
    @State private var mediaTrackLabels: [AVMediaSelectionOption: (name: String, language: String)] = [:]
    @State private var showsSpeedPicker = false
    @State private var showsPlaylist = false
    #if os(macOS)
    @State private var desktopVolume = 1.0
    @State private var desktopMuted = false
    @State private var showsDesktopVolume = false
    @State private var isDesktopVideoExpanded = false
    @State private var showsDesktopQueue = true
    #endif
    @State private var playbackQueue: [MediaItem] = []
    @State private var playbackQueueIndex = 0
    @State private var shuffleMusic = false
    @State private var showsLandscapeControls = true
    @State private var landscapeControlsID = UUID()
    @State private var playbackPosition = 0.0
    @State private var pendingSeek: Double?
    @State private var playbackDuration = 0.0
    @State private var isBuffering = false
    @State private var isScrubbing = false
    @State private var continueWatchingPositions: [String: Double] = [:]
    @State private var removalFolder: Folder?
    @State private var downloadToRemove: MediaItem?
    @State private var pendingBulkDownload: PendingBulkDownload?
    @State private var pendingMeteredDownload: MediaItem?
    @State private var pendingQueueMeteredDownload: MediaItem?
    @State private var folderPath: [Folder] = []
    @State private var selectedServerID = ""
    @State private var searchText = ""
    @AppStorage("feature-connection-status-icon") private var showsConnectionStatusIcon = false
    @State private var newServerURL = ""
    @State private var serverInputError = ""
    @State private var selectedTab = 0
    @State private var libraryFilter: LibraryFilter = .all
    @StateObject private var playbackPresentation = PlaybackPresentation()
    private var isPlaying: Bool { selectedNetworkTV == nil ? playbackPresentation.isPlaying : (networkTVPlaying ?? false) }
    @State private var subtitleRequest: MediaItem?
    @State private var subtitleSubmitted = false
    @State private var showSubtitleConfirmation = false
    @State private var showVisualText = true
    private var visualSubtitleLanguage: String {
        preferredSubtitleLanguage.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
    }
    private var visualTrack: VisualSubtitleTrack? {
        guard let item = playingItem else { return nil }
        return cache.visualTracks[item.id + ":" + visualSubtitleLanguage]
    }
    @State private var confirmsCellularSync = false
    @State private var showsQuotaPicker = false
    @State private var selectedQuotaGB = 0
    @State private var showsDownloadQueue = false
    @State private var openWhenReadyID: String?
    @State private var externalPlaybackObserver: NSKeyValueObservation?
    @State private var preparingAirPlay = false
    @State private var airPlayFileServer = AirPlayFileServer()
    @State private var showsNetworkTV = false
    @State private var selectedNetworkTV: MediaCache.NetworkTV?
    @State private var networkTVPlaying: Bool?
    @State private var networkTVStatusError = false
    @State private var networkTVResumeFromStop = false
    @State private var networkTVCommandPending = false
    @State private var airPlayRouteActive = false
    @State private var resetPlaybackAfterAirPlay = false
    @State private var playbackError: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
#if TRUST_ANCHOR
        ContentUnavailableView("Pronto", systemImage: "checkmark.shield", description: Text("Este app mantém o perfil de desenvolvedor ativo neste iPhone."))
#else
        mainLayout
        .tint(BjornDesign.accent)
        .onAppear {
            continueWatchingPositions = cache.savedPositions
            #if os(macOS)
            desktopDelegate.stopPlayback = {
                player?.pause()
                if let selectedNetworkTV, let item = playingItem {
                    try? await cache.commandTV("stop", device: selectedNetworkTV.id, item: item)
                }
            }
            #endif
            let bundle = Bundle.main
            let attributes = try? FileManager.default.attributesOfItem(atPath: bundle.bundleURL.path)
            let inode = (attributes?[.systemFileNumber] as? NSNumber)?.stringValue ?? ""
            let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            let identity = "\(bundle.bundleURL.path)|\(build)|\(inode)"
            if installationIdentity != identity || installationFirstOpenedAt <= 0 {
                installationFirstOpenedAt = Date().timeIntervalSince1970
                installationIdentity = identity
            }
        }
        .sheet(item: $subtitleRequest, onDismiss: {
            if subtitleSubmitted { subtitleSubmitted = false; showSubtitleConfirmation = true }
        }) { item in
            SubtitleRequestView(cache: cache, item: item) { subtitleSubmitted = true }
        }
        .alert("Pedido enviado", isPresented: $showSubtitleConfirmation) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("A geração está na fila do servidor. Abra Gerar legenda com IA neste vídeo para acompanhar o estado.")
        }
        .task(id: "\(playingItem?.id ?? "")|\(preferredSubtitleLanguage)|\(cache.connection)") {
            if let item = playingItem { _ = await cache.visualSubtitles(for: item, language: visualSubtitleLanguage) }
        }
        .task(id: "\(apiBase)|\(privateURLs)|\(importServerID)|\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await cache.load(base: apiBase, privateURLs: privateURLs, quotaMB: quotaMB, syncOnWiFi: syncOnWiFi, syncOnCellular: syncOnCellular)
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { savePosition(); cache.pauseLibraryWork() }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { notification in
            if let player {
                tracePlayback("route changed", player: player)
                airPlayRouteActive = AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: { $0.portType == .airPlay })
                if airPlayRouteActive {
                    player.defaultRate = 1
                    if player.rate != 0 { player.rate = 1 }
                    prepareAirPlay(player)
                }
                let previous = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
                if previous?.outputs.contains(where: { $0.portType == .airPlay }) == true {
                    recoverAfterAirPlay(player)
                }
            }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification)) { notification in
            guard let changed = notification.object as? AVPlayer, changed === player else { return }
            tracePlayback("rate changed", player: changed)
            playbackPresentation.refresh(changed)
            if isAirPlaySpeedLimited, changed.rate != 0, changed.rate != 1 { changed.rate = 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification)) { notification in
            guard let item = notification.object as? AVPlayerItem, player?.currentItem === item else { return }
            updateMediaTrackSelection(item)
        }
        .onChange(of: cache.downloads) { _ in
            useDownloadedPlaybackIfAvailable()
            if let id = openWhenReadyID, let item = cache.items.first(where: { $0.id == id }) {
                switch cache.downloadStatus(for: item).state {
                case .downloaded:
                    openWhenReadyID = nil
                    openInReader(cache.localURL(for: item)!)
                case .failed: openWhenReadyID = nil
                default: break
                }
            }
        }
        .onChange(of: playingItem.flatMap { cache.localRevision(for: $0) }) { _, _ in
            useDownloadedPlaybackIfAvailable()
        }
        .confirmationDialog("Remover download?", item: $downloadToRemove, titleVisibility: .visible) { item in
            Button("Remover download", role: .destructive) { cache.removeDownload(item) }
        } message: { item in
            Text("\(item.title) não está mais no servidor. A cópia salva neste aparelho será removida.")
        }
        .confirmationDialog("Remover downloads da pasta?", item: $removalFolder, titleVisibility: .visible) { folder in
            Button("Remover", role: .destructive) { cache.folderContents(in: folder).forEach(cache.removeDownload) }
        } message: { folder in Text("Os downloads em \(folder.name) e suas subpastas serão removidos deste dispositivo.") }
        .confirmationDialog("Quando baixar?", item: $pendingBulkDownload, titleVisibility: .visible) { request in
            Button("Aguardar Wi‑Fi") { Task { await cache.download(request.items, allowsCellular: false) } }
            Button("Cancelar", role: .cancel) { }
        } message: { request in Text("Este conjunto tem aproximadamente \(ByteCountFormatter.string(fromByteCount: request.bytes, countStyle: .file)).") }
        .confirmationDialog("Baixar usando rede tarifada?", item: $pendingMeteredDownload, titleVisibility: .visible) { item in
            Button("Baixar este arquivo") { Task { await cache.download(item, allowsCellular: true, overrideManualRemoval: true, priority: true) } }
            Button("Cancelar", role: .cancel) { if openWhenReadyID == item.id { openWhenReadyID = nil } }
        } message: { item in
            Text("\(item.title)\(item.size.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "") será baixado pela rede atual.")
        }
        .confirmationDialog("Baixar automaticamente nos dados móveis?", isPresented: $confirmsCellularSync, titleVisibility: .visible) {
            Button("Ativar") { syncOnCellular = true }
            Button("Cancelar", role: .cancel) { }
        } message: { Text("Isso pode consumir uma quantidade significativa do seu plano de dados.") }
        .task(id: selectedNetworkTV?.id) {
            guard let device = selectedNetworkTV, let item = playingItem else {
                networkTVPlaying = nil; networkTVResumeFromStop = false; networkTVStatusError = false
                return
            }
            networkTVResumeFromStop = false
            while !Task.isCancelled {
                do {
                    let status = try await cache.networkTVStatus(device.id, item: item)
                    guard !Task.isCancelled else { return }
                    networkTVStatusError = false
                    networkTVResumeFromStop = status.resume_from_stop == true
                    networkTVPlaying = status.state == "PLAYING" ? true : status.state == "PAUSED_PLAYBACK" || status.state == "STOPPED" ? false : nil
                    if !isScrubbing, let position = status.position { playbackPosition = position }
                    if let duration = status.duration, duration > 0 { playbackDuration = duration }
                } catch { networkTVPlaying = nil; networkTVStatusError = true }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .sheet(isPresented: $showsNetworkTV) {
            if let item = playingItem, let player { NetworkTVView(cache: cache, item: item, player: player, selected: $selectedNetworkTV, position: { pendingSeek ?? player.currentTime().seconds * playbackTimeScale }, prepareAirPlay: { prepareAirPlay(player) }) }
        }
        .sheet(isPresented: $showsQuotaPicker) { quotaPicker }
        .sheet(isPresented: $showsDownloadQueue) { downloadQueue }
        .alert("Não foi possível reproduzir", isPresented: Binding(get: { playbackError != nil }, set: { if !$0 { playbackError = nil } })) {
            Button("OK", role: .cancel) { playbackError = nil }
        } message: { Text(playbackError ?? "") }
#endif
    }

    private var mainLayout: some View {
        GeometryReader { geometry in
            #if os(macOS)
            let landscapeVideo = false
            let expandedVideo = isDesktopVideoExpanded && selectedTab == 1 && playingItem?.content_type.hasPrefix("video/") == true
            #else
            let landscapeVideo = selectedTab == 1 && geometry.size.width > geometry.size.height && playingItem?.content_type.hasPrefix("video/") == true
            let expandedVideo = false
            #endif
            Group {
                if expandedVideo, let player, let item = playingItem {
                    #if os(macOS)
                    desktopVideo(player, item)
                        .background(.black)
                        .sheet(isPresented: $showsSpeedPicker) { speedPicker(player) }
                        .onExitCommand { isDesktopVideoExpanded = false }
                    #endif
                } else if landscapeVideo, let player {
                    HStack(spacing: 0) {
                        landscapePlayer(player)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if showsSpeedPicker {
                            speedPicker(player)
                                .frame(width: min(360, geometry.size.width * 0.4))
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        } else if showsPlaylist {
                            playlistPicker
                                .frame(width: min(360, geometry.size.width * 0.4))
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .background(.black)
                    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                        guard abs(drag.translation.width) > abs(drag.translation.height),
                              abs(drag.translation.width) > 60 else { return }
                        let panelWidth = min(360, geometry.size.width * 0.4)
                        if showsPlaylist, drag.startLocation.x >= geometry.size.width - panelWidth, drag.translation.width > 0 {
                            showsPlaylist = false
                            showLandscapeControls()
                        } else if !showsPlaylist, !showsSpeedPicker, drag.startLocation.x >= geometry.size.width - 44,
                                  drag.startLocation.y < geometry.size.height - 80, drag.translation.width < 0 {
                            showsPlaylist = true
                            keepLandscapeControlsVisible()
                        }
                    })
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showsPlaylist)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showsSpeedPicker)
                } else {
                    Group {
                    #if os(macOS)
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Bjorn").font(.title2.bold()).padding(.horizontal, 6).padding(.bottom, 16)
                            sidebarButton("Biblioteca", icon: "books.vertical", selected: selectedTab == 0 && libraryFilter != .downloaded) {
                                selectedTab = 0; folderPath.removeAll(); libraryFilter = .all
                            }
                            sidebarButton("Downloads", icon: BjornGlyph.download, selected: selectedTab == 0 && libraryFilter == .downloaded) {
                                selectedTab = 0; folderPath.removeAll(); searchText = ""; libraryFilter = .downloaded
                            }
                            sidebarButton("Servidores e ajustes", icon: "server.rack", selected: selectedTab == 2) { selectedTab = 2 }
                            Spacer()
                        }
                        .padding(8)
                        .frame(width: 200, alignment: .topLeading)
                        .background(.quaternary.opacity(0.35))
                        Divider()
                        Group {
                            if selectedTab == 0 { library }
                            else if selectedTab == 1 { playerTab }
                            else { settings }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { bottomBars }
                    #else
                    TabView(selection: Binding(get: { selectedTab }, set: { tab in
                        selectedTab = tab
                        if tab == 0 { folderPath.removeAll() }
                    })) {
                        library
                            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBars }
                            .tabItem { Label("Biblioteca", systemImage: "folder") }.tag(0)
                        playerTab
                            .tabItem { Label("Player", systemImage: "play.rectangle") }.tag(1)
                        settings
                            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBars }
                            .tabItem { Label("Configurações", systemImage: "gearshape") }.tag(2)
                    }
                    #endif
                    }
                    .sheet(isPresented: $showsPlaylist) { playlistPicker }
                    .sheet(isPresented: $showsSpeedPicker) { if let player { speedPicker(player) } }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: playingItem?.id) { await saveProgressPeriodically() }
        .onChange(of: selectedTab) { _, tab in
            if tab == 0 { continueWatchingPositions = cache.savedPositions }
        }
    }

    #if os(macOS)
    private func sidebarButton(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 20)
                Text(title)
            }
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .padding(.horizontal, 6)
                .background(selected ? BjornDesign.accent.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    #endif

    @ViewBuilder
    private var bottomBars: some View {
        VStack(spacing: 0) {
            downloadQueueBar
            if let item = playingItem, let player {
                #if os(macOS)
                desktopMiniPlayer(player, item)
                #else
                HStack(spacing: 10) {
                    Button { selectedTab = 1 } label: {
                        HStack(spacing: 10) {
                            mediaArtwork(item, size: 42)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(isBuffering ? "Carregando…" : isPlaying ? "Em reprodução" : "Pausado").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Abrir player: \(item.title)")
                    Button { togglePlayback() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isPlaying ? "Pausar" : "Reproduzir")
                    if let next = adjacentQueueItem(to: item, offset: 1) {
                        Button { Task { await playOrStream(next) } } label: {
                            Image(systemName: "forward.end.fill").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Próxima mídia")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.regularMaterial)
                .overlay(alignment: .bottom) {
                    if playbackDuration > 0 {
                        GeometryReader { geometry in
                            Rectangle().fill(BjornDesign.accent)
                                .frame(width: geometry.size.width * min(1, max(0, playbackPosition / playbackDuration)))
                        }
                        .frame(height: 2)
                        .accessibilityHidden(true)
                    }
                }
                #endif
            }
        }
    }

    #if os(macOS)
    private func desktopMiniPlayer(_ player: AVPlayer, _ item: MediaItem) -> some View {
        let playing = isPlaying
        return HStack(spacing: 12) {
            Button { selectedTab = 1 } label: {
                HStack(spacing: 10) {
                    mediaArtwork(item, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(isBuffering ? "Carregando…" : playing ? "Em reprodução" : "Pausado")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Abrir reprodução: \(item.title)")
            .frame(minWidth: 120, maxWidth: 240)

            Button { if let previous = adjacentQueueItem(to: item, offset: -1) { Task { await playOrStream(previous) } } } label: {
                Image(systemName: "backward.end.fill").frame(width: 36, height: 44)
            }
            .disabled(adjacentQueueItem(to: item, offset: -1) == nil)
            .accessibilityLabel("Mídia anterior")
            Button { togglePlayback() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel(playing ? "Pausar" : "Reproduzir")
            Button { if let next = adjacentQueueItem(to: item, offset: 1) { Task { await playOrStream(next) } } } label: {
                Image(systemName: "forward.end.fill").frame(width: 36, height: 44)
            }
            .disabled(adjacentQueueItem(to: item, offset: 1) == nil)
            .accessibilityLabel("Próxima mídia")

            if playbackDuration > 0 {
                Text(timeLabel(playbackPosition)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                playbackTimeline(player).frame(minWidth: 80, maxWidth: .infinity)
                Text(timeLabel(playbackDuration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else { Spacer(minLength: 0) }
            castButton()
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }
    #endif

    @ViewBuilder
    private var downloadQueueBar: some View {
        let active = cache.activeDownloads
        if !active.isEmpty || !cache.queuedDownloads.isEmpty {
            Button { showsDownloadQueue = true } label: {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: active.isEmpty ? "clock" : "arrow.triangle.2.circlepath")
                        Text(active.first?.title ?? "Downloads na fila").lineLimit(1)
                        Spacer()
                        Text("\(active.count) em andamento · \(cache.queuedDownloads.count) na fila")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let current = active.first {
                        let status = cache.downloadStatus(for: current)
                        ProgressView(value: status.fractionCompleted)
                            .progressViewStyle(.linear)
                            .tint(BjornDesign.accent)
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(.thinMaterial)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Abrir fila de downloads")
        }
    }

    private var downloadQueue: some View {
        NavigationStack {
            List {
                if !cache.activeDownloads.isEmpty {
                    Section("Baixando agora") {
                        ForEach(cache.activeDownloads) { item in
                            let status = cache.downloadStatus(for: item)
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.title).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                                    Text(cache.wifiOnlyDownloads.contains(item.id) && cache.waitingForWiFi ? "Aguardando Wi‑Fi" : status.expected > 0 ? "Download \(min(100, Int(Double(status.downloaded) / Double(status.expected) * 100)))%" : "Baixando…")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    ProgressView(value: status.fractionCompleted)
                                        .progressViewStyle(.linear)
                                        .tint(BjornDesign.accent)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                if cache.wifiOnlyDownloads.contains(item.id) {
                                    Button("Baixar agora") { requestSingleDownload(item, inQueue: true) }
                                        .buttonStyle(.bordered)
                                }
                                Button(role: .destructive) { cache.removeDownload(item) } label: { LibraryActionIcon(name: BjornGlyph.cancel) }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Cancelar download de \(item.title)")
                            }
                        }
                    }
                }
                if !cache.queuedDownloads.isEmpty {
                    Section("A seguir") {
                        ForEach(cache.queuedDownloads) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Text(item.title).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                LibraryRowActions {
                                if cache.wifiOnlyDownloads.contains(item.id) {
                                    Button("Baixar agora") { requestSingleDownload(item, inQueue: true) }
                                        .buttonStyle(.bordered)
                                } else {
                                    Button("Priorizar") { cache.prioritize(item) }
                                        .buttonStyle(.bordered)
                                }
                                Button(role: .destructive) { cache.removeDownload(item) } label: { LibraryActionIcon(name: BjornGlyph.cancel) }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Remover \(item.title) da fila")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Downloads")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { showsDownloadQueue = false } } }
        }
        .confirmationDialog("Baixar usando rede tarifada?", item: $pendingQueueMeteredDownload, titleVisibility: .visible) { item in
            Button("Baixar este arquivo") { Task { await cache.download(item, allowsCellular: true, overrideManualRemoval: true, priority: true) } }
            Button("Cancelar", role: .cancel) { }
        } message: { item in
            Text("\(item.title)\(item.size.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "") será baixado pela rede atual.")
        }
        .presentationDetents([.medium, .large])
    }

    private var library: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                #if os(macOS)
                Text(folderPath.last?.name ?? "Biblioteca").font(.title2.bold()).padding(.horizontal).padding(.top, 8)
                #else
                Text(folderPath.last?.name ?? "Biblioteca").font(.largeTitle.bold()).padding(.horizontal).padding(.top, 8)
                #endif
                searchBar.padding(.horizontal).padding(.vertical, 8)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LibraryFilter.allCases, id: \.self) { filter in
                            Button(filter.rawValue) { libraryFilter = filter }
                                .buttonStyle(.plain)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .foregroundStyle(libraryFilter == filter ? Color.white : Color.primary)
                                .background(libraryFilter == filter ? BjornDesign.accent : Color.secondary.opacity(0.15), in: Capsule())
                                .accessibilityAddTraits(libraryFilter == filter ? .isSelected : [])
                        }
                    }.padding(.horizontal)
                }.padding(.bottom, 8)
                List {
                    if searchQuery.isEmpty && !folderPath.isEmpty { breadcrumb }
                    let folderID = folderPath.last?.id
                    let folders = (searchQuery.isEmpty ? cache.folders.filter { $0.parent_id == folderID && (selectedServerID.isEmpty || $0.server_id == selectedServerID) } : matchingSearchFolders)
                        .filter { libraryFilter == .all || cache.folderContents(in: $0).contains(where: matchesLibraryFilter) }
                    let contents = (searchQuery.isEmpty ? cache.visibleItems.filter { $0.folder_id == folderID && (selectedServerID.isEmpty || $0.server_id == selectedServerID) } : matchingSearchMedia)
                        .filter(matchesLibraryFilter)
                    if selectedTab == 0 && folderPath.isEmpty && searchQuery.isEmpty && (libraryFilter == .all || libraryFilter == .video) && !continueWatching.isEmpty {
                        continueWatchingSection
                    }
                    if cache.isLoading && cache.items.isEmpty {
                        ContentUnavailableView("Carregando biblioteca", systemImage: "arrow.triangle.2.circlepath", description: Text("Conectando ao Bjorn Server…"))
                    } else if !searchQuery.isEmpty && folders.isEmpty && contents.isEmpty {
                        ContentUnavailableView("Nenhum resultado", systemImage: "magnifyingglass", description: Text("Nenhum arquivo ou pasta corresponde a \(searchQuery)."))
                    } else if libraryFilter != .all && folders.isEmpty && contents.isEmpty {
                        ContentUnavailableView("Nenhum item", systemImage: "line.3.horizontal.decrease.circle", description: Text("Nenhum item corresponde ao filtro selecionado."))
                    } else if cache.connection == .offline && folders.isEmpty && contents.isEmpty {
                        ContentUnavailableView("Sem biblioteca", systemImage: "wifi.slash", description: Text("Não foi possível conectar ao Bjorn Server e não há uma biblioteca salva neste dispositivo."))
                    } else {
                        ForEach(folders.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { folder in folderRow(folder) }
                        ForEach(contents) { mediaRow($0) }
                    }
                }
                .listStyle(.plain)
                .clipped()
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: player != nil && playingItem != nil)
            #if os(iOS)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar(showsConnectionStatusIcon ? .visible : .hidden, for: .navigationBar)
            .overlay(alignment: .leading) {
                if !folderPath.isEmpty {
                    Color.clear
                        .frame(width: 24)
                        .contentShape(Rectangle())
                        .accessibilityHidden(true)
                        .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
                            guard drag.translation.width > 80,
                                  drag.translation.width > abs(drag.translation.height) * 1.5,
                                  !folderPath.isEmpty else { return }
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { folderPath.removeLast() }
                        })
                }
            }
            .accessibilityAction(.escape) { if !folderPath.isEmpty { folderPath.removeLast() } }
            #endif
            .toolbar {
                if showsConnectionStatusIcon {
                    #if os(macOS)
                    ToolbarItem { connectionStatusIcon }
                    #else
                    ToolbarItem(placement: .topBarTrailing) { connectionStatusIcon }
                    #endif
                }
            }
            .onChange(of: syncOnWiFi) { enabled in if enabled { cache.syncDesiredDownloads(allowsCellular: syncOnCellular) } }
            .onChange(of: syncOnCellular) { enabled in if enabled { cache.syncDesiredDownloads(allowsCellular: true) } }
        }
    }

    private func matchesLibraryFilter(_ item: MediaItem) -> Bool {
        switch libraryFilter {
        case .all: true
        case .music: item.content_type.hasPrefix("audio/") && mediaKind(for: item) == "music"
        case .video: item.content_type.hasPrefix("video/")
        case .podcast: item.content_type.hasPrefix("audio/") && mediaKind(for: item) == "podcast"
        case .downloaded: cache.localURL(for: item) != nil
        }
    }

    private var continueWatching: [MediaItem] {
        let eligible = cache.visibleItems.enumerated().filter { _, item in
            let progress = cache.watchedProgress(for: item)
            return item.content_type.hasPrefix("video/") && progress > 0 && progress < 0.9 &&
                (selectedServerID.isEmpty || item.server_id == selectedServerID) &&
                (cache.localURL(for: item) != nil || (item.isReady && item.isAvailable != false && cache.connection != .offline))
        }.sorted {
            let left = cache.lastPlayed[$0.element.id] ?? 0, right = cache.lastPlayed[$1.element.id] ?? 0
            return left == right ? $0.offset < $1.offset : left > right
        }
        var folders = Set<String>()
        var result: [MediaItem] = []
        for (_, item) in eligible where folders.insert(item.server_id + ":" + (item.folder_id ?? item.id)).inserted {
            result.append(item)
            if result.count == 5 { break }
        }
        return result
    }

    private var continueWatchingSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(continueWatching) { item in
                        Button { open(item) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Group {
                                    if let url = cache.localURL(for: item) ?? cache.previewURL(for: item) {
                                        VideoPreview(url: url, revision: cache.localRevision(for: item) ?? item.revision, position: continueWatchingPositions[item.id] ?? cache.savedPositions[item.id] ?? 0)
                                    } else {
                                        Image(systemName: "film").foregroundStyle(.secondary)
                                    }
                                }
                                    .frame(width: 180, height: 100)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: BjornDesign.thumbnailCornerRadius))
                                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                ProgressView(value: cache.watchedProgress(for: item)).tint(BjornDesign.accent)
                            }
                            .frame(width: 180, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Continuar assistindo \(item.title)")
                        .accessibilityValue("Assistido \(Int(cache.watchedProgress(for: item) * 100))%")
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 0))
            .listRowSeparator(.hidden)
        } header: {
            Text("Continuar assistindo").font(.headline).textCase(nil)
        }
    }

    @ViewBuilder private func mediaArtwork(_ item: MediaItem, size: CGFloat, preview: Bool = false) -> some View {
        if item.content_type.hasPrefix("video/"), let local = cache.localURL(for: item) {
            VideoPreview(url: local, revision: cache.localRevision(for: item)).frame(width: size, height: size).clipped()
                .clipShape(RoundedRectangle(cornerRadius: BjornDesign.thumbnailCornerRadius))
        } else if let thumbnail = cache.thumbnailURL(for: item) {
            AsyncImage(url: thumbnail) { image in image.resizable().scaledToFill() } placeholder: { Image(systemName: item.content_type.hasPrefix("audio/") ? "waveform" : "film").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary) }
                .frame(width: size, height: size).clipped()
                .clipShape(RoundedRectangle(cornerRadius: BjornDesign.thumbnailCornerRadius))
        } else if preview, item.content_type.hasPrefix("video/"), let url = cache.previewURL(for: item) {
            VideoPreview(url: url, revision: item.revision).frame(width: size, height: size).clipped()
                .clipShape(RoundedRectangle(cornerRadius: BjornDesign.thumbnailCornerRadius))
        } else {
            Image(systemName: isReaderDocument(item) ? "doc.text" : item.content_type.hasPrefix("audio/") ? "waveform" : "film")
                .foregroundStyle(.secondary).frame(width: size, height: size)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: BjornDesign.thumbnailCornerRadius))
        }
    }

    private var searchQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matchingSearchFolders: [Folder] {
        cache.folders.filter {
            (selectedServerID.isEmpty || $0.server_id == selectedServerID) && $0.name.localizedStandardContains(searchQuery)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var matchingSearchMedia: [MediaItem] {
        cache.visibleItems.filter {
            (selectedServerID.isEmpty || $0.server_id == selectedServerID) &&
            ($0.title.localizedStandardContains(searchQuery) || $0.sort_key.localizedStandardContains(searchQuery))
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Pesquisar na biblioteca", text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .accessibilityLabel("Pesquisar na biblioteca")
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
            if !searchText.isEmpty {
                Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Limpar pesquisa")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.quaternary, in: Capsule())
        .simultaneousGesture(TapGesture().onEnded { keepLandscapeControlsVisible() })
        .onChange(of: searchText) { _, _ in keepLandscapeControlsVisible() }
    }

    @ViewBuilder private var searchResults: some View {
        if matchingSearchFolders.isEmpty && matchingSearchMedia.isEmpty {
            ContentUnavailableView("Nenhum resultado", systemImage: "magnifyingglass", description: Text("Nenhum arquivo ou pasta corresponde a \(searchQuery)."))
        } else {
            ForEach(matchingSearchFolders) { folderRow($0) }
            ForEach(matchingSearchMedia) { mediaRow($0) }
        }
    }

    private func openFolder(_ folder: Folder) {
        if searchQuery.isEmpty { folderPath.append(folder) }
        else { folderPath = [folder] }
        searchText = ""
        selectedTab = 0
    }

    private var connectionStatusIcon: some View {
        let offline = cache.connection == .offline
        return Image(systemName: offline ? "wifi.slash" : "wifi")
            .foregroundStyle(offline ? .red : cache.connection == .unknown ? .secondary : cache.connection == .local ? .blue : .green)
            .symbolRenderingMode(.hierarchical)
            .accessibilityLabel(offline ? "Sem conexão" : cache.connection == .unknown ? "Verificando conexão" : cache.connection == .local ? "Conectado via Bonjour" : "Conectado pelo servidor privado")
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("Sincronização") {
                    Toggle("Sincronizar automaticamente no Wi‑Fi", isOn: $syncOnWiFi)
                    Toggle("Baixar automaticamente nos dados móveis", isOn: Binding(get: { syncOnCellular }, set: { enabled in enabled ? (confirmsCellularSync = true) : (syncOnCellular = false) }))
                    Button("Baixar toda a biblioteca") { requestBulkDownload(cache.items) }
                }
                Section("Reprodução") {
                    Toggle("Reproduzir próxima automaticamente", isOn: $autoPlayNext)
                }
                Section("Armazenamento") {
                    NavigationLink("Uso de armazenamento") { MediaStorageView(cache: cache) }
                    Button {
                        selectedQuotaGB = quotaGB.wrappedValue
                        showsQuotaPicker = true
                    } label: {
                        LabeledContent("Cota local", value: quotaGB.wrappedValue == 0 ? "Sem limite" : "\(quotaGB.wrappedValue) GB")
                    }
                    #if os(macOS)
                    .buttonStyle(.plain)
                    #endif
                }
                Section("Servidores") {
                    if cache.serverIDs.count > 1 || !selectedServerID.isEmpty {
                        Picker("Exibir na biblioteca", selection: $selectedServerID) {
                            Text("Todos os servidores").tag("")
                            ForEach(cache.serverIDs, id: \.self) { id in
                                Text(cache.serverNames[id] ?? id).tag(id)
                            }
                        }
                        .onChange(of: selectedServerID) { _, _ in folderPath.removeAll() }
                    }
                    Text("Servidores da rede são descobertos e salvos automaticamente. O app tenta reconectar ao abrir novamente.").font(.footnote).foregroundStyle(.secondary)
                    ForEach(serverEndpoints, id: \.self) { endpoint in
                        Text(endpoint).font(.footnote).textSelection(.enabled)
                    }
                    .onDelete { offsets in
                        var endpoints = serverEndpoints
                        endpoints.remove(atOffsets: offsets)
                        apiBase = ""
                        privateURLs = endpoints.joined(separator: "\n")
                    }
                    TextField("http://nome-do-mac:8081", text: $newServerURL)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                    Button("Adicionar servidor") {
                        let endpoint = newServerURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        guard let url = URLComponents(string: endpoint), ["http", "https"].contains(url.scheme ?? ""), url.host != nil,
                              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.path.isEmpty else {
                            serverInputError = "Use um endereço HTTP ou HTTPS com o nome do servidor e a porta, sem caminho."
                            return
                        }
                        privateURLs = Array(Set(serverEndpoints + [endpoint])).sorted().joined(separator: "\n")
                        apiBase = ""
                        newServerURL = ""
                        serverInputError = ""
                    }
                    .disabled(newServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if !serverInputError.isEmpty { Text(serverInputError).foregroundStyle(.red) }
                    ForEach(cache.serverIDs, id: \.self) { id in
                        LabeledContent(cache.serverNames[id] ?? id, value: cache.connectedServerIDs.contains(id) ? "Conectado" : "Offline")
                    }
                    if cache.serverIDs.count > 1 {
                        Picker("Servidor para novos links", selection: $importServerID) {
                            Text("Escolher servidor").tag("")
                            ForEach(cache.serverIDs, id: \.self) { id in
                                Text(cache.serverNames[id] ?? id).tag(id)
                            }
                        }
                    }
                    Text("Na mesma rede, servidores são descobertos automaticamente. Para acessar o servidor de um amigo, adicione o endereço Tailscale compartilhado por ele. Deslize um endereço para remover; downloads locais são preservados.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Atualizar biblioteca") { Task { await cache.load(base: apiBase, privateURLs: privateURLs, quotaMB: quotaMB, syncOnWiFi: syncOnWiFi, syncOnCellular: syncOnCellular) } }
                }
                if !cache.status.isEmpty { Section { Text(cache.status).foregroundStyle(.secondary) } }
                Section("Sobre") {
                    LabeledContent("Versão", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Indisponível")
                    LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Indisponível")
                }
                Section("Debug") {
                    LabeledContent("Último commit", value: Bundle.main.object(forInfoDictionaryKey: "BjornCommit") as? String ?? "Indisponível")
                        .textSelection(.enabled)
                    LabeledContent("Última instalação") {
                        if installationFirstOpenedAt > 0 {
                            Text(Date(timeIntervalSince1970: installationFirstOpenedAt), format: .dateTime.day().month().year().hour().minute())
                        } else {
                            Text("Indisponível")
                        }
                    }
                    Text("Data registrada na primeira abertura desta instalação.")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            #if os(macOS)
            .formStyle(.grouped)
            .frame(maxWidth: 800)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
            .navigationTitle("Configurações")
        }
    }

    private var serverEndpoints: [String] {
        Array(Set((apiBase + "\n" + privateURLs).split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init))).sorted()
    }

    private var quotaGB: Binding<Int> {
        Binding(
            get: { quotaMB == 0 ? 0 : min(900, max(1, quotaMB / 1_024)) },
            set: { quotaMB = $0 * 1_024 }
        )
    }

    private var quotaPicker: some View {
        NavigationStack {
            Form {
                Picker("Cota local", selection: $selectedQuotaGB) {
                    Text("Sem limite").tag(0)
                    ForEach(1...900, id: \.self) { Text("\($0) GB").tag($0) }
                }
                #if os(macOS)
                .pickerStyle(.menu)
                #else
                .pickerStyle(.wheel)
                .frame(height: 180)
                #endif
                Section("Valor exato") {
                    #if os(macOS)
                    TextField("GB", value: $selectedQuotaGB, format: .number)
                    #else
                    TextField("GB", value: $selectedQuotaGB, format: .number)
                        .keyboardType(.numberPad)
                    #endif
                    Text("Use 0 para não limitar o armazenamento.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Cota local")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { showsQuotaPicker = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        quotaGB.wrappedValue = min(900, max(0, selectedQuotaGB))
                        showsQuotaPicker = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var isAudioPlayback: Bool { playingItem?.content_type.hasPrefix("audio/") == true }

    @ViewBuilder private func pinnedPlayer(_ player: AVPlayer) -> some View {
        if isAudioPlayback {
            VStack(spacing: 16) {
                HStack {
                    if isBuffering { ProgressView().tint(.white) }
                    Spacer()
                    castButton()
                }
                audioPlaybackControls(player)
                if playbackDuration > 0 {
                    HStack(spacing: 8) {
                        Text(timeLabel(playbackPosition)).font(.caption.monospacedDigit())
                        playbackTimeline(player)
                        Text(timeLabel(playbackDuration)).font(.caption.monospacedDigit())
                    }
                }
            }
            .padding()
            .foregroundStyle(.white)
            .background(.black)
        } else {
        VStack(spacing: 0) {
        Group {
            if airPlayRouteActive {
                VStack {
                    VideoSurface(player: player)
                    audioPlaybackControls(player)
                    if playbackDuration > 0 { playbackTimeline(player).padding(.horizontal) }
                }
                .foregroundStyle(.white)
            } else {
                ZStack {
                    VideoPlayer(player: player)
                    if isBuffering {
                        ProgressView().controlSize(.large).tint(.white)
                            .allowsHitTesting(false)
                            .accessibilityLabel("Carregando vídeo")
                    }
                    #if targetEnvironment(simulator)
                    if playbackDuration > 0 {
                        VStack { Spacer(); playbackTimeline(player).padding(.horizontal).padding(.bottom, 4) }
                    }
                    #endif
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .background(.black)
        .clipped()
        if showVisualText && visualTrack != nil && !airPlayRouteActive {
            Color.black.frame(height: 64)
        }
        }
        .overlay { if showVisualText, let visualTrack, !airPlayRouteActive { VisualSubtitleOverlay(track: visualTrack, time: playbackPosition).allowsHitTesting(false) } }
        }
    }

    private func audioPlaybackControls(_ player: AVPlayer) -> some View {
        let previous = playingItem.flatMap { adjacentQueueItem(to: $0, offset: -1) }
        let next = playingItem.flatMap { adjacentQueueItem(to: $0, offset: 1) }
        return HStack(spacing: 32) {
            Button {
                if let previous { Task { await playOrStream(previous) } }
            } label: {
                Image(systemName: "backward.end.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Mídia anterior")
            .disabled(previous == nil)
            Button { togglePlayback() } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .medium))
                    .frame(width: 64, height: 64)
            }
            .accessibilityLabel(isPlaying ? "Pausar" : "Reproduzir")
            Button {
                if let next { Task { await playOrStream(next) } }
            } label: {
                Image(systemName: "forward.end.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Próxima mídia")
            .disabled(next == nil)
        }
        .font(.title2)
        .buttonStyle(.plain)
    }

    private func playerSection(_ player: AVPlayer, _ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if airPlayRouteActive || item.content_type.hasPrefix("audio/") { playlistButton() }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) {
                    Text(item.title).font(.title3.weight(.semibold)).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    audioTracksButton(player)
                    if item.content_type.hasPrefix("video/") { subtitlesButton(player, item) }
                }
            }
            speedControls(player)
        }
    }

    private func subtitleButton(_ item: MediaItem) -> some View {
        Button { subtitleRequest = item } label: { Label("Gerar legenda com IA", systemImage: "sparkles") }
            .accessibilityLabel("Gerar legenda com IA para \(item.title)")
    }

    private func landscapePlayer(_ player: AVPlayer) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if airPlayRouteActive || playingItem?.content_type.hasPrefix("audio/") != true {
                VideoSurface(player: player, nativeControls: false, videoGravity: fullscreenVideoZoom && !airPlayRouteActive ? .resizeAspectFill : .resizeAspect)
                    .padding(.bottom, showVisualText && visualTrack != nil && !airPlayRouteActive ? 64 : 0)
                    .ignoresSafeArea(.container, edges: showsSpeedPicker || showsPlaylist ? [] : .all)
            }
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { toggleLandscapeControls() }
                .gesture(DragGesture(minimumDistance: 24).onEnded { drag in
                    if drag.translation.height > 60 && drag.translation.height > abs(drag.translation.width) {
                        keepLandscapeControlsVisible()
                    }
                })
            if showVisualText, let visualTrack, !airPlayRouteActive {
                VisualSubtitleOverlay(track: visualTrack, time: playbackPosition, fillsVideo: fullscreenVideoZoom).allowsHitTesting(false)
            }
            if isBuffering { ProgressView().controlSize(.large).tint(.white) }
            if showsLandscapeControls {
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        Spacer()
                        audioTracksButton(player)
                        if let item = playingItem, item.content_type.hasPrefix("video/") { subtitlesButton(player, item) }
                        if playingItem?.content_type.hasPrefix("video/") == true {
                            Button { fullscreenVideoZoom.toggle(); showLandscapeControls() } label: {
                                Image(systemName: fullscreenVideoZoom ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                    .frame(width: BjornDesign.actionSize, height: BjornDesign.actionSize)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Preencher tela")
                            .accessibilityValue(fullscreenVideoZoom ? "Ativado" : "Desativado")
                            .accessibilityHint("Pode cortar as bordas do vídeo")
                        }
                        castButton().environment(\.colorScheme, .dark); playlistButton(); speedButton()
                    }
                    Spacer()
                    Button { togglePlayback(); showLandscapeControls() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .medium))
                            .frame(width: 64, height: 64)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .foregroundStyle(.white)
                    .accessibilityLabel(isPlaying ? "Pausar" : "Reproduzir")
                    Spacer()
                    if playbackDuration > 0 {
                        HStack(spacing: 8) {
                            Text(timeLabel(playbackPosition)).font(.caption.monospacedDigit())
                            playbackTimeline(player, onEditingChanged: { editing in
                                if editing { keepLandscapeControlsVisible() }
                                else { showLandscapeControls() }
                            })
                            .tint(.white)
                            Text(timeLabel(playbackDuration)).font(.caption.monospacedDigit())
                        }
                    }
                }
                .padding()
                .environment(\.colorScheme, .dark)
                .foregroundStyle(.white)
                .transition(.opacity)
            }

        }
        .onAppear { showLandscapeControls() }
        .onChange(of: isPlaying) { _, _ in showLandscapeControls() }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsLandscapeControls)
    }

    private func toggleLandscapeControls() {
        if showsLandscapeControls {
            landscapeControlsID = UUID()
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsLandscapeControls = false }
        } else {
            showLandscapeControls()
        }
    }

    private func keepLandscapeControlsVisible() {
        landscapeControlsID = UUID()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsLandscapeControls = true }
    }

    private func showLandscapeControls() {
        let id = UUID()
        landscapeControlsID = id
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsLandscapeControls = true }
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard landscapeControlsID == id, isPlaying, !isScrubbing else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsLandscapeControls = false }
        }
    }

    private func castButton() -> some View {
        Button { showsNetworkTV = true } label: {
            Image(systemName: "airplay.video").frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Transmitir para outro aparelho")
    }

    private func prepareAirPlay(_ player: AVPlayer) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["BJORN_AIRPLAY_LOCAL_TEST"] == "1" { return }
        #endif
        guard playbackTimeScale == 1, !preparingSpeed else { return }
        guard self.player === player, !preparingAirPlay,
              let item = playingItem, requestedPlaybackID == item.id, item.content_type.hasPrefix("video/"),
              let url = cache.localURL(for: item) ?? (try? cache.airPlayURL(for: item)),
              playbackSource != url || url.isFileURL else { return }
        let position = pendingSeek ?? (player.currentTime().seconds * playbackTimeScale)
        let paused = player.timeControlStatus == .paused && !isBuffering
        preparingAirPlay = true
        Task {
            guard self.player === player, requestedPlaybackID == item.id else { return }
            await play(item, url: url, resumeAt: position.isFinite ? position : playbackPosition, paused: paused)
        }
    }

    private func speedButton() -> some View {
        Button { showsPlaylist = false; showsSpeedPicker = true } label: {
            Image(systemName: "gauge.with.dots.needle.50percent").frame(width: BjornDesign.actionSize, height: BjornDesign.actionSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Velocidade de reprodução")
        .accessibilityValue("\(speed.formatted()) vezes")
        .disabled(isAirPlaySpeedLimited)
    }

    private func audioTracksButton(_ player: AVPlayer) -> some View {
        Menu {
            if let item = player.currentItem, let group = audioTrackGroup, !group.options.isEmpty {
                Picker("Trilha de áudio", selection: Binding(get: { audioTrackIndex }, set: { index in
                    guard player.currentItem === item, group.options.indices.contains(index) else { return }
                    let option = group.options[index]
                    item.select(option, in: group)
                    audioTrackIndex = index
                    preferredAudioLanguage = mediaTrackLabels[option]?.language ?? ""
                    showLandscapeControls()
                })) {
                    ForEach(group.options.indices, id: \.self) { index in
                        Text(mediaTrackLabels[group.options[index]]?.name ?? group.options[index].displayName).tag(index)
                    }
                }
                .pickerStyle(.inline)
            } else {
                Text("Nenhuma trilha de áudio disponível")
            }
        } label: {
            Image(systemName: "speaker.wave.2").frame(width: BjornDesign.actionSize, height: BjornDesign.actionSize)
        }
        .accessibilityLabel("Trilha de áudio")
        .disabled(audioTrackGroup?.options.isEmpty ?? true)
        .simultaneousGesture(TapGesture().onEnded { keepLandscapeControlsVisible() })
    }

    private func subtitlesButton(_ player: AVPlayer, _ media: MediaItem) -> some View {
        Menu {
            if let item = player.currentItem, let group = subtitleTrackGroup, !group.options.isEmpty {
                Picker("Legendas", selection: Binding(get: { subtitleTrackIndex }, set: { index in
                    guard player.currentItem === item else { return }
                    let option = group.options.indices.contains(index) ? group.options[index] : nil
                    item.select(option, in: group)
                    subtitleTrackIndex = index
                    preferredSubtitleLanguage = option.flatMap { mediaTrackLabels[$0]?.language } ?? ""
                    showLandscapeControls()
                })) {
                    Text("Desativadas").tag(-1)
                    ForEach(group.options.indices, id: \.self) { index in
                        Text(mediaTrackLabels[group.options[index]]?.name ?? group.options[index].displayName).tag(index)
                    }
                }
                .pickerStyle(.inline)
            } else {
                Text("Sem legendas embutidas")
            }
            if visualTrack != nil { Toggle("Textos traduzidos na imagem", isOn: $showVisualText) }
            Divider()
            subtitleButton(media)
        } label: {
            Image(systemName: "captions.bubble").frame(width: BjornDesign.actionSize, height: BjornDesign.actionSize)
        }
        .accessibilityLabel("Legendas")
        .simultaneousGesture(TapGesture().onEnded { keepLandscapeControlsVisible() })
    }

    private func loadMediaTracks(_ item: AVPlayerItem) async {
        let audio = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        let subtitles = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        var labels: [AVMediaSelectionOption: (name: String, language: String)] = [:]
        for option in (audio?.options ?? []) + (subtitles?.options ?? []) {
            var title = ""
            for metadata in option.availableMetadataFormats.flatMap({ option.metadata(forFormat: $0) }) where metadata.identifier?.rawValue == "uiso/name" {
                title = (try? await metadata.load(.stringValue)) ?? ""
                if title.isEmpty, let data = try? await metadata.load(.dataValue) { title = String(data: data, encoding: .utf8) ?? "" }
            }
            let language = option.extendedLanguageTag ?? option.locale?.identifier ?? ""
            let brazilian = language.hasPrefix("pt") && title.localizedCaseInsensitiveContains("brazil")
            let name = option.displayName(with: Locale(identifier: "pt_BR"))
            labels[option] = (title.isEmpty ? name : "\(name) — \(title)", brazilian ? "pt-BR" : language)
        }
        guard player?.currentItem === item else { return }
        mediaTrackLabels = labels
        for (group, preference) in [(audio, preferredAudioLanguage), (subtitles, preferredSubtitleLanguage)] {
            guard let group else { continue }
            if preference.isEmpty {
                if group === subtitles { item.select(nil, in: group) }
            } else {
                let matches = AVMediaSelectionGroup.mediaSelectionOptions(from: group.options, with: Locale(identifier: preference))
                if let option = group.options.first(where: { labels[$0]?.language == preference && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }) ?? matches.first {
                    item.select(option, in: group)
                }
            }
        }
        audioTrackGroup = audio
        subtitleTrackGroup = subtitles
        updateMediaTrackSelection(item)
    }

    private func updateMediaTrackSelection(_ item: AVPlayerItem) {
        guard player?.currentItem === item else { return }
        audioTrackIndex = audioTrackGroup.flatMap { group in item.currentMediaSelection.selectedMediaOption(in: group).flatMap { group.options.firstIndex(of: $0) } } ?? 0
        subtitleTrackIndex = subtitleTrackGroup.flatMap { group in item.currentMediaSelection.selectedMediaOption(in: group).flatMap { group.options.firstIndex(of: $0) } } ?? -1
    }

    private func playlistButton() -> some View {
        Button { showsSpeedPicker = false; showsPlaylist = true } label: {
            Image(systemName: "list.bullet").frame(width: BjornDesign.actionSize, height: BjornDesign.actionSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Abrir fila de reprodução")
    }

    private var playlistPicker: some View {
        NavigationStack {
            List { queueRows }
                .navigationTitle("Fila de reprodução")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { showsPlaylist = false } } }
        }
    }

    private var playerTab: some View {
        #if os(macOS)
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    if let player, let item = playingItem {
                        if geometry.size.width >= 720 {
                            HStack(alignment: .top, spacing: 24) {
                                desktopNowPlaying(player, item).frame(maxWidth: .infinity)
                                if showsDesktopQueue {
                                    desktopQueue.frame(width: min(340, geometry.size.width * 0.36))
                                        .transition(.move(edge: .trailing).combined(with: .opacity))
                                }
                            }
                            .padding(24)
                        } else {
                            VStack(alignment: .leading, spacing: 24) {
                                desktopNowPlaying(player, item)
                                if showsDesktopQueue {
                                    desktopQueue.transition(.move(edge: .trailing).combined(with: .opacity))
                                }
                            }
                            .padding(16)
                        }
                    } else {
                        ContentUnavailableView("Nada em reprodução", systemImage: "play.rectangle", description: Text("Escolha uma mídia na biblioteca."))
                            .frame(maxWidth: .infinity, minHeight: 300)
                    }
                }
            }
            .navigationTitle("Em reprodução")
        }
        #else
        NavigationStack {
            List {
                searchBar
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowSeparator(.hidden)
                Section {
                    if !searchQuery.isEmpty { searchResults }
                    else {
                        if let player, let item = playingItem { playerSection(player, item) }
                        Text("Fila atual").font(.headline)
                        queueRows
                    }
                } header: {
                    if let player, playingItem != nil {
                        pinnedPlayer(player)
                            .listRowInsets(EdgeInsets())
                    }
                }
                .textCase(nil)
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Player")
        }
        #endif
    }

    #if os(macOS)
    private func desktopNowPlaying(_ player: AVPlayer, _ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Em reprodução").font(.title2.weight(.semibold))
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsDesktopQueue.toggle() }
                } label: {
                    Image(systemName: "sidebar.right").frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .help(showsDesktopQueue ? "Ocultar fila" : "Mostrar fila")
                .accessibilityLabel(showsDesktopQueue ? "Ocultar fila de reprodução" : "Mostrar fila de reprodução")
            }
            if item.content_type.hasPrefix("video/") {
                desktopVideo(player, item)
            } else {
                mediaArtwork(item, size: 176)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let folder = cache.folders.first(where: { $0.id == item.folder_id }) {
                    Text(folder.name).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !item.content_type.hasPrefix("video/") {
                HStack(spacing: 8) {
                    Button { showsSpeedPicker = true } label: {
                        Label("\(speed, specifier: "%.2g")×", systemImage: "speedometer")
                    }
                    .accessibilityLabel("Velocidade de reprodução")
                    audioTracksButton(player)
                    if isBuffering { ProgressView().controlSize(.small) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func desktopVideo(_ player: AVPlayer, _ item: MediaItem) -> some View {
        VStack(spacing: 0) {
            ZStack {
                VideoSurface(player: player)
                if let device = selectedNetworkTV {
                    Color.black
                    VStack(spacing: 8) {
                        Image(systemName: "tv").font(.title2)
                        Text(device.name).font(.headline)
                        if networkTVStatusError { Text("Não foi possível consultar a TV.").font(.caption).foregroundStyle(.secondary) }
                        else if networkTVCommandPending { ProgressView("Enviando comando à TV…").controlSize(.small) }
                        else if networkTVResumeFromStop { Text("TV parada. Ao retomar, o vídeo será preparado novamente.").font(.caption).foregroundStyle(.secondary) }
                    }
                    .foregroundStyle(.white)
                }
                if showVisualText, let visualTrack, !airPlayRouteActive, selectedNetworkTV == nil {
                    VisualSubtitleOverlay(track: visualTrack, time: playbackPosition).allowsHitTesting(false)
                }
                if isBuffering { ProgressView().tint(.white).allowsHitTesting(false) }
            }
            .aspectRatio(isDesktopVideoExpanded ? nil : 16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: isDesktopVideoExpanded ? .infinity : nil)
            .background(.black)
            .overlay(alignment: .topTrailing) {
                Button { closeVideo() } label: {
                    Image(systemName: "xmark").frame(width: 40, height: 40)
                        .background(.black.opacity(0.7), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(8)
                .help("Fechar vídeo")
                .accessibilityLabel("Fechar vídeo e encerrar reprodução")
            }
            VStack(spacing: 0) {
                if playbackDuration > 0 { playbackTimeline(player) }
                else { ProgressView().frame(maxWidth: .infinity) }
                HStack(spacing: 4) {
                    Button { togglePlayback() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(width: 36, height: 44)
                    }
                    .accessibilityLabel(isPlaying ? "Pausar" : "Reproduzir")
                    .disabled(selectedNetworkTV != nil && (networkTVPlaying == nil || networkTVCommandPending))
                    Button { showsDesktopVolume.toggle() } label: {
                        Image(systemName: desktopMuted || desktopVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 36, height: 44)
                    }
                    .accessibilityLabel("Volume")
                    .help(selectedNetworkTV == nil ? "Volume" : "Controle o volume pelo controle da TV")
                    .disabled(selectedNetworkTV != nil)
                    .popover(isPresented: $showsDesktopVolume) {
                        HStack {
                            Button {
                                desktopMuted.toggle()
                                player.isMuted = desktopMuted
                            } label: {
                                Image(systemName: desktopMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            }
                            .accessibilityLabel(desktopMuted ? "Ativar som" : "Silenciar")
                            Slider(value: Binding(get: { desktopVolume }, set: { value in
                                desktopVolume = value
                                desktopMuted = false
                                player.isMuted = false
                                player.volume = Float(value)
                            }), in: 0...1)
                            .frame(width: 120)
                            .accessibilityLabel("Volume")
                        }
                        .padding()
                    }
                    Text("\(timeLabel(playbackPosition)) / \(timeLabel(playbackDuration))")
                        .font(.caption.monospacedDigit())
                        .fixedSize()
                    Spacer(minLength: 0)
                    audioTracksButton(player).disabled(selectedNetworkTV != nil)
                    subtitlesButton(player, item).disabled(selectedNetworkTV != nil)
                    Menu {
                        Menu("Velocidade de reprodução") {
                            ForEach([0.5, 1, 1.25, 1.5, 2, 3, 4], id: \.self) { rate in
                                Button {
                                    setSpeed(rate, player)
                                } label: {
                                    if rate == speed { Label("\(rate, specifier: "%.2g")×", systemImage: "checkmark") }
                                    else { Text("\(rate, specifier: "%.2g")×") }
                                }
                                .disabled(isAirPlaySpeedLimited)
                            }
                            Divider()
                            Button("Personalizada…") { showsSpeedPicker = true }
                        }
                    } label: {
                        Image(systemName: "gearshape").frame(width: 36, height: 44)
                    }
                    .accessibilityLabel("Configurações de reprodução")
                    .help("Configurações de reprodução")
                    .disabled(selectedNetworkTV != nil)
                    castButton()
                    Button { isDesktopVideoExpanded.toggle() } label: {
                        Image(systemName: isDesktopVideoExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .frame(width: 36, height: 44)
                    }
                    .help(isDesktopVideoExpanded ? "Sair do vídeo maximizado" : "Maximizar vídeo")
                    .accessibilityLabel(isDesktopVideoExpanded ? "Sair do vídeo maximizado" : "Maximizar vídeo")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .background(.black.opacity(0.85))
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func closeVideo() {
        savePosition()
        playbackRequest = UUID()
        requestedPlaybackID = nil
        airPlaySpeedTask?.cancel()
        airPlayFileServer.stop()
        if let selectedNetworkTV, let item = playingItem {
            Task {
                do { try await cache.commandTV("stop", device: selectedNetworkTV.id, item: item) }
                catch { playbackError = "Não foi possível confirmar a parada na TV. Use o controle da TV." }
            }
        }
        if let player {
            player.pause()
            player.currentItem?.cancelPendingSeeks()
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            player.replaceCurrentItem(with: nil)
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil; endObserver = nil; stateObserver = nil; itemObserver = nil; externalPlaybackObserver = nil
        player = nil; playingItem = nil; playbackSource = nil; pendingSeek = nil
        preloadedItem = nil; preloadedID = nil
        selectedNetworkTV = nil; networkTVPlaying = nil
        isBuffering = false; preparingAirPlay = false; preparingSpeed = false; airPlayRouteActive = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        isDesktopVideoExpanded = false
        selectedTab = 0
    }

    private var desktopQueue: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Fila atual").font(.headline)
                Spacer()
                Text("\(playbackQueue.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            List { queueRows }
                .listStyle(.plain)
                .frame(height: 380)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    @ViewBuilder private var queueRows: some View {
        if isMusicQueue {
            Button { toggleShuffle() } label: {
                Label(shuffleMusic ? "Ordem aleatória ativada" : "Ordem aleatória", systemImage: shuffleMusic ? "shuffle.circle.fill" : "shuffle")
            }
        }
        if playbackQueue.isEmpty {
            ContentUnavailableView("Fila vazia", systemImage: "list.bullet", description: Text("Abra uma mídia para começar a reprodução."))
        } else {
            ForEach(Array(playbackQueue.enumerated()), id: \.element.id) { index, item in
                Button {
                    playbackQueueIndex = index
                    Task { await playOrStream(item) }
                } label: {
                    HStack {
                        Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text(item.title).lineLimit(2)
                        Spacer()
                        if playingItem?.id == item.id { Image(systemName: "speaker.wave.2.fill").foregroundStyle(BjornDesign.accent) }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func speedControls(_ player: AVPlayer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if preparingSpeed {
                HStack {
                    ProgressView()
                    Text("Preparando \(speed, specifier: "%.2g")× no iPhone…")
                    Spacer()
                    Button("Cancelar") { airPlaySpeedTask?.cancel(); preparingSpeed = false; speed = playbackTimeScale }
                }
                Text("Processamento sob demanda. O original não será alterado.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("0.5").font(.body.monospacedDigit()).foregroundStyle(.secondary)
                speedSlider(player)
                Text("4x").font(.body.monospacedDigit()).frame(width: 40)
            }
            .padding(.bottom, 8)
            if speedQuickAccessEnabled {
                HStack {
                    ForEach([1.0, 1.5, 2.0, 3.0, 4.0], id: \.self) { rate in
                        Button("\(rate, specifier: "%.2g")x") { setSpeed(rate, player) }
                            .buttonStyle(.bordered)
                            .disabled(isAirPlaySpeedLimited)
                            .tint(rate == speed ? BjornDesign.accent : .secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            if isAirPlaySpeedLimited { Text("Velocidade indisponível durante AirPlay.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func speedPicker(_ player: AVPlayer) -> some View {
        NavigationStack {
            Form {
                Section("Velocidade") {
                    if preparingSpeed {
                        Text("Preparando \(speed, specifier: "%.2g")× no iPhone…")
                        Button("Cancelar preparação") { airPlaySpeedTask?.cancel(); preparingSpeed = false; speed = playbackTimeScale }
                    }
                    HStack {
                        speedSlider(player)
                        Text("\(speed, specifier: "%.1f")x").font(.body.monospacedDigit()).frame(width: 40)
                    }
                    if isAirPlaySpeedLimited { Text("Velocidade indisponível durante AirPlay.").font(.caption).foregroundStyle(.secondary) }
                }
                if speedQuickAccessEnabled {
                    Section("Acesso rápido") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))], spacing: 12) {
                            ForEach([0.5, 1, 1.25, 1.5, 2, 3, 4], id: \.self) { rate in
                                Button("\(rate, specifier: "%.2g")x") { setSpeed(rate, player) }
                                    .buttonStyle(.bordered)
                                    .disabled(isAirPlaySpeedLimited)
                                    .tint(rate == speed ? BjornDesign.accent : .secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Velocidade")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { showsSpeedPicker = false } } }
        }
        .presentationDetents([.height(320)])
    }

    private var isAirPlaySpeedLimited: Bool { preparingAirPlay || airPlayRouteActive }
    private var maximumPlaybackSpeed: Double { 4 }

    private func speedSlider(_ player: AVPlayer) -> some View {
        Slider(value: Binding(get: { speed }, set: { setSpeed($0, player) }), in: 0.5...4, step: 0.05)
            .disabled(isAirPlaySpeedLimited)
            .accessibilityLabel("Velocidade")
            .accessibilityHint(isAirPlaySpeedLimited ? "Indisponível durante AirPlay" : "Até 4 vezes")
    }

    private func setSpeed(_ rate: Double, _ player: AVPlayer) {
        guard !isAirPlaySpeedLimited else { return }
        speed = min(maximumPlaybackSpeed, max(0.5, (rate * 20).rounded() / 20))
        player.defaultRate = Float(speed)
        if (player.timeControlStatus != .paused || player.rate > 0), abs(Double(player.rate) - speed) > 0.01 { player.rate = Float(speed) }
        tracePlayback("speed requested: \(speed)", player: player)
    }

    private func playbackTimeline(_ player: AVPlayer, onEditingChanged: ((Bool) -> Void)? = nil) -> some View {
        GeometryReader { geometry in
            Slider(value: $playbackPosition, in: 0...playbackDuration, onEditingChanged: { editing in
                isScrubbing = editing
                onEditingChanged?(editing)
                if !editing { seek(player, at: playbackPosition) }
            })
            .accessibilityLabel("Posição da reprodução")
            .accessibilityValue("\(timeLabel(playbackPosition)) de \(timeLabel(playbackDuration))")
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isScrubbing = true
                    playbackPosition = min(max(0, Double(value.location.x / geometry.size.width) * playbackDuration), playbackDuration)
                }
                .onEnded { _ in
                    isScrubbing = false
                    seek(player, at: playbackPosition)
                })
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                guard geometry.size.width > 0 else { return }
                seek(player, at: min(max(0, Double(value.location.x / geometry.size.width) * playbackDuration), playbackDuration))
            })
        }
        .frame(height: 24)
    }

    private func seek(_ player: AVPlayer, at seconds: Double) {
        if let device = selectedNetworkTV, let item = playingItem {
            Task {
                do { try await cache.commandTV("seek", device: device.id, item: item, position: seconds) }
                catch { playbackError = error.localizedDescription }
            }
            return
        }
        playbackPosition = seconds
        pendingSeek = seconds
        airPlayFileServer.update(position: seconds)
        player.seek(to: CMTime(seconds: seconds / playbackTimeScale, preferredTimescale: 600)) { _ in
            Task { @MainActor in
                guard self.player === player, pendingSeek == seconds else { return }
                pendingSeek = nil
            }
        }
        if let item = playingItem { Task { await cache.savePlaybackPosition(for: item, seconds: seconds, duration: playbackDuration) } }
    }

    private func timeLabel(_ seconds: Double) -> String {
        let value = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    private var breadcrumb: some View {
        Section {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button("Biblioteca") { folderPath.removeAll() }
                        ForEach(folderPath.indices, id: \.self) { index in
                            Image(systemName: "chevron.right").font(.caption)
                            Button(folderPath[index].name) { folderPath = Array(folderPath.prefix(index + 1)) }
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            #endif
        }
    }

    private func folderRow(_ folder: Folder) -> some View {
        let contents = cache.folderContents(in: folder)
        let states = contents.map { cache.downloadStatus(for: $0).state }
        let downloadedCount = states.count { $0 == .downloaded }
        let hasPendingDownloads = states.contains { $0 == .queued || $0 == .downloading }
        let allContentsScheduled = !states.isEmpty && states.allSatisfy { $0 == .queued || $0 == .downloading || $0 == .downloaded }
        return HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "folder.fill")
                    .font(.title3)
                    .frame(width: 32, height: 44)
                Text(folder.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            LibraryRowActions {
            if hasPendingDownloads {
                Button { cache.cancelDownloads(contents) } label: { LibraryActionIcon(name: BjornGlyph.cancel) }
                    .accessibilityLabel("Cancelar downloads de \(folder.name) e subpastas")
            } else if !allContentsScheduled {
                Button { requestBulkDownload(contents) } label: { LibraryActionIcon(name: BjornGlyph.download) }
                    .accessibilityLabel("Baixar \(folder.name) e subpastas")
                    .disabled(contents.isEmpty)
            }
            }
        }
        .buttonStyle(.borderless)
        #if os(macOS)
        .padding(.leading, 16)
        .frame(minHeight: 52)
        #else
        .padding(.leading, 8)
        .frame(minHeight: 72)
        #endif
        .background {
            Button { openFolder(folder) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Abrir \(folder.name)")
        }
        .contextMenu {
            Button { openFolder(folder) } label: { Label("Abrir", systemImage: "folder") }
            Button { addToPlaybackQueue(contents) } label: { Label("Adicionar conteúdos à fila", systemImage: "text.badge.plus") }
            if !allContentsScheduled { Button { requestBulkDownload(contents) } label: { Label("Baixar tudo", systemImage: BjornGlyph.download) } }
            if hasPendingDownloads { Button { cache.cancelDownloads(contents) } label: { Label("Cancelar downloads", systemImage: "xmark.circle") } }
            if downloadedCount > 0 { Button(role: .destructive) { removalFolder = folder } label: { Label("Remover downloads", systemImage: "trash") } }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if downloadedCount > 0 {
                Button(role: .destructive) { removalFolder = folder } label: { Label("Remover downloads", systemImage: "trash") }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !contents.isEmpty && contents.allSatisfy(canQueueBySwipe) {
                Button { enqueueBySwipe(contents) } label: { Label("Enfileirar", systemImage: "text.badge.plus") }
                    .tint(BjornDesign.accent)
            }
        }
        .listRowInsets(EdgeInsets())
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }

    private func mediaRow(_ item: MediaItem) -> some View {
        let download = cache.downloadStatus(for: item)
        let isDownloaded = cache.localURL(for: item) != nil
        let isUnavailable = (item.isAvailable == false || cache.connection == .offline) && !isDownloaded
        let isPlaying = playingItem?.id == item.id
        return HStack(alignment: .center, spacing: 8) {
                mediaDetails(item, download)
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                LibraryRowActions {
                mediaAction(item, download)
                }
        }
        .buttonStyle(.borderless)
        .opacity(isUnavailable ? 0.55 : 1)
        #if os(macOS)
        .padding(.leading, 16)
        .padding(.vertical, 4)
        .frame(minHeight: 52)
        #else
        .padding(.leading, 8)
        .padding(.bottom, 4)
        .frame(minHeight: 76)
        #endif
        .background {
            Button { open(item) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isUnavailable || (!item.isReady && !isDownloaded))
            .accessibilityLabel(isPlaying ? "Pausar ou retomar \(item.title)" : isReaderDocument(item) ? "Abrir \(item.title)" : "Reproduzir \(item.title)")
            .accessibilityValue(item.processing_state == "failed" ? "Falha no preparo. \(item.processing_error ?? "Causa não registrada. Consulte o Server.")" : isDownloaded ? (item.missingFromServer == true ? "Baixado, não está mais no servidor" : "Baixado") : !item.isReady ? (item.processing_state == "processing" ? "Preparando" : "Aguardando preparo") : isUnavailable ? "Indisponível" : download.state == .downloading ? "Baixando" : download.state == .queued ? "Na fila de download" : download.state == .failed ? "Falha no download" : "Streaming")
        }
        .listRowInsets(EdgeInsets())
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .contextMenu {
            Button { open(item) } label: { Label(isReaderDocument(item) ? "Abrir no leitor" : "Abrir", systemImage: isReaderDocument(item) ? "doc" : "play.fill") }
                .disabled(!item.isReady && !isDownloaded)
            if item.content_type.hasPrefix("video/") {
                subtitleButton(item)
            }
            if !isReaderDocument(item) { Button { addToPlaybackQueue([item]) } label: { Label("Adicionar à fila", systemImage: "text.badge.plus") }.disabled(!item.isReady) }
            if download.state == .queued || download.state == .downloading {
                Button { cache.prioritize(item) } label: { Label("Priorizar download", systemImage: "arrow.up.to.line") }
            }
            Button { requestSingleDownload(item) } label: { Label("Baixar arquivo", systemImage: BjornGlyph.download) }
                .disabled(!item.isReady)
            Button { requestBulkDownload(downloadsStarting(at: item)) } label: { Label("Baixar este e todos os arquivos adiante", systemImage: "arrow.down.to.line.compact") }
            if isDownloaded { Button(role: .destructive) { cache.removeDownload(item) } label: { Label("Remover download", systemImage: "trash") } }
        }
        .draggable(item.id)
        .dropDestination(for: String.self) { ids, _ in
            guard let sourceID = ids.first else { return false }
            reorder(sourceID, before: item)
            return true
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if isDownloaded {
                Button(role: .destructive) { cache.removeDownload(item) } label: { Label("Remover download", systemImage: "trash") }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if canQueueBySwipe(item) {
                Button { enqueueBySwipe([item]) } label: { Label("Enfileirar", systemImage: "text.badge.plus") }
                    .tint(BjornDesign.accent)
            }
        }
        .listRowBackground(playingItem?.id == item.id ? BjornDesign.accent.opacity(0.12) : Color.clear)
    }

    private func reorder(_ sourceID: String, before destination: MediaItem) {
        guard sourceID != destination.id,
              let source = cache.items.first(where: { $0.id == sourceID }),
              source.folder_id == destination.folder_id, source.server_id == destination.server_id else { return }
        var contents = cache.items.filter { $0.folder_id == destination.folder_id && $0.server_id == destination.server_id }
        contents.removeAll { $0.id == sourceID }
        guard let index = contents.firstIndex(where: { $0.id == destination.id }) else { return }
        contents.insert(source, at: index)
        Task { await cache.reorder(contents.map(\.id), folderID: destination.folder_id) }
    }

    private func canQueueBySwipe(_ item: MediaItem) -> Bool {
        guard item.isReady, !isReaderDocument(item) else { return false }
        guard let playingItem else { return playbackQueue.isEmpty }
        return mediaKind(for: item) == mediaKind(for: playingItem)
    }

    private func enqueueBySwipe(_ items: [MediaItem]) {
        guard let first = items.first, items.allSatisfy(canQueueBySwipe) else { return }
        let startsPlayback = playbackQueue.isEmpty
        addToPlaybackQueue(items)
        if startsPlayback { Task { await playOrStream(first) } }
    }

    private func open(_ item: MediaItem) {
        guard item.isReady || cache.localURL(for: item) != nil else { cache.status = "Arquivo ainda não está pronto para iPhone"; return }
        searchText = ""
        if isReaderDocument(item) {
            if let url = cache.localURL(for: item) { openInReader(url) }
            else {
                openWhenReadyID = item.id
                requestSingleDownload(item)
            }
            return
        }
        selectedTab = 1
        if playingItem?.id == item.id { togglePlayback() }
        else { Task { await startPlaybackQueue(with: item) } }
    }

    private func isReaderDocument(_ item: MediaItem) -> Bool { ["pdf", "epub", "cbz", "cbr", "txt"].contains(URL(fileURLWithPath: item.sort_key).pathExtension.lowercased()) }

    private func openInReader(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    private func downloadsStarting(at item: MediaItem) -> [MediaItem] {
        let siblings = cache.items.filter { $0.folder_id == item.folder_id }
        guard let index = siblings.firstIndex(where: { $0.id == item.id }) else { return [item] }
        return Array(siblings[index...])
    }

    private func requestSingleDownload(_ item: MediaItem, inQueue: Bool = false) {
        if cache.waitingForWiFi {
            if inQueue { pendingQueueMeteredDownload = item } else { pendingMeteredDownload = item }
        } else { Task { await cache.download(item, allowsCellular: false, overrideManualRemoval: true, priority: true) } }
    }

    private func requestBulkDownload(_ items: [MediaItem]) {
        let pending = items.filter {
            switch cache.downloadStatus(for: $0).state {
            case .notDownloaded, .failed: true
            case .queued, .downloading, .downloaded: false
            }
        }
        let bytes = pending.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        guard !pending.isEmpty else { return }
        pendingBulkDownload = .init(items: pending, bytes: bytes)
    }

    @ViewBuilder
    private func mediaDetails(_ item: MediaItem, _ download: DownloadStatus) -> some View {
        let isDownloaded = cache.localURL(for: item) != nil
        HStack(alignment: .center, spacing: 8) {
            #if os(macOS)
            mediaArtwork(item, size: 36, preview: true)
            #else
            mediaArtwork(item, size: 44, preview: true)
            #endif
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                if isDownloaded {
                    Label(item.missingFromServer == true ? "Baixado · não está mais no servidor" : "Baixado", systemImage: BjornGlyph.completed)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !item.isReady && (!isDownloaded || item.processing_state == "failed") {
                    HStack(spacing: 5) {
                        if item.processing_state == "processing" {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: item.processing_state == "failed" ? BjornGlyph.failure : BjornGlyph.waiting)
                        }
                        Text(item.processing_state == "failed" ? "Falha no preparo" : item.processing_state == "processing" ? "Preparando" : "Aguardando preparo")
                    }
                    .font(.caption)
                    .foregroundStyle(item.processing_state == "failed" ? .red : .secondary)
                    if item.processing_state == "failed" {
                        Text(item.processing_error ?? "Causa não registrada. Consulte o Server.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let retryable = item.processing_retryable {
                            Text(retryable ? "Pode ser tentado novamente." : "Corrija a causa antes de tentar novamente.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else if item.isAvailable == false && !isDownloaded {
                    Text("Indisponível")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if cache.connection == .offline && cache.localURL(for: item) == nil {
                    Text("Indisponível offline")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if download.state == .downloading || download.state == .queued {
                    Text(download.state == .queued ? "Na fila de download" : download.expected > 0 ? "Download \(min(100, Int(Double(download.downloaded) / Double(download.expected) * 100)))%" : "Baixando…")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    ProgressView(value: download.fractionCompleted)
                        .progressViewStyle(.linear)
                        .tint(BjornDesign.accent)
                        .accessibilityLabel(download.expected > 0 ? "Baixando \(Int(Double(download.downloaded) / Double(download.expected) * 100))%" : "Baixando")
                } else if download.state == .failed {
                    Label("Falha no download", systemImage: BjornGlyph.failure)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if mediaKind(for: item) != "music", cache.watchedProgress(for: item) >= 0.9 {
                    Text("Visto")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.secondary.opacity(0.12), in: Capsule())
                } else if mediaKind(for: item) != "music", cache.watchedProgress(for: item) > 0 {
                    ProgressView(value: cache.watchedProgress(for: item))
                        .progressViewStyle(.linear)
                        .tint(.secondary)
                        .accessibilityLabel("Assistido \(Int(cache.watchedProgress(for: item) * 100))%")
                } else if !isDownloaded {
                    Text("Streaming").font(.caption).foregroundStyle(.secondary)
                }
                if isDownloaded, let bytes = cache.downloadBytes(for: item) {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Espaço ocupado: \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func mediaAction(_ item: MediaItem, _ status: DownloadStatus) -> some View {
        Group {
            if status.state == .downloaded && item.missingFromServer == true {
                Button(role: .destructive) { downloadToRemove = item } label: { LibraryActionIcon(name: "trash") }
                    .accessibilityLabel("Remover download de \(item.title)")
            } else if !item.isReady {
                EmptyView()
            } else {
            switch status.state {
            case .downloaded:
                EmptyView()
            case .downloading, .queued:
                Button { cache.cancelDownloads([item]) } label: { LibraryActionIcon(name: BjornGlyph.cancel) }
                    .accessibilityLabel("Cancelar download de \(item.title)")
            case .notDownloaded:
                downloadButton(item)
            case .failed:
                Button { requestSingleDownload(item) } label: {
                    LibraryActionIcon(name: BjornGlyph.retry)
                }
                    .accessibilityLabel("Tentar baixar \(item.title) novamente")
            }
            }
        }
        .font(.body)
        .foregroundStyle(.primary)
    }

    private func downloadButton(_ item: MediaItem) -> some View {
        Button { requestSingleDownload(item) } label: { LibraryActionIcon(name: BjornGlyph.download) }
            .accessibilityLabel("Baixar \(item.title)")
    }

    private func stream(_ item: MediaItem) async {
        requestedPlaybackID = item.id
        guard let url = try? cache.streamingURL(for: item) else {
            playbackError = "Streaming indisponível. Verifique a conexão com o servidor."
            return
        }
        await play(item, url: url)
    }

    private func playOrStream(_ item: MediaItem) async {
        if let device = selectedNetworkTV, let previous = playingItem, previous.id != item.id {
            do { try await cache.commandTV("stop", device: device.id, item: previous) }
            catch { playbackError = error.localizedDescription; return }
            selectedNetworkTV = nil
        }
        guard item.isReady || cache.localURL(for: item) != nil else { cache.status = "Arquivo ainda não está pronto para iPhone"; return }
        if cache.localURL(for: item) == nil { await stream(item) }
        else { await play(item) }
    }

    private func mediaKind(for item: MediaItem) -> String {
        var folder = cache.folders.first { $0.id == item.folder_id }
        while let current = folder {
            if let kind = current.media_kind { return kind }
            folder = cache.folders.first { $0.id == current.parent_id }
        }
        return item.content_type.hasPrefix("video/") ? "video" : "podcast"
    }

    private var isMusicQueue: Bool { playbackQueue.first.map { mediaKind(for: $0) == "music" } ?? false }

    private func startPlaybackQueue(with item: MediaItem) async {
        let kind = mediaKind(for: item)
        let siblings = cache.items.filter { $0.isReady && $0.server_id == item.server_id && $0.folder_id == item.folder_id && mediaKind(for: $0) == kind }
        guard let index = siblings.firstIndex(where: { $0.id == item.id }) else {
            playbackQueue = [item]; playbackQueueIndex = 0; shuffleMusic = false
            await playOrStream(item)
            return
        }
        playbackQueue = siblings; playbackQueueIndex = index
        if kind != "music" { shuffleMusic = false }
        if shuffleMusic { shuffleRemaining() }
        await playOrStream(item)
    }

    private func addToPlaybackQueue(_ items: [MediaItem]) {
        guard let first = items.first(where: { $0.isReady }) else { return }
        let kind = mediaKind(for: first)
        let additions = items.filter { $0.isReady && mediaKind(for: $0) == kind }
        if playbackQueue.isEmpty || playbackQueue.contains(where: { mediaKind(for: $0) != kind }) {
            playbackQueue = additions; playbackQueueIndex = 0; shuffleMusic = false
        } else {
            playbackQueue.append(contentsOf: additions.filter { candidate in !playbackQueue.contains { $0.id == candidate.id } })
        }
    }

    private func toggleShuffle() {
        guard isMusicQueue else { return }
        shuffleMusic.toggle()
        if shuffleMusic { shuffleRemaining() }
    }

    private func shuffleRemaining() {
        guard playbackQueueIndex + 1 < playbackQueue.count else { return }
        playbackQueue.replaceSubrange((playbackQueueIndex + 1)..., with: playbackQueue.dropFirst(playbackQueueIndex + 1).shuffled())
    }

    private func togglePlayback() {
        guard let player else { return }
        if let device = selectedNetworkTV, let item = playingItem {
            guard let playing = networkTVPlaying, !networkTVCommandPending else { return }
            networkTVCommandPending = true
            Task {
                defer { networkTVCommandPending = false }
                do { try await cache.commandTV(playing ? "pause" : "play", device: device.id, item: item); networkTVPlaying = !playing }
                catch { playbackError = error.localizedDescription }
            }
            return
        }
        if player.timeControlStatus != .paused { player.pause(); savePosition() }
        else { player.defaultRate = Float(airPlayRouteActive ? 1 : speed); player.play() }
        playbackPresentation.refresh(player)
    }

    private func useDownloadedPlaybackIfAvailable() {
        guard playbackTimeScale == 1, !preparingSpeed else { return }
        if let item = playingItem, requestedPlaybackID == item.id,
           playbackSource?.isFileURL == true, cache.localURL(for: item) == nil {
            let position = pendingSeek ?? player?.currentTime().seconds ?? playbackPosition
            let paused = player?.timeControlStatus == .paused && !isBuffering
            player?.pause()
            guard item.isAvailable != false, cache.connection != .offline,
                  let source = try? cache.streamingURL(for: item) else {
                playbackError = "Download removido. Conecte ao servidor para continuar."
                return
            }
            playbackSource = source
            Task {
                guard requestedPlaybackID == item.id else { return }
                await play(item, url: source, resumeAt: position.isFinite ? position : playbackPosition, paused: paused)
            }
            return
        }
        guard !preparingAirPlay, let item = playingItem, requestedPlaybackID == item.id,
              let local = cache.localURL(for: item),
              playbackSource?.isFileURL == false || loadedLocalRevision != cache.localRevision(for: item),
              player?.isExternalPlaybackActive != true else { return }
        playbackSource = local
        loadedLocalRevision = cache.localRevision(for: item)
        let position = pendingSeek ?? player?.currentTime().seconds ?? playbackPosition
        let paused = player?.timeControlStatus == .paused && !isBuffering
        Task { await play(item, url: local, resumeAt: position.isFinite ? position : playbackPosition, paused: paused) }
    }

    private func recoverAfterAirPlay(_ disconnectedPlayer: AVPlayer) {
        guard player === disconnectedPlayer, !resetPlaybackAfterAirPlay,
              let item = playingItem, requestedPlaybackID == item.id else { return }
        #if os(iOS)
        // Replacing an item briefly drops external playback without disconnecting the TV route.
        guard !AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: { $0.portType == .airPlay }) else { return }
        #endif
        // Route and AVPlayer notifications may arrive in either order; both recover the same player.
        preparingAirPlay = false
        airPlayRouteActive = false
        resetPlaybackAfterAirPlay = true
        externalPlaybackObserver = nil
        let request = UUID()
        playbackRequest = request
        airPlaySpeedTask?.cancel()
        preparingSpeed = false
        let position = pendingSeek ?? (disconnectedPlayer.currentTime().seconds * playbackTimeScale)
        let paused = disconnectedPlayer.timeControlStatus == .paused
        Task {
            guard player === disconnectedPlayer, requestedPlaybackID == item.id, playbackRequest == request else { return }
            await play(item, url: cache.playbackURL(for: item), resumeAt: position.isFinite ? position : playbackPosition, paused: paused, resetPlayer: true)
        }
    }

    private func play(_ item: MediaItem, url: URL? = nil, resumeAt: Double? = nil, paused: Bool = false, resetPlayer: Bool = false, preparedRate: Double? = nil) async {
        guard item.isReady || cache.localURL(for: item) != nil else { cache.status = "Arquivo ainda não está pronto para iPhone"; return }
        if preparedRate == nil { airPlaySpeedTask?.cancel(); preparingSpeed = false }
        if playingItem?.id != item.id { preparingAirPlay = false }
        requestedPlaybackID = item.id
        var usingAirPlay = !resetPlayer && !resetPlaybackAfterAirPlay && (preparingAirPlay || player?.isExternalPlaybackActive == true)
        #if os(iOS)
        if !resetPlayer && !resetPlaybackAfterAirPlay {
            usingAirPlay = usingAirPlay || AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
        }
        #endif
        var useServerAirPlay = true
        var localTestURL: URL?
        #if DEBUG
        useServerAirPlay = ProcessInfo.processInfo.environment["BJORN_AIRPLAY_LOCAL_TEST"] != "1"
        if !useServerAirPlay, preparedRate == nil {
            guard let local = cache.localURL(for: item) else { playbackError = "Baixe o arquivo para o teste local de AirPlay."; return }
            localTestURL = local
        }
        #endif
        let airPlayURL = useServerAirPlay && preparedRate == nil && usingAirPlay && item.content_type.hasPrefix("video/") && (cache.connection == .local || cache.connection == .web)
            ? cache.localURL(for: item) ?? (try? cache.airPlayURL(for: item)) : nil
        if airPlayURL != nil { preparingAirPlay = true }
        if preparedRate != nil { preparingAirPlay = false }
        airPlayRouteActive = usingAirPlay
        guard preparedRate == nil || usingAirPlay else { return }
        // An explicit streaming/download URL must not bypass the TV-compatible source.
        guard var url = localTestURL ?? airPlayURL ?? url ?? cache.playbackURL(for: item) else { return }
        let request = UUID()
        playbackRequest = request
        playbackError = nil
        let position = if let resumeAt { resumeAt } else { await cache.resumePosition(for: item) }
        guard playbackRequest == request else { return }
        if usingAirPlay, let rate = preparedRate, rate != 1 {
            do {
                let stream = try await AirPlaySpeedStream(source: url, rate: rate, position: position)
                try Task.checkCancellation()
                guard playbackRequest == request else { return }
                url = try await airPlayFileServer.serve(stream)
            } catch {
                if !Task.isCancelled { playbackError = "Não foi possível preparar a transmissão: \(error.localizedDescription)" }
                return
            }
            guard !Task.isCancelled, playbackRequest == request else { return }
        } else if usingAirPlay, url.isFileURL, item.content_type.hasPrefix("video/") {
            do { url = try await airPlayFileServer.serve(url) }
            catch { playbackError = "Não foi possível enviar o arquivo do iPhone à TV: \(error.localizedDescription)"; return }
            guard playbackRequest == request else { return }
        } else if preparedRate == nil || preparedRate == 1 { airPlayFileServer.stop() }
        savePosition()
        let needsNewPlayer = resetPlayer || resetPlaybackAfterAirPlay || self.player?.status == .failed
        if needsNewPlayer {
            // Release the old external-playback participant before reactivating the audio session.
            player?.pause()
            player?.allowsExternalPlayback = false
            player?.currentItem?.cancelPendingSeeks()
            player?.replaceCurrentItem(with: nil)
            #if os(iOS)
            if #available(iOS 26.0, *) { AVRoutingPlaybackArbiter.shared().preferredParticipantForExternalPlayback = nil }
            #endif
        }
        #if !os(macOS)
        do {
            if needsNewPlayer { try AVAudioSession.sharedInstance().setActive(false) }
            let video = item.content_type.hasPrefix("video/")
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: video ? .moviePlayback : .default, policy: video ? .longFormVideo : .longFormAudio, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            playbackError = "Não foi possível preparar a saída de reprodução: \(error.localizedDescription)"
            return
        }
        #endif
        player?.pause()
        let timeScale = preparedRate ?? 1
        playbackTimeScale = timeScale
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil; stateObserver = nil; itemObserver = nil; endObserver = nil; externalPlaybackObserver = nil
        resetPlaybackAfterAirPlay = false
        let playerItem = preloadedID == item.id && (preloadedItem?.asset as? AVURLAsset)?.url == url ? preloadedItem : nil
        preloadedItem = nil; preloadedID = nil
        let itemToPlay = playerItem ?? AVPlayerItem(url: url)
        itemToPlay.preferredForwardBufferDuration = 10 / timeScale
        audioTrackGroup = nil; subtitleTrackGroup = nil
        let player = needsNewPlayer ? AVPlayer() : (self.player ?? AVPlayer())
        player.replaceCurrentItem(with: itemToPlay)
        player.automaticallyWaitsToMinimizeStalling = true
        player.allowsExternalPlayback = true
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
        player.externalPlaybackVideoGravity = .resizeAspect
        if #available(iOS 26.0, *) {
            let routing = AVRoutingPlaybackArbiter.shared()
            routing.preferredParticipantForExternalPlayback = !resetPlayer && item.content_type.hasPrefix("video/") ? player : nil
        }
        #endif
        #if os(macOS)
        player.isMuted = desktopMuted; player.volume = Float(desktopVolume)
        #else
        player.isMuted = false; player.volume = 1
        #endif
        player.defaultRate = Float(usingAirPlay ? 1 : speed)
        self.player = player; playingItem = item; playbackSource = url; loadedLocalRevision = url.isFileURL ? cache.localRevision(for: item) : nil; playbackPosition = position; pendingSeek = position; playbackDuration = 0; isBuffering = true
        playbackPresentation.observe(player)
        tracePlayback("item replaced", player: player)
        externalPlaybackObserver = player.observe(\.isExternalPlaybackActive, options: [.old, .new]) { observed, change in
            let disconnected = change.oldValue == true && change.newValue == false
            Task { @MainActor in
                guard self.player === observed, observed.currentItem === itemToPlay else { return }
                tracePlayback("external playback changed", player: observed)
                if observed.isExternalPlaybackActive {
                    airPlayRouteActive = true
                    prepareAirPlay(observed)
                    observed.defaultRate = 1
                    if observed.rate != 0 { observed.rate = 1 }
                }
                if disconnected { recoverAfterAirPlay(observed) }
            }
        }
        playbackQueueIndex = playbackQueue.firstIndex(where: { $0.id == item.id }) ?? 0
        configureRemoteCommands()
        preloadNext(after: item)
        itemObserver = itemToPlay.observe(\.status, options: [.initial, .new]) { observed, _ in
            Task { @MainActor in
                guard player.currentItem === observed else { return }
                if observed.status == .readyToPlay {
                    await loadMediaTracks(observed)
                    guard player.currentItem === observed else { return }
                    // An EVENT playlist may still be generating the segment containing the saved position.
                    if url.pathExtension == "m3u8", position > 0 {
                        let deadline = Date().addingTimeInterval(180)
                        while observed.seekableTimeRanges.last.map({ CMTimeRangeGetEnd($0.timeRangeValue).seconds < position / timeScale }) ?? true {
                            guard player.currentItem === observed, observed.status == .readyToPlay else { return }
                            guard Date() < deadline else {
                                isBuffering = false
                                playbackError = "A preparação do vídeo para a TV demorou demais. Tente novamente."
                                return
                            }
                            try? await Task.sleep(for: .milliseconds(250))
                        }
                    }
                    startPlayer(player, item: observed, position: position / timeScale, paused: paused)
                    if paused { isBuffering = false }
                    return
                }
                guard observed.status == .failed else { return }
                tracePlayback("item failed", player: player)
                isBuffering = false
                if preparingAirPlay || player.isExternalPlaybackActive {
                    player.pause()
                    playbackError = "A TV não conseguiu carregar esta mídia. Desconecte o AirPlay para continuar no celular."
                    return
                }
                if !url.isFileURL {
                    if let local = cache.localURL(for: item) {
                        await play(item, url: local, resumeAt: playbackPosition)
                        return
                    }
                    playbackError = "Streaming indisponível. Verifique a conexão com o servidor."
                } else { cache.status = "Não foi possível reproduzir: \(observed.error?.localizedDescription ?? item.title)" }
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [cache] time in
            guard player.currentItem === itemToPlay, selectedNetworkTV == nil else { return }
            let seconds = time.seconds * timeScale
            let duration = (player.currentItem?.duration.seconds ?? 0) * timeScale
            guard seconds.isFinite else { return }
            Task { @MainActor in
                guard player.currentItem === itemToPlay else { return }
                playbackPresentation.refresh(player)
                guard pendingSeek == nil else { return }
                airPlayFileServer.update(position: seconds)
            }
            if scenePhase == .active, !isScrubbing, pendingSeek == nil { playbackPosition = seconds; playbackDuration = duration.isFinite ? duration : 0 }
            updateNowPlaying(item, player: player)
        }
        stateObserver = player.observe(\.timeControlStatus, options: [.new]) { [cache, weak player] _, _ in
            guard let player else { return }
            Task { @MainActor in
                guard player.currentItem === itemToPlay else { return }
                tracePlayback("time control changed", player: player)
                let status = player.timeControlStatus
                isBuffering = status == .waitingToPlayAtSpecifiedRate
                if status == .playing { cache.markPlayed(item) }
                playbackPresentation.refresh(player)
                if status == .paused { savePosition() }
                updateNowPlaying(item, player: player)
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [cache] _ in
            Task { @MainActor in
                guard player.currentItem === itemToPlay else { return }
                let duration = (player.currentItem?.duration.seconds ?? 0) * timeScale
                cache.markCompleted(item, duration: duration)
                Task { await cache.savePlaybackPosition(for: item, seconds: duration, duration: duration) }
                if autoPlayNext, let next = adjacentQueueItem(to: item, offset: 1) { await playOrStream(next) }
            }
        }
    }

    private func startPlayer(_ player: AVPlayer, item: AVPlayerItem, position: Double, paused: Bool) {
        let duration = item.duration.seconds
        let position = position.isFinite && position >= 0 && (!duration.isFinite || position < duration - 0.5) ? position : 0
        let originalPosition = position * playbackTimeScale
        pendingSeek = originalPosition
        airPlayFileServer.update(position: originalPosition)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            Task { @MainActor in
                guard player.currentItem === item else { return }
                if self.pendingSeek == originalPosition { self.pendingSeek = nil }
                #if DEBUG
                print("Bjorn seek: finished=\(finished); time=\(player.currentTime().seconds); external=\(player.isExternalPlaybackActive)")
                #endif
                // An interrupted seek still honors play, but AirPlay must finish seeking first.
                if !paused { player.play() }
            }
        }
    }

    private func tracePlayback(_ event: String, player: AVPlayer) {
        #if DEBUG
        let error = player.currentItem?.error as NSError?
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        print("Bjorn route: policy=\(session.routeSharingPolicy.rawValue); outputs=\(session.currentRoute.outputs.map { $0.portType.rawValue })")
        #endif
        print("Bjorn playback: \(event); item=\(playingItem?.id ?? "none"); local=\(playbackSource?.isFileURL ?? false); host=\(playbackSource?.host ?? "local"); status=\(player.currentItem?.status.rawValue ?? -1); control=\(player.timeControlStatus.rawValue); rate=\(player.rate); time=\(player.currentTime().seconds); external=\(player.isExternalPlaybackActive); waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "none"); error=\(error?.domain ?? "none"):\(error?.code ?? 0)")
        #endif
    }

    private func adjacentQueueItem(to item: MediaItem, offset: Int) -> MediaItem? {
        guard let index = playbackQueue.firstIndex(where: { $0.id == item.id }), playbackQueue.indices.contains(index + offset) else { return nil }
        return playbackQueue[index + offset]
    }

    private func preloadNext(after item: MediaItem) {
        guard let next = adjacentQueueItem(to: item, offset: 1), let url = cache.playbackURL(for: next) else { return }
        let asset = AVURLAsset(url: url)
        preloadedID = next.id; preloadedItem = AVPlayerItem(asset: asset)
        Task { _ = try? await asset.load(.isPlayable) }
    }


    private func savePosition() {
        guard let player, let item = playingItem else { return }
        let seconds = pendingSeek ?? (player.currentTime().seconds * playbackTimeScale), duration = (player.currentItem?.duration.seconds ?? 0) * playbackTimeScale
        Task { await cache.savePlaybackPosition(for: item, seconds: seconds, duration: duration) }
    }

    private func saveProgressPeriodically() async {
        guard playingItem != nil else { return }
        let timer = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                await MainActor.run {
                    if selectedNetworkTV == nil, !isScrubbing, pendingSeek == nil, player?.timeControlStatus == .playing { savePosition() }
                }
            }
        }
        await withTaskCancellationHandler { await timer.value } onCancel: { timer.cancel() }
    }

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.removeTarget(nil); commands.pauseCommand.removeTarget(nil); commands.togglePlayPauseCommand.removeTarget(nil)
        commands.nextTrackCommand.removeTarget(nil); commands.previousTrackCommand.removeTarget(nil)
        commands.playCommand.addTarget { _ in
            guard let player else { return .commandFailed }
            player.defaultRate = Float(airPlayRouteActive ? 1 : speed); player.play(); return .success
        }
        commands.pauseCommand.addTarget { _ in
            guard let player else { return .commandFailed }
            player.pause(); savePosition(); return .success
        }
        commands.togglePlayPauseCommand.addTarget { _ in togglePlayback(); return .success }
        commands.nextTrackCommand.addTarget { _ in
            guard let item = playingItem, let next = adjacentQueueItem(to: item, offset: 1) else { return .commandFailed }
            Task { await playOrStream(next) }
            return .success
        }
        commands.previousTrackCommand.addTarget { _ in
            guard let item = playingItem, let previous = adjacentQueueItem(to: item, offset: -1) else { return .commandFailed }
            Task { await playOrStream(previous) }
            return .success
        }
    }

    private func updateNowPlaying(_ item: MediaItem, player: AVPlayer) {
        let duration = (player.currentItem?.duration.seconds ?? 0) * playbackTimeScale
        let elapsed = pendingSeek ?? (player.currentTime().seconds * playbackTimeScale)
        var info: [String: Any] = [MPMediaItemPropertyTitle: item.title, MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? Double(player.rate) * playbackTimeScale : 0]
        if duration.isFinite, duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if elapsed.isFinite, elapsed >= 0 { info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

private struct NetworkTVView: View {
    @ObservedObject var cache: MediaCache
    let item: MediaItem
    let player: AVPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var devices: [MediaCache.NetworkTV] = []
    @Binding var selected: MediaCache.NetworkTV?
    let position: () -> Double
    let prepareAirPlay: () -> Void
    @State private var loading = false
    @State private var preparingPlayback = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transmitir").font(.headline)
                Spacer()
                Button { search() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 32, height: 32)
                }
                .disabled(loading)
                .help("Buscar aparelhos novamente")
                .accessibilityLabel("Buscar aparelhos novamente")
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 32, height: 32)
                }
                .help("Fechar")
                .accessibilityLabel("Fechar")
                .keyboardShortcut(.cancelAction)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 12)

            HStack(spacing: 12) {
                Text("AirPlay")
                Spacer()
                AirPlayPicker(player: player, video: item.content_type.hasPrefix("video/"), prepare: prepareAirPlay)
                    .frame(width: 32, height: 32)
                    .accessibilityLabel("Escolher aparelho AirPlay")
            }
            .frame(minHeight: 44)

            Divider().padding(.vertical, 4)

            if loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(preparingPlayback ? "Preparando vídeo para a TV…" : "Buscando TVs na rede…").foregroundStyle(.secondary)
                }
                .frame(minHeight: 44, alignment: .leading)
            } else if devices.isEmpty && error == nil {
                Text("Nenhuma TV encontrada. Tente buscar novamente.")
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44, alignment: .leading)
            }

            if !devices.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(devices) { device in
                            Button { send("start", to: device) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "tv").foregroundStyle(.secondary)
                                        .frame(width: 20)
                                    Text(device.name).lineLimit(2).multilineTextAlignment(.leading)
                                    Spacer(minLength: 8)
                                    if selected?.id == device.id {
                                        Image(systemName: "checkmark").foregroundStyle(BjornDesign.accent)
                                    } else {
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(loading)
                        }
                    }
                }
                .frame(height: CGFloat(min(devices.count, 4)) * 44)
            }

            if let error {
                Text(error).font(.callout).foregroundStyle(.secondary).padding(.top, 8)
            }
        }
        .padding(16)
        #if os(macOS)
        .frame(width: 340)
        #else
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        .task { search() }
    }

    private func search() {
        loading = true; error = nil
        Task {
            do { devices = try await cache.networkTVs(for: item) }
            catch { self.error = "Não foi possível buscar TVs: \(error.localizedDescription)" }
            loading = false
        }
    }

    private func send(_ action: String, to device: MediaCache.NetworkTV) {
        loading = true; preparingPlayback = action == "start"; error = nil
        Task {
            do {
                let current = position()
                try await cache.commandTV(action, device: device.id, item: item, position: action == "start" && current.isFinite ? max(0, current) : 0)
                if action == "start" { player.pause(); selected = device; dismiss() }
                if action == "stop" { selected = nil }
            } catch { self.error = error.localizedDescription }
            loading = false; preparingPlayback = false
        }
    }
}

private struct MediaStorageView: View {
    @ObservedObject var cache: MediaCache
    @State private var usage: LocalMediaStorage?
    @State private var error: String?
    @State private var removal: [MediaItem] = []

    var body: some View {
        List {
            if let usage {
                Section("Neste dispositivo") {
                    amount(usage.complete ? "Total medido" : "Total parcial", usage.total)
                    amount("Downloads", usage.downloads)
                    amount("Cache", usage.cache)
                    amount("Arquivos temporários", usage.temporary)
                    amount("Arquivos sem registro", usage.untracked)
                    #if os(iOS)
                    amount("Outros dados do app", usage.other)
                    #endif
                }
                Section("Downloads por item") {
                    let titles = Dictionary(cache.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let entries = usage.items.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                    if entries.isEmpty { Text("Nenhum download encontrado").foregroundStyle(.secondary) }
                    ForEach(entries, id: \.key) { entry in
                        amount(titles[entry.key]?.title ?? "Item sem título no catálogo", entry.value)
                            .swipeActions {
                                if let item = titles[entry.key] {
                                    Button("Remover", role: .destructive) { removal = [item] }
                                }
                            }
                            .contextMenu {
                                if let item = titles[entry.key] {
                                    Button("Remover download", role: .destructive) { removal = [item] }
                                }
                            }
                    }
                    let removable = entries.compactMap { titles[$0.key] }
                    if !removable.isEmpty {
                        Button("Remover todos os downloads listados", role: .destructive) { removal = removable }
                    }
                }
            } else if let error {
                Text(error)
            } else {
                ProgressView("Medindo arquivos…")
            }
        }
        .navigationTitle("Armazenamento")
        .toolbar { Button("Atualizar", systemImage: "arrow.clockwise") { Task { await update() } } }
        .task { await update() }
        .refreshable { await update() }
        .confirmationDialog("Remover cópias deste dispositivo?", isPresented: Binding(
            get: { !removal.isEmpty }, set: { if !$0 { removal = [] } }
        )) {
            Button("Remover", role: .destructive) {
                removal.forEach(cache.removeDownload)
                removal = []
                Task { await update() }
            }
        } message: {
            Text("Os arquivos no servidor serão preservados.")
        }
    }

    private func update() async {
        do { usage = try await cache.storageUsage(); error = nil }
        catch { usage = nil; self.error = "Não foi possível medir o armazenamento." }
    }

    private func amount(_ label: String, _ bytes: Int64) -> some View {
        LabeledContent(label) {
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).monospacedDigit()
        }
    }
}
