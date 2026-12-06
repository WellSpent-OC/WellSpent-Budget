import Foundation
import Testing
import WellSpentAppCore

/// Every extension is behind its own flag, off by default, and the catalog
/// lists only those whose flag is on (ops#456).
@Suite("Extension catalog")
struct ExtensionCatalogTests {
    private func ids(_ items: [ExtensionCatalogItem]) -> Set<String> { Set(items.map(\.id)) }

    @Test func everyFlagOnListsEveryExtension() {
        let items = ExtensionCatalog.items(platform: "linux", isWarTableEnabled: true, isPropertiesEnabled: true,
                                           plannedExtensions: Set(FeatureFlags.plannedExtensionNames))
        #expect(ids(items) == ["wellspent.wartable", "wellspent.properties", "wellspent.settle", "wellspent.debt",
                               "wellspent.business", "wellspent.tasks"])
        let warTable = items.first { $0.id == "wellspent.wartable" }
        #expect(warTable?.status == .available)
        #expect(warTable?.isInstalled == true)
        let properties = items.first { $0.id == "wellspent.properties" }
        #expect(properties?.status == .available)
        #expect(properties?.isInstalled == false)
    }

    @Test func everyFlagOffListsNothing() {
        #expect(ExtensionCatalog.items(platform: "linux", isWarTableEnabled: false, isPropertiesEnabled: false).isEmpty)
        #expect(ExtensionCatalog.items(platform: "linux", features: FeatureFlags()).isEmpty)
        // Extensions off turns every planned flag off with them.
        let off = FeatureFlags(areExtensionsEnabled: false, plannedExtensions: ["settle"])
        #expect(off.plannedExtensions.isEmpty)
    }

    @Test func eachExtensionFollowsOnlyItsOwnFlag() {
        let warTableOnly = ExtensionCatalog.items(platform: "linux", isWarTableEnabled: true, isPropertiesEnabled: false)
        #expect(ids(warTableOnly) == ["wellspent.wartable"])
        let propertiesOnly = ExtensionCatalog.items(platform: "linux", isWarTableEnabled: false, isPropertiesEnabled: true)
        #expect(ids(propertiesOnly) == ["wellspent.properties"])
        for name in FeatureFlags.plannedExtensionNames {
            let one = ExtensionCatalog.items(platform: "linux", isWarTableEnabled: false, isPropertiesEnabled: false,
                                             plannedExtensions: [name])
            #expect(one.count == 1, "only \(name) is listed")
        }
    }

    @Test func theFlagsReachTheCatalog() {
        let flags = FeatureFlags(areExtensionsEnabled: true, isWarTableEnabled: false, isPropertiesEnabled: true,
                                 plannedExtensions: ["tasks"])
        #expect(ids(ExtensionCatalog.items(platform: "linux", features: flags))
                == ["wellspent.properties", "wellspent.tasks"])
    }

    @Test func aPlannedFlagIsReadLikeTheOthers() throws {
        let fromVariable = FeatureFlags.resolve(for: .staging, defaults: nil,
                                                processEnvironment: ["WELLSPENT_FEATURE_EXTENSIONS": "1",
                                                                     "WELLSPENT_FEATURE_SETTLE": "1"],
                                                bundleFeatures: [])
        #expect(fromVariable.plannedExtensions == ["settle"])
        let fromList = FeatureFlags.resolve(for: .live, defaults: nil, processEnvironment: [:],
                                            bundleFeatures: ["extensions", "debt"])
        #expect(fromList.plannedExtensions == ["debt"])
        let none = FeatureFlags.resolve(for: .live, defaults: nil, processEnvironment: [:],
                                        bundleFeatures: ["extensions", "properties"])
        #expect(none.plannedExtensions.isEmpty)
    }

    // ops#449: the Properties card names no price and counts houses as the plans do.
    @Test func thePropertiesCardSaysWhatThePlansSay() {
        let properties = ExtensionCatalog.items(platform: "macos", isWarTableEnabled: false, isPropertiesEnabled: true)
            .first { $0.id == "wellspent.properties" }
        #expect(properties?.pricing == "Free for 1 property. More properties come with a paid plan.")
        #expect(properties?.summary == "For rental houses: bookings from PriceLabs or an Airbnb earnings file, "
                + "income into the budget, and each house's page with its runway.")
    }
}
