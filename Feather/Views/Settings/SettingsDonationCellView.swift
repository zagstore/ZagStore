//
//  SettingsDonationCellView.swift
//  Feather
//
//  Created by samara on 30.04.2025.
//

#if !NIGHTLY && !DEBUG
	import SwiftUI
	import NimbleViews

	struct SettingsDonationCellView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

		@Environment(\.zagTranslationRevision)
		private var zagRuntimeTranslationRevision
		var site: String
	
		var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

			let _ = zagRuntimeTranslationRevision
			Section {
				VStack(spacing: 14) {
					_title()
					_benefit(
						ZagAppLanguage.localized("Remove this Alert"),
						ZagAppLanguage.localized("Thank you for supporting Zag Store!"),
						systemName: "heart.text.square.fill"
					)
					_benefit(
						ZagAppLanguage.localized("Exclusive Features"),
						ZagAppLanguage.localized("After gaining beta access, you're able to use exclusive features that may not be present on releases!"),
						systemName: "timer"
					)
					_benefit(
						ZagAppLanguage.localized("Show Your Support"),
						ZagAppLanguage.localized("Show your support by donating! If you're unable to donate, spreading the word works too!"),
						systemName: "heart.fill"
					)
				
					Button() {
						UIApplication.open(site)
					} label: {
						_sheetButton(ZagAppLanguage.localized("Donate"))
					}
					.frame(height: 45)
				}
				.padding(.vertical, 12)
				.buttonStyle(.plain)
			}
		}
	
		@ViewBuilder
		private func _title() -> some View {
			VStack(alignment: .center, spacing: 12) {
				Image(systemName: "heart")
					.font(.system(size: 38, weight: .bold))
					.foregroundStyle(.pink)
			
				Text(verbatim: ZagAppLanguage.localized("Donations"))
					.font(.title)
					.bold()
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
		}
	
		@ViewBuilder
		private func _benefit(
			_ title: String,
			_ desc: String,
			systemName: String
		) -> some View {
			HStack(alignment: .center, spacing: 14) {
				Image(systemName: systemName)
					.font(.system(size: 32))
					.foregroundStyle(.tint)
					.frame(width: 39, alignment: .center)
			
				NBTitleWithSubtitleView(
					title: title,
					subtitle: desc
				).fixedSize(horizontal: false, vertical: true)
			}
		}
	
		@ViewBuilder
		private func _sheetButton(_ title: String) -> some View {
			Text(title)
				.frame(maxWidth: .infinity, maxHeight: .infinity)
				.background(Color.accentColor)
				.foregroundColor(.white)
				.clipShape(
					RoundedRectangle(cornerRadius: 12, style: .continuous)
				)
				.bold()
		}
	}

#endif
