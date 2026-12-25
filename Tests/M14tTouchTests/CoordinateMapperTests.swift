import XCTest
import CoreGraphics
@testable import M14tTouchCore

final class CoordinateMapperTests: XCTestCase {

    private func makeMapper(
        invertX: Bool = false,
        invertY: Bool = false,
        rotationDegrees: Int = 0
    ) -> CoordinateMapper {
        CoordinateMapper(
            calibration: CalibrationData(xMin: 0, xMax: 12000, yMin: 0, yMax: 7000),
            displayBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            invertX: invertX,
            invertY: invertY,
            rotationDegrees: rotationDegrees
        )
    }

    func testTopLeftMapsToOrigin() {
        let p = makeMapper().map(rawX: 0, rawY: 0)
        XCTAssertEqual(p.x, 0, accuracy: 0.5)
        XCTAssertEqual(p.y, 0, accuracy: 0.5)
    }

    func testBottomRightMapsToFarCorner() {
        let p = makeMapper().map(rawX: 12000, rawY: 7000)
        XCTAssertEqual(p.x, 1919.5, accuracy: 0.6)
        XCTAssertEqual(p.y, 1079.5, accuracy: 0.6)
    }

    func testCenterMapsToCenter() {
        let p = makeMapper().map(rawX: 6000, rawY: 3500)
        XCTAssertEqual(p.x, 960, accuracy: 0.5)
        XCTAssertEqual(p.y, 540, accuracy: 0.5)
    }

    func testOutOfRangeIsClamped() {
        let p = makeMapper().map(rawX: 99999, rawY: -50)
        XCTAssertEqual(p.x, 1919.5, accuracy: 0.6)
        XCTAssertEqual(p.y, 0, accuracy: 0.5)
    }

    func testInvertXMirrorsHorizontally() {
        let p = makeMapper(invertX: true).map(rawX: 0, rawY: 3500)
        XCTAssertEqual(p.x, 1919.5, accuracy: 0.6)
    }

    func testInvertYMirrorsVertically() {
        let p = makeMapper(invertY: true).map(rawX: 6000, rawY: 0)
        XCTAssertEqual(p.y, 1079.5, accuracy: 0.6)
    }

    func testDisplayOffsetWithNegativeYIsApplied() {
        var mapper = makeMapper()
        mapper.displayBounds = CGRect(x: 1470, y: -124, width: 1920, height: 1080)
        let p = mapper.map(rawX: 0, rawY: 0)
        XCTAssertEqual(p.x, 1470, accuracy: 0.5)
        XCTAssertEqual(p.y, -124, accuracy: 0.5)
    }

    func testDisplayRotation90Degrees() {
        let mapper = makeMapper(rotationDegrees: 90)
        let p = mapper.mapNormalized(u: 0.25, v: 0.0)
        // At 90°, (u=0.25, v=0.0) -> (rx = 1.0 - 0.0 = 1.0, ry = 0.25)
        XCTAssertEqual(p.x, 1919.5, accuracy: 0.6)
        XCTAssertEqual(p.y, 270.0, accuracy: 0.5)
    }

    func testDegenerateCalibrationDoesNotCrash() {
        var mapper = makeMapper()
        mapper.calibration = CalibrationData(xMin: 5, xMax: 5, yMin: 0, yMax: 0)
        let p = mapper.map(rawX: 5, rawY: 0)
        XCTAssertEqual(p.x, mapper.displayBounds.minX, accuracy: 0.5)
    }
}

final class HIDReportParserTests: XCTestCase {

