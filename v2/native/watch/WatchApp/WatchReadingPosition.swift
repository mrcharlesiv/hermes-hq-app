import Foundation

/// Content-space measurements, never screen-space: a pan changes only `spot`, not every row.
/// No observed state. One restoration can span several layouts before SwiftUI applies scrollTo.
@MainActor final class WatchReadingPosition {
    struct Request: Equatable {
        let generation: UInt
        let offset: CGFloat
    }

    private struct Anchor {
        let id: String
        let withinRow: CGFloat
        let before: WatchScrollSpot
        var captured = ContinuousClock.now
        /// Held across a new scroll view (the crown's), not across a layout of the same one.
        var renewal = false
        /// The new scroll view has laid the row out.
        var seen = false
    }

    /// How long one restoration may take, and how long a new scroll view may take to lay its rows out first.
    private static let hold: Duration = .seconds(3)
    private static let firstLayout: Duration = .seconds(10)

    private var rows: [String: CGRect] = [:]
    private var spot: WatchScrollSpot?
    /// `spot` is the scroll view's that the rows are in, not its predecessor's.
    private var spotIsCurrent = true
    private var anchor: Anchor?
    private var generation: UInt = 0
    private(set) var pending: Request?
    private var superseded: [CGFloat] = []
    /// Which scroll view the rows are in (its identity): one that was replaced says nothing any more.
    private var epoch = 0
    #if DEBUG
    private var removals = 0
    #endif

    func cancel(_ why: StaticString = #function) {
        #if DEBUG
        if let anchor, anchor.renewal { WatchPerfMonitor.scroll("hold ended by \(why) seen=\(anchor.seen)") }
        #endif
        anchor = nil
        pending = nil
        superseded.removeAll()
    }

    func remove(_ id: String, epoch: Int = 0) {
        #if DEBUG
        if let anchor, anchor.renewal, removals < 6 {
            removals += 1
            WatchPerfMonitor.scroll("row leaves epoch=\(epoch) of \(self.epoch) held=\(anchor.id == id) rows=\(rows.count)")
        }
        #endif
        guard epoch == self.epoch else { return }
        rows[id] = nil
        if anchor?.id == id { cancel() }
    }

    /// The row at the top of the screen.
    private func topRow() -> (key: String, value: CGRect)? {
        guard let spot, !spot.fits else { return nil }
        return rows.filter { $0.value.maxY > spot.offset && $0.value.minY < spot.offset + spot.viewport }
            .min { $0.value.minY < $1.value.minY }
    }

    /// Called at publication, not at fetch time. A second swap must not sample a stale offset
    /// against rows that have already moved. At the top, include the gap above the first bubble.
    func capture() {
        if renewing { return }
        if let anchor, .now - anchor.captured < Self.hold { return }
        cancel()
        guard let spot, let row = topRow() else { return }
        generation &+= 1
        anchor = Anchor(id: row.key, withinRow: spot.offset - row.value.minY, before: spot)
    }

    /// A new scroll view takes this one's place (`epoch`: its identity; the crown's renewal). It starts at its end,
    /// with rows whose heights are not final yet. With `hold` the row at the top of the screen is kept at the same
    /// place in the new one, through its first layouts. False when nothing is held (no such row).
    @discardableResult
    func renewed(epoch: Int, hold: Bool) -> Bool {
        let top = hold ? topRow() : nil
        let before = spot
        cancel()
        self.epoch = epoch
        rows.removeAll()
        spotIsCurrent = false
        guard let top, let before else { return false }
        generation &+= 1
        anchor = Anchor(id: top.key, withinRow: before.offset - top.value.minY, before: before, renewal: true)
        #if DEBUG
        WatchPerfMonitor.scroll("hold across a new scroll view within=\(before.offset - top.value.minY) from=\(before.offset) height=\(before.height)")
        #endif
        return true
    }

    /// A new scroll view is still finding the row that was being read: where it is meanwhile (its end, at first) is
    /// not where the person scrolled to.
    var renewing: Bool {
        guard let anchor, anchor.renewal else { return false }
        return .now - anchor.captured < (anchor.seen ? Self.hold : Self.firstLayout)
    }

    /// A write isn't an acknowledgement. Ignore an intermediate landing but yield to even a
    /// small unexplained offset change, including movement before the first phase callback.
    /// Returns a write to make again: a new scroll view's content was still too short for it.
    @discardableResult
    func observe(_ new: WatchScrollSpot) -> Request? {
        let old = spot
        defer { spot = new; spotIsCurrent = true }
        guard let old, let anchor else { return nil }
        if anchor.renewal {
            // The new scroll view's own first offsets are not the person's (a pan ends the hold through the scroll
            // phase). Rows below the held one growing do not move it, so no row reports: the height does.
            guard renewing, let pending, new.height != old.height, abs(new.offset - pending.offset) >= 0.5 else { return nil }
            return pending
        }
        if let pending, abs(new.offset - pending.offset) < 0.5 { cancel(); return nil }
        guard new.offset != old.offset else { return nil }
        if let index = superseded.firstIndex(where: { abs($0 - new.offset) < 0.5 }) {
            superseded.removeFirst(index + 1)
        } else {
            cancel()
        }
        return nil
    }

    /// Only a displacement of the *same* row counts. Growth below it (e.g. a live reply)
    /// changes the transcript height too, but doesn't move the reader's place.
    @discardableResult
    func record(_ id: String, _ frame: CGRect, epoch: Int = 0) -> Request? {
        guard epoch == self.epoch else { return nil }
        rows[id] = frame
        guard var anchor, anchor.id == id, let spot else { return nil }
        if anchor.renewal {
            guard renewing else { cancel(); return nil }
            if !anchor.seen { anchor.seen = true; anchor.captured = .now; self.anchor = anchor }
        } else {
            guard .now - anchor.captured < Self.hold else { cancel(); return nil }
        }
        let target = frame.minY + anchor.withinRow
        // The predecessor's offset says nothing about where the new scroll view is.
        if spotIsCurrent, abs(target - spot.offset) < 0.5 { return nil }
        guard pending?.offset != target else { return nil }
        if let pending { superseded.append(pending.offset) }
        let request = Request(generation: generation, offset: target)
        pending = request
        #if DEBUG
        WatchPerfMonitor.scroll("restore generation=\(generation) from=\(anchor.before.offset) height=\(anchor.before.height) within=\(anchor.withinRow) target=\(target)")
        #endif
        return request
    }
}
