import AppKit

/// 動いているアプリの一覧。名前や ID の問い合わせは重いので、増えたアプリの分だけ調べる。
final class RunningApps {
    private struct Info {
        let app: MenuBarReader.App
        /// XPC サービスや拡張機能は数が多く、項目を持たない
        let isCandidate: Bool
    }

    private var known: [NSRunningApplication: Info] = [:]
    private var isStale = true
    private var observation: NSKeyValueObservation?

    /// 項目を持ちうるアプリ
    private var cachedCandidates: [MenuBarReader.App] = []
    private var cachedBundleIDs: Set<String> = []

    init() {
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.isStale = true }
        }
    }

    var candidates: [MenuBarReader.App] {
        update()
        return cachedCandidates
    }

    var bundleIDs: Set<String> {
        update()
        return cachedBundleIDs
    }

    private func update() {
        guard isStale else { return }
        isStale = false
        var next: [NSRunningApplication: Info] = [:]
        var infos: [Info] = []
        for app in NSWorkspace.shared.runningApplications {
            let info = known[app] ?? Self.info(of: app)
            next[app] = info
            infos.append(info)
        }
        known = next
        cachedCandidates = infos.filter(\.isCandidate).map(\.app)
        cachedBundleIDs = Set(infos.compactMap(\.app.bundleID))
    }

    private static func info(of app: NSRunningApplication) -> Info {
        let pid = app.processIdentifier, bundleID = app.bundleIdentifier
        return Info(
            app: MenuBarReader.App(
                pid: pid, bundleID: bundleID, name: app.localizedName ?? bundleID ?? "?", launchDate: app.launchDate),
            isCandidate: pid != getpid() && !["xpc", "appex"].contains(app.bundleURL?.pathExtension ?? ""))
    }
}
