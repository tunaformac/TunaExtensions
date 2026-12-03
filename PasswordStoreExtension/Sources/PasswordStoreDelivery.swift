import AppKit
import ApplicationServices
import TunaKit

enum PasswordStoreDeliveryKind: Sendable {
    case paste
    case copy
}

struct PasswordStorePasteTarget: Sendable {
    let processIdentifier: pid_t
    let launchedAt: Date

    @MainActor
    static func capture() -> Self? {
        guard let identifier = AccessibilityEventTarget.targetProcessIdentifier(),
              identifier != NSRunningApplication.current.processIdentifier,
              let application = NSRunningApplication(processIdentifier: identifier),
              !application.isTerminated,
              let launchDate = application.launchDate else { return nil }
        return Self(processIdentifier: identifier, launchedAt: launchDate)
    }

    func matches(_ application: NSRunningApplication?) -> Bool {
        guard let application else { return false }
        return application.processIdentifier == processIdentifier
            && application.launchDate == launchedAt
            && !application.isTerminated
    }
}

enum PasswordStoreInterfaceError: LocalizedError {
    case changedStore
    case keychainUnavailable
    case accessibilityRequired
    case previousAppUnavailable
    case pasteUnavailable
    case pasteUnconfirmed
    case clipboardUnavailable

    var errorDescription: String? {
        switch self {
        case .changedStore: "The configured store changed. Reopen Password Store."
        case .keychainUnavailable: "The GPG passphrase could not be read from Keychain."
        case .accessibilityRequired: "Give Tuna Accessibility access to paste into the previous app."
        case .previousAppUnavailable: "The previous app is unavailable. Reopen Tuna from the app where you want to paste."
        case .pasteUnavailable: "The previous app did not accept Paste."
        case .pasteUnconfirmed: "The previous app did not confirm Paste. Check the field before trying again."
        case .clipboardUnavailable: "Could not write to the clipboard."
        }
    }
}

@MainActor
final class PasswordStoreDelivery: NSObject {
    static let shared = PasswordStoreDelivery()

