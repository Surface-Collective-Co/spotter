// Spotter release helper: the update signing key, signatures and the update feed (appcast).
//   swift scripts/update-tool.swift keygen            make the signing key (once, on the release Mac)
//   swift scripts/update-tool.swift pubkey            print the public half (goes in release.env)
//   swift scripts/update-tool.swift appcast <zip> <version> <build> <download-url> <out.xml> [min-macOS]
// The private key lives outside the repo, in ~/.config/spotter/update-signing-key (or
// $SPOTTER_UPDATE_KEY). Spotter checks every update against the public key before installing it
// (Sparkle's EdDSA check), so only releases made on this Mac can install.
import CryptoKit
import Foundation

let keyPath = ProcessInfo.processInfo.environment["SPOTTER_UPDATE_KEY"]
    ?? (NSHomeDirectory() as NSString).appendingPathComponent(".config/spotter/update-signing-key")

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

func loadKey() -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOfFile: keyPath, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { fail("No update signing key at \(keyPath). Run: swift scripts/update-tool.swift keygen") }
    return key
}

func xmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "keygen":
    if FileManager.default.fileExists(atPath: keyPath) { fail("A key already exists at \(keyPath); not replacing it.") }
    let key = Curve25519.Signing.PrivateKey()
    try FileManager.default.createDirectory(atPath: (keyPath as NSString).deletingLastPathComponent,
                                            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    FileManager.default.createFile(atPath: keyPath, contents: (key.rawRepresentation.base64EncodedString() + "\n").data(using: .utf8),
                                   attributes: [.posixPermissions: 0o600])
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "pubkey":
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case "appcast":
    let a = Array(args.dropFirst())
    guard a.count >= 5 else { fail("usage: appcast <zip> <version> <build> <download-url> <out.xml> [min-macOS]") }
    let (zip, version, build, url, out) = (a[0], a[1], a[2], a[3], a[4])
    let minOS = a.count > 5 ? a[5] : "14.0"
    guard let data = FileManager.default.contents(atPath: zip) else { fail("Can't read \(zip)") }
    let key = loadKey()
    let signature = try key.signature(for: data).base64EncodedString()
    guard key.publicKey.isValidSignature(Data(base64Encoded: signature)!, for: data) else { fail("Signature check failed") }
    let date = { () -> String in
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"; return f.string(from: Date())
    }()
    let xml = """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>Spotter</title>
        <item>
          <title>Version \(xmlEscape(version))</title>
          <pubDate>\(date)</pubDate>
          <sparkle:version>\(xmlEscape(build))</sparkle:version>
          <sparkle:shortVersionString>\(xmlEscape(version))</sparkle:shortVersionString>
          <sparkle:minimumSystemVersion>\(xmlEscape(minOS))</sparkle:minimumSystemVersion>
          <enclosure url="\(xmlEscape(url))" length="\(data.count)" type="application/octet-stream" sparkle:edSignature="\(signature)"/>
        </item>
      </channel>
    </rss>

    """
    try xml.write(toFile: out, atomically: true, encoding: .utf8)
    print("Wrote \(out) for version \(version) (build \(build)), \(data.count) bytes")
default:
    fail("usage: update-tool.swift keygen | pubkey | appcast …")
}
