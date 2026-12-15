import XCTest
@testable import MocoKit

/// PTP/IP packets and Sony's values against bytes written out by hand.
/// These fix what the code sends; whether an A7C II agrees is still open (see docs/GAPS.md).
final class SonyPacketTests: XCTestCase {
    private func data(_ hex: String) -> Data { Data(Bytes(hex: hex)) }

    func testInitCommandPacket() {
        let guid = Data(Bytes(hex: "01 02 03 04 05 06 07 08 09 0a 0b 0c 0d 0e 0f 10"))
        XCTAssertEqual(PTPIPPacket.initCommand(guid: guid, name: "Moco"), data("""
            26 00 00 00  01 00 00 00
            01 02 03 04 05 06 07 08 09 0a 0b 0c 0d 0e 0f 10
            4d 00 6f 00 63 00 6f 00 00 00
            00 00 01 00
            """))
        // A short id is padded with zeros to 16 bytes.
        XCTAssertEqual(PTPIPPacket.initCommand(guid: Data([0xAA]), name: "").count, 8 + 16 + 2 + 4)
    }

    func testInitEventPacket() {
        XCTAssertEqual(PTPIPPacket.initEvent(connection: 5), data("0c 00 00 00  03 00 00 00  05 00 00 00"))
    }

    func testOperationRequestWithoutData() {
        // Sony handshake step 2 as transaction 4.
        XCTAssertEqual(PTPIPPacket.operation(code: 0x9201, transaction: 4, params: [2, 0, 0], sendsData: false), data("""
            1e 00 00 00  06 00 00 00  01 00 00 00  01 92  04 00 00 00
            02 00 00 00  00 00 00 00  00 00 00 00
            """))
    }

    func testOperationRequestWithDataPhase() {
        // Press the shutter button (control D2C2, value 2) as transaction 7.
        let request = PTPIPPacket.operation(code: 0x9207, transaction: 7, params: [0xD2C2], sendsData: true)
        XCTAssertEqual(request, data("16 00 00 00  06 00 00 00  02 00 00 00  07 92  07 00 00 00  c2 d2 00 00"))
        XCTAssertEqual(PTPIPPacket.dataPhase(transaction: 7, data("02 00")), data("""
            14 00 00 00  09 00 00 00  07 00 00 00  02 00 00 00 00 00 00 00
            0e 00 00 00  0a 00 00 00  07 00 00 00  02 00
            0c 00 00 00  0c 00 00 00  07 00 00 00
            """))
    }

    func testReadingAnswers() {
        let ack = PTPIPPacket.parseInitAck(data("""
            2a 00 00 00
            00 11 22 33 44 55 66 77 88 99 aa bb cc dd ee ff
            49 00 4c 00 43 00 45 00 00 00
            00 00 01 00
            """))
        XCTAssertEqual(ack?.connection, 42)
        XCTAssertEqual(ack?.name, "ILCE")

        let response = PTPIPPacket.parseResponse(data("01 20  04 00 00 00"))
        XCTAssertEqual(response?.code, 0x2001)
        XCTAssertEqual(response?.transaction, 4)
        XCTAssertEqual(response?.params, [])
        XCTAssertEqual(PTPIPPacket.parseResponse(data("19 20  09 00 00 00  01 00 00 00"))?.params, [1])
        XCTAssertNil(PTPIPPacket.parseResponse(data("01 20 04")))

        let event = PTPIPPacket.parseEvent(data("06 c2  ff ff ff ff  01 00 00 00  02 00 00 00"))
        XCTAssertEqual(event, PTPEvent(code: 0xC206, transaction: 0xFFFF_FFFF, params: [1, 2]))
    }

    func testFailReasons() {
        XCTAssertTrue(PTPIPPacket.failReason(1).contains("paired"))
        XCTAssertTrue(PTPIPPacket.failReason(2).contains("busy"))
    }

    // MARK: all-properties list

    /// Three entries in the protocol 3.00 layout: shutter with two choice lists, colour temperature
    /// with a range, recording state with nothing.
    private var list300: Data {
        data("""
            03 00 00 00 00 00 00 00
            0d d2  06 00  01 01  00 00 00 00  32 00 01 00  02
                02 00  32 00 01 00  64 00 01 00
                03 00  19 00 01 00  32 00 01 00  64 00 01 00
            0f d2  04 00  01 00  00 00  e0 15  01  c4 09  ac 26  64 00
            1d d2  02 00  00 01  00  01  00
            """)
    }

    /// The same three in the 2.00 layout, with one choice list.
    private var list200: Data {
        data("""
            03 00 00 00 00 00 00 00
            0d d2  06 00  01 01  00 00 00 00  32 00 01 00  02
                02 00  32 00 01 00  64 00 01 00
            0f d2  04 00  01 00  00 00  e0 15  01  c4 09  ac 26  64 00
            1d d2  02 00  00 01  00  01  00
            """)
    }

