//
//  Repository.swift
//  Feather
//
//  Created by Lakhan Lothiyi on 19/04/2025.
//

import Foundation
import SwiftUI

// Evidently, every repo is silly, they all have slightly different formats :c
// only altstore repo (ofc) has the correct format.
// we're going to use a defensive approach and try to parse many repos.

// MARK: - Repository

public struct ASRepository: Sendable, Decodable, Hashable, Identifiable {
	// Core data
	public var id: String?
	public var name: String?

	// descriptive fields
	public var subtitle: String?
	public var description: String?
	public var website: URL?
	public var iconURL: URL?
	public var headerURL: URL?
	public var tintColor: Color?

	// special fields
	public var patreonURL: URL?
	public var userInfo: UserInfo?

	// apps, news etc.
	public var apps: [App]
	public var featuredApps: [App.ID]?
	public var news: [News]?

	/// Identifies one decoded copy, as each App's `uuid` already does.
	public var snapshot = UUID()

	// Equal when both are the same decoded repository with the same details.
	// The synthesized == compared every field of every app (apps from a new
	// decode never matched anyway, their uuids differ), so comparing one
	// large repository took milliseconds, repeated for each view holding it.
	public static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.snapshot == rhs.snapshot
			&& lhs.apps.count == rhs.apps.count
			&& lhs.apps.first?.uuid == rhs.apps.first?.uuid
			&& lhs.apps.last?.uuid == rhs.apps.last?.uuid
			&& lhs.id == rhs.id && lhs.name == rhs.name && lhs.subtitle == rhs.subtitle
			&& lhs.description == rhs.description && lhs.website == rhs.website
			&& lhs.iconURL == rhs.iconURL && lhs.headerURL == rhs.headerURL
			&& lhs.tintColor == rhs.tintColor && lhs.patreonURL == rhs.patreonURL
			&& lhs.userInfo == rhs.userInfo && lhs.featuredApps == rhs.featuredApps
			&& lhs.news == rhs.news
	}

	public func hash(into hasher: inout Hasher) {
		hasher.combine(id)
		hasher.combine(name)
		hasher.combine(apps.count)
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		self.id = try container.decodeIfPresent(String.self, forKey: .id)
		self.name = try container.decodeIfPresent(String.self, forKey: .name)

		self.subtitle = try container.decodeIfPresent(
			String.self,
			forKey: .subtitle
		)
		self.description = try container.decodeIfPresent(
			String.self,
			forKey: .description
		)
		self.website = try container.decodeIfPresent(URL.self, forKey: .website)
		self.iconURL = try container.decodeIfPresent(
			URL.self,
			forKey: .iconURL
		)
		self.headerURL = try container.decodeIfPresent(
			URL.self,
			forKey: .headerURL
		)
		self.tintColor =
			try container.decodeIfPresent(Color.self, forKey: .tintColor)

		let patreonString = try container.decodeIfPresent(String.self, forKey: .patreonURL)
		
		// another case of inconsistent altstore stuff
		if
			let string = patreonString,
			!string.isEmpty,
			let url = URL(string: string)
		{
			self.patreonURL = url
		} else {
			self.patreonURL = nil
		}

		self.userInfo = try container.decodeIfPresent(
			UserInfo.self,
			forKey: .userInfo
		)

		let decodedApps = try container.decodeIfPresent([App].self, forKey: .apps)
		guard
			let apps = decodedApps,
			!apps.isEmpty
		else {
			throw NSError(
				domain: "FeatherSources",
				code: 44521,
				userInfo: [
					NSLocalizedDescriptionKey: "This source does not contain any apps."
				]
			)
		}
		
		self.apps = apps
		self.featuredApps =
			try container.decodeIfPresent([App.ID].self, forKey: .featuredApps) ?? []
		self.news = try container.decodeIfPresent([News].self, forKey: .news) ?? []
	}

	public enum CodingKeys: String, CodingKey {
		case id = "identifier"
		case name,
		     subtitle,
		     description,
		     website,
		     patreonURL,
		     userInfo,
		     iconURL,
		     headerURL,
		     tintColor,
		     apps,
		     featuredApps,
		     news
	}
	
	public var currentIconURL: URL? {
		iconURL ?? apps.first?.iconURL
	}

	//	func encode(to encoder: any Encoder) throws {
	//		var container = encoder.container(keyedBy: CodingKeys.self)
	//		try container.encode(id, forKey: .id)
	//		try container.encode(name, forKey: .name)
	//
	//		try container.encodeIfPresent(subtitle, forKey: .subtitle)
	//		try container.encodeIfPresent(description, forKey: .description)
	//		try container.encodeIfPresent(website, forKey: .website)
	//
	//		try container.encodeIfPresent(patreonURL, forKey: .patreonURL)
	//		try container.encodeIfPresent(userInfo, forKey: .userInfo)
	//
	//		try container.encodeIfPresent(apps, forKey: .apps)
	//		try container.encodeIfPresent(featuredApps, forKey: .featuredApps)
	//		try container.encodeIfPresent(news, forKey: .news)
	//	}
}

