//
//  TabbarController.swift
//  feather
//
//  Created by samara on 5/17/24.
//  Copyright (c) 2024 Samara M (khcrysalis)
//

import SwiftUI

@available(iOS 18, *)
struct ExtendedTabbarView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@Environment(\.zagTranslationRevision)
	private var zagRuntimeTranslationRevision
	@StateObject private var updateManager = UpdateManager.shared
	@ObservedObject private var storeUpdateAvailability = ZagSelfUpdateAvailability.shared
	@AppStorage("Feather.userTintColor") private var themeTintHex = "#0090FF"
	@AppStorage(ZagPageStartupPolicy.rememberLastPageKey) private var rememberLastPage = true
	@AppStorage(ZagDockConfiguration.storageKey) private var dockTabs = ""
	@State private var selectedTabRawValue = ZagPageStartupPolicy.initialTab.rawValue
	

	private var selectedTab: Binding<String> {
		Binding(
			get: { selectedTabRawValue },
			set: { newValue in
				selectedTabRawValue = newValue
				if rememberLastPage {
					UserDefaults.standard.set(
						newValue,
						forKey: ZagPageStartupPolicy.lastPageKey
					)
				}
			}
		)
	}

	/// The selection as the dock sets it: the only path that slides pages.
	private var dockSelection: Binding<String> {
		Binding(
			get: { selectedTabRawValue },
			set: { newValue in
				ZagTabSwitchProbe.selectionWillChange(from: selectedTabRawValue, to: newValue)
				ZagPageSlide.dockSelectionWillChange(
					from: selectedTabRawValue,
					to: newValue,
					order: ZagDockConfiguration.tabs.map(\.rawValue)
				)
				selectedTab.wrappedValue = newValue
			}
		)
	}

	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let _ = zagRuntimeTranslationRevision
		TabView(selection: dockSelection) {
			ForEach(TabEnum.defaultTabs, id: \.hashValue) { tab in
				if tab == .sources {
                    Tab(value: tab.rawValue) {
                        TabEnum.view(for: tab)
                    } label: {
                        Label {
                            Text(tab.title)
                        } icon: {
                            ZagSourcesTabIcon.label
                        }
                    }
                } else if tab == .library {
                    Tab(value: tab.rawValue) {
                        TabEnum.view(for: tab)
                    } label: {
                        Label {
                            Text(tab.title)
                        } icon: {
                            ZagAppsTabIcon(
                                hasUpdates: updateManager.hasVisibleUpdates,
                                hasStoreUpdate: storeUpdateAvailability.availableRelease != nil,
                                isSelected: selectedTabRawValue == tab.rawValue,
                                tintHex: themeTintHex
                            )
                        }
                    }
                } else if tab == .discover || tab == .games || tab == .activity {
                    Tab(value: tab.rawValue) {
                        TabEnum.view(for: tab, isSelected: selectedTabRawValue == tab.rawValue)
                    } label: {
                        Label {
                            Text(tab.title)
                        } icon: {
                            switch tab {
                            case .discover: ZagPrimaryTabIcons.label(for: .discover)
                            case .games: ZagPrimaryTabIcons.label(for: .games)
                            case .activity: ZagPrimaryTabIcons.label(for: .activity)
                            default: EmptyView()
                            }
                        }
                    }
                } else if tab == .settings {
                    Tab(value: tab.rawValue) {
                        TabEnum.view(for: tab)
                    } label: {
                        Label {
                            Text(tab.title)
                        } icon: {
                            ZagPrimaryTabIcons.label(for: .settings)
                        }
                    }
                } else {
                    Tab(tab.title, systemImage: tab.icon, value: tab.rawValue) {
                        TabEnum.view(for: tab)
                    }
                }
			}
			
		}
		.zagVerticalToolbar()
		.tabViewStyle(.tabBarOnly)
		.modifier(ZagDockShrinkOnScroll())
		.onAppear {
            ZagTabSwitchProbe.markVisited(selectedTabRawValue)
            ZagPageSlide.attachToDock()
            if let route = ZagStoreRouter.pendingRoute, let tab = TabEnum(rawValue: route.tab), ZagDockConfiguration.tabs.contains(tab) {
                selectedTab.wrappedValue = tab.rawValue
                if route.isTabRoot { ZagStoreRouter.consume(route) }
            }
        }
		.onChange(of: dockTabs) { _ in
            if !ZagDockConfiguration.tabs.contains(TabEnum(rawValue: selectedTabRawValue) ?? .discover) {
                selectedTabRawValue = ZagDockConfiguration.tabs.first?.rawValue ?? TabEnum.discover.rawValue
            }
        }
		.onReceive(NotificationCenter.default.publisher(for: .zagStoreRouteRequested)) { note in
			guard let route = note.object as? ZagStoreRoute,
                  let tab = TabEnum(rawValue: route.tab), ZagDockConfiguration.tabs.contains(tab) else { return }
			selectedTab.wrappedValue = route.tab
            if route.isTabRoot { ZagStoreRouter.consume(route) }
		}
	}
}


/// Settings → Zag Store → Bottom Dock → Shrink on Scroll: iOS 26's own
/// tab bar minimisation, on scroll down.
@available(iOS 18, *)
private struct ZagDockShrinkOnScroll: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@AppStorage(ZagDockConfiguration.shrinkOnScrollKey) private var enabled = false

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		if #available(iOS 26.0, *) {
			content.tabBarMinimizeBehavior(enabled ? .onScrollDown : .never)
		} else {
			content
		}
	}
}