    private func buildReport0x0C(
        contactCount: UInt8,
        slots: [(tip: Bool, id: UInt16, x: UInt16, y: UInt16)],
        scanTime: UInt16 = 100
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 40)
        bytes[0] = 0x0C
        bytes[1] = 0x00
        bytes[2] = contactCount
        for i in 0..<min(slots.count, 5) {
            let base = 3 + i * 7
            let s = slots[i]
            bytes[base] = s.tip ? 0x05 : 0x00 // TipSwitch + Confidence
            bytes[base + 1] = UInt8(s.id & 0xFF)
            bytes[base + 2] = UInt8((s.id >> 8) & 0xFF)
            bytes[base + 3] = UInt8(s.x & 0xFF)
            bytes[base + 4] = UInt8((s.x >> 8) & 0xFF)
            bytes[base + 5] = UInt8(s.y & 0xFF)
            bytes[base + 6] = UInt8((s.y >> 8) & 0xFF)
        }
        bytes[38] = UInt8(scanTime & 0xFF)
        bytes[39] = UInt8((scanTime >> 8) & 0xFF)
        return bytes
    }

    func testSingleFingerReportIgnoresEmptyTrailingSlots() {
        var parser = HIDReportParser()
        let packet = buildReport0x0C(
            contactCount: 1,
            slots: [
                (tip: true, id: 1, x: 6186, y: 3480),
                (tip: false, id: 0, x: 0, y: 0),
                (tip: false, id: 0, x: 0, y: 0),
                (tip: false, id: 0, x: 0, y: 0),
                (tip: false, id: 0, x: 0, y: 0)
            ]
        )

        guard case let .touchFrame(frame) = parser.parse(bytes: packet, timestamp: 1.0) else {
            return XCTFail("Expected .touchFrame")
        }

        XCTAssertEqual(frame.activeContacts.count, 1)
        XCTAssertEqual(frame.activeContacts[0].id, 1)
        XCTAssertEqual(frame.activeContacts[0].normalizedX, 0.5, accuracy: 0.001)
        XCTAssertEqual(frame.activeContacts[0].normalizedY, 0.5, accuracy: 0.001)
    }

    func testThreeFingerMultiTouchPacket() {
        var parser = HIDReportParser()
        let packet = buildReport0x0C(
            contactCount: 3,
            slots: [
                (tip: true, id: 1, x: 2000, y: 3000),
                (tip: true, id: 2, x: 4000, y: 3000),
                (tip: true, id: 3, x: 6000, y: 3000)
            ]
        )

        guard case let .touchFrame(frame) = parser.parse(bytes: packet, timestamp: 2.0) else {
            return XCTFail("Expected .touchFrame")
        }

        XCTAssertEqual(frame.activeContacts.count, 3)
        XCTAssertEqual(frame.activeContacts.map(\.id), [1, 2, 3])
    }

    func testMouseFallbackReport0x01IsIgnored() {
        var parser = HIDReportParser()
        let mousePacket: [UInt8] = [0x01, 0x01, 0xFF, 0x7F, 0xFF, 0x7F]
        XCTAssertEqual(parser.parse(bytes: mousePacket, timestamp: 1.0), .ignored)
    }

    func testStylusReport0x06Decoding() {
        var parser = HIDReportParser()
        // ReportID 0x06, flags = TipSwitch (0x01) | InRange (0x20), X = 15465, Y = 8700, Pressure = 2048
        let packet: [UInt8] = [
            0x06,
            0x21,
            UInt8(15465 & 0xFF), UInt8((15465 >> 8) & 0xFF),
            UInt8(8700 & 0xFF), UInt8((8700 >> 8) & 0xFF),
            UInt8(2048 & 0xFF), UInt8((2048 >> 8) & 0xFF)
        ]

        guard case let .stylus(sample) = parser.parse(bytes: packet, timestamp: 3.0) else {
            return XCTFail("Expected .stylus")
        }

        XCTAssertTrue(sample.tipSwitch)
        XCTAssertTrue(sample.inRange)
        XCTAssertEqual(sample.normalizedX, 0.5, accuracy: 0.01)
        XCTAssertEqual(sample.normalizedY, 0.5, accuracy: 0.01)
        XCTAssertEqual(sample.pressure, 2048.0 / 4095.0, accuracy: 0.01)
    }

    func testVendorStylusReport0x0BFull18ByteDecodingWithTiltAndButtons() {
        var parser = HIDReportParser()
        // ReportID 0x0B (Wacom vendor stylus), flags = Eraser (0x04) | Invert (0x08) | SecondaryBarrel (0x10) | InRange (0x20) = 0x3C
        var packet = [UInt8](repeating: 0, count: 18)
        packet[0] = 0x0B
        packet[1] = 0x3C
        let x: UInt16 = 30931
        let y: UInt16 = 17399
        let p: UInt16 = 4095
        packet[2] = UInt8(x & 0xFF); packet[3] = UInt8(x >> 8)
        packet[4] = UInt8(y & 0xFF); packet[5] = UInt8(y >> 8)
        packet[6] = UInt8(p & 0xFF); packet[7] = UInt8(p >> 8)
        packet[16] = UInt8(bitPattern: Int8(-45)) // -45 deg -> -0.5
        packet[17] = UInt8(bitPattern: Int8(30))  // +30 deg -> +1/3

        guard case let .stylus(sample) = parser.parse(bytes: packet, timestamp: 4.0) else {
            return XCTFail("Expected .stylus for ReportID 0x0B")
        }

        XCTAssertFalse(sample.tipSwitch)
        XCTAssertTrue(sample.eraser)
        XCTAssertTrue(sample.invert)
        XCTAssertTrue(sample.secondaryBarrelSwitch)
        XCTAssertTrue(sample.inRange)
        XCTAssertTrue(sample.isTipTouching)
        XCTAssertTrue(sample.isTopButtonActive)
        XCTAssertEqual(sample.normalizedX, 1.0, accuracy: 0.001)
        XCTAssertEqual(sample.normalizedY, 1.0, accuracy: 0.001)
        XCTAssertEqual(sample.pressure, 1.0, accuracy: 0.001)
        XCTAssertEqual(sample.tiltX, -0.5, accuracy: 0.001)
        XCTAssertEqual(sample.tiltY, 30.0 / 90.0, accuracy: 0.001)
    }

    func testReport0x20SmartPencilWorksAfterHandTouch0x0CAndDecodesAsStylus() {
        var parser = HIDReportParser()

        // 1. Hand touch on primary 5-finger interface (ReportID 0x0C, 12372x6960)
        let handPacket = buildReport0x0C(
            contactCount: 1,
            slots: [(tip: true, id: 1, x: 6186, y: 3480)]
        )
        guard case .touchFrame = parser.parse(bytes: handPacket, timestamp: 1.0) else {
            return XCTFail("Expected .touchFrame for 0x0C")
        }

        // 2. Smart Pencil touches on interface 1 (ReportID 0x20, 30931x17399) AFTER hand touch:
        // must NOT be ignored, and must decode as .stylus so it draws instead of scrolling!
        let penX: UInt16 = 15465
        let penY: UInt16 = 8700
        let penPacketDown: [UInt8] = [
            0x20,
            0x00,
            0x01, // ContactCount = 1
            0x05, // TipSwitch (0x01) | Confidence (0x04)
            0x01, // ContactID
            UInt8(penX & 0xFF), UInt8(penX >> 8),
            UInt8(penY & 0xFF), UInt8(penY >> 8),
            0x64, 0x00
        ]

        guard case let .stylus(downSample) = parser.parse(bytes: penPacketDown, timestamp: 2.0) else {
            return XCTFail("ReportID 0x20 must decode as .stylus even after ReportID 0x0C hand touch")
        }
        XCTAssertTrue(downSample.tipSwitch)
        XCTAssertTrue(downSample.inRange)
        XCTAssertEqual(downSample.normalizedX, Double(penX) / 30931.0, accuracy: 0.001)
        XCTAssertEqual(downSample.normalizedY, Double(penY) / 17399.0, accuracy: 0.001)
        XCTAssertGreaterThan(downSample.pressure, 0.5)

        // 3. Smart Pencil lifts on ReportID 0x20
        let penPacketUp: [UInt8] = [
            0x20, 0x00, 0x00, 0x00, 0x01,
            UInt8(penX & 0xFF), UInt8(penX >> 8),
            UInt8(penY & 0xFF), UInt8(penY >> 8),
            0x65, 0x00
        ]
        guard case let .stylus(upSample) = parser.parse(bytes: penPacketUp, timestamp: 2.1) else {
            return XCTFail("ReportID 0x20 lift must decode as .stylus")
        }
        XCTAssertFalse(upSample.tipSwitch)
        XCTAssertFalse(upSample.inRange)
    }
}

final class GestureEngineTests: XCTestCase {

    func testSingleTapAndDoubleTapWordSelection() {
        let engine = GestureEngine()
        let pt = CGPoint(x: 500, y: 400)

        // First tap
        let down1 = engine.processFrame(contacts: [MappedContact(id: 1, point: pt)], timestamp: 1.00)
        XCTAssertEqual(down1, [.moveCursor(to: pt)])
        let up1 = engine.processFrame(contacts: [], timestamp: 1.08)
        XCTAssertEqual(up1, [.leftClick(at: pt, clickCount: 1)])

        // Second rapid tap at same spot -> double-click (selects word)
        _ = engine.processFrame(contacts: [MappedContact(id: 1, point: pt)], timestamp: 1.20)
        let up2 = engine.processFrame(contacts: [], timestamp: 1.28)
        XCTAssertEqual(up2, [.leftClick(at: pt, clickCount: 2)])

        // Third rapid tap at same spot -> triple-click (selects line/paragraph)
        _ = engine.processFrame(contacts: [MappedContact(id: 1, point: pt)], timestamp: 1.40)
        let up3 = engine.processFrame(contacts: [], timestamp: 1.48)
        XCTAssertEqual(up3, [.leftClick(at: pt, clickCount: 3)])
    }

    func testOneFingerDragTextSelection() {
        let engine = GestureEngine(config: TouchConfig(oneFingerMode: .selectAndDrag))
        let start = CGPoint(x: 200, y: 300)
        let mid = CGPoint(x: 240, y: 300)
        let end = CGPoint(x: 300, y: 300)

        _ = engine.processFrame(contacts: [MappedContact(id: 1, point: start)], timestamp: 1.00)
        let drag1 = engine.processFrame(contacts: [MappedContact(id: 1, point: mid)], timestamp: 1.04)
        XCTAssertEqual(drag1, [
            .leftMouseDown(at: start, clickCount: 1),
            .leftMouseDragged(to: mid, pressure: 1.0)
        ])

        let drag2 = engine.processFrame(contacts: [MappedContact(id: 1, point: end)], timestamp: 1.08)
        XCTAssertEqual(drag2.count, 1)
        if case .leftMouseDragged = drag2[0] {} else { XCTFail("Expected .leftMouseDragged") }

        let lift = engine.processFrame(contacts: [], timestamp: 1.12)
        if case .leftMouseUp(_, let clickCount) = lift.first {
            XCTAssertEqual(clickCount, 1)
        } else {
            XCTFail("Expected .leftMouseUp")
        }
    }