// MARK: - App

extension ASRepository {
	public struct App: Sendable, Decodable, Hashable, Identifiable {
		public var uuid = UUID()
		
		public var id: String?
		public var name: String?

		public var subtitle: String?
		public var description: String?

		public var developer: String?

		public var versions: [Version]?

		public var version: String?

		public var versionDate: DateParsed?
		
		public var date: DateParsed?

		public var versionDescription: String?

		public var downloadURL: URL?

		public var localizedDescription: String?

		public var iconURL: URL?

		public var tintColor: Color?

		public var size: Int64?

		public var category: String?

		public var beta: Bool?

		public var permissions: [Permission]?

		public var appPermissions: AppPermissions?

		public var screenshots: Screenshots?

		public var screenshotURLs: [URL]?

		// Optional promotional artwork, independent of device screenshots.
		public var bannerURL: URL?
		public var headerURL: URL?
		public var promotionalImageURL: URL?
		public var featureGraphicURL: URL?
		public var heroImageURL: URL?
		
		public var marketplaceID: String?

		public struct Screenshots: Decodable, Hashable, Sendable {
			public var iPhone: [URL]?
			public var iPad: [URL]?

			// AltStore repositories may provide URL strings, URL objects
			// containing dimensions, or a mixture of both.
			fileprivate struct ScreenshotAsset: Decodable {
				let url: URL?

				private enum CodingKeys: String, CodingKey { case url, imageURL }

				init(from decoder: any Decoder) throws {
					if let direct = try? decoder.singleValueContainer().decode(URL.self) {
						url = direct
					} else if let object = try? decoder.container(keyedBy: CodingKeys.self) {
						url = (try? object.decode(URL.self, forKey: .imageURL))
							?? (try? object.decode(URL.self, forKey: .url))
					} else {
						url = nil
					}
				}
			}

			public init(from decoder: any Decoder) throws {
				if let assets = try? decoder.singleValueContainer().decode([ScreenshotAsset].self) {
					iPhone = assets.compactMap(\.url)
					iPad = []
					return
				}

				if let groups = try? decoder.container(keyedBy: CodingKeys.self) {
					iPhone = (try? groups.decode([ScreenshotAsset].self, forKey: .iPhone))?.compactMap(\.url) ?? []
					iPad = (try? groups.decode([ScreenshotAsset].self, forKey: .iPad))?.compactMap(\.url) ?? []
					return
				}

				// Malformed optional screenshot metadata must not reject the app.
				iPhone = []
				iPad = []
			}

			private enum CodingKeys: String, CodingKey {
				case iPhone = "iphone"
				case iPad = "ipad"
			}
		}

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			self.id = try container.decodeIfPresent(String.self, forKey: .id)
			self.name = try container.decodeIfPresent(String.self, forKey: .name)

			self.subtitle = try container.decodeIfPresent(
				String.self,
				forKey: .subtitle
			)
			self.description = try container.decodeIfPresent(
				String.self,
				forKey: .description
			)

			self.developer = try container.decodeIfPresent(String.self, forKey: .developer)

			self.versions = try container.decodeIfPresent(
				[Version].self,
				forKey: .versions
			)

			self.version = try container.decodeIfPresent(
				String.self,
				forKey: .version
			)

			self.versionDate = try container.decodeIfPresent(
				DateParsed.self,
				forKey: .versionDate
			)
			
