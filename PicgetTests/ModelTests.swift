import XCTest
@testable import Picget

final class ModelTests: XCTestCase {
    func testCornerRadiusRecoversAfterResizing() throws {
        var widget = Widget(asset: UUID(), name: "Picture")
        widget.radius = 150
        widget.frame.size = CGSize(width: 120, height: 80)
        widget.validate()

        XCTAssertEqual(widget.effectiveRadius(in: widget.frame.size), 40)
        let saved = try JSONEncoder().encode(widget)
        let restored = try JSONDecoder().decode(Widget.self, from: saved)
        XCTAssertEqual(restored.effectiveRadius(in: CGSize(width: 400, height: 300)), 150)
    }

    func testConfigurationRoundTrip() throws {
        let widget = Widget(asset: UUID(), name: "Picture")
        let configuration = Configuration(widgets: [widget])
        let decoded = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(configuration))
        XCTAssertEqual(decoded.widgets.first?.id, widget.id)
        XCTAssertEqual(decoded.widgets.first?.asset, widget.asset)
    }

    func testRemoteURLRequiresHTTPS() throws {
        XCTAssertThrowsError(try Assets.remoteURL("http://example.com/image.png"))
        XCTAssertThrowsError(try Assets.remoteURL("https://name:secret@example.com/image.png"))
        XCTAssertEqual(try Assets.remoteURL("https://example.com/image.png").host, "example.com")
    }

    func testPlaybackCapsPresentationWithoutChangingSourceTiming() {
        XCTAssertEqual(Playback.frame(at: 0.35, ends: [0.1, 0.3, 0.5], loops: 0), 2)
        XCTAssertEqual(Playback.frame(at: 0.55, ends: [0.1, 0.3, 0.5], loops: 0), 0)
        XCTAssertNil(Playback.frame(at: 0.55, ends: [0.1, 0.3, 0.5], loops: 1))
    }

    func testDraggedFrameSideEdgesAndProportionalCorners() {
        let anchor = CGRect(x: 100, y: 100, width: 200, height: 100)

        let leftExpanded = Widget.draggedFrame(from: anchor, delta: CGPoint(x: -40, y: 20), edges: .left)
        XCTAssertEqual(leftExpanded, CGRect(x: 60, y: 100, width: 240, height: 100))

        let rightExpanded = Widget.draggedFrame(from: anchor, delta: CGPoint(x: 50, y: -30), edges: .right)
        XCTAssertEqual(rightExpanded, CGRect(x: 100, y: 100, width: 250, height: 100))

        let topExpanded = Widget.draggedFrame(from: anchor, delta: CGPoint(x: 20, y: 30), edges: .top)
        XCTAssertEqual(topExpanded, CGRect(x: 100, y: 100, width: 200, height: 130))

        let bottomClamped = Widget.draggedFrame(from: anchor, delta: CGPoint(x: 0, y: 90), edges: .bottom)
        XCTAssertEqual(bottomClamped, CGRect(x: 100, y: 152, width: 200, height: 48))

        let bottomRightProportional = Widget.draggedFrame(from: anchor, delta: CGPoint(x: 100, y: -20), edges: .bottomRight)
        XCTAssertEqual(bottomRightProportional, CGRect(x: 100, y: 50, width: 300, height: 150))

        let bottomRightFree = Widget.draggedFrame(from: anchor, delta: CGPoint(x: 100, y: -20), edges: .bottomRight, freeCorner: true)
        XCTAssertEqual(bottomRightFree, CGRect(x: 100, y: 80, width: 300, height: 120))
    }

    func testMovingWidgetSnapsToNearbyScreenAndWidgetEdges() {
        let screen = CGRect(x: -800, y: 24, width: 800, height: 600)
        let neighbor = CGRect(x: -700, y: 100, width: 100, height: 80)
        let nearScreen = CGRect(x: -795, y: 103, width: 60, height: 50)
        XCTAssertEqual(Widget.snappedFrame(nearScreen, in: screen, near: [neighbor]),
                       CGRect(x: -800, y: 100, width: 60, height: 50))

        let nearNeighbor = CGRect(x: -594, y: 152, width: 60, height: 50)
        XCTAssertEqual(Widget.snappedFrame(nearNeighbor, in: screen, near: [neighbor]),
                       CGRect(x: -600, y: 152, width: 60, height: 50))

        let away = CGRect(x: -580, y: 152, width: 60, height: 50)
        XCTAssertEqual(Widget.snappedFrame(away, in: screen, near: [neighbor]), away)
    }

    func testVersionComparison() {
        XCTAssertTrue(Updater.isNewerVersion("v0.1.1", than: "0.1.0"))
        XCTAssertTrue(Updater.isNewerVersion("v0.2", than: "0.1.9"))
        XCTAssertTrue(Updater.isNewerVersion("1.0.0", than: "0.9.9"))
        XCTAssertFalse(Updater.isNewerVersion("v0.1.0", than: "0.1.0"))
        XCTAssertFalse(Updater.isNewerVersion("0.1", than: "0.1.0"))
        XCTAssertFalse(Updater.isNewerVersion("0.0.9", than: "0.1.0"))
    }

    func testInitialSizeMatchesImageAspectRatio() {
        XCTAssertEqual(Widget.initialSize(for: 1000, height: 1000), CGSize(width: 260, height: 260))
        XCTAssertEqual(Widget.initialSize(for: 1600, height: 800), CGSize(width: 260, height: 130))
        XCTAssertEqual(Widget.initialSize(for: 500, height: 1000), CGSize(width: 130, height: 260))
    }

    func testSchemaV1MigratesToImageWidget() throws {
        let widgetID = UUID()
        let assetID = UUID()
        let legacyJSON = """
        {
          "version": 1,
          "widgets": [
            {
              "id": "\(widgetID.uuidString)",
              "asset": "\(assetID.uuidString)",
              "name": "Legacy Photo",
              "frame": [[10, 20], [300, 200]],
              "opacity": 0.85,
              "radius": 16,
              "mode": "fill",
              "zoom": 1,
              "cropX": 0,
              "cropY": 0,
              "locked": true,
              "clickThrough": false,
              "aspectLocked": false,
              "visible": true,
              "playback": "original",
              "fps": 20,
              "created": 0,
              "modified": 0
            }
          ],
          "assets": []
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(Configuration.self, from: legacyJSON)
        XCTAssertEqual(decoded.version, 1)
        let widget = try XCTUnwrap(decoded.widgets.first)
        XCTAssertEqual(widget.id, widgetID)
        XCTAssertEqual(widget.kind, .image(asset: assetID))
        XCTAssertEqual(widget.name, "Legacy Photo")
        XCTAssertEqual(widget.opacity, 0.85, accuracy: 0.001)
        XCTAssertEqual(widget.locked, true)
    }

    func testMultiKindRoundTripAndAssetReferences() throws {
        let a1 = UUID()
        let a2 = UUID()
        let bg = UUID()
        let slideshow = Widget(
            kind: .slideshow(SlideshowSettings(assets: [a1, a2], currentIndex: 1, intervalSeconds: 15, shuffle: true)),
            name: "Album"
        )
        var clock = Widget(kind: .clock(ClockSettings(style: .analog, use24Hour: false, showSeconds: true)), name: "Clock")
        clock.backdrop = Backdrop(style: .image, colorHex: "#000000", imageAsset: bg)
        let countdown = Widget(kind: .countdown(CountdownSettings(title: "Launch")), name: "Launch")
        let note = Widget(
            kind: .note(NoteSettings(style: .checklist, title: "Tasks", items: [ChecklistItem(text: "Ship", completed: true)])),
            name: "Tasks"
        )

        let config = Configuration(widgets: [slideshow, clock, countdown, note])
        let decoded = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.version, Configuration.currentVersion)
        XCTAssertEqual(decoded.widgets.count, 4)
        XCTAssertEqual(decoded.widgets[0].referencedAssets, Set([a1, a2]))
        XCTAssertEqual(decoded.widgets[1].referencedAssets, Set([bg]))
        XCTAssertEqual(decoded.widgets[1].primaryAsset, bg)
        XCTAssertTrue(decoded.widgets[2].referencedAssets.isEmpty)
        if case .note(let decodedNote) = decoded.widgets[3].kind {
            XCTAssertEqual(decodedNote.items.first?.text, "Ship")
            XCTAssertEqual(decodedNote.items.first?.completed, true)
        } else {
            XCTFail("Expected note kind")
        }
    }

    func testSlideshowValidationCapsAt50AndClampsInterval() {
        let many = (0..<70).map { _ in UUID() }
        var widget = Widget(
            kind: .slideshow(SlideshowSettings(assets: many, currentIndex: 99, intervalSeconds: 1, shuffle: false)),
            name: "Huge"
        )
        widget.validate()
        if case .slideshow(let s) = widget.kind {
            XCTAssertEqual(s.assets.count, SlideshowSettings.maxAssets)
            XCTAssertEqual(s.currentIndex, SlideshowSettings.maxAssets - 1)
            XCTAssertEqual(s.intervalSeconds, 5)
        } else {
            XCTFail("Expected slideshow kind")
        }
    }

    func testCountdownSummaryFutureAndPast() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let future = now.addingTimeInterval(2 * 86400 + 3 * 3600 + 15 * 60)
        XCTAssertEqual(
            CountdownFormatter.summary(from: now, to: future, countUpAfterTarget: true),
            CountdownFormatter.Summary(days: 2, hours: 3, minutes: 15, isPast: false)
        )

        let past = now.addingTimeInterval(-(1 * 86400 + 4 * 3600 + 10 * 60))
        XCTAssertEqual(
            CountdownFormatter.summary(from: now, to: past, countUpAfterTarget: true),
            CountdownFormatter.Summary(days: 1, hours: 4, minutes: 10, isPast: true)
        )
        XCTAssertEqual(
            CountdownFormatter.summary(from: now, to: past, countUpAfterTarget: false),
            CountdownFormatter.Summary(days: 0, hours: 0, minutes: 0, isPast: true)
        )
    }

    func testClockAndCountdownSchedulingIntervals() {
        let t = Date(timeIntervalSince1970: 120.25)
        XCTAssertEqual(Library.nextClockInterval(from: t, showSeconds: true), 0.75, accuracy: 0.01)
        XCTAssertEqual(Library.nextClockInterval(from: t, showSeconds: false), 59.75, accuracy: 0.01)
        XCTAssertEqual(Library.nextCountdownInterval(from: t, showTime: true), 59.75, accuracy: 0.01)
        XCTAssertEqual(Library.nextCountdownInterval(from: t, showTime: false), 3479.75, accuracy: 0.01)
    }

    func testMinimalStyleFieldsRoundTrip() throws {
        var clock = Widget(kind: .clock(ClockSettings()), name: "Minimal Clock")
        clock.backdrop.style = .clear
        clock.fontStyle = .thin
        clock.textShadow = true

        let decoded = try JSONDecoder().decode(Widget.self, from: JSONEncoder().encode(clock))
        XCTAssertEqual(decoded.backdrop.style, .clear)
        XCTAssertEqual(decoded.fontStyle, .thin)
        XCTAssertEqual(decoded.textShadow, true)
    }
}