    func testLongPressEmitsRightClick() {
        let engine = GestureEngine(config: TouchConfig(longPressRightClick: true, longPressDuration: 0.45))
        let pt = CGPoint(x: 600, y: 500)

        _ = engine.processFrame(contacts: [MappedContact(id: 1, point: pt)], timestamp: 10.0)
        let actions = engine.checkTimeouts(now: 10.50)
        XCTAssertEqual(actions, [.rightClick(at: pt)])

        // Lifting after long-press should not emit a left-click
        let lift = engine.processFrame(contacts: [], timestamp: 10.60)
        XCTAssertTrue(lift.isEmpty)
    }

    func testTwoFingerTapEmitsRightClick() {
        let engine = GestureEngine()
        let c1 = MappedContact(id: 1, point: CGPoint(x: 400, y: 400))
        let c2 = MappedContact(id: 2, point: CGPoint(x: 460, y: 400))

        _ = engine.processFrame(contacts: [c1, c2], timestamp: 5.00)
        let lift = engine.processFrame(contacts: [], timestamp: 5.10)
        XCTAssertEqual(lift, [.rightClick(at: CGPoint(x: 430, y: 400))])
    }

    func testTwoFingerTapWithFingertipRollAndAsyncLiftDoesNotConflictWithScroll() {
        let engine = GestureEngine()
        // Finger 1 lands first
        let f1 = engine.processFrame(
            contacts: [MappedContact(id: 1, point: CGPoint(x: 400, y: 400))],
            timestamp: 5.00
        )
        XCTAssertEqual(f1, [.moveCursor(to: CGPoint(x: 400, y: 400))])

        // Finger 2 lands 20ms later
        let f2 = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 402, y: 402)),
                MappedContact(id: 2, point: CGPoint(x: 462, y: 402))
            ],
            timestamp: 5.02
        )
        XCTAssertTrue(f2.isEmpty)

        // Slight fingertip roll (10pt < 15pt scroll threshold) during tap
        let roll = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 402, y: 412)),
                MappedContact(id: 2, point: CGPoint(x: 462, y: 412))
            ],
            timestamp: 5.08
        )
        XCTAssertTrue(roll.isEmpty, "Slight 2-finger tap roll must not start scrolling")

        // Finger 2 lifts first -> triggers rightClick at initial 2-finger centroid
        let liftOne = engine.processFrame(
            contacts: [MappedContact(id: 1, point: CGPoint(x: 402, y: 412))],
            timestamp: 5.11
        )
        XCTAssertEqual(liftOne, [.rightClick(at: CGPoint(x: 432, y: 402))])

        // Finger 1 lifts 15ms later -> no extra click
        let liftAll = engine.processFrame(contacts: [], timestamp: 5.125)
        XCTAssertTrue(liftAll.isEmpty)
    }

    func testTwoFingerPanEmitsSmoothScroll() {
        let engine = GestureEngine()
        _ = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 400, y: 400)),
                MappedContact(id: 2, point: CGPoint(x: 460, y: 400))
            ],
            timestamp: 1.00
        )

        let move = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 400, y: 430)),
                MappedContact(id: 2, point: CGPoint(x: 460, y: 430))
            ],
            timestamp: 1.04
        )
        XCTAssertEqual(move.count, 2)
        if case .scroll(_, _, _, let phase0) = move[0] {
            XCTAssertEqual(phase0, .began)
        } else {
            XCTFail("Expected scroll .began")
        }
        if case .scroll(_, _, let dy, let phase1) = move[1] {
            XCTAssertEqual(phase1, .changed)
            XCTAssertGreaterThan(dy, 0)
        } else {
            XCTFail("Expected scroll .changed")
        }
    }

    func testTwoFingerSpreadEmitsPinchZoomMagnify() {
        let engine = GestureEngine()
        // Initial span = 100pt, centroid = (500, 500)
        _ = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 450, y: 500)),
                MappedContact(id: 2, point: CGPoint(x: 550, y: 500))
            ],
            timestamp: 2.00
        )

        // Spread fingers to span = 160pt around same centroid (500, 500)
        let spread = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 420, y: 500)),
                MappedContact(id: 2, point: CGPoint(x: 580, y: 500))
            ],
            timestamp: 2.05
        )
        XCTAssertEqual(spread.count, 2)
        if case .magnify(_, let mag, let phase) = spread[1] {
            XCTAssertEqual(phase, .changed)
            XCTAssertGreaterThan(mag, 0.5)
        } else {
            XCTFail("Expected .magnify")
        }
    }

    func testThreeFingerHorizontalSwipeSwitchesMacOSDesktops() {
        let engine = GestureEngine(config: TouchConfig(naturalSpacesSwipe: true))
        _ = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 600, y: 500)),
                MappedContact(id: 2, point: CGPoint(x: 650, y: 500)),
                MappedContact(id: 3, point: CGPoint(x: 700, y: 500))
            ],
            timestamp: 3.00
        )

        // Swipe 3 fingers left by 80pt -> moves to Desktop on the right (.spaceRight)
        let swipeLeft = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 520, y: 500)),
                MappedContact(id: 2, point: CGPoint(x: 570, y: 500)),
                MappedContact(id: 3, point: CGPoint(x: 620, y: 500))
            ],
            timestamp: 3.06
        )
        XCTAssertEqual(swipeLeft, [.systemGesture(.spaceRight)])
    }

    func testThreeFingerVerticalSwipesTriggerMissionControlAndAppExpose() {
        let engine = GestureEngine()
        _ = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 600, y: 500)),
                MappedContact(id: 2, point: CGPoint(x: 650, y: 500)),
                MappedContact(id: 3, point: CGPoint(x: 700, y: 500))
            ],
            timestamp: 4.00
        )

        // Swipe 3 fingers UP (y decreases by 80pt) -> Mission Control
        let swipeUp = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 600, y: 420)),
                MappedContact(id: 2, point: CGPoint(x: 650, y: 420)),
                MappedContact(id: 3, point: CGPoint(x: 700, y: 420))
            ],
            timestamp: 4.05
        )
        XCTAssertEqual(swipeUp, [.systemGesture(.missionControl)])
    }

    func testStaggeredMultiFingerOrPalmLandingDoesNotMisfireSystemGestures() {
        let engine = GestureEngine(config: TouchConfig(naturalSpacesSwipe: true))

        // 3 stationary fingers land first
        let f3 = [
            MappedContact(id: 1, point: CGPoint(x: 600, y: 500)),
            MappedContact(id: 2, point: CGPoint(x: 640, y: 500)),
            MappedContact(id: 3, point: CGPoint(x: 680, y: 500))
        ]
        XCTAssertTrue(engine.processFrame(contacts: f3, timestamp: 1.00).isEmpty)

        // 4th contact (thumb/palm heel) lands far away while first 3 fingers stay completely still:
        // must re-anchor centroid/span instead of misfiring Show Desktop / App Expose / Space swipe!
        let f4 = f3 + [MappedContact(id: 4, point: CGPoint(x: 920, y: 740))]
        let staggeredLand = engine.processFrame(contacts: f4, timestamp: 1.02)
        XCTAssertTrue(staggeredLand.isEmpty, "Adding a 4th contact must not misfire a system gesture: \(staggeredLand)")

        // 4th contact lifts leaving original 3 stationary fingers -> still no phantom system gesture
        let staggeredLift = engine.processFrame(contacts: f3, timestamp: 1.04)
        XCTAssertTrue(staggeredLift.isEmpty, "Lifting a 4th contact must not misfire a system gesture: \(staggeredLift)")

        // Actual 3-finger swipe left by 80pt afterwards still triggers Desktop switch cleanly
        let actualSwipe = engine.processFrame(
            contacts: [
                MappedContact(id: 1, point: CGPoint(x: 520, y: 500)),
                MappedContact(id: 2, point: CGPoint(x: 560, y: 500)),
                MappedContact(id: 3, point: CGPoint(x: 600, y: 500))
            ],
            timestamp: 1.09
        )
        XCTAssertEqual(actualSwipe, [.systemGesture(.spaceRight)])
    }

    func testSmartPencilHoverPressureTiltAndBothBarrelButtons() {
        let engine = GestureEngine(config: TouchConfig(
            oneFingerMode: .scrollAndHoldToSelect,
            barrelButtonAction: .rightClick,
            secondaryBarrelButtonAction: .eraser,
            palmRejectionWhileStylusInRange: true
        ))
        let pt1 = CGPoint(x: 300, y: 400)
        let pt2 = CGPoint(x: 350, y: 420)

        // 1. Hover in range -> emits tabletProximity(.pen) + stylusHover
        let hover = engine.processStylus(
            sample: StylusSample(
                tipSwitch: false,
                barrelSwitch: false,
                secondaryBarrelSwitch: false,
                eraser: false,
                invert: false,
                inRange: true,
                rawX: 10000,
                rawY: 5000,
                pressure: 0,
                tiltX: 0.25,
                tiltY: -0.5,
                timestamp: 1.0
            ),
            screenPoint: pt1
        )
        XCTAssertTrue(engine.isStylusInRange)
        XCTAssertEqual(hover, [
            .tabletProximity(at: pt1, inRange: true, pointerType: .pen),
            .stylusHover(to: pt1, tiltX: 0.25, tiltY: -0.5, pointerType: .pen)
        ])

        // 2. Palm rejection: finger touch while Smart Pencil is in range is ignored
        let palmTouch = engine.processFrame(
            contacts: [MappedContact(id: 1, point: CGPoint(x: 800, y: 800))],
            timestamp: 1.02
        )
        XCTAssertTrue(palmTouch.isEmpty, "Palm touch must be rejected while Smart Pencil is in range")

        // 3. Pen tip touches with 75% pressure -> stylusDown(.pen, clickCount: 1)
        let tipDown = engine.processStylus(
            sample: StylusSample(
                tipSwitch: true,
                barrelSwitch: false,
                secondaryBarrelSwitch: false,
                eraser: false,
                invert: false,
                inRange: true,
                rawX: 10000,
                rawY: 5000,
                pressure: 0.75,
                tiltX: 0.25,
                tiltY: -0.5,
                timestamp: 1.05
            ),
            screenPoint: pt1
        )
        XCTAssertEqual(tipDown, [
            .stylusDown(at: pt1, pressure: 0.75, tiltX: 0.25, tiltY: -0.5, pointerType: .pen, clickCount: 1)
        ])

        // 3b. Dragging pen tip emits stylusDragged with updated pressure & tilt
        let tipDrag = engine.processStylus(
            sample: StylusSample(
                tipSwitch: true,
                barrelSwitch: false,
                secondaryBarrelSwitch: false,
                eraser: false,
                invert: false,
                inRange: true,
                rawX: 11000,
                rawY: 5200,
                pressure: 0.85,
                tiltX: 0.30,
                tiltY: -0.4,
                timestamp: 1.07
            ),
            screenPoint: pt2
        )
        XCTAssertEqual(tipDrag, [
            .stylusDragged(to: pt2, pressure: 0.85, tiltX: 0.30, tiltY: -0.4, pointerType: .pen)
        ])

        // 4. Pen tip lifts -> stylusUp(.pen, clickCount: 1)
        let tipUp = engine.processStylus(
            sample: StylusSample(
                tipSwitch: false,
                barrelSwitch: false,
                secondaryBarrelSwitch: false,
                eraser: false,
                invert: false,
                inRange: true,
                rawX: 11000,
                rawY: 5200,
                pressure: 0,
                timestamp: 1.10
            ),
            screenPoint: pt2
        )
        XCTAssertEqual(tipUp, [.stylusUp(at: pt2, pointerType: .pen, clickCount: 1)])

        // 5. Bottom barrel button pressed -> rightMouseDown, released -> rightMouseUp
        let barrelDown = engine.processStylus(
            sample: StylusSample(
                tipSwitch: false,
                barrelSwitch: true,
                secondaryBarrelSwitch: false,
                eraser: false,
                invert: false,
                inRange: true,
                rawX: 11000,
                rawY: 5200,
                pressure: 0,
                timestamp: 1.15
            ),
            screenPoint: pt2
        )
        XCTAssertEqual(barrelDown, [.rightMouseDown(at: pt2)])

        let barrelUp = engine.processStylus(
            sample: StylusSample(
                tipSwitch: false,
                barrelSwitch: false,
                secondaryBarrelSwitch: false,
                eraser: false,
                invert: false,
                inRange: true,
                rawX: 11000,
                rawY: 5200,
                pressure: 0,
                timestamp: 1.20
            ),
            screenPoint: pt2
        )
        XCTAssertEqual(barrelUp, [.rightMouseUp(at: pt2)])

        // 6. Top barrel button held + tip touches (Wacom sets eraser=true, tipSwitch=false) -> switches to .eraser and draws!
        let eraserDown = engine.processStylus(
            sample: StylusSample(
                tipSwitch: false,
                barrelSwitch: false,
                secondaryBarrelSwitch: true,
                eraser: true,
                invert: true,
                inRange: true,
                rawX: 12000,
                rawY: 6000,
                pressure: 0.9,
                timestamp: 1.25
            ),
            screenPoint: pt2
        )
        XCTAssertEqual(eraserDown, [
            .tabletProximity(at: pt2, inRange: true, pointerType: .eraser),
            .stylusDown(at: pt2, pressure: 0.9, tiltX: 0, tiltY: 0, pointerType: .eraser, clickCount: 1)
        ])
    }

    func testStylusEnteringRangeCancelsActiveOneFingerScrollAndAutoExpiresWithoutOutOfRangePacket() {
        let engine = GestureEngine(config: TouchConfig(
            oneFingerMode: .scrollAndHoldToSelect,
            palmRejectionWhileStylusInRange: true
        ))
        let palmStart = CGPoint(x: 600, y: 500)
        let palmMoved = CGPoint(x: 600, y: 530)
        let penPt = CGPoint(x: 400, y: 300)

        // Palm lands first and starts 1-finger scrolling
        _ = engine.processFrame(contacts: [MappedContact(id: 1, point: palmStart)], timestamp: 2.00)
        let scrollStart = engine.processFrame(contacts: [MappedContact(id: 1, point: palmMoved)], timestamp: 2.06)
        XCTAssertEqual(scrollStart.count, 2)

        // Smart Pencil enters hover range while palm is still resting -> cancels 1-finger scroll cleanly
        let penHover = engine.processStylus(
            sample: StylusSample(
                tipSwitch: false,
                barrelSwitch: false,
                secondaryBarrelSwitch: false,
                eraser: false,
                invert: false,
                inRange: true,
                rawX: 10000,
                rawY: 5000,
                pressure: 0,
                timestamp: 2.08
            ),
            screenPoint: penPt
        )
        XCTAssertEqual(penHover, [
            .scroll(at: palmMoved, deltaX: 0, deltaY: 0, phase: .ended),
            .tabletProximity(at: penPt, inRange: true, pointerType: .pen),
            .stylusHover(to: penPt, tiltX: 0, tiltY: 0, pointerType: .pen)
        ])

        // Pen lifted quickly with NO trailing inRange=false packet; after >200ms finger touch must work again (no permanent latch!)
        let afterExpiry = engine.processFrame(
            contacts: [MappedContact(id: 2, point: palmStart)],
            timestamp: 2.35
        )
        XCTAssertFalse(engine.isStylusInRange, "Stylus proximity must auto-expire when packets stop")
        XCTAssertEqual(afterExpiry, [
            .tabletProximity(at: penPt, inRange: false, pointerType: .pen),
            .moveCursor(to: palmStart)
        ])
    }

    func testSmartPencilDoubleTapEmitsClickCountTwoForUINavigation() {
        let engine = GestureEngine()
        let pt = CGPoint(x: 500, y: 400)

        // Tap 1
        _ = engine.processStylus(
            sample: StylusSample(tipSwitch: true, barrelSwitch: false, eraser: false, invert: false, inRange: true, rawX: 10000, rawY: 5000, pressure: 0.5, timestamp: 5.00),
            screenPoint: pt
        )
        let up1 = engine.processStylus(
            sample: StylusSample(tipSwitch: false, barrelSwitch: false, eraser: false, invert: false, inRange: true, rawX: 10000, rawY: 5000, pressure: 0, timestamp: 5.05),
            screenPoint: pt
        )
        XCTAssertEqual(up1, [.stylusUp(at: pt, pointerType: .pen, clickCount: 1)])

        // Tap 2 within doubleTapMaxInterval at same spot -> clickCount == 2
        let down2 = engine.processStylus(
            sample: StylusSample(tipSwitch: true, barrelSwitch: false, eraser: false, invert: false, inRange: true, rawX: 10000, rawY: 5000, pressure: 0.6, timestamp: 5.18),
            screenPoint: pt
        )
        XCTAssertEqual(down2, [
            .stylusDown(at: pt, pressure: 0.6, tiltX: 0, tiltY: 0, pointerType: .pen, clickCount: 2)
        ])
        let up2 = engine.processStylus(
            sample: StylusSample(tipSwitch: false, barrelSwitch: false, eraser: false, invert: false, inRange: true, rawX: 10000, rawY: 5000, pressure: 0, timestamp: 5.23),
            screenPoint: pt
        )
        XCTAssertEqual(up2, [.stylusUp(at: pt, pointerType: .pen, clickCount: 2)])
    }

    func testVendorStylusSwitchPageAcceptedByDriverHelper() {
        XCTAssertTrue(HIDTouchDriver.isStylusSwitchPage(HID.Page.digitizer.rawValue))
        XCTAssertTrue(HIDTouchDriver.isStylusSwitchPage(HID.Page.wacomVendor.rawValue))
        XCTAssertFalse(HIDTouchDriver.isStylusSwitchPage(HID.Page.genericDesktop.rawValue))
    }

    func testSmartPencilDrawsInPreviewEvenWhenOneFingerModeIsScrollAndLiftHasZeroCoords() {
        let engine = GestureEngine(config: TouchConfig(
            oneFingerMode: .scrollAndHoldToSelect,
            palmRejectionWhileStylusInRange: true
        ))

        // 1. Hand scrolls PDF first
        _ = engine.processFrame(contacts: [MappedContact(id: 1, point: CGPoint(x: 500, y: 400))], timestamp: 1.00)
        let handScroll = engine.processFrame(contacts: [MappedContact(id: 1, point: CGPoint(x: 500, y: 440))], timestamp: 1.06)
        XCTAssertEqual(handScroll.count, 2)
        _ = engine.processFrame(contacts: [], timestamp: 1.10)

        // 2. Smart Pencil touches PDF immediately after hand scroll -> emits stylusDown, NOT scroll!
        let strokeStart = CGPoint(x: 600, y: 300)
        let strokeTinyJitter = CGPoint(x: 600.6, y: 300.4) // < 1.5pt tap jitter suppressed
        let strokeMove = CGPoint(x: 640, y: 330)

        let downActions = engine.processStylus(
            sample: StylusSample(tipSwitch: true, barrelSwitch: false, eraser: false, invert: false, inRange: true, rawX: 14000, rawY: 7000, pressure: 0.7, timestamp: 1.20),
            screenPoint: strokeStart
        )
        XCTAssertEqual(downActions, [
            .tabletProximity(at: strokeStart, inRange: true, pointerType: .pen),
            .stylusDown(at: strokeStart, pressure: 0.7, tiltX: 0, tiltY: 0, pointerType: .pen, clickCount: 1)
        ])

        let jitterActions = engine.processStylus(
            sample: StylusSample(tipSwitch: true, barrelSwitch: false, eraser: false, invert: false, inRange: true, rawX: 14005, rawY: 7005, pressure: 0.7, timestamp: 1.21),
            screenPoint: strokeTinyJitter
        )
        XCTAssertTrue(jitterActions.isEmpty, "Sub-1.5pt micro-jitter on initial tap must not emit drag")

        let dragActions = engine.processStylus(
            sample: StylusSample(tipSwitch: true, barrelSwitch: false, eraser: false, invert: false, inRange: true, rawX: 15000, rawY: 7600, pressure: 0.8, timestamp: 1.24),
            screenPoint: strokeMove
        )
        XCTAssertEqual(dragActions, [
            .stylusDragged(to: strokeMove, pressure: 0.8, tiltX: 0, tiltY: 0, pointerType: .pen)
        ])

        // 3. Lift packet with zeroed rawX/rawY must release at strokeMove (not top-left origin!)
        let upActions = engine.processStylus(
            sample: StylusSample(tipSwitch: false, barrelSwitch: false, eraser: false, invert: false, inRange: false, rawX: 0, rawY: 0, pressure: 0, timestamp: 1.28),
            screenPoint: CGPoint(x: 1470, y: -124)
        )
        XCTAssertEqual(upActions, [
            .stylusUp(at: strokeMove, pointerType: .pen, clickCount: 1),
            .tabletProximity(at: strokeMove, inRange: false, pointerType: .pen)
        ])
    }
}

