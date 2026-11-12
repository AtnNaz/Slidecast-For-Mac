import SwiftUI
import UniformTypeIdentifiers

/// Ana pencere: solda slayt listesi, ortada gösterilen slayt ve kontroller, sağda sunucu paneli.
struct ContentView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.undoManager) private var undoManager
    @State private var isDropTargeted = false

    var body: some View {
        NavigationSplitView {
            SlideSidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            HStack(spacing: 0) {
                CurrentSlidePane()
                Divider()
                SidePanel()
                    .frame(width: 290)
            }
        }
        .navigationTitle(app.store.displayName)
        .navigationSubtitle(subtitle)
        .toolbar {
            MainToolbar(app: app)
        }
        // Pencerenin herhangi bir yerine bırakılan dosyalar sona eklenir; liste kendi bırakma konumunu kullanır.
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            app.importDropped(providers)
            return true
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: app.store.slides.map(\.id)) {
            app.presentation.slidesDidChange()
        }
        .onChange(of: app.store.deck.settings) {
            app.presentation.showSettingsDidChange()
        }
        .onChange(of: app.presentation.currentSlide?.backgroundAudio) {
            app.presentation.backgroundAudioDidChange()
        }
        .onChange(of: app.presentation.currentSlide?.isVideoMuted) {
            app.presentation.videoMuteDidChange()
        }
        // Düzen menüsündeki Geri Al / Yinele pencerenin yöneticisini kullanır.
        .onAppear {
            app.store.undoManager = undoManager
        }
        .onChange(of: undoManager) {
            app.store.undoManager = undoManager
        }
        .alert("Bazı dosyalar eklenemedi", isPresented: skippedAlertBinding) {
            Button("Tamam") {}
        } message: {
            Text(skippedMessage)
        }
        .alert("Hata", isPresented: errorAlertBinding) {
            Button("Tamam") {}
        } message: {
            Text(app.errorMessage ?? "")
        }
    }

    private var subtitle: String {
        let count = app.store.slides.isEmpty ? nil : "\(app.store.slides.count) slayt"
        return [app.isTestMode ? "Deneme modu" : nil, count].compactMap { $0 }.joined(separator: " · ")
    }

    private var skippedAlertBinding: Binding<Bool> {
        Binding(
            get: { !app.store.skippedFiles.isEmpty && !app.store.isImporting },
            set: { if !$0 { app.store.skippedFiles = [] } }
        )
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { app.errorMessage != nil },
            set: { if !$0 { app.errorMessage = nil } }
        )
    }

    private var skippedMessage: String {
        let names = app.store.skippedFiles
        let listed = names.prefix(8).joined(separator: "\n")
        let more = names.count > 8 ? "\n… ve \(names.count - 8) dosya daha" : ""
        let presentationFiles = names.contains { ["pptx", "ppt", "key"].contains(($0 as NSString).pathExtension.lowercased()) }
        let hint = presentationFiles
            ? "\n\nPowerPoint ya da Keynote sunumunu PDF olarak dışa aktarıp ekleyebilirsin; her sayfa bir slayt olur."
            : ""
        return "Bu dosyalar desteklenen bir resim, video, ses ya da PDF biçiminde değil:\n\(listed)\(more)\(hint)"
    }
}

/// Ortadaki bölüm: izleyicinin gördüğü slaytın canlı önizlemesi ve kontroller.
private struct CurrentSlidePane: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if app.store.slides.isEmpty {
                EmptyDropView()
            } else {
                VStack(spacing: 0) {
                    header
                    stage
                    TransportBar()
                }
            }
        }
        .frame(minWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        let presentation = app.presentation
        return HStack(spacing: 10) {
            Text("ŞU ANKİ SLAYT")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let slide = presentation.currentSlide, let index = presentation.currentIndex {
                Text("\(index + 1) / \(app.store.slides.count)")
                    .font(.callout.monospacedDigit().weight(.semibold))
                Text(slide.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            ShowModeBadges(settings: app.store.deck.settings)
            LiveBadge(isPresenting: presentation.isPresenting, screenName: presentation.outputScreenName)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var stage: some View {
        let presentation = app.presentation
        let shape = RoundedRectangle(cornerRadius: 10)
        return StageView(
            slide: presentation.currentSlide,
            package: app.store.package,
            images: app.images,
            player: app.playback.player,
            generation: presentation.transitionGeneration,
            transitionDuration: presentation.activeTransitionDuration
        )
        .aspectRatio(presentation.outputAspect, contentMode: .fit)
        .clipShape(shape)
        .overlay(alignment: .bottomLeading) {
            if let label = audioLabel(for: presentation.currentSlide) {
                Label(label, systemImage: "music.note")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(12)
            }
        }
        .overlay {
            if presentation.isBlackedOut {
                shape.fill(.black.opacity(0.85))
                Label("Ekran karartıldı — açmak için B", systemImage: "eye.slash.fill")
                    .font(.headline)
            }
        }
        .overlay {
            shape.strokeBorder(
                presentation.isPresenting ? Color.live : Color.white.opacity(0.15),
                lineWidth: presentation.isPresenting ? 2 : 1
            )
        }
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity)
    }
}

/// Önizlemede (izleyici görmez) slaytın sesini belirten etiket.
private func audioLabel(for slide: Slide?) -> String? {
    guard let slide else { return nil }
    if slide.kind == .audio { return "Ses" }
    let music = slide.backgroundAudio.map { "Arka plan: \($0.title)" }
    guard slide.isVideoMuted else { return music }
    return [music, "Video sessiz"].compactMap { $0 }.joined(separator: " · ")
}

private struct LiveBadge: View {
    let isPresenting: Bool
    let screenName: String?

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isPresenting ? Color.live : Color.secondary)
                .frame(width: 8, height: 8)
            Text(isPresenting ? "YAYINDA · \(screenName ?? "Pencere")" : "Sunum başlamadı")
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(isPresenting ? Color.live.opacity(0.22) : Color.white.opacity(0.08), in: Capsule())
    }
}

