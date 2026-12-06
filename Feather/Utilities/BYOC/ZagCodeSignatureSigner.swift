import Foundation

/// The certificate that signed an executable: its code signature's CMS blob,
/// the certificate named by the first SignerInfo (issuer and serial number).
/// Used by the BYOC certificate handoff to require that an imported p12 is
/// exactly the identity that signed the running Zag Store
/// (docs/BYOC-CERTIFICATE-HANDOFF-SPEC.md §9.1). Anything unexpected is nil.
enum ZagCodeSignatureSigner {
	static func certificate(ofExecutable url: URL) -> Data? {
		guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
			  let cms = signatureBlob(in: data) else { return nil }
		return signer(inCMS: cms)
	}

	// MARK: Mach-O

	private static let signatureSlot: UInt32 = 0x10000
	private static let superBlobMagic: UInt32 = 0xFADE0CC0
	private static let wrapperMagic: UInt32 = 0xFADE0B01

	static func signatureBlob(in data: Data) -> Data? {
		guard let magic = data.be32(0) else { return nil }
		if magic == 0xCAFEBABE || magic == 0xCAFEBABF {
			guard let count = data.be32(4), count > 0, count <= 32 else { return nil }
			let wide = magic == 0xCAFEBABF
			let entry = wide ? 32 : 20
			for index in 0..<Int(count) {
				let at = 8 + index * entry
				guard let type = data.be32(at) else { return nil }
				guard type == currentCPUType else { continue }
				let offset = wide ? data.be64(at + 8).flatMap(Int.init(exactly:)) : data.be32(at + 8).map(Int.init)
				let size = wide ? data.be64(at + 16).flatMap(Int.init(exactly:)) : data.be32(at + 12).map(Int.init)
				guard let offset, let size, offset >= 0, size > 0, offset <= data.count - size else { return nil }
				return signatureBlob(inThin: data.subdata(in: offset..<offset + size))
			}
			return nil
		}
		return signatureBlob(inThin: data)
	}

	private static var currentCPUType: UInt32 {
		#if arch(arm64)
		return 0x0100000C
		#else
		return 0x01000007
		#endif
	}

	private static func signatureBlob(inThin data: Data) -> Data? {
		// 64-bit little-endian Mach-O only (every supported iOS device).
		guard data.le32(0) == 0xFEEDFACF, let count = data.le32(16), let size = data.le32(20),
			  32 + Int(size) <= data.count else { return nil }
		var at = 32
		for _ in 0..<count {
			guard let command = data.le32(at), let length = data.le32(at + 4), length >= 8,
				  at + Int(length) <= 32 + Int(size) else { return nil }
			if command == 0x1D, length >= 16, let offset = data.le32(at + 8), let blobSize = data.le32(at + 12) {
				let start = Int(offset), end = Int(offset) + Int(blobSize)
				guard end <= data.count, blobSize >= 12 else { return nil }
				return wrapper(inSuperBlob: data.subdata(in: start..<end))
			}
			at += Int(length)
		}
		return nil
	}

	private static func wrapper(inSuperBlob blob: Data) -> Data? {
		guard blob.be32(0) == superBlobMagic, let length = blob.be32(4), Int(length) <= blob.count,
			  let count = blob.be32(8), count <= 64 else { return nil }
		for index in 0..<Int(count) {
			guard let type = blob.be32(12 + index * 8), let offset = blob.be32(16 + index * 8) else { return nil }
			guard type == signatureSlot else { continue }
			let start = Int(offset)
			guard blob.be32(start) == wrapperMagic, let size = blob.be32(start + 4),
				  size > 8, start + Int(size) <= Int(length) else { return nil }
			return blob.subdata(in: start + 8..<start + Int(size))
		}
		return nil
	}

	// MARK: CMS (DER)

