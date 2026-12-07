import UIKit

@main
struct ZagOrientationPolicyTests {
	static func main() {
		var failures = 0
		func check(_ idiom: UIUserInterfaceIdiom, _ w: CGFloat, _ h: CGFloat, _ expected: UIInterfaceOrientationMask, _ name: String) {
			let mask = ZagOrientationPolicy.supportedOrientations(idiom: idiom, screenSize: CGSize(width: w, height: h))
			let ok = mask == expected
			failures += ok ? 0 : 1
			print((ok ? "PASS: " : "FAIL: ") + name)
		}
		check(.phone, 375, 667, .portrait, "iPhone SE stays portrait")
		check(.phone, 402, 874, .portrait, "iPhone 17 Pro stays portrait")
		check(.phone, 440, 956, .portrait, "iPhone 17 Pro Max stays portrait")
		check(.phone, 956, 440, .portrait, "landscape-reported bounds of an ordinary iPhone stay portrait")
		check(.phone, 430, 932, .portrait, "iPhone Duo outer display (1290 x 2796) stays portrait")
		check(.phone, 760, 920, .allButUpsideDown, "near-square foldable inner display may rotate")
		check(.phone, 920, 760, .allButUpsideDown, "the same display in landscape keeps rotation")
		check(.phone, 0, 0, .portrait, "unknown display is portrait")
		check(.pad, 834, 1194, .all, "iPad keeps every orientation")
		check(.pad, 0, 0, .all, "iPad without a scene keeps every orientation")
		print(failures == 0 ? "SUCCESS: orientation policy checks passed" : "FAILED: orientation policy")
		exit(failures == 0 ? 0 : 1)
	}
}
