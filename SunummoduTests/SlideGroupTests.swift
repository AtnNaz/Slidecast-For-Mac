import Foundation
import Testing
@testable import Sunummodu

/// Kenar çubuğundaki satırlar ve sürüklemenin sonucu.
@Suite struct SlideOutlineTests {
    let groupA = SlideGroup(title: "Giriş")
    let groupB = SlideGroup(title: "Belgeler")

    /// Başlıklarla verilen slaytlardan sunum kurar; "a@A" A grubunda, "a" grupsuz demektir.
    private func deck(_ specs: String...) -> Deck {
        var deck = Deck()
        deck.groups = [groupA, groupB]
        deck.slides = specs.map { spec in
            let parts = spec.split(separator: "@")
            let group: SlideGroup.ID? = switch parts.dropFirst().first {
            case "A": groupA.id
            case "B": groupB.id
            default: nil
            }
            return Slide(kind: .image, fileName: "\(parts[0]).png", title: String(parts[0]), group: group)
        }
        deck.normalizeGroups()
        return deck
    }

    private func labels(_ outline: SlideOutline) -> [String] {
        outline.rows.map { row in
            switch row {
            case .group(let group, let count, let isCollapsed): "[\(group.title) \(count)\(isCollapsed ? " kapalı" : "")]"
            case .slide(let slide, let number): "\(number) \(slide.title)"
            }
        }
    }

    /// Sürüklemenin sonucu: slaytların yeni sırası, gruptakiler "başlık@grup" biçiminde.
    private func result(_ deck: Deck, _ layout: SlideLayout?) -> [String] {
        guard let layout else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: deck.slides.map { ($0.id, $0) })
        return layout.order.compactMap { byID[$0] }.map { slide in
            let group = layout.assignments[slide.id] ?? slide.group
            return switch group {
            case groupA.id: "\(slide.title)@A"
            case groupB.id: "\(slide.title)@B"
            default: slide.title
            }
        }
    }

    @Test func groupHeadersPrecedeTheirSlidesAndCollapsedOnesHideThem() {
        let deck = deck("a", "b@A", "c@A", "d@B", "e")
        #expect(labels(SlideOutline(deck: deck)) == ["1 a", "[Giriş 2]", "2 b", "3 c", "[Belgeler 1]", "4 d", "5 e"])
        #expect(labels(SlideOutline(deck: deck, collapsed: [groupA.id])) == ["1 a", "[Giriş 2 kapalı]", "[Belgeler 1]", "4 d", "5 e"])
    }

    @Test func slideDroppedInsideAGroupJoinsIt() {
        let deck = deck("a", "b@A", "c@A", "d")
        // Satırlar: 0 a, 1 [Giriş], 2 b, 3 c, 4 d. "a", b ile c arasına.
        let layout = SlideOutline(deck: deck).move(rows: [0], to: 3)
        #expect(result(deck, layout) == ["b@A", "a@A", "c@A", "d"])
    }

    @Test func slideDroppedRightUnderAGroupHeaderJoinsItAtTheTop() {
        let deck = deck("a", "b@A", "c@A")
        let layout = SlideOutline(deck: deck).move(rows: [0], to: 2)
        #expect(result(deck, layout) == ["a@A", "b@A", "c@A"])
    }

    @Test func slideDraggedAboveTheGroupLeavesIt() {
        let deck = deck("a", "b@A", "c@A")
        // "c" en üste.
        let layout = SlideOutline(deck: deck).move(rows: [3], to: 0)
        #expect(result(deck, layout) == ["c", "a", "b@A"])
    }

    @Test func slideDroppedUnderACollapsedGroupGoesToItsEnd() {
        let deck = deck("a@A", "b@A", "c")
        // Satırlar: 0 [Giriş kapalı], 1 c. "c", başlığın altına.
        let outline = SlideOutline(deck: deck, collapsed: [groupA.id])
        let layout = outline.move(rows: [1], to: 1)
        #expect(result(deck, layout) == ["a@A", "b@A", "c@A"])
    }

    @Test func draggingAHeaderMovesTheWholeGroup() {
        let deck = deck("a", "b@A", "c@A", "d")
        // [Giriş] en sona.
        let layout = SlideOutline(deck: deck).move(rows: [1], to: 5)
        #expect(result(deck, layout) == ["a", "d", "b@A", "c@A"])
    }

    @Test func groupDroppedIntoAnotherGroupLandsAfterIt() {
        let deck = deck("c@B", "a@A", "b@A", "d")
        // Satırlar: 0 [Belgeler], 1 c, 2 [Giriş], 3 a, 4 b, 5 d. [Belgeler], a ile b arasına: Giriş'in arkasına geçer.
        let layout = SlideOutline(deck: deck).move(rows: [0], to: 4)
        #expect(result(deck, layout) == ["a@A", "b@A", "c@B", "d"])

        // [Giriş], Belgeler'in içine (c'nin üstüne) bırakılırsa yine Belgeler'in arkasında kalır: sıra değişmez.
        #expect(SlideOutline(deck: deck).move(rows: [2], to: 1) == nil)
        // Belgeler'in başlığının üstüne bırakılırsa öne geçer.
        let front = SlideOutline(deck: deck).move(rows: [2], to: 0)
        #expect(result(deck, front) == ["a@A", "b@A", "c@B", "d"])
    }

    @Test func droppingFilesUsesTheSameRuleAsDraggingSlides() {
        let deck = deck("a", "b@A", "c@A", "d")
        let outline = SlideOutline(deck: deck)
        #expect(outline.insertionPoint(at: 0) == (0, nil))
        #expect(outline.insertionPoint(at: 2) == (1, groupA.id))
        #expect(outline.insertionPoint(at: 4) == (3, groupA.id))
        #expect(outline.insertionPoint(at: 5) == (4, nil))
    }
}

