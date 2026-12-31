import AppKit
import SwiftUI

struct MoleWindowView: View {
  @Bindable var model: MoleWindowModel
  @FocusState private var isSearching: Bool

  var body: some View {
    HStack(spacing: 20) {
      MoleSidebar(model: model).frame(width: 222)
      VStack(alignment: .leading, spacing: 14) {
        header
        if model.tool.hasList, model.isInstalled { search }
        if let message = model.page.message { MoleBanner(text: message) }
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
        Text(hints).font(.caption).foregroundStyle(.moleSecondary).lineLimit(1)
      }
    }
    .padding(24)
    .disabled(model.confirmation != nil)
    // The system's own dialog. A destructive button is never the default, so Return can't press it.
    .confirmationDialog(
      model.confirmation?.title ?? "",
      isPresented: Binding(
        get: { model.confirmation != nil }, set: { if !$0 { model.cancelConfirmation() } }),
      titleVisibility: .visible, presenting: model.confirmation
    ) { confirmation in
      Button(confirmation.button, role: confirmation.isDestructive ? .destructive : nil) {
        model.confirm(confirmation)
      }
    } message: { confirmation in
      Text(Self.message(confirmation))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(MoleGlass())
    .onAppear { isSearching = true }
    .onChange(of: model.tool) { isSearching = true }
    .onChange(of: model.confirmation) { _, confirmation in if confirmation == nil { isSearching = true } }
  }

  private static let longestList = 6

  /// A long list is shown in full in the window behind the dialog.
  static func message(_ confirmation: MoleWindowModel.Confirmation) -> String {
    var lines = Array(confirmation.lines.prefix(longestList))
    let more = confirmation.lines.count - lines.count
    if more > 0 { lines.append("…and \(more) more, listed in the window.") }
    return ([confirmation.message] + (lines.isEmpty ? [] : [lines.joined(separator: "\n")]))
      .joined(separator: "\n\n")
  }

  // MARK: Header

  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      if model.tool == .analyze, !model.folders.isEmpty {
        Button { model.back() } label: { Image(systemName: "chevron.left") }
          .help("Back").accessibilityLabel("Back")
      }
      Text(title).font(.system(size: 24, weight: .semibold, design: .rounded))
        .lineLimit(1).truncationMode(.middle)
      Spacer()
      if model.page.phase == .loading, !model.page.rows.isEmpty { ProgressView().controlSize(.small) }
      Text(model.page.headline).font(.callout).monospacedDigit().foregroundStyle(.moleSecondary)
        .lineLimit(1)
    }
  }

  private var title: String {
    guard model.tool == .analyze, let folder = model.folders.last else { return model.tool.title }
    return MoleText.abbreviated(folder)
  }

  private var search: some View {
    HStack(spacing: 10) {
      Image(systemName: "magnifyingglass").foregroundStyle(.moleSecondary)
      TextField("Search", text: $model.query, prompt: Text("Search").foregroundStyle(.molePlaceholder))
        .textFieldStyle(.plain).font(.title3)
        .focused($isSearching)
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(isSearching ? Color.accentColor : .primary.opacity(0.12)))
  }

  // MARK: Content

  @ViewBuilder private var content: some View {
    if let confirmation = model.confirmation, confirmation.lines.count > Self.longestList {
      ScrollView {
        Text(confirmation.lines.joined(separator: "\n")).font(.caption)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    } else if !model.isInstalled, model.busy != model.tool {
      MoleNotice(
        symbol: "shippingbox", title: "Mole Isn't Installed",
        detail: model.hasHomebrew
          ? "This window needs Mole, a free command-line tool by tw93. Homebrew downloads and installs it."
          : "This window needs Mole, a free command-line tool by tw93. Its installer opens in your terminal and can ask for your password."
      ) { button("Install Mole") { model.installMole() } }
    } else {
      switch model.page.phase {
      case .working(let title):
        VStack(spacing: 18) {
          MoleProgress(title: title)
          Button("Stop") { model.stopOperation() }.controlSize(.large)
        }
      case .failed(let reason):
        MoleNotice(symbol: "exclamationmark.triangle", title: "That Didn't Work", detail: reason) {
          button("Try Again") { model.refresh() }
        }
      case .finished(let title, let detail):
        MoleNotice(symbol: "checkmark.circle", title: title, detail: detail) {
          button("Check Again") { model.refresh() }
        }
      case .idle, .loading, .ready: tool
      }
    }
  }

  @ViewBuilder private var tool: some View {
    let isReady = model.page.phase == .ready
    switch model.tool {
    case .status:
      if let status = model.status { MoleStatusView(status: status) } else { MoleProgress(title: "Checking this Mac…") }
    case .update:
      if isReady {
        MoleNotice(
          symbol: "arrow.triangle.2.circlepath", title: model.version.map { "Mole \($0)" } ?? "Mole",
          detail: "Mole looks for a newer version and installs it. This uses the network."
        ) { button("Update") { model.primary() } }
      } else {
        MoleProgress(title: "Checking the version…")
      }
    default:
      if !model.page.rows.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          MoleListView(model: model)
          ForEach(model.page.notes, id: \.self) { note in
            Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.moleSecondary)
              .lineLimit(2)
          }
          footer
        }
      } else if isReady {
        MoleNotice(
          symbol: "checkmark.circle", title: model.page.headline.isEmpty ? "Nothing Here" : model.page.headline,
          detail: model.page.notes.joined(separator: "\n")
        ) { button("Check Again") { model.refresh() } }
      } else {
        MoleProgress(title: loadingTitle)
      }
    }
  }

  private var loadingTitle: String {
    switch model.tool {
    case .clean: "Looking for files to clean…"
    case .optimize: "Checking what can be optimized…"
    case .uninstall: "Finding your apps…"
    case .analyze: "Measuring… Large folders take a few minutes."
    case .purge: "Looking through your projects…"
    default: "Looking for installers…"
    }
  }

  @ViewBuilder private var footer: some View {
    HStack {
      Spacer()
      switch model.tool {
      case .clean: button("Clean…") { model.primary() }
      case .optimize: button("Optimize…") { model.primary() }
      case .uninstall: button("Uninstall…") { model.primary() }
      case .purge, .installers:
        Button("Trash All…") { model.askToTrashAll() }.controlSize(.large)
        button("Trash…") { model.primary() }
      default: EmptyView()
      }
    }
    .disabled(model.page.phase != .ready)
  }

  private func button(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(title).frame(minWidth: 90) }
      .buttonStyle(.borderedProminent).controlSize(.large)
  }

  private var hints: String {
    if !model.isInstalled { return "↩ install Mole  ·  ⌘R check again  ·  Esc close" }
    if model.isInSidebar { return "↑↓ choose a tool  ·  → or ↩ go into it  ·  Esc close" }
    let own: String =
      switch model.tool {
      case .status: "↩ refresh"
      case .clean: "↩ clean  ·  ⌘T with system caches, in Terminal"
      case .optimize: "↩ optimize  ·  ⌘T with password steps, in Terminal"
      case .uninstall: "↩ uninstall  ·  ⌘↩ show in Finder"
      case .analyze: "→ open  ·  ⌘↩ show in Finder  ·  ⌘⌫ trash"
      case .purge, .installers: "↩ trash  ·  ⇧⌘⌫ trash all  ·  ⌘↩ show in Finder"
      case .update: "↩ update"
      }
    let back = model.tool == .analyze && !model.folders.isEmpty ? "← back" : "← menu"
    return "\(back)  ·  \(own)  ·  ⌘R check again  ·  Esc close"
  }
}

