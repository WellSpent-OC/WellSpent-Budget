import Foundation
import WellSpentPlans

/// Flags that turn experimental or in-progress features on and off.
///
/// Unreleased features are off by default in every build, so unfinished work
/// never shows up by accident. A flag is turned on one of three ways, in this
/// order: a process environment variable (tests and `make run`), a stored
/// default, or the build's own Info.plist list (`WellSpentFeatures`), which is
/// how a TestFlight build carries extensions on for its testers.
///
/// Purchases is stricter: a release build reads only the list (PlanBuying).
public struct FeatureFlags: Sendable, Equatable {
    /// The environment variable to control App Extensions in staging.
    nonisolated public static let extensionsVariable = "WELLSPENT_FEATURE_EXTENSIONS"

    /// The environment variable to control WarTable in staging.
    nonisolated public static let warTableVariable = "WELLSPENT_FEATURE_WARTABLE"

    /// The environment variable to control Properties in staging.
    nonisolated public static let propertiesVariable = "WELLSPENT_FEATURE_PROPERTIES"

    #if DEBUG
    /// Test builds only: `WELLSPENT_FEATURE_PRICELABS=1` offers PriceLabs with
    /// no mock. A release build is compiled without it and reads only its own
    /// list (PROP-57), and the release check fails the build if this name is
    /// in the app.
    nonisolated public static let priceLabsVariable = "WELLSPENT_FEATURE_PRICELABS"

    /// Test builds only: the stored default for PriceLabs.
    public static let priceLabsDefaultsKey = "feature.pricelabs"
    #endif

    /// The environment variable to control the Linux native GTK shell.
    nonisolated public static let nativeShellVariable = "WELLSPENT_FEATURE_NATIVE"

    /// The user defaults key for App Extensions.
    public static let extensionsDefaultsKey = "feature.extensions"

    /// The user defaults key for WarTable.
    public static let warTableDefaultsKey = "feature.wartable"

    /// The user defaults key for Properties.
    public static let propertiesDefaultsKey = "feature.properties"

    /// The user defaults key for the Linux native GTK shell.
    public static let nativeShellDefaultsKey = "feature.native"

    /// The Info.plist key: the flags a build carries on, as one string of
    /// names separated by commas, such as "extensions,properties". The build
    /// scripts write it from WELLSPENT_FEATURES. Missing or empty is none.
    public static let bundleFeaturesKey = BuildFeatures.infoPlistKey

    /// The names in the Info.plist list, one per flag.
    public static let extensionsBundleName = "extensions"
    public static let warTableBundleName = "wartable"
    public static let propertiesBundleName = "properties"
    public static let priceLabsBundleName = "pricelabs"
    public static let purchasesBundleName = PlanBuying.bundleName
    public static let nativeShellBundleName = "native"

    /// The extensions still being planned, each behind its own flag, off by
    /// default. Its name is the flag's name in a build's list; its variable
    /// is WELLSPENT_FEATURE_ and the name in capitals, and its stored default
    /// "feature." and the name. The catalog lists one only while its flag is
    /// on (ops#456).
    public static let plannedExtensionNames = ["settle", "debt", "business", "tasks"]

    /// Whether App Extensions, including the activity rail and catalog, are on.
    public let areExtensionsEnabled: Bool

    /// Whether WarTable is on. If extensions are off, WarTable is always off.
    public let isWarTableEnabled: Bool

    /// Whether Properties is on. If extensions are off, Properties is always off.
    public let isPropertiesEnabled: Bool

    /// Whether Properties offers PriceLabs: Connect, Reconnect, the PriceLabs
    /// line and Market. Off whenever Properties is off.
    public let isPriceLabsEnabled: Bool

    /// The planned extensions whose flag is on, by name. Empty whenever
    /// extensions are off.
    public let plannedExtensions: Set<String>

    /// Whether the app sells plans. Off, Choose a plan says "Coming soon".
    public let isPurchasingEnabled: Bool

