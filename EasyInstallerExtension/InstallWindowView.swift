import AppKit
import SwiftUI

struct InstallWindowView: View {
  let model: InstallWindowModel

  var body: some View {
    VStack(spacing: 14) {
      Image(nsImage: model.icon).resizable().scaledToFit().frame(width: 84, height: 84)
        .accessibilityHidden(true)
      VStack(spacing: 5) {
        Text(title).font(.system(size: 22, weight: .semibold, design: .rounded)).lineLimit(1)
        if let versions { Text(versions).font(.callout.weight(.medium)).monospacedDigit() }
      }
      if let assessment = model.prepared?.assessment {
        Label(assessment.summary, systemImage: symbol(for: assessment))
          .font(.callout).foregroundStyle(.installSecondary).lineLimit(1)
      }
      detail.frame(maxWidth: .infinity, maxHeight: .infinity)
      footer
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(InstallGlass())
  }

  private var name: String { model.prepared?.displayName ?? model.image.lastPathComponent }

  private var title: String {
    switch model.state {
    case .working, .cancelling: "Installing \(name)"
    case .confirming: "Replace \(name)?"
    case .installed: "\(name) Installed"
    case .stopped(let title, _): title
    }
  }

  private var versions: String? {
    guard let prepared = model.prepared else { return nil }
    let new = prepared.version ?? "unknown version"
    if model.state == .confirming { return "\(prepared.existingVersion ?? "unknown version") → \(new)" }
    // The title doesn't name the app here.
    if case .stopped = model.state { return "\(name) \(prepared.version ?? "")" }
    return prepared.version.map { "Version \($0)" }
  }

  private func symbol(for assessment: Assessment) -> String {
    switch assessment {
    case .trusted: "checkmark.shield"
    case .unidentified: "exclamationmark.shield"
    case .refused: "xmark.shield"
    }
  }

  @ViewBuilder private var detail: some View {
    switch model.state {
    case .working(let step): progress(step.title)
    case .cancelling: progress("Cancelling…")
    case .confirming:
      if let prepared = model.prepared {
        message(
          "The copy in \(prepared.destination.deletingLastPathComponent().path) moves to the Trash, and so does \(prepared.source.lastPathComponent).")
      }
    case .installed(let note): message(note)
    case .stopped(_, let text): message(text)
    }
  }

  private func progress(_ text: String) -> some View {
    HStack(spacing: 10) {
      ProgressView().controlSize(.small)
      Text(text).font(.callout)
    }
  }

  private func message(_ text: String) -> some View {
    Text(text).font(.callout).multilineTextAlignment(.center).minimumScaleFactor(0.8)
      .textSelection(.enabled)
  }

  @ViewBuilder private var footer: some View {
    HStack(spacing: 10) {
      switch model.state {
      case .working(.installing), .cancelling: EmptyView()
      case .working: button("Cancel", hint: "Esc") { model.handle(.escape) }
      case .confirming:
        button("Cancel", hint: "Esc") { model.handle(.escape) }
        button("Replace", hint: "↩") { model.handle(.enter) }.buttonStyle(.borderedProminent)
      case .installed, .stopped: button("Close", hint: "Esc") { model.handle(.escape) }
      }
    }
    .controlSize(.large)
    .frame(height: 30)
  }

  private func button(_ title: String, hint: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text(title)
        Text(hint).font(.caption).opacity(0.65)
      }
      .frame(minWidth: 110)
    }
    .accessibilityLabel(title)
  }
}

/// The system's secondary shade loses its contrast on glass, so this one is fixed.
extension ShapeStyle where Self == Color {
  fileprivate static var installSecondary: Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
          ? NSColor(white: 1, alpha: 0.82) : NSColor(white: 0, alpha: 0.66)
      })
  }
}