			self.date = try container.decodeIfPresent(
				DateParsed.self,
				forKey: .date
			)

			self.versionDescription = try container.decodeIfPresent(
				String.self,
				forKey: .versionDescription
			)

			self.downloadURL = try container.decodeIfPresent(URL.self, forKey: .downloadURL)

			self.localizedDescription =
				try container.decodeIfPresent(
					String.self,
					forKey: .localizedDescription
				)

			self.iconURL = try container.decode(URL.self, forKey: .iconURL)

			self.tintColor =
				try container.decodeIfPresent(Color.self, forKey: .tintColor)

			self.size =
				(try? container.decodeIfPresent(Int64.self, forKey: .size))
					?? (try? container.decodeIfPresent(String.self, forKey: .size))
					.flatMap { Int64($0) }

			self.category = try container.decodeIfPresent(
				String.self,
				forKey: .category
			)

			self.beta =
				(try? container.decodeIfPresent(Bool.self, forKey: .beta)) ?? false

			self.permissions = try container.decodeIfPresent(
				[Permission].self,
				forKey: .permissions
			)
			self.appPermissions = try container.decodeIfPresent(
				AppPermissions.self,
				forKey: .appPermissions
			)

			self.bannerURL = try? container.decode(URL.self, forKey: .bannerURL)
			self.headerURL = try? container.decode(URL.self, forKey: .headerURL)
			self.promotionalImageURL = try? container.decode(URL.self, forKey: .promotionalImageURL)
			self.featureGraphicURL = try? container.decode(URL.self, forKey: .featureGraphicURL)
			self.heroImageURL = try? container.decode(URL.self, forKey: .heroImageURL)

			self.screenshots = try container.decodeIfPresent(
				Screenshots.self,
				forKey: .screenshots
			)

			// Support URL strings and screenshot objects with url/imageURL,
			// including device-keyed groups. Malformed optional media must
			// never cause the application itself to fail decoding.
			if let assets = try? container.decode([Screenshots.ScreenshotAsset].self, forKey: .screenshotURLs) {
				self.screenshotURLs = assets.compactMap(\.url)
			} else if let grouped = try? container.decode([String: [Screenshots.ScreenshotAsset]].self, forKey: .screenshotURLs) {
				let preferred = ["iphone-edgeToEdge", "iphone-standard", "iphone", "ipad"]
				let remaining = grouped.keys.filter { !preferred.contains($0) }.sorted()
				self.screenshotURLs = (preferred + remaining).flatMap { key in
					(grouped[key] ?? []).compactMap(\.url)
				}
			} else {
				self.screenshotURLs = nil
			}
			
			if
				let marketplaceID = try container.decodeIfPresent(String.self, forKey: .marketplaceID)?
					.trimmingCharacters(in: .whitespacesAndNewlines),
				!marketplaceID.isEmpty
			{
				self.marketplaceID = marketplaceID
			} else {
				self.marketplaceID = nil
			}
		}

		//		func encode(to encoder: any Encoder) throws {
		//			var container = encoder.container(keyedBy: CodingKeys.self)
		//			try container.encode(id, forKey: .id)
		//			try container.encode(name, forKey: .name)
		//
		//			try container.encodeIfPresent(subtitle, forKey: .subtitle)
		//			try container.encodeIfPresent(description, forKey: .description)
		//
		//			try container.encode(developer, forKey: .developer)
		//
		//			try container.encode(versions, forKey: .versions)
		//
		//			try container.encode(version, forKey: .version)
		//
		//			try container.encode(versionDate, forKey: .versionDate)
		//
		//			try container.encodeIfPresent(versionDescription, forKey: .versionDescription)
		//
		//			try container.encode(downloadURL, forKey: .downloadURL)
		//
		//			try container.encode(localizedDescription, forKey: .localizedDescription)
		//
		//			try container.encode(iconURL, forKey: .iconURL)
		//
		//			try container.encodeIfPresent(tintColor, forKey: .tintColor)
		//
		//			if let size = size {
		//				try container.encode(size, forKey: .size)
		//			}
		//
		//			try container.encode(category, forKey: .category)
		//			try container.encode(beta, forKey: .beta)
		//
		//			// try container.encode(permissions, forKey: .permissions)
		//			// try container.encode(appPermissions, forKey: .appPermissions)
		//
		//			try container.encode(screenshots, forKey: .screenshots)
		//		}