    private func check(_ list: Sony.PropertyList, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(list.isComplete, file: file, line: line)
        XCTAssertEqual(list.parsed, 3, file: file, line: line)
        XCTAssertEqual(list.properties[Sony.shutter],
                       Sony.Property(code: 0xD20D, type: 6, getSet: 1, enabled: 1, current: 0x0001_0032,
                                     choices: [0x0001_0032, 0x0001_0064]), file: file, line: line)
        XCTAssertEqual(list.properties[Sony.colourTemperature],
                       Sony.Property(code: 0xD20F, type: 4, getSet: 1, enabled: 0, current: 5600,
                                     range: [2500, 9900, 100]), file: file, line: line)
        XCTAssertEqual(list.properties[Sony.recordingState],
                       Sony.Property(code: 0xD21D, type: 2, getSet: 0, enabled: 1, current: 1), file: file, line: line)
        XCTAssertEqual(list.properties[Sony.colourTemperature]?.isWritable, false, file: file, line: line)
    }

    func testPropertyListWithTwoChoiceLists() {
        let list = Sony.parseProperties(list300, twoLists: true)
        check(list)
        XCTAssertEqual(list.layout, "two lists")
    }

    func testPropertyListWithOneChoiceList() {
        let list = Sony.parseProperties(list200, twoLists: false)
        check(list)
        XCTAssertEqual(list.layout, "one list")
    }

    func testPropertyListReadsEitherLayoutWhenTheVersionIsWrong() {
        check(Sony.parseProperties(list300, twoLists: false))
        check(Sony.parseProperties(list200, twoLists: true))
        check(Sony.parseProperties(list200))
    }

    func testPropertyListCutShortKeepsWhatItCouldRead() {
        let list = Sony.parseProperties(list300.prefix(list300.count - 4), twoLists: true)
        XCTAssertFalse(list.isComplete)
        XCTAssertEqual(list.declared, 3)
        XCTAssertEqual(list.properties[Sony.shutter]?.current, 0x0001_0032)
        XCTAssertNil(list.properties[Sony.recordingState])
        XCTAssertTrue(Sony.parseProperties(Data()).properties.isEmpty)
        XCTAssertTrue(Sony.parseProperties(data("ff ff ff ff")).properties.isEmpty)
    }

    func testStringAndArrayEntriesAreSteppedOver() {
        // A string property (two UTF-16 characters each) and an array of two bytes, then ISO.
        let list = Sony.parseProperties(data("""
            03 00 00 00 00 00 00 00
            ce d1  ff ff  01 01  02 41 00 00 00  02 42 00 00 00  00
            08 d2  02 40  00 01  02 00 00 00 01 02  02 00 00 00 03 04  00
            1e d2  06 00  01 01  00 00 00 00  20 03 00 00  00
            """), twoLists: true)
        XCTAssertTrue(list.isComplete)
        XCTAssertEqual(list.properties[Sony.iso]?.current, 800)
    }

    func testDeviceInfo() {
        let info = Sony.parseDeviceInfo(data("2c 01  02 00 00 00  05 50  0d d2  01 00 00 00  c1 d2"))
        XCTAssertEqual(info, Sony.DeviceInfo(version: 300, properties: [0x5005, 0xD20D], controls: [0xD2C1]))
        XCTAssertNil(Sony.parseDeviceInfo(data("2c")))
    }

    // MARK: values

    func testShutterPacking() {
        XCTAssertEqual(Sony.shutterRaw(1.0 / 50), 0x0001_0032)
        XCTAssertEqual(Sony.shutterRaw(1.0 / 8000), 0x0001_1F40)
        XCTAssertEqual(Sony.shutterRaw(2.5), 0x0019_000A)
        XCTAssertEqual(Sony.shutterRaw(30), 0x012C_000A)
        XCTAssertEqual(Sony.shutterSeconds(0x000F_000A), 1.5)
        XCTAssertEqual(Sony.shutterSeconds(0x0001_0032) ?? 0, 0.02, accuracy: 1e-9)
        XCTAssertNil(Sony.shutterSeconds(0))                      // bulb
        XCTAssertNil(Sony.shutterSeconds(0xFFFF_FFFF))            // nothing to show
    }

    func testISOAndAperture() {
        XCTAssertEqual(Sony.isoValue(800), 800)
        XCTAssertEqual(Sony.isoValue(0x0100_0190), 400)           // mode flag in the top byte
        XCTAssertNil(Sony.isoValue(0x00FF_FFFF))                  // auto
        XCTAssertEqual(Sony.apertureValue(280), 2.8)
        XCTAssertNil(Sony.apertureValue(0xFFFD))                  // iris closed
        XCTAssertNil(Sony.apertureValue(0xFFFF))
        XCTAssertEqual(Sony.apertureRaw(5.6), 560)
    }

