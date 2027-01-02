import Foundation
import Testing
import CoreGraphics
import ImageIO
import UIKit
@testable import HermesWatch

// #1149 perf: the carousel's centre follows from one number (how far the content has scrolled) instead of every row
// reporting its place; the face-measured signal replaces `place()`'s polling loop. Made-up bots only.

@Suite("Watch carousel: centre from the scroll offset") struct WatchCarouselGeometryTests {
    private let pitch = 130.0

    @Test func theRowNearestTheMiddleIsTheOneTheOffsetRoundsTo() {
        #expect(WatchCarousel.centeredIndex(scrolled: 0, pitch: pitch, rows: 5) == 0)
        #expect(WatchCarousel.centeredIndex(scrolled: 64, pitch: pitch, rows: 5) == 0)
        #expect(WatchCarousel.centeredIndex(scrolled: 66, pitch: pitch, rows: 5) == 1)
        #expect(WatchCarousel.centeredIndex(scrolled: 3 * pitch, pitch: pitch, rows: 5) == 3)
    }

    @Test func aTieGoesToTheEarlierRowLikeCenteredID() {
        #expect(WatchCarousel.centeredIndex(scrolled: pitch / 2, pitch: pitch, rows: 5) == 0)
        #expect(WatchCarousel.centeredIndex(scrolled: pitch * 2.5, pitch: pitch, rows: 5) == 2)
    }

    @Test func pastTheEndsItStaysOnTheFirstAndLastRow() {
        #expect(WatchCarousel.centeredIndex(scrolled: -200, pitch: pitch, rows: 5) == 0)
        #expect(WatchCarousel.centeredIndex(scrolled: 9 * pitch, pitch: pitch, rows: 5) == 4)
        #expect(WatchCarousel.centeredIndex(scrolled: 10, pitch: pitch, rows: 0) == nil)
        #expect(WatchCarousel.centeredIndex(scrolled: 10, pitch: 0, rows: 3) == nil)
    }

    @Test func itAgreesWithTheOldSearchOverEveryRowsMiddle() {
        let ids = ["otto", "herald", "ivy", "wren", "juno", WatchCarousel.settingsID]
        let tracker = CarouselTracker()
        tracker.setOrder(ids)
        tracker.pitch = pitch
        let mid = 120.0
        for step in stride(from: -50.0, through: 5 * pitch + 50, by: 7.3) {
            tracker.scrolled = step
            // What every row used to report: its middle in the scroll view's space, `mid + i * pitch - scrolled`.
            let rows = ids.enumerated().map { (id: $1, midY: mid + Double($0) * pitch - step) }
            #expect(tracker.centeredID() == WatchCarousel.centeredID(rows, viewportMid: mid), "scrolled \(step)")
            for row in rows { #expect(abs((tracker.offset(of: row.id) ?? .nan) - (row.midY - mid)) < 0.0001) }
        }
        #expect(tracker.offset(of: "nobody") == nil)
    }

    @Test func theOrderIsKeptUntilTheListChanges() {
        let tracker = CarouselTracker()
        tracker.setOrder(["a", "b"])
        tracker.setOrder(["a", "b"])
        #expect(tracker.order == ["a", "b"])
        tracker.pitch = 100; tracker.scrolled = 100
        #expect(tracker.centeredID() == "b")
        tracker.setOrder(["b", "a", "c"])
        #expect(tracker.centeredID() == "a")
    }
}

@Suite("Watch signal: wait for the event, not a tick") @MainActor struct WatchSignalTests {
    @Test func aSignalAlreadySetDoesNotWait() async {
        let signal = WatchSignal()
        signal.set()
        let start = ContinuousClock.now
        await signal.wait(timeout: .seconds(5))
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    @Test func aWaiterWakesWhenTheSignalComes() async {
        let signal = WatchSignal()
        let start = ContinuousClock.now
        Task { try? await Task.sleep(for: .milliseconds(20)); signal.set() }
        await signal.wait(timeout: .seconds(5))
        #expect(signal.isSet)
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func aSignalThatNeverComesEndsAtTheLimit() async {
        let signal = WatchSignal()
        await signal.wait(timeout: .milliseconds(30))
        #expect(!signal.isSet)
    }

    @Test func resetMakesTheNextWaitReal() async {
        let signal = WatchSignal()
        signal.set(); signal.reset()
        #expect(!signal.isSet)
        let start = ContinuousClock.now
        await signal.wait(timeout: .milliseconds(60))
        #expect(ContinuousClock.now - start >= .milliseconds(50))
    }
}

@Suite("Watch portraits: decoded at the size they are used") struct WatchAvatarThumbnailTests {
    private func png(_ side: Int) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    @Test func aBigFaceIsScaledDownToTheLargestUse() {
        let image = WatchAvatarImages.thumbnail(png(900), maxPixels: 300)
        #expect(image != nil)
        #expect(max(image?.cgImage?.width ?? 0, image?.cgImage?.height ?? 0) == 300)
    }

    @Test func aSmallFaceIsLeftAsItIs() {
        let image = WatchAvatarImages.thumbnail(png(120), maxPixels: 300)
        #expect(image?.cgImage?.width == 120)
    }

    @Test func somethingThatIsNotAnImageIsNil() {
        #expect(WatchAvatarImages.thumbnail(Data("not a picture".utf8), maxPixels: 300) == nil)
    }
}
