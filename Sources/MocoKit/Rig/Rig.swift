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
    /// Steps per mm (slide) or per degree (pan, tilt). Negative when the step count falls as the
    /// value rises. Set by the calibration in the app; GAP(units) until then.
    public var stepsPerUnit: Double
    /// Step value shown as 0 mm / 0°.
    public var zeroStep: Double
    /// GAP(limits): travel limits in mm or degrees.
    public var range: ClosedRange<Double>
    /// True when jog direction 1 increases the value (slide right, pan right, tilt up).
    public var directionOneIsPositive: Bool
    /// mm/s or °/s for a speed value of 1.
    public var unitsPerSecondPerSpeed: Double
    /// True while the numbers are guesses: positions are rough and travel limits are not enforced.
    public var isProvisional = false

    public init(stepsPerUnit: Double, zeroStep: Double, range: ClosedRange<Double>,
                directionOneIsPositive: Bool = true, unitsPerSecondPerSpeed: Double, isProvisional: Bool = false) {
        self.stepsPerUnit = stepsPerUnit
        self.zeroStep = zeroStep
        self.range = range
        self.directionOneIsPositive = directionOneIsPositive
        self.unitsPerSecondPerSpeed = unitsPerSecondPerSpeed
        self.isProvisional = isProvisional
    }

    /// Placeholder values that match the simulator. Replace with measured ones.
    public static let simulated: [Axis: AxisCalibration] = [
        .slide: AxisCalibration(stepsPerUnit: 1000, zeroStep: 0, range: 0...1200, unitsPerSecondPerSpeed: 0.1),
        .pan: AxisCalibration(stepsPerUnit: 100, zeroStep: 1_000_000, range: -180...180, unitsPerSecondPerSpeed: 0.03),
        .tilt: AxisCalibration(stepsPerUnit: 100, zeroStep: 1_000_000, range: -45...45, unitsPerSecondPerSpeed: 0.03),
    ]

    /// For the real slider and head until they are calibrated. Directions and step rates were
    /// measured on 2026-12-14 (AXIS fw 1.4.4, PONS fw 1.6.3); steps per mm and per degree are guesses.
    /// Steps count from the stored zero point, so zero is wherever the rig stood when it was set.
    public static let provisional: [Axis: AxisCalibration] = [
        // direction 1 = right, steps rise; about 4050 steps/s per speed unit
        .slide: AxisCalibration(stepsPerUnit: 80_000, zeroStep: 0, range: -1200...1200,
                                unitsPerSecondPerSpeed: 4050.0 / 80_000, isProvisional: true),
        // direction 1 = left, steps rise; about 2000 steps/s per speed unit
        .pan: AxisCalibration(stepsPerUnit: -60_000, zeroStep: 0, range: -180...180,
                              directionOneIsPositive: false, unitsPerSecondPerSpeed: 2000.0 / 60_000, isProvisional: true),
        // direction 1 = up, steps fall; about 4080 steps/s per speed unit
        .tilt: AxisCalibration(stepsPerUnit: -200_000, zeroStep: 0, range: -90...90,
                               unitsPerSecondPerSpeed: 4080.0 / 200_000, isProvisional: true),
    ]

    /// Positions are signed, big-endian (measured: tilt reported fff4f6bf after moving up).
    public static func signedStep(_ step: Bytes) -> Int {
        Int(Int32(bitPattern: step.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }))
    }

    public func units(fromStep step: Bytes) -> Double {
        (Double(Self.signedStep(step)) - zeroStep) / stepsPerUnit
    }

    public func step(fromUnits units: Double) -> Bytes {
        let raw = (units * stepsPerUnit + zeroStep).rounded()
        return be32(UInt32(bitPattern: Int32(min(max(raw, Double(Int32.min)), Double(Int32.max)))))
    }

    /// True when jog direction 1 makes the device's step count rise. A property of the hardware,
    /// so it survives recalibration.
    public var directionOneRaisesSteps: Bool { directionOneIsPositive == (stepsPerUnit > 0) }

    /// Steps per second for a speed value of 1. Also a property of the hardware.
    public var stepsPerSecondPerSpeed: Double { unitsPerSecondPerSpeed * abs(stepsPerUnit) }

    /// The calibration that follows from two known positions: the device counted `stepA` where the
    /// axis stood at `unitsA` (mm or degrees) and `stepB` at `unitsB`.
    public func recalibrated(stepA: Int, unitsA: Double, stepB: Int, unitsB: Double,
                             range: ClosedRange<Double>? = nil) -> AxisCalibration? {
        guard stepA != stepB, unitsA != unitsB else { return nil }
        let raisesSteps = directionOneRaisesSteps
        let stepRate = stepsPerSecondPerSpeed
        var result = self
        result.stepsPerUnit = Double(stepB - stepA) / (unitsB - unitsA)
        result.zeroStep = Double(stepA) - unitsA * result.stepsPerUnit
        result.directionOneIsPositive = raisesSteps == (result.stepsPerUnit > 0)
        result.unitsPerSecondPerSpeed = stepRate / abs(result.stepsPerUnit)
        if let range { result.range = range }
        result.isProvisional = false
        return result
    }

    /// The calibration that follows from one measured move: the axis jogged in `direction` at speed
    /// value `speed` for `seconds`, the device counted `steps`, and the user measured `travel`
    /// (mm or degrees, positive) towards the positive side (right, right, up) or away from it.
    public func recalibrated(steps: Int, speed: Int, seconds: Double, direction: Int,
                             travel: Double, towardsPositive: Bool) -> AxisCalibration? {
        guard steps != 0, speed > 0, seconds > 0, travel > 0 else { return nil }
        var result = self
        result.stepsPerUnit = Double(steps) / (towardsPositive ? travel : -travel)
        result.directionOneIsPositive = (direction == 1) == towardsPositive
        result.unitsPerSecondPerSpeed = travel / seconds / Double(speed)
        result.isProvisional = false
        return result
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
    /// Off while calibrating, when the stored travel limits are the thing being measured.
    public var limitsEnforced = true

    private struct Motion {
        var position: Double        // at `since`
        var rate: Double = 0        // units per second, signed
        var since: TimeInterval
        var measured = false
        var speedValue = 0
    }
    private var motion: [Axis: Motion] = [:]
    /// What the AXIS (fw 1.4.4) and PONS (fw 1.6.3) send as position while no point is stored in
    /// them: a constant, not a position. Once point 1 exists they count signed steps from it, and
    /// this same value then means "standing on point 1". Measured with the probe on 2026-12-14.
    public static let placeholderStep: Bytes = [0x00, 0x00, 0x00, 0x0f]
    /// Axes whose device has no stored point to count from: their position is only an estimate.
    public private(set) var unreported: Set<Axis> = []
    /// The device's own step count at the last stop, per axis.
    public private(set) var lastStep: [Axis: Int] = [:]
    /// True when every connected axis reports positions, i.e. a zero point is stored in the devices.
    public var isZeroed: Bool { !axes.isEmpty && unreported.isDisjoint(with: axes) }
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

    /// True when point 1 is stored on the axis, which is what its positions are counted from.
    private func hasZeroPoint(_ axis: Axis) async throws -> Bool {
        guard let device = device(for: axis), device.isOpen,
              let frame = try await device.ask(Body.readPoint(index: 0), expect: ["0301"], addr: axis.addr),
              frame.body.count >= 9 else { return false }
        // The firmware counts a point as not set when its speed or its step is zero. Seen on the
        // AXIS after it lost its reference: flag 01, speed 1200, step 00000000, and no counting.
        let speedSet = frame.body[3] != 0 || frame.body[4] != 0
        let stepSet = frame.body[5..<9].contains { $0 != 0 }
        return speedSet && stepSet
    }

    /// Makes the place where the rig stands zero on every axis: clears the points stored in the
    /// devices and stores point 1 here. From then on the devices report positions.
    public func setZero() async throws {
        var before: [Axis: Int] = [:]
        for axis in axes {
            if try await stop(axis) != nil, !unreported.contains(axis) { before[axis] = lastStep[axis] }
        }
        try await cleanPoints()
        for axis in axes {
            guard let device = device(for: axis) else { continue }
            let frame = try await device.ask(Body.createPoint(index: 0, step: Self.placeholderStep),
                                             expect: ["10"], addr: axis.addr)
            guard frame?.body.hex.hasPrefix("1001") == true else {
                throw LinkError("the \(axis.rawValue) axis did not store the zero point")
            }
        }
        if slider?.isOpen == true, pons?.isOpen == true {
            for axis in axes {                              // each device learns the other's point
                for device in devices where device.kind != axis.device {
                    try await device.send(Body.mapPoint(axisCode: axis.code, index: 0, step: Self.placeholderStep))
                    try? await Task.sleep(for: device.sendGap)
                }
            }
        }
        // The step count restarts at zero here. Shift each calibration so the position in mm or
        // degrees stays what it was; an axis that had lost its count has no position to keep, so
        // it starts at zero with its limits opened up until it is calibrated by positions again.
        for axis in axes {
            guard var cal = calibration[axis] else { continue }
            if let old = before[axis] {
                cal.zeroStep -= Double(old)
            } else {
                cal.zeroStep = 0
                let span = cal.range.upperBound - cal.range.lowerBound
                cal.range = -span...span
            }
            calibration[axis] = cal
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
        // Never run into a limit: the nearer the end, the slower, down to a stop on it. Without a
        // reported position or a calibration the limits are unknown and must not block a jog.
        if wanted != 0, let room = room(axis, towardsUpper: wanted > 0) {
            wanted = room <= 0 ? 0 : (wanted > 0 ? 1 : -1) * min(abs(wanted), room / Self.limitApproachTime)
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

    /// Seconds an axis must still need to reach a limit at its current speed; nearer than that it is slowed.
    static let limitApproachTime = 0.5

    /// Travel left before the limit in one direction, in mm or degrees; nil when limits do not apply.
    /// The devices report no position while moving, so the estimate is trusted a little less the
    /// further the axis has gone since its last reading.
    private func room(_ axis: Axis, towardsUpper: Bool) -> Double? {
        guard limitsEnforced, !unreported.contains(axis), let cal = calibration[axis], !cal.isProvisional else { return nil }
        let here = position(axis)
        var room = towardsUpper ? cal.range.upperBound - here : here - cal.range.lowerBound
        if let m = motion[axis], m.rate != 0 { room -= 0.03 * abs(here - m.position) }
        return room
    }

    /// Slows or stops any axis that is nearing a travel limit. A jog keeps running on the device
    /// until it is told otherwise, so this has to be called often while axes may be moving.
    public func guardLimits() async {
        for axis in Axis.allCases {
            guard let m = motion[axis], m.rate != 0, let room = room(axis, towardsUpper: m.rate > 0),
                  abs(m.rate) > room / Self.limitApproachTime else { continue }
            do {
                try await drive(axis, rate: m.rate)        // drive caps the rate for the room that is left
            } catch {
                _ = try? await stop(axis)
            }
        }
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
        var raw = AxisCalibration.signedStep(step)
        if step == Self.placeholderStep {
            guard try await hasZeroPoint(axis) else {
                unreported.insert(axis)                  // keep the estimate; there is nothing to measure
                return nil
            }
            raw = 0                                      // standing on the zero point
        }
        unreported.remove(axis)
        lastStep[axis] = raw
        let measured = (Double(raw) - cal.zeroStep) / cal.stepsPerUnit
        motion[axis] = Motion(position: measured, since: now(), measured: true)
        return measured
    }

    /// One measured move for calibration.
    public struct JogSample: Equatable, Sendable {
        public let steps: Int
        public let speed: Int
        public let seconds: Double
        public let direction: Int
    }

    /// Jogs the axis in `direction` at `percent` for `seconds` and returns how many steps the
    /// device counted. Needs a zero point, since that is what makes the device count.
    public func sampleJog(_ axis: Axis, direction: Int, percent: Double, seconds: Double) async throws -> JogSample {
        guard let device = device(for: axis), device.isOpen else { throw LinkError("the \(axis.rawValue) axis is not connected") }
        try await stop(axis)
        guard !unreported.contains(axis), let before = lastStep[axis] else {
            throw LinkError("set the zero point first: the \(axis.rawValue) axis does not report its position yet")
        }
        let speed = Zeapon.jogSpeed(device.kind, percent: min(percent, device.maxJogPercent))
        let started = now()
        try await device.jog(addr: axis.addr, direction: direction, speed: speed)
        do {
            try await Task.sleep(for: .seconds(seconds))
        } catch {
            _ = try? await stop(axis)                    // cancelled: never leave the axis running
            throw error
        }
        let elapsed = now() - started
        try await stop(axis)
        guard let after = lastStep[axis] else { throw LinkError("no position from the \(axis.rawValue) axis after the move") }
        return JogSample(steps: after - before, speed: speed, seconds: elapsed, direction: direction)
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
        // With guessed steps per mm or degree a target could lie far outside the real travel.
        if cal.isProvisional {
            throw LinkError("the \(axis.rawValue) axis is not calibrated yet, so it cannot be sent to a position")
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

    /// Drives several axes to their positions at the same time: every axis is steered in the same
    /// pass, each is stopped and measured as it arrives, and those that landed off target go again.
    /// Refuses before moving anything if one of the axes cannot be sent to a position.
    public func move(to targets: [Axis: Double], timeout: Double = 120) async throws {
        struct Plan {
            let goal: Double
            let slack: Double
            let top: Double
            let floor: Double
        }
        var plans: [Axis: Plan] = [:]
        var pending: [Axis] = []
        for axis in Axis.allCases {
            guard let target = targets[axis], let device = device(for: axis), let cal = calibration[axis] else { continue }
            let measured = try await stop(axis)
            if unreported.contains(axis) {
                throw LinkError("the \(axis.rawValue) axis does not report its position, so it cannot be sent to a position yet")
            }
            if cal.isProvisional {
                throw LinkError("the \(axis.rawValue) axis is not calibrated yet, so it cannot be sent to a position")
            }
            let plan = Plan(goal: min(max(target, cal.range.lowerBound), cal.range.upperBound),
                            slack: axis == .slide ? 0.2 : 0.05,
                            top: cal.maxRate(device.kind) * device.maxJogPercent / 100,
                            floor: cal.unitsPerSecondPerSpeed * Double(Zeapon.jogSpeed(device.kind, percent: 1)))
            plans[axis] = plan
            if let measured, abs(plan.goal - measured) > plan.slack { pending.append(axis) }
        }
        let deadline = now() + timeout
        var attempts = 0
        while !pending.isEmpty, attempts < 6, now() < deadline {
            attempts += 1
            var running = pending
            pending = []
            while !running.isEmpty, now() < deadline {
                try Task.checkCancellation()
                for axis in running {
                    guard let plan = plans[axis] else { continue }
                    let error = plan.goal - position(axis)
                    if abs(error) > plan.slack / 2 {
                        // Proportional approach: slow down near the target so the stop lands on it.
                        try await drive(axis, rate: min(plan.top, max(plan.floor, abs(error) * 4)) * (error > 0 ? 1 : -1))
                        continue
                    }
                    running.removeAll { $0 == axis }
                    if let measured = try await stop(axis), abs(plan.goal - measured) > plan.slack { pending.append(axis) }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            for axis in running {                            // out of time: do not leave anything running
                try await stop(axis)
            }
        }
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