final class ArgumentParserTests: XCTestCase {

    func testDefaultsWhenEmpty() {
        guard case .run(let config) = ArgumentParser.parse([]) else {
            return XCTFail("expected .run")
        }
        XCTAssertEqual(config.displayIndex, 1)
        XCTAssertTrue(config.autoDetectM14tDisplay)
        XCTAssertEqual(config.displayResolutionPreset, .systemDefault)
        XCTAssertEqual(config.barrelButtonAction, .rightClick)
        XCTAssertEqual(config.secondaryBarrelButtonAction, .eraser)
        XCTAssertTrue(config.palmRejectionWhileStylusInRange)
        XCTAssertFalse(config.autoCalibrate)
        XCTAssertTrue(config.promptForAccessibility)
    }

    func testDisplayIndexAndModeParsed() {
        guard case .run(let config) = ArgumentParser.parse(["--display", "2", "--mode", "scroll"]) else {
            return XCTFail("expected .run")
        }
        XCTAssertEqual(config.displayIndex, 2)
        XCTAssertEqual(config.oneFingerMode, .scrollAndHoldToSelect)
    }

    func testResolutionAndSmartPencilButtonsParsed() {
        let args = [
            "--resolution", "1024x576-hidpi",
            "--barrel-button", "middle",
            "--top-button", "undo",
            "--no-palm-rejection"
        ]
        guard case .run(let config) = ArgumentParser.parse(args) else {
            return XCTFail("expected .run")
        }
        XCTAssertEqual(config.displayResolutionPreset, .hidpi1024x576)
        XCTAssertEqual(config.barrelButtonAction, .middleClick)
        XCTAssertEqual(config.secondaryBarrelButtonAction, .undo)
        XCTAssertFalse(config.palmRejectionWhileStylusInRange)
    }

