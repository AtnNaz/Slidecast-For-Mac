import SwiftUI
import UniformTypeIdentifiers

/// Slayt listesi: tıklayınca o slayta geçer, sürükleyerek sıralanır, Finder'dan dosya bırakılabilir.
/// ⌘ / ⇧ ile birden çok slayt seçilip birlikte taşınabilir, çoğaltılabilir ya da silinebilir.
/// Slaytlar adlı gruplarda toplanabilir; grup başlığına tıklayınca grup katlanır, başlık sürüklenince bütün grup taşınır.
struct SlideSidebar: View {
    @Environment(AppModel.self) private var app
    @State private var renameText = ""
    @State private var groupTitle = ""

    var body: some View {
        let store = app.store
        let presentation = app.presentation
        ScrollViewReader { proxy in
            list(store: store, presentation: presentation)
                // Klavyeyle ilerlerken gösterilen slayt listede görünür kalsın; katlanmış gruptaysa grup açılır.
                .onChange(of: presentation.currentID) { _, id in
                    guard let id else { return }
                    if let group = presentation.currentSlide?.group {
                        app.collapsedGroups.remove(group)
                    }
                    proxy.scrollTo(id)
                }
        }
        .alert(groupPromptTitle, isPresented: isNamingGroup) {
            TextField("Grup adı", text: $groupTitle)
            Button("Vazgeç", role: .cancel) {}
            Button("Tamam") { app.commitGroupPrompt(title: groupTitle) }
        }
        .onChange(of: app.groupPrompt) { _, prompt in
            switch prompt {
            case .create: groupTitle = app.suggestedGroupTitle
            case .rename(let id): groupTitle = store.deck.group(id)?.title ?? ""
            case nil: break
            }
        }
    }

    private var store: DeckStore { app.store }

    private var groupPromptTitle: String {
        if case .rename = app.groupPrompt { return "Grubu Yeniden Adlandır" }
        return "Yeni Grup"
    }

    private var isNamingGroup: Binding<Bool> {
        Binding(
            get: { app.groupPrompt != nil },
            set: { if !$0 { app.groupPrompt = nil } }
        )
    }

