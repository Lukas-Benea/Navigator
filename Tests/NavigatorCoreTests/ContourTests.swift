import Foundation
import XCTest

@testable import NavigatorApp
@testable import NavigatorCore

final class ContourTests: XCTestCase {
  func testInspectorKeepsRoomForFilePaneAndClampsPreviewWidth() {
    XCTAssertNil(ContourLayout.inspectorWidth(for: .infinity))
    XCTAssertNil(ContourLayout.inspectorWidth(for: 489))
    XCTAssertEqual(ContourLayout.inspectorWidth(for: 490), 236)
    XCTAssertEqual(ContourLayout.inspectorWidth(for: 880), 282)
    XCTAssertEqual(ContourLayout.inspectorWidth(for: 2_000), 322)
  }

  func testListColumnsCollapseFromDateToSizeToName() {
    let wide = ContourLayout.ListColumns(width: 500)
    XCTAssertTrue(wide.date && wide.size)
    let pane = ContourLayout.ListColumns(width: 290)
    XCTAssertFalse(pane.date)
    XCTAssertTrue(pane.size)
    let column = ContourLayout.ListColumns(width: 140)
    XCTAssertFalse(column.date || column.size)
  }

  func testTransferAvailabilityAndRootLabel() {
    let root = URL(fileURLWithPath: "/", isDirectory: true)
    let source = root.appending(path: "Quelle")
    let target = root.appending(path: "Ziel")
    XCTAssertEqual(ContourLayout.folderTitle(root), "/")
    XCTAssertEqual(ContourLayout.folderTitle(target), "Ziel")
    XCTAssertTrue(ContourLayout.showsTransfer(source: source, target: target))
    XCTAssertFalse(ContourLayout.showsTransfer(source: source, target: source.appending(path: ".")))
    XCTAssertFalse(
      ContourLayout.showsTransfer(source: source, target: URL(string: "https://example.invalid")!))
  }

  func testBreadcrumbsKeepCurrentAndNearestParentBeforeCollapsing() {
    let root = URL(fileURLWithPath: "/", isDirectory: true)
    let parent = root.appending(path: "Bereich")
    let project = parent.appending(path: "Projekt")
    let current = project.appending(path: "Archiv")
    let path = [root, parent, project, current]
    let medium = ContourLayout.breadcrumbSegments(path, keeping: 2)
    XCTAssertEqual(medium.hidden, [root, parent])
    XCTAssertEqual(medium.visible, [project, current])
    XCTAssertEqual(ContourLayout.breadcrumbSegments(path, keeping: 1).visible, [current])
    XCTAssertTrue(ContourLayout.breadcrumbSegments([root], keeping: 2).hidden.isEmpty)
    XCTAssertTrue(ContourLayout.breadcrumbSegments([], keeping: 2).visible.isEmpty)
  }

  func testTabTitlesExplainSameNamedFoldersAndRepeatedTabs() {
    let primary = URL(fileURLWithPath: "/Quelle/Projekte/Desktop", isDirectory: true)
    let secondary = URL(fileURLWithPath: "/Ziel/Projekte/Desktop", isDirectory: true)
    let files = URL(fileURLWithPath: "/Quelle/Dateien", isDirectory: true)
    XCTAssertEqual(ContourLayout.tabTitles([primary]), ["Desktop"])
    XCTAssertEqual(ContourLayout.tabTitles([primary, secondary, primary, files]),
      ["Desktop · Quelle/Projekte · 1", "Desktop · Ziel/Projekte",
        "Desktop · Quelle/Projekte · 2", "Dateien"])
  }

  @MainActor func testNarrowPaneNavigationKeepsOtherPaneAndTabSearchIntact() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "Navigator-Navigation-" + UUID().uuidString)
    let child = root.appending(path: "Quelle/Desktop", directoryHint: .isDirectory)
    let other = root.appending(path: "Ziel/Desktop", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let session = Session(database: StateDatabase(root.appending(path: "navigation.sqlite")), initial: root)
    session.toggleSplit()
    XCTAssertTrue(session.navigate(other, 1))
    XCTAssertTrue(session.navigate(child, 0))
    session.newTab(child, 0)
    let searchTabID = session.tab(0).id
    var search = TabSearch()
    search.criteria.name = "PDFs von letzter Woche"
    session.state.panes[0].tab.search = search
    let parent = child.deletingLastPathComponent()
    let compact = ContourLayout.breadcrumbSegments([root, parent, child], keeping: 1)
    XCTAssertTrue(session.navigate(try XCTUnwrap(compact.hidden.last), 0))
    session.followHistory(0, back: true)
    XCTAssertEqual(session.tab(0).history.current.path, child.standardizedFileURL.path)
    XCTAssertEqual(session.tab(0).id, searchTabID)
    XCTAssertEqual(session.tab(0).search?.criteria.name, search.criteria.name)
    XCTAssertEqual(session.tab(1).history.current.path, other.standardizedFileURL.path)
    XCTAssertEqual(session.state.side, 0)
  }

  func testTabTitleHasBoundedWidthInBothPanes() {
    XCTAssertEqual(ContourLayout.tabTitleWidth(for: 0), 92)
    XCTAssertEqual(ContourLayout.tabTitleWidth(for: 300), 114)
    XCTAssertEqual(ContourLayout.tabTitleWidth(for: 1000), 154)
  }
}