    func testSetResolutionAndListModesCommands() {
        XCTAssertEqual(
            ArgumentParser.parse(["--set-resolution", "960x540-hidpi"]),
            .setResolution(.hidpi960x540)
        )
        XCTAssertEqual(
            ArgumentParser.parse(["--list-modes"]),
            .listModes
        )
        XCTAssertEqual(
            ArgumentParser.parse(["--check-permissions"]),
            .checkPermissions
        )
        XCTAssertEqual(
            ArgumentParser.parse(["--request-permissions"]),
            .requestPermissions
        )
    }

    func testManualCalibrationFlags() {
        let args = ["--x-min", "1", "--x-max", "12371", "--y-min", "1", "--y-max", "6959"]
        guard case .run(let config) = ArgumentParser.parse(args) else {
            return XCTFail("expected .run")
        }
        XCTAssertEqual(config.manualXMax, 12371)
        XCTAssertTrue(config.hasManualCalibration)
    }

    func testNoAccessibilityPromptParsed() {
        guard case .run(let config) = ArgumentParser.parse(["--no-accessibility-prompt"]) else {
            return XCTFail("expected .run")
        }
        XCTAssertFalse(config.promptForAccessibility)
    }

    func testAutoReturnCursorFlagsParsed() {
        guard case .run(let configEnabled) = ArgumentParser.parse(["--auto-return-cursor"]) else {
            return XCTFail("expected .run")
        }
        XCTAssertTrue(configEnabled.returnCursorToMainDisplay)

        guard case .run(let configDisabled) = ArgumentParser.parse(["--no-auto-return-cursor"]) else {
            return XCTFail("expected .run")
        }
        XCTAssertFalse(configDisabled.returnCursorToMainDisplay)
    }

