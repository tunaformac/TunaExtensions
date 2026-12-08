import Foundation
import TunaKit

final class PasswordStoreActionsCatalog: ActionCatalog {
    private struct FieldSelectionKey: Equatable {
        let revision: StoreEntryRevision
        let processIdentifier: Int32?
        let launchDate: Date?

        init(revision: StoreEntryRevision, target: PasswordStorePasteTarget?) {
            self.revision = revision
            processIdentifier = target?.processIdentifier
            launchDate = target?.launchedAt
        }
    }

    @MainActor
    private final class FieldSelection {
        let key: FieldSelectionKey
        var descriptors: [FieldDescriptor]?

        init(key: FieldSelectionKey) { self.key = key }
    }

    let identifier: String
    let name: String
    private let configuration: () -> StoreConfiguration
    private let passphrase: @Sendable () async throws -> String?
    private let deliver: @MainActor (String, PasswordStoreDeliveryKind, PasswordStorePasteTarget?) async throws -> Void
    private let ask: @MainActor (PasswordStoreInputRequest) async throws -> PasswordStoreInput?
    private let presentNotice: @MainActor (String) -> Void
    private let recency: Recency
    private var fieldSelection: FieldSelection?
    private var fieldSelectionExpiration: Task<Void, Never>?

    private(set) lazy var actions: [CatalogAction] = makeActions()

    private func makeActions() -> [CatalogAction] {
        let browse = makeAction(id: "browse", title: "Browse", symbol: "list.bullet", subject: .passwordStoreRoot) { owner, _ in
            do {
                let target = PasswordStorePasteTarget.capture()
                let store = try PasswordStore(configuration: owner.configuration())
                return try await owner.list(store, target: target)
            } catch {
                return owner.failure(error)
            }
        }
        let showFields = makeAction(id: "show-fields", title: "Show Fields", symbol: "lock.open", subject: .passwordStoreEntry, executionPolicy: .keepVisible) { owner, item in
            guard let item = item as? PasswordStoreEntryItem else { return .cancelled }
            do {
                return try await owner.openFields(for: item)
            } catch {
                return owner.failure(error)
            }
        }
        let rename = makeAction(id: "rename", title: "Rename or Move", symbol: "pencil", subject: .passwordStoreEntry, executionPolicy: .dismiss) { owner, item in
            guard let item = item as? PasswordStoreEntryItem else { return .cancelled }
            return owner.mutationTask(.rename(item.entry), in: item.context)
        }
        let delete = makeAction(id: "delete", title: "Delete…", symbol: "trash", subject: .passwordStoreEntry) { owner, item in
            guard let item = item as? PasswordStoreEntryItem else { return .cancelled }
            return owner.deleteReview(for: item)
        }
        return [
            browse,
            showFields,
            fieldAction(id: "paste", title: "Paste", symbol: "document.on.clipboard", kind: .paste),
            fieldAction(id: "copy", title: "Copy", symbol: "document.on.document", kind: .copy),
            creationAction(id: "insert", title: "Insert", symbol: "plus", subject: .passwordStoreInsert, request: .insert),
            creationAction(id: "generate", title: "Generate", symbol: "key", subject: .passwordStoreGenerate, request: .generate),
            rename,
            delete
        ]
    }

    required convenience init(definition: ActionCatalogDefinition) {
        self.init(
            definition: definition,
            configuration: PasswordStoreSettings.configuration,
            passphrase: PasswordStoreSettings.decryptionPassphrase,
            presentNotice: PasswordStoreNotice.show
        )
    }

    init(
        definition: ActionCatalogDefinition,
        configuration: @escaping () -> StoreConfiguration,
        passphrase: @escaping @Sendable () async throws -> String? = { nil },
        recency: Recency = .shared,
        ask: @escaping @MainActor (PasswordStoreInputRequest) async throws -> PasswordStoreInput? = PasswordStorePrompt.ask,
        deliver: (@MainActor (String, PasswordStoreDeliveryKind, PasswordStorePasteTarget?) async throws -> Void)? = nil,
        presentNotice: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        identifier = definition.identifier
        name = definition.name
        self.configuration = configuration
        self.passphrase = passphrase
        self.recency = recency
        self.ask = ask
        self.presentNotice = presentNotice
        if let deliver {
            self.deliver = deliver
        } else {
            self.deliver = { try await PasswordStoreDelivery.shared.deliver($0, kind: $1, target: $2) }
        }
    }

    private func store(matching context: PasswordStoreContext) throws -> PasswordStore {
        let store = try PasswordStore(configuration: configuration())
        guard store.rootIdentity == context.root else { throw PasswordStoreInterfaceError.changedStore }
        return store
    }

