// Verify the release against the public key that installed clients trust.
import CryptoKit
import Foundation

func verify(plist: URL, feed: URL, archive: URL) throws {
    let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
    guard let key = info?["SUPublicEDKey"] as? String, let publicBytes = Data(base64Encoded: key),
          let build = info?["CFBundleVersion"] as? String,
          let version = info?["CFBundleShortVersionString"] as? String,
          let repository = info?["GitHubRepository"] as? String else {
        throw CheckError("Missing release identity in Info.plist")
    }
    let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    let xml = try XMLDocument(contentsOf: feed, options: [.nodeLoadExternalEntitiesNever])
    let items = try xml.nodes(forXPath: "/rss/channel/item").compactMap { $0 as? XMLElement }
    let matches = items.filter {
        $0.elements(forLocalName: "version", uri: sparkle).first?.stringValue == build
    }
    let expectedURL = "https://github.com/\(repository)/releases/download/v\(version)/\(archive.lastPathComponent)"
    let data = try Data(contentsOf: archive, options: .mappedIfSafe)
    guard matches.count == 1, let item = matches.first,
          item.elements(forLocalName: "shortVersionString", uri: sparkle).first?.stringValue == version,
          let enclosure = item.elements(forName: "enclosure").first,
          enclosure.attribute(forName: "url")?.stringValue == expectedURL,
          enclosure.attribute(forName: "length")?.stringValue == String(data.count),
          let signature = enclosure.attribute(forLocalName: "edSignature", uri: sparkle)?.stringValue,
          let bytes = Data(base64Encoded: signature),
          try Curve25519.Signing.PublicKey(rawRepresentation: publicBytes).isValidSignature(bytes, for: data)
    else { throw CheckError("Release enclosure or archive does not match the version and public key in Info.plist") }
}

struct CheckError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
do {
    guard paths.count == 3 else { throw CheckError("Usage: verify-enclosure.swift Info.plist appcast.xml archive.zip") }
    try verify(plist: paths[0], feed: paths[1], archive: paths[2])
    print("Verified the release archive against the app's update public key.")
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
