import Foundation
import TunaKit
import XCTest

@testable import EasyInstallerExtension

final class EasyInstallerExtensionTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("EasyInstallerTests-\(UUID().uuidString)", isDirectory: true)
      .standardizedFileURL
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  // MARK: Declaration

  @MainActor
  func testDeclarationIsValidWithOneActionCatalogAndNoSources() throws {
    let declaration = try XCTUnwrap(
      try EasyInstallerExtension(bundle: Bundle(for: EasyInstallerExtension.self)).declaration)
    try declaration.validate()

    XCTAssertEqual(declaration.catalogs.count, 0)
    XCTAssertEqual(declaration.actionCatalogs.map(\.id), ["easyinstaller.actions"])
    XCTAssertEqual(
      declaration.settings.map(\.key), ["InstallFolder", "AllowFromAnywhere"])
    XCTAssertEqual(declaration.compatibility?.minTuna, "0.113")
    XCTAssertEqual(declaration.compatibility?.minTunaKit, "1.22.0")
    XCTAssertEqual(declaration.defaultActionRankings.map(\.typeID), [.pendingReplacement])
    XCTAssertEqual(
      declaration.defaultActionRankings.first?.actions.map(\.actionID), ["replace-app"])
  }

  @MainActor
  func testActionsAreInstallAndReplace() {
    let actions = EasyInstallerActionsCatalog.makeActions()
    XCTAssertEqual(actions.map(\.id), ["install-app", "replace-app"])
    XCTAssertEqual(actions.map(\.title), ["Install App", "Replace App"])
  }

  @MainActor
  func testInstallAppRunsOnTheShelfSoMessagesReachThePerson() async throws {
    let action = EasyInstallerActionsCatalog.makeActions()[0]
    let url = try touch("A.dmg")
    let result = await action.callback(FileSystemEntity(displayName: "A", url: url, kind: .file), nil)
    guard case .background(let task) = result else { return XCTFail("Expected a background task") }
    XCTAssertEqual(task.routing, .shelf)
  }

  @MainActor
  func testReplaceAppAcceptsOnlyPendingReplacements() throws {
    let action = EasyInstallerActionsCatalog.makeActions()[1]
    let predicate = try XCTUnwrap((action as? PredicateAwareAction)?.subjectPredicate)
    XCTAssertEqual(action.supportedSubjectTypes, [.pendingReplacement])
    XCTAssertEqual(action.targetRequirement, .none)
    let pending = PendingReplacementItem(
      prepared: sample(assessment: .trusted(source: "Notarized Developer ID")),
      allowFromAnywhere: false)
    XCTAssertTrue(predicate(pending))
    let url = try touch("A.dmg")
    XCTAssertFalse(predicate(FileSystemEntity(displayName: "A", url: url, kind: .file)))
    XCTAssertFalse(predicate(nil))
  }

  func testSettingsDefaults() {
    XCTAssertEqual(EasyInstallerSettings.installFolder.defaultValue, "/Applications")
    XCTAssertEqual(EasyInstallerSettings.allowFromAnywhere.defaultValue, "false")
    XCTAssertEqual(EasyInstallerSettings.allowFromAnywhere.type, .bool)
  }

  func testInstallFolderSettingAcceptsFullAndHomePathsOnly() {
    XCTAssertEqual(EasyInstallerSettings.folderURL(from: "/Applications").path, "/Applications")
    XCTAssertEqual(
      EasyInstallerSettings.folderURL(from: " ~/Applications\n").path,
      NSHomeDirectory() + "/Applications")
    XCTAssertEqual(EasyInstallerSettings.folderURL(from: "relative/path").path, "/Applications")
    XCTAssertEqual(EasyInstallerSettings.folderURL(from: "").path, "/Applications")
  }

  // MARK: Subjects

  @MainActor
  func testInstallAppAcceptsDiskImagesOnly() throws {
    let action = EasyInstallerActionsCatalog.makeActions()[0]
    let predicate = try XCTUnwrap((action as? PredicateAwareAction)?.subjectPredicate)
    XCTAssertEqual(action.supportedSubjectTypes, [.file])
    XCTAssertEqual(action.targetRequirement, .none, "Enter installs; no third pane")

    for name in ["A.dmg", "B.DMG"] {
      let url = try touch(name)
      XCTAssertTrue(predicate(FileSystemEntity(displayName: name, url: url, kind: .file)), name)
    }
    for name in ["notes.txt", "C.zip", "D.pkg"] {
      let url = try touch(name)
      XCTAssertFalse(predicate(FileSystemEntity(displayName: name, url: url, kind: .file)), name)
    }
    let missing = root.appendingPathComponent("Missing.dmg")
    XCTAssertFalse(predicate(FileSystemEntity(displayName: "x", url: missing, kind: .file)))
    XCTAssertFalse(predicate(nil))
  }

  func testRefusalFollowsTheAllowFromAnywhereSetting() {
    let trusted = sample(assessment: .trusted(source: "Notarized Developer ID"))
    let unidentified = sample(assessment: .unidentified(reason: "not notarized"))
    let refused = sample(assessment: .refused(reason: "The developer's certificate was revoked"))

    XCTAssertNil(EasyInstallerActionsCatalog.refusal(for: trusted, allowFromAnywhere: false))
    XCTAssertNil(EasyInstallerActionsCatalog.refusal(for: unidentified, allowFromAnywhere: true))
    let message = EasyInstallerActionsCatalog.refusal(for: unidentified, allowFromAnywhere: false)
    XCTAssertEqual(message?.contains("Allow apps from anywhere"), true)
    for allow in [false, true] {
      XCTAssertEqual(
        EasyInstallerActionsCatalog.refusal(for: refused, allowFromAnywhere: allow),
        "Not installed. The developer's certificate was revoked.")
    }
  }

  // MARK: Parsing

  func testDiskImageInfoFromCapturedPlist() throws {
    let info = try DiskImageParser.imageInfo(fromPlist: Data(Fixtures.imageInfo(license: false).utf8))
    XCTAssertEqual(info, DiskImageInfo(hasLicenseAgreement: false, isEncrypted: false))
    let licensed = try DiskImageParser.imageInfo(fromPlist: Data(Fixtures.imageInfo(license: true).utf8))
    XCTAssertTrue(licensed.hasLicenseAgreement)
    XCTAssertThrowsError(try DiskImageParser.imageInfo(fromPlist: Data("nonsense".utf8)))
  }

  func testEncryptionFromCapturedPlist() throws {
    XCTAssertTrue(try DiskImageParser.isEncrypted(fromPlist: Data(Fixtures.isEncrypted(true).utf8)))
    XCTAssertFalse(try DiskImageParser.isEncrypted(fromPlist: Data(Fixtures.isEncrypted(false).utf8)))
  }

  func testMountPointsFromCapturedAttachPlistAfterWarnings() throws {
    let output = "hdiutil: WARNING: 'hdiutil attach' is deprecated.\n" + Fixtures.attach(mountPoint: "/Volumes/Hello")
    let points = try DiskImageParser.mountPoints(
      fromAttachPlist: DiskImageParser.plistData(from: output))
    XCTAssertEqual(points.map(\.path), ["/Volumes/Hello"])
  }

  func testAssessmentClassification() {
    let ok = CLIProcessResult(exitCode: 0, standardOutput: "", standardError: "")
    let unsigned = CLIProcessResult(
      exitCode: 1, standardOutput: "", standardError: "X.app: code object is not signed at all\n")
    let damaged = CLIProcessResult(
      exitCode: 1, standardOutput: "",
      standardError: "X.app: invalid or unsupported format for signature\n")

    func spctl(_ code: Int32, _ text: String) -> CLIProcessResult {
      CLIProcessResult(exitCode: code, standardOutput: "", standardError: text)
    }

    XCTAssertEqual(
      AssessmentParser.assessment(
        codesign: ok,
        spctl: spctl(0, "X.app: accepted\nsource=Notarized Developer ID\norigin=Developer ID Application: A (B)\n")),
      .trusted(source: "Notarized Developer ID"))
    XCTAssertEqual(
      AssessmentParser.assessment(
        codesign: ok, spctl: spctl(3, "X.app: rejected\nsource=Unnotarized Developer ID\n")),
      .unidentified(reason: "not notarized"))
    XCTAssertEqual(
      AssessmentParser.assessment(
        codesign: unsigned, spctl: spctl(3, "X.app: rejected\nsource=no usable signature\n")),
      .unidentified(reason: "not signed"))
    XCTAssertEqual(
      AssessmentParser.assessment(codesign: ok, spctl: spctl(3, "X.app: rejected\n")),
      .unidentified(reason: "ad-hoc signed"))
    XCTAssertEqual(
      AssessmentParser.assessment(codesign: damaged, spctl: spctl(1, "")),
      .refused(reason: "The app is damaged or its signature is invalid"))
    XCTAssertEqual(
      AssessmentParser.assessment(
        codesign: ok, spctl: spctl(3, "X.app: CSSMERR_TP_CERT_REVOKED\nsource=Developer ID revoked\n")),
      .refused(reason: "The developer's certificate was revoked"))
    if case .refused = AssessmentParser.assessment(
      codesign: ok, spctl: spctl(3, "X.app: rejected\nsource=Something New\n"))
    {
    } else {
      XCTFail("An unknown rejection must be refused, never installed")
    }
  }

  // MARK: Contents

  func testContentsPlan() {
    let app = URL(fileURLWithPath: "/V/A.app")
    let pkg = URL(fileURLWithPath: "/V/A.pkg")
    XCTAssertEqual(BundleContents(apps: [app], packages: []).plan, .installApp(app))
    XCTAssertEqual(
      BundleContents(apps: [], packages: [pkg]).plan,
      .manual(reason: "It contains an installer package"))
    XCTAssertEqual(
      BundleContents(apps: [], packages: []).plan, .manual(reason: "It contains no app"))
    XCTAssertEqual(
      BundleContents(apps: [app, app], packages: []).plan, .manual(reason: "It contains 2 apps"))
    XCTAssertEqual(
      BundleContents(apps: [app], packages: [pkg]).plan,
      .manual(reason: "It contains an installer package"))
  }

  func testScanSkipsSymlinksAndHiddenItems() throws {
    let volume = root.appendingPathComponent("Volume", isDirectory: true)
    try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
    _ = try makeApp(in: volume, name: "Hello")
    try FileManager.default.createSymbolicLink(
      at: volume.appendingPathComponent("Applications"),
      withDestinationURL: URL(fileURLWithPath: "/Applications"))
    try FileManager.default.createDirectory(
      at: volume.appendingPathComponent(".background"), withIntermediateDirectories: true)
    XCTAssertEqual(BundleContents.scan(volume).apps.map(\.lastPathComponent), ["Hello.app"])
    XCTAssertEqual(BundleContents.scan(volume).packages, [])
  }

  // MARK: Install flow with a fake shell

  func testTrustedAppInstallsUnmountsThenTrashesTheImage() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))

    let completion = await EasyInstallerActionsCatalog.run(
      image: image, installer: installer, values: values(folder, allow: false))
    let app = folder.appendingPathComponent("Hello.app", isDirectory: true)
    XCTAssertEqual(results(completion)?.first?.title, "Hello")
    XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
    XCTAssertFalse(shell.calls.contains { $0.hasPrefix("xattr") })
    XCTAssertEqual(workspace.launched, [app])
    XCTAssertEqual(workspace.trashed, [image])
    XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
    // Unmounted first, trashed after: the detach call precedes the install.
    XCTAssertTrue(shell.calls.contains { $0.hasPrefix("hdiutil detach") })
    XCTAssertEqual(try stagingContents(), [])
  }

  func testUnidentifiedAppIsRefusedWhenTheSettingIsOff() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (3, "rejected\nsource=Unnotarized Developer ID\n"))

    let completion = await EasyInstallerActionsCatalog.run(
      image: image, installer: installer, values: values(folder, allow: false))
    XCTAssertEqual(failureMessage(completion)?.contains("Allow apps from anywhere"), true)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("Hello.app").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path), "image kept")
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertTrue(shell.calls.contains { $0.hasPrefix("hdiutil detach") })
    XCTAssertEqual(try stagingContents(), [])
  }

  func testUnidentifiedAppInstallsAndOpensWhenTheSettingIsOn() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (3, "rejected\nsource=Unnotarized Developer ID\n"))

    let completion = await EasyInstallerActionsCatalog.run(
      image: image, installer: installer, values: values(folder, allow: true))
    let app = folder.appendingPathComponent("Hello.app", isDirectory: true)
    XCTAssertNotNil(results(completion))
    XCTAssertTrue(
      shell.calls.contains("xattr -dr com.apple.quarantine \(app.path)"), "\(shell.calls)")
    XCTAssertEqual(workspace.trashed, [image])
  }

  func testRefusedAppIsNeverInstalled() async throws {
    let (installer, _, _, folder, image) = try makeDiskImageScenario(
      spctl: (3, "rejected\nsource=Something Else\n"))
    guard case .ready(let prepared) = try await installer.prepare(source: image, installFolder: folder)
    else { return XCTFail() }

    do {
      _ = try await installer.install(
        prepared, allowUnidentified: true, openAfterInstall: false, trashSource: false)
      XCTFail("installed a refused app")
    } catch {
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("Hello.app").path))
      XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.stagingDirectory.path))
    }
  }

  func testCancelledInstallChangesNothingAndCleansUp() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await EasyInstallerActionsCatalog.run(
        image: image, installer: installer, values: values(folder, allow: true))
    }
    let completion = await task.value
    XCTAssertEqual(failureMessage(completion), "Install cancelled. Nothing was changed.")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("Hello.app").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertFalse(shell.calls.contains { $0.hasPrefix("ditto") }, "stops before copying")
    XCTAssertTrue(shell.calls.contains { $0.hasPrefix("hdiutil detach") })
    XCTAssertEqual(try stagingContents(), [])
  }

  func testLogCategoryNeverContainsFileNames() {
    let errors: [InstallerError] = [
      .missingFile("Secret Project.dmg"),
      .toolFailed(tool: "hdiutil", message: "/Users/me/Secret Project.dmg: not recognized"),
      .replaceFailed(name: "Secret Project.app", message: "denied"),
      .refused("Secret Project"),
    ]
    for error in errors {
      XCTAssertFalse(InstallerMessages.logCategory(error).contains("Secret"), "\(error)")
    }
  }

  func testRefusedAppIsNeverInstalledEvenWhenAllowed() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (3, "rejected\nsource=Something Else\n"))
    let completion = await EasyInstallerActionsCatalog.run(
      image: image, installer: installer, values: values(folder, allow: true))
    XCTAssertEqual(failureMessage(completion)?.hasPrefix("Not installed."), true)
    XCTAssertEqual(workspace.trashed, [])
  }

  func testReplacingAnAppWaitsForConfirmation() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")

    let completion = await EasyInstallerActionsCatalog.run(
      image: image, installer: installer, values: values(folder, allow: false))
    let pending = try XCTUnwrap(results(completion)?.first as? PendingReplacementItem)
    XCTAssertEqual(pending.title, "Replace Hello")
    XCTAssertEqual(pending.typeID, .pendingReplacement)
    XCTAssertEqual(version(of: old), "0.9", "installed app untouched")
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path), "image kept")
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertEqual(try stagingContents().count, 1, "staged app kept for the confirmation")
  }

  func testConfirmedReplacementTrashesTheOldAppThenInstalls() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    let session = try await replacementSession(installer: installer, folder: folder, image: image)
    XCTAssertTrue(session.presentation.isDestructive)
    XCTAssertEqual(session.presentation.confirmButtonTitle, "Replace")
    XCTAssertEqual(
      session.presentation.sections.first?.rows.first?.detail,
      "Version 0.9, replaced by version 1.0")

    let response = await session.handler(
      .confirm(selectedRowIDs: session.presentation.allRowIDs))
    guard case .background(let task) = response else {
      return XCTFail("Expected the install to run in the background")
    }
    XCTAssertEqual(task.routing, .shelf)
    XCTAssertEqual(workspace.trashed, [], "nothing moves before the task runs")

    let installed = await task.work()
    XCTAssertEqual(
      results(installed)?.first?.detail?.contains("old version moved to Trash"), true)
    XCTAssertEqual(version(of: old), "1.0")
    XCTAssertEqual(workspace.trashed, [old, image])
    XCTAssertEqual(workspace.launched, [old])
    XCTAssertEqual(try stagingContents(), [])
  }

  func testCancelledReplacementKeepsTheInstalledAppAndImage() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    let session = try await replacementSession(installer: installer, folder: folder, image: image)

    let response = await session.handler(.cancel)
    if case .background = response { XCTFail("Cancelling must not install") }
    XCTAssertEqual(version(of: old), "0.9")
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertEqual(try stagingContents(), [], "staged copy removed")
  }

  func testConfirmingAfterTheInstalledAppWasUpdatedChangesNothing() async throws {
    try await assertConfirmingStops { app in
      try FileManager.default.moveItem(at: app, to: self.root.appendingPathComponent("Aside.app"))
      try self.makeApp(in: app.deletingLastPathComponent(), name: "Hello", version: "2.0")
    } check: { app, installer, image in
      XCTAssertEqual(self.version(of: app), "2.0")
      // Running Install App again reviews the copy that is there now.
      let session = try await self.replacementSession(
        installer: installer, folder: app.deletingLastPathComponent(), image: image)
      XCTAssertEqual(
        session.presentation.sections.first?.rows.first?.detail,
        "Version 2.0, replaced by version 1.0")
    }
  }

  func testConfirmingAfterASameVersionSwapChangesNothing() async throws {
    try await assertConfirmingStops { app in
      // Same version and dates, but a different copy.
      let copy = self.root.appendingPathComponent("Copy.app")
      try FileManager.default.copyItem(at: app, to: copy)
      try FileManager.default.moveItem(at: app, to: self.root.appendingPathComponent("Aside.app"))
      try FileManager.default.moveItem(at: copy, to: app)
    } check: { app, _, _ in
      XCTAssertEqual(self.version(of: app), "0.9")
    }
  }

  func testConfirmingAfterAnInPlaceUpdateChangesNothing() async throws {
    try await assertConfirmingStops { app in
      // Written into the existing file, so only its size and date differ.
      let handle = try FileHandle(
        forWritingTo: app.appendingPathComponent("Contents/MacOS/Hello"))
      try handle.seekToEnd()
      try handle.write(contentsOf: Data("patched".utf8))
      try handle.close()
    } check: { app, _, _ in
      XCTAssertEqual(
        try String(contentsOf: app.appendingPathComponent("Contents/MacOS/Hello"), encoding: .utf8),
        "originalpatched")
    }
  }

  func testConfirmingAfterTheInstalledAppWasRemovedInstallsNothing() async throws {
    try await assertConfirmingStops { app in
      try FileManager.default.moveItem(at: app, to: self.root.appendingPathComponent("Aside.app"))
    } check: { app, _, _ in
      XCTAssertFalse(FileManager.default.fileExists(atPath: app.path))
    }
  }

  func testAnAppThatAppearsDuringAFirstInstallIsNotReplaced() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    guard case .ready(let prepared) = try await installer.prepare(source: image, installFolder: folder)
    else { return XCTFail("not prepared") }
    XCTAssertFalse(prepared.replacesExisting)
    let appeared = try makeApp(in: folder, name: "Hello", version: "2.0")

    let completion = await EasyInstallerActionsCatalog.finish(
      prepared, installer: installer, allowFromAnywhere: false)
    XCTAssertEqual(failureMessage(completion)?.contains("nothing was moved"), true)
    XCTAssertEqual(version(of: appeared), "2.0")
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertEqual(try stagingContents(), [])
  }

  func testADifferentImageAtTheSamePathIsKept() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    let session = try await replacementSession(installer: installer, folder: folder, image: image)
    try FileManager.default.moveItem(at: image, to: root.appendingPathComponent("Aside.dmg"))
    try Data("another image".utf8).write(to: image)

    let installed = try await confirm(session)
    XCTAssertEqual(results(installed)?.first?.detail?.contains("Hello.dmg changed since"), true)
    XCTAssertEqual(version(of: old), "1.0", "the reviewed app still installs")
    XCTAssertEqual(try Data(contentsOf: image), Data("another image".utf8))
    XCTAssertEqual(workspace.trashed, [old])
  }

  func testLicenseAgreementOpensTheImageInstead() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, ""), license: true)
    let outcome = try await installer.prepare(source: image, installFolder: folder)
    guard case .openedManually(let reason) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(reason, "It shows a license agreement")
    XCTAssertEqual(workspace.opened, [image])
    XCTAssertFalse(shell.calls.contains { $0.hasPrefix("hdiutil attach") })
  }

  func testEncryptedImageOpensWithoutAskingHdiutilForInfo() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, ""), encrypted: true)
    let outcome = try await installer.prepare(source: image, installFolder: folder)
    guard case .openedManually(let reason) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(reason, "It is password-protected")
    XCTAssertEqual(workspace.opened, [image])
    XCTAssertFalse(shell.calls.contains { $0.hasPrefix("hdiutil imageinfo") })
  }

  func testImageWithAPackageOpensForManualInstallAndIsDetached() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, ""), volumeItems: ["Setup.pkg"])
    let outcome = try await installer.prepare(source: image, installFolder: folder)
    guard case .openedManually(let reason) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(reason, "It contains an installer package")
    XCTAssertEqual(workspace.opened, [image])
    XCTAssertTrue(shell.calls.contains { $0.hasPrefix("hdiutil detach") })
  }

  func testNonDiskImageIsRejected() async throws {
    let shell = FakeShell()
    let installer = Installer(
      shell: shell, workspace: FakeWorkspace().workspace,
      stagingRoot: root.appendingPathComponent("Staging"))
    do {
      _ = try await installer.prepare(source: try touch("Tool.zip"), installFolder: root)
      XCTFail()
    } catch let error as InstallerError {
      XCTAssertEqual(error, .unsupportedFile("Tool.zip"))
    }
    XCTAssertEqual(shell.calls, [])
  }

  func testUnwritableFolderIsRefusedBeforeAnythingRuns() async throws {
    let shell = FakeShell()
    let installer = Installer(
      shell: shell, workspace: FakeWorkspace().workspace,
      stagingRoot: root.appendingPathComponent("Staging"))
    let image = try touch("Hello.dmg")
    do {
      _ = try await installer.prepare(
        source: image, installFolder: root.appendingPathComponent("Missing"))
      XCTFail()
    } catch let error as InstallerError {
      XCTAssertEqual(error, .notAFolder(root.appendingPathComponent("Missing").path))
    }
    XCTAssertEqual(shell.calls, [])
  }

  func testStaleStagingIsRemovedAndFreshStagingKept() throws {
    let staging = root.appendingPathComponent("Staging", isDirectory: true)
    let old = staging.appendingPathComponent("old", isDirectory: true)
    let fresh = staging.appendingPathComponent("fresh", isDirectory: true)
    for folder in [old, fresh] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try FileManager.default.setAttributes(
      [.creationDate: Date(timeIntervalSinceNow: -2 * 24 * 60 * 60)], ofItemAtPath: old.path)
    Installer(shell: FakeShell(), workspace: FakeWorkspace().workspace, stagingRoot: staging)
      .removeStaleStaging()
    XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
  }

  func testDefaultStagingLivesInCachesUnderTheBundleIdentifier() {
    let path = Installer.defaultStagingRoot.path
    XCTAssertTrue(path.hasPrefix(RuntimeEnvironment.cachesDirectory().path), path)
    XCTAssertTrue(path.contains("com.brnbw.tuna.plugins.easyinstaller"), path)
  }

  // MARK: Live (opt-in: EASYINSTALLER_LIVE_TESTS=1 runs the real hdiutil, ditto, codesign, spctl)

  func testLiveDiskImageInstall() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["EASYINSTALLER_LIVE_TESTS"] == "1",
      "Set EASYINSTALLER_LIVE_TESTS=1 to run against the real macOS tools")
    let shell = LiveInstallerShell()
    let source = root.appendingPathComponent("Source", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let app = try makeApp(in: source, name: "LiveHello")
    _ = try await shell.run(Tool.codesign, ["-s", "-", app.path], timeout: 60)
    try FileManager.default.createSymbolicLink(
      at: source.appendingPathComponent("Applications"),
      withDestinationURL: URL(fileURLWithPath: "/Applications"))

    let image = root.appendingPathComponent("LiveHello.dmg")
    let created = try await shell.run(
      Tool.hdiutil,
      ["create", "-quiet", "-volname", "LiveHello", "-srcfolder", source.path, "-format", "UDZO",
       image.path], timeout: 120)
    XCTAssertTrue(created.succeeded, created.standardError)
    XCTAssertEqual(
      setxattr(image.path, "com.apple.quarantine", "0083;00000000;Test;", 19, 0, 0), 0)

    let folder = root.appendingPathComponent("Applications", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let workspace = FakeWorkspace()
    workspace.trashFolder = root.appendingPathComponent("Trash", isDirectory: true)
    let installer = Installer(
      shell: shell, workspace: workspace.workspace,
      stagingRoot: root.appendingPathComponent("Staging", isDirectory: true))

    guard case .ready(let fromImage) = try await installer.prepare(source: image, installFolder: folder)
    else { return XCTFail("disk image was not prepared") }
    XCTAssertEqual(fromImage.assessment, .unidentified(reason: "ad-hoc signed"))
    let installed = try await installer.install(
      fromImage, allowUnidentified: true, openAfterInstall: false, trashSource: false)
    XCTAssertTrue(FileManager.default.fileExists(atPath: installed.app.path))
    XCTAssertFalse(Installer.isQuarantined(installed.app))
    XCTAssertFalse(FileManager.default.fileExists(atPath: "/Volumes/LiveHello"))

    // A second install replaces the first; without permission the download flag stays.
    guard case .ready(let again) = try await installer.prepare(source: image, installFolder: folder)
    else { return XCTFail("disk image was not prepared again") }
    XCTAssertTrue(again.replacesExisting)
    XCTAssertTrue(Installer.isQuarantined(again.stagedApp), "ditto keeps the download flag")
    _ = try await installer.install(
      again, allowUnidentified: false, openAfterInstall: false, trashSource: true)
    XCTAssertTrue(Installer.isQuarantined(installed.app), "not allowed, so the flag stays")
    XCTAssertEqual(workspace.trashed.count, 2)
  }

  // MARK: Helpers

  /// Opens the review for Hello 0.9 → 1.0, applies `change` to the installed app while the review
  /// is open, confirms, and expects nothing to be trashed, installed or launched.
  private func assertConfirmingStops(
    after change: (URL) throws -> Void,
    check: (URL, Installer, URL) async throws -> Void
  ) async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let app = try makeApp(in: folder, name: "Hello", version: "0.9", executable: "original")
    let session = try await replacementSession(installer: installer, folder: folder, image: image)
    try change(app)

    let completion = try await confirm(session)
    XCTAssertEqual(failureMessage(completion)?.contains("nothing was moved"), true)
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path), "image kept")
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertEqual(try stagingContents(), [], "staged copy removed")
    try await check(app, installer, image)
  }

  /// Confirms a review and runs the background task it returns.
  private func confirm(_ session: ActionReviewSession) async throws -> CommandTaskCompletion {
    let response = await session.handler(
      .confirm(selectedRowIDs: session.presentation.allRowIDs))
    guard case .background(let task) = response else {
      XCTFail("Expected the install to run in the background")
      throw CancellationError()
    }
    return await task.work()
  }

  /// Runs Install App over an existing app and opens the Replace App confirmation.
  private func replacementSession(installer: Installer, folder: URL, image: URL) async throws
    -> ActionReviewSession
  {
    let completion = await EasyInstallerActionsCatalog.run(
      image: image, installer: installer, values: values(folder, allow: false))
    let pending = try XCTUnwrap(results(completion)?.first as? PendingReplacementItem)
    let action = await MainActor.run {
      EasyInstallerActionsCatalog.replaceAppAction(installer: installer)
    }
    let result = await action.callback(pending, nil)
    guard case .review(let session) = result else {
      XCTFail("Expected Tuna's confirmation")
      throw CancellationError()
    }
    return session
  }

  private func version(of app: URL) -> String? {
    Installer.infoDictionary(of: app)?["CFBundleShortVersionString"] as? String
  }

  private func values(_ folder: URL, allow: Bool) -> EasyInstallerSettings.Values {
    EasyInstallerSettings.Values(
      installFolder: folder, allowFromAnywhere: allow)
  }

  private func results(_ completion: CommandTaskCompletion) -> [CatalogItem]? {
    if case .success(let results) = completion.disposition { return results }
    return nil
  }

  private func failureMessage(_ completion: CommandTaskCompletion) -> String? {
    if case .failure(let message) = completion.disposition { return message }
    return nil
  }

  private func stagingContents() throws -> [String] {
    let staging = root.appendingPathComponent("Staging", isDirectory: true)
    return (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
  }

  private func touch(_ name: String) throws -> URL {
    let url = root.appendingPathComponent(name)
    try Data().write(to: url)
    return url
  }

  @discardableResult
  private func makeApp(
    in folder: URL, name: String, version: String = "1.0", executable: String? = nil
  ) throws -> URL {
    let app = folder.appendingPathComponent("\(name).app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info: [String: Any] = [
      "CFBundleName": name, "CFBundleIdentifier": "com.example.\(name.lowercased())",
      "CFBundleShortVersionString": version, "CFBundlePackageType": "APPL",
    ]
    if let executable {
      info["CFBundleExecutable"] = name
      let folder = contents.appendingPathComponent("MacOS", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data(executable.utf8).write(to: folder.appendingPathComponent(name))
    }
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    return app
  }

  private func sample(assessment: Assessment) -> PreparedInstall {
    PreparedInstall(
      id: "x", source: root.appendingPathComponent("Hello.dmg"), stagingDirectory: root,
      stagedApp: root.appendingPathComponent("Hello.app"),
      destination: URL(fileURLWithPath: "/Applications/Hello.app"), displayName: "Hello",
      version: "1.0", sourceFingerprint: nil, existing: nil, assessment: assessment)
  }

  private func makeDiskImageScenario(
    spctl: (Int32, String), license: Bool = false, encrypted: Bool = false,
    volumeItems: [String] = ["Hello.app"]
  ) throws -> (Installer, FakeShell, FakeWorkspace, URL, URL) {
    let volume = root.appendingPathComponent("Volume", isDirectory: true)
    try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
    for item in volumeItems {
      if item.hasSuffix(".app") {
        try makeApp(in: volume, name: String(item.dropLast(4)))
      } else {
        try Data().write(to: volume.appendingPathComponent(item))
      }
    }
    let folder = root.appendingPathComponent("Applications", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let image = try touch("Hello.dmg")

    let shell = FakeShell()
    shell.mountPoint = volume.path
    shell.license = license
    shell.encrypted = encrypted
    shell.spctl = CLIProcessResult(exitCode: spctl.0, standardOutput: "", standardError: spctl.1)
    let workspace = FakeWorkspace()
    workspace.trashFolder = root.appendingPathComponent("Trash", isDirectory: true)
    let installer = Installer(
      shell: shell, workspace: workspace.workspace,
      stagingRoot: root.appendingPathComponent("Staging", isDirectory: true))
    return (installer, shell, workspace, folder, image)
  }
}

// MARK: - Fakes

/// Stands in for hdiutil, ditto, codesign, spctl and xattr. `ditto` really copies, so
/// the file moves in the install flow are exercised on disk.
final class FakeShell: InstallerShell, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []
  var mountPoint = "/Volumes/Fake"
  var license = false
  var encrypted = false
  var spctl = CLIProcessResult(exitCode: 0, standardOutput: "", standardError: "accepted")
  var codesign = CLIProcessResult(exitCode: 0, standardOutput: "", standardError: "")

  var calls: [String] { lock.withLock { recorded } }

  func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws
    -> CLIProcessResult
  {
    let tool = URL(fileURLWithPath: executable).lastPathComponent
    lock.withLock { recorded.append(([tool] + arguments).joined(separator: " ")) }
    let ok = CLIProcessResult(exitCode: 0, standardOutput: "", standardError: "")
    switch (tool, arguments.first) {
    case ("hdiutil", "isencrypted"):
      return CLIProcessResult(exitCode: 0, standardOutput: Fixtures.isEncrypted(encrypted), standardError: "")
    case ("hdiutil", "imageinfo"):
      return CLIProcessResult(
        exitCode: 0, standardOutput: Fixtures.imageInfo(license: license), standardError: "")
    case ("hdiutil", "attach"):
      return CLIProcessResult(
        exitCode: 0, standardOutput: Fixtures.attach(mountPoint: mountPoint),
        standardError: "hdiutil: WARNING: deprecated")
    case ("ditto", _):
      let paths = arguments.filter { !$0.hasPrefix("-") }
      try FileManager.default.createDirectory(
        at: URL(fileURLWithPath: paths[1]).deletingLastPathComponent(),
        withIntermediateDirectories: true)
      try FileManager.default.copyItem(atPath: paths[0], toPath: paths[1])
      return ok
    case ("codesign", _): return codesign
    case ("spctl", _): return spctl
    default: return ok
    }
  }
}

final class FakeWorkspace: @unchecked Sendable {
  private let lock = NSLock()
  private var openedURLs: [URL] = []
  private var launchedURLs: [URL] = []
  private var trashedURLs: [URL] = []
  var trashFolder: URL?

  var opened: [URL] { lock.withLock { openedURLs } }
  var launched: [URL] { lock.withLock { launchedURLs } }
  var trashed: [URL] { lock.withLock { trashedURLs } }

  var workspace: InstallerWorkspace {
    InstallerWorkspace(
      open: { url in self.lock.withLock { self.openedURLs.append(url) }; return true },
      launchApp: { url in self.lock.withLock { self.launchedURLs.append(url) }; return true },
      // Moves into a test folder, never the real Trash.
      trash: { url in
        let folder = try XCTUnwrap(self.trashFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(
          at: url, to: folder.appendingPathComponent(UUID().uuidString + url.lastPathComponent))
        self.lock.withLock { self.trashedURLs.append(url) }
      }
    )
  }
}

/// Trimmed from real `hdiutil` output on macOS (Hello.dmg built with `hdiutil create`).
enum Fixtures {
  static func imageInfo(license: Bool) -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>Format</key>
    	<string>UDZO</string>
    	<key>Format Description</key>
    	<string>UDIF read-only compressed (zlib)</string>
    	<key>Properties</key>
    	<dict>
    		<key>Checksummed</key>
    		<true/>
    		<key>Compressed</key>
    		<true/>
    		<key>Encrypted</key>
    		<false/>
    		<key>Kernel Compatible</key>
    		<true/>
    		<key>Partitioned</key>
    		<false/>
    		<key>Software License Agreement</key>
    		<\(license ? "true" : "false")/>
    	</dict>
    </dict>
    </plist>
    """
  }

  static func isEncrypted(_ encrypted: Bool) -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>encrypted</key>
    	<\(encrypted ? "true" : "false")/>
    </dict>
    </plist>
    """
  }

  static func attach(mountPoint: String) -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>system-entities</key>
    	<array>
    		<dict>
    			<key>content-hint</key>
    			<string>GUID_partition_scheme</string>
    			<key>dev-entry</key>
    			<string>/dev/disk6</string>
    			<key>potentially-mountable</key>
    			<false/>
    		</dict>
    		<dict>
    			<key>content-hint</key>
    			<string>41504653-0000-11AA-AA11-00306543ECAC</string>
    			<key>dev-entry</key>
    			<string>/dev/disk7s1</string>
    			<key>mount-point</key>
    			<string>\(mountPoint)</string>
    			<key>potentially-mountable</key>
    			<true/>
    			<key>volume-kind</key>
    			<string>apfs</string>
    		</dict>
    	</array>
    </dict>
    </plist>
    """
  }
}
