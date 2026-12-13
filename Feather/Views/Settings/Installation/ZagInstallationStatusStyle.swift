import SwiftUI

/// The existing Mobile Data “Not Verified” font, shared by trailing statuses only.
enum ZagInstallationStatusStyle {
    static let font: Font = .subheadline
    static let indicatorColumn: CGFloat = 22
}

struct ZagInstallationStatusIndicator: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    let systemName: String

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        Image(systemName: systemName)
            .font(ZagInstallationStatusStyle.font)
            .frame(width: ZagInstallationStatusStyle.indicatorColumn, alignment: .center)
    }
}

/// A status row on the Installation screens: tinted leading icon and title,
/// trailing status text and indicator.
struct ZagInstallationStatusRow: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    let title: String
    var systemImage = "circle"
    var usesPairingIcon = false
    var developerModeIcon = false
    let value: String
    let indicator: String
    let color: Color

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        HStack {
            Label {
                Text(title).foregroundStyle(.primary)
            } icon: {
                if usesPairingIcon {
                    ZagPairingIcon().frame(width: 25, height: 25).foregroundStyle(.tint)
                } else if developerModeIcon {
                    ZagDeveloperModeIcon().frame(width: 25, height: 25).foregroundStyle(.tint)
                } else {
                    Image(systemName: systemImage)
                        .frame(width: 25, height: 25, alignment: .center)
                        .foregroundStyle(.tint)
                }
            }
            .labelStyle(.titleAndIcon)
            Spacer()
            Text(value)
                .font(ZagInstallationStatusStyle.font)
                .foregroundStyle(color)
            ZagInstallationStatusIndicator(systemName: indicator)
                .foregroundStyle(color)
                .frame(width: 22, alignment: .center)
        }
        .accessibilityElement(children: .combine)
    }
}
