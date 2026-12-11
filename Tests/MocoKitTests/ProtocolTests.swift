import XCTest
@testable import MocoKit

/// Same byte strings as probe/tests/test_proto.py and the worked examples in docs/PROTOCOL.md.
final class FrameTests: XCTestCase {
    func testSliderExamples() throws {
        let step = Bytes(hex: "a1b2c3d4")
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 0, body: Body.firmware), Bytes(hex: "00fe040d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 1, body: Body.jog(direction: 1, speed: Zeapon.jogSpeed(.slider, percent: 50))),
                       Bytes(hex: "01020100021c0d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 2, body: Body.jog(direction: 2, speed: Zeapon.jogSpeed(.slider, percent: 100))),
                       Bytes(hex: "0202020004380d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 1, body: Body.stop()), Bytes(hex: "0102010000000d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 1, body: Body.createPoint(index: 0, step: step)),
                       Bytes(hex: "01100032a1b2c3d4640d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 2, body: Body.createPoint(index: 1, step: step)),
                       Bytes(hex: "02111032a1b2c3d4640d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 1, body: Body.pointSpeed(percent: 50)), Bytes(hex: "01010102580d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 0, body: Body.playTime(suffix: [0x03])), Bytes(hex: "003007030d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 0, body: Body.backToStart(suffix: [0x03])), Bytes(hex: "00350400030d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 0, body: Body.run(suffix: [0x03], video: true, action: .start)),
                       Bytes(hex: "00350201030d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 0, body: Body.run(suffix: [0x03], video: false, action: .loop)),
                       Bytes(hex: "00350105030d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 0, body: Body.cleanPoints), Bytes(hex: "000000000d0a82"))
        XCTAssertEqual(try Zeapon.frame(.slider, addr: 0, body: Body.gotoPoint(1, 2)), Bytes(hex: "000001020d0a82"))
    }

    func testJogSpeeds() {
        XCTAssertEqual(Zeapon.jogSpeed(.slider, percent: 1), 12)
        XCTAssertEqual(Zeapon.jogSpeed(.pons, percent: 100), 1200)
    }

    func testPonsFramesAre12BytesWithoutAddr() throws {
        let pad = { (n: Int) in Bytes(repeating: 0, count: n) }
        XCTAssertEqual(try Zeapon.frame(.pons, body: Body.status), Bytes(hex: "0800") + pad(10))
        XCTAssertEqual(try Zeapon.frame(.pons, body: Body.jog(direction: 1, speed: 60)), Bytes(hex: "020100003c") + pad(7))
        XCTAssertEqual(try Zeapon.frame(.pons, body: Body.backToStart(suffix: [0x01, 0x03])), Bytes(hex: "3504000103") + pad(7))
        XCTAssertEqual(try Zeapon.frame(.pons, body: Body.mapPoint(axisCode: 1, index: 0, step: Bytes(hex: "01020304"))).count, 12)
        XCTAssertThrowsError(try Zeapon.frame(.pons, body: pad(13)))
    }

    func testMappingExample() {
        XCTAssertEqual(Body.mapPoint(axisCode: 4, index: 0, step: Bytes(hex: "0a0b0c0d")), Bytes(hex: "3001400004b00a0b0c0d"))
        XCTAssertEqual(Body.mapPoint(axisCode: 3, index: 1, step: Bytes(hex: "0a0b0c0d")), Bytes(hex: "3001311004b00a0b0c0d"))
    }

    func testKindFromName() {
        XCTAssertEqual(Zeapon.kind(fromName: "ZP-AXIS Slider-AP"), .slider)
        XCTAssertEqual(Zeapon.kind(fromName: " PONS Pan "), .pons)
        XCTAssertNil(Zeapon.kind(fromName: "ZP-Micro3 Module"))
        XCTAssertNil(Zeapon.kind(fromName: nil))
    }
}

final class ParserTests: XCTestCase {
    func testSliderSplitAndJoinedNotifications() {
        var parser = SliderParser()
        XCTAssertEqual(parser.feed(Bytes(hex: "0103000100")), [])
        XCTAssertEqual(parser.feed(Bytes(hex: "000d0a8200fd02550d0a82")),
                       [Frame(addr: 1, body: Bytes(hex: "0300010000")), Frame(addr: 0, body: Bytes(hex: "fd0255"))])
    }

    func testPonsBlocksAreTrimmed() {
        var parser = PonsParser()
        let data = Bytes(hex: "0800") + Bytes(repeating: 0, count: 10) + Bytes(hex: "0200010203") + Bytes(repeating: 0, count: 7)
        XCTAssertEqual(parser.feed(data), [Frame(addr: nil, body: Bytes(hex: "0800")), Frame(addr: nil, body: Bytes(hex: "0200010203"))])
    }
}

final class SafetyGuardTests: XCTestCase {
    private func check(_ kind: DeviceKind, _ wire: Bytes, allowUnknown: Bool = false) throws {
        try SafetyGuard.check(kind, wire: wire, maxSpeed: Zeapon.jogSpeed(kind, percent: 30), allowUnknown: allowUnknown)
    }

    func testFirmwareUpdateIsNeverSent() throws {
        for body in ["fe01", "fe05", "fe0d0a", "4f5441", "4f5442"] {
            for allowUnknown in [false, true] {
                XCTAssertThrowsError(try check(.slider, Zeapon.frame(.slider, addr: 0, body: Bytes(hex: body)), allowUnknown: allowUnknown))
                XCTAssertThrowsError(try check(.pons, Zeapon.frame(.pons, body: Bytes(hex: body)), allowUnknown: allowUnknown))
            }
        }
        XCTAssertThrowsError(try check(.slider, Bytes(hex: "0d0a800001aabbcc"), allowUnknown: true))   // raw data block
        XCTAssertThrowsError(try check(.slider, Bytes(hex: "4f54410d0a82"), allowUnknown: true))
    }

    func testSpeedLimitAndUnknowns() throws {
        XCTAssertNoThrow(try check(.slider, Zeapon.frame(.slider, addr: 1, body: Body.jog(direction: 1, speed: Zeapon.jogSpeed(.slider, percent: 30)))))
        XCTAssertThrowsError(try check(.slider, Zeapon.frame(.slider, addr: 1, body: Body.jog(direction: 1, speed: Zeapon.jogSpeed(.slider, percent: 30) + 12))))
        XCTAssertThrowsError(try check(.slider, Zeapon.frame(.slider, addr: 0, body: [0xff])))
        XCTAssertThrowsError(try check(.slider, Zeapon.frame(.slider, addr: 0, body: Bytes(hex: "fe06"))))
        XCTAssertNoThrow(try check(.slider, Zeapon.frame(.slider, addr: 0, body: Bytes(hex: "fe06")), allowUnknown: true))
    }

    func testEveryAppCommandPasses() throws {
        let step = Bytes(hex: "00010203")
        let bodies: [Bytes] = [
            Body.firmware, Body.status, Body.speedLevel, Body.batterySlider, Body.batteryPons,
            Body.panDirection, Body.announceAxisToHead, Body.announcePonsToSlider,
            try Body.stop(), try Body.createPoint(index: 5, step: step), Body.readPoint(index: 5),
            Body.pointSpeed(percent: 100), Body.mapPoint(axisCode: 4, index: 5, step: step),
            Body.mapSpeed(axisCode: 1, percent: 50), Body.playTime(suffix: [0x04]),
            Body.backToStart(suffix: [0x04]), Body.run(suffix: [0x04], video: true, action: .stop),
            Body.run(suffix: [0x04], video: false, action: .loop), Body.cleanPoints, Body.gotoPoint(2, 1),
        ]
        for body in bodies {
            XCTAssertNoThrow(try check(.slider, Zeapon.frame(.slider, addr: 0, body: body)), body.hex)
            XCTAssertNoThrow(try check(.pons, Zeapon.frame(.pons, body: body)), body.hex)
        }
    }
}
