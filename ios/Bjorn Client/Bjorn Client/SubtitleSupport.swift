import SwiftUI
import WebKit

struct VisualSubtitleTrack: Codable {
    let version: Int
    let language: String
    let width: Double
    let height: Double
    let revision: String
    let source_revision: String
    let cues: [Cue]
    let frames: [Frame]
    struct Cue: Codable {
        let start: Double
        let end: Double
        let original: String
        let text: String
        let box: [Double]
        let angle: Double
        let font: String
        let color: String
        let weight: Int
        let italic: Bool
    }
    struct Frame: Codable { let start: Double; let end: Double; let avoid: [[Double]] }
}

struct SubtitleJobStatus: Decodable {
    var state = "idle"
    var error = ""
    var task = ""
    var target = ""
    var description: String {
        switch (task, state) {
        case ("search", "queued"): "Busca de legendas na fila do servidor"
        case ("search", "processing"): "Buscando legendas no servidor…"
        case ("search", "failed"), ("search", "completed"): "Nenhuma geração em andamento"
        case (_, "queued"): "Na fila do servidor"
        case (_, "processing"): "Gerando no servidor…"
        case (_, "completed"): "Geração concluída"
        case (_, "failed"): error
        default: "Nenhuma geração em andamento"
        }
    }
}

private enum SubtitleTargetLanguage: String, CaseIterable, Identifiable {
    case portuguese = "pt", english = "en", french = "fr", german = "de", other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .portuguese: "Português"
        case .english: "Inglês"
        case .french: "Francês"
        case .german: "Alemão"
        case .other: "Outro"
        }
    }
}

