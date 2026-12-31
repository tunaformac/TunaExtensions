import Foundation
import Security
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

/// An attached disk image. Cleanup uses the device, because another volume can take over a mount path.
struct AttachedImage: Equatable, Sendable {
  var device: String
  var mountPoints: [URL]
}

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

  /// Reads `hdiutil attach -plist`: the whole image's device, which it lists first, and every volume it
  /// mounted. An image can attach without mounting any.
  static func attachedImage(fromAttachPlist data: Data) throws -> AttachedImage {
    guard
      let root = try PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let entities = root["system-entities"] as? [[String: Any]]
    else { throw InstallerError.unreadableToolOutput("hdiutil attach") }
    let devices = entities.compactMap { $0["dev-entry"] as? String }
    guard let device = devices.first(where: { $0.hasPrefix("/dev/") }) else {
      throw InstallerError.unreadableToolOutput("hdiutil attach")
    }
    let mountPoints = entities.compactMap { entity -> URL? in
      guard let path = entity["mount-point"] as? String, !path.isEmpty else { return nil }
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    return AttachedImage(device: device, mountPoints: mountPoints)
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

/// How the app itself is signed. Read from the Security framework, because the messages of `codesign`
/// contain the app's file name, which could imitate any answer.
enum SignatureKind: Equatable, Sendable {
  case unsigned
  /// Signed, but with no certificate.
  case adHoc
  case certificate
  case unreadable

  static func of(_ app: URL) -> SignatureKind {
    var code: SecStaticCode?
    var information: CFDictionary?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(
        code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
      let values = information as? [String: Any]
    else { return .unreadable }
    // Security leaves the identifier out only for unsigned code.
    guard values[kSecCodeInfoIdentifier as String] != nil else { return .unsigned }
    guard let flags = values[kSecCodeInfoFlags as String] as? UInt32 else { return .unreadable }
    return flags & SecCodeSignatureFlags.adhoc.rawValue != 0 ? .adHoc : .certificate
  }
}

enum AssessmentParser {
  /// Combines the kind of signature, whether `codesign --verify --deep --strict` succeeded, and
  /// `spctl --assess --raw --type execute`.
  static func assessment(
    signature: SignatureKind, codesign: CLIProcessResult, spctl: CLIProcessResult
  ) -> Assessment {
    // Only a wholly unsigned app may fail this. A signed one with a damaged part may not.
    if signature == .unreadable || (signature != .unsigned && !codesign.succeeded) {
      return .refused(reason: "The app is damaged or its signature is invalid")
    }
    let answer = gatekeeper(spctl.standardOutput)
    if spctl.exitCode == 0, answer?.accepted == true {
      return .trusted(source: answer?.source ?? "Accepted by macOS")
    }
    if spctl.standardError.localizedCaseInsensitiveContains("revoked") {
      return .refused(reason: "The developer's certificate was revoked")
    }
    guard spctl.exitCode == 3, let answer, !answer.accepted else {
      return .refused(reason: "macOS couldn't check the app")
    }
    // Only these answers mean "macOS doesn't know this developer". Anything else it rejects is
    // refused, so an unexpected answer never becomes an install.
    switch (signature, answer.source) {
    case (.unsigned, "no usable signature"): return .unidentified(reason: "not signed")
    case (.adHoc, nil), (.adHoc, "no usable signature"):
      return .unidentified(reason: "ad-hoc signed")
    case (.certificate, "Unnotarized Developer ID"): return .unidentified(reason: "not notarized")
    default:
      return .refused(reason: "macOS rejected the app (\(answer.source ?? "no reason given"))")
    }
  }

  /// The property list `spctl --raw` prints, whose fields don't mix with the app's file name.
  private static func gatekeeper(_ output: String) -> (accepted: Bool, source: String?)? {
    guard
      let root = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil)
        as? [String: Any],
      let accepted = root["assessment:verdict"] as? Bool
    else { return nil }
    let authority = root["assessment:authority"] as? [String: Any]
    return (accepted, authority?["assessment:authority:source"] as? String)
  }
}
