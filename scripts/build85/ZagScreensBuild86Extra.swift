// Build 86 harness stand-in: the Store identity the information sheet reads.
import Foundation
enum ZagHostIdentity {
	static var teamIdentifier: String? { "A1B2C3D4E5" }   // harness sample only
	static var expirationDate: Date? { Date(timeIntervalSince1970: 1_830_000_000) }
}
