import Foundation

public enum Axis: String, CaseIterable, Codable, Sendable, Identifiable {
    case slide, pan, tilt

    public var id: String { rawValue }
    public var unit: String { self == .slide ? "mm" : "°" }
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    /// Axis code used in linked-mode commands: 1 slide, 3 pan, 4 tilt.
    var code: Int { self == .slide ? 1 : (self == .pan ? 3 : 4) }
    /// With a single-axis PONS: slide and pan live on the slider, tilt on the PONS.
    var device: DeviceKind { self == .tilt ? .pons : .slider }
    var addr: UInt8 { self == .slide ? 1 : (self == .pan ? 2 : 0) }
}

/// Everything about one axis that only a measurement on the real device can settle.
public struct AxisCalibration: Codable, Equatable, Sendable {
    /// GAP(units): steps per mm (slide) or per degree (pan, tilt).
    public var stepsPerUnit: Double
    /// Step value shown as 0 mm / 0°.
    public var zeroStep: Double
    /// GAP(limits): travel limits in mm or degrees.
    public var range: ClosedRange<Double>
    /// GAP(direction): true when direction 1 increases the position.
    public var directionOneIsPositive: Bool
    /// GAP(speed-unit): mm/s or °/s for a speed value of 1.
    public var unitsPerSecondPerSpeed: Double

    public init(stepsPerUnit: Double, zeroStep: Double, range: ClosedRange<Double>,
                directionOneIsPositive: Bool = true, unitsPerSecondPerSpeed: Double) {
        self.stepsPerUnit = stepsPerUnit
        self.zeroStep = zeroStep
        self.range = range
        self.directionOneIsPositive = directionOneIsPositive
        self.unitsPerSecondPerSpeed = unitsPerSecondPerSpeed
    }

    /// Placeholder values that match the simulator. Replace with measured ones.
    public static let simulated: [Axis: AxisCalibration] = [
        .slide: AxisCalibration(stepsPerUnit: 1000, zeroStep: 0, range: 0...1200, unitsPerSecondPerSpeed: 0.1),
        .pan: AxisCalibration(stepsPerUnit: 100, zeroStep: 1_000_000, range: -180...180, unitsPerSecondPerSpeed: 0.03),
        .tilt: AxisCalibration(stepsPerUnit: 100, zeroStep: 1_000_000, range: -45...45, unitsPerSecondPerSpeed: 0.03),
    ]

    /// GAP(step-order): positions are read as unsigned big-endian.
    public func units(fromStep step: Bytes) -> Double {
        let raw = Double(step.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        return (raw - zeroStep) / stepsPerUnit
    }

    public func step(fromUnits units: Double) -> Bytes {
        be32(UInt32(max(0, (units * stepsPerUnit + zeroStep).rounded())))
    }

    /// Largest speed in mm/s or °/s on this axis.
    public func maxRate(_ kind: DeviceKind) -> Double {
        Double(Zeapon.jogSpeed(kind, percent: 100)) * unitsPerSecondPerSpeed
    }
}

/// Slider and PONS together as three axes in real units.
@MainActor
public final class Rig {
    public let slider: ZeaponDevice?
    public let pons: ZeaponDevice?
    public var calibration: [Axis: AxisCalibration]
    public private(set) var isLinked = false

    private struct Motion {
        var position: Double        // at `since`
        var rate: Double = 0        // units per second, signed
        var since: TimeInterval
        var measured = false
        var speedValue = 0
    }
    private var motion: [Axis: Motion] = [:]
    /// What the AXIS (fw 1.4.4) and PONS (fw 1.6.3) send in every position field, before and after
    /// any move: a constant, not a position. Measured with the probe on 2026-12-14.
    public static let placeholderStep: Bytes = [0x00, 0x00, 0x00, 0x0f]
    /// Axes whose device answered a stop with the placeholder: their position is only ever an estimate.
    public private(set) var unreported: Set<Axis> = []
    private let now: () -> TimeInterval

    public init(slider: ZeaponDevice?, pons: ZeaponDevice?,
                calibration: [Axis: AxisCalibration] = AxisCalibration.simulated,
                now: @escaping () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }) {
        self.slider = slider
        self.pons = pons
        self.calibration = calibration
        self.now = now
    }

    public var devices: [ZeaponDevice] { [slider, pons].compactMap { $0 } }

    /// Axes that have a connected device behind them.
    public var axes: [Axis] { Axis.allCases.filter { device(for: $0)?.isOpen == true } }

    public func device(for axis: Axis) -> ZeaponDevice? {
        axis.device == .slider ? slider : pons
    }

    /// Suffix of linkage commands: the OTHER device's axis codes; 03 when a device is alone.
    public func suffix(for kind: DeviceKind) -> Bytes {
        guard slider?.isOpen == true, pons?.isOpen == true else { return [0x03] }
        return kind == .slider ? [0x04] : [0x01, 0x03]
    }

