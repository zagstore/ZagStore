//
//  StatusViewModel.swift
//  Feather
//
//  Created by samara on 24.04.2025.
//

import Foundation
import Combine
import IDeviceSwift

extension InstallerStatusViewModel {
	var statusImage: String {
		switch status {
		case .none: "archivebox.fill"
		case .ready: "app.gift"
		case .sendingManifest, .sendingPayload: "paperplane.fill"
		case .installing: "square.and.arrow.down"
		case .completed: "app.badge.checkmark"
		case .broken: "exclamationmark.triangle.fill"
		}
	}
	
	var statusLabel: String {
		switch status {
		case .none: ZagAppLanguage.localized("Packaging")
		case .ready: ZagAppLanguage.localized("Ready")
		case .sendingManifest: ZagAppLanguage.localized("Sending Manifest")
		case .sendingPayload: ZagAppLanguage.localized("Sending Payload")
		case .installing: ZagAppLanguage.localized("Installing")
		case .completed: ZagAppLanguage.localized("Completed")
		case .broken: ZagAppLanguage.localized("Error")
		}
	}
}
