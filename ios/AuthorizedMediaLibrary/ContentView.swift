import SwiftUI
import AVKit

struct ContentView: View {
    @StateObject private var cache = MediaCache()
    @AppStorage("api-base") private var apiBase = ""
    @AppStorage("quota-mb") private var quotaMB = 1024
    @State private var player: AVPlayer?
    @State private var speed = 1.0
    var body: some View {
        NavigationStack {
            List {
                if let player { Section("Reprodução") { VideoPlayer(player: player).frame(height: 220); Stepper("Velocidade: \(speed, specifier: "%.1f")x", value: $speed, in: 1...4, step: 0.1).onChange(of: speed) { rate in player.playImmediately(atRate: Float(rate)) } } }
                Section("Playlists") { ForEach(cache.playlists) { playlist in Text(playlist.name) }.onMove(perform: cache.movePlaylists) }
                Section("Biblioteca") { ForEach(cache.items) { item in
                    HStack { VStack(alignment: .leading) { Text(item.title); Text(item.content_type).font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("Ouvir") { Task { if let url = try? await cache.signedURL(for: item) { player = AVPlayer(url: url); player?.playImmediately(atRate: Float(speed)) } } }; Button("Offline") { Task { await cache.sync(item) } } }
                } }
            }
            .navigationTitle("Minha mídia")
            .toolbar { EditButton() }
            .safeAreaInset(edge: .bottom) { VStack(spacing: 8) { TextField("URL do Cloud Run", text: $apiBase).textInputAutocapitalization(.never).keyboardType(.URL).textFieldStyle(.roundedBorder); Stepper("Cota local: \(quotaMB) MB", value: $quotaMB, in: 100...20_480, step: 100); Button("Atualizar") { Task { await cache.load(base: apiBase, quotaMB: quotaMB) } }; Text(cache.status).font(.footnote).foregroundStyle(.secondary) }.padding().background(.bar) }
            .task { await cache.load(base: apiBase, quotaMB: quotaMB) }
        }
    }
}
