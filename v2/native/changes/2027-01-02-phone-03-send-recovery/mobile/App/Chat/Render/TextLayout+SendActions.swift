import UIKit

nonisolated extension TextLayout {
    static func sendActions(_ state: SendStateRow, width: CGFloat, w: CGFloat, gap: CGFloat, style: ChatStyle) -> RowLayout {
        let font = style.notice
        let widths = state.retryActions.map { max(44, ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) + 18) }
        let controls = widths.reduce(0, +)
        let stacked = w - controls < (state.text as NSString).size(withAttributes: [.font: font]).width + 6
        let ink = state.retryActions == [.again] ? ChatPalette.red : ChatPalette.lineInk
        let tk = TextKitLayout(line(state.text, font: font, color: ink, align: .right), width: stacked ? w : w - controls - 6)
        let h = max(44, ceil(font.lineHeight + 8))
        let rowH = stacked ? tk.size.height + h : max(h, tk.size.height)
        let frame = CGRect(x: ChatMetrics.sideInset + dp(6), y: gap + (stacked ? 0 : (rowH - tk.size.height) / 2),
                           width: stacked ? w : w - controls - 6, height: tk.size.height)
        var x = width - ChatMetrics.sideInset - controls
        let buttons = widths.map { size in
            defer { x += size }
            return CGRect(x: x, y: gap + rowH - h, width: size, height: h)
        }
        return RowLayout(height: ceil(gap + rowH), content: .line(LineLayout(text: tk, frame: frame, sendActions: buttons)))
    }
}
