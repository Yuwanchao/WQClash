#!/usr/bin/env swift
import CryptoKit
import Foundation

struct Manifest: Codable {
    let version: String
    let build: Int
    let publishedAt: String
    let minimumSystemVersion: String
    let downloadURL: String
    let sha256: String
    let size: Int
    let signature: String
    let signatureV2: String
    let notes: String
}

func normalizeNotes(_ raw: String) -> String {
    raw
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("sign-release error: " + message + "\n").utf8))
    exit(1)
}

var appPath = "WQClash.app"
var zipPath = "WQClash-macOS.zip"
var outputPath = "appcast.json"
var repo = ProcessInfo.processInfo.environment["GITHUB_REPOSITORY"] ?? "Yuwanchao/WQClash"
var tagOverride: String? = nil
var notesText = ""
var notesFilePath: String? = nil
var keyFilePath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/wqclash/update_ed25519_private.key").path

var args = Array(CommandLine.arguments.dropFirst())
var i = 0
while i < args.count {
    let arg = args[i]
    func nextValue() -> String {
        guard i + 1 < args.count else { fail("Missing value for \(arg)") }
        i += 1
        return args[i]
    }
    switch arg {
    case "--app": appPath = nextValue()
    case "--zip": zipPath = nextValue()
    case "--output": outputPath = nextValue()
    case "--repo": repo = nextValue()
    case "--tag": tagOverride = nextValue()
    case "--notes": notesText = nextValue()
    case "--notes-file": notesFilePath = nextValue()
    case "--key-file": keyFilePath = nextValue()
    default: fail("Unknown argument: \(arg)")
    }
    i += 1
}

if let notesFilePath, let loaded = try? String(contentsOfFile: notesFilePath, encoding: .utf8) {
    notesText = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
}

let plistURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Info.plist")
guard let plistData = try? Data(contentsOf: plistURL),
      let rawPlist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
      let plist = rawPlist as? [String: Any] else {
    fail("Cannot read \(plistURL.path)")
}

guard let version = (plist["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !version.isEmpty,
      let buildRaw = (plist["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      let build = Int(buildRaw), build > 0 else {
    fail("Invalid version/build in \(plistURL.path)")
}
let minSystem = ((plist["LSMinimumSystemVersion"] as? String) ?? "14.0").trimmingCharacters(in: .whitespacesAndNewlines)
let embeddedPubB64 = (plist["WQClashUpdatePublicKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

let zipURL = URL(fileURLWithPath: zipPath)
guard let zipAttrs = try? FileManager.default.attributesOfItem(atPath: zipURL.path),
      let size = (zipAttrs[.size] as? NSNumber)?.intValue, size > 0 else {
    fail("Archive not found or empty at \(zipURL.path)")
}

let handle = try FileHandle(forReadingFrom: zipURL)
var hasher = SHA256()
while autoreleasepool(invoking: {
    guard let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty else { return false }
    hasher.update(data: chunk)
    return true
}) {}
try? handle.close()
let sha256 = hasher.finalize().map { String(format: "%02x", $0) }.joined()

let envKey = ProcessInfo.processInfo.environment["WQCLASH_UPDATE_PRIVATE_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)
let rawKeyB64: String
if let envKey, !envKey.isEmpty {
    rawKeyB64 = envKey
} else if let fileKey = try? String(contentsOfFile: keyFilePath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
          !fileKey.isEmpty {
    rawKeyB64 = fileKey
} else {
    fail("Ed25519 private key not provided in WQCLASH_UPDATE_PRIVATE_KEY or \(keyFilePath)")
}

guard let privData = Data(base64Encoded: rawKeyB64),
      let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: privData) else {
    fail("Invalid base64 Ed25519 private key")
}

if let embeddedPubB64, !embeddedPubB64.isEmpty {
    let derivedPubB64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
    guard derivedPubB64 == embeddedPubB64 else {
        fail("Private key does not match WQClashUpdatePublicKey embedded in \(appPath) (\(embeddedPubB64))")
    }
}

let tag = tagOverride ?? "v\(version)"
let zipName = zipURL.lastPathComponent
let downloadURL = "https://github.com/\(repo)/releases/download/\(tag)/\(zipName)".trimmingCharacters(in: .whitespacesAndNewlines)

let iso = ISO8601DateFormatter()
iso.formatOptions = [.withInternetDateTime]
let publishedAt = iso.string(from: Date())

let normalizedInputNotes = normalizeNotes(notesText)
let finalizedNotes = normalizedInputNotes.isEmpty
    ? "WQClash \(version) (Build \(build)) — Apple Silicon 原生更新"
    : normalizedInputNotes
let notesDigest = SHA256.hash(data: Data(normalizeNotes(finalizedNotes).utf8))
    .map { String(format: "%02x", $0) }
    .joined()

let canonical = [
    "wqclash-update-v1",
    version,
    String(build),
    minSystem,
    downloadURL,
    sha256,
    String(size)
].joined(separator: "\n")

let canonicalV2 = [
    "wqclash-update-v2",
    version,
    String(build),
    publishedAt,
    minSystem,
    downloadURL,
    sha256,
    String(size),
    notesDigest
].joined(separator: "\n")

let sigB64 = try privateKey.signature(for: Data(canonical.utf8)).base64EncodedString()
let sigV2B64 = try privateKey.signature(for: Data(canonicalV2.utf8)).base64EncodedString()

let manifest = Manifest(
    version: version,
    build: build,
    publishedAt: publishedAt,
    minimumSystemVersion: minSystem,
    downloadURL: downloadURL,
    sha256: sha256,
    size: size,
    signature: sigB64,
    signatureV2: sigV2B64,
    notes: finalizedNotes
)

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
let json = try encoder.encode(manifest) + Data("\n".utf8)
try json.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
print("Signed \(outputPath): v\(version) (\(build)) · sha256=\(sha256) · size=\(size)")