    func testHelpRecognized() {
        guard case .help = ArgumentParser.parse(["--help"]) else {
            return XCTFail("expected .help")
        }
    }

    func testUnknownOptionIsError() {
        guard case .error = ArgumentParser.parse(["--nope"]) else {
            return XCTFail("expected .error")
        }
    }

    func testMissingDisplayValueIsError() {
        guard case .error = ArgumentParser.parse(["--display"]) else {
            return XCTFail("expected .error")
        }
    }
}

final class PreferencesStoreTests: XCTestCase {

    func testPreferencesRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent("config.json")
        let preferences = AppPreferences(
            displayIndex: 2,
            displayResolutionPreset: .hidpi1024x576,
            invertX: true,
            invertY: true,
            debugMode: true,
            dragThreshold: 3.5,
            runAtLogin: true,
            returnCursorToMainDisplay: true,
            oneFingerMode: .scrollAndHoldToSelect,
            barrelButtonAction: .rightClick,
            secondaryBarrelButtonAction: .undo,
            palmRejectionWhileStylusInRange: true,
            manualXMin: 1,
            manualXMax: 12371,
            manualYMin: 1,
            manualYMax: 6959
        )

        try PreferencesStore.save(preferences, to: url)

        XCTAssertEqual(PreferencesStore.load(from: url), preferences)
        XCTAssertTrue(PreferencesStore.reset(at: url))
        XCTAssertNil(PreferencesStore.load(from: url))
    }
}

final class ObservedRangeTests: XCTestCase {

    func testLearnsZeroValuedEdges() {
        var observed = ObservedRange()

        XCTAssertTrue(observed.update(x: 0, y: 0))
        XCTAssertNil(observed.snapshot())
        XCTAssertTrue(observed.update(x: 12000, y: 7000))

        XCTAssertEqual(
            observed.snapshot(),
            CalibrationData(xMin: 0, xMax: 12000, yMin: 0, yMax: 7000)
        )
    }
}

final class CursorAutoReturnTests: XCTestCase {

    func testSyntheticEventUserDataConstant() {
        XCTAssertEqual(MouseEmitter.syntheticEventUserData, 0x4D313454)
    }

    func testTouchConfigDefaultIsFalse() {
        let config = TouchConfig()
        XCTAssertFalse(config.returnCursorToMainDisplay)
    }

    func testAppPreferencesDefaultAndCustomValues() {
        let defaultPrefs = AppPreferences()
        XCTAssertFalse(defaultPrefs.returnCursorToMainDisplay)
        XCTAssertFalse(defaultPrefs.touchConfig.returnCursorToMainDisplay)

        let customPrefs = AppPreferences(returnCursorToMainDisplay: true)
        XCTAssertTrue(customPrefs.returnCursorToMainDisplay)
        XCTAssertTrue(customPrefs.touchConfig.returnCursorToMainDisplay)

        let converted = AppPreferences(touchConfig: customPrefs.touchConfig)
        XCTAssertTrue(converted.returnCursorToMainDisplay)
    }
}

final class InProcessDriverArchitectureTests: XCTestCase {

    /// Verifies that M14tTouchApp runs HIDTouchDriver in-process, checks TCC permissions directly
    /// on the app bundle (so macOS displays M14tTouch with its app icon), and uses SMAppService
    /// for login item management instead of installing an external LaunchAgent binary.
    func testSettingsAppRunsDriverInProcessAndUsesNativeTCC() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let settingsModelURL = repoRoot.appendingPathComponent("Sources/M14tTouchApp/SettingsModel.swift")
        let source = try String(contentsOf: settingsModelURL, encoding: .utf8)

        let codeLines = source
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        XCTAssertTrue(
            codeLines.contains("HIDTouchDriver("),
            "SettingsModel must instantiate HIDTouchDriver in-process."
        )
        XCTAssertTrue(
            codeLines.contains("AXIsProcessTrusted"),
            "SettingsModel must check Accessibility TCC directly on M14tTouch.app."
        )
        XCTAssertTrue(
            codeLines.contains("IOHIDCheckAccess") && codeLines.contains("IOHIDRequestAccess"),
            "SettingsModel must check and request Input Monitoring TCC directly on M14tTouch.app."
        )
        XCTAssertTrue(
            codeLines.contains("SMAppService.mainApp"),
            "SettingsModel must use SMAppService.mainApp for Run at Login."
        )
        XCTAssertFalse(
            codeLines.contains("LaunchAgentManager.install("),
            "SettingsModel must not install a LaunchAgent for an external m14ttouch binary."
        )
    }
}

final class DriverRestartRequirementTests: XCTestCase {

    func testIdenticalConfigsDoNotRequireRestart() {
        let a = TouchConfig()
        let b = TouchConfig()
        XCTAssertFalse(a.requiresRestart(comparedTo: b))
    }

