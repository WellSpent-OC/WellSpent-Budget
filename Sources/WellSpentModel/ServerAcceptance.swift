import WellSpentCrypto

extension RecordType {
    /// What a server stores. Every type an app knows, plus the loan and the home, which the
    /// server takes first: an old app sets an unknown type aside and keeps it,
    /// but a server refuses one, so the server must learn a type before any
    /// app writes it. They join `known` when the apps can store it.
    public var isAcceptedByServer: Bool { isKnown || self == .loan || self == .home }
}

extension RecordType {
    /// What a server says when someone else tries to replace a record's owner.
    public var keepsOwnerRefusal: String {
        switch self {
        case .loan: "a loan keeps the owner it was made with"
        case .home: "a home keeps the owner it was made with"
        default: "a repeat keeps the owner it was made with"
        }
    }
}

/// Just the owner a record carries inside it, which a repeat, a loan and a home all do.
public struct OwnerClaim: Decodable {
    public var createdBy: UserID?
}
