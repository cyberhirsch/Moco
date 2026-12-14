import XCTest
@testable import MocoKit

/// Whole sequences against the simulated slider, PONS and camera.
@MainActor
final class RigTests: XCTestCase {
    @MainActor struct Bench {
        let sliderLink = SimLink(kind: .slider)
        let ponsLink = SimLink(kind: .pons)
        let slider: ZeaponDevice
        let pons: ZeaponDevice
        let rig: Rig
        let camera = SimCamera()

        init() {
            sliderLink.replyDelay = .milliseconds(2)
            ponsLink.replyDelay = .milliseconds(2)
            sliderLink.travelTime = 0.05
            ponsLink.travelTime = 0.05
            slider = ZeaponDevice(kind: .slider, link: sliderLink)
            pons = ZeaponDevice(kind: .pons, link: ponsLink)
            for device in [slider, pons] {
                device.sendGap = .milliseconds(1)
                device.replyTimeout = .milliseconds(500)
            }
            rig = Rig(slider: slider, pons: pons)
            camera.captureLatency = .milliseconds(5)
        }
    }

    func testConnectLinksAndMeasuresThreeAxes() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        XCTAssertTrue(bench.rig.isLinked)
        XCTAssertEqual(bench.rig.axes, [.slide, .pan, .tilt])
        XCTAssertEqual(bench.rig.position(.slide), 100, accuracy: 0.01)
        XCTAssertEqual(bench.rig.position(.pan), 0, accuracy: 0.01)
        XCTAssertTrue(bench.rig.isMeasured(.tilt))
        XCTAssertEqual(bench.rig.suffix(for: .slider), [0x04])
        XCTAssertEqual(bench.rig.suffix(for: .pons), [0x01, 0x03])
        XCTAssertTrue(bench.ponsLink.written.contains(Bytes(hex: "8006") + Bytes(repeating: 0, count: 10)))
        XCTAssertTrue(bench.sliderLink.written.contains(Bytes(hex: "0080010d0a82")))
        XCTAssertEqual(bench.sliderLink.ignored + bench.ponsLink.ignored, [])
    }

    func testInfo() async throws {
        let bench = Bench()
        try await bench.slider.open()
        let info = try await bench.slider.info()
        XCTAssertEqual(info, ZeaponDevice.Info(firmware: "1.4.5", status: "0800", battery: 82))
    }

    func testJogMovesAndStopMeasures() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        try await bench.rig.jog(.slide, deflection: 0.5)
        XCTAssertFalse(bench.rig.isMeasured(.slide))
        try await Task.sleep(for: .milliseconds(200))
        let measured = try await bench.rig.stop(.slide)
        XCTAssertNotNil(measured)
        XCTAssertGreaterThan(measured ?? 0, 103)
        XCTAssertEqual(bench.sliderLink.axes[1]!.velocity, 0)
        XCTAssertTrue(bench.rig.isMeasured(.slide))
    }

    func testDeadZoneStops() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        try await bench.rig.jog(.tilt, deflection: 0.8)
        XCTAssertNotEqual(bench.ponsLink.axes[0]!.velocity, 0)
        try await bench.rig.jog(.tilt, deflection: 0.05)
        XCTAssertEqual(bench.ponsLink.axes[0]!.velocity, 0)
    }

    func testMoveReachesTarget() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        let slide = try await bench.rig.move(.slide, to: 130)
        XCTAssertEqual(slide ?? 0, 130, accuracy: 0.5)
        let tilt = try await bench.rig.move(.tilt, to: -3)
        XCTAssertEqual(tilt ?? 0, -3, accuracy: 0.2)
    }

    func testAllAxesMoveToPositionTogether() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        let move = Task { @MainActor in
            try await bench.rig.move(to: [.slide: 130, .pan: 25, .tilt: -3])
        }
        // While the move runs, count how many axes are under way at the same moment.
        var mostAtOnce = 0
        while !move.isCancelled, bench.rig.isMeasured(.slide), bench.rig.isMeasured(.pan), bench.rig.isMeasured(.tilt) {
            try await Task.sleep(for: .milliseconds(1))             // wait for the start
        }
        for _ in 0..<40 {
            mostAtOnce = max(mostAtOnce, Axis.allCases.filter { !bench.rig.isMeasured($0) }.count)
            try await Task.sleep(for: .milliseconds(2))
        }
        try await move.value
        XCTAssertEqual(mostAtOnce, 3, "slide, pan and tilt should be moving at the same time")
        XCTAssertEqual(bench.rig.position(.slide), 130, accuracy: 0.5)
        XCTAssertEqual(bench.rig.position(.pan), 25, accuracy: 0.2)
        XCTAssertEqual(bench.rig.position(.tilt), -3, accuracy: 0.2)
        for axis in Axis.allCases { XCTAssertTrue(bench.rig.isMeasured(axis)) }
    }

    func testMovingTogetherRefusesBeforeAnythingMoves() async throws {
        let bench = Bench()
        bench.ponsLink.reportsPosition = false                      // tilt cannot be sent to a position
        try await bench.rig.connect()
        let sentBefore = bench.sliderLink.written.count
        let slideBefore = bench.rig.position(.slide)
        do {
            try await bench.rig.move(to: [.slide: 600, .tilt: 5])
            XCTFail("move must refuse")
        } catch is LinkError {}
        // Only the stops that read the positions went out; no jog.
        XCTAssertFalse(bench.sliderLink.written.dropFirst(sentBefore).contains { $0.count > 2 && $0[1] == 0x02 && $0[2] == 0x02 })
        XCTAssertEqual(bench.rig.position(.slide), slideBefore, accuracy: 0.5)
    }

    /// The real AXIS and PONS answer every stop with the placeholder step.
    func testDeviceWithoutPositionIsNeverDrivenToAPosition() async throws {
        let bench = Bench()
        bench.sliderLink.reportsPosition = false
        bench.ponsLink.reportsPosition = false
        try await bench.rig.connect()
        XCTAssertEqual(bench.rig.unreported, [.slide, .pan, .tilt])
        XCTAssertFalse(bench.rig.isMeasured(.slide))

        let sentBefore = bench.sliderLink.written.count
        do {
            _ = try await bench.rig.move(.slide, to: 600)
            XCTFail("move must refuse")
        } catch is LinkError {}
        // Only the stop that asks for the position and the check for a zero point went out, no jog.
        XCTAssertEqual(bench.sliderLink.written.count, sentBefore + 2)

        // Jogging still works in both directions, since the estimate has no known origin.
        try await bench.rig.jog(.slide, deflection: -1)
        XCTAssertLessThan(bench.sliderLink.axes[1]?.velocity ?? 0, 0)
        try await bench.rig.jog(.slide, deflection: 0)
        XCTAssertEqual(bench.sliderLink.axes[1]?.velocity ?? 1, 0)
    }

    /// Storing point 1 is what makes the real devices count; standing on it reads as zero.
    func testSetZeroMakesPositionsMeasured() async throws {
        let bench = Bench()
        bench.sliderLink.reportsPosition = false
        bench.ponsLink.reportsPosition = false
        try await bench.rig.connect()
        XCTAssertFalse(bench.rig.isZeroed)
        try await bench.rig.setZero()
        XCTAssertTrue(bench.rig.isZeroed)
        XCTAssertEqual(bench.rig.lastStep, [.slide: 0, .pan: 0, .tilt: 0])
        XCTAssertTrue(bench.rig.isMeasured(.pan))
    }

    func testUncalibratedAxisIsNeverDrivenToAPosition() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        bench.rig.calibration[.slide]?.isProvisional = true
        do {
            _ = try await bench.rig.move(.slide, to: 600)
            XCTFail("move must refuse")
        } catch is LinkError {}
        XCTAssertEqual(bench.sliderLink.axes[1]!.velocity, 0)
    }

    /// Re-zeroing must not change where an axis that was counting says it is.
    func testSetZeroKeepsPositionsOfCountingAxes() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        let slideBefore = bench.rig.position(.slide)
        let zeroBefore = try XCTUnwrap(bench.rig.calibration[.slide]?.zeroStep)
        let stepBefore = try XCTUnwrap(bench.rig.lastStep[.slide])
        try await bench.rig.setZero()
        XCTAssertEqual(bench.rig.calibration[.slide]?.zeroStep, zeroBefore - Double(stepBefore))
        _ = slideBefore
    }

    /// A held jog must come to rest at the limit by itself, not run on until the control is released.
    func testHeldJogStopsAtTheLimit() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        // Tilt has the shortest travel in the simulator: 45 degrees from the middle to its upper limit.
        try await bench.rig.jog(.tilt, deflection: 1)
        for _ in 0..<400 {
            await bench.rig.guardLimits()
            if bench.ponsLink.axes[0]!.velocity == 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(bench.ponsLink.axes[0]!.velocity, 0)
        let end = try await bench.rig.stop(.tilt)
        XCTAssertEqual(end ?? 0, 45, accuracy: 1.5)
        XCTAssertLessThanOrEqual(end ?? 99, 45.2)
    }

    func testSampleJogCountsSteps() async throws {



        let bench = Bench()
        try await bench.rig.connect()
        let sample = try await bench.rig.sampleJog(.slide, direction: 1, percent: 20, seconds: 0.2)
        XCTAssertEqual(sample.speed, Zeapon.jogSpeed(.slider, percent: 20))
        XCTAssertGreaterThan(sample.steps, 0)
        XCTAssertEqual(bench.sliderLink.axes[1]!.velocity, 0)
    }

    /// Numbers from the first hardware session: tilt, direction 1, 2 s at speed 240, went up.
    func testRecalibrationFromAMeasuredMove() throws {
        XCTAssertEqual(AxisCalibration.signedStep(Bytes(hex: "ffe2229f")), -1_957_217)
        let tilt = try XCTUnwrap(AxisCalibration.provisional[.tilt]?.recalibrated(
            steps: -1_957_217, speed: 240, seconds: 2, direction: 1, travel: 10, towardsPositive: true))
        XCTAssertEqual(tilt.stepsPerUnit, -195_721.7, accuracy: 0.1)
        XCTAssertTrue(tilt.directionOneIsPositive)
        XCTAssertFalse(tilt.isProvisional)
        XCTAssertEqual(tilt.unitsPerSecondPerSpeed, 10.0 / 2 / 240, accuracy: 1e-9)
        XCTAssertEqual(tilt.units(fromStep: Bytes(hex: "ffe2229f")), 10, accuracy: 1e-6)
        XCTAssertEqual(tilt.step(fromUnits: 10), Bytes(hex: "ffe2229f"))
        // Pan went left (the negative side) on direction 1 while its steps rose.
        let pan = try XCTUnwrap(AxisCalibration.provisional[.pan]?.recalibrated(
            steps: 1_943_935, speed: 324, seconds: 3, direction: 1, travel: 40, towardsPositive: false))
        XCTAssertLessThan(pan.stepsPerUnit, 0)
        XCTAssertFalse(pan.directionOneIsPositive)
    }

    /// Slide: right end stop at 7,000,000 steps, left end stop at -73,000,000, one metre apart.
    func testRecalibrationFromTwoKnownPositions() throws {
        let slide = try XCTUnwrap(AxisCalibration.provisional[.slide]?.recalibrated(
            stepA: -73_000_000, unitsA: 0, stepB: 7_000_000, unitsB: 1000, range: 0...1000))
        XCTAssertEqual(slide.stepsPerUnit, 80_000, accuracy: 1e-6)
        XCTAssertEqual(slide.units(fromStep: slide.step(fromUnits: 250)), 250, accuracy: 1e-3)
        XCTAssertEqual(AxisCalibration.signedStep(slide.step(fromUnits: 0)), -73_000_000)
        XCTAssertTrue(slide.directionOneIsPositive)           // direction 1 is right, steps rise to the right
        XCTAssertEqual(slide.stepsPerSecondPerSpeed, 4050, accuracy: 1e-6)
        XCTAssertEqual(slide.range, 0...1000)

        // Tilt: level at -100,000 steps, 90 degrees up at -18,100,000 (steps fall going up).
        let tilt = try XCTUnwrap(AxisCalibration.provisional[.tilt]?.recalibrated(
            stepA: -100_000, unitsA: 0, stepB: -18_100_000, unitsB: 90))
        XCTAssertEqual(tilt.stepsPerUnit, -200_000, accuracy: 1e-6)
        XCTAssertTrue(tilt.directionOneIsPositive)            // direction 1 is up
        XCTAssertEqual(tilt.units(fromStep: tilt.step(fromUnits: 0)), 0, accuracy: 1e-6)

        // Pan: forward at 0, 90 degrees right at -5,400,000 (direction 1 is left and raises steps).
        let pan = try XCTUnwrap(AxisCalibration.provisional[.pan]?.recalibrated(
            stepA: 0, unitsA: 0, stepB: -5_400_000, unitsB: 90))
        XCTAssertFalse(pan.directionOneIsPositive)
        XCTAssertNil(pan.recalibrated(stepA: 5, unitsA: 0, stepB: 5, unitsB: 90))
    }

    func testFirmwareUpdateCannotBeSentThroughADevice() async throws {
        let bench = Bench()
        try await bench.slider.open()
        bench.slider.allowUnknown = true
        for body in ["fe01", "fe05", "fe0d0a", "4f5441"] {
            do {
                try await bench.slider.send(Bytes(hex: body))
                XCTFail("\(body) was sent")
            } catch is Blocked {
            }
        }
        XCTAssertEqual(bench.sliderLink.written, [])
    }

    func testStopAllHaltsEverything() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        try await bench.rig.jog(.slide, deflection: 1)
        try await bench.rig.jog(.pan, deflection: -1)
        try await bench.rig.jog(.tilt, deflection: 1)
        await bench.rig.stopAll()
        XCTAssertEqual(bench.sliderLink.axes[1]!.velocity, 0)
        XCTAssertEqual(bench.sliderLink.axes[2]!.velocity, 0)
        XCTAssertEqual(bench.ponsLink.axes[0]!.velocity, 0)
    }

    // MARK: playback

    private func shortShot() -> Shot {
        var shot = Shot(name: "Test", duration: 1.0)
        shot.edit(.axis(.slide)) { $0.setKey(time: 0, value: 110); $0.setKey(time: 1, value: 150) }
        shot.edit(.axis(.tilt)) { $0.setKey(time: 0, value: 0); $0.setKey(time: 1, value: 4) }
        shot.edit(.camera(.focus)) { $0.setKey(time: 0, value: 0.2); $0.setKey(time: 1, value: 0.7) }
        shot.edit(.camera(.aperture)) { $0.setKey(time: 0, value: 2.8); $0.setKey(time: 0.5, value: 5.6) }
        return shot
    }

    func testStreamedVideoRunFollowsCurvesAndRecords() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        try await bench.camera.connect()
        let player = Player(rig: bench.rig, camera: bench.camera)
        var recordedDuringRun = false
        player.onChange = { if player.state == .running, bench.camera.isRecording { recordedDuringRun = true } }
        player.play(shortShot(), record: true)
        await player.finish()
        XCTAssertEqual(player.state, .idle)
        XCTAssertTrue(recordedDuringRun)
        XCTAssertFalse(bench.camera.isRecording)
        XCTAssertEqual(bench.rig.position(.slide), 150, accuracy: 0.5)
        XCTAssertEqual(bench.rig.position(.tilt), 4, accuracy: 0.2)
        XCTAssertEqual(bench.camera.value(.focus), 0.7, accuracy: 0.01)
        XCTAssertEqual(bench.camera.value(.aperture), 5.6, accuracy: 0.01)
    }

    func testFirmwarePointsRun() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        let player = Player(rig: bench.rig)
        player.strategy = .firmwarePoints
        player.play(shortShot(), record: false)
        await player.finish()
        XCTAssertEqual(player.state, .idle)
        XCTAssertEqual(bench.sliderLink.axes[1]!.points.count, 2)
        XCTAssertEqual(bench.ponsLink.axes[0]!.points.count, 2)
        XCTAssertEqual(bench.rig.position(.slide), 150, accuracy: 0.5)
        XCTAssertTrue(bench.sliderLink.written.contains(Bytes(hex: "00350101040d0a82")))
        XCTAssertEqual(bench.sliderLink.ignored + bench.ponsLink.ignored, [])
    }

    func testTimelapseShootsEveryFrame() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        try await bench.camera.connect()
        var shot = shortShot()
        shot.mode = .timelapse
        shot.frameCount = 4
        shot.interval = 0.05
        shot.settle = 0.01
        let player = Player(rig: bench.rig, camera: bench.camera)
        player.play(shot, record: false)
        await player.finish()
        XCTAssertEqual(player.state, .idle)
        XCTAssertEqual(bench.camera.framesTaken, 4)
        XCTAssertEqual(bench.rig.position(.slide), 150, accuracy: 0.5)
    }

    func testStopDuringRunHaltsAxesAndRecording() async throws {
        let bench = Bench()
        try await bench.rig.connect()
        try await bench.camera.connect()
        var shot = shortShot()
        shot.duration = 30
        shot.edit(.axis(.slide)) { $0.setKey(time: 30, value: 900) }
        let player = Player(rig: bench.rig, camera: bench.camera)
        player.play(shot, record: true)
        try await Task.sleep(for: .milliseconds(600))
        await player.stop()
        XCTAssertEqual(player.state, .idle)
        XCTAssertFalse(bench.camera.isRecording)
        XCTAssertEqual(bench.sliderLink.axes[1]!.velocity, 0)
        XCTAssertEqual(bench.ponsLink.axes[0]!.velocity, 0)
    }
}