    // MARK: connect

    public func connect() async throws {
        for device in devices where !device.isOpen {
            try await device.open()
        }
        if slider?.isOpen == true, pons?.isOpen == true {
            try await link()
        }
        try await measureAll()
    }

    public func disconnect() async {
        for device in devices { await device.close() }
        isLinked = false
    }

    /// Handshake between slider and PONS, in the order the vendor app uses.
    /// GAP(link-handshake): replies and necessity are unconfirmed.
    public func link() async throws {
        guard let slider, let pons else { return }
        _ = try await slider.ask(Body.status, expect: ["08"])
        _ = try await pons.ask(Body.status, expect: ["08"])
        _ = try await pons.ask(Body.panDirection, expect: ["400402"])
        let head = try await pons.ask(Body.announceAxisToHead, expect: ["800"])
        let base = try await slider.ask(Body.announcePonsToSlider, expect: ["800"])
        isLinked = head != nil && base != nil
    }

    // MARK: position

    /// Position in mm or degrees. Measured after a stop, estimated while moving.
    public func position(_ axis: Axis) -> Double {
        guard let m = motion[axis], let cal = calibration[axis] else { return 0 }
        let estimate = m.position + m.rate * (now() - m.since)
        return min(max(estimate, cal.range.lowerBound), cal.range.upperBound)
    }

    /// False while the value is an estimate. GAP(position-feedback).
    public func isMeasured(_ axis: Axis) -> Bool {
        guard let m = motion[axis] else { return false }
        return m.measured && m.rate == 0
    }

    public func measureAll() async throws {
        for axis in axes { try await stop(axis) }
    }

    // MARK: motion

    /// Jog at a rate in mm/s or °/s, signed. Rates too small for the device stop the axis.
    public func drive(_ axis: Axis, rate: Double) async throws {
        guard let device = device(for: axis), device.isOpen, let cal = calibration[axis] else { return }
        var wanted = rate
        let here = position(axis)
        // Never push against a limit. Without a reported position the estimate has no known origin,
        // so it cannot tell where the limits are and must not block a jog.
        if !unreported.contains(axis),
           (here <= cal.range.lowerBound && wanted < 0) || (here >= cal.range.upperBound && wanted > 0) {
            wanted = 0
        }
        let speed = min(Int((abs(wanted) / cal.unitsPerSecondPerSpeed).rounded()),
                        Zeapon.jogSpeed(device.kind, percent: device.maxJogPercent))
        if speed < 1 {
            if motion[axis]?.rate != 0 { try await stop(axis) }
            return
        }
        let positive = wanted > 0
        let direction = positive == cal.directionOneIsPositive ? 1 : 2
        if let m = motion[axis], m.speedValue == speed, (m.rate > 0) == positive, m.rate != 0 { return }
        // GAP(jog-keepalive): the jog is sent once per speed change and assumed to keep running.
        let actual = Double(speed) * cal.unitsPerSecondPerSpeed * (positive ? 1 : -1)
        motion[axis] = Motion(position: here, rate: actual, since: now(), measured: false, speedValue: speed)
        try await device.jog(addr: axis.addr, direction: direction, speed: speed)
    }

    /// Jog from a control deflection of -1...1. Inside the dead zone the axis stops.
    public func jog(_ axis: Axis, deflection: Double, deadZone: Double = 0.1) async throws {
        guard let device = device(for: axis), let cal = calibration[axis] else { return }
        if abs(deflection) <= deadZone {
            if motion[axis]?.rate != 0 { try await stop(axis) }
        } else {
            try await drive(axis, rate: deflection * cal.maxRate(device.kind) * device.maxJogPercent / 100)
        }
    }

    /// Stops the axis and reads its true position.
    @discardableResult
    public func stop(_ axis: Axis) async throws -> Double? {
        guard let device = device(for: axis), device.isOpen, let cal = calibration[axis] else { return nil }
        let estimate = position(axis)
        motion[axis] = Motion(position: estimate, since: now(), measured: motion[axis]?.measured ?? false)
        guard let step = try await device.stop(addr: axis.addr) else { return nil }
        if step == Self.placeholderStep {
            unreported.insert(axis)                      // keep the estimate; there is nothing to measure
            return nil
        }
        unreported.remove(axis)
        let measured = cal.units(fromStep: step)
        motion[axis] = Motion(position: measured, since: now(), measured: true)
        return measured
    }

    /// Stops every axis and every running programme. Works from any state; never throws.
    public func stopAll() async {
        for axis in Axis.allCases {
            if let m = motion[axis] {
                motion[axis] = Motion(position: position(axis), since: now(), measured: m.measured)
            }
        }
        for device in devices where device.isOpen {
            await device.stopAll()
            for video in [false, true] {
                try? await device.send(Body.run(suffix: suffix(for: device.kind), video: video, action: .stop))
            }
        }
    }

