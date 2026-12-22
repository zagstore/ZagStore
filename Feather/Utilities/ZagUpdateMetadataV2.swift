import Foundation
import CryptoKit

/// Staged v2 validator shared by the app and host-side security tests.
/// Not yet connected to the production update discovery pipeline.
    /// V2 envelope checks are staged independently of the live v1 updater.
    /// No trust anchor is supplied until the production release key is provisioned.
enum ZagUpdateMetadataV2 {
        static let domain = Data("ZAG-STORE-UPDATE-V2\n".utf8)

        struct Envelope: Decodable {
            let schema: Int
            let keyId: String
            let payload: String
            let signature: String
        }

        // Append new cases only: shipped builds report these by position
        // ("ValidationError error 3" is invalidPayload).
        enum ValidationError: Error, LocalizedError {
            case invalidEnvelope, untrustedKey, invalidSignature, invalidPayload
            case expired, notYetValid

            var errorDescription: String? {
                switch self {
                case .invalidEnvelope:
                    return ZagAppLanguage.localized("The update information is malformed.")
                case .untrustedKey:
                    return ZagAppLanguage.localized("The update information is signed with a key this version of Zag Store doesn't trust.")
                case .invalidSignature:
                    return ZagAppLanguage.localized("The update information's signature is invalid.")
                case .invalidPayload:
                    return ZagAppLanguage.localized("The update information doesn't match this app or channel.")
                case .expired:
                    return ZagAppLanguage.localized("The published update information has expired. Zag Store will find updates again once it is renewed.")
                case .notYetValid:
                    return ZagAppLanguage.localized("The update information isn't valid yet. Check that this device's date and time are correct.")
                }
            }
        }