	/// The DER certificate whose issuer and serial number match the first
	/// SignerInfo of a CMS SignedData.
	static func signer(inCMS cms: Data) -> Data? {
		let der = DER(cms)
		guard let content = der.element(at: 0), content.tag == 0x30,
			  let oid = der.element(at: content.contentStart), oid.tag == 0x06,
			  der.bytes(oid) == Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02]),
			  let explicit = der.element(at: oid.end), explicit.tag == 0xA0,
			  let signedData = der.element(at: explicit.contentStart), signedData.tag == 0x30 else { return nil }
		var certificates: [DER.Element] = []
		var signerInfos: DER.Element?
		for child in der.children(of: signedData) {
			switch child.tag {
			case 0xA0: certificates = der.children(of: child).filter { $0.tag == 0x30 }
			case 0x31: signerInfos = child
			default: continue
			}
		}
		guard let signerInfos, let first = der.children(of: signerInfos).first, first.tag == 0x30 else { return nil }
		let fields = der.children(of: first)
		guard fields.count >= 2, fields[1].tag == 0x30 else { return nil }  // issuerAndSerialNumber only
		let sid = der.children(of: fields[1])
		guard sid.count == 2, sid[0].tag == 0x30, sid[1].tag == 0x02 else { return nil }
		let issuer = der.bytes(sid[0]), serial = der.bytes(sid[1])
		for certificate in certificates {
			guard let tbs = der.children(of: certificate).first, tbs.tag == 0x30 else { continue }
			var parts = der.children(of: tbs)
			if parts.first?.tag == 0xA0 { parts.removeFirst() }
			// serialNumber, signature, issuer
			guard parts.count >= 3, parts[0].tag == 0x02, parts[2].tag == 0x30 else { continue }
			if der.bytes(parts[0]) == serial, der.bytes(parts[2]) == issuer { return der.bytes(certificate) }
		}
		return nil
	}

	/// DER, plus the BER indefinite lengths codesign writes for CMS containers.
	struct DER {
		struct Element { let tag: UInt8; let start: Int; let contentStart: Int; let contentEnd: Int; let end: Int }
		let data: Data
		init(_ data: Data) { self.data = Data(data) }

		func element(at offset: Int, depth: Int = 0) -> Element? {
			guard depth < 32, offset >= 0, offset + 2 <= data.count else { return nil }
			let tag = data[offset]
			guard tag & 0x1F != 0x1F else { return nil }  // no high tag numbers in CMS
			var length = Int(data[offset + 1]), header = 2
			if length == 0x80 {
				// Indefinite: constructed only, children up to an end-of-contents 00 00.
				guard tag & 0x20 != 0 else { return nil }
				var at = offset + 2
				while true {
					guard at + 2 <= data.count else { return nil }
					if data[at] == 0, data[at + 1] == 0 {
						return Element(tag: tag, start: offset, contentStart: offset + 2, contentEnd: at, end: at + 2)
					}
					guard let child = element(at: at, depth: depth + 1) else { return nil }
					at = child.end
				}
			}
			if length & 0x80 != 0 {
				let octets = length & 0x7F
				guard (1...4).contains(octets), offset + 2 + octets <= data.count else { return nil }
				length = 0
				for index in 0..<octets { length = length << 8 | Int(data[offset + 2 + index]) }
				header += octets
			}
			let end = offset + header + length
			guard end <= data.count else { return nil }
			return Element(tag: tag, start: offset, contentStart: offset + header, contentEnd: end, end: end)
		}

		func children(of parent: Element) -> [Element] {
			var result: [Element] = [], at = parent.contentStart
			while at < parent.contentEnd, let child = element(at: at), child.end <= parent.contentEnd {
				result.append(child)
				at = child.end
			}
			return at == parent.contentEnd ? result : []
		}

		func bytes(_ element: Element) -> Data { data.subdata(in: element.start..<element.end) }
	}
}

private extension Data {
	func be32(_ at: Int) -> UInt32? {
		guard at >= 0, at + 4 <= count else { return nil }
		return self[startIndex + at..<startIndex + at + 4].reduce(0) { $0 << 8 | UInt32($1) }
	}
	func be64(_ at: Int) -> UInt64? {
		guard at >= 0, at + 8 <= count else { return nil }
		return self[startIndex + at..<startIndex + at + 8].reduce(0) { $0 << 8 | UInt64($1) }
	}
	func le32(_ at: Int) -> UInt32? { be32(at)?.byteSwapped }
}
