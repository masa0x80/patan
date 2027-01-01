import CoreGraphics
import Foundation
import Testing
@testable import PatanCore

private let screen = CGRect(x: 0, y: 0, width: 1000, height: 600)

private func item(_ id: String, _ x: CGFloat, _ width: CGFloat = 20, bundle: String? = nil, system: String? = nil,
                  y: CGFloat = 0) -> MenuBarItem {
    MenuBarItem(id: id, bundleID: bundle ?? id, systemID: system.map { MenuBarItem.systemPrefix + $0 }, name: id,
                frame: CGRect(x: x, y: y, width: width, height: 24))
}

private func systemItem(_ name: String, _ x: CGFloat) -> MenuBarItem {
    item(name, x, bundle: "com.apple.MenuBarAgent", system: name)
}

private func layout(_ items: [MenuBarItem], boundary x: CGFloat) throws -> MenuBarLayout {
    try #require(MenuBarLayout(items: items, boundary: item("patan", x), displays: [screen]))
}

/// a, wifi | patan | b, コントロールセンター, 時計（間隔は 10）
private func sample() throws -> MenuBarLayout {
    try layout([
        systemItem("clock", 970), systemItem("controlcenter", 940), item("b", 910),
        systemItem("wifi", 850), item("a", 820),
    ], boundary: 880)
}

private func collapsing(_ layout: MenuBarLayout) -> VisibilityPlan {
    var roster = Roster()
    roster.merge(layout)
    return roster.plan(alwaysShown: ["patan"])
}

private func shown(_ layout: MenuBarLayout, _ plan: VisibilityPlan) -> [String] {
    layout.visible(under: plan).items.map(\.id)
}

struct LayoutTests {
    @Test func sortsFromLeftToRight() throws {
        let layout = try sample()
        #expect(layout.items.map(\.id) == ["a", "wifi", "patan", "b", "controlcenter", "clock"])
        #expect(layout.width == 180)
    }

    @Test func hidesOnlyItemsLeftOfBoundary() throws {
        let layout = try sample()
        let plan = collapsing(layout)
        #expect(shown(layout, plan) == ["patan", "b", "controlcenter", "clock"])
        #expect(plan.systemItems == [0, 1, 2, 3, 4, 5, 7, 8])
        #expect(!plan.bundleIDs.contains("a"))
    }

    @Test func hidesInputMenuBothAsItemAndAsApp() throws {
        let input = "com.apple.TextInputMenuAgent"
        let hidden = collapsing(try layout([item("input", 850, bundle: input)], boundary: 880))
        #expect(!hidden.systemItems.contains(MenuBarItem.System.keyboard.rawValue))
        #expect(!hidden.bundleIDs.contains(input))

        let shown = collapsing(try layout([item("input", 910, bundle: input)], boundary: 880))
        #expect(shown.systemItems.contains(MenuBarItem.System.keyboard.rawValue))
        #expect(shown.bundleIDs.contains(input))
    }

    @Test func keepsAppWithAnyItemOnVisibleSide() throws {
        let layout = try layout([item("x1", 800, bundle: "x"), item("x2", 910, bundle: "x")], boundary: 880)
        #expect(shown(layout, collapsing(layout)) == ["x1", "patan", "x2"])
    }

    @Test func neverHidesPinnedItems() throws {
        // 境目を右端まで動かしても、時計とコントロールセンターは残す
        let layout = try layout([systemItem("controlcenter", 900), systemItem("clock", 930)], boundary: 960)
        #expect(shown(layout, collapsing(layout)).count == 3)
        #expect(collapsing(layout).systemItems.count == MenuBarItem.System.allCases.count)
    }

    @Test func predictsWidthAfterHiding() throws {
        let layout = try sample()
        let plan = collapsing(layout)
        #expect(layout.width(under: plan) == 120)
        #expect(layout.visible(under: plan).width == 120)
        // 残した項目より右にある項目が隠れるときは、その分も詰まる
        var onlyA = plan
        onlyA.bundleIDs.insert("a")
        #expect(layout.width(under: onlyA) == 150)
    }

