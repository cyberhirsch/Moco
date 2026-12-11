import XCTest
@testable import MocoKit

final class ShotTests: XCTestCase {
    func testInterpolation() {
        var track = Track(target: .axis(.slide))
        track.setKey(time: 0, value: 0, interpolation: .linear)
        track.setKey(time: 10, value: 100, interpolation: .linear)
        XCTAssertEqual(track.value(at: -1), 0)
        XCTAssertEqual(track.value(at: 2.5) ?? 0, 25, accuracy: 1e-9)
        XCTAssertEqual(track.value(at: 99), 100)
        XCTAssertEqual(track.rate(at: 5), 10, accuracy: 1e-6)

        var eased = Track(target: .axis(.pan))
        eased.setKey(time: 0, value: 0)
        eased.setKey(time: 10, value: 100)
        XCTAssertEqual(eased.value(at: 5) ?? 0, 50, accuracy: 1e-9)
        XCTAssertLessThan(eased.value(at: 1) ?? 0, 10)
        XCTAssertEqual(eased.rate(at: 0.0), 0, accuracy: 0.1)
    }

    func testBezierWithFlatHandlesMatchesEndpointsAndStaysMonotonic() {
        var track = Track(target: .axis(.slide))
        let a = track.setKey(time: 0, value: 0, interpolation: .bezier)
        let b = track.setKey(time: 4, value: 40, interpolation: .bezier)
        track.update(a) { $0.outgoing = .init(dt: 2, dv: 0) }
        track.update(b) { $0.incoming = .init(dt: -2, dv: 0) }
        XCTAssertEqual(track.value(at: 0) ?? -1, 0, accuracy: 1e-6)
        XCTAssertEqual(track.value(at: 4) ?? -1, 40, accuracy: 1e-6)
        XCTAssertEqual(track.value(at: 2) ?? -1, 20, accuracy: 1e-3)
        var last = -1.0
        for i in 0...40 {
            let v = track.value(at: Double(i) / 10) ?? 0
            XCTAssertGreaterThanOrEqual(v, last)
            last = v
        }
    }

    func testSteppedTracksHold() {
        var track = Track(target: .camera(.aperture))
        track.setKey(time: 0, value: 2.8)
        track.setKey(time: 8, value: 5.6)
        XCTAssertEqual(track.value(at: 7.99), 2.8)
        XCTAssertEqual(track.value(at: 8), 5.6)
    }

    func testEditingKeepsOrderAndNeighbours() {
        var track = Track(target: .axis(.tilt))
        let first = track.setKey(time: 0, value: 0)
        let middle = track.setKey(time: 5, value: 1)
        track.setKey(time: 10, value: 2)
        track.moveKey(middle, time: 50, value: 7)
        XCTAssertEqual(track.keyframes.map { $0.time }, [0, 9.99, 10])
        XCTAssertEqual(track.keyframes[1].value, 7)
        XCTAssertEqual(track.setKey(time: 0.01, value: 3), first)       // same keyframe, new value
        XCTAssertEqual(track.keyframes.count, 3)
        track.removeKey(middle)
        XCTAssertEqual(track.keyframes.count, 2)
    }

    func testDocumentRoundTrip() throws {
        let shot = Shot.demo
        let data = try shot.encoded()
        XCTAssertEqual(try Shot.decoded(from: data), shot)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"camera.focus\""))
    }

    func testEmptyTracksAreDropped() {
        var shot = Shot()
        var id: Keyframe.ID?
        shot.edit(.camera(.iso)) { id = $0.setKey(time: 1, value: 800) }
        XCTAssertEqual(shot.tracks.count, 1)
        shot.edit(.camera(.iso)) { $0.removeKey(id!) }
        XCTAssertEqual(shot.tracks.count, 0)
    }

    func testNearestStop() {
        let capability = SettingCapability(values: CameraSetting.aperture.standardValues, range: CameraSetting.aperture.standardRange)
        XCTAssertEqual(capability.nearest(2.9), 2.8)
        XCTAssertEqual(capability.nearest(3.0), 3.2)          // nearest in stops, not in f-numbers
        XCTAssertEqual(capability.nearest(99), 22)
        XCTAssertEqual(CameraSetting.shutter.format(1.0 / 50), "1/50")
        XCTAssertEqual(CameraSetting.whiteBalance.format(5630), "5600 K")
    }
}
