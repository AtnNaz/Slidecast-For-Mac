import Foundation

/// Sunumun nasıl oynatılacağına dair, sunumla birlikte kaydedilen ayarlar.
nonisolated struct DeckSettings: Codable, Equatable, Sendable {
    /// Sunum sırasında son slayttan sonra ilk slayta dönülür.
    var loops = false
    /// Sunum sırasında resimlerin ekranda kalma süresi (saniye); 0 ise slaytlar yalnızca elle değişir.
    /// Açıkken video ve sesler bitince kendiliğinden sonraki slayta geçilir.
    var autoAdvanceSeconds: Double = 0
}

nonisolated struct Deck: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = Deck.currentVersion
    var slides: [Slide] = []
    var settings = DeckSettings()
    /// Slayt listesindeki gruplar, listede göründükleri sırayla.
    var groups: [SlideGroup] = []

    private enum CodingKeys: String, CodingKey {
        case version, slides, settings, groups
    }

    init() {}

    /// Eski sürümlerin yazdığı sunumlarda ayarlar ve gruplar bulunmaz.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Deck.currentVersion
        slides = try container.decode([Slide].self, forKey: .slides)
        settings = try container.decodeIfPresent(DeckSettings.self, forKey: .settings) ?? DeckSettings()
        groups = try container.decodeIfPresent([SlideGroup].self, forKey: .groups) ?? []
        // Windows sürümü grupları bilmez; orada sıralanan ya da silinen slaytlar grupları bölmüş olabilir.
        normalizeGroups()
    }

    /// Grup yoksa `groups` anahtarı yazılmaz; grupsuz sunumların dosyası eskisiyle aynı kalır.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(slides, forKey: .slides)
        try container.encode(settings, forKey: .settings)
        if !groups.isEmpty {
            try container.encode(groups, forKey: .groups)
        }
    }

    func group(_ id: SlideGroup.ID?) -> SlideGroup? {
        groups.first { $0.id == id }
    }

    /// Grupları tutarlı hâle getirir: olmayan gruba bağlı slaytlar grupsuz kalır, bir grubun slaytları
    /// grubun ilk slaytının yerinde toplanır, slaytı kalmayan gruplar silinir ve gruplar listedeki sırayla dizilir.
    mutating func normalizeGroups() {
        let known = Set(groups.map(\.id))
        for index in slides.indices where slides[index].group.map({ !known.contains($0) }) == true {
            slides[index].group = nil
        }
        var members: [SlideGroup.ID: [Slide]] = [:]
        for slide in slides {
            if let group = slide.group {
                members[group, default: []].append(slide)
            }
        }
        var arranged: [Slide] = []
        var order: [SlideGroup.ID] = []
        for slide in slides {
            guard let group = slide.group else {
                arranged.append(slide)
                continue
            }
            guard !order.contains(group) else { continue }
            order.append(group)
            arranged += members[group] ?? []
        }
        slides = arranged
        groups = order.compactMap(group)
    }
}
