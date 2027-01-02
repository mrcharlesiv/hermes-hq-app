import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) struct MixedPicturesReceiptTests {
    @Test(arguments: [1, 2], [false, true])
    func completeBatchProofDoesNotMaskExactPerInputReceipts(people: Int, literal: Bool) throws {
        let prefix = UserTextProjection.fullAutoPrefixes[0]
        let captions = (1...people).map { literal ? prefix + "A literal example \($0)" : "Sample caption \($0) 🪁" }
        let ids = (1...people).map { _ in "hq-local-user-queued-inline-auto-" + UUID().uuidString.lowercased() }
        let models = captions.map { prefix + $0 + "\n\n[Sent from HQ on iPhone]" }
        for i in captions.indices {
            AutoProjectionReceipts.record(submissionID: ids[i], text: captions[i], modelText: models[i])
        }
        let inputs = models.enumerated().map { i, model in
            model + (people == 2 ? "\n[Attached to this message: image \(i + 1)]" : "")
        }
        let raw = MixedPicturesTests.frame(inputs) + MixedPicturesTests.refs(2)
        let source = MixedPicturesTests.row(raw, ids: ids)
        let expected = captions.joined(separator: "\n\n")
        let page = Hydration.fold([source])
        #expect(page.messages.first?.plainText == expected)
        let preview = expected.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(SessionLatestRules.latest([source]) == String(preview.prefix(200)))
    }

    @Test func aReceiptForDifferentBytesDoesNotEraseALiteralAutoEnvelope() throws {
        let prefix = UserTextProjection.fullAutoPrefixes[0]
        let id = "hq-local-user-queued-inline-auto-" + UUID().uuidString.lowercased()
        AutoProjectionReceipts.record(submissionID: id, text: "Original", modelText: prefix + "Original")
        let literal = prefix + "A different example"
        let raw = MixedPicturesTests.frame([literal]) + MixedPicturesTests.refs(2)
        let source = MixedPicturesTests.row(raw, ids: [id])
        #expect(Hydration.fold([source]).messages.first?.plainText == literal)
    }
}
