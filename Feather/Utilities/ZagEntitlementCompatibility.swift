import Foundation
import CoreFoundation

/// Compares requested entitlements with what a provisioning profile allows.
/// Used by certificate diagnostics, the signing audit and free-account signing.
enum ZagEntitlementCompatibility {
    struct Result {
        let checked: Int
        let issues: [String]
        let error: String?

        var title: String {
            if error != nil { return ZagAppLanguage.localized("Cannot compare entitlements") }
            return issues.isEmpty ? "No mismatches detected" : "Potential entitlement conflicts"
        }
        var summary: String {
            if let error { return error }
            return "\(checked) requested entitlement(s) checked; \(issues.count) potential conflict(s)."
        }
    }

    static func compare(requestedXML: String, profile: [String: Any]) -> Result {
        guard let bytes = requestedXML.data(using: .utf8),
              bytes.count <= 512_000 else {
            return Result(checked: 0, issues: [], error: "Entitlements input is too large or invalid.")
        }
        let decoded: Any
        do {
            decoded = try PropertyListSerialization.propertyList(from: bytes, options: [], format: nil)
        } catch {
            return Result(checked: 0, issues: [], error: "Enter a valid XML property list containing a dictionary of entitlements.")
        }
        guard let requested = decoded as? [String: Any] else {
            return Result(checked: 0, issues: [], error: "The entitlement plist must contain a dictionary.")
        }

        var issues: [String] = []
        for key in requested.keys.sorted() {
            guard let requestedValue = requested[key] else { continue }
            guard let allowedValue = profile[key] else {
                issues.append("\(key): not included in profile")
                continue
            }
            if !matches(requestedValue, allowedValue) {
                issues.append("\(key): requested value differs from profile")
            }
        }
        return Result(checked: requested.count, issues: issues, error: nil)
    }

    static func matches(_ requested: Any, _ allowed: Any) -> Bool {
        // App ID, keychain and group entitlements can include a trailing
        // wildcard. A wildcard is not a general-purpose glob expression.
        if let requested = requested as? String, let allowed = allowed as? String {
            if allowed == requested { return true }
            if allowed.hasSuffix("*"), allowed.filter({ $0 == "*" }).count == 1 {
                return requested.hasPrefix(String(allowed.dropLast()))
            }
            return false
        }
        if let requested = requested as? [String], let allowed = allowed as? [String] {
            return requested.allSatisfy { item in
                allowed.contains { matches(item, $0) }
            }
        }
        if let requested = requested as? [String: Any],
           let allowed = allowed as? [String: Any] {
            return requested.allSatisfy { key, value in
                guard let permitted = allowed[key] else { return false }
                return matches(value, permitted)
            }
        }
        if let lhs = requested as? NSNumber, let rhs = allowed as? NSNumber {
            return CFGetTypeID(lhs) == CFGetTypeID(rhs) && lhs == rhs
        }
        if let lhs = requested as? Data, let rhs = allowed as? Data {
            return lhs == rhs
        }
        if let lhs = requested as? Date, let rhs = allowed as? Date {
            return lhs == rhs
        }
        return false
    }

    /// A provisioning profile is an entitlement ceiling; it does not grant
    /// every matching Keychain group to the process. The executable's signed
    /// groups are the effective access list and must stay within that ceiling
    /// while excluding the protected host group.
    static func keychainGroupsAreIsolated(signedGroups: [String], profileGroups: [String],
        protectedGroup: String) -> Bool {
        !signedGroups.isEmpty
            && matches(signedGroups, profileGroups)
            && !signedGroups.contains { matches(protectedGroup, $0) }
    }
}


/// Entitlement resolution for an imported signing identity.
/// Unlike free-account provisioning, this policy cannot register
/// capabilities or App Groups. Each component must fit its profile.
enum ZagCertificateEntitlementPolicy {

    enum Failure: String, LocalizedError {
        case invalidIdentity = "Invalid component identity"
        case missingApplicationIdentifier = "Profile has no valid application identifier"
        case incompatibleProfile = "Profile application identifier does not cover component"
        case teamMismatch = "Profile team entitlement does not match its team"
        var errorDescription: String? { rawValue }
    }

    struct Result {
        let entitlements: [String: Any]
        let rejected: [String]
    }