    private let pasteboard: NSPasteboard
    private var clipboardChange: Int?
    private var clearTask: Task<Void, Never>?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillTerminate(_:)),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    func deliver(_ value: String, kind: PasswordStoreDeliveryKind, target: PasswordStorePasteTarget?) async throws {
        try Task.checkCancellation()
        switch kind {
        case .copy:
            _ = try write(value, expiresAfter: .seconds(30))
        case .paste:
            guard let target else { throw PasswordStoreInterfaceError.previousAppUnavailable }
            try await paste(value, into: target)
        }
    }

    private func paste(_ value: String, into target: PasswordStorePasteTarget) async throws {
        let application = try await activate(target)
        let element = AXUIElementCreateApplication(application.processIdentifier)
        guard let focus = focusedElement(for: element, belongsTo: target.processIdentifier) else {
            throw PasswordStoreInterfaceError.pasteUnavailable
        }
        try checkFocus(focus, in: element, target: target)
        if try replaceSelectedText(value, at: focus, in: element, target: target) { return }
        try await pasteThroughMenu(value, at: focus, in: element, target: target)
    }

    private func replaceSelectedText(
        _ value: String,
        at focus: AXUIElement,
        in application: AXUIElement,
        target: PasswordStorePasteTarget
    ) throws -> Bool {
        let selectedText = kAXSelectedTextAttribute as CFString
        var settable = DarwinBoolean(false)
        AXUIElementSetMessagingTimeout(focus, 0.2)
        switch AXUIElementIsAttributeSettable(focus, selectedText, &settable) {
        case .success:
            guard settable.boolValue else { return false }
        case .attributeUnsupported, .notImplemented, .noValue:
            return false
        case .apiDisabled:
            throw PasswordStoreInterfaceError.accessibilityRequired
        default:
            throw PasswordStoreInterfaceError.pasteUnavailable
        }

        try checkFocus(focus, in: application, target: target)
        switch AXUIElementSetAttributeValue(focus, selectedText, value as CFString) {
        case .success:
            return true
        case .attributeUnsupported, .notImplemented:
            return false
        case .cannotComplete:
            throw PasswordStoreInterfaceError.pasteUnconfirmed
        case .apiDisabled:
            throw PasswordStoreInterfaceError.accessibilityRequired
        default:
            throw PasswordStoreInterfaceError.pasteUnavailable
        }
    }

    private func pasteThroughMenu(
        _ value: String,
        at focus: AXUIElement,
        in application: AXUIElement,
        target: PasswordStorePasteTarget
    ) async throws {
        guard let command = pasteCommand(for: application) else {
            try Task.checkCancellation()
            throw PasswordStoreInterfaceError.pasteUnavailable
        }
        try checkFocus(focus, in: application, target: target)
        let change = try write(value, expiresAfter: .seconds(2))
        var pressWasAttempted = false
        defer { if !pressWasAttempted { clearClipboard(ifUnchanged: change) } }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(500))
        repeat {
            try checkFocus(focus, in: application, target: target)
            guard pasteboard.changeCount == change else { throw PasswordStoreInterfaceError.clipboardUnavailable }
            let enabled: NSNumber? = attribute(kAXEnabledAttribute, of: command)
            if enabled?.boolValue == true {
                try checkFocus(focus, in: application, target: target)
                guard pasteboard.changeCount == change else { throw PasswordStoreInterfaceError.clipboardUnavailable }
                pressWasAttempted = true
                switch AXUIElementPerformAction(command, kAXPressAction as CFString) {
                case .success:
                    return
                case .cannotComplete:
                    throw PasswordStoreInterfaceError.pasteUnconfirmed
                case .apiDisabled:
                    clearClipboard(ifUnchanged: change)
                    throw PasswordStoreInterfaceError.accessibilityRequired
                default:
                    clearClipboard(ifUnchanged: change)
                    throw PasswordStoreInterfaceError.pasteUnavailable
                }
            }
            if clock.now < deadline { try await clock.sleep(for: .milliseconds(40)) }
        } while clock.now < deadline
        throw PasswordStoreInterfaceError.pasteUnavailable
    }

    private func activate(_ target: PasswordStorePasteTarget) async throws -> NSRunningApplication {
        guard AccessibilityPermission.isTrusted() else {
            throw PasswordStoreInterfaceError.accessibilityRequired
        }
        guard let application = NSRunningApplication(processIdentifier: target.processIdentifier),
              target.matches(application) else {
            throw PasswordStoreInterfaceError.previousAppUnavailable
        }
        let workspace = NSWorkspace.shared
        if target.matches(workspace.frontmostApplication) { return application }
        let tuna = NSRunningApplication.current
        guard workspace.frontmostApplication?.processIdentifier == tuna.processIdentifier,
              application.activate(from: tuna) else {
            throw PasswordStoreInterfaceError.previousAppUnavailable
        }
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(25))
            if target.matches(workspace.frontmostApplication) { return application }
            guard workspace.frontmostApplication?.processIdentifier == tuna.processIdentifier else { break }
        }
        throw PasswordStoreInterfaceError.previousAppUnavailable
    }

    private func checkFocus(_ original: AXUIElement, in application: AXUIElement, target: PasswordStorePasteTarget) throws {
        try Task.checkCancellation()
        guard target.matches(NSWorkspace.shared.frontmostApplication),
              let current = focusedElement(for: application, belongsTo: target.processIdentifier),
              CFEqual(current, original),
              target.matches(NSWorkspace.shared.frontmostApplication) else {
            throw PasswordStoreInterfaceError.pasteUnavailable
        }
    }

    private func focusedElement(for application: AXUIElement, belongsTo identifier: pid_t) -> AXUIElement? {
        guard let focus: AXUIElement = attribute(kAXFocusedUIElementAttribute, of: application) else { return nil }
        var processIdentifier: pid_t = 0
        guard AXUIElementGetPid(focus, &processIdentifier) == .success, processIdentifier == identifier else { return nil }
        return focus
    }

    private func pasteCommand(for application: AXUIElement) -> AXUIElement? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(650))
        guard let menuBar: AXUIElement = attribute(kAXMenuBarAttribute, of: application) else { return nil }
        for menu in children(of: menuBar) {
            guard clock.now < deadline, !Task.isCancelled else { return nil }
            for submenu in children(of: menu) {
                guard clock.now < deadline, !Task.isCancelled else { return nil }
                for item in children(of: submenu) {
                    guard clock.now < deadline, !Task.isCancelled else { return nil }
                    let key: String? = attribute(kAXMenuItemCmdCharAttribute, of: item)
                    guard key?.lowercased() == "v" else { continue }
                    let modifiers: NSNumber? = attribute(kAXMenuItemCmdModifiersAttribute, of: item)
                    if modifiers?.intValue == 0 {
                        return item
                    }
                }
            }
        }
        return nil
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(kAXChildrenAttribute, of: element) ?? []
    }

    private func attribute<Value>(_ name: String, of element: AXUIElement) -> Value? {
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? Value
    }

    private func write(_ value: String, expiresAfter: Duration) throws -> Int {
        let item = NSPasteboardItem()
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] {
            guard item.setData(Data(), forType: NSPasteboard.PasteboardType(marker)) else {
                throw PasswordStoreInterfaceError.clipboardUnavailable
            }
        }
        guard item.setString(value, forType: .string) else { throw PasswordStoreInterfaceError.clipboardUnavailable }
        clearTask?.cancel()
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        clipboardChange = nil
        guard pasteboard.writeObjects([item]) else { throw PasswordStoreInterfaceError.clipboardUnavailable }
        let change = pasteboard.changeCount
        clipboardChange = change
        clearTask = Task { [weak self] in
            do {
                try await Task.sleep(for: expiresAfter)
                self?.clearClipboard(ifUnchanged: change)
            } catch {}
        }
        return change
    }

    @objc private func applicationWillTerminate(_ notification: Notification) {
        if let clipboardChange { clearClipboard(ifUnchanged: clipboardChange) }
    }

    private func clearClipboard(ifUnchanged change: Int) {
        guard clipboardChange == change else { return }
        if pasteboard.changeCount == change {
            pasteboard.clearContents()
        }
        clipboardChange = nil
    }
}