struct SubtitleRequestView: View {
    @ObservedObject var cache: MediaCache
    let item: MediaItem
    var onSubmitted: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var target = SubtitleTargetLanguage.portuguese
    @State private var customTarget = ""
    @State private var source = "auto"
    @State private var mode = "both"
    @State private var job = SubtitleJobStatus()
    @State private var error: String?
    @State private var statusError: String?
    @State private var submitting = false
    @AppStorage("preferred-subtitle-language") private var preferredLanguage = "pt-BR"
    private var requestedTarget: String {
        target == .other ? customTarget.trimmingCharacters(in: .whitespacesAndNewlines) : target.rawValue
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(item.title).font(.headline) }
                Section("Idioma da legenda") {
                    Picker("Idioma", selection: $target) {
                        ForEach(SubtitleTargetLanguage.allCases) { language in
                            Text(language.title).tag(language)
                        }
                    }
                    if target == .other {
                        TextField("Outro idioma", text: $customTarget, prompt: Text("Ex.: espanhol ou japonês"))
                            .autocorrectionDisabled()
                    }
                }
                Section("Geração") {
                    Picker("Conteúdo", selection: $mode) {
                        Text("Falas e textos na imagem").tag("both")
                        Text("Somente falas").tag("dialogue")
                        Text("Somente textos na imagem").tag("visual")
                    }
                    if mode != "visual" {
                        Picker("Idioma do áudio original", selection: $source) {
                            Text("Automático").tag("auto")
                            Text("Português").tag("pt")
                            Text("Inglês").tag("en")
                            Text("Francês").tag("fr")
                            Text("Alemão").tag("de")
                            Text("Espanhol").tag("es")
                            Text("Tailandês").tag("th")
                            Text("Japonês").tag("ja")
                            Text("Chinês").tag("zh")
                            Text("Coreano").tag("ko")
                        }
                        Text("Se o vídeo tiver várias dublagens, selecione o idioma original.").font(.footnote).foregroundStyle(.secondary)
                    }
                    if mode != "dialogue" {
                        Text("Os textos traduzidos aparecem próximos ao original, evitando textos e pessoas detectadas. Quando não há espaço, usam uma faixa fora da imagem.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Estado") {
                    if ["queued", "processing"].contains(job.state) { ProgressView() }
                    Text(job.description)
                    if let error = error ?? statusError { Text(error).foregroundStyle(.red) }
                    if cache.connection == .offline { Text("Conecte ao servidor para gerar novas legendas. As traduções já salvas continuam disponíveis offline.").foregroundStyle(.secondary) }
                    Text("A geração continua no servidor ao fechar esta tela. Textos na imagem: Beta.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Gerar legenda com IA")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(["queued", "processing", "completed"].contains(job.state) ? "Fechar" : "Cancelar") { dismiss() }
                        .disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(submitting ? "Enviando…" : "Gerar") {
                        submitting = true; error = nil
                        Task {
                            do {
                                try await cache.requestSubtitles(for: item, target: requestedTarget, source: source, mode: mode)
                                onSubmitted()
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                            submitting = false
                        }
                    }
                    .disabled(submitting || requestedTarget.isEmpty || ["queued", "processing"].contains(job.state) || cache.connection == .offline)
                }
            }
            .alert("Não foi possível solicitar a legenda", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
            .task {
                while !Task.isCancelled {
                    do {
                        let updated = try await cache.subtitleStatus(for: item)
                        let previous = job.state
                        job = updated
                        statusError = nil
                        if job.state == "completed", job.task != "search", ["queued", "processing"].contains(previous), job.target.range(of: "^[a-z]{2,3}$", options: .regularExpression) != nil {
                            preferredLanguage = job.target == "pt" ? "pt-BR" : job.target
                            _ = await cache.visualSubtitles(for: item, language: job.target, refresh: true)
                        }
                    } catch { statusError = cache.connection == .offline ? nil : error.localizedDescription }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
        .interactiveDismissDisabled(submitting)
        .tint(BjornDesign.accent)
        #if os(macOS)
        .formStyle(.grouped)
        .frame(minWidth: 560, minHeight: 540)
        #endif
    }
}

final class VisualSubtitleCoordinator: NSObject, WKNavigationDelegate {
    var ready = false
    var track: VisualSubtitleTrack?
    var revision: String?
    var time = 0.0
    var footer = 64.0
    var fillsVideo = false
    weak var web: WKWebView?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready = true; render() }
    func render() {
        guard ready, let web, let track, time.isFinite else { return }
        var command = ""
        if revision != track.revision {
            guard let data = try? JSONEncoder().encode(track), let json = String(data: data, encoding: .utf8) else { return }
            command = "window.setTrack(\(json));"
            revision = track.revision
        }
        web.evaluateJavaScript(command + "window.render(\(time),\(footer),\(fillsVideo));", completionHandler: nil)
    }
}

#if os(macOS)
struct VisualSubtitleOverlay: NSViewRepresentable {
    let track: VisualSubtitleTrack
    let time: Double
    var footer: Double = 64
    var fillsVideo = false
    func makeCoordinator() -> VisualSubtitleCoordinator { VisualSubtitleCoordinator() }
    func makeNSView(context: Context) -> WKWebView { VisualSubtitleHTML.make(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { VisualSubtitleHTML.update(context.coordinator, track, time, footer, fillsVideo) }
}
#else
struct VisualSubtitleOverlay: UIViewRepresentable {
    let track: VisualSubtitleTrack
    let time: Double
    var footer: Double = 64
    var fillsVideo = false
    func makeCoordinator() -> VisualSubtitleCoordinator { VisualSubtitleCoordinator() }
    func makeUIView(context: Context) -> WKWebView { VisualSubtitleHTML.make(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) { VisualSubtitleHTML.update(context.coordinator, track, time, footer, fillsVideo) }
}
#endif

private enum VisualSubtitleHTML {
    static func make(_ coordinator: VisualSubtitleCoordinator) -> WKWebView {
        let web = WKWebView()
        #if os(macOS)
        web.setValue(false, forKey: "drawsBackground")
        #else
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        #endif
        coordinator.web = web
        web.navigationDelegate = coordinator
        web.loadHTMLString(html, baseURL: nil)
        return web
    }
    static func update(_ coordinator: VisualSubtitleCoordinator, _ track: VisualSubtitleTrack, _ time: Double, _ footer: Double, _ fillsVideo: Bool) {
        coordinator.track = track; coordinator.time = time; coordinator.footer = footer; coordinator.fillsVideo = fillsVideo
        coordinator.render()
    }
    static let html = #"""
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; base-uri 'none'">
    <style>html,body{margin:0;width:100%;height:100%;overflow:hidden;background:transparent}#stage{position:absolute;inset:0;pointer-events:none}.caption{position:absolute;box-sizing:border-box;white-space:pre-wrap;line-height:1.12;text-align:center;text-shadow:0 1px 2px #000,0 -1px 2px #000;overflow-wrap:anywhere}#fallback{position:absolute;bottom:0;left:0;width:100%;overflow:hidden}#notes{position:absolute;bottom:0;left:0;width:100%;display:flex;flex-wrap:wrap;justify-content:center;align-content:center;gap:4px;box-sizing:border-box;padding:4px;transform-origin:bottom center}.note{position:relative;padding:2px 4px;border-radius:3px}</style></head>
    <body><div id="stage"></div><div id="fallback"><div id="notes"></div></div><script>
    let track=null,lastTime=0,lastFooter=64,lastFillsVideo=false;
    window.setTrack=value=>{track=value};
    const overlap=(a,b)=>a.x<b.x+b.w+4&&a.x+a.w+4>b.x&&a.y<b.y+b.h+4&&a.y+a.h+4>b.y;
    window.render=(time,footer=64,fillsVideo=false)=>{
      lastTime=time;lastFooter=footer;lastFillsVideo=fillsVideo;const stage=document.getElementById('stage'),band=document.getElementById('notes'),footerBox=document.getElementById('fallback');stage.replaceChildren();band.replaceChildren();window.bjornLayout=[];
      if(!track)return;const W=innerWidth,H=innerHeight,area=H-footer,scale=(fillsVideo?Math.max:Math.min)(W/track.width,area/track.height);
      const R={x:(W-track.width*scale)/2,y:(area-track.height*scale)/2,w:track.width*scale,h:track.height*scale};
      const rect=b=>({x:R.x+b[0]*R.w,y:R.y+b[1]*R.h,w:b[2]*R.w,h:b[3]*R.h});
      const frame=track.frames.find(f=>f.start<=time&&f.end>time),avoid=(frame?.avoid||[]).map(rect);
      avoid.push(rect([.15,.78,.7,.22]));const occupied=[];footerBox.style.height=footer+'px';band.style.transform='';
      for(const cue of track.cues.filter(c=>c.start<=time&&c.end>time)){
        const source=rect(cue.box),node=document.createElement('span');node.className='caption';node.textContent=cue.text;node.title=cue.original;
        node.style.fontFamily=['Arial','Georgia','Courier New','Trebuchet MS','Impact'].includes(cue.font)?cue.font:'Arial';
        node.style.color=/^#[0-9a-f]{6}$/i.test(cue.color)?cue.color:'#ffffff';node.style.fontWeight=cue.weight===700?'700':'400';node.style.fontStyle=cue.italic?'italic':'normal';
        node.style.fontSize=Math.max(11,Math.min(42,source.h*1.25))+'px';node.style.width=Math.min(W*.45,Math.max(72,source.w*1.4))+'px';stage.append(node);
        const measured=node.getBoundingClientRect(),angle=Math.max(-20,Math.min(20,cue.angle||0)),rad=angle*Math.PI/180;
        const w=Math.abs(measured.width*Math.cos(rad))+Math.abs(measured.height*Math.sin(rad)),h=Math.abs(measured.width*Math.sin(rad))+Math.abs(measured.height*Math.cos(rad)),g=8;
        const candidates=[[source.x+(source.w-w)/2,source.y-g-h],[source.x+(source.w-w)/2,source.y+source.h+g],[source.x+source.w+g,source.y+(source.h-h)/2],[source.x-g-w,source.y+(source.h-h)/2],[source.x+source.w+g,source.y-g-h],[source.x-g-w,source.y-g-h],[source.x+source.w+g,source.y+source.h+g],[source.x-g-w,source.y+source.h+g]].map(([x,y])=>({x,y,w,h}));
        const chosen=candidates.find(c=>c.x>=4&&c.y>=4&&c.x+c.w<=W-4&&c.y+c.h<=area-4&&![...avoid,...occupied,source].some(b=>overlap(c,b)));
        if(chosen){node.style.left=(chosen.x+(w-measured.width)/2)+'px';node.style.top=(chosen.y+(h-measured.height)/2)+'px';node.style.transform='rotate('+angle+'deg)';occupied.push(chosen);window.bjornLayout.push({text:cue.text,box:chosen,source,fallback:false});}
        else{node.classList.add('note');node.style.width='auto';node.style.maxWidth='100%';node.style.fontSize='14px';const rgb=cue.color.match(/[0-9a-f]{2}/gi)?.map(v=>parseInt(v,16))||[255,255,255];node.style.backgroundColor=rgb.reduce((a,b)=>a+b,0)>380?'#222222':'#eeeeee';node.style.textShadow='none';band.append(node);window.bjornLayout.push({text:cue.text,source,fallback:true});}
      }
      if(band.offsetHeight>footer)band.style.transform='scale('+(footer/band.offsetHeight)+')';
    };
    addEventListener('resize',()=>window.render(lastTime,lastFooter,lastFillsVideo));
    </script></body></html>
    """#
}
