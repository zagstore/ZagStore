//
//  UIUserInterfaceStyle+cases.swift
//  Feather
//
//  Created by samara on 14.06.2025.
//

import UIKit

extension UIUserInterfaceStyle: @retroactive CaseIterable {
	public static var allCases: [UIUserInterfaceStyle] {
		[.unspecified, .dark, .light]
	}
	
	var label: String {
		switch self {
		case .unspecified: ZagAppLanguage.localized("Default")
		case .dark: ZagAppLanguage.localized("Dark")
		case .light: ZagAppLanguage.localized("Light")
		@unknown default: ZagAppLanguage.localized("Unknown")
		}
	}
}
