package com.hqbot.android

import org.commonmark.ext.gfm.strikethrough.StrikethroughExtension
import org.commonmark.node.*
import org.commonmark.parser.Parser

private val previewParser = Parser.builder().extensions(listOf(StrikethroughExtension.create())).build()
private val previewSpace = Regex("""[\s\p{Z}]+""")

/** One plain line for a thread preview. Markers go, but escaped characters and code keep theirs.
 * The message itself is never changed. Formatting is removed before the length limit. */
internal fun threadPreview(source: String, limit: Int = 400): String {
    if (source.isBlank()) return ""
    val out = StringBuilder()
    previewParser.parse(source.take(8_000)).accept(object : AbstractVisitor() {
        private fun block(node: Node) { out.append(' '); visitChildren(node); out.append(' ') }
        override fun visit(text: Text) { out.append(text.literal) }
        override fun visit(code: Code) { out.append(code.literal) }
        override fun visit(html: HtmlInline) { out.append(html.literal) }
        override fun visit(html: HtmlBlock) { out.append(' ').append(html.literal).append(' ') }
        override fun visit(code: FencedCodeBlock) { out.append(' ').append(code.literal).append(' ') }
        override fun visit(code: IndentedCodeBlock) { out.append(' ').append(code.literal).append(' ') }
        override fun visit(line: SoftLineBreak) { out.append(' ') }
        override fun visit(line: HardLineBreak) { out.append(' ') }
        override fun visit(paragraph: Paragraph) = block(paragraph)
        override fun visit(heading: Heading) = block(heading)
    })
    val plain = out.toString().replace(previewSpace, " ").trim()
    return plain.take(plain.offsetByCodePoints(0, minOf(limit, plain.codePointCount(0, plain.length))))
}
