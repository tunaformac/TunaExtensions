import AppKit

enum PasswordStoreInputRequest: Sendable {
    case insert
    case generate
    case rename(EntryName)

    var title: String {
        switch self {
        case .insert: "Insert Password Store Entry"
        case .generate: "Generate Password Store Entry"
        case .rename: "Rename or Move Entry"
        }
    }

    var submitTitle: String {
        switch self {
        case .insert: "Insert"
        case .generate: "Generate"
        case .rename: "Rename"
        }
    }

    var proposedName: String {
        if case .rename(let source) = self { return source.rawValue }
        return ""
    }

    var acceptsPassword: Bool {
        if case .insert = self { return true }
        return false
    }
}

struct PasswordStoreInput {
    let name: String
    let password: String
    let metadata: String
}

enum PasswordStorePromptError: LocalizedError {
    case alreadyOpen

    var errorDescription: String? { "A Password Store form is already open." }
}

@MainActor
enum PasswordStorePrompt {
    private static var isOpen = false

    static func ask(_ request: PasswordStoreInputRequest) async throws -> PasswordStoreInput? {
        guard !isOpen else { throw PasswordStorePromptError.alreadyOpen }
        isOpen = true
        defer { isOpen = false }
        return try await Presentation(request).response()
    }
}

@MainActor
private final class Presentation: NSObject, NSWindowDelegate {
    private let alert = NSAlert()
    private let path: NSTextField
    private let password = NSSecureTextField(frame: NSRect(x: 0, y: 114, width: 360, height: 24))
    private let metadata = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 82))
    private var pending: CheckedContinuation<Bool, Never>?

    init(_ request: PasswordStoreInputRequest) {
        path = NSTextField(string: request.proposedName)
        super.init()
        alert.messageText = request.title
        alert.informativeText = "Enter a store-relative path such as Work/Portal."
        alert.addButton(withTitle: request.submitTitle)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1B}"
        let height: CGFloat = request.acceptsPassword ? 172 : 28
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: height))
        path.frame = NSRect(x: 0, y: height - 24, width: 360, height: 24)
        path.placeholderString = "Entry path"
        path.setAccessibilityLabel("Entry path")
        content.addSubview(path)

        if request.acceptsPassword {
            password.placeholderString = "Password"
            password.setAccessibilityLabel("Password")
            content.addSubview(password)
            let label = NSTextField(labelWithString: "Metadata (optional)")
            label.frame = NSRect(x: 0, y: 89, width: 360, height: 18)
            content.addSubview(label)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 82))
            scroll.borderType = .bezelBorder
            scroll.hasVerticalScroller = true
            metadata.isRichText = false
            metadata.isAutomaticQuoteSubstitutionEnabled = false
            metadata.isAutomaticDashSubstitutionEnabled = false
            metadata.isAutomaticTextReplacementEnabled = false
            metadata.isAutomaticSpellingCorrectionEnabled = false
            metadata.isContinuousSpellCheckingEnabled = false
            metadata.isVerticallyResizable = true
            metadata.autoresizingMask = [.width]
            metadata.setAccessibilityLabel("Metadata")
            scroll.documentView = metadata
            content.addSubview(scroll)
            path.nextKeyView = password
            password.nextKeyView = metadata
        }
        alert.accessoryView = content
        alert.window.initialFirstResponder = path
    }

    func response() async throws -> PasswordStoreInput? {
        try Task.checkCancellation()
        defer {
            password.stringValue = ""
            metadata.string = ""
        }
        let submitted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending = continuation
                alert.layout()
                for button in alert.buttons {
                    button.target = self
                    button.action = #selector(buttonPressed(_:))
                }
                alert.window.delegate = self
                NSApp.activate()
                alert.window.makeKeyAndOrderFront(nil)
            }
        } onCancel: {
            Task { @MainActor in self.finish(submitted: false) }
        }
        try Task.checkCancellation()
        guard submitted else { return nil }
        return PasswordStoreInput(name: path.stringValue, password: password.stringValue, metadata: metadata.string)
    }

    @objc private func buttonPressed(_ button: NSButton) {
        finish(submitted: button === alert.buttons.first)
    }

    func windowWillClose(_ notification: Notification) {
        finish(submitted: false)
    }

    private func finish(submitted: Bool) {
        guard let continuation = pending else { return }
        pending = nil
        alert.window.endEditing(for: nil)
        alert.window.delegate = nil
        alert.window.orderOut(nil)
        continuation.resume(returning: submitted)
    }
}
