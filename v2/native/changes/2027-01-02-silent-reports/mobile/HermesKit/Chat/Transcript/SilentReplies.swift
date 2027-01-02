nonisolated extension Hydration {
    /// Check before flattening the lines for a preview. A scheduled delivery can be stored as a user row.
    static func isSilentPreview(_ text: String, fromUser: Bool) -> Bool {
        if let delivery = CronDeliveries.parse(text) { return SilentFooter.silentDelivery(delivery.body) }
        return !fromUser && isSilentWords(text)
    }
}
