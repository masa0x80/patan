import AppKit
import Observation
import PatanCore

/// メニューバーの開閉と並べ替え。
@Observable final class MenuBarController {
    static let boundaryID = "patan"

    private(set) var isCollapsed = false {
        didSet { changePacing { $0.isCollapsed = isCollapsed } }
    }
    /// 設定画面に出す項目。左から右の順で、入りきらないものも含む
    private(set) var items: [MenuBarItem] = []
    /// すべて表示しても入りきらない項目の ID
    private(set) var overflowing: Set<String> = []
    /// 最後にすべて表示していたときの並び
    @ObservationIgnored private var layout: MenuBarLayout?
    private(set) var isMoving = false

    /// 開閉の状態やガラスの幅が変わったとき
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var notify: (_ message: String, _ isError: Bool) -> Void = { _, _ in }
    /// ガラスを敷く幅（画面の右端から）。並びを読めるまでは nil
    @ObservationIgnored private(set) var width: CGFloat?

    @ObservationIgnored private let statusItem: NSStatusItem
    @ObservationIgnored private let paths: AppPaths
    @ObservationIgnored private var restriction: Restriction?
    @ObservationIgnored private var plan: VisibilityPlan?
    @ObservationIgnored private var unreadable: Set<String> = []
    /// これまでに見た項目。隠れている、または入りきらないものも含む
    @ObservationIgnored private var roster: Roster
    /// 入りきらずに一部だけを出しているときの、見せている範囲
    @ObservationIgnored private(set) var page: Page?
    /// スクロール中の行き先。目印だけを先に動かす
    @ObservationIgnored private(set) var previewPage: Page?
    @ObservationIgnored private var scrolling: Task<Void, Never>?
    /// いま出している、左側の項目
    @ObservationIgnored private var shownUnits: [Roster.Unit] = []
    /// たたんだときの幅。スクロールしても動かない部分にあたる
    @ObservationIgnored private(set) var collapsedWidth: CGFloat = 0
    /// 開いたときに使う幅の上限（設定）
    @ObservationIgnored var maxWidth: () -> CGFloat? = { nil }
    /// 開いてから自動でたたむまでの秒数（設定）
    @ObservationIgnored var autoCollapseSeconds: () -> Double? = { nil }
    @ObservationIgnored var isSettingsOpen: () -> Bool = { false }
    @ObservationIgnored private var autoCollapse: Task<Void, Never>?
    /// 入りきらず、まだ一度も見えていない項目があるかもしれないか。起動直後は何もわからないので、あるものとする
    @ObservationIgnored private var mayHaveUnseen = true
    /// 起動してから、見えていない項目を一度は探したか
    @ObservationIgnored private var hasSearched = false
    /// 制限なしで読んだとき、使える幅が端まで埋まっていたか
    @ObservationIgnored private var isFull = false
    @ObservationIgnored private var wantedOffset: Int?
    @ObservationIgnored private var isTurningPage = false
    @ObservationIgnored private var scrollAmount: CGFloat = 0
    /// 最後に制限を切り替えた時刻。直後は項目が動いている途中なので読まない
    @ObservationIgnored private var lastChange = ContinuousClock.now
    /// 開閉のたびに増やし、古い処理の結果を捨てる
    @ObservationIgnored private var generation = 0
    /// たたむ処理の途中か。待っている間に押し直しても、やり直しや取り消しにしない
    @ObservationIgnored private var isCollapsing = false
    /// layout を読んだ後に、並びが変わったかもしれないか
    @ObservationIgnored private var isStale = true
    /// 読み飛ばすプロセス。ときどき、すべてを確かめ直す
    @ObservationIgnored private var itemless = ItemlessProcesses()
    @ObservationIgnored private var lastFullRead = ContinuousClock.now
    @ObservationIgnored private var observers: [Any] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pacing = RefreshPacing()
    @ObservationIgnored private let apps = RunningApps()

    init(statusItem: NSStatusItem, paths: AppPaths) {
        self.statusItem = statusItem
        self.paths = paths
        roster = (try? JSONFile.read(Roster.self, from: paths.rosterFile)) ?? Roster()
    }

