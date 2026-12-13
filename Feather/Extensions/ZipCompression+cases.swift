//
//  ZipCompression+cases.swift
//  Feather
//
//  Created by samara on 22.04.2025.
//

import Zip

extension ZipCompression {
	static var allCases: [ZipCompression] {
		[.NoCompression, .BestSpeed, .DefaultCompression, .BestCompression]
	}
	
	var label: String {
		switch self {
		case .NoCompression: ZagAppLanguage.localized("None")
		case .BestSpeed: ZagAppLanguage.localized("Speed")
		case .DefaultCompression: ZagAppLanguage.localized("Default")
		case .BestCompression: ZagAppLanguage.localized("Best")
		}
	}
}
