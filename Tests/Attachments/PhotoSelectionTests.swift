import Testing
@preconcurrency import PhotosUI
@testable import HermesHQNative

struct PhotoSelectionTests {
    @Test func togglesAndPreservesTapOrder() {
        var selection = PhotoSelection(remaining: 16)
        let chart = selection.toggle("chart")
        let landscape = selection.toggle("landscape")
        let food = selection.toggle("food")
        #expect(chart && landscape && food)
        #expect(selection.identifiers == ["chart", "landscape", "food"])
        #expect(selection.number(for: "landscape") == 2)
        #expect(selection.buttonTitle == "Attach 3 photos")
    }

    @Test func deselectRenumbersAndReselectAppends() {
        var selection = PhotoSelection(remaining: 16)
        selection.reconcile(["chart", "landscape", "food"])
        selection.toggle("landscape")
        #expect(selection.number(for: "food") == 2)
        #expect(selection.number(for: "landscape") == nil)
        selection.toggle("landscape")
        #expect(selection.identifiers == ["chart", "food", "landscape"])
        selection.reconcile([])
        #expect(selection.identifiers.isEmpty)
    }

    @Test func capsToRemainingAndAllowsDeselectAtCap() {
        var selection = PhotoSelection(remaining: 1)
        let first = selection.toggle("chart")
        let rejected = selection.toggle("food")
        #expect(first)
        #expect(!rejected)
        #expect(selection.buttonTitle == "Attach 1 photo")
        let removed = selection.toggle("chart")
        let replacement = selection.toggle("food")
        #expect(removed && replacement)
        #expect(selection.identifiers == ["food"])
        #expect(PhotoSelection(remaining: 16).limit == AttachmentStaging.maxPerPick)
        var full = PhotoSelection(remaining: 0)
        let acceptedWhenFull = full.toggle("chart")
        #expect(!acceptedWhenFull)
        #expect(PhotoSelection(remaining: -1).limit == 0)
    }

    @Test func continuousSnapshotsDoNotDuplicateOrReorderRetainedItems() {
        var selection = PhotoSelection(remaining: 3)
        selection.reconcile(["b", "a", "b", "c", "d"])
        #expect(selection.identifiers == ["b", "a", "c"])
        selection.reconcile(["b", "c"])
        #expect(selection.identifiers == ["b", "c"])
        selection.reconcile(["b", "c", "a"])
        #expect(selection.identifiers == ["b", "c", "a"])
    }

    @MainActor @Test func compactPickerUsesBoundedOrderedPhotoSelection() {
        let config = ComposerRecentPhotosView.configuration(limit: 3)
        #expect(config.selectionLimit == 3)
        #expect(config.selection == .continuousAndOrdered)
        let compact = PHPickerMode.compact
        #expect(config.mode == compact)
        #expect(config.filter == .images)
    }
}
