import XCTest
@testable import DaylitCore

/// A keychain in memory that records each step and can be told to fail one. It has no way to delete or change an item: Daylit
/// never needs to, and a step that tried would not compile.
final class FakeKeychain: TokenKeychain {
    struct Item { var account: String; var ours: Bool; var token: String }
    var store: [Item] = []
    var steps: [String] = []
    var failAdd = false, failLegacyRead = false, failOwnRead = false

    func items(service: String) -> [TokenItem] { store.map { TokenItem(account: $0.account, ours: $0.ours) } }
    func readOwn(service: String, account: String) -> String? {
        steps.append("readOwn \(account)"); if failOwnRead { return nil }; return store.first { $0.ours && $0.account == account }?.token
    }
    func readLegacy(service: String, account: String) -> String? {
        steps.append("readLegacy \(account)")
        return failLegacyRead ? nil : store.first { !$0.ours && $0.account == account }?.token
    }
    func addOwn(service: String, account: String, token: String) -> Bool {
        steps.append("addOwn \(account)")
        guard !failAdd, !store.contains(where: { $0.account == account }) else { return false }
        store.append(Item(account: account, ours: true, token: token)); return true
    }
}

final class TokenKeychainTests: XCTestCase {
    let s = "daylit-home-assistant"
    func legacy() -> FakeKeychain { let k = FakeKeychain(); k.store = [.init(account: "homeassistant", ours: false, token: "T")]; return k }
    // A tokenName in the config is the keychain service, so it can name a service another program uses.
    let foreign = FakeKeychain.Item(account: "someone@example.com", ours: false, token: "NOT-OURS")

    func testAnOldItemIsCopiedAndLeftExactlyAsItWas() {
        let k = legacy()
        XCTAssertEqual(TokenItems.copy(TokenItem(account: "homeassistant", ours: false), token: "T", service: s, in: k), .copied)
        XCTAssertEqual(k.steps, ["addOwn homeassistant.daylit"])
        XCTAssertEqual(k.store.count, 2)
        XCTAssertTrue(k.store.contains { !$0.ours && $0.account == "homeassistant" && $0.token == "T" }, "the original is untouched")
        XCTAssertTrue(k.store.contains { $0.ours && $0.account == "homeassistant.daylit" })
    }

    func testAFailedCopyLeavesTheOldItemAlone() {
        let k = legacy(); k.failAdd = true
        guard case .failed = TokenItems.copy(TokenItem(account: "homeassistant", ours: false), token: "T", service: s, in: k) else { return XCTFail() }
        XCTAssertEqual(k.store.count, 1); XCTAssertFalse(k.store[0].ours)
    }

    func testTheFirstReadCopiesOnceAndLaterReadsUseTheCopy() {
        let k = legacy()
        var r = TokenReads(), lines: [String] = []
        XCTAssertEqual(r.read(service: s, in: k) { lines.append($0) }, "T")
        XCTAssertEqual(lines, [TokenReads.movedLine])
        k.steps = []
        XCTAssertEqual(r.read(service: s, in: k) { lines.append($0) }, "T")
        XCTAssertEqual(k.steps, ["readOwn homeassistant.daylit"])
        XCTAssertTrue(k.store.contains { !$0.ours && $0.token == "T" }, "the old item is still there")
    }

    func testDaylitsOwnItemIsPickedWhenTwoExist() {
        XCTAssertEqual(TokenItems.pick([TokenItem(account: "a", ours: false), TokenItem(account: "a.daylit", ours: true)]),
                       TokenItem(account: "a.daylit", ours: true))
        XCTAssertEqual(TokenItems.pick([TokenItem(account: "a", ours: false)]), TokenItem(account: "a", ours: false))
        XCTAssertNil(TokenItems.pick([]))
    }

    func testAnOldItemBesideOursIsNotReadOrTouched() {
        let k = FakeKeychain()
        k.store = [.init(account: "homeassistant", ours: false, token: "OLD"), .init(account: "homeassistant.daylit", ours: true, token: "T")]
        var r = TokenReads()
        XCTAssertEqual(r.read(service: s, in: k) { _ in }, "T")
        XCTAssertEqual(k.store.count, 2)
        XCTAssertEqual(k.steps, ["readOwn homeassistant.daylit"])
    }

    func testAnOldItemBesideAnUnreadableOneOfOursStillGivesTheTokenWithoutAnotherCopy() {
        let k = FakeKeychain(); k.failOwnRead = true
        k.store = [.init(account: "homeassistant", ours: false, token: "T"), .init(account: "homeassistant.daylit", ours: true, token: "X")]
        var r = TokenReads()
        XCTAssertEqual(r.read(service: s, in: k) { _ in }, "T")
        XCTAssertFalse(k.steps.contains { $0.hasPrefix("addOwn") })
        XCTAssertEqual(k.store.count, 2)
    }

    func testAFailedCopyIsTriedOnceAndTheTokenIsKeptForTheSession() {
        let k = legacy(); k.failAdd = true
        var r = TokenReads(), lines: [String] = []
        XCTAssertEqual(r.read(service: s, in: k) { lines.append($0) }, "T")
        k.steps = []
        for _ in 0..<3 { XCTAssertEqual(r.read(service: s, in: k) { lines.append($0) }, "T") }
        XCTAssertEqual(k.steps, [], "no more keychain or /usr/bin/security calls this launch")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("old keychain item"))
    }

    func testARefusedOldReadIsNotRetriedThisLaunch() {
        let k = legacy(); k.failLegacyRead = true
        var r = TokenReads(), lines: [String] = []
        XCTAssertNil(r.read(service: s, in: k) { lines.append($0) })
        XCTAssertNil(r.read(service: s, in: k) { lines.append($0) })
        XCTAssertEqual(k.steps.filter { $0.hasPrefix("readLegacy") }.count, 1)
        XCTAssertEqual(lines.count, 1)
    }

    func testASavedTokenEndsWhatTheLaunchKnew() {
        let k = legacy(); k.failAdd = true
        var r = TokenReads()
        _ = r.read(service: s, in: k) { _ in }
        k.failAdd = false
        k.store.append(.init(account: "homeassistant.daylit", ours: true, token: "NEW"))
        r.saved(service: s)
        XCTAssertEqual(r.read(service: s, in: k) { _ in }, "NEW")
    }

    func testNoItemReadsNothing() {
        var r = TokenReads()
        XCTAssertNil(r.read(service: s, in: FakeKeychain()) { _ in })
    }

    func testAnItemOfAnotherProgramIsNeverReadOrCopied() {
        let k = FakeKeychain(); k.store = [foreign]
        var r = TokenReads()
        XCTAssertNil(r.read(service: s, in: k) { _ in })
        XCTAssertEqual(k.steps, [])
        XCTAssertEqual(k.store.count, 1)
    }

    func testOtherItemsAreLeftAloneBesideDaylitsOwn() {
        let k = FakeKeychain()
        k.store = [.init(account: "homeassistant.daylit", ours: true, token: "T"), foreign]
        var r = TokenReads()
        XCTAssertEqual(r.read(service: s, in: k) { _ in }, "T")
        XCTAssertEqual(k.store.count, 2)
    }

    func testOnlyDaylitsItemsCount() {
        let all = [TokenItem(account: "homeassistant", ours: false), TokenItem(account: "x", ours: true),
                   TokenItem(account: "someone@example.com", ours: false)]
        XCTAssertEqual(TokenItems.daylits(all).map(\.account), ["homeassistant", "x"])
        XCTAssertTrue(TokenItems.daylits([TokenItem(account: "other", ours: false)]).isEmpty)
    }
}