    /// Drives an axis to a position with jog commands and position checks, then reads the result.
    /// Used where the firmware has no "go to position" command.
    @discardableResult
    public func move(_ axis: Axis, to target: Double, tolerance: Double? = nil,
                     timeout: Double = 120) async throws -> Double? {
        guard let device = device(for: axis), let cal = calibration[axis] else { return nil }
        let goal = min(max(target, cal.range.lowerBound), cal.range.upperBound)
        let slack = tolerance ?? (axis == .slide ? 0.2 : 0.05)
        let top = cal.maxRate(device.kind) * device.maxJogPercent / 100
        let floor = cal.unitsPerSecondPerSpeed * Double(Zeapon.jogSpeed(device.kind, percent: 1))
        let deadline = now() + timeout
        var measured = try await stop(axis)
        // This loop steers by the reported position. A device that reports none would be driven
        // again and again without ever arriving, so refuse instead of moving blind.
        if unreported.contains(axis) {
            throw LinkError("the \(axis.rawValue) axis does not report its position, so it cannot be sent to a position yet")
        }
        var attempts = 0
        while let here = measured, abs(goal - here) > slack, attempts < 6, now() < deadline {
            attempts += 1
            while now() < deadline {
                try Task.checkCancellation()
                let error = goal - position(axis)
                if abs(error) <= slack / 2 { break }
                // Proportional approach: slow down near the target so the stop lands on it.
                let rate = min(top, max(floor, abs(error) * 4)) * (error > 0 ? 1 : -1)
                try await drive(axis, rate: rate)
                try await Task.sleep(for: .milliseconds(20))
            }
            measured = try await stop(axis)
        }
        return measured
    }

    // MARK: firmware points

    /// Stores point `index` on every axis from positions in mm / degrees.
    /// GAP(absolute-step): assumes the firmware accepts a step it did not report itself.
    public func setPoint(index: Int, positions: [Axis: Double], percent: Int = 100) async throws -> Bool {
        var ok = true
        var steps: [Axis: Bytes] = [:]
        for axis in axes {
            guard let cal = calibration[axis], let device = device(for: axis) else { continue }
            let step = cal.step(fromUnits: positions[axis] ?? position(axis))
            steps[axis] = step
            let frame = try await device.ask(Body.createPoint(index: index, step: step, percent: percent),
                                             expect: ["10"], addr: axis.addr)
            ok = ok && (frame?.body.hex.hasPrefix("1001") ?? false)
        }
        if slider?.isOpen == true, pons?.isOpen == true {
            for (axis, step) in steps {                     // each device learns the other's keyframe
                for device in devices where device.kind != axis.device {
                    try await device.send(Body.mapPoint(axisCode: axis.code, index: index, step: step, percent: percent))
                    try? await Task.sleep(for: device.sendGap)
                }
            }
        }
        return ok
    }

    public func cleanPoints() async throws {
        for device in devices where device.isOpen {
            _ = try await device.ask(Body.cleanPoints, expect: ["03", "02"])
        }
    }

    /// Run duration in seconds as the devices report it. GAP(play-time).
    public func playTime() async throws -> Double? {
        var longest: Double?
        for device in devices where device.isOpen {
            if let frame = try await device.ask(Body.playTime(suffix: suffix(for: device.kind)), expect: ["3001"]),
               frame.body.count >= 6 {
                let ms = frame.body[2..<6].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                longest = max(longest ?? 0, Double(ms) / 1000)
            }
        }
        return longest
    }

    /// Firmware run: back to the first point, then to the last. Returns false if a device did not report.
    public func runPoints(video: Bool, timeout: Duration = .seconds(600)) async throws -> Bool {
        let open = devices.filter { $0.isOpen }
        let arrived = open.map { $0.arm(["3501", "3503"]) }     // GAP(back-to-start): either counts as arrived
        for device in open {
            try await device.send(Body.backToStart(suffix: suffix(for: device.kind)))
        }
        for (device, expectation) in zip(open, arrived) {
            guard await device.result(of: expectation, timeout: timeout) != nil else {
                arrived.enumerated().forEach { open[$0.offset].cancel($0.element) }
                return false
            }
        }
        let ended = open.map { $0.arm(["14"]) }
        for device in open {                              // GAP(start-skew): one write per device, in order
            try await device.send(Body.run(suffix: suffix(for: device.kind), video: video, action: .start))
        }
        var finished = true
        for (device, expectation) in zip(open, ended) {
            if await device.result(of: expectation, timeout: timeout) == nil { finished = false }
        }
        for device in open {
            try await device.send(Body.run(suffix: suffix(for: device.kind), video: video, action: .stop))
        }
        try await measureAll()
        return finished
    }
}