    func testValueEncoding() {
        XCTAssertEqual(Sony.encode(0x8012, type: Sony.typeUInt16), data("12 80"))
        XCTAssertEqual(Sony.encode(0x0001_0032, type: Sony.typeUInt32), data("32 00 01 00"))
        XCTAssertEqual(Sony.encode(1, type: Sony.typeUInt8), data("01"))
        XCTAssertNil(Sony.encode(1, type: 0xFFFF))
        XCTAssertEqual(Sony.encodeSigned16(-3), data("fd ff"))
        XCTAssertEqual(Sony.encodeSigned16(7), data("07 00"))
    }

    func testLiveViewPicture() {
        let jpeg = data("ff d8 ff e0 00 ff d9")
        // Picture at offset 24, 7 bytes long; focus frame block of 0 bytes at 16.
        let object = data("18 00 00 00  07 00 00 00  10 00 00 00  00 00 00 00  00 00 00 00 00 00 00 00") + jpeg
        XCTAssertEqual(Sony.liveViewJPEG(object), jpeg)
        // A header that does not add up: the picture is found by its first bytes.
        XCTAssertEqual(Sony.liveViewJPEG(data("ff ff ff ff  07 00 00 00  00 00") + jpeg), jpeg)
        XCTAssertNil(Sony.liveViewJPEG(data("18 00 00 00  00 00 00 00  00 00 00 00  00 00 00 00")))
        XCTAssertNil(Sony.liveViewJPEG(Data()))
    }

    // MARK: SSH tunnel command

    func testTunnelArgumentsCarryNoPassword() {
        let arguments = SSHTunnelCommand.arguments(host: "192.168.1.20", user: "admin", sshPort: 22, localPort: 50123,
                                                   remotePort: 15740, knownHosts: "/tmp/known", extra: ["Ciphers=+aes128-cbc"])
        XCTAssertEqual(arguments.last, "admin@192.168.1.20")
        XCTAssertTrue(arguments.contains("127.0.0.1:50123:localhost:15740"))
        XCTAssertTrue(arguments.contains("StrictHostKeyChecking=accept-new"))
        XCTAssertTrue(arguments.contains("UserKnownHostsFile=/tmp/known"))
        XCTAssertTrue(arguments.contains("Ciphers=+aes128-cbc"))
        let environment = SSHTunnelCommand.environment(askpass: "/tmp/askpass", password: "s3cret")
        XCTAssertEqual(environment[SSHTunnelCommand.passwordVariable], "s3cret")
        XCTAssertEqual(environment["SSH_ASKPASS_REQUIRE"], "force")
        XCTAssertFalse(arguments.contains { $0.contains("s3cret") })
        XCTAssertFalse(SSHTunnelCommand.askpassScript.contains("s3cret"))
    }

    func testTunnelRefusesNamesThatLookLikeOptions() {
        XCTAssertNil(SSHTunnelCommand.problem(host: "192.168.1.20", user: "admin"))
        XCTAssertNotNil(SSHTunnelCommand.problem(host: "-oProxyCommand=x", user: "admin"))
        XCTAssertNotNil(SSHTunnelCommand.problem(host: "camera", user: "-l root"))
        XCTAssertNotNil(SSHTunnelCommand.problem(host: "", user: "admin"))
        XCTAssertNotNil(SSHTunnelCommand.problem(host: "a b", user: "admin"))
    }

    func testTunnelErrorsAreExplained() {
        XCTAssertEqual(SSHTunnelCommand.algorithmOption(fromError:
            "Unable to negotiate with 192.168.1.20 port 22: no matching host key type found. Their offer: ssh-rsa,ssh-dss\r\n"),
            "HostKeyAlgorithms=+ssh-rsa,ssh-dss")
        XCTAssertEqual(SSHTunnelCommand.algorithmOption(fromError:
            "Unable to negotiate with 1.2.3.4 port 22: no matching cipher found. Their offer: aes128-cbc"),
            "Ciphers=+aes128-cbc")
        XCTAssertNil(SSHTunnelCommand.algorithmOption(fromError: "Permission denied (keyboard-interactive)."))
        XCTAssertNil(SSHTunnelCommand.algorithmOption(fromError: "no matching cipher found. Their offer: a;rm -rf"))

        func explain(_ text: String) -> String { SSHTunnelCommand.explain(text, host: "cam", knownHosts: "/k") }
        XCTAssertTrue(explain("admin@cam: Permission denied (keyboard-interactive).").contains("user name and password"))
        XCTAssertTrue(explain("@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @").contains("/k"))
        XCTAssertTrue(explain("ssh: connect to host cam port 22: Connection refused").contains("Access Authen."))
        XCTAssertTrue(explain("ssh: connect to host cam port 22: Operation timed out").contains("same network"))
        XCTAssertEqual(explain("something else\nlast line"), "ssh: last line")
    }

