import AppKit
import SwiftUI

// The borderless glass panel and its key handling are adapted from
// https://github.com/gambithunt/tuna-extensions (Shared/GlassChrome.swift, TunaTools/Sources/ToolKit.swift):
//
// MIT License
//
// Copyright (c) 2026 Gambithunt
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

/// Borderless windows refuse keyboard focus and have no close button, so both are added back.
private final class MolePanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override func performClose(_ sender: Any?) { close() }
  override func cancelOperation(_ sender: Any?) { close() }
}

/// The one Mole window. Opening it again brings the existing window forward.
@MainActor
final class MoleWindow: NSObject, NSWindowDelegate {
  static let size = NSSize(width: 940, height: 680)
  private static var current: MoleWindow?
  /// Kept after closing while Mole is changing something, so its result is there next time.
  private static var unfinished: MoleWindowModel?

  let model: MoleWindowModel
  private let panel: NSPanel
  private var keyMonitor: Any?

  static func show() {
    let screen = NSApp.keyWindow?.screen ?? NSScreen.main
    let window = current ?? MoleWindow(model: unfinished ?? MoleWindowModel(), screen: screen)
    if current == nil { window.model.start() }
    current = window
    unfinished = nil
    // Tuna gives focus back when its launcher closes; take it after that.
    Task { @MainActor in
      window.bringToFront()
      try? await Task.sleep(for: .milliseconds(300))
      if current === window { window.bringToFront() }
    }
  }

  /// Closes the window and stops whatever it is still doing.
  static func shutDown() {
    let model = current?.model ?? unfinished
    current?.panel.close()
    model?.stopOperation()
    unfinished = nil
  }

  init(model: MoleWindowModel, screen: NSScreen?) {
    self.model = model
    let area = screen?.visibleFrame ?? NSRect(origin: .zero, size: Self.size)
    let size = NSSize(
      width: min(Self.size.width, area.width - 24), height: min(Self.size.height, area.height - 24))
    panel = MolePanel(
      contentRect: NSRect(
        x: area.midX - size.width / 2, y: area.midY - size.height / 2,
        width: size.width, height: size.height),
      styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
      backing: .buffered, defer: false)
    super.init()
    panel.title = "Mole"
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.isMovableByWindowBackground = true
    panel.delegate = self
    let hosting = NSHostingView(rootView: MoleWindowView(model: model))
    hosting.sizingOptions = []
    panel.contentView = hosting

    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
      return handled ? nil : event
    }
  }

  func bringToFront() {
    panel.makeKeyAndOrderFront(nil)
    panel.orderFrontRegardless()
  }

  private func handle(_ event: NSEvent) -> Bool {
    guard event.window === panel, let key = MoleKey(event) else { return false }
    // Return and Escape belong to the input method while it is composing text.
    if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
    // Holding Return must not ask a question and answer it in one go.
    if event.isARepeat, ![.up, .down].contains(key) { return true }
    if model.handle(key) { return true }
    guard key == .escape else { return false }
    panel.close()
    return true
  }

  func windowWillClose(_ notification: Notification) {
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    model.stop()
    if Self.current === self {
      Self.current = nil
      Self.unfinished = model.busy == nil ? nil : model
    }
  }
}

extension MoleKey {
  init?(_ event: NSEvent) {
    let flags = event.modifierFlags.intersection([.shift, .option, .control, .command])
    self.init(
      keyCode: event.keyCode, flags: flags, character: event.charactersIgnoringModifiers?.lowercased())
  }

  init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, character: String?) {
    switch (flags, keyCode, character) {
    case ([], 126, _): self = .up
    case ([], 125, _): self = .down
    case ([], 123, _): self = .left
    case ([], 124, _): self = .right
    case ([], 36, _), ([], 76, _): self = .enter
    case ([], 53, _): self = .escape
    case ([], 48, _): self = .tab
    case (.shift, 48, _): self = .backTab
    case (.command, 36, _), (.command, 76, _): self = .reveal
    case (.command, 51, _): self = .trash
    case ([.command, .shift], 51, _): self = .trashAll
    case (.command, _, "r"): self = .refresh
    case (.command, _, "t"): self = .terminal
    case (.command, _, let character?):
      guard let number = Int(character), (1...9).contains(number) else { return nil }
      self = .tool(number)
    default: return nil
    }
  }
}

/// The window background: Liquid Glass on macOS 26, a standard blur on macOS 15.
struct MoleGlass: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme

  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 30, style: .continuous) }

  func body(content: Content) -> some View {
    if reduceTransparency {
      content.background(Color(nsColor: .windowBackgroundColor), in: shape).clipShape(shape)
    } else if #available(macOS 26.0, *) {
      content
        .background(.ultraThinMaterial, in: shape)
        .clipShape(shape)
        .glassEffect(.clear.tint(.black.opacity(colorScheme == .dark ? 0.32 : 0.04)), in: shape)
    } else {
      content
        .background(.regularMaterial, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.12)))
    }
  }
}
