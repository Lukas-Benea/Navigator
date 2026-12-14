import AppKit
import SwiftUI

#if SWIFT_PACKAGE
  import NavigatorCore
#endif

enum Contour {
  static let accent = Color.accentColor
  static let shelf = adaptive(0xF1F3FA, 0x252936)
  static let inspector = adaptive(0xF5F6FA, 0x262A34)
  static let canvas = adaptive(0xF8F9FD, 0x20232C)
  static let activeTab = adaptive(0xFFFFFF, 0x363C4C)
  static let rule = adaptive(0xDCE1EE, 0x41485C)

  static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat((value >> 16) & 255) / 255,
          green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255,
          alpha: 1)
      })
  }
}

struct ContourShelf: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    content
      .background {
        if reduceTransparency || contrast == .increased {
          Contour.shelf
        } else {
          Rectangle().fill(.bar)
        }
      }
      .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
  }
}

struct ContourButtonStyle: ButtonStyle {
  var selected = false
  var prominent = false

  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration, selected: selected, prominent: prominent)
  }

  private struct Face: View {
    let configuration: Configuration
    let selected: Bool
    let prominent: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.navigatorDensity) private var density
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
      configuration.label
        .font(.callout.weight(selected || prominent ? .semibold : .medium))
        .foregroundStyle(
          enabled && prominent && !configuration.isPressed ? Contour.accent : Color.primary
        )
        .padding(.horizontal, 7)
        .frame(minWidth: 26, minHeight: density.buttonHeight)
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .background {
          RoundedRectangle(cornerRadius: 7).fill(
            selected || prominent
              ? Contour.accent.opacity(configuration.isPressed ? 0.24 : 0.14)
              : Color.primary.opacity(
                configuration.isPressed ? 0.12 : hovering && enabled ? 0.07 : 0))
        }
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
    }
  }
}

enum ContourLayout {
  static func inspectorWidth(for width: CGFloat) -> CGFloat? {
    guard width.isFinite, width >= 490 else { return nil }
    return min(322, max(236, (width * 0.32).rounded()))
  }

  struct ListColumns: Equatable {
    let date: Bool
    let size: Bool
    init(width: CGFloat) {
      date = width >= 315
      size = width >= 190
    }
  }

  static func showsTransfer(source: URL, target: URL) -> Bool {
    source.isFileURL && target.isFileURL
      && source.standardizedFileURL.path != target.standardizedFileURL.path
  }

  static func folderTitle(_ url: URL) -> String {
    url.lastPathComponent.isEmpty || url.path == "/" ? "/" : url.lastPathComponent
  }

  static func tabTitleWidth(for paneWidth: CGFloat) -> CGFloat {
    min(154, max(92, (paneWidth * 0.38).rounded()))
  }

  static func tabTitles(_ paths: [URL]) -> [String] {
    var titles = paths.map(folderTitle)
    let groups = Dictionary(grouping: paths.indices) {
      titles[$0].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
    for group in groups.values where group.count > 1 {
      let normalized = group.map { paths[$0].standardizedFileURL.path }
      let parents = group.map {
        Array(paths[$0].standardizedFileURL.deletingLastPathComponent().pathComponents.dropFirst())
      }
      for (offset, index) in group.enumerated() {
        let peers = group.indices.filter { normalized[$0] != normalized[offset] }
        if !peers.isEmpty {
          var depth = 1
          let prefix = parents[offset]
          while depth < prefix.count && peers.contains(where: { parents[$0].suffix(depth).elementsEqual(prefix.suffix(depth)) }) {
            depth += 1
          }
          let location = prefix.suffix(depth).joined(separator: "/")
          titles[index] += " · " + (location.isEmpty ? "/" : location)
        }
        let duplicates = group.indices.filter { normalized[$0] == normalized[offset] }
        if duplicates.count > 1, let number = duplicates.firstIndex(of: offset) {
          titles[index] += " · " + String(number + 1)
        }
      }
    }
    return titles
  }

  static func breadcrumbSegments(
    _ path: [URL], keeping count: Int
  ) -> (hidden: [URL], visible: [URL]) {
    let visibleCount = min(path.count, max(1, count))
    return (Array(path.dropLast(visibleCount)), Array(path.suffix(visibleCount)))
  }
}

struct AppearancePreferences: Codable, Equatable {
  enum Scheme: String, Codable, CaseIterable {
    case system = "System", light = "Hell", dark = "Dunkel"
    var colorScheme: ColorScheme? {
      switch self {
      case .system: nil
      case .light: .light
      case .dark: .dark
      }
    }
  }

  enum Accent: String, Codable, CaseIterable {
    case system = "Systemfarbe", blue = "Blau", teal = "Türkis", green = "Grün"
    case violet = "Violett", pink = "Rosa", red = "Rot", orange = "Orange", graphite = "Graphit"

    var color: Color {
      switch self {
      case .system: Color(nsColor: .controlAccentColor)
      case .blue: Contour.adaptive(0x3154B6, 0xABC0FF)
      case .teal: Contour.adaptive(0x08726F, 0x65D7CF)
      case .green: Contour.adaptive(0x28713B, 0x91D6A0)
      case .violet: Contour.adaptive(0x6541A4, 0xC7ADFF)
      case .pink: Contour.adaptive(0x9E336C, 0xF3A5D0)
      case .red: Contour.adaptive(0xA5353C, 0xFFA5A8)
      case .orange: Contour.adaptive(0x9A4C15, 0xFFB981)
      case .graphite: Contour.adaptive(0x505B68, 0xC4CCD7)
      }
    }
  }

