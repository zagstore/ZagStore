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
        print("PASS: device names, artwork classes, size variants and unknown fallback")
    }
}