    static func resolve(
        requested: [String: Any],
        profile: [String: Any],
        team: String,
        bundleIdentifier: String
    ) throws -> Result {

        let appIDKey = "application-identifier"
        let teamKey = "com.apple.developer.team-identifier"
        let keychainKey = "keychain-access-groups"
        let groupsKey = "com.apple.security.application-groups"
        let taskKey = "get-task-allow"
        let domainsKey = "com.apple.developer.associated-domains"

        guard !team.isEmpty,
              !bundleIdentifier.isEmpty,
              !bundleIdentifier.contains("*"),
              !bundleIdentifier.contains("/")
        else {
            throw Failure.invalidIdentity
        }

        guard let profileID = profile[appIDKey] as? String,
              let separator = profileID.firstIndex(of: ".")
        else {
            throw Failure.missingApplicationIdentifier
        }

        // Legacy App ID prefixes can differ from the team ID.
        let prefix = String(profileID[..<separator])
        let appID = prefix + "." + bundleIdentifier

        guard !prefix.isEmpty,
              !prefix.contains("*"),
              ZagEntitlementCompatibility.matches(appID, profileID)
        else {
            throw Failure.incompatibleProfile
        }

        if let profileTeam = profile[teamKey] {
            guard let profileTeam = profileTeam as? String,
                  profileTeam == team
            else {
                throw Failure.teamMismatch
            }
        }

        var granted: [String: Any] = [appIDKey: appID]
        var rejected: [String] = []

        if profile[teamKey] != nil {
            granted[teamKey] = team
        }

        if let task = profile[taskKey] as? Bool {
            granted[taskKey] = task
        }

        let originalAppID = requested[appIDKey] as? String
        let originalPrefix = originalAppID?
            .split(separator: ".", maxSplits: 1)
            .first.map(String.init)

        func allowed(_ key: String, _ value: Any) -> Bool {
            guard let permission = profile[key] else {
                return false
            }
            return ZagEntitlementCompatibility.matches(value, permission)
        }

        for key in requested.keys.sorted() {
            guard let value = requested[key] else { continue }

            switch key {

            case appIDKey, teamKey, taskKey:
                continue

            case keychainKey, groupsKey, domainsKey:
                guard let values = value as? [String],
                      profile[key] != nil
                else {
                    rejected.append(key)
                    continue
                }

                var kept: [String] = []
                var seen = Set<String>()
                var omitted = false

                for original in values {
                    var candidate = original

                    if key == keychainKey {
                        if original == originalAppID {
                            candidate = appID
                        } else if let old = originalPrefix,
                                  original.hasPrefix(old + "."),
                                  old != prefix {
                            candidate = prefix +
                                String(original.dropFirst(old.count))
                        }

                        guard !candidate.contains("*"),
                              candidate == "com.apple.token" ||
                              candidate.hasPrefix(prefix + ".") ||
                              candidate.hasPrefix(team + ".")
                        else {
                            omitted = true
                            continue
                        }
                    }

                    if key == groupsKey {
                        guard candidate.hasPrefix("group."),
                              !candidate.contains("*")
                        else {
                            omitted = true
                            continue
                        }
                    }

                    guard !candidate.isEmpty,
                          allowed(key, [candidate])
                    else {
                        omitted = true
                        continue
                    }

                    if seen.insert(candidate).inserted {
                        kept.append(candidate)
                    }
                }

                if omitted {
                    rejected.append(key)
                }

                if !kept.isEmpty {
                    granted[key] = kept
                }

            case "aps-environment":
                // A requested push capability uses the environment
                // authorised by the new provisioning profile.
                let environments = ["development", "production"]

                if let original = value as? String,
                   environments.contains(original),
                   let environment = profile[key] as? String,
                   environments.contains(environment) {
                    granted[key] = environment
                } else {
                    rejected.append(key)
                }

            default:
                if allowed(key, value) {
                    granted[key] = value
                } else {
                    rejected.append(key)
                }
            }
        }

        if requested[keychainKey] == nil,
           allowed(keychainKey, [appID]) {
            granted[keychainKey] = [appID]
        }

        return Result(
            entitlements: granted,
            rejected: rejected
        )
    }
}


/// A replacement profile can only preserve an existing imported signing owner.
/// Exact certificate bytes, App ID prefix, team and device coverage must match.
enum ZagUpdateProfileRecoveryPolicy {
    static func prefix(_ profile: [String: Any]) -> String? {
        guard let id = profile["application-identifier"] as? String,
              let dot = id.firstIndex(of: "."), dot != id.startIndex else { return nil }
        let value = String(id[..<dot])
        return value.contains("*") ? nil : value
    }
    static func authorises(_ target: String, profile: [String: Any], team: String) -> Bool {
        (try? ZagCertificateEntitlementPolicy.resolve(requested: [:], profile: profile,
            team: team, bundleIdentifier: target)) != nil
    }
    static func canReplace(target: String, originalProfile: [String: Any], originalTeam: String,
                           originalLeaf: Data, candidateProfile: [String: Any], candidateTeam: String,
                           candidateLeaf: Data, candidateCertificates: [Data],
                           candidateDevices: [String], allDevices: Bool, device: String,
                           expires: Date, now: Date) -> Bool {
        guard !originalLeaf.isEmpty, originalLeaf == candidateLeaf,
              candidateCertificates.contains(candidateLeaf), !originalTeam.isEmpty,
              originalTeam == candidateTeam, let oldPrefix = prefix(originalProfile),
              oldPrefix == prefix(candidateProfile), expires > now, !device.isEmpty,
              allDevices || candidateDevices.contains(where: { $0.caseInsensitiveCompare(device) == .orderedSame })
        else { return false }
        return authorises(target, profile: candidateProfile, team: candidateTeam)
    }
}
