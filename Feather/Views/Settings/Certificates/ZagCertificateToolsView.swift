//
//  ZagCertificateToolsView.swift
//  Zag Store
//
//  A compact navigation hub for existing certificate utilities.
//

import SwiftUI

struct ZagCertificateToolsView: View {
    var body: some View {
        Form {
            Section {
                ZagDeferredNavigationLink(scope: Self.self) {
                    ZagCertificateHealthView()
                } label: {
                    Label("Certificate Health & Reminders", systemImage: "heart.text.square")
                }
            } header: {
                Text("Health")
            } footer: {
                Text("Review local signing-file status and manage optional expiry notifications.")
            }

            Section {
                ZagDeferredNavigationLink(scope: Self.self) {
                    ZagProvisioningProfileInspectorView()
                } label: {
                    Label("Inspect Provisioning Profile", systemImage: "doc.text.magnifyingglass")
                }

                ZagDeferredNavigationLink(scope: Self.self) {
                    ZagStoredProfileComparisonView()
                } label: {
                    Label("Compare Stored Profiles", systemImage: "arrow.left.arrow.right")
                }
            } header: {
                Text("Provisioning Profiles")
            } footer: {
                Text("Inspect or compare profiles without changing the stored signing identities.")
            }

            #if ZAG_PKCS12_DIAGNOSTICS
            Section {
                NavigationLink {
                    ZagPKCS12DiagnosticsView()
                } label: {
                    Label("PKCS#12 Diagnostics", systemImage: "testtube.2")
                }
            } header: {
                Text("Diagnostics Build")
            }
            #endif
        }
        .zagDeferredDestinations(for: Self.self)
        .navigationTitle("Certificate Health & Tools")
        .navigationBarTitleDisplayMode(.inline)
    }
}
