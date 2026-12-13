//
//  FRExpirationPillView.swift
//  Feather
//
//  Created by samara on 7.05.2025.
//

import SwiftUI

// MARK: - View
struct FRExpirationPillView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	let title: String
	let revoked: Bool
	let expiration: Date.ExpirationInfo?
	
	var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		let textLabel = revoked
			? ZagAppLanguage.localized("Revoked")
			: expiration?.formatted ?? title
		
		let textForeground = (expiration == nil)
			? Color.accentColor
			: .white
		
		let textBackground = revoked
			? .red
			: expiration?.color.opacity(0.85) ?? Color(uiColor: .quaternarySystemFill)
		
		Text(textLabel)
			.lineLimit(0)
			.font(.headline.bold())
			.foregroundStyle(textForeground)
			.padding(.horizontal, 12)
			.padding(.vertical, 6)
			.background(textBackground)
			.clipShape(Capsule())
	}
}