private struct SidePanel: View {
    var body: some View {
        VStack(spacing: 0) {
            ClockTimerView()
                .padding(16)
            Divider()
            NextSlidePanel()
                .padding(16)
            Divider()
            NotesEditor()
        }
        .background(Color.black.opacity(0.18))
    }
}

struct MainToolbar: ToolbarContent {
    let app: AppModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                app.addMedia()
            } label: {
                Label("Ekle", systemImage: "plus")
            }
            .help("Resim veya video ekle (⌘I)")
        }
        ToolbarItem(placement: .primaryAction) {
            ShowMenu(store: app.store)
        }
        ToolbarItem(placement: .primaryAction) {
            OutputMenu(screens: app.screens, presentation: app.presentation)
        }
        ToolbarItem(placement: .primaryAction) {
            BlackoutButton(presentation: app.presentation)
        }
        ToolbarItem(placement: .primaryAction) {
            PresentButton(app: app)
        }
    }
}

/// Sunumun tekrar etmesi ve kendi kendine ilerlemesi; ayarlar sunumla birlikte kaydedilir.
private struct ShowMenu: View {
    let store: DeckStore
    private static let durations: [Double] = [3, 5, 8, 10, 15, 30, 60]

    var body: some View {
        let settings = store.deck.settings
        Menu {
            Toggle("Sunumu Tekrarla", isOn: Binding(
                get: { store.deck.settings.loops },
                set: { store.setLoops($0) }
            ))
            Picker("Otomatik ilerleme", selection: Binding(
                get: { store.deck.settings.autoAdvanceSeconds },
                set: { store.setAutoAdvance(seconds: $0) }
            )) {
                Text("Kapalı (slaytları ben değiştiririm)").tag(0.0)
                ForEach(Self.durations, id: \.self) { seconds in
                    Text("Resimler \(Int(seconds)) sn; video ve ses bitince").tag(seconds)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Tekrar", systemImage: settings.loops || settings.autoAdvanceSeconds > 0 ? "repeat.circle.fill" : "repeat")
        }
        .help("Sunumu tekrarla ve otomatik ilerleme")
    }
}

/// Tekrar ve otomatik ilerleme açıkken başlıkta görünen küçük etiketler.
private struct ShowModeBadges: View {
    let settings: DeckSettings

    var body: some View {
        HStack(spacing: 6) {
            if settings.autoAdvanceSeconds > 0 {
                badge("Otomatik · \(Int(settings.autoAdvanceSeconds)) sn", systemImage: "timer")
            }
            if settings.loops {
                badge("Tekrar", systemImage: "repeat")
            }
        }
    }

    private func badge(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.08), in: Capsule())
    }
}

private struct OutputMenu: View {
    @Bindable var screens: ScreenManager
    @Bindable var presentation: PresentationController

    var body: some View {
        Menu {
            Picker("Çıkış ekranı", selection: $screens.target) {
                Text("Otomatik (harici ekran)").tag(OutputTarget.automatic)
                ForEach(screens.displays) { display in
                    Text(display.isBuiltin ? "\(display.name) (dahili)" : display.name)
                        .tag(OutputTarget.display(display.id))
                }
                Text("Pencere (önizleme)").tag(OutputTarget.window)
            }
            .pickerStyle(.inline)
            Picker("Slayt geçişi", selection: $presentation.transitionDuration) {
                Text("Geçiş yok").tag(0.0)
                Text("Hızlı (0,3 sn)").tag(0.3)
                Text("Normal (0,5 sn)").tag(0.5)
                Text("Yavaş (1 sn)").tag(1.0)
            }
            .pickerStyle(.inline)
            if screens.isMirroring {
                Divider()
                Text("Ekran yansıtma açık. Ayrı çıkış için Sistem Ayarları › Ekranlar'dan “Genişletilmiş ekran”ı seç.")
            }
        } label: {
            Label("Çıkış", systemImage: "display.2")
        }
        .help("Çıkış ekranı ve slayt geçişi")
    }
}

private struct BlackoutButton: View {
    let presentation: PresentationController

    var body: some View {
        Button {
            presentation.toggleBlackout()
        } label: {
            Label("Karart", systemImage: presentation.isBlackedOut ? "eye.slash.fill" : "eye.slash")
        }
        .disabled(!presentation.isPresenting)
        .help("Yansıtılan ekranı karart / aç (B)")
    }
}

private struct PresentButton: View {
    let app: AppModel

    var body: some View {
        let isPresenting = app.presentation.isPresenting
        Button {
            app.presentation.togglePresenting()
        } label: {
            Label(
                isPresenting ? "Sunumu Bitir" : "Sunumu Başlat",
                systemImage: isPresenting ? "stop.fill" : "play.fill"
            )
            .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderedProminent)
        .tint(isPresenting ? .red : .accentColor)
        .disabled(app.store.slides.isEmpty)
        .help(isPresenting ? "Sunumu bitir (Esc)" : "Sunumu başlat (⌘↩)")
    }
}