    @Test func mapsBoundaryFromAnotherDisplay() throws {
        let second = CGRect(x: 1000, y: -100, width: 2000, height: 1200)
        // 項目は 2 枚目の画面、Patan のアイコンは 1 枚目の画面で報告された
        let layout = try #require(MenuBarLayout(
            items: [item("a", 2820, y: -100), item("b", 2910, y: -100)], boundary: item("patan", 880),
            displays: [screen, second]))
        #expect(layout.items.map(\.id) == ["a", "patan", "b"])
        #expect(layout.items[1].frame.origin == CGPoint(x: 2880, y: -100))
        #expect(layout.display == second)
    }
}

struct RosterTests {
    private let running: Set<String> = ["a", "b", "c", "d", "e", "new", "com.apple.MenuBarAgent"]

    private func names(_ roster: Roster) -> [String] { roster.entries.map(\.id) }

    @Test func remembersItemsThatDoNotFit() throws {
        var roster = Roster()
        roster.merge(try layout([item("a", 800), item("b", 830), item("c", 860)], boundary: 890))
        // a が入りきらずに消えても、位置を覚えている
        roster.merge(try layout([item("b", 830), item("c", 860)], boundary: 890))
        #expect(roster.hiddenUnits(running: running).map(\.bundleID) == ["a", "b", "c"])
        // 終了しているアプリは数えない
        #expect(roster.hiddenUnits(running: ["b"]).map(\.bundleID) == ["b"])
    }

    @Test func knowsWidestItem() throws {
        var roster = Roster()
        #expect(roster.widest == 0)
        roster.merge(try layout([item("a", 700, 90), item("b", 800), item("c", 830)], boundary: 860))
        // 隣との隙間も含む。見えなくなった後も覚えている
        roster.merge(try layout([item("b", 800), item("c", 830)], boundary: 860))
        #expect(roster.widest == 100)
    }

    @Test func followsReorderingOfVisiblePart() throws {
        var roster = Roster()
        roster.merge(try layout([item("a", 800), item("b", 830), item("c", 860), item("d", 920)], boundary: 890))
        // a と d が見えない間に、b と c が入れ替わり、間に new が現れた
        roster.merge(try layout([item("c", 800), item("new", 830), item("b", 860)], boundary: 890))
        #expect(names(roster) == ["a", "c", "new", "b", "d"])
    }

    @Test func placesDiscoveredItemsAtFarLeft() throws {
        var roster = Roster()
        roster.merge(try layout([item("c", 830), item("d", 860), item("e", 920)], boundary: 890))
        // 知っている c と d を隠したら、a と b が見えた
        roster.merge(try layout([item("a", 830), item("b", 860), item("e", 920)], boundary: 890), isBeyondLeft: true)
        #expect(names(roster) == ["a", "b", "c", "d", "e"])
    }

    @Test func forgetsOnlyItemsThatShouldHaveFit() throws {
        var roster = Roster()
        roster.merge(try layout([item("a", 800), item("b", 830)], boundary: 890))
        let now = try layout([item("b", 830)], boundary: 890)
        var full = roster
        full.forgetMissing(from: now, under: nil, running: running, unreadable: [], limit: 180)
        #expect(names(full) == ["a", "b"])
        roster.forgetMissing(from: now, under: nil, running: running, unreadable: [], limit: 300)
        #expect(names(roster) == ["b"])
    }

    @Test func movesItemPastHiddenOnes() throws {
        var roster = Roster()
        roster.merge(try layout([item("a", 800), item("b", 830), item("c", 860), item("d", 920)], boundary: 890))
        roster.move("c", before: "a", isRight: false)
        #expect(names(roster) == ["c", "a", "b", "d"])
        roster.move("a", before: "patan", isRight: false)
        #expect(names(roster) == ["c", "b", "a", "d"])
        roster.move("c", before: "d", isRight: true)
        #expect(names(roster) == ["b", "a", "c", "d"])
        roster.move("b", before: nil, isRight: true)
        #expect(names(roster) == ["a", "c", "d", "b"])

        let boundary = item("patan", 890)
        #expect(roster.items(running: running, boundary: boundary).map(\.id) == ["a", "patan", "c", "d", "b"])
        #expect(roster.units(containing: ["a", "patan"], running: running).map(\.bundleID) == ["a"])
    }

    @Test func showsOnlyRequestedUnits() throws {
        var roster = Roster()
        roster.merge(try sample())
        let units = roster.hiddenUnits(running: running)
        #expect(units.map(\.width) == [30, 30])
        let plan = roster.plan(showing: [units[1]], alwaysShown: ["patan"])
        #expect(shown(try sample(), plan) == ["wifi", "patan", "b", "controlcenter", "clock"])
    }
}

