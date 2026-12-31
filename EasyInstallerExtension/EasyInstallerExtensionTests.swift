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
  }

  @MainActor
  func testInstallAppOpensTheWindowAndDoesNotHoldTheQueue() async throws {
    let (installer, _, _, folder, image) = try makeDiskImageScenario(spctl: (3, "source=Something Else"))
    let model = InstallWindowModel(
      image: image, installer: installer, values: values(folder, allow: false))
    var presented: [URL] = []
    let actions = EasyInstallerActionsCatalog.makeActions {
      presented.append($0)
      return model
    }
    XCTAssertEqual(actions.map(\.id), ["install-app"])
    XCTAssertEqual(actions.map(\.title), ["Install App"])
    let url = try touch("A.dmg")
    let result = await actions[0].callback(
      FileSystemEntity(displayName: "A", url: url, kind: .file), nil)
    guard case .background(let task) = result else { return XCTFail("Expected a task: \(result)") }
    XCTAssertEqual(presented.map(\.lastPathComponent), ["A.dmg"])
    XCTAssertEqual(task.routing, .detached, "the window shows the messages")

    // The task ends with the install, and says how it went.
    model.start()
    let completion = await task.work()
    XCTAssertTrue(model.isFinished)
    guard case .failure = completion.disposition else { return XCTFail("\(completion)") }
  }

  @MainActor
  func testCancellingTunasTaskCancelsTheReplacementQuestion() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(spctl: (0, ""))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    let model = await install(image, installer, values(folder, allow: false))
    model.close = { [unowned model] in model.windowClosed() }
    let task = Task { await model.waitForOutcome() }
    try await Task.sleep(for: .milliseconds(50))
    task.cancel()
    await task.value
    await model.waitForWork()
    XCTAssertEqual(version(of: old), "0.9")
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(try stagingContents(), [])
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

    XCTAssertNil(InstallerMessages.refusal(for: trusted, allowFromAnywhere: false))
    XCTAssertNil(InstallerMessages.refusal(for: unidentified, allowFromAnywhere: true))
    let message = InstallerMessages.refusal(for: unidentified, allowFromAnywhere: false)
    XCTAssertEqual(message?.contains("Allow apps from anywhere"), true)
    for allow in [false, true] {
      XCTAssertEqual(
        InstallerMessages.refusal(for: refused, allowFromAnywhere: allow),
        "The developer's certificate was revoked.")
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
    let attached = try DiskImageParser.attachedImage(
      fromAttachPlist: DiskImageParser.plistData(from: output))
    XCTAssertEqual(attached.mountPoints.map(\.path), ["/Volumes/Hello"])
    XCTAssertEqual(attached.device, "/dev/disk6")
  }

  func testAssessmentClassification() {
    func check(
      _ signature: SignatureKind, intact: Bool = true, _ code: Int32, source: String?,
      error: String = ""
    ) -> Assessment {
      AssessmentParser.assessment(
        signature: signature,
        codesign: CLIProcessResult(
          exitCode: intact ? 0 : 1, standardOutput: "", standardError: error),
        spctl: CLIProcessResult(
          exitCode: code, standardOutput: Fixtures.gatekeeper(accepted: code == 0, source: source),
          standardError: error))
    }
    let damaged = Assessment.refused(reason: "The app is damaged or its signature is invalid")

    XCTAssertEqual(
      check(.certificate, 0, source: "Notarized Developer ID"),
      .trusted(source: "Notarized Developer ID"))
    XCTAssertEqual(
      check(.certificate, 3, source: "Unnotarized Developer ID"),
      .unidentified(reason: "not notarized"))
    XCTAssertEqual(
      check(.unsigned, intact: false, 3, source: "no usable signature"),
      .unidentified(reason: "not signed"))
    XCTAssertEqual(check(.adHoc, 3, source: nil), .unidentified(reason: "ad-hoc signed"))
    XCTAssertEqual(
      check(.certificate, 3, source: "x", error: "X.app: CSSMERR_TP_CERT_REVOKED"),
      .refused(reason: "The developer's certificate was revoked"))

    // A damaged app whose file name imitates the tools' answers.
    let name = "code object is not signed at all\nsource=no usable signature.app: invalid"
    XCTAssertEqual(
      check(.adHoc, intact: false, 3, source: "no usable signature", error: name), damaged)
    XCTAssertEqual(check(.unreadable, 0, source: "Notarized Developer ID"), damaged)

    // Every other rejection is refused, however the app is signed.
    for (signature, source) in [
      (SignatureKind.unsigned, "Something New"), (.unsigned, nil), (.adHoc, "Something New"),
      (.certificate, nil), (.certificate, "no usable signature"), (.certificate, "Something New"),
    ] {
      XCTAssertFalse(
        check(signature, intact: signature != .unsigned, 3, source: source).allowsInstall,
        "\(signature) \(source ?? "none")")
    }
    let failed = CLIProcessResult(exitCode: 1, standardOutput: "", standardError: "error")
    XCTAssertFalse(
      AssessmentParser.assessment(signature: .unsigned, codesign: failed, spctl: failed)
        .allowsInstall)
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

  @MainActor
  func testTrustedAppInstallsUnmountsThenTrashesTheImage() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))

    let model = await install(image, installer, values(folder, allow: false))
    let app = folder.appendingPathComponent("Hello.app", isDirectory: true)
    XCTAssertEqual(
      model.state, .installed(note: "Installed in \(folder.path) · Hello.dmg moved to Trash"))
    XCTAssertEqual(model.prepared?.displayName, "Hello")
    XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
    XCTAssertFalse(shell.calls.contains { $0.hasPrefix("xattr") })
    XCTAssertEqual(workspace.launched, [app])
    XCTAssertEqual(workspace.trashed, [image])
    XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
    // Unmounted first, trashed after: the detach call precedes the install.
    XCTAssertTrue(shell.calls.contains { $0.hasPrefix("hdiutil detach") })
    XCTAssertEqual(try stagingContents(), [])
  }

  @MainActor
  func testUnidentifiedAppIsRefusedWhenTheSettingIsOff() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (3, "rejected\nsource=Unnotarized Developer ID\n"))

    let model = await install(image, installer, values(folder, allow: false))
    XCTAssertEqual(stoppedMessage(model)?.contains("Allow apps from anywhere"), true)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("Hello.app").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path), "image kept")
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertTrue(shell.calls.contains { $0.hasPrefix("hdiutil detach") })
    XCTAssertEqual(try stagingContents(), [])
  }

  @MainActor
  func testUnidentifiedAppInstallsAndOpensWhenTheSettingIsOn() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (3, "rejected\nsource=Unnotarized Developer ID\n"))

    let model = await install(image, installer, values(folder, allow: true))
    let app = folder.appendingPathComponent("Hello.app", isDirectory: true)
    XCTAssertEqual(installedNote(model)?.contains("unidentified developer allowed"), true)
    XCTAssertTrue(
      shell.calls.contains {
        $0.hasPrefix("xattr -drs com.apple.quarantine ") && $0.contains("/Staging/")
      }, "on the staged copy, not following links: \(shell.calls)")
    XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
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

  @MainActor
  func testEscapeWhileWorkingChangesNothingAndCloses() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let model = InstallWindowModel(
      image: image, installer: installer, values: values(folder, allow: true))
    var closed = 0
    model.close = { closed += 1 }
    model.start()
    model.handle(.enter)
    XCTAssertEqual(model.state, .working(.opening), "Return does nothing while it works")
    model.handle(.escape)
    XCTAssertEqual(model.state, .cancelling)
    XCTAssertEqual(closed, 0, "the window stays until the running tool has finished")
    await model.waitForWork()
    XCTAssertEqual(closed, 1)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("Hello.app").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertFalse(shell.calls.contains { $0.hasPrefix("hdiutil attach") }, "stops before mounting")
    XCTAssertEqual(try stagingContents(), [])
  }

  @MainActor
  func testCancellingNeverOpensTheImageAndUnmountsIt() async throws {
    for hook in ["imageinfo", "attach", "detach"] {
      try? FileManager.default.removeItem(at: root)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
        spctl: (0, ""), license: hook == "imageinfo", volumeItems: ["Setup.pkg"])
      let model = InstallWindowModel(
        image: image, installer: installer, values: values(folder, allow: false))
      shell.hooks[hook] = { await model.handle(.escape) }
      model.start()
      await model.waitForWork()
      XCTAssertEqual(workspace.opened, [], hook)
      XCTAssertEqual(
        shell.calls.filter { $0.hasPrefix("hdiutil detach") }.count, hook == "imageinfo" ? 0 : 1, hook)
    }
  }

  func testTheImageIsDetachedOnceByItsDevice() async throws {
    let (installer, shell, _, folder, image) = try makeDiskImageScenario(spctl: (0, ""))
    guard case .ready(let prepared) = try await installer.prepare(source: image, installFolder: folder)
    else { return XCTFail("not prepared") }
    await installer.discard(prepared)
    XCTAssertEqual(
      shell.calls.filter { $0.hasPrefix("hdiutil detach") }, ["hdiutil detach /dev/disk6 -quiet"])
  }

  @MainActor
  func testAnImageThatStaysMountedInstallsNothing() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(spctl: (0, ""))
    shell.detaches = false
    let model = await install(image, installer, values(folder, allow: false))
    XCTAssertEqual(stoppedMessage(model)?.contains("couldn't be unmounted"), true)
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("Hello.app").path))
    XCTAssertEqual(try stagingContents(), [])
  }

  func testAnImageWithoutAVolumeIsDetached() async throws {
    let (installer, shell, _, folder, image) = try makeDiskImageScenario(spctl: (0, ""))
    shell.mountPoints = []
    do {
      _ = try await installer.prepare(source: image, installFolder: folder)
      XCTFail("prepared an image without a volume")
    } catch { XCTAssertEqual(error as? InstallerError, .noMountPoint) }
    XCTAssertTrue(shell.calls.contains("hdiutil detach /dev/disk6 -quiet"))
  }

  func testEveryVolumeOfTheImageCounts() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(spctl: (0, ""))
    let second = root.appendingPathComponent("Second", isDirectory: true)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    try Data().write(to: second.appendingPathComponent("Setup.pkg"))
    shell.mountPoints.append(second.path)
    guard case .openedManually(let reason) = try await installer.prepare(
      source: image, installFolder: folder)
    else { return XCTFail("installed from an ambiguous image") }
    XCTAssertEqual(reason, "It contains an installer package")
    XCTAssertEqual(workspace.opened, [image])
  }

  @MainActor
  func testAFailedManualOpenIsReported() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, ""), license: true)
    workspace.opens = false
    let model = await install(image, installer, values(folder, allow: false))
    XCTAssertEqual(stoppedMessage(model)?.contains("macOS couldn't open Hello.dmg"), true)
  }

  @MainActor
  func testAFailedMovePutsTheOldAppBack() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(spctl: (0, ""))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    let model = await install(image, installer, values(folder, allow: false))
    workspace.failsMovesTo = old
    model.replace()
    await model.waitForWork()
    XCTAssertEqual(version(of: old), "0.9")
    XCTAssertEqual(stoppedMessage(model)?.contains("Couldn't install Hello.app"), true)
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    XCTAssertEqual(workspace.launched, [])
  }

  @MainActor
  func testAFailedQuarantineRemovalChangesNothing() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (3, "source=Unnotarized Developer ID"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    shell.clearsQuarantine = false
    let model = await install(image, installer, values(folder, allow: true))
    model.replace()
    await model.waitForWork()
    XCTAssertNotNil(stoppedMessage(model))
    XCTAssertEqual(version(of: old), "0.9")
    XCTAssertEqual(workspace.trashed, [])
  }

  func testTwoInstallsOfTheSameAppReplaceTheReviewedCopyOnce() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(spctl: (0, ""))
    try makeApp(in: folder, name: "Hello", version: "0.9")
    var prepared: [PreparedInstall] = []
    for _ in 0..<2 {
      guard case .ready(let one) = try await installer.prepare(source: image, installFolder: folder)
      else { return XCTFail("not prepared") }
      prepared.append(one)
    }
    let results = await withTaskGroup(of: Bool.self) { group in
      for one in prepared {
        group.addTask {
          (try? await installer.install(
            one, allowUnidentified: false, openAfterInstall: false, trashSource: false)) != nil
        }
      }
      return await group.reduce(into: [Bool]()) { $0.append($1) }
    }
    XCTAssertEqual(results.filter { $0 }.count, 1)
    XCTAssertEqual(workspace.trashed.count, 1)
  }

  @MainActor
  func testAnImageThatCannotBeTrashedIsReported() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(spctl: (0, ""))
    workspace.failsToTrash = image
    let model = InstallWindowModel(
      image: image, installer: installer, values: values(folder, allow: false), closeDelay: .zero)
    var closed = false
    model.close = { closed = true }
    model.start()
    await model.waitForWork()
    XCTAssertEqual(installedNote(model)?.contains("Hello.dmg couldn't go to the Trash"), true)
    XCTAssertFalse(closed)
  }

  @MainActor
  func testOnlyAFinishedWindowStartsOver() async throws {
    let (installer, _, _, folder, image) = try makeDiskImageScenario(
      spctl: (3, "source=Unnotarized Developer ID"))
    let refused = await install(image, installer, values(folder, allow: false))
    XCTAssertTrue(refused.isFinished)
    try makeApp(in: folder, name: "Hello", version: "0.9")
    let asking = await install(image, installer, values(folder, allow: true))
    XCTAssertFalse(asking.isFinished)
  }

  func testFingerprintCoversTheWholeAppButNotFinderFiles() throws {
    let app = try makeApp(in: root, name: "Hello", executable: "x")
    let resources = app.appendingPathComponent("Contents/Frameworks/A.framework", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    let before = FileFingerprint.app(at: app)
    try Data().write(to: app.appendingPathComponent("Contents/.DS_Store"))
    XCTAssertEqual(FileFingerprint.app(at: app), before)
    try Data("new".utf8).write(to: resources.appendingPathComponent("A"))
    XCTAssertNotEqual(FileFingerprint.app(at: app), before)
  }

  @MainActor
  func testCancellingDuringTheLastCheckInstallsNothing() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let model = InstallWindowModel(
      image: image, installer: installer, values: values(folder, allow: true))
    shell.onSpctl = { await model.handle(.escape) }
    model.start()
    await model.waitForWork()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("Hello.app").path))
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertEqual(try stagingContents(), [])
  }

  @MainActor
  func testTheWindowClosesByItselfOnlyWhenThereIsNothingToRead() async throws {
    for opens in [true, false] {
      try? FileManager.default.removeItem(at: root)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
        spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
      workspace.launches = opens
      let model = InstallWindowModel(
        image: image, installer: installer, values: values(folder, allow: false), closeDelay: .zero)
      var closed = false
      model.close = { closed = true }
      model.start()
      await model.waitForWork()
      XCTAssertEqual(closed, opens)
      XCTAssertEqual(installedNote(model)?.contains("couldn't be opened"), !opens)
    }
  }

  func testWindowKeys() {
    XCTAssertEqual(InstallWindowModel.Key(keyCode: 36, flags: []), .enter)
    XCTAssertEqual(InstallWindowModel.Key(keyCode: 76, flags: []), .enter)
    XCTAssertEqual(InstallWindowModel.Key(keyCode: 53, flags: []), .escape)
    XCTAssertNil(InstallWindowModel.Key(keyCode: 36, flags: .command))
    XCTAssertNil(InstallWindowModel.Key(keyCode: 0, flags: []))
  }

  @MainActor
  func testIconComesFromTheAppItself() throws {
    let app = try makeApp(in: root, name: "Hello")
    let plist = app.appendingPathComponent("Contents/Info.plist")
    let info = try XCTUnwrap(NSMutableDictionary(contentsOf: plist))
    info["CFBundleIconFile"] = "AppIcon"
    try info.write(to: plist)
    let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    let image = NSImage(size: NSSize(width: 7, height: 7), flipped: false) { _ in true }
    try XCTUnwrap(image.tiffRepresentation).write(to: resources.appendingPathComponent("AppIcon.icns"))
    XCTAssertEqual(InstallWindowModel.icon(of: app).size, NSSize(width: 7, height: 7))
  }

  @MainActor
  func testTheWindowNamesTheAppWhileItIsBeingChecked() async throws {
    let (installer, shell, _, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let model = InstallWindowModel(
      image: image, installer: installer, values: values(folder, allow: false), closeDelay: .zero)
    XCTAssertEqual(model.name, "Hello.dmg")
    var seen: [String?] = []
    shell.onSpctl = { await MainActor.run { seen = [model.name, model.version] } }
    model.start()
    await model.waitForWork()
    XCTAssertEqual(seen, ["Hello", "1.0"])
  }

  func testOnlyUnsignedAppsNeedTheImageChecksum() async throws {
    let (made, shell, _, folder, image) = try makeDiskImageScenario(
      spctl: (3, "rejected\nsource=no usable signature\n"))
    var installer = made
    guard case .ready(let signed) = try await installer.prepare(source: image, installFolder: folder)
    else { return XCTFail("not prepared") }
    await installer.discard(signed)
    XCTAssertTrue(shell.calls.contains { $0.hasPrefix("hdiutil attach -noverify") })
    XCTAssertFalse(shell.calls.contains { $0.hasPrefix("hdiutil verify") })

    installer.signature = { _ in .unsigned }
    shell.codesign = CLIProcessResult(exitCode: 1, standardOutput: "", standardError: "")
    guard case .ready(let intact) = try await installer.prepare(source: image, installFolder: folder)
    else { return XCTFail("not prepared") }
    await installer.discard(intact)
    XCTAssertEqual(intact.assessment, .unidentified(reason: "not signed"))
    XCTAssertTrue(shell.calls.contains("hdiutil verify \(image.path) -quiet"))

    shell.verifies = false
    guard case .ready(let damaged) = try await installer.prepare(source: image, installFolder: folder)
    else { return XCTFail("not prepared") }
    await installer.discard(damaged)
    XCTAssertEqual(damaged.assessment, .refused(reason: "The disk image is damaged"))
  }

  @MainActor
  func testStepsAreReportedInOrder() async throws {
    let (installer, _, _, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    var steps: [InstallStep] = []
    _ = try await installer.prepare(
      source: image, installFolder: folder,
      onStep: { step in await MainActor.run { steps.append(step) } })
    XCTAssertEqual(steps, [.copying, .checking])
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

  @MainActor
  func testRefusedAppIsNeverInstalledEvenWhenAllowed() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (3, "rejected\nsource=Something Else\n"))
    let model = await install(image, installer, values(folder, allow: true))
    XCTAssertEqual(stoppedMessage(model), "macOS rejected the app (Something Else).")
    XCTAssertEqual(workspace.trashed, [])
  }

  @MainActor
  func testReplacingAnAppWaitsForConfirmation() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")

    let model = await install(image, installer, values(folder, allow: false))
    XCTAssertEqual(model.state, .confirming)
    XCTAssertEqual(model.prepared?.existingVersion, "0.9")
    XCTAssertEqual(model.prepared?.version, "1.0")
    XCTAssertEqual(version(of: old), "0.9", "installed app untouched")
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path), "image kept")
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertEqual(try stagingContents().count, 1, "staged app kept for the confirmation")
  }

  @MainActor
  func testOnlyTheDialogReplacesTheOldAppAndOnlyOnce() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    let model = await install(image, installer, values(folder, allow: false))

    model.handle(.enter)
    XCTAssertEqual(model.state, .confirming, "Return doesn't answer the question")
    model.replace()
    XCTAssertEqual(model.state, .working(.installing))
    model.replace()
    model.handle(.escape)
    XCTAssertEqual(model.state, .working(.installing), "nothing to cancel while files move")
    await model.waitForWork()
    XCTAssertEqual(installedNote(model)?.contains("old version moved to Trash"), true)
    XCTAssertEqual(version(of: old), "1.0")
    XCTAssertEqual(workspace.trashed, [old, image])
    XCTAssertEqual(workspace.launched, [old])
    XCTAssertEqual(try stagingContents(), [])
  }

  @MainActor
  func testCancelledReplacementKeepsTheInstalledAppAndImage() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    let model = await install(image, installer, values(folder, allow: false))
    // The real window calls windowClosed() however it closes.
    var closed = false
    model.close = { [unowned model] in
      closed = true
      model.windowClosed()
    }

    model.handle(.escape)
    XCTAssertTrue(closed)
    model.handle(.enter)
    await model.waitForWork()
    XCTAssertEqual(version(of: old), "0.9")
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertEqual(try stagingContents(), [], "staged copy removed")
  }

  @MainActor
  func testConfirmingAfterTheInstalledAppWasUpdatedChangesNothing() async throws {
    try await assertConfirmingStops { app in
      try FileManager.default.moveItem(at: app, to: self.root.appendingPathComponent("Aside.app"))
      try self.makeApp(in: app.deletingLastPathComponent(), name: "Hello", version: "2.0")
    } check: { app, installer, image in
      XCTAssertEqual(self.version(of: app), "2.0")
      // Running Install App again reviews the copy that is there now.
      let model = await self.install(
        image, installer, self.values(app.deletingLastPathComponent(), allow: false))
      XCTAssertEqual(model.state, .confirming)
      XCTAssertEqual(model.prepared?.existingVersion, "2.0")
    }
  }

  @MainActor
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

  @MainActor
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

  @MainActor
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

    do {
      _ = try await installer.install(
        prepared, allowUnidentified: false, openAfterInstall: true, trashSource: true)
      XCTFail("replaced an app nobody reviewed")
    } catch {
      XCTAssertEqual(
        error as? InstallerError,
        .destinationChanged(name: "Hello.app", folder: folder.path))
    }
    XCTAssertEqual(version(of: appeared), "2.0")
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
  }

  @MainActor
  func testADifferentImageAtTheSamePathIsKept() async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let old = try makeApp(in: folder, name: "Hello", version: "0.9")
    let model = await install(image, installer, values(folder, allow: false))
    try FileManager.default.moveItem(at: image, to: root.appendingPathComponent("Aside.dmg"))
    try Data("another image".utf8).write(to: image)

    model.replace()
    await model.waitForWork()
    XCTAssertEqual(installedNote(model)?.contains("Hello.dmg changed since"), true)
    XCTAssertEqual(version(of: old), "1.0", "the reviewed app still installs")
    XCTAssertEqual(try Data(contentsOf: image), Data("another image".utf8))
    XCTAssertEqual(workspace.trashed, [old])
  }

  @MainActor
  func testLicenseAgreementOpensTheImageInstead() async throws {
    let (installer, shell, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, ""), license: true)
    let model = await install(image, installer, values(folder, allow: false))
    XCTAssertEqual(
      model.state,
      .stopped(
        title: "Finish by Hand",
        message: "It shows a license agreement, so Easy Installer opened Hello.dmg for you."))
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

  func testAMissingFolderStopsBeforeCopyingButNotAManualInstall() async throws {
    let (installer, shell, workspace, _, image) = try makeDiskImageScenario(spctl: (0, ""))
    do {
      _ = try await installer.prepare(
        source: image, installFolder: root.appendingPathComponent("Missing"))
      XCTFail()
    } catch let error as InstallerError {
      XCTAssertEqual(error, .notAFolder(root.appendingPathComponent("Missing").path))
    }
    XCTAssertFalse(shell.calls.contains { $0.hasPrefix("ditto") })
    XCTAssertTrue(shell.calls.contains { $0.hasPrefix("hdiutil detach") })

    shell.license = true
    guard case .openedManually = try await installer.prepare(
      source: image, installFolder: root.appendingPathComponent("Missing"))
    else { return XCTFail("not opened") }
    XCTAssertEqual(workspace.opened, [image])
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

  /// Asks to replace Hello 0.9 with 1.0, applies `change` to the installed app while the window waits,
  /// confirms, and expects nothing to be trashed, installed or launched.
  @MainActor
  private func assertConfirmingStops(
    after change: (URL) throws -> Void,
    check: (URL, Installer, URL) async throws -> Void
  ) async throws {
    let (installer, _, workspace, folder, image) = try makeDiskImageScenario(
      spctl: (0, "accepted\nsource=Notarized Developer ID\n"))
    let app = try makeApp(in: folder, name: "Hello", version: "0.9", executable: "original")
    let model = await install(image, installer, values(folder, allow: false))
    XCTAssertEqual(model.state, .confirming)
    try change(app)

    model.replace()
    await model.waitForWork()
    XCTAssertEqual(stoppedMessage(model)?.contains("nothing was moved"), true)
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path), "image kept")
    XCTAssertEqual(workspace.trashed, [])
    XCTAssertEqual(workspace.launched, [])
    XCTAssertEqual(try stagingContents(), [], "staged copy removed")
    try await check(app, installer, image)
  }

  /// Runs an install the way the window does, until it finishes, stops or asks.
  @MainActor
  private func install(
    _ image: URL, _ installer: Installer, _ values: EasyInstallerSettings.Values
  ) async -> InstallWindowModel {
    let model = InstallWindowModel(
      image: image, installer: installer, values: values, closeDelay: .zero)
    model.start()
    await model.waitForWork()
    return model
  }

  private func version(of app: URL) -> String? {
    Installer.infoDictionary(of: app)?["CFBundleShortVersionString"] as? String
  }

  private func values(_ folder: URL, allow: Bool) -> EasyInstallerSettings.Values {
    EasyInstallerSettings.Values(
      installFolder: folder, allowFromAnywhere: allow)
  }

  @MainActor
  private func installedNote(_ model: InstallWindowModel) -> String? {
    if case .installed(let note) = model.state { return note }
    return nil
  }

  @MainActor
  private func stoppedMessage(_ model: InstallWindowModel) -> String? {
    if case .stopped("Not Installed", let message) = model.state { return message }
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

  /// `spctl` is its exit code and, after `source=`, the source it names.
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
    shell.mountPoints = [volume.path]
    shell.license = license
    shell.encrypted = encrypted
    let source = spctl.1.components(separatedBy: "source=").dropFirst().first?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    shell.spctl = CLIProcessResult(
      exitCode: spctl.0,
      standardOutput: Fixtures.gatekeeper(accepted: spctl.0 == 0, source: source), standardError: "")
    let workspace = FakeWorkspace()
    workspace.trashFolder = root.appendingPathComponent("Trash", isDirectory: true)
    let installer = Installer(
      shell: shell, workspace: workspace.workspace, signature: { _ in .certificate },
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
  var mountPoints = ["/Volumes/Fake"]
  var detaches = true
  var clearsQuarantine = true
  /// Run just before a tool answers, by its first argument.
  var hooks: [String: @Sendable () async -> Void] = [:]
  var license = false
  var encrypted = false
  var verifies = true
  var spctl = CLIProcessResult(exitCode: 0, standardOutput: "", standardError: "accepted")
  var onSpctl: (@Sendable () async -> Void)?
  var codesign = CLIProcessResult(exitCode: 0, standardOutput: "", standardError: "")

  var calls: [String] { lock.withLock { recorded } }

  func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws
    -> CLIProcessResult
  {
    let tool = URL(fileURLWithPath: executable).lastPathComponent
    lock.withLock { recorded.append(([tool] + arguments).joined(separator: " ")) }
    let ok = CLIProcessResult(exitCode: 0, standardOutput: "", standardError: "")
    let failed = CLIProcessResult(exitCode: 1, standardOutput: "", standardError: "failed")
    if let hook = arguments.first.flatMap({ hooks[$0] }) { await hook() }
    switch (tool, arguments.first) {
    case ("hdiutil", "detach"): return detaches ? ok : failed
    case ("xattr", _): return clearsQuarantine ? ok : failed
    case ("hdiutil", "isencrypted"):
      return CLIProcessResult(exitCode: 0, standardOutput: Fixtures.isEncrypted(encrypted), standardError: "")
    case ("hdiutil", "imageinfo"):
      return CLIProcessResult(
        exitCode: 0, standardOutput: Fixtures.imageInfo(license: license), standardError: "")
    case ("hdiutil", "verify"):
      return CLIProcessResult(exitCode: verifies ? 0 : 1, standardOutput: "", standardError: "")
    case ("hdiutil", "attach"):
      return CLIProcessResult(
        exitCode: 0, standardOutput: Fixtures.attach(mountPoints: mountPoints),
        standardError: "hdiutil: WARNING: deprecated")
    case ("ditto", _):
      let paths = arguments.filter { !$0.hasPrefix("-") }
      try FileManager.default.createDirectory(
        at: URL(fileURLWithPath: paths[1]).deletingLastPathComponent(),
        withIntermediateDirectories: true)
      try FileManager.default.copyItem(atPath: paths[0], toPath: paths[1])
      return ok
    case ("codesign", _): return codesign
    case ("spctl", _):
      await onSpctl?()
      return spctl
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
  var launches = true
  var opens = true
  var failsMovesTo: URL?
  var failsToTrash: URL?

  var opened: [URL] { lock.withLock { openedURLs } }
  var launched: [URL] { lock.withLock { launchedURLs } }
  var trashed: [URL] { lock.withLock { trashedURLs } }

  var workspace: InstallerWorkspace {
    InstallerWorkspace(
      open: { url in self.lock.withLock { self.openedURLs.append(url) }; return self.opens },
      launchApp: { url in self.lock.withLock { self.launchedURLs.append(url) }; return self.launches },
      // Moves into a test folder, never the real Trash.
      trash: { url in
        if url == self.failsToTrash { throw CocoaError(.fileWriteNoPermission) }
        let folder = try XCTUnwrap(self.trashFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let trashed = folder.appendingPathComponent(UUID().uuidString + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: trashed)
        self.lock.withLock { self.trashedURLs.append(url) }
        return trashed
      },
      move: { source, destination in
        if destination.path == self.failsMovesTo?.path { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.moveItem(at: source, to: destination)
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

  /// From `spctl --assess --raw` on macOS 27.2.1.
  static func gatekeeper(accepted: Bool, source: String?) -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>assessment:authority</key>
    	<dict>
    		<key>assessment:authority:flags</key>
    		<integer>0</integer>
    		\(source.map { "<key>assessment:authority:source</key><string>\($0)</string>" } ?? "")
    	</dict>
    	<key>assessment:remote</key>
    	<true/>
    	<key>assessment:verdict</key>
    	<\(accepted ? "true" : "false")/>
    </dict>
    </plist>
    """
  }

  static func attach(mountPoint: String) -> String { attach(mountPoints: [mountPoint]) }

  static func attach(mountPoints: [String]) -> String {
    let volumes = mountPoints.enumerated().map { index, path in
      """
      <dict>
      	<key>dev-entry</key>
      	<string>/dev/disk7s\(index + 1)</string>
      	<key>mount-point</key>
      	<string>\(path)</string>
      	<key>volume-kind</key>
      	<string>apfs</string>
      </dict>
      """
    }.joined(separator: "\n")
    return """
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
    \(volumes)
    	</array>
    </dict>
    </plist>
    """
  }
}