    func testTransientFlagsDoNotTriggerRestart() {
        var a = TouchConfig()
        a.promptForAccessibility = true
        a.autoCalibrate = false

        var b = TouchConfig()
        b.promptForAccessibility = false
        b.autoCalibrate = true

        XCTAssertFalse(a.requiresRestart(comparedTo: b))
    }

    func testGestureAndStylusChangesRequireRestart() {
        let base = TouchConfig()

        var modifiedGesture = base
        modifiedGesture.tapToClick = !base.tapToClick
        XCTAssertTrue(base.requiresRestart(comparedTo: modifiedGesture))

        var modifiedMode = base
        modifiedMode.oneFingerMode = .scrollAndHoldToSelect
        XCTAssertTrue(base.requiresRestart(comparedTo: modifiedMode))

        var modifiedStylus = base
        modifiedStylus.barrelButtonAction = .undo
        XCTAssertTrue(base.requiresRestart(comparedTo: modifiedStylus))

        var modifiedScroll = base
        modifiedScroll.scrollSensitivity = 2.5
        XCTAssertTrue(base.requiresRestart(comparedTo: modifiedScroll))

        var modifiedDisplay = base
        modifiedDisplay.displayIndex = 3
        XCTAssertTrue(base.requiresRestart(comparedTo: modifiedDisplay))
    }

    func testAppPreferencesRequiresDriverRestart() {
        let defaultPrefs = AppPreferences()
        var modified = defaultPrefs
        modified.naturalScrolling.toggle()

        XCTAssertTrue(modified.requiresDriverRestart(comparedTo: defaultPrefs))
        XCTAssertTrue(modified.requiresDriverRestart(comparedTo: defaultPrefs.touchConfig))

        // Run at login change alone does not change TouchConfig
        var loginOnly = defaultPrefs
        loginOnly.runAtLogin.toggle()
        XCTAssertFalse(loginOnly.requiresDriverRestart(comparedTo: defaultPrefs))
    }

    func testDaemonStateActiveConfigRoundTrip() throws {
        let config = TouchConfig(
            displayIndex: 2,
            invertX: true,
            scrollSensitivity: 1.8,
            stylusEnabled: true
        )
        let state = DaemonState(
            pid: 12345,
            isAccessibilityTrusted: true,
            isInputMonitoringTrusted: true,
            binaryPath: "/path/to/m14ttouch",
            activeConfig: config
        )

        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(DaemonState.self, from: encoded)

        XCTAssertEqual(decoded.pid, 12345)
        XCTAssertTrue(decoded.isAccessibilityTrusted)
        XCTAssertEqual(decoded.activeConfig?.displayIndex, 2)
        XCTAssertEqual(decoded.activeConfig?.invertX, true)
        XCTAssertEqual(decoded.activeConfig?.scrollSensitivity, 1.8)
    }

