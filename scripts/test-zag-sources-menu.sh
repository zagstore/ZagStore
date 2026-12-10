#!/bin/bash
# Sources toolbar and its menu: two tools either side of the centred VPN
# badge, and one menu holding Sort By, Import and Export as native submenus.
# Static checks of SourcesView; every action must still reach the code it did.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

python3 - "$ROOT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
view = (root / "Feather/Views/Sources/SourcesView.swift").read_text()

def between(start, end):
    i = view.index(start)
    return view[i:view.index(end, i)]

toolbar = between(".toolbar {\n\t\t\t\tToolbarItem(placement: .principal)", "\n\t\t\t}\n")
leading = between("placement: .topBarLeading", "ToolbarItemGroup(\n\t\t\t\t\tplacement: .topBarTrailing")
trailing = between("placement: .topBarTrailing", "\n\t\t\t}\n")
menu = between("private var repositoryMenu: some View {", "private var repositorySortOptions")
sort = between("private var repositorySortOptions: some View {", "// MARK: - Repository Transfer Actions")

def submenu(title):
    end = menu.index(f'Label("{title}", systemImage:')
    return menu[menu.rindex("Menu {", 0, end):end]

modes = [("defaultOrder", "Default"), ("nameAscending", "Name (A–Z)"), ("nameDescending", "Name (Z–A)"),
         ("lastUpdated", "Last Updated"), ("dateAdded", "Date Added"), ("custom", "Custom")]
checks = {
    "the VPN badge stays centred":
        "ToolbarItem(placement: .principal) {\n\t\t\t\t\tZagLocalVPNToolbarStatus()" in toolbar,
    "left: the menu, then Repository Health; nothing else":
        re.findall(r"repositoryMenu|checkmark\.shield|refreshButton|arrow\.clockwise", leading) == ["repositoryMenu", "checkmark.shield"],
    "right: Add, then the Avatar; nothing else":
        re.findall(r"addRepositoryButton|ZagProfileToolbarButton|repositoryTransferMenu", trailing) == ["addRepositoryButton", "ZagProfileToolbarButton"],
    "no standalone Refresh or Import/Export tool remains":
        "refreshButton" not in view and "repositoryTransferMenu" not in view and '"Repository Transfer"' not in view,
    "refreshing still works: pull to refresh and after adding a source":
        re.search(r"\.refreshable \{\s*await viewModel\.fetchSources\(\s*_sources,\s*refresh: true", view) is not None
        and re.search(r"onDismiss: \{\s*Task \{\s*await viewModel\.fetchSources\(", view) is not None,
    "one menu, with Sort By, Import and Export in that order as native submenus":
        [m for m in re.findall(r'Label\("(Sort By|Import|Export)", systemImage: "([^"]+)"\)', menu)]
        == [("Sort By", "arrow.up.arrow.down"), ("Import", "square.and.arrow.down"), ("Export", "square.and.arrow.up")]
        and menu.count("Menu {") == 4,
    "Sort By holds the sort options":
        "repositorySortOptions" in submenu("Sort By"),
    "every sort option, in order, persists through _selectSort and shows its checkmark":
        [t for t in re.findall(r'Text\("([^"]+)"\)', sort)] == [t for _, t in modes]
        and all(f"_selectSort(.{m})" in sort and f'_sortMode == .{m} ? "checkmark"' in sort for m, _ in modes)
        and "_sortModeRaw = mode.rawValue" in between("private func _selectSort", "\n\t}\n")
        and re.search(r'@AppStorage\("[^"]+"\) private var _sortModeRaw', view) is not None,
    "Reorder follows the divider and starts rearranging; Done ends it":
        sort.index("Divider()") < sort.index('Label("Reorder", systemImage: "arrow.up.arrow.down")')
        and "_beginRearranging()" in sort and "_finishReordering()" in menu and '"Done Reordering"' in menu,
    "Import: the file picker and the clipboard, disabled while importing":
        "_isImportingRepositoryFile = true" in submenu("Import") and "importRepositoriesFromClipboard()" in submenu("Import")
        and menu.count(".disabled(_isImportingRepositories)") == 1
        and "FileImporterRepresentableView(" in view and "handleRepositoryFileImport(" in view,
    "Export: the shared file and the clipboard":
        "exportRepositoriesToFile()" in submenu("Export")
        and "RepositoryTransferManager.shared.copyRepositoriesToClipboard()" in submenu("Export")
        and "UIActivityViewController(" in view,
    "an import in progress still shows":
        "if _isImportingRepositories {\n\t\t\t\t\t\tProgressView()" in menu,
    "native menus only, nothing that needs iOS 17":
        "UIMenu" not in menu and not re.search(r"menuActionDismissBehavior|\.menuOrder|sensoryFeedback", menu),
    "Your Sources is unchanged":
        "ZagSourcesOverviewCard(overview: overview.overview" in view,
}
failed = [name for name, ok in checks.items() if not ok]
for name, ok in checks.items():
    print(("PASS  " if ok else "FAIL  ") + name)
sys.exit(1 if failed else 0)
PY
echo "All Sources menu checks passed"
