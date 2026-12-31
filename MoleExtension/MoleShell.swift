import AppKit
import Foundation
import TunaKit

struct MoleOutput: Equatable, Sendable {
  var exitCode: Int32
  var output: String
  var errors: String

  var succeeded: Bool { exitCode == 0 }
  var everything: String { [output, errors].filter { !$0.isEmpty }.joined(separator: "\n") }
}

enum MoleError: LocalizedError, Equatable {
  case notInstalled
  case badPath(String)
  case launchFailed(String)
  case timedOut
  case failed(String)
  case unreadable(String)

  var errorDescription: String? {
    switch self {
    case .notInstalled: "Mole isn't installed."
    case .badPath(let path): "There is no program at \(path). Check the Mole path in the extension's settings."
    case .launchFailed(let message): "Mole didn't start. \(message)"
    case .timedOut: "Mole took too long and was stopped."
    case .failed(let message): message
    case .unreadable(let what): "Mole's answer about \(what) couldn't be read. Try updating Mole."
    }
  }
}

enum MoleLocator {
  static var defaultPaths: [String] {
    ["/opt/homebrew/bin/mo", "/usr/local/bin/mo", NSHomeDirectory() + "/.local/bin/mo"]
  }

  /// A path set by the user is used or reported, never silently replaced.
  static func locate(
    custom: String, candidates: [String] = defaultPaths,
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) throws -> String {
    if !custom.isEmpty {
      guard custom.hasPrefix("/"), isExecutable(custom) else { throw MoleError.badPath(custom) }
      return custom
    }
    guard let found = candidates.first(where: isExecutable) else { throw MoleError.notInstalled }
    return found
  }
}

enum MoleInstaller {
  static func homebrew(
    isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> String? {
    ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: isExecutable)
  }

  /// The install command from Mole's README, for a Mac without Homebrew.
  static let script = [
    "/bin/bash", "-c",
    "set -o pipefail; curl -fsSL https://raw.githubusercontent.com/tw93/mole/main/install.sh | bash",
  ]
}

/// Runs `mo`. TunaKit's async runner changed its signature in 1.25 and `runSync` can't be stopped or
/// report progress, so this uses `Process` directly.
enum MoleShell {
  static func environment(for executable: String) -> [String: String] {
    let own = (executable as NSString).deletingLastPathComponent
    var environment = [
      "HOME": NSHomeDirectory(),
      "USER": NSUserName(),
      "LOGNAME": NSUserName(),
      "SHELL": "/bin/zsh",
      "TERM": "xterm",
      "LANG": "en_US.UTF-8",
      "NO_COLOR": "1",
      "TMPDIR": NSTemporaryDirectory(),
    ]
    environment["PATH"] = ([own] + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
      .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
      .joined(separator: ":")
    return environment
  }

  /// `onOutput` gets everything printed so far, each time there is more.
  static func run(
    _ executable: String, _ arguments: [String], timeout: TimeInterval,
    onOutput: (@Sendable (String) -> Void)? = nil
  ) async throws -> MoleOutput {
    let job = MoleJob()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(
            with: Result {
              try job.run(executable, arguments, timeout: timeout, onOutput: onOutput)
            })
        }
      }
    } onCancel: {
      job.stop(CancellationError())
    }
  }
}

/// One running command. It is stopped together with the tools it started.
private final class MoleJob: @unchecked Sendable {
  private let lock = NSLock()
  private let process = Process()
  private var isRunning = false
  private var stopReason: Error?
  private var output = Data()
  private var errors = Data()

  func run(
    _ executable: String, _ arguments: [String], timeout: TimeInterval,
    onOutput: (@Sendable (String) -> Void)?
  ) throws -> MoleOutput {
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = MoleShell.environment(for: executable)
    process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    // No input: Mole then knows there is no terminal, and never waits for a key.
    process.standardInput = FileHandle.nullDevice
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = errorPipe
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }

    try lock.withLock {
      if let stopReason { throw stopReason }
      do { try process.run() } catch {
        throw MoleError.launchFailed(error.localizedDescription)
      }
      isRunning = true
    }

    let readers = DispatchGroup()
    read(outputPipe, in: readers) { [self] data in
      let text = lock.withLock {
        output.append(data)
        return onOutput == nil ? "" : String(decoding: output, as: UTF8.self)
      }
      onOutput?(text)
    }
    read(errorPipe, in: readers) { [self] data in lock.withLock { errors.append(data) } }

    if exited.wait(timeout: .now() + timeout) == .timedOut {
      stop(MoleError.timedOut)
      exited.wait()
    }
    lock.withLock { isRunning = false }
    // Something Mole left running can keep the pipes open; don't wait for it.
    _ = readers.wait(timeout: .now() + 1)

    return try lock.withLock {
      if let stopReason { throw stopReason }
      return MoleOutput(
        exitCode: process.terminationStatus,
        output: String(decoding: output, as: UTF8.self),
        errors: String(decoding: errors, as: UTF8.self))
    }
  }

  private func read(
    _ pipe: Pipe, in group: DispatchGroup, handler: @escaping @Sendable (Data) -> Void
  ) {
    let handle = pipe.fileHandleForReading
    DispatchQueue.global(qos: .userInitiated).async(group: group) {
      while true {
        let data = handle.availableData
        if data.isEmpty { return }
        handler(data)
      }
    }
  }

  func stop(_ reason: Error) {
    let shouldSignal = lock.withLock {
      if stopReason == nil { stopReason = reason }
      return isRunning
    }
    guard shouldSignal else { return }
    signal(SIGTERM)
    DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [self] in
      if lock.withLock({ isRunning }) { signal(SIGKILL) }
    }
  }

  private func signal(_ number: Int32) {
    let pid = process.processIdentifier
    guard pid > 0 else { return }
    // Foundation starts each command in its own process group.
    kill(getpgid(pid) == pid ? -pid : pid, number)
  }
}

/// Opens a `mo` command in the user's terminal, for the steps that need a password or a key press.
/// A `.command` file does this without permission to control Terminal.
enum MoleTerminal {
  static func script(executable: String, arguments: [String]) -> String {
    let command = ([executable] + arguments).map(quoted).joined(separator: " ")
    return "#!/bin/zsh\n/bin/rm -f -- \"$0\"\ncd ~\nclear\n\(command)\n"
  }

  static func quoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  static func open(executable: String, arguments: [String]) throws {
    let folder = RuntimeEnvironment.cachesDirectory()
      .appendingPathComponent(MoleSettings.bundleIdentifier, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("Mole-\(UUID().uuidString.prefix(8)).command")
    try Data(script(executable: executable, arguments: arguments).utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    guard NSWorkspace.shared.open(file) else {
      try? FileManager.default.removeItem(at: file)
      throw MoleError.failed("No terminal app opened.")
    }
  }
}