    #if os(macOS)
    /// Starts the real `ssh` against a local port where nothing listens: proves that ssh accepts the
    /// options, that the helper files are made, and that its complaint comes back as a sentence.
    func testTunnelToAClosedPortFailsWithAReason() async throws {
        let closed = try await FakeSonyCamera()
        let port = Int(closed.port)
        closed.stop()
        try await Task.sleep(for: .milliseconds(100))
        let lines = Flagged()
        do {
            _ = try await SSHTunnel.open(host: "127.0.0.1", user: "nobody", password: "not-a-real-password",
                                         sshPort: port) { lines.add($0) }
            XCTFail("nothing listens on that port")
        } catch {
            XCTAssertTrue(String(describing: error).contains("refused the SSH connection"), "\(error)")
        }
        XCTAssertFalse(lines.all.contains { $0.contains("not-a-real-password") })
        XCTAssertFalse(lines.all.contains { $0.lowercased().contains("bad configuration option") }, "\(lines.all)")
    }

    private final class Flagged: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }
    #endif

    // MARK: Bluetooth remote

    func testRemoteButtonFrames() {
        XCTAssertEqual(SonyRemote.frame(.halfPress, down: true), [0x01, 0x07])
        XCTAssertEqual(SonyRemote.frame(.halfPress, down: false), [0x01, 0x06])
        XCTAssertEqual(SonyRemote.frame(.fullPress, down: true), [0x01, 0x09])
        XCTAssertEqual(SonyRemote.frame(.fullPress, down: false), [0x01, 0x08])
        XCTAssertEqual(SonyRemote.frame(.record, down: true), [0x01, 0x0F])
        XCTAssertEqual(SonyRemote.frame(.afOn, down: true), [0x01, 0x15])
        XCTAssertEqual(SonyRemote.frame(.c1, down: false), [0x01, 0x20])
    }

    func testRemoteRockerFrames() {
        XCTAssertEqual(SonyRemote.frame(.focusNear, down: true, speed: 1), [0x02, 0x6B, 0x7F])
        XCTAssertEqual(SonyRemote.frame(.focusFar, down: true, speed: 0), [0x02, 0x6D, 0x00])
        XCTAssertEqual(SonyRemote.frame(.focusFar, down: false, speed: 1), [0x02, 0x6C, 0x00])
        XCTAssertEqual(SonyRemote.frame(.zoomIn, down: true, speed: 0), [0x02, 0x45, 0x10])   // zoom has a lowest speed
        XCTAssertEqual(SonyRemote.frame(.zoomOut, down: true, speed: 9), [0x02, 0x47, 0x7F])
    }

    func testRemoteStatus() {
        XCTAssertEqual(SonyRemote.status([0x02, 0x3F, 0x20]), .focus(true))
        XCTAssertEqual(SonyRemote.status([0x02, 0x3F, 0x00]), .focus(false))
        XCTAssertEqual(SonyRemote.status([0x02, 0xA0, 0x20]), .shutter(true))
        XCTAssertEqual(SonyRemote.status([0x02, 0xD5, 0x20]), .recording(true))
        XCTAssertEqual(SonyRemote.status([0x02, 0xD5, 0x00]), .recording(false))
        XCTAssertNil(SonyRemote.status([0x02, 0x11, 0x20]))
        XCTAssertNil(SonyRemote.status([0x02, 0x3F]))
    }

    func testRemoteAdvertisement() {
        XCTAssertNil(SonyRemote.advertisement(data("4c 00 03 00 22 42")))                 // another maker
        XCTAssertEqual(SonyRemote.advertisement(data("2d 01 03 00 64 00 45 31 22 ef 00")),
                       SonyRemote.Advertisement(pairingOpen: true, remoteEnabled: true))
        XCTAssertEqual(SonyRemote.advertisement(data("2d 01 03 00 64 00 45 31 22 ad 00")),
                       SonyRemote.Advertisement(pairingOpen: false, remoteEnabled: false))
        XCTAssertEqual(SonyRemote.advertisement(data("2d 01 03 00 64 00")),
                       SonyRemote.Advertisement(pairingOpen: false, remoteEnabled: false))
    }
}

/// `SonyPTPCamera` against the fake camera in this folder, over real sockets on localhost.
@MainActor
final class SonyCameraTests: XCTestCase {
    private func connected(_ state: FakeSonyCamera.State = .init()) async throws -> (SonyPTPCamera, FakeSonyCamera, () -> [String]) {
        let fake = try await FakeSonyCamera(state: state)
        let camera = SonyPTPCamera(host: "127.0.0.1", port: fake.port, clientID: Data(repeating: 7, count: 16))
        camera.pollInterval = .milliseconds(40)
        camera.pressDuration = .milliseconds(5)
        camera.captureTimeout = .milliseconds(300)
        let lines = Lines()
        camera.log = { lines.all.append($0) }
        try await camera.connect()
        addTeardownBlock { @MainActor in
            await camera.disconnect()
            fake.stop()
        }
        return (camera, fake, { lines.all })
    }

