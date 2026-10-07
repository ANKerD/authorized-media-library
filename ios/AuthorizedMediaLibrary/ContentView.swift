import SwiftUI
import AVKit

struct ContentView: View {
    @StateObject private var cache = MediaCache()
    @AppStorage("api-base") private var apiBase = ""
    @AppStorage("quota-mb") private var quotaMB = 1024
    @State private var player: AVPlayer?
    @State private var speed = 1.0
    @State private var playingItem: MediaItem?
    @State private var timeObserver: Any?
    @State private var stateObserver: NSKeyValueObservation?
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        NavigationStack {
            List {
                if let player { Section("Reprodução") { VideoPlayer(player: player).frame(height: 220); Stepper("Velocidade: \(speed, specifier: "%.1f")x", value: $speed, in: 1...4, step: 0.1).onChange(of: speed) { rate in player.playImmediately(atRate: Float(rate)) } } }
                Section("Playlists") { ForEach(cache.playlists) { playlist in Text(playlist.name) }.onMove(perform: cache.movePlaylists) }
                Section("Biblioteca") { ForEach(cache.items) { item in
                    HStack { VStack(alignment: .leading) { Text(item.title); Text(item.content_type).font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("Ouvir") { Task { await play(item) } }; Button("Offline") { Task { await cache.sync(item) } } }
                } }
            }
            .navigationTitle("Minha mídia")
            .toolbar { EditButton() }
            .safeAreaInset(edge: .bottom) { VStack(spacing: 8) { TextField("URL do Cloud Run", text: $apiBase).textInputAutocapitalization(.never).keyboardType(.URL).textFieldStyle(.roundedBorder); Stepper("Cota local: \(quotaMB) MB", value: $quotaMB, in: 100...20_480, step: 100); Button("Atualizar") { Task { await cache.load(base: apiBase, quotaMB: quotaMB) } }; Text(cache.status).font(.footnote).foregroundStyle(.secondary) }.padding().background(.bar) }
            .task { await cache.load(base: apiBase, quotaMB: quotaMB) }
            .onChange(of: scenePhase) { phase in if phase != .active { savePosition() } }
        }
    }

    private func play(_ item: MediaItem) async {
        guard let url = try? await cache.signedURL(for: item) else { return }
        savePosition()
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil; stateObserver = nil
        let player = AVPlayer(url: url)
        let position = (try? await cache.resumePosition(for: item)) ?? 0
        self.player = player; playingItem = item
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600)) { _ in player.playImmediately(atRate: Float(speed)) }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 600), queue: .main) { [cache] time in Task { await cache.savePlaybackPosition(for: item, seconds: time.seconds) } }
        stateObserver = player.observe(\.timeControlStatus, options: [.new]) { [cache, weak player] _, change in
            guard change.newValue == .paused, let seconds = player?.currentTime().seconds else { return }
            Task { await cache.savePlaybackPosition(for: item, seconds: seconds) }
        }
    }

    private func savePosition() {
        guard let player, let item = playingItem else { return }
        Task { await cache.savePlaybackPosition(for: item, seconds: player.currentTime().seconds) }
    }
}
