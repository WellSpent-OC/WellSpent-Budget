// What the Mac's and the iPhone's UI tests share for an account made on
// another device: a connection to staging with no window. Each platform's
// project compiles this folder into its own UI test bundle.
import Foundation
import WellSpentAppCore
import WellSpentSync

/// Robin's other computer: a connection to the server, checked to be staging
/// before any password goes to it, as the app checks.
enum StagingDesktop {
    static func connect(at address: String) async throws -> ReadableHTTPTransport {
        guard let url = URL(string: address) else { throw UITestError("\(address) is not a server address") }
        if let why = AppEnvironment.staging.refusal(ofServerAt: url) { throw UITestError(why) }
        let desktop = ReadableHTTPTransport(baseURL: url)
        if let why = AppEnvironment.staging.refusal(ofServerSaying: try await desktop.health().environment) {
            throw UITestError(why)
        }
        return desktop
    }

    /// An account made on that other computer and left there with "Not now":
    /// signed up, its address not confirmed. Gives back the code staging
    /// mailed it, unused, for a test that looks for a later one.
    @discardableResult
    static func unconfirmedAccount(_ address: String, password: String, mailbox: StagingMailbox) async throws -> String {
        try await signUp(address, password: password, mailbox: mailbox).code
    }

    /// An account made on that other computer, its address confirmed with the
    /// code staging mailed it. Gives back that code, now used, for a test
    /// that looks for a later one. A test's device then signs in to it.
    @discardableResult
    static func confirmedAccount(_ address: String, password: String, mailbox: StagingMailbox) async throws -> String {
        let made = try await signUp(address, password: password, mailbox: mailbox)
        try await made.desktop.verifyEmail(code: made.code)
        return made.code
    }

    private static func signUp(_ address: String, password: String,
                               mailbox: StagingMailbox) async throws -> (desktop: ReadableHTTPTransport, code: String) {
        let desktop = try await connect(at: mailbox.server)
        _ = try await desktop.signUp(email: address, password: password, deviceLabel: "Robin's other computer")
        return (desktop, try await mailbox.code(for: address, timeout: 30))
    }
}