    private final class Lines { var all: [String] = [] }

    func testConnectDoesTheHandshakeAndReadsTheSettings() async throws {
        let (camera, fake, log) = try await connected()
        XCTAssertTrue(camera.isConnected)
        XCTAssertEqual(camera.name, "ILCE-7CM2")
        XCTAssertEqual(fake.operations.prefix(5), [
            .init(code: 0x1002, params: [1], data: Data()),
            .init(code: 0x9201, params: [1, 0, 0], data: Data()),
            .init(code: 0x9201, params: [2, 0, 0], data: Data()),
            .init(code: 0x9202, params: [300, 1], data: Data()),
            .init(code: 0x9201, params: [3, 0, 0], data: Data()),
        ])
        XCTAssertEqual(camera.deviceInfo?.version, 300)
        XCTAssertEqual(camera.value(.shutter), 1.0 / 50, accuracy: 1e-9)
        XCTAssertEqual(camera.value(.aperture), 2.8)
        XCTAssertEqual(camera.value(.iso), 800)
        XCTAssertEqual(camera.value(.whiteBalance), 5600)
        XCTAssertFalse(camera.isRecording)
        XCTAssertEqual(camera.capability(.aperture).values, [1.8, 2, 2.8, 4, 5.6, 8])
        XCTAssertEqual(camera.capability(.iso).values, [100, 200, 400, 800, 1600, 3200])       // auto has no number
        XCTAssertEqual(camera.capability(.whiteBalance).range, 2500...9900)
        XCTAssertNil(camera.capability(.shutter).unavailableReason)
        XCTAssertTrue(log().contains { $0.contains("read 11 of 11 entries (two lists)") })
        XCTAssertFalse(log().contains { $0.contains("did not read cleanly") })
    }

    func testOlderProtocolWithOneChoiceListAndABusyStart() async throws {
        let (camera, fake, log) = try await connected(.init(version: 200, busyAnswers: 2))
        XCTAssertEqual(camera.deviceInfo?.version, 200)
        XCTAssertEqual(fake.operations.filter { $0.code == 0x9202 }.count, 3)
        XCTAssertEqual(camera.capability(.aperture).values, [1.8, 2, 2.8, 4, 5.6, 8])
        XCTAssertTrue(log().contains { $0.contains("read 11 of 11 entries (one list)") })
    }

    func testSettingExposureSendsTheCamerasOwnValues() async throws {
        let (camera, fake, _) = try await connected()
        try await camera.set(.shutter, to: 1.0 / 90)                 // nearest offered: 1/100
        try await camera.set(.aperture, to: 5.6)
        try await camera.set(.iso, to: 1600)
        XCTAssertEqual(fake.state.shutter, 0x0001_0064)
        XCTAssertEqual(fake.state.aperture, 560)
        XCTAssertEqual(fake.state.iso, 1600)
        XCTAssertEqual(fake.operations.suffix(3), [
            .init(code: 0x9205, params: [0xD20D], data: Data(Bytes(hex: "64 00 01 00"))),
            .init(code: 0x9205, params: [0x5007], data: Data(Bytes(hex: "30 02"))),
            .init(code: 0x9205, params: [0xD21E], data: Data(Bytes(hex: "40 06 00 00"))),
        ])
        XCTAssertEqual(camera.value(.shutter), 0.01, accuracy: 1e-9)
        try await camera.set(.shutter, to: 2.4)                      // long times are tenths over 10
        XCTAssertEqual(fake.state.shutter, 0x0019_000A)
    }

    func testKelvinSwitchesTheWhiteBalanceModeFirst() async throws {
        let (camera, fake, _) = try await connected()
        XCTAssertNil(camera.capability(.whiteBalance).unavailableReason)
        try await camera.set(.whiteBalance, to: 4320)
        XCTAssertEqual(fake.state.whiteBalanceMode, 0x8012)
        XCTAssertEqual(fake.state.kelvin, 4300)
        let sets = fake.operations.filter { $0.code == 0x9205 }
        XCTAssertEqual(sets.map(\.params), [[0x5005], [0xD20F]])
        XCTAssertEqual(sets.last?.data, Data(Bytes(hex: "cc 10")))
        try await camera.set(.whiteBalance, to: 20000)               // held inside the camera's range
        XCTAssertEqual(fake.state.kelvin, 9900)
        XCTAssertEqual(fake.operations.filter { $0.code == 0x9205 }.count, 3)
    }