    private func list(store: DeckStore, presentation: PresentationController) -> some View {
        let outline = SlideOutline(deck: store.deck, collapsed: app.collapsedGroups)
        return List(selection: selection) {
            ForEach(outline.rows) { row in
                switch row {
                case .group(let group, let count, let isCollapsed):
                    GroupHeader(group: group, count: count, isCollapsed: isCollapsed)
                        .tag(group.id)
                case .slide(let slide, let number):
                    SlideRow(
                        number: number,
                        slide: slide,
                        isCurrent: slide.id == presentation.currentID,
                        isLive: presentation.isPresenting && slide.id == presentation.currentID
                    )
                    .tag(slide.id)
                }
            }
            .onMove { source, destination in
                if let layout = outline.move(rows: source, to: destination) {
                    store.applyLayout(layout)
                }
            }
            .onInsert(of: [.fileURL]) { index, providers in
                let target = outline.insertionPoint(at: index)
                app.importDropped(providers, at: target.index, group: target.group)
            }
        }
        // Menü, tıklanan satır seçimin içindeyse bütün seçime, değilse yalnızca o satıra uygulanır.
        // Grup başlıkları da grup kimliğiyle etiketlidir; seçime girmezler, menüleri ayrıdır.
        .contextMenu(forSelectionType: UUID.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            guard ids.count == 1, let id = ids.first else { return }
            if store.deck.group(id) != nil {
                app.groupPrompt = .rename(id)
            } else {
                app.renamingID = id
            }
        }
        .onDeleteCommand {
            // Sunum sırasında yanlışlıkla basılan Sil tuşu slaytı götürmesin.
            if !presentation.isPresenting {
                app.deleteSelection()
            }
        }
        .alert("Slaytı Yeniden Adlandır", isPresented: isRenaming) {
            TextField("Slayt adı", text: $renameText)
            Button("Vazgeç", role: .cancel) {}
            Button("Tamam") {
                let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let id = app.renamingID, !title.isEmpty {
                    store.setTitle(title, for: id)
                }
            }
        }
        .onChange(of: app.renamingID) { _, id in
            if let slide = store.slides.first(where: { $0.id == id }) {
                renameText = slide.title
            }
        }
        .overlay {
            if store.slides.isEmpty, !store.isImporting {
                Text("Henüz slayt yok")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if store.isImporting {
                ImportProgress(done: store.importDone, total: store.importTotal)
            }
        }
    }

    /// Grup başlığına tıklamak onu seçmez, grubu katlar ya da açar.
    private var selection: Binding<Set<UUID>> {
        Binding(
            get: { app.presentation.selection },
            set: { ids in
                let groups = Set(app.store.groups.map(\.id))
                let slides = ids.subtracting(groups)
                if slides.isEmpty, ids.count == 1, let group = ids.first {
                    app.toggleCollapsed(group)
                } else {
                    app.presentation.select(slides)
                }
            }
        )
    }

    private var isRenaming: Binding<Bool> {
        Binding(
            get: { app.renamingID != nil },
            set: { if !$0 { app.renamingID = nil } }
        )
    }

    @ViewBuilder
    private func menu(for ids: Set<UUID>) -> some View {
        let groupIDs = ids.filter { store.deck.group($0) != nil }
        if groupIDs.count == 1, ids.count == 1, let group = groupIDs.first {
            groupMenu(for: group)
        } else {
            slideMenu(for: ids.subtracting(groupIDs))
        }
    }

    @ViewBuilder
    private func groupMenu(for group: SlideGroup.ID) -> some View {
        Button("Grubu Yeniden Adlandır…") { app.groupPrompt = .rename(group) }
        Button(app.collapsedGroups.contains(group) ? "Grubu Aç" : "Grubu Kapat") { app.toggleCollapsed(group) }
        Divider()
        Button("Grubu Dağıt") { store.dissolveGroup(group) }
            .help("Grup kalkar, slaytlar yerinde kalır")
        Button("Grubu ve Slaytlarını Sil", role: .destructive) { app.deleteGroup(group) }
    }

    @ViewBuilder
    private func slideMenu(for ids: Set<Slide.ID>) -> some View {
        if ids.isEmpty {
            Button("Dosya Ekle…") { app.addMedia() }
        } else {
            if ids.count == 1 {
                Button("Yeniden Adlandır…") { app.renamingID = ids.first }
            }
            Button("Çoğalt") {
                Task { await app.store.duplicate(ids) }
            }
            Toggle("Ekranı Doldur", isOn: Binding(
                get: { app.isFilled(ids) },
                set: { app.setFill($0, for: ids) }
            ))
            if app.canHaveBackgroundAudio(ids) {
                Divider()
                Button("Arka Plan Müziği Seç…") { app.chooseBackgroundAudio(for: ids) }
                if app.hasBackgroundAudio(ids) {
                    Button("Arka Plan Müziğini Kaldır") { app.store.removeBackgroundAudio(for: ids) }
                }
                if app.containsVideo(ids) {
                    Toggle("Videonun Sesini Kapat", isOn: Binding(
                        get: { app.isVideoMuted(ids) },
                        set: { app.store.setVideoMuted($0, for: ids) }
                    ))
                }
            }
            if ids.count == 1, let slide = app.store.slides.first(where: { ids.contains($0.id) }), slide.kind == .audio {
                Divider()
                Button("Görsel Seç…") { app.chooseArtwork(for: slide.id) }
                Button("Görseli Kaldır") { app.removeArtwork(for: slide.id) }
            }
            Divider()
            Button("Gruba Al…") { app.beginGrouping(ids) }
            if !store.groups.isEmpty {
                Menu("Gruba Taşı") {
                    ForEach(store.groups) { group in
                        Button(group.title) { store.move(ids, toGroup: group.id) }
                    }
                }
            }
            if store.slides.contains(where: { ids.contains($0.id) && $0.group != nil }) {
                Button("Gruptan Çıkar") { store.removeFromGroup(ids) }
            }
            Divider()
            Button(ids.count > 1 ? "\(ids.count) Slaytı Sil" : "Slaytı Sil", role: .destructive) {
                app.presentation.delete(ids)
            }
        }
    }
}

private struct SlideRow: View {
    let number: Int
    let slide: Slide
    /// Sahnede gösterilen slayt; çoklu seçimde hangisinin gösterildiği belli olsun diye işaretlenir.
    let isCurrent: Bool
    let isLive: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if slide.group != nil {
                // Gruptaki slaytlar içeriden başlar; grubun sınırı soldaki çizgiyle belli olur.
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: 2)
                    .padding(.leading, 6)
            }
            Text("\(number)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                SlideThumbnail(slide: slide)
                    .overlay(alignment: .bottomLeading) {
                        if slide.isPlayable {
                            HStack(spacing: 3) {
                                MediaBadge(systemImage: slide.kind == .audio ? "music.note" : "play.fill", duration: slide.duration)
                                if slide.isVideoMuted {
                                    MediaBadge(systemImage: "speaker.slash.fill", duration: nil)
                                        .help("Videonun sesi kapalı")
                                }
                                if let audio = slide.backgroundAudio {
                                    MediaBadge(systemImage: "music.note", duration: nil)
                                        .help("Arka plan müziği: \(audio.title)")
                                }
                            }
                            .padding(4)
                            .padding(.leading, slide.backgroundAudio == nil ? 0 : 4)
                        } else if let audio = slide.backgroundAudio {
                            MediaBadge(systemImage: "music.note", duration: nil)
                                .padding(4)
                                .padding(.leading, 4)
                                .help("Arka plan müziği: \(audio.title)")
                        }
                    }
                    // Aynı müziği paylaşan slaytlar aynı renkte şeritle işaretlenir.
                    .overlay(alignment: .leading) {
                        if let audio = slide.backgroundAudio {
                            Rectangle()
                                .fill(Color.musicGroup(for: audio.fileName))
                                .frame(width: 5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if slide.scaling == .fill {
                            MediaBadge(systemImage: "arrow.up.left.and.arrow.down.right", duration: nil)
                                .padding(4)
                                .help("Ekranı dolduruyor")
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(borderColor, lineWidth: isCurrent ? 2 : 1)
                    }
                Text(slide.title)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 4)
    }

    private var borderColor: Color {
        if isLive { return .live }
        return .white.opacity(isCurrent ? 0.85 : 0.15)
    }
}

private struct GroupHeader: View {
    let group: SlideGroup
    let count: Int
    let isCollapsed: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                .frame(width: 14)
            Text(group.title)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text("\(count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.white.opacity(0.1), in: Capsule())
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: isCollapsed)
        .help(isCollapsed ? "Grubu açmak için tıkla" : "Grubu kapatmak için tıkla")
    }
}

private struct MediaBadge: View {
    let systemImage: String
    let duration: Double?

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
            if let duration {
                Text(Timecode.string(duration))
                    .monospacedDigit()
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct ImportProgress: View {
    let done: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Ekleniyor… \(min(done + 1, total)) / \(total)")
                .font(.caption)
                .foregroundStyle(.secondary)
            ProgressView(value: Double(done), total: Double(max(total, 1)))
        }
        .padding(10)
        .background(.bar)
    }
}

/// Slaytın 16:9 küçük resmi; liste satırlarında ve "sonraki slayt" panelinde kullanılır.
struct SlideThumbnail: View {
    let slide: Slide
    @Environment(AppModel.self) private var app

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image = app.images.thumbnail(for: slide, in: app.store.package) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: slide.scaling == .fill ? .fill : .fit)
                } else {
                    Image(systemName: placeholderSymbol)
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipped()
    }

    private var placeholderSymbol: String {
        switch slide.kind {
        case .image: "photo"
        case .video: "film"
        case .audio: "music.note"
        }
    }
}
