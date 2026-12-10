#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
def read(path):
    return (root / path).read_text()
tabs = read("Feather/Views/TabView/Bars/ExtendedTabbarView.swift")
root_tabs = read("Feather/Views/TabView/VariedTabbarView.swift")
library = read("Feather/Views/Library/LibraryView.swift")
cell = read("Feather/Views/Library/LibraryCellView.swift")
search = read("NimbleKit/Sources/NimbleExtensions/View/View+platformDrawerPlacement.swift")
app = read("Feather/FeatherApp.swift")
assert ".tabViewStyle(.tabBarOnly)" in tabs
for old in [".sidebarAdaptable", "TabSection(", ".tabViewCustomization(", "TabEnum.customizableTabs", "Feather.tabCustomization", "deleteSource(for:"]:
    assert old not in tabs, old
assert "ForEach(TabEnum.defaultTabs" in tabs
assert "ZagDockShrinkOnScroll()" in tabs
assert "ZagAppsTabIcon(" in tabs and "ZagPageSlide.dockSelectionWillChange" in tabs
assert ".environment(\\.horizontalSizeClass, UIDevice.current.userInterfaceIdiom == .pad ? .compact : windowSizeClass)" in root_tabs
assert "List {\n\t\t\t\tlibraryListContent(snapshot)" in library
assert "NBListAdaptable(transparentBackground: true)" not in library
assert "isRegular" not in cell and "horizontalSizeClass" not in cell
assert ".frame(maxWidth: .infinity, minHeight: ZagListLayout.compactRowHeight" in cell
assert ".navigationBarDrawer(displayMode: .always)" in search and ".automatic" not in search
assert "supportedInterfaceOrientationsFor window:" in app
assert "scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed))" in app
assert "completed = true\n        // All normal/skip/disabled/fallback exits share this release.\n        ZagLaunchOrientation.refresh()" in app
assert "ZagSplashPreferences.isEnabled,\n           !ZagLaunchGate.shared.isFinished" in app
assert "UIDevice.current.setValue" not in app
print("PASS: sidebar removed, native compact tabs, full-width Apps rows, stacked search and one-shot orientation release")
PY
