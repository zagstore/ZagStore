// Simulator screen harness only: stand-ins for the runtime services the
// production workspace views call. Not part of any shipped build.
import Foundation

enum ZagRuntimeTextBridge {
	static func text(_ english: String, _ arguments: String...) -> String {
		var output = english
		for (index, value) in arguments.enumerated() { output = output.replacingOccurrences(of: "{\(index)}", with: value) }
		return output
	}
}
