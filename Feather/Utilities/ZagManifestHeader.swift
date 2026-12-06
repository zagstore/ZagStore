import Foundation

/// Reads a repository's top-level text fields (name, icon, subtitle) from the
/// start of its manifest, so featured repositories refresh their details
/// without downloading whole catalogues. Values such as `apps` are skipped
/// unparsed; a manifest cut off mid-way yields the fields read before the cut.
enum ZagManifestHeader {
	/// Enough for every manifest's details in practice: large manifests list
	/// them before `apps`, and ones listing `apps` first are small.
	static let byteLimit = 512 * 1024

	/// The first app's icon, read when `apps` is reached. A repository without
	/// its own icon shows this one, as `ASRepository.currentIconURL` does.
	static let firstAppIconKey = "apps.0.iconURL"

	static func fields(in bytes: [UInt8], keys: Set<String>) -> [String: String] {
		var fields: [String: String] = [:]
		var i = 0

		func skipWhitespace() {
			while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 }
		}
		// The end of the string starting at `i`, or nil when it is cut off.
		func stringEnd() -> Int? {
			var j = i + 1
			while j < bytes.count {
				if bytes[j] == 0x5C { j += 2; continue }
				if bytes[j] == 0x22 { return j + 1 }
				j += 1
			}
			return nil
		}
		func string(_ range: Range<Int>) -> String? {
			(try? JSONSerialization.jsonObject(with: Data(bytes[range]), options: .fragmentsAllowed)) as? String
		}

		skipWhitespace()
		guard i < bytes.count, bytes[i] == 0x7B else { return fields }
		i += 1
		while true {
			skipWhitespace()
			guard i < bytes.count, bytes[i] == 0x22, let keyEnd = stringEnd(), let key = string(i..<keyEnd) else { return fields }
			i = keyEnd
			skipWhitespace()
			guard i < bytes.count, bytes[i] == 0x3A else { return fields }
			i += 1
			skipWhitespace()
			guard i < bytes.count else { return fields }
			if bytes[i] == 0x22 {
				guard let valueEnd = stringEnd() else { return fields }
				if keys.contains(key) { fields[key] = string(i..<valueEnd) }
				i = valueEnd
			} else {
				if key == "apps", keys.contains(firstAppIconKey), bytes[i] == 0x5B {
					// Read the first app's top-level fields, then skip the array as usual.
					var j = i + 1
					while j < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[j]) { j += 1 }
					if j < bytes.count, bytes[j] == 0x7B,
					   let icon = Self.fields(in: Array(bytes[j...]), keys: ["iconURL"])["iconURL"] {
						fields[firstAppIconKey] = icon
					}
				}
				// Skip a number, literal, object or array without parsing it.
				var depth = 0
				while i < bytes.count {
					let byte = bytes[i]
					if byte == 0x22 {
						guard let end = stringEnd() else { return fields }
						i = end
						continue
					}
					if byte == 0x7B || byte == 0x5B {
						depth += 1
					} else if byte == 0x7D || byte == 0x5D {
						if depth == 0 { break }
						depth -= 1
					} else if byte == 0x2C && depth == 0 {
						break
					}
					i += 1
				}
			}
			if keys.isSubset(of: fields.keys) { return fields }
			skipWhitespace()
			guard i < bytes.count, bytes[i] == 0x2C else { return fields }
			i += 1
		}
	}
}
