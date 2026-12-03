import AppKit
import Foundation
import TunaKit
import XCTest
@testable import PasswordStoreExtension

final class HostCatalogTests: XCTestCase {
    @MainActor
    func testPasswordStoreIsDiscoverableByName() async throws {
        let bundle = Bundle(for: PasswordStoreExtension.self)
        let plugin = try PasswordStoreExtension(bundle: bundle)
        let declaration = try XCTUnwrap(plugin.registeredCatalogs.first)
        XCTAssertEqual(declaration.definition.identifier, "password-store")
        let catalog = declaration.catalogType.init(definition: declaration.definition)
        await catalog.scan()
        XCTAssertEqual(catalog.objects.map(\.title), ["Password Store"])
    }

    @MainActor
    func testBrowsingAnEmptyStoreOffersInsertAndGenerate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plugin = try PasswordStoreExtension(bundle: Bundle(for: PasswordStoreExtension.self))
        let declaration = try XCTUnwrap(plugin.registeredCatalogs.first)
        let catalog = declaration.catalogType.init(definition: declaration.definition)
        await catalog.scan()
        let registration = try XCTUnwrap(plugin.registeredActionCatalogs.first)
        let actions = PasswordStoreActionsCatalog(
            definition: registration.definition,
            configuration: { StoreConfiguration(rootPath: directory.path) },
            recency: Recency()
        )
        let browse = try XCTUnwrap(actions.actions.first { $0.id == "browse" })
        let root = try XCTUnwrap(catalog.objects.first)
        guard case let .results(items) = await browse.callback(root, nil) else {
            return XCTFail("Expected actionable results for an empty store")
        }
        XCTAssertEqual(items.map(\.title), ["Insert", "Generate"])
    }

    @MainActor
    func testOpeningEntryExposesOnlyFieldLabelsAndPrivateActions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entryURL = directory.appendingPathComponent("Portal.gpg")
        try "  fixture password  \nUser: fixture username\n".write(to: entryURL, atomically: true, encoding: .utf8)
        let executableURL = directory.appendingPathComponent("gpg2")
        try "#!/bin/sh\nexec /bin/cat\n".write(
            to: executableURL, atomically: true, encoding: .utf8
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)
        let plugin = try PasswordStoreExtension(bundle: Bundle(for: PasswordStoreExtension.self))
        let registration = try XCTUnwrap(plugin.registeredCatalogs.first)
        let catalog = registration.catalogType.init(definition: registration.definition)
        await catalog.scan()
        let actionDefinition = try XCTUnwrap(plugin.registeredActionCatalogs.first).definition
        let actions = PasswordStoreActionsCatalog(
            definition: actionDefinition,
            configuration: { StoreConfiguration(rootPath: directory.path, executableSearchPaths: directory.path) },
            recency: Recency()
        )
        let browse = try XCTUnwrap(actions.actions.first { $0.id == "browse" })
        let showFields = try XCTUnwrap(actions.actions.first { $0.id == "show-fields" })
        let root = try XCTUnwrap(catalog.objects.first)
        guard case let .results(items) = await browse.callback(root, nil) else {
            return XCTFail("Expected the store entry")
        }
        let portal = try XCTUnwrap(items.first { $0.title == "Portal" })
        guard case let .results(fields) = try await openFields(using: showFields, for: portal) else {
            return XCTFail("Expected fields")
        }
        XCTAssertEqual(fields.map(\.title), ["Password", "User"])
        XCTAssertEqual(fields.flatMap(\.searchKeys), ["Password", "User"])
        XCTAssertTrue(fields.allSatisfy { $0.detail == nil && $0.extended == nil && !($0 is TextValueProviding) })
        let field = try XCTUnwrap(fields.first)
        let fieldActions = actions.actions.filter { $0.supportedSubjectTypes.contains(field.typeID) }
        let ranking = try XCTUnwrap(plugin.defaultActionRankings.first { $0.typeID == field.typeID })
        XCTAssertEqual(fieldActions.map(\.id), ["paste", "copy"])
        XCTAssertEqual(ranking.actions.map(\.actionID), ["paste", "copy"])
        XCTAssertTrue(fieldActions.allSatisfy { !$0.recordsCommandHistory })
    }

    @MainActor
    func testOpeningBrokenEntryPresentsASanitizedFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = try EntryName(rawValue: "Private fixture name")
        try Data("dummy ciphertext".utf8).write(to: directory.appendingPathComponent(entry.rawValue + ".gpg"))
        let executableURL = directory.appendingPathComponent("gpg2")
        try "#!/bin/sh\nprintf '%s' 'dummy sensitive output'\nexit 1\n".write(
            to: executableURL, atomically: true, encoding: .utf8
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)
        let configuration = StoreConfiguration(rootPath: directory.path, executableSearchPaths: directory.path)
        let store = try PasswordStore(configuration: configuration)
        let subject = PasswordStoreEntryItem(
            entry: entry,
            context: PasswordStoreContext(root: store.rootIdentity, pasteTarget: nil)
        )
        var notices: [String] = []
        let catalog = PasswordStoreActionsCatalog(
            definition: ActionCatalogDefinition(identifier: "password-store-actions", name: "Password Store Actions"),
            configuration: { configuration },
            recency: Recency(),
            presentNotice: { notices.append($0) }
        )
        let action = try XCTUnwrap(catalog.actions.first { $0.id == "show-fields" })
        guard case let .failure(message) = try await openFields(using: action, for: subject) else {
            return XCTFail("Expected failure for a corrupt encrypted entry")
        }
        let expected = "Could not decrypt this entry. Check your GPG configuration."
        XCTAssertEqual(message, expected)
        XCTAssertEqual(notices, [expected])
    }

    @MainActor
    func testSlowFieldOpeningYieldsTheQueueAndReusesOnlyMatchingPrivateDescriptors() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = try EntryName(rawValue: "Private fixture")
        let entryURL = directory.appendingPathComponent(entry.rawValue + ".gpg")
        try Data("fixture password\nUser: fixture user\n".utf8).write(to: entryURL)
        let executableURL = directory.appendingPathComponent("gpg2")
        try "#!/bin/sh\nexec /bin/cat\n".write(to: executableURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)

        let (permissions, permission) = AsyncStream<Void>.makeStream()
        let deadline = Task {
            try await Task.sleep(for: .seconds(5))
            permission.finish()
        }
        defer { deadline.cancel(); permission.finish() }
        let decryptionAttempts = LockedValue(0)
        let configuration = StoreConfiguration(rootPath: directory.path, executableSearchPaths: directory.path)
        let store = try PasswordStore(configuration: configuration)
        let context = PasswordStoreContext(root: store.rootIdentity, pasteTarget: nil)
        let subject = PasswordStoreEntryItem(entry: entry, context: context)
        var notices: [String] = []
        let catalog = PasswordStoreActionsCatalog(
            definition: ActionCatalogDefinition(identifier: "password-store-actions", name: "Password Store Actions"),
            configuration: { configuration },
            passphrase: {
                decryptionAttempts.withValue { $0 += 1 }
                var iterator = permissions.makeAsyncIterator()
                _ = await iterator.next()
                return nil
            },
            recency: Recency(),
            presentNotice: { notices.append($0) }
        )
        let action = try XCTUnwrap(catalog.actions.first { $0.id == "show-fields" })
        let browse = try XCTUnwrap(catalog.actions.first { $0.id == "browse" })
        let root = PasswordStoreCatalogItem(id: "browse", title: "Password Store", symbol: "lock.shield", type: .passwordStoreRoot)
        let initialResult = await action.callback(subject, nil)
        guard case let .background(task) = initialResult,
              case let .results(items) = await browse.callback(root, nil) else {
            return XCTFail("Expected other commands to complete while the field opening waits")
        }
        XCTAssertEqual(items.first?.id, subject.id)
        XCTAssertEqual(task.title, "Open Password Store Fields")
        XCTAssertTrue(notices.isEmpty)
        permission.yield()
        let completion = try await detachedCompletion(initialResult)
        guard case .successWithoutResult = completion.disposition,
              case let .results(fields) = await action.callback(subject, nil) else {
            return XCTFail("Expected the next Show Fields command to stage descriptors privately")
        }
        XCTAssertEqual(fields.map(\.title), ["Password", "User"])
        XCTAssertEqual(notices, ["Password Store fields are ready. Choose Show Fields again."])
        XCTAssertEqual(decryptionAttempts.value, 1)

        let refresh = await action.callback(subject, nil)
        permission.yield()
        let refreshCompletion = try await detachedCompletion(refresh)
        guard case .successWithoutResult = refreshCompletion.disposition else {
            return XCTFail("Expected another completed field preparation")
        }
        try Data("replacement fixture\nRegion: fixture region\n".utf8).write(to: entryURL, options: .atomic)
        permission.yield()
        guard case let .results(replacementFields) = try await openFields(using: action, for: subject) else {
            return XCTFail("Expected fields from the replacement entry")
        }
        XCTAssertEqual(replacementFields.map(\.title), ["Password", "Region"])
        XCTAssertEqual(decryptionAttempts.value, 3)
    }

    @MainActor
    func testEntryWithNoRecognizedFieldsReportsAReason() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = try EntryName(rawValue: "Empty fixture")
        try Data("\nunrecognized text\n".utf8).write(to: directory.appendingPathComponent(entry.rawValue + ".gpg"))
        let executableURL = directory.appendingPathComponent("gpg2")
        try "#!/bin/sh\nexec /bin/cat\n".write(to: executableURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)
        let configuration = StoreConfiguration(rootPath: directory.path, executableSearchPaths: directory.path)
        let store = try PasswordStore(configuration: configuration)
        let subject = PasswordStoreEntryItem(entry: entry, context: PasswordStoreContext(root: store.rootIdentity, pasteTarget: nil))
        var notices: [String] = []
        let catalog = PasswordStoreActionsCatalog(
            definition: ActionCatalogDefinition(identifier: "password-store-actions", name: "Password Store Actions"),
            configuration: { configuration },
            recency: Recency(),
            presentNotice: { notices.append($0) }
        )
        let action = try XCTUnwrap(catalog.actions.first { $0.id == "show-fields" })
        guard case let .failure(message) = try await openFields(using: action, for: subject) else {
            return XCTFail("Expected an explanation for the empty entry")
        }
        XCTAssertEqual(message, "The entry has no password or recognized fields.")
        XCTAssertEqual(notices, [message])
    }

    @MainActor
    func testInsertFormRunsOutsideTheQueueAndCancelsQuietly() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = StoreConfiguration(rootPath: directory.path, executableSearchPaths: directory.path)
        let store = try PasswordStore(configuration: configuration)
        let context = PasswordStoreContext(root: store.rootIdentity, pasteTarget: nil)
        let subject = PasswordStoreCommandItem(id: "insert", title: "Insert", symbol: "plus", type: .passwordStoreInsert, context: context)
        let prompt = XCTestExpectation(description: "The insert form is waiting for input")
        let (inputs, submission) = AsyncStream<PasswordStoreInput>.makeStream()
        defer { submission.finish() }
        var asks = 0
        let catalog = PasswordStoreActionsCatalog(
            definition: ActionCatalogDefinition(identifier: "password-store-actions", name: "Password Store Actions"),
            configuration: { configuration },
            recency: Recency(),
            ask: { request in
                guard case .insert = request else { throw CancellationError() }
                asks += 1
                prompt.fulfill()
                var iterator = inputs.makeAsyncIterator()
                return await iterator.next()
            },
            presentNotice: { _ in XCTFail("Canceling form entry must be quiet") }
        )
        let insert = try XCTUnwrap(catalog.actions.first { $0.id == "insert" })
        let browse = try XCTUnwrap(catalog.actions.first { $0.id == "browse" })
        let root = PasswordStoreCatalogItem(id: "browse", title: "Password Store", symbol: "lock.shield", type: .passwordStoreRoot)
        let command = await insert.callback(subject, nil)
        let task = try XCTUnwrap(backgroundTask(command))
        XCTAssertEqual(task.routing, .detached)
        XCTAssertEqual(asks, 0)

        let work = Task { await task.work() }
        let running = await XCTWaiter.fulfillment(of: [prompt], timeout: 2)
        XCTAssertEqual(running, .completed)
        guard case let .results(items) = await browse.callback(root, nil) else {
            return XCTFail("Expected browsing to remain available while the form waits")
        }
        XCTAssertEqual(items.map(\.title), ["Insert", "Generate"])
        submission.finish()
        let completion = await work.value
        guard case .successWithoutResult = completion.disposition else {
            return XCTFail("Expected a quiet cancellation of the form")
        }
        XCTAssertNil(completion.standardOutput)
        XCTAssertEqual(asks, 1)
        XCTAssertTrue(try store.entries().isEmpty)
    }

    @MainActor
    func testCancelingDeleteInTunaReviewLeavesTheEntryIntact() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entryURL = directory.appendingPathComponent("Portal.gpg")
        try Data("dummy entry".utf8).write(to: entryURL)
        let plugin = try PasswordStoreExtension(bundle: Bundle(for: PasswordStoreExtension.self))
        let registration = try XCTUnwrap(plugin.registeredCatalogs.first)
        let catalog = registration.catalogType.init(definition: registration.definition)
        await catalog.scan()
        let actionDefinition = try XCTUnwrap(plugin.registeredActionCatalogs.first).definition
        let actions = PasswordStoreActionsCatalog(
            definition: actionDefinition,
            configuration: { StoreConfiguration(rootPath: directory.path, executableSearchPaths: directory.path) },
            recency: Recency(),
            presentNotice: { _ in XCTFail("Canceling a review must be quiet") }
        )
        let browse = try XCTUnwrap(actions.actions.first { $0.id == "browse" })
        let delete = try XCTUnwrap(actions.actions.first { $0.id == "delete" })
        let root = try XCTUnwrap(catalog.objects.first)
        guard case let .results(items) = await browse.callback(root, nil) else {
            return XCTFail("Expected the store entry")
        }
        let portal = try XCTUnwrap(items.first { $0.title == "Portal" })
        guard case let .review(review) = await delete.callback(portal, nil) else {
            return XCTFail("Expected a delete review")
        }
        XCTAssertTrue(review.presentation.isDestructive)
        XCTAssertTrue(FileManager.default.fileExists(atPath: entryURL.path))
        guard case .cancelled = await review.handler(.cancel) else {
            return XCTFail("Expected a quiet cancellation")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: entryURL.path))
    }

    @MainActor
    func testDeleteConfirmationProtectsAnEntryReplacedDuringReview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entryURL = directory.appendingPathComponent("Portal.gpg")
        try Data("original dummy entry".utf8).write(to: entryURL)
        let executableURL = directory.appendingPathComponent("pass")
        try "#!/bin/sh\nfor entry do :; done\nexec /bin/rm -- \"$PASSWORD_STORE_DIR/$entry.gpg\"\n".write(
            to: executableURL, atomically: true, encoding: .utf8
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)
        let plugin = try PasswordStoreExtension(bundle: Bundle(for: PasswordStoreExtension.self))
        let registration = try XCTUnwrap(plugin.registeredCatalogs.first)
        let catalog = registration.catalogType.init(definition: registration.definition)
        await catalog.scan()
        let actionDefinition = try XCTUnwrap(plugin.registeredActionCatalogs.first).definition
        let actions = PasswordStoreActionsCatalog(
            definition: actionDefinition,
            configuration: { StoreConfiguration(rootPath: directory.path, executableSearchPaths: directory.path) },
            recency: Recency()
        )
        let browse = try XCTUnwrap(actions.actions.first { $0.id == "browse" })
        let delete = try XCTUnwrap(actions.actions.first { $0.id == "delete" })
        let root = try XCTUnwrap(catalog.objects.first)
        guard case let .results(items) = await browse.callback(root, nil) else {
            return XCTFail("Expected the store entry")
        }
        let portal = try XCTUnwrap(items.first { $0.title == "Portal" })
        guard case let .review(review) = await delete.callback(portal, nil) else {
            return XCTFail("Expected a delete review")
        }
        let replacement = Data("replacement dummy entry".utf8)
        try replacement.write(to: entryURL, options: .atomic)
        let outdated = await review.handler(.confirm(selectedRowIDs: review.presentation.defaultSelectedRowIDs))
        let outdatedCompletion = try await detachedCompletion(outdated)
        guard case .failure = outdatedCompletion.disposition else {
            return XCTFail("A review must only confirm the previously selected entry")
        }
        XCTAssertEqual(try Data(contentsOf: entryURL), replacement)
        guard case let .review(newReview) = await delete.callback(portal, nil) else {
            return XCTFail("Expected a fresh review to allow deletion")
        }
        let confirmed = await newReview.handler(.confirm(selectedRowIDs: newReview.presentation.defaultSelectedRowIDs))
        let confirmedCompletion = try await detachedCompletion(confirmed)
        guard case .successWithoutResult = confirmedCompletion.disposition,
              case let .results(remaining) = await browse.callback(root, nil) else {
            return XCTFail("Expected deletion in the background and a refreshed list after browsing again")
        }
        XCTAssertEqual(remaining.map(\.title), ["Insert", "Generate"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: entryURL.path))
    }

    @MainActor
    func testPasteWithoutAPreviousAppLeavesTheClipboardUnchanged() async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("password-store-paste-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString("dummy existing text", forType: .string))
        let change = board.changeCount
        let delivery = PasswordStoreDelivery(pasteboard: board)

        do {
            try await delivery.deliver("dummy credential", kind: .paste, target: nil)
            XCTFail("Expected Paste to require a previously focused app")
        } catch PasswordStoreInterfaceError.previousAppUnavailable {
            XCTAssertEqual(board.changeCount, change)
            XCTAssertEqual(board.string(forType: .string), "dummy existing text")
        }
    }

    @MainActor
    func testCopyPreservesWhitespaceAndPromotesEntryAfterCanceledPaste() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pasteboardName = "password-store-host-test-\(UUID().uuidString)"
        try Data("unused".utf8).write(to: directory.appendingPathComponent("Alpha.gpg"))
        try Data("  fixture password  \n".utf8).write(to: directory.appendingPathComponent("Portal.gpg"))
        let executableURL = directory.appendingPathComponent("gpg2")
        try "#!/bin/sh\nexec /bin/cat\n".write(
            to: executableURL, atomically: true, encoding: .utf8
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)
        let board = NSPasteboard(name: NSPasteboard.Name(pasteboardName))
        defer { board.releaseGlobally() }
        let delivery = PasswordStoreDelivery(pasteboard: board)
        let plugin = try PasswordStoreExtension(bundle: Bundle(for: PasswordStoreExtension.self))
        let registration = try XCTUnwrap(plugin.registeredCatalogs.first)
        let catalog = registration.catalogType.init(definition: registration.definition)
        await catalog.scan()
        let actionDefinition = try XCTUnwrap(plugin.registeredActionCatalogs.first).definition
        let coordinator = PasswordStoreActionsCatalog(
            definition: actionDefinition,
            configuration: { StoreConfiguration(rootPath: directory.path, executableSearchPaths: directory.path) },
            recency: Recency(),
            deliver: { value, kind, target in
                if kind == .paste { throw CancellationError() }
                try await delivery.deliver(value, kind: kind, target: target)
            }
        )
        let actions = Dictionary(uniqueKeysWithValues: coordinator.actions.map { ($0.id, $0) })
        let browse = try XCTUnwrap(actions["browse"])
        let showFields = try XCTUnwrap(actions["show-fields"])
        let paste = try XCTUnwrap(actions["paste"])
        let copy = try XCTUnwrap(actions["copy"])
        let root = try XCTUnwrap(catalog.objects.first)
        guard case let .results(items) = await browse.callback(root, nil) else {
            return XCTFail("Expected the store entries")
        }
        let portal = try XCTUnwrap(items.first { $0.title == "Portal" })
        guard case let .results(fields) = try await openFields(using: showFields, for: portal) else {
            return XCTFail("Expected fields")
        }
        let password = try XCTUnwrap(fields.first)
        let pasteCompletion = try await detachedCompletion(await paste.callback(password, nil))
        guard case .successWithoutResult = pasteCompletion.disposition,
              case let .results(afterCancel) = await browse.callback(root, nil) else {
            return XCTFail("Expected a quiet paste cancellation")
        }
        XCTAssertEqual(afterCancel.first?.title, "Alpha")
        XCTAssertNil(board.string(forType: .string))
        let copyCompletion = try await detachedCompletion(await copy.callback(password, nil))
        guard case .successWithoutResult = copyCompletion.disposition,
              case let .results(afterCopy) = await browse.callback(root, nil) else {
            return XCTFail("Expected a successful copy")
        }
        XCTAssertEqual(board.string(forType: .string), "  fixture password  ")
        XCTAssertTrue(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true)
        XCTAssertTrue(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == true)
        XCTAssertEqual(afterCopy.first?.title, "Portal")
    }

    @MainActor
    private func openFields(using action: CatalogAction, for item: CatalogItem) async throws -> ActionResult {
        let result = await action.callback(item, nil)
        guard case .background = result else { return result }
        let completion = try await detachedCompletion(result)
        if case .failure(let message) = completion.disposition { return .failure(message) }
        return await action.callback(item, nil)
    }

    @MainActor
    private func detachedCompletion(_ result: ActionResult) async throws -> CommandTaskCompletion {
        let task = try XCTUnwrap(backgroundTask(result))
        XCTAssertEqual(task.routing, .detached)
        let completion = await task.work()
        XCTAssertNil(completion.standardOutput)
        return completion
    }

    private func backgroundTask(_ result: ActionResult) -> CommandBackgroundTask? {
        if case .background(let task) = result { return task }
        return nil
    }
}
