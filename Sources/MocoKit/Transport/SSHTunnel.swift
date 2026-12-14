import Foundation

/// What `ssh` is started with and how its complaints are read. Plain values, so it can be tested
/// without a camera. With "Access Authen." on, a Sony camera only accepts PTP/IP through an SSH
/// tunnel: log in with the user name and password the camera shows, forward a local port to the
/// camera's own port 15740. Connects to an A7C II (2026-12-14); other bodies are untried.
public enum SSHTunnelCommand {
    /// Name of the environment variable the password travels in. It is never put on the command line.
    public static let passwordVariable = "MOCO_SSH_PASSWORD"

    /// Arguments for `/usr/bin/ssh`. `extra` are algorithm options added after a failed first try.
    public static func arguments(host: String, user: String, sshPort: Int, localPort: Int, remotePort: Int,
                                 knownHosts: String, extra: [String] = []) -> [String] {
        var out = [
            "-N",                                                  // no remote command, only the tunnel
            "-F", "/dev/null",                                     // ignore the user's own ssh configuration
            "-L", "127.0.0.1:\(localPort):localhost:\(remotePort)",
            "-p", String(sshPort),
            "-o", "UserKnownHostsFile=\(knownHosts)",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "StrictHostKeyChecking=accept-new",              // trust on first use, refuse a changed key
            "-o", "PreferredAuthentications=keyboard-interactive,password",
            "-o", "PubkeyAuthentication=no",
            "-o", "NumberOfPasswordPrompts=1",
            "-o", "ConnectTimeout=10",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=15",
            "-o", "LogLevel=ERROR",
        ]
        for option in extra { out += ["-o", option] }
        out.append("\(user)@\(host)")
        return out
    }

    /// Environment that makes ssh ask the helper script for the password instead of a terminal.
    public static func environment(askpass: String, password: String) -> [String: String] {
        ["SSH_ASKPASS": askpass, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": "moco:0",
         passwordVariable: password, "PATH": "/usr/bin:/bin"]
    }

    /// The helper prints the password it finds in its environment; the script itself holds no secret.
    public static let askpassScript = "#!/bin/sh\nprintf '%s\\n' \"$\(passwordVariable)\"\n"

    /// Refuses names that ssh could read as an option or that cannot be a host or user.
    public static func problem(host: String, user: String) -> String? {
        func bad(_ text: String) -> Bool {
            text.isEmpty || text.hasPrefix("-") || text.contains { $0.isWhitespace || $0 == "@" || $0.isNewline }
        }
        if bad(host) { return "that is not a usable camera address" }
        if bad(user) { return "that is not a usable user name" }
        return nil
    }

    /// When ssh and the camera share no algorithm, ssh names what the camera offers.
    /// Returns the option that allows it, so the connection can be tried once more.
    public static func algorithmOption(fromError text: String) -> String? {
        let kinds = [("key exchange method", "KexAlgorithms"), ("host key type", "HostKeyAlgorithms"),
                     ("cipher", "Ciphers"), ("MAC", "MACs")]
        for line in text.split(whereSeparator: \.isNewline) {
            for (phrase, option) in kinds where line.contains("no matching \(phrase) found") {
                guard let offer = line.range(of: "Their offer: ") else { continue }
                let names = line[offer.upperBound...].trimmingCharacters(in: .whitespaces)
                let allowed = names.allSatisfy { $0.isLetter || $0.isNumber || "-@.,_".contains($0) }
                if !names.isEmpty, allowed { return "\(option)=+\(names)" }
            }
        }
        return nil
    }

    /// Turns what ssh wrote on its error output into one sentence for the user.
    public static func explain(_ text: String, host: String, knownHosts: String) -> String {
        let lower = text.lowercased()
        if lower.contains("host identification has changed") || lower.contains("host key verification failed") {
            return "the camera's SSH key is not the one Moco saved the first time. If the camera's network settings "
                + "were reset, delete \(knownHosts) and connect again."
        }
        if lower.contains("permission denied") || lower.contains("too many authentication failures") {
            return "the camera did not accept the user name and password. Use the ones shown on the camera under "
                + "Network > Network Option > Access Authen. Info."
        }
        if lower.contains("connection refused") {
            return "\(host) refused the SSH connection. Check that Access Authen. is on in the camera and that "
                + "remote shooting over the network is switched on."
        }
        if lower.contains("timed out") || lower.contains("no route to host") || lower.contains("network is unreachable") {
            return "\(host) did not answer. Check the address, and that the Mac and the camera are on the same network."
        }
        if lower.contains("could not resolve hostname") {
            return "\(host) is not a known address"
        }
        let last = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? "ssh ended without a message"
        return "ssh: \(last)"
    }
}