/// Grupların sunumda saklanması ve düzenlenmesi.
@Suite struct SlideGroupStoreTests {
    let temp: TemporaryDirectory
    let store: DeckStore
    let undoManager = UndoManager()

    init() throws {
        temp = try TemporaryDirectory()
        store = DeckStore(draftURL: temp.file("Taslak.sunum"))
        undoManager.groupsByEvent = false
        store.undoManager = undoManager
    }

    private func importImages(_ names: String...) async throws {
        let urls = try names.map { name in
            let url = temp.file("\(name).png")
            try TestMedia.writePNG(to: url)
            return url
        }
        await store.importFiles(urls)
    }

    private func ids(_ titles: String...) -> Set<Slide.ID> {
        Set(store.slides.filter { titles.contains($0.title) }.map(\.id))
    }

    /// Slaytların sırası; gruptakiler "başlık@grup adı".
    private var layout: [String] {
        store.slides.map { slide in
            store.deck.group(slide.group).map { "\(slide.title)@\($0.title)" } ?? slide.title
        }
    }

    private func manifest() throws -> [String: Any] {
        store.flush()
        let data = try Data(contentsOf: store.package.manifestURL)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func groupingGathersTheSelectionAtTheFirstSelectedSlide() async throws {
        try await importImages("a", "b", "c", "d", "e")
        store.makeGroup(of: ids("b", "d"), title: "Giriş")
        #expect(layout == ["a", "b@Giriş", "d@Giriş", "c", "e"])

        undoManager.undo()
        #expect(layout == ["a", "b", "c", "d", "e"])
        #expect(store.groups.isEmpty)

        undoManager.redo()
        #expect(layout == ["a", "b@Giriş", "d@Giriş", "c", "e"])
    }

    @Test func groupsAreWrittenOnlyWhenThereAreAny() async throws {
        try await importImages("a", "b")
        var json = try manifest()
        #expect(json["groups"] == nil)
        #expect((json["slides"] as? [[String: Any]])?.allSatisfy { $0["group"] == nil } == true)

        let group = try #require(store.makeGroup(of: ids("b"), title: "Giriş"))
        json = try manifest()
        let groups = try #require(json["groups"] as? [[String: Any]])
        #expect(groups.count == 1)
        #expect(groups[0]["id"] as? String == group.uuidString)
        #expect(groups[0]["title"] as? String == "Giriş")
        let slides = try #require(json["slides"] as? [[String: Any]])
        #expect(slides[0]["group"] == nil)
        #expect(slides[1]["group"] as? String == group.uuidString)

        let reopened = DeckStore(draftURL: store.draftURL)
        #expect(reopened.groups == store.groups)
        #expect(reopened.slides.map(\.group) == store.slides.map(\.group))
    }

    @Test func groupsSplitOrOrphanedElsewhereAreRepairedOnOpen() throws {
        // Windows sürümü grupları bilmez: orada sıralanan slaytlar grubu bölmüş, silinen bir grubun kaydı kalmış olabilir.
        let group = UUID(), empty = UUID(), missing = UUID()
        let slide = { (title: String, group: UUID?) in
            let key = group.map { #","group":"\#($0.uuidString)""# } ?? ""
            return #"{"id":"\#(UUID().uuidString)","kind":"image","fileName":"\#(title).png","title":"\#(title)","notes":""\#(key)}"#
        }
        let json = """
        {"version":1,"settings":{"loops":false,"autoAdvanceSeconds":0},
         "groups":[{"id":"\(empty.uuidString)","title":"Boş"},{"id":"\(group.uuidString)","title":"Giriş"}],
         "slides":[\(slide("a", group)),\(slide("b", nil)),\(slide("c", group)),\(slide("d", missing))]}
        """
        let package = DeckPackage(url: temp.file("Windows.sunum"))
        try package.createDirectories()
        try Data(json.utf8).write(to: package.manifestURL)

        try store.open(package.url)

        #expect(layout == ["a@Giriş", "c@Giriş", "b", "d"])
        #expect(store.groups.map(\.title) == ["Giriş"])
    }

    @Test func deletingAWholeGroupDropsItAndUndoBringsItBack() async throws {
        try await importImages("a", "b", "c")
        store.makeGroup(of: ids("b", "c"), title: "Sonuç")
        store.remove(ids("b", "c"))
        #expect(layout == ["a"])
        #expect(store.groups.isEmpty)

        undoManager.undo()
        #expect(layout == ["a", "b@Sonuç", "c@Sonuç"])
    }

    @Test func slidesCanMoveBetweenGroupsAndLeaveThem() async throws {
        try await importImages("a", "b", "c", "d")
        let first = try #require(store.makeGroup(of: ids("a", "b", "c"), title: "Bir"))
        store.makeGroup(of: ids("d"), title: "İki")

        // Grubun ortasından çıkan slayt grubun arkasına geçer.
        store.removeFromGroup(ids("b"))
        #expect(layout == ["a@Bir", "c@Bir", "b", "d@İki"])

        let second = try #require(store.groups.last?.id)
        store.move(ids("a"), toGroup: second)
        #expect(layout == ["c@Bir", "b", "d@İki", "a@İki"])

        store.move(ids("b"), toGroup: first)
        #expect(layout == ["c@Bir", "b@Bir", "d@İki", "a@İki"])

        undoManager.undo()
        undoManager.undo()
        #expect(layout == ["a@Bir", "c@Bir", "b", "d@İki"])
    }

    @Test func dissolvingAndRenamingAreUndoable() async throws {
        try await importImages("a", "b")
        let group = try #require(store.makeGroup(of: ids("a", "b"), title: "Grup 1"))

        store.renameGroup(group, to: "Giriş")
        #expect(layout == ["a@Giriş", "b@Giriş"])

        store.dissolveGroup(group)
        #expect(layout == ["a", "b"])
        #expect(store.groups.isEmpty)

        undoManager.undo()
        #expect(layout == ["a@Giriş", "b@Giriş"])
        undoManager.undo()
        #expect(layout == ["a@Grup 1", "b@Grup 1"])
    }

    @Test func filesDroppedIntoAGroupJoinItAndCopiesStayInIt() async throws {
        try await importImages("a", "b")
        let group = try #require(store.makeGroup(of: ids("b"), title: "Giriş"))

        let url = temp.file("c.png")
        try TestMedia.writePNG(to: url)
        await store.importFiles([url], at: 2, group: group)
        #expect(layout == ["a", "b@Giriş", "c@Giriş"])

        await store.duplicate(ids("b"))
        #expect(layout == ["a", "b@Giriş", "b kopya@Giriş", "c@Giriş"])
    }

    @Test func draggingInTheSidebarIsOneUndoStep() async throws {
        try await importImages("a", "b", "c")
        store.makeGroup(of: ids("b", "c"), title: "Giriş")
        // Satırlar: 0 a, 1 [Giriş], 2 b, 3 c. "a", grubun sonuna.
        let outline = SlideOutline(deck: store.deck)
        store.applyLayout(try #require(outline.move(rows: [0], to: 4)))
        #expect(layout == ["b@Giriş", "c@Giriş", "a@Giriş"])

        undoManager.undo()
        #expect(layout == ["a", "b@Giriş", "c@Giriş"])
    }
}
