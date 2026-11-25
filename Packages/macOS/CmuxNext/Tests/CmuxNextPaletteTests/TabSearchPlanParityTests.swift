@testable import CmuxNextPalette
import Foundation
import Testing

/// Search Tabs rows moved from Swift to Rust (cmux-palette-ranker src/tab_search.rs). These pin
/// the deleted Swift `TabSearchPlan.rows` through the bridge: order, sections, text and boosts.
@Suite
struct TabSearchPlanParityTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private static func open(_ id: String, order: Int, last: TimeInterval?, current: Bool = false) -> TabSearchEntry {
        TabSearchEntry(id: id, kind: .terminal, title: id.uppercased(), order: order,
                       state: .open(isCurrent: current, lastActive: last.map { now.addingTimeInterval(-$0) }))
    }

    private static func closed(_ id: String, order: Int, ago: TimeInterval) -> TabSearchEntry {
        TabSearchEntry(id: id, kind: .browser, title: id, url: "https://www.example.com/\(id)", order: order,
                       state: .closed(closedAt: now.addingTimeInterval(-ago)))
    }

    @Test func recentListsTheCurrentTabThenByLastUseThenClosedNewestFirst() {
        let entries = [
            Self.open("a", order: 0, last: 30), Self.open("b", order: 1, last: nil), Self.open("c", order: 2, last: 10),
            Self.open("cur", order: 3, last: 99, current: true), Self.open("a", order: 4, last: 1),
            Self.closed("x", order: 0, ago: 500), Self.closed("y", order: 1, ago: 60), Self.open("d", order: 5, last: nil),
        ]
        let rows = TabSearchPlan.rows(entries, style: .recent, now: Self.now)
        #expect(rows.map(\.entry.id) == ["cur", "c", "a", "b", "d", "y", "x"])
        #expect(rows.map(\.rankBias) == [16, 14, 12, 10, 8, 0, 0])
        #expect(rows[0].accessory == PaletteStrings.current)
        #expect(rows[0].section.id == "tabSearch.open" && rows[5].section.id == "tabSearch.closed")
        #expect(rows[5].section.order == TabSearchSection.closedOrder)
        #expect(rows[5].subtitle == "example.com")
        #expect(rows[5].accessory == TabSearchPlan.relative(Self.now.addingTimeInterval(-60), now: Self.now))
        #expect(rows[5].keywords == ["https://www.example.com/y", PaletteStrings.tabSearchKindBrowser])
        #expect(TabSearchPlan.emptyQuerySelection(rows.filter(\.isVisibleWhenQueryEmpty)) == 1)
    }

    @Test func closedTabsListTenThenOnlyMatchAndStopAtFifty() {
        let entries = (0..<60).map { Self.closed("c\($0)", order: $0, ago: TimeInterval(1000 - $0)) }
        let recent = TabSearchPlan.rows(entries, style: .recent, now: Self.now)
        #expect(recent.count == 50 && recent.first?.entry.id == "c59")
        #expect(recent.filter(\.isVisibleWhenQueryEmpty).count == 10)
        #expect(TabSearchPlan.rows(entries, style: .compact, now: Self.now).filter(\.isVisibleWhenQueryEmpty).count == 5)
    }

    @Test func groupedSectionsFollowLayoutOrderAndRowsNameTheirPlace() {
        var a = Self.open("a", order: 2, last: nil)
        a.windowTitle = "W1"
        a.workspaceID = "ws1"
        a.cwd = NSHomeDirectory() + "/src/api"
        var b = Self.open("b", order: 0, last: nil)
        b.windowTitle = "W2"
        b.workspaceID = "ws2"
        b.workspaceTitle = "Api"
        b.machine = "box"
        var c = Self.open("c", order: 1, last: nil)
        c.windowTitle = "W1"
        c.workspaceID = "ws1"
        c.title = ""
        let rows = TabSearchPlan.rows([a, b, c], style: .grouped, now: Self.now)
        #expect(rows.map(\.entry.id) == ["b", "c", "a"])
        #expect(rows[0].section.id == "tabSearch.group.W2|box|ws2" && rows[0].section.title == "W2 · Api · box")
        #expect(rows[1].section.title == "W1 · \(PaletteStrings.tabSearchUntitled)" && rows[1].section.order == 1)
        #expect(rows[1].title == PaletteStrings.tabSearchUntitled)
        #expect(rows[2].subtitle == "~/src/api")
        #expect(TabSearchPlan.rows([a], style: .compact, now: Self.now).first?.subtitle == "api")
    }
}
