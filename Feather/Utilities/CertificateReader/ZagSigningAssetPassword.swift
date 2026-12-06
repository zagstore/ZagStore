//
//  ZagSigningAssetPassword.swift
//  Zag Store
//

import Foundation

/// The password in a bundled signing asset's cert.txt. Text editors end a
/// file with a line break (and some begin it with a byte order mark); those
/// belong to the file, not the password, so exactly one trailing CRLF, LF or
/// CR and a leading UTF-8 BOM are removed. Nothing else is changed: spaces,
/// further line breaks and Unicode are kept as written.
enum ZagSigningAssetPassword {
	static func decode(_ data: Data) -> String? {
		var bytes = [UInt8](data)
		if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
		if bytes.last == 0x0A {
			bytes.removeLast()
			if bytes.last == 0x0D { bytes.removeLast() }
		} else if bytes.last == 0x0D {
			bytes.removeLast()
		}
		return String(bytes: bytes, encoding: .utf8)
	}
}