    func testTriggerPressesHalfThenFullAndWaitsForTheCaptureEvent() async throws {
        let (camera, fake, log) = try await connected()
        try await camera.trigger()
        XCTAssertEqual(camera.framesTaken, 1)
        XCTAssertEqual(fake.operations.suffix(4), [
            .init(code: 0x9207, params: [0xD2C1], data: Data([2, 0])),
            .init(code: 0x9207, params: [0xD2C2], data: Data([2, 0])),
            .init(code: 0x9207, params: [0xD2C2], data: Data([1, 0])),
            .init(code: 0x9207, params: [0xD2C1], data: Data([1, 0])),
        ])
        XCTAssertTrue(log().contains { $0.contains("capture reported") })
    }

    func testTriggerCarriesOnWithoutACaptureEvent() async throws {
        let (camera, _, log) = try await connected(.init(sendCaptureEvent: false))
        try await camera.trigger()
        XCTAssertEqual(camera.framesTaken, 1)
        XCTAssertTrue(log().contains { $0.contains("no capture event") })
    }

    func testRecordingPressesTheMovieButtonOnlyWhenNeeded() async throws {
        let (camera, fake, _) = try await connected()
        try await camera.setRecording(true)
        XCTAssertTrue(camera.isRecording)
        XCTAssertEqual(fake.state.recording, 1)
        try await camera.setRecording(true)                          // already recording: no second press
        XCTAssertEqual(fake.operations.filter { $0.code == 0x9207 }.map(\.data), [Data([2, 0]), Data([1, 0])])
        try await camera.setRecording(false)
        XCTAssertFalse(camera.isRecording)
    }

    /// Waits until `condition` holds, for at most two seconds.
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func focusBench(_ state: FakeSonyCamera.State = .init()) async throws -> (SonyPTPCamera, FakeSonyCamera, () -> [String]) {
        let bench = try await connected(state)
        bench.0.focusProbeDelay = .milliseconds(20)
        bench.0.focusSettle = .milliseconds(5)
        return bench
    }

    func testFocusStepIsSentInManualFocusEvenWithTheFlagInvalid() async throws {
        let (camera, fake, log) = try await focusBench()
        XCTAssertFalse(camera.focusIsAbsolute)
        XCTAssertEqual(camera.capability(.focus).unavailableReason, SonyPTPCamera.focusUntriedReason)
        do {
            try await camera.set(.focus, to: 0.3)
            XCTFail("no position before a step has been seen to move the lens")
        } catch {}
        try await camera.focusStep(-2)
        XCTAssertEqual(fake.operations.last, .init(code: 0x9207, params: [0xD2D1], data: Data(Bytes(hex: "fe ff"))))
        XCTAssertEqual(fake.state.focusPosition, 55)
        XCTAssertTrue(log().contains { $0.contains("focus mode 0x1, position 57, steps-enabled flag 0 (valid 0), control listed") })
        try await eventually { camera.focusDirection != nil }
        XCTAssertEqual(camera.focusDirection, 1)
        XCTAssertTrue(log().contains { $0.contains("moved: position 57 -> 55, absolute 570 -> 550 after a step of -2 by the step control D2D1; farther raises") })
        try await camera.focusStep(9)                                 // held to the largest step
        XCTAssertEqual(fake.operations.last?.data, Data(Bytes(hex: "07 00")))
    }

    func testFocusPositionIsReachedInSteps() async throws {
        let (camera, fake, _) = try await focusBench()
        try await camera.focusStep(1)
        try await eventually { camera.focusIsAbsolute }
        XCTAssertNil(camera.capability(.focus).unavailableReason)
        XCTAssertEqual(camera.value(.focus), 0.58, accuracy: 1e-9)
        try await camera.set(.focus, to: 0.2)                         // returns at once, the lens follows
        try await eventually { fake.state.focusPosition == 20 }
        XCTAssertEqual(fake.state.focusPosition, 20)
        try await camera.set(.focus, to: 0.93)
        try await eventually { fake.state.focusPosition == 93 }
        XCTAssertEqual(fake.state.focusPosition, 93)
        try await eventually { abs(camera.value(.focus) - 0.93) < 0.001 }
        XCTAssertEqual(camera.value(.focus), 0.93, accuracy: 0.001)
        // Once there, nothing more is sent.
        let sent = fake.operations.count
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(fake.operations.count, sent)
    }

    func testFocusOnALensWhosePositionRunsTheOtherWay() async throws {
        let (camera, fake, _) = try await focusBench(.init(farRaisesPosition: false))
        try await camera.focusStep(3)                                 // farther: the position drops to 54
        try await eventually { camera.focusDirection != nil }
        XCTAssertEqual(camera.focusDirection, -1)
        XCTAssertEqual(camera.value(.focus), 0.46, accuracy: 1e-9)    // still 0 = near, 1 = far
        try await camera.set(.focus, to: 0.8)
        try await eventually { fake.state.focusPosition == 20 }
        XCTAssertEqual(fake.state.focusPosition, 20)
    }

