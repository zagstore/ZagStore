//
//  View+platformDrawerPlacement.swift
//  NimbleKit
//
//  Created by samara on 5.05.2025.
//

import SwiftUI

extension SearchFieldPlacement {
	@MainActor public static func platform() -> SearchFieldPlacement {
		// Use the same native search drawer below the navigation bar on every device.
		.navigationBarDrawer(displayMode: .always)
	}
}