// MARK: - Sidebar

private struct MoleSidebar: View {
  let model: MoleWindowModel
  private let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(MoleTool.allCases) { tool in
        let isSelected = tool == model.tool
        Button { model.show(tool) } label: {
          HStack(spacing: 10) {
            Image(systemName: tool.symbol).frame(width: 20)
            Text(tool.title).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            if model.busy == tool {
              ProgressView().controlSize(.mini)
            } else {
              Text("⌘\(tool.rawValue + 1)").font(.caption2).foregroundStyle(.molePlaceholder)
            }
          }
          .font(.callout.weight(isSelected ? .semibold : .regular))
          .padding(.horizontal, 10).padding(.vertical, 9)
          .background(
            isSelected
              ? model.isInSidebar ? Color.accentColor.opacity(0.28) : .primary.opacity(0.1) : .clear,
            in: shape)
          .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
      Spacer()
    }
    .padding(8)
    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }
}

// MARK: - List

private struct MoleListView: View {
  let model: MoleWindowModel

  var body: some View {
    let rows = model.filtered
    let largest = model.tool == .analyze ? rows.map(\.bytes).max() ?? 0 : 0
    if rows.isEmpty {
      Text("Nothing matches “\(model.query)”.").foregroundStyle(.moleSecondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
              VStack(alignment: .leading, spacing: 3) {
                if !row.section.isEmpty, index == 0 || rows[index - 1].section != row.section {
                  Text(row.section).font(.caption.weight(.semibold)).foregroundStyle(.moleSecondary)
                    .padding(.top, index == 0 ? 0 : 10).padding(.leading, 10)
                }
                MoleRowView(
                  row: row, isSelected: row.id == model.selectedID && !model.isInSidebar,
                  share: largest > 0 ? Double(row.bytes) / Double(largest) : nil
                )
                .onTapGesture(count: 2) {
                  model.select(row)
                  model.primary()
                }
                .simultaneousGesture(TapGesture().onEnded { model.select(row) })
              }
            }
          }
          .padding(2)
        }
        .onChange(of: model.selectedID) { _, id in if let id { proxy.scrollTo(id) } }
      }
    }
  }
}

