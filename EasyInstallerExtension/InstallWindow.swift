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
private final class InstallPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override func performClose(_ sender: Any?) { close() }
  override func cancelOperation(_ sender: Any?) { close() }
}

/// One window per disk image. Running Install App again on the same image brings its window forward, or
/// starts over with the current settings when that window only shows a result.
@MainActor
final class InstallWindow: NSObject, NSWindowDelegate {
  static let size = NSSize(width: 480, height: 330)
  private static var open: [URL: InstallWindow] = [:]

  let model: InstallWindowModel
  private let panel: NSPanel
  private var keyMonitor: Any?

  @discardableResult
  static func show(
    image: URL, installer: Installer, values: EasyInstallerSettings.Values
  ) -> InstallWindowModel {
    if let finished = open[image], finished.model.isFinished { finished.panel.close() }
    let screen = NSApp.keyWindow?.screen ?? NSScreen.main
    let window: InstallWindow
    if let current = open[image] {
      window = current
    } else {
      window = InstallWindow(
        model: InstallWindowModel(image: image, installer: installer, values: values),
        screen: screen, offset: CGFloat(open.count) * 28)
      open[image] = window
      window.model.start()
    }
    // Tuna gives focus back when its launcher closes; take it after that.
    Task { @MainActor in
      window.bringToFront()
      try? await Task.sleep(for: .milliseconds(300))
      if open[image] === window { window.bringToFront() }
    }
    return window.model
  }

  init(model: InstallWindowModel, screen: NSScreen?, offset: CGFloat = 0) {
    self.model = model
    let area = screen?.visibleFrame ?? NSRect(origin: .zero, size: Self.size)
    panel = InstallPanel(
      contentRect: NSRect(
        x: area.midX - Self.size.width / 2 + offset, y: area.midY - Self.size.height / 2 - offset,
        width: Self.size.width, height: Self.size.height),
      styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
      backing: .buffered, defer: false)
    super.init()
    panel.title = "Easy Installer"
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.isMovableByWindowBackground = true
    panel.delegate = self
    let hosting = NSHostingView(rootView: InstallWindowView(model: model))
    hosting.sizingOptions = []
    panel.contentView = hosting
    model.close = { [weak self] in self?.panel.close() }

    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
      return handled ? nil : event
    }
  }

  private func bringToFront() {
    panel.makeKeyAndOrderFront(nil)
    panel.orderFrontRegardless()
  }

  private func handle(_ event: NSEvent) -> Bool {
    guard event.window === panel,
      let key = InstallWindowModel.Key(
        keyCode: event.keyCode,
        flags: event.modifierFlags.intersection([.shift, .option, .control, .command]))
    else { return false }
    // Return held down since the launcher must not confirm a replacement.
    if !event.isARepeat { model.handle(key) }
    return true
  }

  func windowWillClose(_ notification: Notification) {
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    model.windowClosed()
    if Self.open[model.image] === self { Self.open[model.image] = nil }
  }
}

extension InstallWindowModel.Key {
  init?(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
    guard flags.isEmpty else { return nil }
    switch keyCode {
    case 36, 76: self = .enter
    case 53: self = .escape
    default: return nil
    }
  }
}

/// The window background: Liquid Glass on macOS 26, a standard blur on macOS 15.
struct InstallGlass: ViewModifier {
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