#if os(macOS)
import Darwin

/// A running `ssh` that forwards a local port to the camera's PTP/IP port.
public final class SSHTunnel: @unchecked Sendable {
    public let localPort: Int
    private let process: Process
    private let errors: ErrorText
    private let folder: URL

    private init(localPort: Int, process: Process, errors: ErrorText, folder: URL) {
        self.localPort = localPort
        self.process = process
        self.errors = errors
        self.folder = folder
    }

    /// Where Moco keeps the keys of cameras it has connected to.
    public static var knownHostsFile: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Moco", isDirectory: true).appendingPathComponent("known_hosts")
    }

    /// Starts ssh and waits until the tunnel accepts connections. The password is handed to ssh
    /// through its environment and is not written anywhere.
    public static func open(host: String, user: String, password: String, sshPort: Int = 22,
                            remotePort: Int = 15740, log: @escaping @Sendable (String) -> Void) async throws -> SSHTunnel {
        if let problem = SSHTunnelCommand.problem(host: host, user: user) { throw LinkError(problem) }
        let knownHosts = knownHostsFile
        try FileManager.default.createDirectory(at: knownHosts.deletingLastPathComponent(), withIntermediateDirectories: true)

        var extra: [String] = []
        while true {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("moco-ssh-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let askpass = folder.appendingPathComponent("askpass")
            try SSHTunnelCommand.askpassScript.write(to: askpass, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: askpass.path)

            let localPort = try freePort()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = SSHTunnelCommand.arguments(host: host, user: user, sshPort: sshPort, localPort: localPort,
                                                           remotePort: remotePort, knownHosts: knownHosts.path, extra: extra)
            process.environment = SSHTunnelCommand.environment(askpass: askpass.path, password: password)
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardError = pipe
            let errors = ErrorText()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil } else { errors.append(chunk) }
            }
            log("ssh: opening a tunnel to \(user)@\(host), port \(sshPort)" + (extra.isEmpty ? "" : " with \(extra.joined(separator: " "))"))
            try process.run()
            let tunnel = SSHTunnel(localPort: localPort, process: process, errors: errors, folder: folder)

            let deadline = Date().addingTimeInterval(20)
            while process.isRunning, Date() < deadline {
                if canConnect(localPort) {
                    log("ssh: tunnel is up on local port \(localPort)")
                    return tunnel
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            let stillRunning = process.isRunning
            tunnel.close()
            try? await Task.sleep(for: .milliseconds(100))            // let the last error lines arrive
            let text = errors.text
            for line in text.split(whereSeparator: \.isNewline) { log("ssh: \(line)") }
            if stillRunning { throw LinkError("the SSH tunnel to \(host) did not come up within 20 s") }
            // An old camera may only offer algorithms that current ssh has switched off: allow what it names, once each.
            if let option = SSHTunnelCommand.algorithmOption(fromError: text), !extra.contains(option), extra.count < 4 {
                extra.append(option)
                continue
            }
            throw LinkError(SSHTunnelCommand.explain(text, host: host, knownHosts: knownHosts.path))
        }
    }

    public var isRunning: Bool { process.isRunning }

    /// What ssh has written on its error output so far.
    public var errorText: String { errors.text }

    public func close() {
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: folder)
    }

    deinit { close() }

    /// Asks the system for a local port nobody is using.
    private static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LinkError("no local port available") }
        defer { Darwin.close(fd) }
        var address = loopback(port: 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(fd, generic, length) == 0 && getsockname(fd, generic, &length) == 0
            }
        }
        guard bound else { throw LinkError("no local port available") }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    /// True once something listens on the local port, which ssh only does after logging in.
    private static func canConnect(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var address = loopback(port: port)
        return withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                connect(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    private static func loopback(port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        return address
    }
}

/// Collects ssh's error output as it arrives.
private final class ErrorText: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