		public enum CodingKeys: String, CodingKey {
			case id = "bundleIdentifier"
			case name, subtitle, description
			case developer = "developerName"
			case versions, version, versionDate, date, versionDescription, downloadURL,
			     localizedDescription, iconURL, tintColor, size, category, beta
			case permissions, appPermissions
			case screenshots, screenshotURLs, bannerURL, headerURL
			case promotionalImageURL, featureGraphicURL, heroImageURL
			case marketplaceID
		}
		
		public var currentAppVersion: Version? {
			versions?.first
		}
		
		public var currentName: String {
			var name = name ?? "Unknown"
			// additional check for blank names
			if name.isEmpty { name = "Unknown" }
			
			if let id, id.hasSuffix("Beta") {
				name += " (BETA)"
			}
			
			return name
		}
		
		public var currentVersion: String? {
			currentAppVersion?.version ?? version
		}
		
		public var currentDownloadUrl: URL? {
			currentAppVersion?.downloadURL ?? downloadURL
		}
		
		public var currentDate: DateParsed? {
			currentAppVersion?.date ?? versionDate ?? date
		}
		
		public var currentDescription: String? {
			subtitle ?? localizedDescription
		}

		// Never treat screenshots as promotional header artwork.
		public var currentPromotionalArtworkURL: URL? {
			let candidates = [bannerURL, headerURL, promotionalImageURL, featureGraphicURL, heroImageURL].compactMap { $0 }
			return candidates.first { $0.scheme?.lowercased() == "https" && $0.host != nil }
		}

		// Consolidate the two supported manifest screenshot formats for
		// the game storefront and the existing app detail gallery.
		public var currentScreenshotURLs: [URL] {
			let candidates = (screenshotURLs ?? [])
				+ (screenshots?.iPhone ?? [])
				+ (screenshots?.iPad ?? [])
			var seen = Set<URL>()
			return candidates.filter { url in
				guard let scheme = url.scheme?.lowercased(),
					["http", "https"].contains(scheme) else { return false }
				return seen.insert(url).inserted
			}
		}
		
		// "UNIQUE" hahaha
		public var currentUniqueId: String {
			"\(id ?? uuid.uuidString).\(downloadURL?.absoluteString ?? uuid.uuidString)"
		}

		public struct Version: Decodable, Hashable, Identifiable, Comparable, Sendable {
			public var id: String { version + (build ?? "") }
			public var version: String
			public var build: String?
			public var date: DateParsed?
			public var localizedDescription: String?
			public var downloadURL: URL?
			public var size: UInt?
			public var minOSVersion: OSVersion?

			public init(from decoder: any Decoder) throws {
				let container = try decoder.container(keyedBy: CodingKeys.self)
				self.version = try container.decode(String.self, forKey: .version)
				self.build = try container.decodeIfPresent(
					String.self,
					forKey: .build
				)
				self.date = try? container.decodeIfPresent(
					DateParsed.self,
					forKey: .date
				)
				self.localizedDescription =
					try container.decodeIfPresent(
						String.self,
						forKey: .localizedDescription
					)
				self.downloadURL = try container.decodeIfPresent(
					URL.self,
					forKey: .downloadURL
				)
				self.size =
					(try? container.decodeIfPresent(UInt.self, forKey: .size))
						?? (try? container.decodeIfPresent(String.self, forKey: .size))
						.flatMap { UInt($0) }
				self.minOSVersion = try? container.decodeIfPresent(
					OSVersion.self,
					forKey: .minOSVersion
				)
			}

			static public func < (lhs: Self, rhs: Self) -> Bool {
				// compare id
				lhs.id < rhs.id
			}

			public enum CodingKeys: String, CodingKey {
				case version
				case build = "buildVersion"
				case date, localizedDescription, downloadURL, size, minOSVersion
			}
		}
	}
}

// MARK: - News