    func testFocusThatDoesNotFollowStaysStepsOnly() async throws {
        let (camera, _, log) = try await focusBench(.init(focusMoves: false))
        try await camera.focusStep(7)
        try await eventually { log().contains { $0.contains("nothing moved") } }
        XCTAssertTrue(log().contains { $0.contains("nothing moved: position 57 -> 57, absolute 570 -> 570 after a step of 7") })
        XCTAssertFalse(camera.focusIsAbsolute)
        XCTAssertNotNil(camera.capability(.focus).unavailableReason)
    }

    /// Steps by hand until the camera has tried `count` ways of moving focus or one of them worked.
    private func stepUntilItMoves(_ camera: SonyPTPCamera, _ log: () -> [String]) async throws {
        for _ in 0..<8 where camera.focusDirection == nil {
            let lines = log().count
            try await camera.focusStep(2)
            try await eventually { log().dropFirst(lines).contains { $0.contains("moved") } }
        }
    }

    func testABodyThatIgnoresTheStepControlIsMovedWithTheButtons() async throws {
        let (camera, fake, log) = try await focusBench(.init(focusObeys: .buttons))
        try await stepUntilItMoves(camera, log)
        XCTAssertEqual(camera.focusMethod, .buttons)
        XCTAssertEqual(camera.focusDirection, 1)
        XCTAssertTrue(log().contains { $0.contains("trying the near and far buttons D2D7/D2D8 from now on") })
        XCTAssertEqual(fake.operations.filter { $0.params == [0xD2D1] }.count, 2)     // two tries, then the next way
        XCTAssertEqual(fake.operations.suffix(2), [
            .init(code: 0x9207, params: [0xD2D8], data: Data([2, 0])),
            .init(code: 0x9207, params: [0xD2D8], data: Data([1, 0])),
        ])
        try await camera.set(.focus, to: 0.4)
        try await eventually { fake.state.focusPosition == 40 }
        XCTAssertEqual(fake.state.focusPosition, 40)
    }

    func testABodyThatOnlyTakesAPositionIsMovedThroughTheProperty() async throws {
        let (camera, fake, log) = try await focusBench(.init(focusObeys: .absolute))
        try await stepUntilItMoves(camera, log)
        XCTAssertEqual(camera.focusMethod, .absolute)
        XCTAssertTrue(log().contains { $0.contains("trying the position property E042 from now on") })
        // A step of 2 is one percent of the range 0...1000: from 570 to 580.
        XCTAssertEqual(fake.operations.last, .init(code: 0x9205, params: [0xE042], data: Data(Bytes(hex: "44 02"))))
        XCTAssertEqual(fake.state.focusPosition, 58)
        try await camera.set(.focus, to: 0.9)
        try await eventually { fake.state.focusPosition == 90 }
        XCTAssertEqual(fake.state.focusPosition, 90)
    }

    func testFocusStepsAreRefusedOutsideManualFocus() async throws {
        let (camera, fake, _) = try await focusBench(.init(focusMode: 0x0002))
        let before = fake.operations.count
        do {
            try await camera.focusStep(3)
            XCTFail("the camera is in autofocus")
        } catch {
            XCTAssertTrue(String(describing: error).contains("manual focus"), "\(error)")
        }
        XCTAssertEqual(fake.operations.count, before)                 // nothing was sent
        XCTAssertEqual(camera.capability(.focus).unavailableReason, SonyPTPCamera.focusModeReason)
    }

    func testAClickOnThePictureIsSentAsATouch() async throws {
        let (camera, fake, log) = try await focusBench(.init(focusMode: 0x0002))
        try await camera.touchFocus(x: 0.5, y: 1)
        // x 320 (0x0140) in the upper half, y 479 (0x01DF) in the lower, little-endian
        XCTAssertEqual(fake.operations.last, .init(code: 0x9207, params: [0xD2E4], data: Data(Bytes(hex: "df 01 40 01"))))
        XCTAssertTrue(log().contains { $0.contains("touch focus: 0.50, 1.00") })
    }

    func testAClickOnThePictureIsRefusedInManualFocus() async throws {
        let (camera, fake, _) = try await focusBench()
        let before = fake.operations.count
        do {
            try await camera.touchFocus(x: 0.5, y: 0.5)
            XCTFail("the camera is in manual focus")
        } catch {
            XCTAssertTrue(String(describing: error).contains("autofocus"), "\(error)")
        }
        XCTAssertEqual(fake.operations.count, before)
    }

