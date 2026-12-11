import Foundation

/// The `substrate-builds` block an agent puts at the end of its reply (the Substrate relay's SessionStart hook
/// tells it to): what the turn changed, and for each app or web preview of the project whether the turn
/// rebuilt it and where to get it. The text comes from an agent, so a link is used only when it is a plain
/// https address (http too for a preview).
public struct TurnBuilds: Codable, Equatable, Sendable {
    public struct Target: Codable, Equatable, Sendable, Identifiable {
        public let name: String
        public let kind: String        // app | web
        public let platform: String?   // ios | visionos | macos | android
        public let status: String      // built | failed | unchanged
        public let version: String?
        public let build: String?
        public let install: String?
        public let build_url: String?
        public let url: String?
        public let note: String?
        public let icon: String?
        /// Two targets can share a name (an app for two devices): the kind and the device tell them apart.
        public var id: String { [name, kind, platform ?? ""].joined(separator: "|") }

        private static func link(_ s: String?, schemes: Set<String>) -> URL? {
            guard let s, let u = URL(string: s), let scheme = u.scheme?.lowercased(), schemes.contains(scheme), u.host?.isEmpty == false else { return nil }
            return u
        }
        public var installLink: URL? { Self.link(install, schemes: ["https"]) }
        public var previewLink: URL? { Self.link(url, schemes: ["https", "http"]) }
        /// Where the id of the build now behind the install link is read: https, and on the install link's host only.
        public var buildLink: URL? {
            guard let u = Self.link(build_url, schemes: ["https"]), u.host == installLink?.host else { return nil }
            return u
        }
        /// The app's icon: https, and on the host of the install link or the preview only (no call to a third host).
        public var iconLink: URL? {
            guard let u = Self.link(icon, schemes: ["https"]), u.host == installLink?.host || u.host == previewLink?.host else { return nil }
            return u
        }
        /// An iOS manifest: the system installs it without a browser.
        public var isManifest: Bool { installLink?.pathExtension.lowercased() == "plist" }

        /// What a tap opens on `device` (ios, visionos or macos), or nil when the build is for another kind of device.
        public func installAction(on device: String) -> URL? {
            guard let link = installLink, platform == nil || platform == "" || platform == device else { return nil }
            guard isManifest else { return link }
            guard device != "macos" else { return nil }
            var c = URLComponents()
            c.scheme = "itms-services"; c.host = ""; c.path = "/"
            c.queryItems = [URLQueryItem(name: "action", value: "download-manifest"), URLQueryItem(name: "url", value: link.absoluteString)]
            return c.url
        }

        /// "1.4.0 · 4c2922b", or the host of a preview.
        public var meta: String {
            if kind == "web" { return previewLink?.host ?? "" }
            return [version, build].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    public let changes: [String]?
    public let targets: [Target]

    /// The targets the turn acted on.
    public var news: [Target] { targets.filter { $0.status == "built" || $0.status == "failed" } }

    static let fence = "```substrate-builds"

    /// The block, and the reply without it. A block that does not read, or has no end, stays in the reply as the agent wrote it.
    public static func split(_ text: String) -> (builds: TurnBuilds?, rest: String) {
        guard let open = text.range(of: fence, options: .backwards) else { return (nil, text) }
        let after = text[open.upperBound...]
        guard let close = after.range(of: "```"), let b = try? JSONDecoder().decode(TurnBuilds.self, from: Data(after[..<close.lowerBound].utf8)) else { return (nil, text) }
        return (b, (String(text[..<open.lowerBound]) + String(after[close.upperBound...])).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The id a build address answered, when it is one: a short token, no markup.
    public static func buildID(_ body: String) -> String? {
        let s = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-+".contains($0)) }
        return ok ? s : nil
    }
}
