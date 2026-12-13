// The order of the keychain steps that copy the Home Assistant token to an item only Daylit can read, kept
// away from the Security framework so it can be tested with a fake keychain. The app's TokenStore implements
// `TokenKeychain` with SecItem calls and /usr/bin/security. The token is never logged.
import Foundation

/// One keychain item for the token's service, by its attributes only (never the secret).
public struct TokenItem: Equatable, Sendable {
    public let account: String
    /// Made by Daylit (carries its marker): readable in-process, trusts only Daylit.
    public let ours: Bool
    public init(account: String, ours: Bool) { self.account = account; self.ours = ours }
}

public protocol TokenKeychain {
    /// Every item for `service`, attributes only (never asks, never reads the secret).
    func items(service: String) -> [TokenItem]
    /// Daylit's own item, read in-process.
    func readOwn(service: String, account: String) -> String?
    /// An old item that trusts /usr/bin/security, read through that tool.
    func readLegacy(service: String, account: String) -> String?
    /// Adds an item only Daylit can read, with the marker.
    func addOwn(service: String, account: String, token: String) -> Bool
}

public enum TokenItems {
    /// The account of the copy Daylit makes of an old item (the two cannot share service and account).
    public static let temporarySuffix = ".daylit"

    /// The account an old Daylit, and the Terminal command in the README, give the item.
    public static let account = "homeassistant"

    /// The items Daylit may read: its own (with the marker) and the old ones with its account. The service is the config's
    /// `tokenName`, so it can match an item another program made; an item with another account is never touched. An old item
    /// is only ever read, never changed or deleted: the account name does not prove Daylit made it, the marker does.
    public static func daylits(_ items: [TokenItem]) -> [TokenItem] { items.filter { $0.ours || $0.account == account } }

    /// The item to use when more than one exists: Daylit's own first.
    public static func pick(_ items: [TokenItem]) -> TokenItem? { items.first(where: \.ours) ?? items.first }

    /// The account the copy of `old` gets.
    public static func copyAccount(of old: TokenItem) -> String { old.account + temporarySuffix }

    public enum Copied: Equatable {
        /// An item only Daylit can read now holds the token; the old item is untouched.
        case copied
        /// Nothing changed: the old item stays and holds the token it held.
        case failed(String)
    }

    /// Copies the token of `old` (an item that trusts /usr/bin/security) into an item only Daylit can read. The old item is
    /// left exactly as it was: it may not be Daylit's to delete.
    public static func copy(_ old: TokenItem, token: String, service: String, in kc: TokenKeychain) -> Copied {
        kc.addOwn(service: service, account: copyAccount(of: old), token: token) ? .copied : .failed("could not add the app-only item")
    }
}

/// What this launch has learned about the token's items: the copy away from /usr/bin/security is tried once per
/// launch per service, and a token read from an old item that could not be copied is kept for the session, so a
/// failure does not run /usr/bin/security (and maybe ask) on every read.
public struct TokenReads: Sendable {
    private var tried: Set<String> = []
    private var session: [String: String] = [:]

    public init() {}

    public static let movedLine = "token: copied to an app-only keychain item (the old item is left in place)"

    public mutating func read(service: String, in kc: TokenKeychain, log: (String) -> Void) -> String? {
        if let t = session[service] { return t }
        let all = TokenItems.daylits(kc.items(service: service))
        guard var item = TokenItems.pick(all) else { return nil }
        let hasOwn = item.ours
        if item.ours {
            if let token = kc.readOwn(service: service, account: item.account) { return token }
            // Ours can't be read: fall back to an old item beside it, if there is one.
            guard let old = all.first(where: { !$0.ours }) else { return nil }
            item = old
        }
        guard !tried.contains(service) else { return nil }   // this launch already tried and could not read it
        tried.insert(service)
        guard let token = kc.readLegacy(service: service, account: item.account) else {
            log("token: could not read the keychain item; paste the token again in Settings → Home Assistant or restart Daylit")
            return nil
        }
        if hasOwn { session[service] = token; return token }   // ours exists but would not read: no second copy
        switch TokenItems.copy(item, token: token, service: service, in: kc) {
        case .copied: log(Self.movedLine)
        case .failed(let why):
            log("token: \(why), so it stays in the old keychain item for now; trying again at the next start")
            session[service] = token
        }
        return token
    }

    /// A token was saved: forget what this launch knew, so the next read uses the keychain again.
    public mutating func saved(service: String) {
        session[service] = nil; tried.remove(service)
    }
}
