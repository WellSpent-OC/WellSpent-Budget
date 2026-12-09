import WellSpentCrypto

extension RecordType {
    /// What a server stores. Every type an app knows, plus the loan, which the
    /// server takes first: an old app sets an unknown type aside and keeps it,
    /// but a server refuses one, so the server must learn a type before any
    /// app writes it. The loan joins `known` when the apps can store it.
    public var isAcceptedByServer: Bool { isKnown || self == .loan }
}

/// Just the owner a record carries inside it, which a repeat and a loan both do.
public struct OwnerClaim: Decodable {
    public var createdBy: UserID?
}
