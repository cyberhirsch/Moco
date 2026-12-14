import Foundation

/// Remembers the camera's Wi-Fi login between launches.
///
/// The file is `~/Library/Application Support/Moco/camera-login.json`, readable by this user only.
/// It is outside the project folder, and its name is in `.gitignore` as well, so a copy that ends
/// up in the project is not committed either. The password is stored as plain text: it protects
/// one camera on a local network, and the Keychain would ask again after every rebuild of an
/// unsigned development build.
enum CameraLogin {
    private struct Entry: Codable {
        var host: String
        var user: String
        var password: String
    }

    private static var file: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Moco", isDirectory: true)
            .appendingPathComponent("camera-login.json")
    }

    /// The remembered password for this camera and user, if there is one.
    static func password(host: String, user: String) -> String? {
        guard let file, let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.host == host, entry.user == user else { return nil }
        return entry.password
    }

    static func remember(host: String, user: String, password: String) {
        guard let file, let data = try? JSONEncoder().encode(Entry(host: host, user: user, password: password)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