private struct MoleRowView: View {
  let row: MoleRow
  let isSelected: Bool
  let share: Double?
  private let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

  var body: some View {
    HStack(spacing: 12) {
      Group {
        if let path = row.iconPath {
          Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().scaledToFit()
        } else {
          Image(systemName: row.symbol).foregroundStyle(row.isInfo ? Color.moleSecondary : .accentColor)
        }
      }
      .frame(width: 26, height: 26)
      VStack(alignment: .leading, spacing: 1) {
        Text(row.title).font(.body.weight(.medium)).truncationMode(.middle)
        if !row.subtitle.isEmpty {
          Text(row.subtitle).font(.caption).foregroundStyle(.moleSecondary).truncationMode(.middle)
        }
      }
      .lineLimit(1)
      Spacer(minLength: 8)
      if let share { MoleBar(share: share, tint: .accentColor).frame(width: 110) }
      Text(row.value).font(.callout).monospacedDigit()
        .foregroundStyle(row.isInfo ? Color.moleSecondary : .primary)
        .frame(minWidth: share == nil ? 0 : 76, alignment: .trailing)
      if share != nil {
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.molePlaceholder)
          .opacity(row.isFolder ? 1 : 0)
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
    .background(isSelected ? Color.accentColor.opacity(0.28) : .primary.opacity(0.04), in: shape)
    .contentShape(shape)
    .help(row.path ?? row.subtitle)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
  }
}

// MARK: - Messages

private struct MoleProgress: View {
  let title: String
  var body: some View {
    VStack(spacing: 14) {
      ProgressView()
      Text(title).font(.callout)
    }
  }
}

private struct MoleNotice<Actions: View>: View {
  let symbol: String
  let title: String
  let detail: String
  @ViewBuilder let actions: Actions

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: symbol).font(.system(size: 46)).foregroundStyle(Color.accentColor)
        .accessibilityHidden(true)
      Text(title).font(.system(size: 20, weight: .semibold, design: .rounded))
      if !detail.isEmpty {
        Text(detail).font(.callout).foregroundStyle(.moleSecondary).multilineTextAlignment(.center)
          .textSelection(.enabled).frame(maxWidth: 440)
      }
      actions.padding(.top, 6)
    }
  }
}

private struct MoleBanner: View {
  let text: String
  var body: some View {
    Text(text).font(.callout).textSelection(.enabled).lineLimit(5)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 12).padding(.vertical, 9)
      .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }
}

// MARK: - Shared pieces

struct MoleBar: View {
  let share: Double
  let tint: Color

  var body: some View {
    GeometryReader { space in
      ZStack(alignment: .leading) {
        Capsule().fill(.primary.opacity(0.1))
        Capsule().fill(tint).frame(width: space.size.width * min(max(share, 0), 1))
      }
    }
    .frame(height: 6)
    .accessibilityHidden(true)
  }
}

/// The system's secondary and tertiary shades lose their contrast on glass, so these are fixed.
extension ShapeStyle where Self == Color {
  static var moleSecondary: Color { moleInk(dark: 0.82, light: 0.66) }
  static var molePlaceholder: Color { moleInk(dark: 0.5, light: 0.42) }

  private static func moleInk(dark: CGFloat, light: CGFloat) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
          ? NSColor(white: 1, alpha: dark) : NSColor(white: 0, alpha: light)
      })
  }
}
