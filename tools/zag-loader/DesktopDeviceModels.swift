import Foundation

/// Presentation metadata only. Device eligibility and identity always come
/// from the native trusted-device status, never this catalog.
/// Identifier references: https://ipsw.dev/product/iPad and /product/iPhone.
enum DesktopDeviceModels {
    enum Face: Equatable {
        case homeButton, notch, island, compactIsland, foldable, tabletHome, tabletPortrait, tabletLandscape, neutral
        case tvLegacySilver, tvLegacyBlack, tvHD, tv4KFirst, tv4KSecond, tv4KThird, tv4KFourth, tvUnknown
    }
    struct Model: Equatable {
        let name: String
        let face: Face
        let width: Double
        let height: Double
    }
    private static let models: [String: Model] = {
        var result: [String: Model] = [:]
        func add(_ ids: String, _ name: String, _ face: Face, _ width: Double, _ height: Double) {
            for id in ids.split(separator: " ").map(String.init) {
                precondition(result[id] == nil, "Duplicate device identifier: \(id)")
                result[id] = Model(name: name, face: face, width: width, height: height)
            }
        }
        func pad(_ ids: String, _ name: String, _ face: Face, _ width: Double = 36, _ height: Double = 49) {
            add(ids, name, face, width, height)
        }
        func phone(_ ids: String, _ name: String, _ face: Face, _ width: Double = 27, _ height: Double = 49) {
            add(ids, name, face, width, height)
        }
        // Chassis and original remote style are presentation metadata only.
        // A matching model identifier never authorizes installation.
        add("AppleTV1,1", "Apple TV (1st generation)", .tvLegacySilver, 30, 17)
        add("AppleTV2,1", "Apple TV (2nd generation)", .tvLegacyBlack, 27, 22)
        add("AppleTV3,1 AppleTV3,2", "Apple TV (3rd generation)", .tvLegacyBlack, 27, 22)
        add("AppleTV5,3", "Apple TV HD", .tvHD, 28, 24)
        add("AppleTV6,2", "Apple TV 4K (1st generation)", .tv4KFirst, 28, 26)
        add("AppleTV11,1", "Apple TV 4K (2nd generation)", .tv4KSecond, 28, 26)
        add("AppleTV14,1", "Apple TV 4K (3rd generation)", .tv4KThird, 26, 23)
        add("AppleTV18,1", "Apple TV 4K (4th generation)", .tv4KFourth, 26, 23)
        pad("iPad1,1", "iPad (1st generation)", .tabletHome)
        pad("iPad2,1 iPad2,2 iPad2,3 iPad2,4", "iPad 2", .tabletHome)
        pad("iPad3,1 iPad3,2 iPad3,3", "iPad (3rd generation)", .tabletHome)
        pad("iPad3,4 iPad3,5 iPad3,6", "iPad (4th generation)", .tabletHome)
        pad("iPad6,11 iPad6,12", "iPad (5th generation)", .tabletHome)
        pad("iPad7,5 iPad7,6", "iPad (6th generation)", .tabletHome)
        pad("iPad7,11 iPad7,12", "iPad (7th generation)", .tabletHome, 36, 50)
        pad("iPad11,6 iPad11,7", "iPad (8th generation)", .tabletHome, 36, 50)
        pad("iPad12,1 iPad12,2", "iPad (9th generation)", .tabletHome, 36, 50)
        pad("iPad13,18 iPad13,19", "iPad (10th generation)", .tabletLandscape)
        pad("iPad15,7 iPad15,8", "iPad (A16)", .tabletLandscape)
        pad("iPad2,5 iPad2,6 iPad2,7", "iPad mini (1st generation)", .tabletHome, 29, 40)
        pad("iPad4,4 iPad4,5 iPad4,6", "iPad mini 2", .tabletHome, 29, 40)
        pad("iPad4,7 iPad4,8 iPad4,9", "iPad mini 3", .tabletHome, 29, 40)
        pad("iPad5,1 iPad5,2", "iPad mini 4", .tabletHome, 29, 40)
        pad("iPad11,1 iPad11,2", "iPad mini (5th generation)", .tabletHome, 29, 40)
        pad("iPad14,1 iPad14,2", "iPad mini (6th generation)", .tabletPortrait, 28, 40)
        pad("iPad16,1 iPad16,2", "iPad mini (A17 Pro)", .tabletPortrait, 28, 40)
        pad("iPad4,1 iPad4,2 iPad4,3", "iPad Air (1st generation)", .tabletHome)
        pad("iPad5,3 iPad5,4", "iPad Air 2", .tabletHome)
        pad("iPad11,3 iPad11,4", "iPad Air (3rd generation)", .tabletHome, 36, 50)
        pad("iPad13,1 iPad13,2", "iPad Air (4th generation)", .tabletPortrait)
        pad("iPad13,16 iPad13,17", "iPad Air (5th generation)", .tabletPortrait)
        pad("iPad14,8 iPad14,9", "iPad Air 11-inch (M2)", .tabletLandscape)
        pad("iPad14,10 iPad14,11", "iPad Air 13-inch (M2)", .tabletLandscape, 40, 53)
        pad("iPad15,3 iPad15,4", "iPad Air 11-inch (M3)", .tabletLandscape)
        pad("iPad15,5 iPad15,6", "iPad Air 13-inch (M3)", .tabletLandscape, 40, 53)
        pad("iPad16,8 iPad16,9", "iPad Air 11-inch (M4)", .tabletLandscape)
        pad("iPad16,10 iPad16,11", "iPad Air 13-inch (M4)", .tabletLandscape, 40, 53)
        pad("iPad6,3 iPad6,4", "iPad Pro 9.7-inch", .tabletHome)
        pad("iPad6,7 iPad6,8", "iPad Pro 12.9-inch (1st generation)", .tabletHome, 40, 53)
        pad("iPad7,3 iPad7,4", "iPad Pro 10.5-inch", .tabletHome, 36, 50)
        pad("iPad7,1 iPad7,2", "iPad Pro 12.9-inch (2nd generation)", .tabletHome, 40, 53)
        pad("iPad8,1 iPad8,2 iPad8,3 iPad8,4", "iPad Pro 11-inch (1st generation)", .tabletPortrait)
        pad("iPad8,5 iPad8,6 iPad8,7 iPad8,8", "iPad Pro 12.9-inch (3rd generation)", .tabletPortrait, 40, 53)
        pad("iPad8,9 iPad8,10", "iPad Pro 11-inch (2nd generation)", .tabletPortrait)
        pad("iPad8,11 iPad8,12", "iPad Pro 12.9-inch (4th generation)", .tabletPortrait, 40, 53)
        pad("iPad13,4 iPad13,5 iPad13,6 iPad13,7", "iPad Pro 11-inch (3rd generation)", .tabletPortrait)
        pad("iPad13,8 iPad13,9 iPad13,10 iPad13,11", "iPad Pro 12.9-inch (5th generation)", .tabletPortrait, 40, 53)
        pad("iPad14,3 iPad14,4", "iPad Pro 11-inch (4th generation)", .tabletPortrait)
        pad("iPad14,5 iPad14,6", "iPad Pro 12.9-inch (6th generation)", .tabletPortrait, 40, 53)
        pad("iPad16,3 iPad16,4", "iPad Pro 11-inch (M4)", .tabletLandscape)
        pad("iPad16,5 iPad16,6", "iPad Pro 13-inch (M4)", .tabletLandscape, 40, 53)
        pad("iPad17,1 iPad17,2", "iPad Pro 11-inch (M5)", .tabletLandscape)
        pad("iPad17,3 iPad17,4", "iPad Pro 13-inch (M5)", .tabletLandscape, 40, 53)
        phone("iPhone1,1", "iPhone", .homeButton, 25, 43)
        phone("iPhone1,2", "iPhone 3G", .homeButton, 25, 43)
        phone("iPhone2,1", "iPhone 3GS", .homeButton, 25, 43)
        phone("iPhone3,1 iPhone3,2 iPhone3,3", "iPhone 4", .homeButton, 25, 43)
        phone("iPhone4,1", "iPhone 4S", .homeButton, 25, 43)
        phone("iPhone5,1 iPhone5,2", "iPhone 5", .homeButton, 25, 45)
        phone("iPhone5,3 iPhone5,4", "iPhone 5c", .homeButton, 25, 45)
        phone("iPhone6,1 iPhone6,2", "iPhone 5s", .homeButton, 25, 45)
        phone("iPhone7,2", "iPhone 6", .homeButton)
        phone("iPhone7,1", "iPhone 6 Plus", .homeButton, 29, 53)
        phone("iPhone8,1", "iPhone 6s", .homeButton)
        phone("iPhone8,2", "iPhone 6s Plus", .homeButton, 29, 53)
        phone("iPhone8,4", "iPhone SE (1st generation)", .homeButton, 25, 45)
        phone("iPhone9,1 iPhone9,3", "iPhone 7", .homeButton)
        phone("iPhone9,2 iPhone9,4", "iPhone 7 Plus", .homeButton, 29, 53)
        phone("iPhone10,1 iPhone10,4", "iPhone 8", .homeButton)
        phone("iPhone10,2 iPhone10,5", "iPhone 8 Plus", .homeButton, 29, 53)
        phone("iPhone10,3 iPhone10,6", "iPhone X", .notch)
        phone("iPhone11,2", "iPhone XS", .notch)
        phone("iPhone11,4 iPhone11,6", "iPhone XS Max", .notch, 29, 53)
        phone("iPhone11,8", "iPhone XR", .notch)
        phone("iPhone12,1", "iPhone 11", .notch)
        phone("iPhone12,3", "iPhone 11 Pro", .notch)
        phone("iPhone12,5", "iPhone 11 Pro Max", .notch, 29, 53)
        phone("iPhone12,8", "iPhone SE (2nd generation)", .homeButton)
        phone("iPhone13,1", "iPhone 12 mini", .notch, 24, 44)
        phone("iPhone13,2", "iPhone 12", .notch)
        phone("iPhone13,3", "iPhone 12 Pro", .notch)
        phone("iPhone13,4", "iPhone 12 Pro Max", .notch, 29, 53)
        phone("iPhone14,4", "iPhone 13 mini", .notch, 24, 44)
        phone("iPhone14,5", "iPhone 13", .notch)
        phone("iPhone14,2", "iPhone 13 Pro", .notch)
        phone("iPhone14,3", "iPhone 13 Pro Max", .notch, 29, 53)
        phone("iPhone14,6", "iPhone SE (3rd generation)", .homeButton)
        phone("iPhone14,7", "iPhone 14", .notch)
        phone("iPhone14,8", "iPhone 14 Plus", .notch, 29, 53)
        phone("iPhone15,2", "iPhone 14 Pro", .island)
        phone("iPhone15,3", "iPhone 14 Pro Max", .island, 29, 53)
        phone("iPhone15,4", "iPhone 15", .island)
        phone("iPhone15,5", "iPhone 15 Plus", .island, 29, 53)
        phone("iPhone16,1", "iPhone 15 Pro", .island)
        phone("iPhone16,2", "iPhone 15 Pro Max", .island, 29, 53)
        phone("iPhone17,1", "iPhone 16 Pro", .island)
        phone("iPhone17,2", "iPhone 16 Pro Max", .island, 29, 53)
        phone("iPhone17,3", "iPhone 16", .island)
        phone("iPhone17,4", "iPhone 16 Plus", .island, 29, 53)
        phone("iPhone17,5", "iPhone 16e", .notch)
        phone("iPhone18,1", "iPhone 17 Pro", .island)
        phone("iPhone18,2", "iPhone 17 Pro Max", .island, 29, 53)
        phone("iPhone18,3", "iPhone 17", .island)
        phone("iPhone18,4", "iPhone Air", .island, 28, 51)
        phone("iPhone18,5", "iPhone 17e", .notch)
        phone("iPhone19,2", "iPhone 18 Pro", .compactIsland)
        phone("iPhone19,3 iPhone19,7", "iPhone 18 Pro Max", .compactIsland, 29, 53)
        phone("iPhone19,4", "iPhone Duo", .foldable, 38, 53)
        return result
    }()
    static func model(_ identifier: String?) -> Model {
        guard let identifier else { return Model(name: "Device", face: .neutral, width: 27, height: 49) }
        if identifier.hasPrefix("AppleTV"), models[identifier] == nil {
            return Model(name: identifier, face: .tvUnknown, width: 28, height: 24)
        }
        return models[identifier] ?? Model(name: identifier, face: .neutral,
            width: identifier.hasPrefix("iPad") ? 36 : 27, height: 49)
    }
}

/// UI guidance only. Installation eligibility remains bound to signed release
/// metadata and the authenticated native device session.
enum DesktopLegacySetupPolicy {
    static func supportsIOS16Setup(version: String?, trusted: Bool) -> Bool {
        guard trusted, let version else { return false }
        let fields = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count), fields.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let major = Int(fields[0]), let minor = Int(fields[1]) else { return false }
        return major == 16 && minor >= 4
    }
}
