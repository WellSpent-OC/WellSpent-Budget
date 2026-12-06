import Foundation
import WellSpentExtensions

/// An item displayed in the Extensions Catalog.
public struct ExtensionCatalogItem: Identifiable, Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case available = "Available"
        case comingSoon = "Coming later"
        case idea = "Idea"
    }

    public let id: String
    public let name: String
    public let summary: String
    public let pricing: String
    public let status: Status
    public let platforms: [String]
    public let isInstalled: Bool

    public init(
        id: String,
        name: String,
        summary: String,
        pricing: String,
        status: Status,
        platforms: [String],
        isInstalled: Bool
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.pricing = pricing
        self.status = status
        self.platforms = platforms
        self.isInstalled = isInstalled
    }
}

/// Catalog of extensions available or planned for WellSpent. Every extension
/// is behind its own flag, off by default, and the catalog lists only those
/// whose flag is on (ops#456).
public enum ExtensionCatalog {
    /// The Properties card's words (ops#449).
    public static let propertiesSummary = "For rental houses: bookings from PriceLabs or an Airbnb earnings file, "
        + "income into the budget, and each house's page with its runway."
    public static let propertiesPricing = "Free for 1 property. More properties come with a paid plan."

    public static func items(
        platform: String = "linux",
        isWarTableEnabled: Bool = true,
        isPropertiesEnabled: Bool = true,
        plannedExtensions: Set<String> = []
    ) -> [ExtensionCatalogItem] {
        var items: [ExtensionCatalogItem] = []
        if isWarTableEnabled {
            items.append(
                ExtensionCatalogItem(
                    id: "wellspent.wartable",
                    name: "WarTable",
                    summary: "AI agent chat and workroom: connect agents, collaborate in rooms, and review tasks.",
                    pricing: "Free, MIT license",
                    status: .available,
                    platforms: ["linux", "macos", "ios"],
                    isInstalled: true
                )
            )
        }
        if isPropertiesEnabled {
            items.append(
                ExtensionCatalogItem(
                    id: "wellspent.properties",
                    name: "Properties",
                    summary: propertiesSummary,
                    pricing: propertiesPricing,
                    status: .available,
                    platforms: ["macos", "ios", "linux"],
                    isInstalled: false
                )
            )
        }
        items.append(contentsOf: planned.filter { plannedExtensions.contains($0.flag) }.map(\.item))
        return items
    }

    /// The planned extensions, each with the name of its flag.
    private static let planned: [(flag: String, item: ExtensionCatalogItem)] = [
        ("settle", ExtensionCatalogItem(
            id: "wellspent.settle",
            name: "Settle",
            summary: "Match logged spending with bank lines as they clear.",
            pricing: "Price to come",
            status: .comingSoon,
            platforms: ["macos", "ios", "linux"],
            isInstalled: false
        )),
        ("debt", ExtensionCatalogItem(
            id: "wellspent.debt",
            name: "Debt in one place",
            summary: "Every debt with its interest rate, monthly cost, and payoff order.",
            pricing: "Price to come",
            status: .comingSoon,
            platforms: ["macos", "ios", "linux"],
            isInstalled: false
        )),
        ("business", ExtensionCatalogItem(
            id: "wellspent.business",
            name: "Business tools",
            summary: "Invoicing and expense tracking for business owners.",
            pricing: "Idea",
            status: .idea,
            platforms: ["macos", "ios", "linux"],
            isInstalled: false
        )),
        ("tasks", ExtensionCatalogItem(
            id: "wellspent.tasks",
            name: "Tasks",
            summary: "To-dos tied to budget lines and recurring bills.",
            pricing: "Idea",
            status: .idea,
            platforms: ["macos", "ios", "linux"],
            isInstalled: false
        )),
    ]

    public static func items(platform: String = "linux", features: FeatureFlags) -> [ExtensionCatalogItem] {
        items(
            platform: platform,
            isWarTableEnabled: features.isWarTableEnabled,
            isPropertiesEnabled: features.isPropertiesEnabled,
            plannedExtensions: features.plannedExtensions
        )
    }
}