    func testLiveViewReturnsTheJPEG() async throws {
        let (camera, fake, _) = try await connected()
        let first = try await camera.liveViewFrame()
        let second = try await camera.liveViewFrame()
        XCTAssertEqual(first, FakeSonyCamera.jpeg)
        XCTAssertEqual(second, FakeSonyCamera.jpeg)
        XCTAssertEqual(fake.operations.filter { $0.code == 0x1008 }.count, 1)     // object info is asked once
        XCTAssertEqual(fake.operations.last, .init(code: 0x1009, params: [0xFFFF_C002], data: Data()))
    }

    func testPollingFollowsChangesMadeOnTheCamera() async throws {
        let (camera, fake, _) = try await connected()
        fake.state.iso = 3200
        for _ in 0..<50 where camera.value(.iso) != 3200 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(camera.value(.iso), 3200)
    }

    func testALostConnectionIsReported() async throws {
        let (camera, fake, _) = try await connected()
        var reason: String?
        camera.onDisconnect = { reason = $0 }
        fake.cutConnections()
        for _ in 0..<100 where reason == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(reason)
        XCTAssertFalse(camera.isConnected)
        do {
            try await camera.trigger()
            XCTFail("a disconnected camera must refuse")
        } catch {}
    }

    func testARefusedConnectionSaysWhy() async throws {
        let fake = try await FakeSonyCamera(state: .init(failReason: 1))
        defer { fake.stop() }
        let camera = SonyPTPCamera(host: "127.0.0.1", port: fake.port, clientID: Data(count: 16))
        do {
            try await camera.connect()
            XCTFail("the fake refuses")
        } catch {
            XCTAssertTrue(String(describing: error).contains("paired"), "\(error)")
        }
        XCTAssertFalse(camera.isConnected)
    }

    func testNoCameraAtThatAddress() async throws {
        let fake = try await FakeSonyCamera()
        let port = fake.port
        fake.stop()                                                   // nothing listens there any more
        try await Task.sleep(for: .milliseconds(100))
        let camera = SonyPTPCamera(host: "127.0.0.1", port: port, clientID: Data(count: 16))
        do {
            try await camera.connect()
            XCTFail("nothing is listening")
        } catch {
            XCTAssertTrue(String(describing: error).contains("127.0.0.1"), "\(error)")
        }
    }
}

/// Trigger and record through a remote, settings through another camera or not at all.
@MainActor
final class RemoteTriggerCameraTests: XCTestCase {
    private final class Remote: CameraRemote {
        var isConnected = true
        var isRecording: Bool?
        var reportsRecording = true
        var shutters = 0
        var recordPresses = 0

        func shutter() async throws { shutters += 1 }
        func pressRecord() async throws {
            recordPresses += 1
            if reportsRecording { isRecording = !(isRecording ?? false) }
        }
    }

    func testRemoteAloneTriggersAndRecordsButSetsNothing() async throws {
        let remote = Remote()
        let camera = RemoteTriggerCamera(remote: remote, settings: nil)
        XCTAssertTrue(camera.isConnected)
        for setting in CameraSetting.allCases {
            XCTAssertNotNil(camera.capability(setting).unavailableReason)
        }
        do {
            try await camera.set(.iso, to: 400)
            XCTFail("the remote cannot set exposure")
        } catch {}
        try await camera.trigger()
        XCTAssertEqual(remote.shutters, 1)
        XCTAssertEqual(camera.framesTaken, 1)
        try await camera.setRecording(true)
        XCTAssertTrue(camera.isRecording)
        try await camera.setRecording(true)
        XCTAssertEqual(remote.recordPresses, 1)
        try await camera.setRecording(false)
        XCTAssertFalse(camera.isRecording)
        XCTAssertEqual(remote.recordPresses, 2)
    }

    func testRecordingStateIsAssumedWhenTheCameraSaysNothing() async throws {
        let remote = Remote()
        remote.reportsRecording = false
        let camera = RemoteTriggerCamera(remote: remote, settings: nil)
        camera.recordTimeout = .milliseconds(60)
        try await camera.setRecording(true)
        XCTAssertTrue(camera.isRecording)
        XCTAssertEqual(remote.recordPresses, 1)
    }

    func testSettingsGoToTheOtherCamera() async throws {
        let remote = Remote()
        let settings = SimCamera()
        try await settings.connect()
        let camera = RemoteTriggerCamera(remote: remote, settings: settings)
        XCTAssertNil(camera.capability(.iso).unavailableReason)
        try await camera.set(.iso, to: 400)
        XCTAssertEqual(settings.value(.iso), 400)
        XCTAssertEqual(camera.value(.iso), 400)
        try await camera.trigger()
        XCTAssertEqual(remote.shutters, 1)
        XCTAssertEqual(settings.framesTaken, 0)                     // the picture went through the remote
    }
}