extension ASRepository {
	public struct News: Sendable, Decodable, Hashable, Identifiable {
		public var id: String
		public var title: String
		public var caption: String
		public var tintColor: Color?
		public var imageURL: URL?
		public var url: URL?
		public var appID: App.ID?
		public var date: DateParsed?
		public var notify: Bool

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			self.id = try container.decode(String.self, forKey: .id)
			self.title = try container.decode(String.self, forKey: .title)
			self.caption = try container.decode(String.self, forKey: .caption)
			self.tintColor = try container.decodeIfPresent(
				Color.self,
				forKey: .tintColor
			)
			self.imageURL = try container.decodeIfPresent(URL.self, forKey: .imageURL)
			self.url = try container.decodeIfPresent(URL.self, forKey: .url)
			self.appID = try container.decodeIfPresent(App.ID.self, forKey: .appID)
			self.date = try container.decodeIfPresent(DateParsed.self, forKey: .date)
			self.notify =
				try container.decodeIfPresent(Bool.self, forKey: .notify) ?? false
		}

		public enum CodingKeys: String, CodingKey {
			case id = "identifier"
			case title, caption, tintColor, imageURL, url, appID, date, notify
		}
	}
}

extension ASRepository {
	public struct Permission: Decodable, Hashable, Sendable {
		public var type: String
		public var usageDescription: String
	}
}

extension ASRepository {
	public struct AppPermissions: Decodable, Hashable, Sendable {
		public var entitlements: [Entitlement]?
		public var privacy: [Privacy]?

		public struct Entitlement: Decodable, Hashable, Sendable {
			public var name: String

			public init(from decoder: any Decoder) throws {
				let container = try decoder.singleValueContainer()
				self.name = try container.decode(String.self)
			}
		}

		public struct Privacy: Decodable, Hashable, Sendable {
			public var name: String
			public var usageDescription: String
		}

		public struct PrivacyDictionary: Decodable, Hashable, Sendable {
			private var _permissions: [String: String]
			
			public var privacyArray: [Privacy] {
				_permissions.map { Privacy(name: $0.key, usageDescription: $0.value) }
			}
			
			public init(from decoder: any Decoder) throws {
				let container = try decoder.singleValueContainer()
				self._permissions = try container.decode([String: String].self)
			}
		}

		public init(from decoder: any Decoder) throws {
			let container = try decoder.container(keyedBy: CodingKeys.self)
			self.entitlements = try? container.decodeIfPresent(
				[Entitlement].self,
				forKey: .entitlements
			)
			// some people are silly and are using empty dictionaries instead of empty arrays so lets ignore decoding errors
			self.privacy = try? container.decodeIfPresent(
				[Privacy].self,
				forKey: .privacy
			)
			// lets not ignore the silly people
			if self.privacy == nil {
				if let privacyDict = try? container.decodeIfPresent(
					PrivacyDictionary.self,
					forKey: .privacy
				) {
					self.privacy = privacyDict.privacyArray
				}
			}
		}

		public enum CodingKeys: String, CodingKey {
			case entitlements
			case privacy
		}
	}
}

extension ASRepository {
	public struct UserInfo: Decodable, Hashable, Sendable {
		public var patreonAccessToken: String?
	}
}

// MARK: - DateParsed

// everyone keeps using different formats for dates, even altstore

// taken from meret
public struct DateParsed: Codable, Equatable, Hashable, Comparable, Sendable {
	public let date: Date
	public let rawDate: RawDate
	
	public enum RawDate: Decodable, Hashable, Sendable {
		case number(Double)
		case string(String)
	}
	
	// ISO8601 formatters (more accurate for machine-generated dates)
	private static let isoFormatters: [ISO8601DateFormatter] = [
		{
			let formatter = ISO8601DateFormatter()
			formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
			return formatter
		}(),
		{
			let formatter = ISO8601DateFormatter()
			formatter.formatOptions = [.withInternetDateTime]
			return formatter
		}()
	]
	
