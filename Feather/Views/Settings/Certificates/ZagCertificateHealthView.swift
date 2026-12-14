//
//  ZagCertificateHealthView.swift
//  Zag Store
//
//  Local signing file health and opt-in expiry reminders.
//

import SwiftUI
import UserNotifications

@MainActor
enum ZagCertificateExpiryNotifications {
    static let enabledKey = "ZagStore.certificateExpiryNotificationsEnabled"
    private static let prefix = "zagstore.certificate.expiry."

    static func updatePermissionAndSchedule(enabled: Bool) async -> String? {
        let center = UNUserNotificationCenter.current()
        if !enabled {
            await _removeScheduled()
            return nil
        }

        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            do {
                let accepted = try await center.requestAuthorization(options: [.alert, .badge, .sound])
                if !accepted {
                    UserDefaults.standard.set(false, forKey: enabledKey)
                    return ZagAppLanguage.localized("Notifications were not authorised. You can enable them in iOS Settings.")
                }
            } catch {
                UserDefaults.standard.set(false, forKey: enabledKey)
                return ZagAppLanguage.localized("Notification permission could not be requested.")
            }
        } else if settings.authorizationStatus == .denied {
            UserDefaults.standard.set(false, forKey: enabledKey)
            return ZagAppLanguage.localized("Notifications are disabled for Zag Store in iOS Settings.")
        }

        await refresh()
        return nil
    }

    static func refresh() async {
        guard UserDefaults.standard.bool(forKey: enabledKey) else { return }
        await _removeScheduled()

        let center = UNUserNotificationCenter.current()
        let calendar = Calendar.current
        let now = Date()

        for cert in Storage.shared.getAllCertificates() {
            guard let profile = Storage.shared.getProvisionFileDecoded(for: cert),
                  profile.ExpirationDate > now,
                  let id = cert.uuid else { continue }

            let name = cert.nickname ?? profile.Name
            for days in [30, 7, 1] {
                guard let day = calendar.date(byAdding: .day, value: -days,
                                             to: profile.ExpirationDate),
                      let date = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                      date > now else { continue }

                let content = UNMutableNotificationContent()
                content.title = "Signing Certificate Expiring"
                content.body = "\(name) expires in \(days) day\(days == 1 ? "" : "s")."
                content.sound = .default

                let components = calendar.dateComponents(
                    [.year, .month, .day, .hour, .minute], from: date
                )
                let trigger = UNCalendarNotificationTrigger(
                    dateMatching: components, repeats: false
                )
                let request = UNNotificationRequest(
                    identifier: "\(prefix)\(id).\(days)",
                    content: content, trigger: trigger
                )
                try? await center.add(request)
            }
        }
    }

    private static func _removeScheduled() async {
        let center = UNUserNotificationCenter.current()
        let requests = await center.pendingNotificationRequests()
        let ours = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
        if !ours.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: ours)
        }
    }
}

struct ZagCertificateHealthView: View {
    @AppStorage("ZagStore.appLanguage") private var zagLiveLanguagePreference = "en-GB"
    @AppStorage("ZagStore.translationRevision") private var zagLiveWordingRevision = 0