struct PageTests {
    private func page(_ offset: Int, capacity: CGFloat = 90) -> Page {
        Page(widths: [30, 30, 40, 30, 30], capacity: capacity, offset: offset)
    }

    @Test func slidesFromRightToLeft() {
        #expect(page(0).range == 3..<5)
        #expect(page(1).range == 2..<4)
        #expect(page(2).range == 1..<3)
        #expect(page(3).range == 0..<2)
        #expect(!page(3).hasMoreOnLeft)
        // 左端が見えたら、それ以上は送らない
        #expect(page(9) == page(3))
        #expect(page(-1) == page(0))
    }

    @Test func handlesExtremes() {
        #expect(page(0, capacity: 500).isComplete)
        #expect(page(2, capacity: 500) == page(0, capacity: 500))
        #expect(page(0, capacity: 0).range == 4..<5)
        #expect(page(9, capacity: 0).range == 0..<1)
        #expect(Page(widths: [], capacity: 100, offset: 3).range.isEmpty)
    }
}

struct ItemMoveTests {
    @Test func movesRightPastNeighbor() throws {
        let layout = try sample()
        let move = try #require(ItemMove(in: layout, from: 0, to: 3))
        #expect(move.order == ["wifi", "patan", "a", "b", "controlcenter", "clock"])
        #expect(move.from.x == 830)
        #expect(move.to.x == 898)
    }

    @Test func movesLeftPastNeighbor() throws {
        let move = try #require(ItemMove(in: sample(), from: 3, to: 1))
        #expect(move.order == ["a", "b", "wifi", "patan", "controlcenter", "clock"])
        #expect(move.to.x == 852)
    }

    @Test func ignoresNoopsAndPinnedItems() throws {
        let layout = try sample()
        #expect(ItemMove(in: layout, from: 1, to: 1) == nil)
        #expect(ItemMove(in: layout, from: 1, to: 2) == nil)
        #expect(ItemMove(in: layout, from: 5, to: 0) == nil)
        // 固定された項目の右を指定したら、その手前に置く
        #expect(ItemMove(in: layout, from: 3, to: 6) == nil)
        #expect(ItemMove(in: layout, from: 2, to: 6)?.order.prefix(4) == ["a", "wifi", "b", "patan"])
    }

    @Test func verifiesResultIgnoringOtherChanges() throws {
        let move = try #require(ItemMove(in: sample(), from: 0, to: 3))
        #expect(!move.isSatisfied(by: try sample()))
        // 動かしている間に b が終了し、new が現れた
        let after = try layout(
            [item("new", 790), systemItem("wifi", 850), item("a", 910), systemItem("clock", 970)], boundary: 880)
        #expect(move.isSatisfied(by: after))
        // 動かした項目そのものが消えたら、成功とはみなさない
        #expect(!move.isSatisfied(by: try layout([systemItem("wifi", 850)], boundary: 880)))
    }
}