    func testDaemonStateDecodesWithoutActiveConfigForBackwardCompatibility() throws {
        let legacyJSON = """
        {
            "pid": 54321,
            "isAccessibilityTrusted": true,
            "isInputMonitoringTrusted": true,
            "binaryPath": "/usr/local/bin/m14ttouch",
            "timestamp": 123456789.0
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(DaemonState.self, from: legacyJSON)
        XCTAssertEqual(decoded.pid, 54321)
        XCTAssertNil(decoded.activeConfig)
    }

    func testIdleCPUAndWindowServerGlitchRegressions() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        func stripComments(_ path: String) throws -> String {
            let url = repoRoot.appendingPathComponent(path)
            return try String(contentsOf: url, encoding: .utf8)
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
        }

        let glassTheme = try stripComments("Sources/M14tTouchApp/GlassTheme.swift")
        XCTAssertFalse(
            glassTheme.contains(".repeatForever"),
            "StatusDot must not run a 60fps .repeatForever animation inside Liquid Glass containers."
        )

        let settingsModel = try stripComments("Sources/M14tTouchApp/SettingsModel.swift")
        XCTAssertFalse(
            settingsModel.contains("Timer.scheduledTimer"),
            "SettingsModel must not run a redundant 3s background Timer polling TCC and dirtying @Published state."
        )

        let appSource = try stripComments("Sources/M14tTouchApp/M14tTouchApp.swift")
        XCTAssertTrue(
            appSource.contains("isSettingsWindowOpen"),
            "M14tTouchApp must unmount RootSplitView when the Settings window is closed in menu bar mode."
        )

        let driverSource = try stripComments("Sources/M14tTouch/HIDTouchDriver.swift")
        XCTAssertFalse(
            driverSource.contains("CFRunLoopAddSource(CFRunLoopGetMain(), source"),
            "Global cghidEventTap must run on a dedicated interactive RunLoop thread, not CFRunLoopGetMain()."
        )

        let s1 = DaemonState(
            pid: 1398,
            isAccessibilityTrusted: true,
            isInputMonitoringTrusted: true,
            binaryPath: "/Applications/M14tTouch.app/Contents/MacOS/M14tTouch",
            timestamp: 100,
            activeConfig: TouchConfig()
        )
        let s2 = DaemonState(
            pid: 1398,
            isAccessibilityTrusted: true,
            isInputMonitoringTrusted: true,
            binaryPath: "/Applications/M14tTouch.app/Contents/MacOS/M14tTouch",
            timestamp: 200,
            activeConfig: TouchConfig()
        )
        XCTAssertTrue(s1.hasSameRuntimeState(as: s2))

        let stylusOnlyMask = HIDTouchDriver.globalTapEventMask(
            stylusEnabled: true,
            returnCursorToMainDisplay: false
        )
        XCTAssertEqual(stylusOnlyMask & (1 << CGEventType.scrollWheel.rawValue), 0)

        let autoReturnMask = HIDTouchDriver.globalTapEventMask(
            stylusEnabled: true,
            returnCursorToMainDisplay: true
        )
        XCTAssertNotEqual(autoReturnMask & (1 << CGEventType.scrollWheel.rawValue), 0)

        let idleDriver = HIDTouchDriver(config: TouchConfig(promptForAccessibility: false))
        XCTAssertFalse(idleDriver.isHoldWatchdogActive)
        XCTAssertFalse(idleDriver.isPointerTapCurrentlyEnabled)
    }

    func testOnDemandPointerTapAndMotionLogGating() {
        let tabletMask = HIDTouchDriver.passiveTabletTapEventMask(stylusEnabled: true)
        XCTAssertNotEqual(tabletMask & (1 << CGEventType.tabletProximity.rawValue), 0)
        XCTAssertNotEqual(tabletMask & (1 << CGEventType.tabletPointer.rawValue), 0)
        XCTAssertEqual(tabletMask & (1 << CGEventType.mouseMoved.rawValue), 0)
        XCTAssertEqual(tabletMask & (1 << CGEventType.scrollWheel.rawValue), 0)
        XCTAssertEqual(HIDTouchDriver.passiveTabletTapEventMask(stylusEnabled: false), 0)

        let pointerMask = HIDTouchDriver.onDemandPointerTapEventMask(
            stylusEnabled: true,
            returnCursorToMainDisplay: true
        )
        XCTAssertNotEqual(pointerMask & (1 << CGEventType.mouseMoved.rawValue), 0)
        XCTAssertNotEqual(pointerMask & (1 << CGEventType.scrollWheel.rawValue), 0)
        XCTAssertEqual(pointerMask & (1 << CGEventType.tabletProximity.rawValue), 0)

        // Normal Mac mouse/trackpad usage: pointer tap MUST stay disabled (0% CPU at 1000Hz mouse rate)
        XCTAssertFalse(
            HIDTouchDriver.shouldEnablePointerTap(
                stylusEnabled: true,
                returnCursorToMainDisplay: true,
                isStylusInRange: false,
                timeSinceLastStylusPacket: 5.0,
                cursorMovedByTouchToExternal: false
            )
        )

        // Armed after finger/stylus touches external M14t display
        XCTAssertTrue(
            HIDTouchDriver.shouldEnablePointerTap(
                stylusEnabled: true,
                returnCursorToMainDisplay: true,
                isStylusInRange: false,
                timeSinceLastStylusPacket: 5.0,
                cursorMovedByTouchToExternal: true
            )
        )

        // Armed while Smart Pencil is hovering/writing or within 300ms post-proximity window
        XCTAssertTrue(
            HIDTouchDriver.shouldEnablePointerTap(
                stylusEnabled: true,
                returnCursorToMainDisplay: false,
                isStylusInRange: true,
                timeSinceLastStylusPacket: 0.01,
                cursorMovedByTouchToExternal: false
            )
        )
        XCTAssertTrue(
            HIDTouchDriver.shouldEnablePointerTap(
                stylusEnabled: true,
                returnCursorToMainDisplay: false,
                isStylusInRange: false,
                timeSinceLastStylusPacket: 0.15,
                cursorMovedByTouchToExternal: false
            )
        )
        XCTAssertFalse(
            HIDTouchDriver.shouldEnablePointerTap(
                stylusEnabled: true,
                returnCursorToMainDisplay: false,
                isStylusInRange: false,
                timeSinceLastStylusPacket: 0.35,
                cursorMovedByTouchToExternal: false
            )
        )

        // Per-frame gesture/stylus logs must be suppressed unless debugMode is enabled
        XCTAssertFalse(
            HIDTouchDriver.shouldLogGestureActions(
                [.scroll(at: .zero, deltaX: 1, deltaY: 2, phase: .changed)],
                debugMode: false
            )
        )
        XCTAssertFalse(
            HIDTouchDriver.shouldLogGestureActions(
                [.stylusDragged(to: .zero, pressure: 0.8, tiltX: 0, tiltY: 0, pointerType: .pen)],
                debugMode: false
            )
        )
        XCTAssertTrue(
            HIDTouchDriver.shouldLogGestureActions(
                [.scroll(at: .zero, deltaX: 1, deltaY: 2, phase: .changed)],
                debugMode: true
            )
        )
        XCTAssertFalse(
            HIDTouchDriver.shouldLogGestureActions([], debugMode: true)
        )

        // Disk logging callback (onLog) must emit 0 lines when debugMode is false
        var loggedWhenDebugOff: [String] = []
        let silentDriver = HIDTouchDriver(config: TouchConfig(debugMode: false, promptForAccessibility: false))
        silentDriver.onLog = { loggedWhenDebugOff.append($0) }
        silentDriver.setAutoCalibrate(true)
        XCTAssertTrue(loggedWhenDebugOff.isEmpty, "onLog must not write to disk when debugMode is false")

        var loggedWhenDebugOn: [String] = []
        let debugDriver = HIDTouchDriver(config: TouchConfig(debugMode: true, promptForAccessibility: false))
        debugDriver.onLog = { loggedWhenDebugOn.append($0) }
        debugDriver.setAutoCalibrate(true)
        XCTAssertFalse(loggedWhenDebugOn.isEmpty, "onLog must capture diagnostics when debugMode is true")
    }

    func testDisplayResolverUUIDPinningAndNoMainDisplayFallback() {
        let touchUUID = "11111111-1111-4111-8111-111111111111"
        let mainUUID = "22222222-2222-4222-8222-222222222222"

        let mainDisplay = DisplayInfo(
            index: 0,
            id: 1,
            uuid: mainUUID,
            name: "Built-in Display",
            bounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
            isMain: true
        )
        let m14tDisplay = DisplayInfo(
            index: 1,
            id: 2,
            uuid: touchUUID,
            name: "ThinkVision M14t",
            bounds: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
            isMain: false,
            isM14t: true
        )

        // 1. Initial resolution finds M14t
        let initial = DisplayResolver.resolve(
            forIndex: 1,
            uuid: nil,
            preferAutoDetectM14t: true,
            displays: [mainDisplay, m14tDisplay]
        )
        XCTAssertEqual(initial?.uuid, touchUUID)

        // 2. Rearranging / swapping main display + changing CGDirectDisplayID still tracks pinned UUID
        let movedM14t = DisplayInfo(
            index: 0,
            id: 99,
            uuid: touchUUID,
            name: "External Display",
            bounds: CGRect(x: -1600, y: -900, width: 1600, height: 900),
            isMain: true,
            isM14t: false
        )
        let movedMain = DisplayInfo(
            index: 1,
            id: 1,
            uuid: mainUUID,
            name: "Built-in Display",
            bounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
            isMain: false
        )
        let tracked = DisplayResolver.resolve(
            forIndex: 1,
            uuid: touchUUID,
            preferAutoDetectM14t: false,
            displays: [movedM14t, movedMain]
        )
        XCTAssertEqual(tracked, movedM14t)

        // 3. Disconnected target UUID returns nil instead of falling back to main display
        let disconnected = DisplayResolver.resolve(
            forIndex: 1,
            uuid: touchUUID,
            preferAutoDetectM14t: false,
            displays: [mainDisplay]
        )
        XCTAssertNil(disconnected)

        // 4. Out-of-range index returns nil instead of falling back to main display
        let outOfRange = DisplayResolver.resolve(
            forIndex: 1,
            uuid: nil,
            preferAutoDetectM14t: true,
            displays: [mainDisplay]
        )
        XCTAssertNil(outOfRange)
    }

    func testDisplayUUIDArgumentParsingAndConfigRestartDetection() {
        let uuid = "11111111-1111-4111-8111-111111111111"
        if case let .run(config) = ArgumentParser.parse(["--display-uuid", uuid.lowercased()]) {
            XCTAssertEqual(config.displayUUID, uuid)
        } else {
            XCTFail("Expected valid --display-uuid to parse")
        }

        if case .error = ArgumentParser.parse(["--display-uuid", "not-a-uuid"]) {
            // Expected
        } else {
            XCTFail("Expected invalid --display-uuid to return error")
        }

        let base = TouchConfig()
        var withUUID = base
        withUUID.displayUUID = uuid
        XCTAssertTrue(withUUID.requiresRestart(comparedTo: base))
    }

    func testGestureEngineResetReleasesHeldDragAndScrollIdempotently() {
        let engine = GestureEngine(config: TouchConfig(oneFingerMode: .selectAndDrag))
        let start = CGPoint(x: 200, y: 300)
        let moved = CGPoint(x: 260, y: 300)

        _ = engine.processFrame(contacts: [MappedContact(id: 1, point: start)], timestamp: 1.0)
        _ = engine.processFrame(contacts: [MappedContact(id: 1, point: moved)], timestamp: 1.05)

        let release = engine.reset()
        XCTAssertEqual(release, [.leftMouseUp(at: moved, clickCount: 1)])
        XCTAssertTrue(engine.reset().isEmpty, "reset() must be idempotent")
    }
}