    func start() {
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.layoutMayHaveChanged(after: .seconds(2)) } })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.layoutMayHaveChanged(after: .seconds(1)) } })
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .leftMouseDown], handler: {
            [weak self] event in self?.handleClick(event)
        }) { observers.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            self?.handleScroll(event)
        }) { observers.append(monitor) }
        // Patan のアイコンの上でのスクロールは、自分のアプリに届く
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            self?.handleScroll(event)
            return event
        }) { observers.append(monitor) }

        observePauses()
        scheduleRefresh()
        refresh()
    }

    // MARK: - 読み直す間隔

    /// 画面が見えない間は読み直さない。
    private func observePauses() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let pairs: [(NotificationCenter, Notification.Name, Notification.Name, RefreshPacing.PauseReason)] = [
            (workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .screenAsleep),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
             .sessionInactive),
            (distributed, .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"), .screenLocked),
        ]
        for (center, pause, resume, reason) in pairs {
            observers.append(center.addObserver(forName: pause, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.changePacing { $0.pause(reason) } }
            })
            observers.append(center.addObserver(forName: resume, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.changePacing { $0.resume(reason) } }
            })
        }
    }

    private func changePacing(_ change: (inout RefreshPacing) -> Void) {
        let before = pacing
        change(&pacing)
        guard pacing != before else { return }
        if pacing.interval != before.interval { scheduleRefresh() }
        // 止めている間の変化に追いつく。画面が戻った直後は、項目の位置が落ち着いていない
        if before.isPaused, !pacing.isPaused { refresh(after: .seconds(1)) }
    }

    /// 起動の通知が届かないアプリや、幅の変わる項目に追いつくため、ときどき読み直す。
    private func scheduleRefresh() {
        timer?.invalidate()
        timer = nil
        guard let interval = pacing.interval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = interval * 0.4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - 読み取り

    private var boundary: MenuBarItem? {
        guard let frame = statusItem.button?.window?.frame, frame.width > 0,
              let frame = Self.flipped([frame]).first else { return nil }
        return MenuBarItem(id: Self.boundaryID, bundleID: Bundle.main.bundleIdentifier, name: "Patan", frame: frame)
    }

    private static var displays: [CGRect] { flipped(NSScreen.screens.map(\.frame)) }

    /// AppKit は主画面の左下、Accessibility と CGEvent は左上が原点
    private static func flipped(_ frames: [CGRect]) -> [CGRect] {
        guard let primary = NSScreen.screens.first else { return [] }
        return frames.map { CGRect(x: $0.minX, y: primary.frame.maxY - $0.maxY, width: $0.width, height: $0.height) }
    }

    private func read() async -> (layout: MenuBarLayout, unreadable: Set<String>)? {
        guard MenuBarReader.isTrusted else { return nil }
        let start = ContinuousClock.now
        // 隠している間は、持っていないように見えるだけかもしれない。開いてから確かめ直す
        if plan == nil, start - lastFullRead > .seconds(30) {
            itemless.removeAll()
            lastFullRead = start
        }
        let apps = self.apps.candidates.filter { !itemless.contains($0.pid) }
        let change = lastChange
        let snapshot = await MenuBarReader.read(apps)
        // 読んでいる間に開閉したら、隠れていただけかどうかわからない
        if change == lastChange {
            for app in apps where snapshot.withoutItems.contains(app.pid) {
                itemless.insert(app.pid, launchedAt: app.launchDate, isRestricted: plan != nil)
            }
        }
        let elapsed = ContinuousClock.now - start
        if elapsed > .milliseconds(300) {
            NSLog("Patan: %d 個のプロセスの読み取りに %@ かかりました", apps.count, "\(elapsed)")
        }
        guard let boundary else { return nil }
        return MenuBarLayout(items: snapshot.items, boundary: boundary, displays: Self.displays)
            .map { ($0, snapshot.unreadable) }
    }

    func refresh(after delay: Duration = .zero) {
        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            await update()
        }
    }

    private func layoutMayHaveChanged(after delay: Duration) {
        isStale = true
        // たたんでいる間や一部だけを出している間に起動したアプリは、隠れていて見えない
        if restriction != nil { mayHaveUnseen = true }
        refresh(after: delay)
    }

    /// いまの並びを読み、ガラスの幅を合わせる。
    private func update() async {
        guard !pacing.isPaused, !isMoving, !isTurningPage, isSettled else { return }
        let change = lastChange
        guard let (layout, unreadable) = await read(), change == lastChange, !isMoving else { return }
        let shown = plan.map(layout.visible(under:)) ?? layout
        learn(shown, unreadable)
        if plan == nil { self.layout = layout }
        updateList()
        if isCollapsed { collapsedWidth = shown.width }
        setWidth(shown.width)
    }

    private var isSettled: Bool { ContinuousClock.now - lastChange > .milliseconds(450) }

    private func learn(_ layout: MenuBarLayout, _ unreadable: Set<String>, isBeyondLeft: Bool = false) {
        self.unreadable = unreadable
        if plan == nil { isStale = false }
        let before = roster
        roster.merge(layout, isBeyondLeft: isBeyondLeft)
        if let limit {
            roster.forgetMissing(
                from: layout, under: plan, running: runningBundleIDs, unreadable: unreadable, limit: limit)
            if plan == nil {
                // 次の項目が入らないほど埋まっているなら、左にはみ出した項目がありうる。
                // はみ出した項目の幅はわからないので、知っている中で最も広いものと同じとみなす
                isFull = layout.width > limit - max(40, roster.widest)
                if isFull { mayHaveUnseen = true }
            }
        }
        guard roster != before else { return }
        try? JSONFile.write(roster, to: paths.rosterFile)
    }

    private func updateList() {
        guard let layout else { return }
        let boundary = layout.items[layout.boundaryIndex]
        let fitting = Set(layout.items.map(\.id))
        // 幅の限られない画面では、読めなかった項目はもうないものとみなす
        let list = roster.items(running: runningBundleIDs, boundary: boundary)
            .filter { limit != nil || fitting.contains($0.id) }
        let missing = Set(list.map(\.id)).subtracting(fitting)
        if items != list { items = list }
        if overflowing != missing { overflowing = missing }
    }

    private func setWidth(_ width: CGFloat) {
        guard self.width != width else { return }
        self.width = width
        onChange()
    }

    private var runningBundleIDs: Set<String> { apps.bundleIDs }

    /// 項目に使える幅。ノッチのない画面では nil（制限しない）
    private var limit: CGFloat? {
        // macOS はノッチのすぐ右を空けておく（MacBook Air で 44pt という報告がある）
        let notch = (NSScreen.main ?? NSScreen.screens.first)?.auxiliaryTopRightArea.map { $0.width - 44 }
        return [notch, maxWidth()].compactMap(\.self).min()
    }

    // MARK: - 開閉

    func toggle() {
        changePacing { $0.resumeAll() }
        clockSession = false
        if isCollapsed { expand() } else { Task { await collapse() } }
    }

    /// 入りきらなければ、右寄りの一部だけを出す。
    /// - Parameter fully: 入りきらなくても、制限をすべて解く
    func expand(fully: Bool = false) {
        guard isCollapsed || (fully && restriction != nil) else {
            generation += 1
            return
        }
        generation += 1
        isCollapsed = false
        startAutoCollapse()
        if !fully, let limit {
            let units = roster.hiddenUnits(running: runningBundleIDs)
            if isFull || collapsedWidth + units.reduce(0, { $0 + $1.width }) > limit {
                return turnPage(to: 0)
            }
        }
        release()
    }

    private func release() {
        restriction?.end()
        restriction = nil
        plan = nil
        page = nil
        cancelScroll()
        shownUnits = []
        lastChange = .now
        itemless.restrictionChanged()
        if let layout { width = layout.width }
        onChange()
        // macOS が並べ直すのを待ってから、実際の幅に合わせる
        refresh(after: .milliseconds(600))
    }

    /// 制限を掛け替える。新しいほうを先に始め、隠した項目が一瞬すべて出るのを防ぐ。
    /// - Returns: 待っている間に別の開閉があれば false
    private func apply(_ plan: VisibilityPlan) async throws -> Bool {
        let current = generation
        let next = try await Restriction.begin(plan)
        guard current == generation else {
            next.end()
            return false
        }
        restriction?.end()
        restriction = next
        self.plan = plan
        lastChange = .now
        itemless.restrictionChanged()
        return true
    }

    private var alwaysShown: Set<String> {
        unreadable.union([Bundle.main.bundleIdentifier].compactMap(\.self))
    }

    /// - Parameter quietly: 権限がないときなどに何も表示しない
    func collapse(quietly: Bool = false) async {
        guard !isCollapsed, !isCollapsing, !isMoving else { return }
        func fail(_ message: String) { if !quietly { notify(message, true) } }

        guard MenuBarReader.isTrusted else {
            if !quietly { MenuBarReader.requestTrust() }
            return fail("たたむには、アクセシビリティの許可が必要です")
        }
        // それ以外の場所にあると、許可していても Patan のアイコンまで隠れて戻せなくなる
        guard Bundle.main.bundlePath.hasPrefix("/Applications/") else {
            return fail("Patan.app を /Applications に置いて起動してください")
        }
        isCollapsing = true
        cancelScroll()
        defer { isCollapsing = false }
        generation += 1
        let current = generation
        // 並びがわかっていれば読み直さない。すぐに反応できるうえ、開いた直後の動いている途中の位置も拾わない
        if layout == nil || (isStale && restriction == nil && isSettled) {
            guard let (layout, unreadable) = await read() else { return fail("メニューバーの項目を読み取れません") }
            guard current == generation else { return }
            self.layout = layout
            learn(layout, unreadable)
        }
        guard let layout else { return }
        // 起動して最初にたたむ前に、必ず一度は探す。開いてから探すと、見ている前で項目が入れ替わる
        if limit != nil, !hasSearched {
            await searchUnseen()
            guard current == generation else { return }
        }

        let plan = roster.plan(alwaysShown: alwaysShown)
        do {
            guard try await apply(plan) else { return }
            isCollapsed = true
            autoCollapse?.cancel()
            // 一部だけを出していたときは、たたんだ幅をもう知っている
            if page == nil { collapsedWidth = layout.width(under: plan) }
            page = nil
            shownUnits = []
            width = collapsedWidth
            onChange()
            refresh(after: .milliseconds(600))
        } catch {
            NSLog("Patan: たたむことができません: %@", String(describing: error))
            fail("この macOS では、メニューバーの項目を隠せません")
        }
    }

    // MARK: - 自動でたたむ

    private func startAutoCollapse() {
        autoCollapse?.cancel()
        guard let seconds = autoCollapseSeconds(), seconds > 0 else { return }
        autoCollapse = Task {
            var countdown = IdleCountdown(limit: .seconds(seconds), now: .now)
            while !countdown.check(isInUse: isInUse, now: .now) {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
            }
            await collapse(quietly: true)
        }
    }

    /// 項目を使っている途中か。閉じると、押そうとしたアイコンや開いたメニューの元が消えてしまう。
    private var isInUse: Bool {
        if isMoving || isTurningPage || previewPage != nil || clockSession || isSettingsOpen() { return true }
        if let location = CGEvent(source: nil)?.location, isOnItems(location) { return true }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return (windows as? [[String: Any]])?.contains { $0[kCGWindowLayer as String] as? Int == menuLevel } ?? false
    }

    // MARK: - 入りきらないときのスクロール

    /// 続けて送られたら、途中を飛ばして最後の位置だけを出す。
    private func turnPage(to offset: Int) {
        wantedOffset = offset
        guard !isTurningPage else { return }
        isTurningPage = true
        Task {
            while let offset = wantedOffset {
                wantedOffset = nil
                await showPage(at: offset)
            }
            isTurningPage = false
            refresh(after: .milliseconds(600))
        }
    }

    private func showPage(at offset: Int) async {
        guard !isCollapsed, !isCollapsing, let limit else { return }
        let units = roster.hiddenUnits(running: runningBundleIDs)
        let next = Page(widths: units.map(\.width), capacity: limit - collapsedWidth, offset: offset)
        // 知っている左端より先へ送ろうとしたら、まだ見えていない項目を探す
        if let page, mayHaveUnseen, offset > page.offset, next == page { return await discover(units) }

        let shown = Array(units[next.range])
        do {
            // 入れ替えるときは、先に出ていくものを消す。同時に行うと、消えきる前に左へ足され、
            // その間だけガラスの外へはみ出す
            let staying = shown.filter { unit in shownUnits.contains { $0.isSame(as: unit) } }
            if staying.count < shownUnits.count, staying.count < shown.count {
                guard try await apply(roster.plan(showing: staying, alwaysShown: alwaysShown)) else { return }
                shownUnits = staying
                try? await Task.sleep(for: .milliseconds(200))
                // 待つ間にさらに送られたら、途中の位置は出さない
                guard wantedOffset == nil else { return }
            }
            guard try await apply(roster.plan(showing: shown, alwaysShown: alwaysShown)) else { return }
            page = next
            previewPage = nil
            shownUnits = shown
            width = collapsedWidth + shown.reduce(0) { $0 + $1.width }
            onChange()
        } catch {
            NSLog("Patan: 表示を切り替えられません: %@", String(describing: error))
            // 切り替えられないときは、隠したままにせず、すべて出す
            wantedOffset = nil
            release()
        }
    }

    /// 左端まで送ったら、その先を探す。
    private func discover(_ known: [Roster.Unit]) async {
        let current = generation
        await findUnseen()
        guard current == generation else { return }
        // 見つけたものがあれば 1 つ先へ、なければ元の左端へ戻る
        let leftmost = Page(
            widths: known.map(\.width), capacity: (limit ?? 0) - collapsedWidth, offset: known.count).offset
        page = nil
        wantedOffset = wantedOffset ?? leftmost + (mayHaveUnseen ? 1 : 0)
    }

    /// 知っている項目をすべて隠し、空いた場所に出てくるものを覚える。
    private func findUnseen() async {
        let current = generation
        let count = roster.hiddenUnits(running: runningBundleIDs).count
        let candidates = Set(apps.candidates.compactMap(\.bundleID)).filter { !roster.contains(bundleID: $0) }
        do {
            guard try await apply(roster.plan(alwaysShown: alwaysShown.union(candidates))) else { return }
            shownUnits = []
            try? await Task.sleep(for: .milliseconds(500))
            // はみ出していた項目は、これまで「項目なし」に見えていたことがある
            itemless.removeAll()
            guard let plan, let (layout, unreadable) = await read(), current == generation else { return }
            learn(layout.visible(under: plan), unreadable, isBeyondLeft: true)
        } catch {
            NSLog("Patan: 見えていない項目を探せません: %@", String(describing: error))
        }
        // 新しく見つかった間は、さらに左にもあるかもしれない
        mayHaveUnseen = roster.hiddenUnits(running: runningBundleIDs).count > count
        // すべて見つけたら、以後は名簿の幅だけで判断できる
        if !mayHaveUnseen { isFull = false }
    }

    /// 新しく見つからなくなるまで探す。一度に見えるのは、空いた場所に入る分だけ。
    private func searchUnseen() async {
        isTurningPage = true
        defer { isTurningPage = false }
        let current = generation
        for _ in 0..<5 where mayHaveUnseen && current == generation { await findUnseen() }
        if current == generation { hasSearched = true }
    }

    /// 設定画面のために、すべて開く。まだ見えたことのない項目があれば、先に探す。
    func prepareSettings() async {
        // 起動直後やたたむ途中では、まだ何もわかっていない
        guard MenuBarReader.isTrusted, !isCollapsing, !isTurningPage, !isMoving else { return expand(fully: true) }
        if limit != nil, layout != nil, mayHaveUnseen {
            isCollapsed = false
            generation += 1
            let current = generation
            await searchUnseen()
            guard current == generation else { return }
        }
        expand(fully: true)
        updateList()
    }

    private func handleScroll(_ event: NSEvent) {
        // 指を離した後の惰性では送らない。1 つずつ止まらなくなる
        guard let page, !isCollapsed, !isCollapsing, !isMoving, event.momentumPhase.isEmpty,
              let location = event.cgEvent?.location, isOnItems(location) else { return }
        if event.phase == .began { scrollAmount = 0 }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        guard delta != 0 else { return }
        let step: CGFloat = 30
        // ホイールは 1 目盛りで 1 つ、トラックパッドは動かした距離に応じて送る
        scrollAmount += event.hasPreciseScrollingDeltas ? delta : (delta > 0 ? step : -step)
        let count = Int(scrollAmount / step)
        guard count != 0 else { return }
        scrollAmount -= CGFloat(count) * step
        // 右へ動かすと、中身も右へ動いて左側が見える
        let requested = max(0, (previewPage ?? page).offset + count)
        let units = roster.hiddenUnits(running: runningBundleIDs)
        let preview = Page(widths: units.map(\.width), capacity: (limit ?? 0) - collapsedWidth, offset: requested)
        previewPage = preview
        onChange()
        // macOS の入れ替えの動きは 1 秒近く続き、続けて行うと途中のアイコンが重なって見える。
        // スクロールが止まってから、1 回だけ入れ替える
        scrolling?.cancel()
        scrolling = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            // 左端より先へ送ったときは、まだ見えていない項目を探す
            let target = requested > preview.offset && mayHaveUnseen ? preview.offset + 1 : preview.offset
            if target == self.page?.offset {
                previewPage = nil
                onChange()
            } else {
                turnPage(to: target)
            }
        }
    }

    private func cancelScroll() {
        scrolling?.cancel()
        previewPage = nil
        wantedOffset = nil
    }

    private func isOnItems(_ location: CGPoint) -> Bool {
        guard let index = Self.displays.firstIndex(where: { $0.contains(location) }), let width else { return false }
        let screen = NSScreen.screens[index], display = Self.displays[index]
        let height = screen.frame.maxY - screen.visibleFrame.maxY
        return location.y - display.minY <= height && display.maxX - location.x <= width + GlassEdgeView.padding
    }

    // MARK: - 並べ替え

    /// 設定画面の一覧（items）での位置を受け取る。
    func move(from source: Int, to destination: Int) async {
        guard !isMoving, !isCollapsing, !isTurningPage, items.indices.contains(source) else { return }
        let item = items[source]
        let nextID = items.indices.contains(destination) ? items[destination].id : nil
        isMoving = true
        defer {
            isMoving = false
            refresh(after: .milliseconds(600))
        }
        if restriction != nil {
            expand(fully: true)
            try? await Task.sleep(for: .milliseconds(700))
        }
        let targets = Set([item.id, nextID].compactMap(\.self))
        for jumps in [false, true] {
            // 表示してから並びが変わっていても、同じ項目を同じ相手の手前に動かす
            guard var current = await read()?.layout else { break }
            // 入りきらない項目が関わるなら、間にあるものを隠して、2 つを隣どうしにする
            if !targets.isSubset(of: Set(current.items.map(\.id))) {
                let units = roster.units(containing: targets, running: runningBundleIDs)
                guard (try? await apply(roster.plan(showing: units, alwaysShown: alwaysShown))) == true else { break }
                try? await Task.sleep(for: .milliseconds(800))
                guard let plan, let layout = await read()?.layout else { break }
                current = layout.visible(under: plan)
            }
            guard let from = current.items.firstIndex(where: { $0.id == item.id }) else { break }
            let to = nextID.map { next in current.items.firstIndex { $0.id == next } } ?? current.items.count
            guard let to else { break }
            guard let move = ItemMove(in: current, from: from, to: to) else {
                // もうその位置にある。隠れている項目との前後だけが違うことがある
                return finish(current)
            }
            await ItemMover.drag(move, jumps: jumps)
            try? await Task.sleep(for: .milliseconds(500))
            if let layout = await read()?.layout {
                let moved = plan.map(layout.visible(under:)) ?? layout
                if move.isSatisfied(by: moved) { return finish(moved) }
            }
        }
        if restriction != nil { release() }
        notify("「\(item.name)」を動かせませんでした", true)

        func finish(_ layout: MenuBarLayout) {
            learn(layout, unreadable)
            if restriction == nil {
                self.layout = layout
            } else {
                if let index = layout.items.firstIndex(where: { $0.id == item.id }) {
                    roster.move(item.id, before: nextID, isRight: index > layout.boundaryIndex)
                    try? JSONFile.write(roster, to: paths.rosterFile)
                }
                release()
            }
            updateList()
        }
    }

    // MARK: - クリック

    /// 時計を押したために開いた。通知センターを閉じたら、たたみ直す
    @ObservationIgnored private var clockSession = false

    private func handleClick(_ event: NSEvent) {
        guard !isMoving, let click = event.cgEvent,
              click.getIntegerValueField(.eventSourceUserData) != ItemMover.eventMarker else { return }
        let location = click.location
        if event.type == .leftMouseUp {
            // 利用者がメニューバーで直接並べ替えた
            if event.modifierFlags.contains(.command) { layoutMayHaveChanged(after: .milliseconds(500)) }
            // 制限をかけている間、macOS は時計のクリックを無視する。開いてから押し直す
            if restriction != nil, isClock(location) {
                expand(fully: true)
                clockSession = true
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    ItemMover.click(at: location)
                }
            }
        } else if clockSession, !isInNotificationCenter(location) {
            clockSession = false
            let current = generation
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                guard current == generation else { return }
                await collapse(quietly: true)
            }
        }
    }

    private func screenFrame(at location: CGPoint) -> CGRect? {
        Self.displays.first { $0.contains(location) }
    }

    private func isClock(_ location: CGPoint) -> Bool {
        guard let layout, let clock = layout.items.first(where: { $0.system == .clock }),
              let screen = screenFrame(at: location) else { return false }
        // どの画面でも、右端からの距離は同じ
        let point = CGPoint(
            x: layout.display.maxX - (screen.maxX - location.x), y: layout.display.minY + location.y - screen.minY)
        return clock.frame.contains(point)
    }

    /// 通知センターが開く、画面の右端の範囲。中の通知を押しただけでは、たたまない
    private func isInNotificationCenter(_ location: CGPoint) -> Bool {
        guard let screen = screenFrame(at: location) else { return false }
        return screen.maxX - location.x < 400 && location.y - screen.minY > 40
    }
}