struct ConfigTests {
    @Test func parsesTOML() throws {
        #expect(try ConfigFile.parse("") == Config())
        let config = try ConfigFile.parse(##"""
            # コメント
            hotkey = 'cmd+\' # バックスラッシュ
            glass="off"
              autoCollapseSeconds = 2.5
            maxWidth = 1_000
            unknown = [1, 2]

            [other]
            glass = "purple"
            """##)
        #expect(config.hotkey == "cmd+\\")
        #expect(config.glass == .off)
        #expect(config.autoCollapseSeconds == 2.5)
        #expect(config.maxWidth == 1000)
        #expect(try ConfigFile.parse(#"hotkey = """#).hotkey == nil)
        #expect(try ConfigFile.parse(#"hotkey = "cmd+\\""#).hotkey == "cmd+\\")
    }

    @Test(arguments: [
        #"glass = "purple""#, "glass = off", "hotkey = 5", #"hotkey = "a"#, "maxWidth = wide", "maxWidth",
        "maxWidth = 1\nmaxWidth = 2",
    ])
    func rejectsMistakes(_ text: String) {
        #expect(throws: ConfigFile.Failure.self) { try ConfigFile.parse(text) }
        // 壊れたファイルは上書きしない
        #expect(throws: ConfigFile.Failure.self) { try ConfigFile.updating(text, with: Config()) }
    }

    @Test func explainsMistakes() {
        func message(_ text: String) -> String? {
            do { _ = try ConfigFile.parse(text); return nil } catch { return error.localizedDescription }
        }
        #expect(message(#"glass = "purple""#) == "glass: clear・regular・off のどれかを指定してください")
        #expect(message("maxWidth = wide") == "maxWidth: 数値を指定してください")
        // 文法の誤りは、行番号で場所がわかる
        #expect(message("glass = \"off\"\n\nhotkey = \"a\n")?.contains("Line 3") == true)
    }

    @Test func templateMatchesDefaults() throws {
        #expect(try ConfigFile.parse(ConfigFile.template) == Config())
        #expect(try ConfigFile.updating(nil, with: Config()) == ConfigFile.template)
    }

    @Test func updatesOnlyChangedLines() throws {
        let text = """
            # 自分用のメモ
            hotkey = "ctrl+cmd+."   # 押しやすい
            autoCollapseSeconds = 5

            [other]
            key = 1

            """
        var config = try ConfigFile.parse(text)
        config.hotkey = nil
        config.glass = .regular
        let updated = try ConfigFile.updating(text, with: config)
        #expect(updated == """
            # 自分用のメモ
            hotkey = ""   # 押しやすい
            autoCollapseSeconds = 5
            glass = "regular"

            [other]
            key = 1

            """)
        #expect(try ConfigFile.parse(updated) == config)
    }

    @Test func countsOnlyWhileIdle() {
        let start = ContinuousClock.now
        var countdown = IdleCountdown(limit: .seconds(5), now: start)
        // 6 秒の時点では使っている途中なので閉じず、終わってから数え直す
        let results = [(4, false), (6, true), (10, false), (11, false)].map { seconds, isInUse in
            countdown.check(isInUse: isInUse, now: start + .seconds(seconds))
        }
        #expect(results == [false, false, false, true])
    }

    @Test func roundTripsThroughSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real.json"), link = root.appendingPathComponent("link.json")
        try JSONFile.write(1, to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try JSONFile.write(2, to: link)
        #expect(try JSONFile.read(Int.self, from: real) == 2)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
    }

    @Test func defaultHotkeyIsValid() throws {
        #expect(Hotkey(try #require(Config().hotkey))?.symbol == "⌃⌥B")
    }
}

struct ItemlessProcessesTests {
    private let now = Date(timeIntervalSince1970: 1000)

    @Test func rechecksAfterRestrictionChanges() {
        var itemless = ItemlessProcesses()
        itemless.insert(1, launchedAt: nil, isRestricted: false, now: now)
        itemless.insert(2, launchedAt: nil, isRestricted: true, now: now)
        #expect(itemless.contains(1))
        #expect(itemless.contains(2))
        // たたんでいる間に「項目なし」に見えたアプリは、開いたら読み直す
        itemless.restrictionChanged()
        #expect(itemless.contains(1))
        #expect(!itemless.contains(2))
    }

    @Test func keepsCheckingJustLaunchedApps() {
        var itemless = ItemlessProcesses()
        itemless.insert(1, launchedAt: now.addingTimeInterval(-5), isRestricted: false, now: now)
        itemless.insert(2, launchedAt: now.addingTimeInterval(-60), isRestricted: false, now: now)
        #expect(!itemless.contains(1))
        #expect(itemless.contains(2))
    }
}

struct RefreshPacingTests {
    @Test func slowsDownWhileCollapsed() {
        var pacing = RefreshPacing()
        #expect(pacing.interval == 5)
        pacing.isCollapsed = true
        #expect(pacing.interval == 30)
    }

    @Test func staysPausedUntilEveryReasonIsGone() {
        var pacing = RefreshPacing()
        pacing.pause(.screenLocked)
        pacing.pause(.screenAsleep)
        pacing.resume(.screenAsleep)
        // 画面がついても、ロック中はまだ止めておく
        #expect(pacing.interval == nil)
        pacing.resume(.screenLocked)
        #expect(pacing.interval == 5)
        pacing.pause(.sessionInactive)
        pacing.resumeAll()
        #expect(!pacing.isPaused)
    }
}
