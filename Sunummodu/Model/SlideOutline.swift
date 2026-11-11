import Foundation

/// Kenar çubuğundaki bir satır: grup başlığı ya da slayt.
nonisolated enum OutlineRow: Identifiable, Equatable, Sendable {
    case group(SlideGroup, slideCount: Int, isCollapsed: Bool)
    /// `number` slaytın sunumdaki sırası (1'den başlar).
    case slide(Slide, number: Int)

    var id: UUID {
        switch self {
        case .group(let group, _, _): group.id
        case .slide(let slide, _): slide.id
        }
    }
}

/// Slayt listesinin gruplu görünümü: hangi satırların gösterileceğini ve satırlar sürüklenince
/// slaytların yeni sırasını hesaplar. Katlanmış grupların slaytları satır olarak görünmez.
nonisolated struct SlideOutline: Sendable {
    let deck: Deck
    let collapsed: Set<SlideGroup.ID>
    let rows: [OutlineRow]

    init(deck: Deck, collapsed: Set<SlideGroup.ID> = []) {
        self.deck = deck
        self.collapsed = collapsed
        var rows: [OutlineRow] = []
        var previousGroup: SlideGroup.ID?
        for (index, slide) in deck.slides.enumerated() {
            if let id = slide.group, id != previousGroup, let group = deck.group(id) {
                let count = deck.slides.count { $0.group == id }
                rows.append(.group(group, slideCount: count, isCollapsed: collapsed.contains(id)))
            }
            previousGroup = slide.group
            if slide.group.map(collapsed.contains) != true {
                rows.append(.slide(slide, number: index + 1))
            }
        }
        self.rows = rows
    }

    /// Satırlar sürüklenip `destination` satırının önüne bırakıldığında slaytların yeni sırası ve
    /// grubu değişen slaytlar. Bir grup başlığı sürüklenirse bütün grup taşınır; başka bir grubun ortasına
    /// bırakılan grup o grubun arkasına yerleşir. Sıra değişmiyorsa nil.
    func move(rows source: IndexSet, to destination: Int) -> SlideLayout? {
        let movedGroups = Set(source.compactMap { index -> SlideGroup.ID? in
            guard rows.indices.contains(index), case .group(let group, _, _) = rows[index] else { return nil }
            return group.id
        })
        if !movedGroups.isEmpty {
            let moved = Set(deck.slides.filter { $0.group.map(movedGroups.contains) == true }.map(\.id))
            var target = insertionPoint(at: destination, excluding: moved)
            if let group = target.group, !movedGroups.contains(group) {
                // Başka bir grubun içine düştü: o grubun arkasına.
                let rest = deck.slides.filter { !moved.contains($0.id) }
                target.index = (rest.lastIndex { $0.group == group } ?? target.index - 1) + 1
            }
            return layout(moving: moved, to: target.index, group: nil)
        }
        let moved = Set(source.compactMap { index -> Slide.ID? in
            guard rows.indices.contains(index), case .slide(let slide, _) = rows[index] else { return nil }
            return slide.id
        })
        guard !moved.isEmpty else { return nil }
        let target = insertionPoint(at: destination, excluding: moved)
        return layout(moving: moved, to: target.index, group: .some(target.group))
    }

    /// `destination` satırının önüne bırakılan şeyin slayt listesindeki yeri ve gireceği grup.
    /// Grup, üstteki satıra göre belirlenir: bir grup başlığının ya da gruptaki bir slaytın altına bırakılan
    /// o gruba girer. Katlanmış bir grubun başlığının altına bırakılan o grubun sonuna eklenir.
    func insertionPoint(at destination: Int, excluding excluded: Set<Slide.ID> = []) -> (index: Int, group: SlideGroup.ID?) {
        let destination = min(max(destination, 0), rows.count)
        var index = 0
        var group: SlideGroup.ID?
        for row in rows[..<destination] {
            switch row {
            case .group(let header, _, let isCollapsed):
                group = header.id
                if isCollapsed {
                    index += deck.slides.count { $0.group == header.id && !excluded.contains($0.id) }
                }
            case .slide(let slide, _):
                guard !excluded.contains(slide.id) else { continue }
                group = slide.group
                index += 1
            }
        }
        return (index, group)
    }

    /// `moved` slaytlarını (sıralarını koruyarak) geri kalanlar arasında `index` konumuna taşır.
    /// `group` verilirse taşınan slaytlar o gruba girer (`.some(nil)`: grupsuz).
    private func layout(moving moved: Set<Slide.ID>, to index: Int, group: SlideGroup.ID??) -> SlideLayout? {
        let block = deck.slides.filter { moved.contains($0.id) }.map(\.id)
        var order = deck.slides.map(\.id).filter { !moved.contains($0) }
        order.insert(contentsOf: block, at: min(max(index, 0), order.count))
        var assignments: [Slide.ID: SlideGroup.ID?] = [:]
        if let group {
            for slide in deck.slides where moved.contains(slide.id) && slide.group != group {
                assignments[slide.id] = .some(group)
            }
        }
        guard order != deck.slides.map(\.id) || !assignments.isEmpty else { return nil }
        return SlideLayout(order: order, assignments: assignments)
    }
}

/// Slaytların yeni sırası ve grubu değişecek slaytlar (`nil`: gruptan çıkar).
nonisolated struct SlideLayout: Equatable, Sendable {
    var order: [Slide.ID]
    var assignments: [Slide.ID: SlideGroup.ID?] = [:]
}