	// legacy formatters
	private static let formatters: [DateFormatter] = {
		let locale = Locale(identifier: "en_US_POSIX")
		let tz = TimeZone(secondsFromGMT: 0)
		
		return [
			"yyyy-MM-dd'T'HH:mm:ss.SSSZ",
			"yyyy-MM-dd'T'HH:mm:ssZ",
			"yyyy-MM-dd'T'HH:mm:ss",
			"yyyy-MM-dd'T'HH:mm",            // AltStudio
			"yyyy-MM-dd",
			"EEE, dd MMM yyyy HH:mm:ss zzz", // RFC1123
			"EEE MMM dd HH:mm:ss Z yyyy",    // Twitter
			"yyyy-MM-dd HH:mm:ss",
		].map {
			let formatter = DateFormatter()
			formatter.dateFormat = $0
			formatter.locale = locale
			formatter.timeZone = tz
			return formatter
		}
	}()
	
	public init(from decoder: Decoder) throws {
		let container = try decoder.singleValueContainer()
		
		// prevent nil
		if container.decodeNil() {
			throw DecodingError.valueNotFound(
				Date.self,
				.init(
					codingPath: decoder.codingPath,
					debugDescription: "Found nil for date. Mark the date optional."
				)
			)
		}
		
		// timestamp (e.g., 1699999999.0)
		if let timestamp = try? container.decode(Double.self) {
			self.date = Date(timeIntervalSince1970: timestamp)
			self.rawDate = .number(timestamp)
			return
		}
		
		// string formats
		let dateString = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines)
		self.rawDate = .string(dateString)

		// Large repositories can contain tens of thousands of date-only values.
		// Sending every "yyyy-MM-dd" string through multiple ISO8601Formatter /
		// DateFormatter attempts dominates cold repository decoding. Parse that
		// fixed-width form directly before touching any formatter.
		if dateString.utf8.count == 10 {
			let bytes = Array(dateString.utf8)
			if bytes.count == 10,
			   bytes[4] == 45,
			   bytes[7] == 45,
			   let year = Int(String(decoding: bytes[0..<4], as: UTF8.self)),
			   let month = Int(String(decoding: bytes[5..<7], as: UTF8.self)),
			   let day = Int(String(decoding: bytes[8..<10], as: UTF8.self)) {
				var components = DateComponents()
				components.calendar = Calendar(identifier: .gregorian)
				components.timeZone = TimeZone(secondsFromGMT: 0)
				components.year = year
				components.month = month
				components.day = day
				if let date = components.date {
					self.date = date
					return
				}
			}
		}

		// Numeric timestamp strings are also cheap to recognize and should not
		// fall through the formatter chain.
		if let timestamp = Double(dateString),
		   dateString.allSatisfy({ $0.isNumber || $0 == "." }) {
			self.date = Date(timeIntervalSince1970: timestamp)
			return
		}
		
		// ISO8601 formatters
		for formatter in Self.isoFormatters {
			if let date = formatter.date(from: dateString) {
				self.date = date
				return
			}
		}
		
		// legacy formatters
		for formatter in Self.formatters {
			if let date = formatter.date(from: dateString) {
				self.date = date
				return
			}
		}
		
		throw DecodingError.dataCorruptedError(
			in: container,
			debugDescription: "Failed to decode date from: \(dateString)"
		)
	}
	
	public func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(date)
	}
	
	public static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.date == rhs.date
	}
	
	public static func < (lhs: Self, rhs: Self) -> Bool {
		lhs.date < rhs.date
	}
}


public struct OSVersion: Decodable, Hashable, CustomStringConvertible, Sendable {
	public var description: String {
		return "\(majorVersion).\(minorVersion).\(patchVersion)"
	}

	public var majorVersion: UInt
	public var minorVersion: UInt
	public var patchVersion: UInt

	public init(from decoder: any Decoder) throws {
		let container = try decoder.singleValueContainer()
		let versionString = try container.decode(String.self)

		let parts = versionString.split(
			separator: ".",
			omittingEmptySubsequences: false
		)

		let components = parts.compactMap { UInt($0) }

		guard (1...3).contains(parts.count),
			  components.count == parts.count,
			  parts.allSatisfy({
				  !$0.isEmpty && $0.utf8.allSatisfy {
					  (48...57).contains($0)
				  }
			  }),
			  let major = components.first,
			  major > 0 else {
			throw DecodingError.dataCorruptedError(
				in: container,
				debugDescription: "Invalid minimum OS version"
			)
		}

		self.majorVersion = major
		self.minorVersion = components.count > 1 ? components[1] : 0
		self.patchVersion = components.count > 2 ? components[2] : 0
	}
}