    private func list(_ store: PasswordStore, target: PasswordStorePasteTarget?) async throws -> ActionResult {
        let entries = try await Task.detached { try store.entries() }.value
        let ordered = recency.orderedEntries(entries, store: store)
        let context = PasswordStoreContext(root: store.rootIdentity, pasteTarget: target)
        let commands = [
            PasswordStoreCommandItem(id: "insert", title: "Insert", symbol: "plus", type: .passwordStoreInsert, context: context),
            PasswordStoreCommandItem(id: "generate", title: "Generate", symbol: "key", type: .passwordStoreGenerate, context: context)
        ]
        return .results(ordered.map { PasswordStoreEntryItem(entry: $0, context: context) } + commands)
    }

    private func openFields(for item: PasswordStoreEntryItem) async throws -> ActionResult {
        try Task.checkCancellation()
        let store = try store(matching: item.context)
        let revision = try store.entryRevision(for: item.entry)
        let key = FieldSelectionKey(revision: revision, target: item.context.pasteTarget)
        if let selection = fieldSelection {
            guard let descriptors = selection.descriptors else {
                presentNotice("Password Store is still opening an entry. Try again when it finishes.")
                return .cancelled
            }
            clearFieldSelection()
            if selection.key == key { return fieldResults(descriptors, context: item.context) }
        }

        let selection = FieldSelection(key: key)
        fieldSelection = selection
        let fields = EntryFields(store: store, passphrase: passphrase)
        let preferOTP = recency.prefersOTP(for: item.entry, store: store)
        let (events, signal) = AsyncStream<Void>.makeStream()
        let work = Task {
            let result: Result<Void, any Error>
            do {
                let descriptors = try await fields.open(item.entry, preferOTP: preferOTP)
                let current = try self.store(matching: item.context)
                guard try current.entryRevision(for: item.entry) == revision else { throw FieldError.staleSelection }
                try Task.checkCancellation()
                selection.descriptors = descriptors
                result = .success(())
            } catch {
                result = .failure(error)
            }
            if fieldSelection === selection { expireFieldSelection() }
            signal.yield()
            return result
        }
        let deadline = Task {
            do {
                try await Task.sleep(for: .milliseconds(200))
                signal.finish()
            } catch {}
        }
        var iterator = events.makeAsyncIterator()
        let finishedWithinGracePeriod = await iterator.next() != nil
        deadline.cancel()
        signal.finish()

        if Task.isCancelled {
            clearFieldSelection()
            work.cancel()
            return .cancelled
        }
        if finishedWithinGracePeriod {
            defer { clearFieldSelection() }
            try await work.value.get()
            guard let descriptors = selection.descriptors else { return .cancelled }
            return fieldResults(descriptors, context: item.context)
        }

        return .background(CommandBackgroundTask(title: "Open Password Store Fields", routing: .detached) {
            await withTaskCancellationHandler {
                await self.completeOpeningFields(selection, result: work.value)
            } onCancel: { work.cancel() }
        })
    }

    private func completeOpeningFields(
        _ selection: FieldSelection,
        result: Result<Void, any Error>
    ) -> CommandTaskCompletion {
        guard fieldSelection === selection else { return .successWithoutResult() }
        do {
            try Task.checkCancellation()
            try result.get()
            guard let descriptors = selection.descriptors, !descriptors.isEmpty else {
                clearFieldSelection()
                return taskFailure(Self.noFieldsMessage)
            }
            presentNotice("Password Store fields are ready. Choose Show Fields again.")
            return .successWithoutResult()
        } catch is CancellationError {
            clearFieldSelection()
            return .successWithoutResult()
        } catch {
            clearFieldSelection()
            return taskFailure(Self.failureMessage(for: error))
        }
    }

    private static let noFieldsMessage = "The entry has no password or recognized fields."

    private func fieldResults(_ descriptors: [FieldDescriptor], context: PasswordStoreContext) -> ActionResult {
        guard !descriptors.isEmpty else {
            presentNotice(Self.noFieldsMessage)
            return .failure(Self.noFieldsMessage)
        }
        return .results(descriptors.map { PasswordStoreFieldItem(descriptor: $0, context: context) })
    }

