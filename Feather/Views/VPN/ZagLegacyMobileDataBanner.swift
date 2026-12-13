import SwiftUI

/// Shown once for a recovery record left by Mobile Data Fix (removed):
/// Mobile Data may still be off. Zag Store can't switch it on, so it says
/// how, and clears the record when Mobile Data is seen or the user confirms.
struct ZagLegacyMobileDataBanner: ViewModifier {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

	@ObservedObject private var recovery = ZagLegacyMobileDataRecovery.shared
	@ObservedObject private var monitor = ZagLocalVPNMonitor.shared

	func body(content: Content) -> some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

		content
			.overlay(alignment: .top) {
				if recovery.pending {
					banner
						.padding(.horizontal, 16)
						.padding(.top, 4)
						.transition(.move(edge: .top).combined(with: .opacity))
				}
			}
			.animation(.smooth, value: recovery.pending)
			.onAppear {
				monitor.startIfNeeded()
				recovery.refresh(networks: monitor.physicalNetworks)
			}
	}

	private var banner: some View {
		VStack(alignment: .leading, spacing: 10) {
			Label {
				VStack(alignment: .leading, spacing: 2) {
					Text(verbatim: ZagAppLanguage.localized("Mobile Data may still be off"))
						.font(.subheadline.weight(.semibold))
					Text(verbatim: ZagAppLanguage.localized("An earlier version of Zag Store switched it off during an installation. Turn it on in Control Center or Settings › Mobile Data. Zag Store no longer switches Mobile Data."))
						.font(.footnote)
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
				}
			} icon: {
				Image(systemName: "antenna.radiowaves.left.and.right.slash")
					.foregroundStyle(.orange)
			}
			Button(ZagAppLanguage.localized("Mobile Data Is On")) { recovery.resolve() }
				.buttonStyle(.bordered)
				.font(.subheadline.weight(.semibold))
		}
		.padding(16)
		.frame(maxWidth: 520, alignment: .leading)
		.zagBannerGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
	}
}

private extension View {
	@ViewBuilder
	func zagBannerGlass<S: Shape>(in shape: S) -> some View {
		if #available(iOS 26.0, *) {
			self.glassEffect(.regular, in: shape)
		} else {
			self.background(.ultraThinMaterial, in: shape)
		}
	}
}