    /// Whether Linux runs the native GTK shell (sidebar and budget page) in
    /// place of the SwiftCrossUI one. Linux only; other platforms ignore it.
    public let isNativeShellEnabled: Bool

    public init(
        areExtensionsEnabled: Bool = false,
        isWarTableEnabled: Bool = false,
        isPropertiesEnabled: Bool = false,
        isPriceLabsEnabled: Bool = false,
        plannedExtensions: Set<String> = [],
        isPurchasingEnabled: Bool = false,
        isNativeShellEnabled: Bool = false
    ) {
        self.areExtensionsEnabled = areExtensionsEnabled
        self.isWarTableEnabled = areExtensionsEnabled && isWarTableEnabled
        self.isPropertiesEnabled = areExtensionsEnabled && isPropertiesEnabled
        self.isPriceLabsEnabled = areExtensionsEnabled && isPropertiesEnabled && isPriceLabsEnabled
        self.plannedExtensions = areExtensionsEnabled ? plannedExtensions : []
        self.isPurchasingEnabled = isPurchasingEnabled
        self.isNativeShellEnabled = isNativeShellEnabled
    }

    /// The flags a build carries on, read from its Info.plist. A bare
    /// executable (`swift run`) has none.
    public static func bundleFeatures(in bundle: Bundle = .main) -> Set<String> {
        BuildFeatures.list(in: bundle)
    }

    /// Parses the Info.plist value: names separated by commas, spaces and case
    /// ignored. Anything but a string is none.
    public static func bundleFeatures(from value: Any?) -> Set<String> {
        BuildFeatures.parse(value)
    }

    /// Resolves the flags for a build environment.
    ///
    /// Unreleased features are off by default across both live and staging so
    /// in-development features are never shipped or shown by accident. Each
    /// flag is read in this order, and the first source that speaks wins: the
    /// process environment variable, the stored default, then the build's own
    /// Info.plist list. The environment is read for its name only, so a live
    /// TestFlight build can carry extensions on for testers while an App
    /// Store build of the same code, built without the list, has none.
    public static func resolve(
        for environment: AppEnvironment,
        defaults: UserDefaults? = nil,
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        bundleFeatures: Set<String> = bundleFeatures()
    ) -> FeatureFlags {
        func flag(_ variable: String, _ defaultsKey: String, _ bundleName: String) -> Bool {
            if let envText = processEnvironment[variable] { return isTruthy(envText) }
            if let stored = defaults?.object(forKey: defaultsKey) as? Bool { return stored }
            return bundleFeatures.contains(bundleName)
        }
        /// PriceLabs, like purchases, can't be turned on in a release build by a
        /// variable or a stored setting: there only the build's list speaks.
        func priceLabs() -> Bool {
            #if DEBUG
            return flag(priceLabsVariable, priceLabsDefaultsKey, priceLabsBundleName)
            #else
            return bundleFeatures.contains(priceLabsBundleName)
            #endif
        }
        return FeatureFlags(
            areExtensionsEnabled: flag(extensionsVariable, extensionsDefaultsKey, extensionsBundleName),
            isWarTableEnabled: flag(warTableVariable, warTableDefaultsKey, warTableBundleName),
            isPropertiesEnabled: flag(propertiesVariable, propertiesDefaultsKey, propertiesBundleName),
            isPriceLabsEnabled: priceLabs(),
            plannedExtensions: Set(plannedExtensionNames.filter {
                flag("WELLSPENT_FEATURE_\($0.uppercased())", "feature.\($0)", $0)
            }),
            isPurchasingEnabled: PlanBuying.isOpen(processEnvironment: processEnvironment, defaults: defaults,
                                                   bundleFeatures: bundleFeatures),
            isNativeShellEnabled: flag(nativeShellVariable, nativeShellDefaultsKey, nativeShellBundleName)
        )
    }

    /// Checks whether a configuration text means true or false.
    public static func isTruthy(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "1" || trimmed == "true" || trimmed == "yes" || trimmed == "on"
    }
}
