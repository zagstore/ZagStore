//
//  CertificatesInfoEntitlementView.swift
//  Feather
//
//  Created by samara on 27.04.2025.
//

import SwiftUI
import NimbleViews

// MARK: - View
struct CertificatesInfoEntitlementView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let entitlements: [String: AnyCodable]
	
	// MARK: Body
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		NBList(ZagAppLanguage.localized("Entitlements")) {
			ForEach(entitlements.keys.sorted(), id: \.self) { key in
				if let value = entitlements[key]?.value {
					CertificatesInfoEntitlementCellView(key: key, value: value)
				}
			}
		}
		.listStyle(.grouped)
	}
}
