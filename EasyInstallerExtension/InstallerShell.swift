import Foundation
import TunaKit

/// Runs the macOS command-line tools Easy Installer relies on. Tests replace it with a fake.
protocol InstallerShell: Sendable {
  func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws
    -> CLIProcessResult
}

/// Uses `runSync` on a background queue: the async `CLIProcessRunner.run` has a different signature in
/// TunaKit 1.25, so an extension built against 1.22 that calls it doesn't load there. A tool that has
/// started runs to its end or its timeout; `Installer` checks for cancellation between tools.
struct LiveInstallerShell: InstallerShell {
  func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws
    -> CLIProcessResult
  {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(
          with: Result {
            try CLIProcessRunner.runSync(
              // Empty input, so a tool that unexpectedly asks a question reads end-of-file and stops.
              CLIProcessRequest(
                executablePath: executable, arguments: arguments, standardInput: Data(),
                timeout: timeout))
          })
      }
    }
  }
}

/// The tools, by absolute path, so a `PATH` entry can never substitute another program.
enum Tool {
  static let hdiutil = "/usr/bin/hdiutil"
  static let ditto = "/usr/bin/ditto"
  static let spctl = "/usr/sbin/spctl"
  static let codesign = "/usr/bin/codesign"
  static let xattr = "/usr/bin/xattr"
}

enum Timeouts {
  /// Also for verifying the image's checksum, which takes a while for large images.
  static let attach: TimeInterval = 300
  static let detach: TimeInterval = 60
  static let copy: TimeInterval = 600
  static let assess: TimeInterval = 120
  static let quick: TimeInterval = 30
}

// MARK: - Disk images

struct DiskImageInfo: Equatable, Sendable {
  var hasLicenseAgreement: Bool
  var isEncrypted: Bool
}

enum DiskImageParser {
  /// Reads `hdiutil imageinfo -plist`. Missing keys count as absent.
  static func imageInfo(fromPlist data: Data) throws -> DiskImageInfo {
    guard
      let root = try PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { throw InstallerError.unreadableToolOutput("hdiutil imageinfo") }
    let properties = root["Properties"] as? [String: Any] ?? [:]
    return DiskImageInfo(
      hasLicenseAgreement: properties["Software License Agreement"] as? Bool ?? false,
      isEncrypted: properties["Encrypted"] as? Bool ?? false
    )
  }

  /// Reads `hdiutil isencrypted -plist`. Run it before `imageinfo`, which asks for the password of
  /// an encrypted image and waits.
  static func isEncrypted(fromPlist data: Data) throws -> Bool {
    guard
      let root = try PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { throw InstallerError.unreadableToolOutput("hdiutil isencrypted") }
    return root["encrypted"] as? Bool ?? false
  }

  /// The mount points `hdiutil attach -plist` reports, in order.
  static func mountPoints(fromAttachPlist data: Data) throws -> [URL] {
    guard
      let root = try PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let entities = root["system-entities"] as? [[String: Any]]
    else { throw InstallerError.unreadableToolOutput("hdiutil attach") }
    return entities.compactMap { entity in
      guard let path = entity["mount-point"] as? String, !path.isEmpty else { return nil }
      return URL(fileURLWithPath: path, isDirectory: true)
    }
  }

  /// `hdiutil` prints its plist on standard output, sometimes after warnings. Keep the plist only.
  static func plistData(from output: String) -> Data {
    guard let start = output.range(of: "<?xml") else { return Data(output.utf8) }
    return Data(output[start.lowerBound...].utf8)
  }
}

// MARK: - Gatekeeper

/// What the Gatekeeper check said about an app.
enum Assessment: Equatable, Sendable {
  /// macOS accepts it: notarized, from the App Store, or from Apple.
  case trusted(source: String)
  /// macOS would block it because it can't identify the developer. It can be allowed on request.
  case unidentified(reason: String)
  /// Damaged, revoked, or rejected for a reason that is not just an unknown developer.
  case refused(reason: String)

  var allowsInstall: Bool {
    if case .refused = self { return false }
    return true
  }

  var summary: String {
    switch self {
    case .trusted(let source): return source
    case .unidentified(let reason): return "Unidentified developer (\(reason))"
    case .refused(let reason): return reason
    }
  }
}

enum AssessmentParser {
  /// Combines `codesign --verify --deep --strict` and `spctl --assess -vv --type execute`.
  static func assessment(codesign: CLIProcessResult, spctl: CLIProcessResult) -> Assessment {
    let unsigned = isUnsigned(codesign)
    if !codesign.succeeded && !unsigned {
      return .refused(reason: "The app is damaged or its signature is invalid")
    }

    let spctlText = spctl.standardError + "\n" + spctl.standardOutput
    let source = value(of: "source", in: spctlText)
    if spctl.exitCode == 0 {
      return .trusted(source: source ?? "Accepted by macOS")
    }
    if spctlText.localizedCaseInsensitiveContains("revoked") {
      return .refused(reason: "The developer's certificate was revoked")
    }
    if unsigned {
      return .unidentified(reason: "not signed")
    }
    // Only these `spctl` sources mean "macOS doesn't know this developer". Anything else it
    // rejects is refused, so an unexpected answer never becomes an install.
    switch source {
    case "Unnotarized Developer ID": return .unidentified(reason: "not notarized")
    case "no usable signature": return .unidentified(reason: "not signed")
    case nil where codesign.succeeded && spctl.exitCode == 3:
      // An ad-hoc signature: intact, but from no identifiable developer.
      return .unidentified(reason: "ad-hoc signed")
    default:
      return .refused(reason: "macOS rejected the app (\(source ?? "no reason given"))")
    }
  }

  static func isUnsigned(_ codesign: CLIProcessResult) -> Bool {
    (codesign.standardError + codesign.standardOutput).contains("code object is not signed at all")
  }

  static func value(of key: String, in text: String) -> String? {
    for line in text.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("\(key)=") {
        let value = trimmed.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
      }
    }
    return nil
  }
}
