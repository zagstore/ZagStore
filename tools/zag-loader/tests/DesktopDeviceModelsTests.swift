import Foundation

@main
enum DesktopDeviceModelsTests {
    static func main() {
        let lookup = DesktopDeviceModels.model
        precondition(lookup("iPad6,4").name == "iPad Pro 9.7-inch")
        precondition(lookup("iPad6,4").face == .tabletHome)
        precondition(lookup("iPad6,3") == lookup("iPad6,4"))
        precondition(lookup("iPad14,1").face == .tabletPortrait)
        precondition(lookup("iPad14,1").height < lookup("iPad17,1").height)
        precondition(lookup("iPad17,2").face == .tabletLandscape)
        precondition(lookup("iPad17,3").width > lookup("iPad17,1").width)
        precondition(lookup("iPad13,16").face == .tabletPortrait)
        precondition(lookup("iPad13,18").face == .tabletLandscape)
        precondition(lookup("iPhone10,4").name == "iPhone 8")
        precondition(lookup("iPhone10,4").face == .homeButton)
        precondition(lookup("iPhone13,4").face == .notch)
        precondition(lookup("iPhone16,2").face == .island)
        precondition(lookup("iPhone17,5").face == .notch)
        precondition(lookup("iPhone18,5").face == .notch)
        precondition(lookup("iPhone19,7").face == .compactIsland)
        precondition(lookup("iPhone19,4").face == .foldable)
        precondition(lookup("iPad99,9").name == "iPad99,9")
        precondition(lookup("iPad99,9").face == .neutral)
        precondition(lookup(nil).name == "Device")
        precondition(lookup("AppleTV5,3").name == "Apple TV HD")
        precondition(lookup("AppleTV5,3").face == .tvHD)
        precondition(lookup("AppleTV6,2").face == .tv4KFirst)
        precondition(lookup("AppleTV11,1").face == .tv4KSecond)
        precondition(lookup("AppleTV14,1").face == .tv4KThird)
        precondition(lookup("AppleTV18,1").face == .tv4KFourth)
        precondition(lookup("AppleTV3,1") == lookup("AppleTV3,2"))
        precondition(lookup("AppleTV99,9").face == .tvUnknown)
        let legacy = DesktopLegacySetupPolicy.supportsIOS16Setup
        for version in ["16.4", "16.7.6", "16.7.12"] {
            precondition(legacy(version, true))
            precondition(!legacy(version, false))
        }
        for version in [nil, "", "15.7", "16", "16.3.1", "17.0", "26.0", "16.x", "16.7.fake", "16..7"] as [String?] {
            precondition(!legacy(version, true))
        }
        print("PASS: device names, artwork classes, size variants, unknown fallback and legacy setup guidance")
    }
}
