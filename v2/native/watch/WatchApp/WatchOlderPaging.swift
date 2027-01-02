/// When the chat reads the next older page (#1149 perf C). One page per reach of the top.
///
/// Measured on the paged demo: a page arrives and the status turns `.more` again while the view is still at the top
/// (the page's rows are laid out first with the height of their placeholders, the parsed text grows them afterwards,
/// so nothing moved the person away from the top yet). `nearTop` was still true, so the next page was asked for at once,
/// and the next, up to the cap: eight pages in about a second, each laid out and parsed.
///
/// Now a read is asked for only
/// - by the person reaching the top (`nearTop` false → true) after the top was left once since the last read, or
/// - by the content being shorter than the screen (nothing to scroll to the top with), page by page until it fills it.
/// A page that arrives while the top is still in view asks for nothing more.
struct WatchOlderPaging: Equatable {
    /// The top has been left since the last read: reaching it again asks for the next page.
    private(set) var armed = true
    private(set) var nearTop = false
    /// The content is shorter than the screen (measured after the last layout change).
    var fits = false

    /// The scroll view says whether the top is in view. True: ask for a page now.
    mutating func topChanged(_ near: Bool, settled: Bool, more: Bool, waiting: Bool) -> Bool {
        nearTop = near
        if !near { if !waiting { armed = true }; return false }
        guard armed, settled, more, !waiting else { return false }
        armed = false
        return true
    }

    /// The status turned `.more` (a page came in, or the first one) while the top may still be in view. Only a top
    /// that has not asked since it was reached asks (the first page arriving over a top that was reached early).
    mutating func statusChanged(more: Bool, settled: Bool, waiting: Bool) -> Bool {
        guard more, settled, !waiting, nearTop, armed else { return false }
        armed = false
        return true
    }

    /// The read of an older page has been held in place and is over: the top counts as left when it is out of view.
    mutating func pageEnded() {
        if !nearTop { armed = true }
    }

    /// The layout changed (a page or its parsed text, the first page): a screen not filled yet asks for another page.
    mutating func layoutChanged(fits: Bool, settled: Bool, more: Bool, waiting: Bool) -> Bool {
        self.fits = fits
        return fits && settled && more && !waiting
    }

    /// A read was asked for (by this, or by the Load earlier / Try Again buttons).
    mutating func requested() { armed = false }
}
