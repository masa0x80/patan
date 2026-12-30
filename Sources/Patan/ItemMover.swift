import AppKit
import PatanCore

/// 項目の並べ替え。macOS に並びを変える API はないので、利用者と同じ ⌘ ドラッグを再現する。
nonisolated enum ItemMover {
    /// Patan が作ったクリックに付ける印
    static let eventMarker: Int64 = 0x5041_544E

    /// 自分のアイコンを動かすときに AppKit の処理を妨げないよう、メインスレッドの外で行う。
    /// - Parameter jumps: 途中を省いて移動先へ直接動かす。通常の動かし方で並びが変わらなかったときに使う
    @concurrent static func drag(_ move: ItemMove, jumps: Bool) async {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        // ドラッグ中に実際のマウスが動いても、途中で落とさないようにする
        source.setLocalEventsFilterDuringSuppressionState([], state: .eventSuppressionStateRemoteMouseDrag)
        source.setLocalEventsFilterDuringSuppressionState([], state: .eventSuppressionStateSuppressionInterval)
        source.localEventsSuppressionInterval = 0.25
        let original = CGEvent(source: nil)?.location

        func post(_ type: CGEventType, at point: CGPoint) {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            // 離すときにも ⌘ を付けると、押されたままと扱われることがある
            event?.flags = type == .leftMouseUp ? [] : .maskCommand
            event?.post(tap: .cghidEventTap)
        }
        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

        CGDisplayHideCursor(CGMainDisplayID())
        post(.leftMouseDown, at: move.from)
        await pause(150)

        if !jumps {
            // 一度に大きく動かすと、隣と入れ替わる判定が追いつかない。項目の幅より十分細かく、一定の速さで動かす
            let stride: CGFloat = move.to.x > move.from.x ? 10 : -10
            for x in Swift.stride(from: move.from.x + stride, to: move.to.x, by: stride) {
                post(.leftMouseDragged, at: CGPoint(x: x, y: move.from.y))
                await pause(12)
            }
        }
        // 最後の位置を続けて送り、着いたことを確実に伝える
        for _ in 0..<4 {
            post(.leftMouseDragged, at: move.to)
            await pause(20)
        }
        await pause(120)
        post(.leftMouseUp, at: move.to)
        let command = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: false)
        command?.flags = []
        command?.post(tap: .cghidEventTap)
        await pause(60)
        if let original { CGWarpMouseCursorPosition(original) }
        CGDisplayShowCursor(CGMainDisplayID())
    }

    static func click(at point: CGPoint) {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.setIntegerValueField(.eventSourceUserData, value: eventMarker)
            event?.post(tap: .cghidEventTap)
        }
    }
}