  enum Density: String, Codable, CaseIterable {
    case compact = "Kompakt", standard = "Standard", comfortable = "Komfortabel"

    var buttonHeight: CGFloat {
      switch self {
      case .compact: 24
      case .standard: 27
      case .comfortable: 30
      }
    }

    var inset: CGFloat {
      switch self {
      case .compact: 3
      case .standard: 5
      case .comfortable: 8
      }
    }

    var rowHeight: CGFloat {
      switch self {
      case .compact: 26
      case .standard: 31
      case .comfortable: 38
      }
    }
  }

  var scheme = Scheme.system
  var accent = Accent.blue
  var density = Density.standard
  var iconSize: Double = 68
  var textSize: Double = 13
  var sidebarWidth: Double = 204
  var showExtensions = true
  var showStatus = true
  var showSelectionSize = false
  var initialMode = Mode.list
  var initialInspector = false
  var searchScope = SearchScope.tree

  init() {}

  private enum CodingKeys: String, CodingKey {
    case scheme, accent, density, iconSize, textSize, sidebarWidth
    case showExtensions, showStatus, showSelectionSize, initialMode, initialInspector, searchScope
  }

  init(from decoder: any Decoder) throws {
    self.init()
    let stored = try decoder.container(keyedBy: CodingKeys.self)
    scheme = try stored.decodeIfPresent(Scheme.self, forKey: .scheme) ?? scheme
    accent = try stored.decodeIfPresent(Accent.self, forKey: .accent) ?? accent
    density = try stored.decodeIfPresent(Density.self, forKey: .density) ?? density
    iconSize = try stored.decodeIfPresent(Double.self, forKey: .iconSize) ?? iconSize
    textSize = try stored.decodeIfPresent(Double.self, forKey: .textSize) ?? textSize
    sidebarWidth = try stored.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? sidebarWidth
    showExtensions = try stored.decodeIfPresent(Bool.self, forKey: .showExtensions) ?? showExtensions
    showStatus = try stored.decodeIfPresent(Bool.self, forKey: .showStatus) ?? showStatus
    showSelectionSize = try stored.decodeIfPresent(Bool.self, forKey: .showSelectionSize) ?? showSelectionSize
    initialMode = try stored.decodeIfPresent(Mode.self, forKey: .initialMode) ?? initialMode
    initialInspector = try stored.decodeIfPresent(Bool.self, forKey: .initialInspector) ?? initialInspector
    searchScope = try stored.decodeIfPresent(SearchScope.self, forKey: .searchScope) ?? searchScope
  }
}

private struct NavigatorDensityKey: EnvironmentKey {
  static let defaultValue = AppearancePreferences.Density.standard
}

extension EnvironmentValues {
  var navigatorDensity: AppearancePreferences.Density {
    get { self[NavigatorDensityKey.self] }
    set { self[NavigatorDensityKey.self] = newValue }
  }
}

struct AppearanceSettingsView: View {
  @ObservedObject var settings = Settings.shared
  @AppStorage("showHidden") private var hidden = false

  var body: some View {
    Form {
      Section("Darstellung") {
        Picker("Farbschema", selection: $settings.appearance.scheme) {
          ForEach(AppearancePreferences.Scheme.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Picker("Akzentfarbe", selection: $settings.appearance.accent) {
          ForEach(AppearancePreferences.Accent.allCases, id: \.self) {
            Label($0.rawValue, systemImage: "circle.fill").foregroundStyle($0.color).tag($0)
          }
        }
        Picker("Dichte", selection: $settings.appearance.density) {
          ForEach(AppearancePreferences.Density.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        measure("Symbolgröße neuer Tabs", value: $settings.appearance.iconSize, range: 32...120)
        measure("Schriftgröße für Dateien", value: $settings.appearance.textSize, range: 11...18)
        measure("Bevorzugte Seitenleistenbreite", value: $settings.appearance.sidebarWidth, range: 165...330)
      }
      Section("Dateien und neue Tabs") {
        Toggle("Dateiendungen anzeigen", isOn: $settings.appearance.showExtensions)
        Toggle("Versteckte Dateien anzeigen", isOn: $hidden).disabled(Storage.profileOverride != nil)
        Toggle("Objektzahlen in der Statusleiste anzeigen", isOn: $settings.appearance.showStatus)
        Toggle("Dateigröße der Auswahl anzeigen", isOn: $settings.appearance.showSelectionSize)
        Toggle("Vorschauinspektor in neuen Fenstern anzeigen", isOn: $settings.appearance.initialInspector)
        Picker("Standardansicht neuer Tabs", selection: $settings.appearance.initialMode) {
          ForEach(Mode.allCases, id: \.self) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
        }
        Picker("Standard-Suchbereich", selection: $settings.appearance.searchScope) {
          ForEach(SearchScope.allCases) { Text($0.rawValue).tag($0) }
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 510, height: 570)
    .preferredColorScheme(settings.appearance.scheme.colorScheme)
    .tint(settings.appearance.accent.color)
  }

  private func measure(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
    LabeledContent(title) {
      Slider(value: value, in: range, step: 1)
        .accessibilityLabel(title)
      Text("\(Int(value.wrappedValue)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
    }
  }
}