    @FetchRequest(
        entity: CertificatePair.entity(),
        sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]
    ) private var certificates: FetchedResults<CertificatePair>

    @AppStorage(ZagCertificateExpiryNotifications.enabledKey)
    private var remindersEnabled = false

    @State private var permissionMessage: String?
    @State private var checkingRevocation = false
    @State private var revocationMessage: String?
    @Environment(\.zagTranslationRevision)
    private var zagHealthTranslationRevision

    private struct HealthItem: Identifiable {
        let id: String
        let title: String
        let detail: String
        let needsAttention: Bool
    }

    var body: some View {
        let _ = zagLiveLanguagePreference
        let _ = zagLiveWordingRevision

        let _ = zagHealthTranslationRevision
        Form {
            Section {
                Toggle(ZagAppLanguage.localized("Expiry Notifications"), isOn: $remindersEnabled)
                    .onChange(of: remindersEnabled) { enabled in
                        Task {
                            permissionMessage = await ZagCertificateExpiryNotifications
                                .updatePermissionAndSchedule(enabled: enabled)
                        }
                    }

                if let permissionMessage {
                    Label(permissionMessage, systemImage: "info.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(verbatim: ZagAppLanguage.localized("Expiry Reminders"))
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Optional local reminders at 30, 7 and 1 days before profile expiry, at approximately 9 AM. iOS controls notification delivery. No certificate or password is uploaded."))
            }

            Section {
                if certificates.isEmpty {
                    Label(ZagAppLanguage.localized("No signing identities imported"), systemImage: "tray")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(certificates, id: \.objectID) { cert in
                        _healthRow(cert)
                    }
                }
            } header: {
                Text(verbatim: ZagAppLanguage.localized("Signing Identity Health"))
            } footer: {
                Text(verbatim: ZagAppLanguage.localized("Checks use local files, dates and previously recorded status. A passing result does not verify Apple revocation or successful app installation."))
            }
        }
        .zagDeferredDestinations(for: Self.self)
        .navigationTitle(
            ZagAppLanguage.localized("Certificate Health")
        )
        .alert(
            ZagAppLanguage.localized("Revocation Check"),
            isPresented: Binding(
                get: { revocationMessage != nil },
                set: { if !$0 { revocationMessage = nil } }
            )
        ) {
            Button(
                ZagAppLanguage.localized("OK"),
                role: .cancel
            ) { revocationMessage = nil }
        } message: {
            Text(verbatim: revocationMessage ?? "")
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if remindersEnabled {
                await ZagCertificateExpiryNotifications.refresh()
            }
        }
    }

    private func _verifyRevocation(_ cert: CertificatePair) {
        guard !checkingRevocation else { return }
        checkingRevocation = true

        Storage.shared.revokagedCertificate(for: cert) { result in
            DispatchQueue.main.async {
                checkingRevocation = false

                let key: String

                switch result {
                case .noRevocationReported:
                    key = "No revocation reported by the verified OCSP response."
                case .revoked:
                    key = "This certificate has been reported revoked."
                case .unknown:
                    key = "Revocation status unknown. Try again later."
                }

                revocationMessage = ZagAppLanguage.localized(key)
            }
        }
    }

    @ViewBuilder
    private func _healthRow(_ cert: CertificatePair) -> some View {
        let items = _checks(for: cert)
        let problems = items.filter(\.needsAttention).count

        DisclosureGroup {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: item.needsAttention
                          ? "exclamationmark.circle"
                          : item.id == "revocation"
                              ? "questionmark.circle"
                              : "checkmark.circle")
                        .foregroundStyle(item.needsAttention ? Color.orange : Color.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: ZagAppLanguage.localized(item.title))
                            .font(.subheadline)
                        Text(verbatim: ZagAppLanguage.localized(item.detail))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }

            Button {
                _verifyRevocation(cert)
            } label: {
                Label(
                    ZagAppLanguage.localized(
                        checkingRevocation
                            ? "Checking Revocation…"
                            : "Check Revocation"
                    ),
                    systemImage: "checkmark.shield"
                )
            }
            .buttonStyle(.borderless)
            .disabled(checkingRevocation)

            ZagDeferredNavigationLink(scope: Self.self) {
                CertificatesInfoView(cert: cert)
            } label: {
                Label(ZagAppLanguage.localized("Inspect & Verify Identity"), systemImage: "checkmark.shield")
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: problems == 0 ? "checkmark.shield" : "exclamationmark.shield")
                    .foregroundStyle(problems == 0 ? Color.accentColor : Color.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: cert.nickname
                         ?? Storage.shared.getProvisionFileDecoded(for: cert)?.Name
                         ?? ZagAppLanguage.localized("Signing Identity"))
                        .font(.subheadline.weight(.medium))
                    Text(verbatim: problems == 0 ? ZagAppLanguage.localized("No local issues detected") : ZagAppLanguage.template("Local issues detected: {0}", arguments: [String(describing: problems)]))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func _checks(for cert: CertificatePair) -> [HealthItem] {
        let profile = Storage.shared.getProvisionFileDecoded(for: cert)
        let p12 = Storage.shared.getFile(.certificate, from: cert)
        let now = Date()

        var result: [HealthItem] = [
            HealthItem(id: "p12", title: "P12 File",
                       detail: p12 == nil ? "Missing" : "File found (identity not reverified)",
                       needsAttention: p12 == nil),
            HealthItem(id: "profile", title: "Provisioning Profile",
                       detail: profile == nil ? "Missing or unreadable" : "Readable",
                       needsAttention: profile == nil)
        ]

        if let profile {
            let current = profile.CreationDate <= now && profile.ExpirationDate > now
            result.append(HealthItem(
                id: "dates", title: "Profile Validity",
                detail: current
                    ? ZagAppLanguage.template("Expires {0}", arguments: [profile.ExpirationDate.formatted(.dateTime.year().month(.abbreviated).day().locale(ZagAppLanguage.current.locale))])
                    : "Not current — check profile dates",
                needsAttention: !current
            ))

            let days = Calendar.current.dateComponents(
                [.day], from: now, to: profile.ExpirationDate
            ).day ?? 0
            result.append(HealthItem(
                id: "expiry", title: "Upcoming Expiry",
                detail: days < 0 ? "Expired" : ZagAppLanguage.template("{0} days remaining", arguments: [ZagAppLanguage.argument(max(days, 0))]),
                needsAttention: days <= 30
            ))

            let duplicateCount = certificates.filter {
                $0.objectID != cert.objectID
                    && Storage.shared.getProvisionFileDecoded(for: $0)?.UUID == profile.UUID
            }.count
            result.append(HealthItem(
                id: "duplicates", title: "Duplicate Profile UUID",
                detail: duplicateCount == 0
                    ? "No duplicate profile found"
                    : ZagAppLanguage.template("{0} other imported identity/identities use this UUID", arguments: [ZagAppLanguage.argument(duplicateCount)]),
                needsAttention: duplicateCount > 0
            ))
        }

        result.append(HealthItem(
            id: "revocation", title: ZagAppLanguage.localized("Revocation Record"),
            detail: cert.revoked
                ? ZagAppLanguage.localized("Previously marked revoked")
                : ZagAppLanguage.localized("Revocation not verified"),
            needsAttention: cert.revoked
        ))
        return result
    }
}