        static func verifiedPayload(_ data: Data, trustedKeys: [String: Data]) throws -> Data {
            // Limit untrusted input before parsing or allocating decoded payloads.
            guard data.count <= 256 * 1024,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys) == Set(["schema", "keyId", "payload", "signature"]),
                  object["schema"] is NSNumber,
                  let keyId = object["keyId"] as? String,
                  !keyId.isEmpty, keyId.utf8.count <= 64,
                  let encodedPayload = object["payload"] as? String,
                  encodedPayload.utf8.count <= 192 * 1024,
                  let encodedSignature = object["signature"] as? String,
                  encodedSignature.utf8.count <= 128 else {
                throw ValidationError.invalidEnvelope
            }
            // Strict byte-level envelope canonicality rejects duplicate keys,
            // escaped-key aliases and ambiguous spellings before JSONDecoder.
            guard data.allSatisfy({ $0 < 128 }),
                  let canonical = try? JSONSerialization.data(
                      withJSONObject: object,
                      options: [.sortedKeys, .withoutEscapingSlashes]
                  ), canonical == data else {
                throw ValidationError.invalidEnvelope
            }
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            guard envelope.schema == 2,
                  let publicKeyData = trustedKeys[envelope.keyId],
                  publicKeyData.count == 32 else { throw ValidationError.untrustedKey }
            guard let payload = Data(base64Encoded: envelope.payload),
                  let signature = Data(base64Encoded: envelope.signature),
                  signature.count == 64,
                  payload.base64EncodedString() == envelope.payload,
                  signature.base64EncodedString() == envelope.signature else {
                throw ValidationError.invalidEnvelope
            }
            let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData)
            guard publicKey.isValidSignature(signature, for: domain + payload) else {
                throw ValidationError.invalidSignature
            }
            return payload
        }

        struct Payload: Decodable {
            let schema: Int
            let appId: String
            let channel: String
            let sequence: Int
            let version: String
            let build: String
            let minimumIOSVersion: String
            let ipaURL: String
            let sha256: String
            let releaseNotes: String
            let publishedAt: String
            let expiresAt: String
        }


        /// A VPN edition must belong to the exact authenticated
        /// release, not merely have a similar marketing version.
        static func validateVPNCompanion(
            _ companion: Payload, primary: Payload
        ) throws {
            try validateCompanion(companion, primary: primary, suffix: "-vpn")
        }

        static let companionSuffixes: Set<String> = ["-vpn", "-containers", "-containers-vpn"]

        /// Any configuration of the same release (Zag VPN, Containers or
        /// Containers + Zag VPN): identical signed fields except the asset,
        /// which is the primary's name plus the configuration's suffix.
        static func validateCompanion(
            _ companion: Payload, primary: Payload, suffix: String
        ) throws {
            guard companionSuffixes.contains(suffix),
                  primary.ipaURL.hasSuffix(".ipa"),
                  companion.schema == primary.schema,
                  companion.appId == primary.appId,
                  companion.channel == primary.channel,
                  companion.sequence == primary.sequence,
                  companion.version == primary.version,
                  companion.build == primary.build,
                  companion.minimumIOSVersion == primary.minimumIOSVersion,
                  companion.releaseNotes == primary.releaseNotes,
                  companion.publishedAt == primary.publishedAt,
                  companion.expiresAt == primary.expiresAt,
                  companion.ipaURL ==
                    String(primary.ipaURL.dropLast(4)) + suffix + ".ipa",
                  companion.sha256 != primary.sha256 else {
                throw ValidationError.invalidPayload
            }
        }

        private static func isNumericVersion(
            _ value: String
        ) -> Bool {
            let components = value.split(
                separator: ".",
                omittingEmptySubsequences: false
            )

            return !components.isEmpty &&
                components.allSatisfy { component in
                    !component.isEmpty &&
                    component.utf8.allSatisfy {
                        (48...57).contains($0)
                    }
                }
        }

        private static func isAllowedReleaseAssetURL(
            _ value: String
        ) -> Bool {
            // Validate the original signed string,
            // before Foundation can normalise it.
            let prefix = "https://github.com/zagorskey/zag-store-releases/releases/download/"

            guard value.hasPrefix(prefix) else {
                return false
            }

            let segments = value.dropFirst(prefix.count)
                .split(
                    separator: "/",
                    omittingEmptySubsequences: false
                )

            guard segments.count == 2 else {
                return false
            }

            // Only an unambiguous release tag and asset.
            // No escaped separators, credentials, ports,
            // traversal, queries or fragments.
            return segments.allSatisfy { segment in
                !segment.isEmpty &&
                segment != "." &&
                segment != ".." &&
                segment.utf8.allSatisfy {
                    (48...57).contains($0) ||
                    (65...90).contains($0) ||
                    (97...122).contains($0) ||
                    [45, 46, 95, 43].contains($0)
                }
            }
        }

        static func validatePayload(_ bytes: Data, channel: String, now: Date = Date()) throws -> Payload {
            // Schema-constrained canonical JSON: payloads contain only strings
            // and the two integer fields (schema, sequence), never floats.
            // Compare exact bytes to reject duplicate keys, escaped-key aliases,
            // whitespace and alternate encodings. This is not general RFC 8785.
            guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  JSONSerialization.isValidJSONObject(object),
                  let schemaNumber = object["schema"] as? NSNumber,
                  let sequenceNumber = object["sequence"] as? NSNumber,
                  CFGetTypeID(schemaNumber) != CFBooleanGetTypeID(),
                  CFGetTypeID(sequenceNumber) != CFBooleanGetTypeID(),
                  String(cString: schemaNumber.objCType) != "d",
                  String(cString: schemaNumber.objCType) != "f",
                  String(cString: sequenceNumber.objCType) != "d",
                  String(cString: sequenceNumber.objCType) != "f",
                  let canonical = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
                  canonical == bytes,
                  Set(object.keys) == Set([
                    "schema", "appId", "channel", "sequence", "version", "build",
                    "minimumIOSVersion", "ipaURL", "sha256", "releaseNotes", "publishedAt", "expiresAt"
                  ]) else { throw ValidationError.invalidPayload }
            let payload = try JSONDecoder().decode(Payload.self, from: bytes)
            guard payload.schema == 2,
                  payload.appId == "app.zagstore.ios",
                  payload.channel == channel,
                  ["stable", "beta", "nightly"].contains(channel),
                  payload.sequence > 0,
                  isNumericVersion(payload.version),
                  !payload.build.isEmpty,
                  payload.build.utf8.allSatisfy({ (48...57).contains($0) }),
                  isNumericVersion(payload.minimumIOSVersion),
                  !payload.releaseNotes.isEmpty,
                  isAllowedReleaseAssetURL(payload.ipaURL),
                  payload.sha256.count == 64,
                  payload.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw ValidationError.invalidPayload
            }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            guard let published = formatter.date(from: payload.publishedAt),
                  let expires = formatter.date(from: payload.expiresAt),
                  payload.publishedAt.hasSuffix("Z"), payload.expiresAt.hasSuffix("Z"),
                  published < expires,
                  expires.timeIntervalSince(published) <= 7 * 24 * 3600 else {
                throw ValidationError.invalidPayload
            }
            // Same window as before, reported separately so an unrenewed
            // manifest isn't shown as corrupt.
            guard published <= now else { throw ValidationError.notYetValid }
            guard now < expires else { throw ValidationError.expired }
            return payload
        }
    }

