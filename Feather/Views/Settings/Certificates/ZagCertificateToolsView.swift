//
//  ZagCertificateToolsView.swift
//  Zag Store
//
//  A compact navigation hub for existing certificate utilities.
//

import SwiftUI

struct ZagCertificateToolsView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @Environment(\.zagTranslationRevision)
    private var zagRuntimeTranslationRevision
    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagRuntimeTranslationRevision
        Form {
            Section {
                ZagDeferredNavigationLink(scope: Self.self) {
                    ZagCertificateHealthView()
                } label: {
                    Label(ZagAppLanguage.localized("Certificate Health & Reminders"), systemImage: "heart.text.square")
                }
            } header: {
                Text(verbatim: ZagAppLanguage.localized("Health"))
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Review local signing-file status and manage optional expiry notifications."))
            }

            Section {
                ZagDeferredNavigationLink(scope: Self.self) {
                    ZagProvisioningProfileInspectorView()
                } label: {
                    Label(ZagAppLanguage.localized("Inspect Provisioning Profile"), systemImage: "doc.text.magnifyingglass")
                }

                ZagDeferredNavigationLink(scope: Self.self) {
                    ZagStoredProfileComparisonView()
                } label: {
                    Label(ZagAppLanguage.localized("Compare Stored Profiles"), systemImage: "arrow.left.arrow.right")
                }
            } header: {
                Text(verbatim: ZagAppLanguage.localized("Provisioning Profiles"))
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Inspect or compare profiles without changing the stored signing identities."))
            }

            #if ZAG_PKCS12_DIAGNOSTICS
            Section {
                NavigationLink {
                    ZagPKCS12DiagnosticsView()
                } label: {
                    Label(ZagAppLanguage.localized("PKCS#12 Diagnostics"), systemImage: "testtube.2")
                }
            } header: {
                Text(verbatim: ZagAppLanguage.localized("Diagnostics Build"))
            }
            #endif
        }
        .zagDeferredDestinations(for: Self.self)
        .navigationTitle(ZagAppLanguage.localized("Certificate Health & Tools"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