    private func expireFieldSelection() {
        fieldSelectionExpiration = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(15))
                self?.clearFieldSelection()
            } catch {}
        }
    }

    private func clearFieldSelection() {
        fieldSelection?.descriptors = nil
        fieldSelection = nil
        fieldSelectionExpiration?.cancel()
        fieldSelectionExpiration = nil
    }

    private func fieldAction(id: String, title: String, symbol: String, kind: PasswordStoreDeliveryKind) -> CatalogAction {
        makeAction(id: id, title: title, symbol: symbol, subject: .passwordStoreField, executionPolicy: .dismiss) { owner, item in
            guard let item = item as? PasswordStoreFieldItem else { return .cancelled }
            return owner.background("\(title) Password Store Field") {
                let store = try owner.store(matching: item.context)
                let fields = EntryFields(store: store, passphrase: owner.passphrase)
                let value = try await fields.resolve(item.field)
                _ = try owner.store(matching: item.context)
                try Task.checkCancellation()
                try await owner.deliver(value, kind, item.context.pasteTarget)
                owner.recency.recordSuccessfulUse(store: store, entryName: item.field.entryName, role: item.field.role)
            }
        }
    }

    private func creationAction(
        id: String,
        title: String,
        symbol: String,
        subject: TypeID,
        request: PasswordStoreInputRequest
    ) -> CatalogAction {
        makeAction(id: id, title: title, symbol: symbol, subject: subject, executionPolicy: .dismiss) { owner, item in
            guard let item = item as? PasswordStoreCommandItem else { return .cancelled }
            return owner.mutationTask(request, in: item.context)
        }
    }

    private func mutationTask(_ request: PasswordStoreInputRequest, in context: PasswordStoreContext) -> ActionResult {
        background(request.title) { [self] in
            _ = try store(matching: context)
            guard let input = try await ask(request) else { return }
            try Task.checkCancellation()
            let store = try store(matching: context)
            let destination = try EntryName(rawValue: input.name)
            switch request {
            case .insert:
                try await store.insert(destination, password: input.password, metadata: input.metadata)
            case .generate:
                try await store.generate(destination)
            case .rename(let source):
                try await store.rename(source, to: destination, passphrase: passphrase)
                recency.forget(source, store: store)
            }
            recency.forget(destination, store: store)
            showStoreUpdated()
        }
    }

    private func deleteReview(for item: PasswordStoreEntryItem) -> ActionResult {
        let revision: StoreEntryRevision
        do {
            let store = try store(matching: item.context)
            revision = try store.entryRevision(for: item.entry)
        } catch {
            return failure(error)
        }
        let row = ActionReviewRow(id: "entry", title: item.entry.rawValue)
        let presentation = ActionReviewPresentation(
            title: "Delete Password Store Entry?",
            sections: [ActionReviewSection(id: "entries", title: "Entry", rows: [row])],
            confirmButtonTitle: "Delete",
            isDestructive: true
        )
        return .review(ActionReviewSession(presentation: presentation) { [weak self] response in
            guard case .confirm(let selected) = response, selected.contains(row.id), let self else {
                return .cancelled
            }
            return await self.deleteTask(for: item, revision: revision)
        })
    }

    private func deleteTask(for item: PasswordStoreEntryItem, revision: StoreEntryRevision) -> ActionResult {
        background("Delete Password Store Entry") { [self] in
            let store = try store(matching: item.context)
            do {
                try await store.delete(item.entry, ifUnchangedSince: revision)
            } catch StoreError.entryChanged {
                throw PasswordStoreActionError.deleteReviewOutdated
            }
            recency.forget(item.entry, store: store)
            showStoreUpdated()
        }
    }

    private func background(
        _ title: String,
        work: @escaping @MainActor @Sendable () async throws -> Void
    ) -> ActionResult {
        .background(CommandBackgroundTask(title: title, routing: .detached) {
            do {
                try Task.checkCancellation()
                try await work()
                return .successWithoutResult()
            } catch is CancellationError {
                return .successWithoutResult()
            } catch {
                return await self.taskFailure(Self.failureMessage(for: error))
            }
        })
    }

    private func showStoreUpdated() {
        presentNotice("Password Store updated. Reopen Password Store to see the updated entries.")
    }

    private func failure(_ error: Error) -> ActionResult {
        if error is CancellationError { return .cancelled }
        let message = Self.failureMessage(for: error)
        presentNotice(message)
        return .failure(message)
    }

    private func taskFailure(_ message: String) -> CommandTaskCompletion {
        presentNotice(message)
        return .failure(message: message)
    }

    private nonisolated static func failureMessage(for error: Error) -> String {
        switch error {
        case StoreError.moveRecovered:
            return "The move stopped. Look beside the original for a Recovered-… file or a hidden .tuna-… folder."
        case StoreError.deleteRecovered:
            return "The entry could not be deleted safely. Look for a Recovered-… file or a hidden .tuna-… folder beside it."
        default:
            break
        }
        let message = (error as? StoreError)?.errorDescription
            ?? (error as? FieldError)?.errorDescription
            ?? (error as? PasswordStoreInterfaceError)?.errorDescription
            ?? (error as? PasswordStorePromptError)?.errorDescription
            ?? (error as? PasswordStoreActionError)?.errorDescription
        return message ?? "The Password Store action could not be completed."
    }

    private func makeAction(
        id: String,
        title: String,
        symbol: String,
        subject: TypeID,
        executionPolicy: CommandExecutionPolicy = .resultDriven,
        callback: @escaping @MainActor @Sendable (PasswordStoreActionsCatalog, CatalogItem) async -> ActionResult
    ) -> CatalogAction {
        let action = CatalogAction(id: id, title: title, executionPolicy: executionPolicy) { [weak self] item, _ in
            guard let self, item.typeID == subject else { return .cancelled }
            return await callback(self, item)
        }
        action.supportedSubjectTypes = [subject]
        action.systemSymbolName = symbol
        action.recordsCommandHistory = false
        return action
    }
}

private enum PasswordStoreActionError: LocalizedError {
    case deleteReviewOutdated

    var errorDescription: String? { "The entry changed. Review it again before deleting it." }
}
