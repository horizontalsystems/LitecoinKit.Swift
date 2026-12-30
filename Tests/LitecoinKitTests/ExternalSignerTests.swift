import BitcoinCore
import Foundation
import HdWalletKit
import HsCryptoKit
@testable import LitecoinKit
import XCTest

final class ExternalSignerTests: XCTestCase {
    private static let words = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about".components(separatedBy: " ")
    private static let purposes: [Purpose] = [.bip44, .bip49, .bip84, .bip86]

    // m/purpose'/2'/0'/0/0 of the mnemonic above. There is none for bip86: no independent Litecoin vector is known for it,
    // so that purpose is only compared with the seed path.
    private static let firstAddresses: [Purpose: String] = [
        .bip44: "LUWPbpM43E2p7ZSh8cyTBEkvpHmr3cB8Ez",
        .bip49: "M7wtsL7wSHDBJVMWWhtQfTMSYYkyooAAXM",
        .bip84: "ltc1qjmxnz78nmc8nq77wuxh25n2es7rzm5c2rkk4wh",
    ]

    private let networkType = Kit.NetworkType.mainNet
    private var walletIds = [String]()

    override func tearDownWithError() throws {
        let directory = try DirectoryHelper.directoryURL(for: "LitecoinKit")
        let fileNames = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []

        for fileName in fileNames where walletIds.contains(where: { fileName.hasPrefix($0) }) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName))
        }
    }

    private func seed() throws -> Data {
        try XCTUnwrap(Mnemonic.seed(mnemonic: Self.words))
    }

    private func wallet(purpose: Purpose) throws -> HDWallet {
        let network = networkType.network
        return try HDWallet(seed: seed(), coinType: network.coinType, xPrivKey: network.xPrivKey, purpose: purpose)
    }

    private func newWalletId() -> String {
        let walletId = "external-signer-tests-\(UUID().uuidString)"
        walletIds.append(walletId)
        return walletId
    }

    private func storage(walletId: String, purpose: Purpose) throws -> GrdbStorage {
        let fileName = Kit.databaseFileName(walletId: walletId, networkType: networkType, purpose: purpose, syncMode: .api)
        return try GrdbStorage(databaseFilePath: DirectoryHelper.directoryURL(for: "LitecoinKit").appendingPathComponent(fileName).path)
    }

    @available(*, deprecated)
    private func seedKit(walletId: String, purpose: Purpose) throws -> Kit {
        try Kit(seed: seed(), purpose: purpose, walletId: walletId, hasher: nil, networkType: networkType, logger: nil)
    }

    private func sourcedKit(walletId: String, purpose: Purpose, signer: ITransactionInputSigner?) throws -> Kit {
        try Kit(publicKeySource: PublicKeySource(wallet: wallet(purpose: purpose)), inputSigner: signer, purpose: purpose, walletId: walletId, hasher: nil, networkType: networkType, logger: nil)
    }

    private func keys(walletId: String, purpose: Purpose) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: storage(walletId: walletId, purpose: purpose).publicKeys().map { ($0.path, $0.raw) })
    }

    /// Stores a spendable output of `value` paid to the first receive address, as a synced transaction would be.
    private func fund(walletId: String, purpose: Purpose, publicKey: PublicKey, value: Int) throws {
        let address = try Kit.firstAddress(accountPublicKey: wallet(purpose: purpose).privateKey(account: 0).publicKey(), purpose: purpose, networkType: networkType)
        let output = Output(
            withValue: value, index: 0, lockingScript: address.lockingScript,
            type: purpose.scriptType, lockingScriptPayload: address.lockingScriptPayload, publicKey: publicKey
        )

        let header = Transaction(version: 2, lockTime: 0, timestamp: 1_700_000_000)
        header.isMine = true
        header.isOutgoing = true // spendable without a confirming block
        header.status = .relayed

        let transaction = FullTransaction(header: header, inputs: [], outputs: [output])
        try storage(walletId: walletId, purpose: purpose).add(transaction: transaction)
    }

    private func sendParameters() throws -> SendParameters {
        let recipient = try Kit.firstAddress(seed: Data(repeating: 1, count: 64), purpose: .bip84, networkType: networkType)
        return SendParameters(address: recipient.stringValue, value: 60000, feeRate: 10, sortType: .bip69, rbfEnabled: true)
    }

    /// In a synchronous function the compiler picks the synchronous, deprecated variant.
    @available(*, deprecated)
    private func signedSynchronously(by kit: Kit) throws -> Data {
        try TransactionSerializer.serialize(transaction: kit.signedTransaction(params: sendParameters()))
    }

    func testFirstAddressFromAccountPublicKeyMatchesSeed() throws {
        for purpose in Self.purposes {
            let accountPublicKey = try wallet(purpose: purpose).privateKey(account: 0).publicKey()

            let fromSeed = try Kit.firstAddress(seed: seed(), purpose: purpose, networkType: networkType).stringValue
            let fromPublicKey = try Kit.firstAddress(accountPublicKey: accountPublicKey, purpose: purpose, networkType: networkType).stringValue

            XCTAssertEqual(fromPublicKey, fromSeed, "\(purpose)")

            // a key that is not account-level would give an address of another path
            let masterPublicKey = try wallet(purpose: purpose).masterKey.publicKey()
            XCTAssertThrowsError(try Kit.firstAddress(accountPublicKey: masterPublicKey, purpose: purpose, networkType: networkType)) { error in
                XCTAssertEqual(error as? BitcoinCore.PublicKeySourceError, .invalidAccountPublicKey(account: 0), "\(purpose)")
            }
            if let expected = Self.firstAddresses[purpose] {
                XCTAssertEqual(fromPublicKey, expected, "\(purpose)")
            }
        }
    }

    @available(*, deprecated)
    func testKitFromPublicKeySourceDerivesTheKeysAndAddressesOfTheSeedKit() throws {
        for purpose in Self.purposes {
            let seedWalletId = newWalletId()
            let sourcedWalletId = newWalletId()

            let seedKit = try seedKit(walletId: seedWalletId, purpose: purpose)
            let sourcedKit = try sourcedKit(walletId: sourcedWalletId, purpose: purpose, signer: nil)

            XCTAssertEqual(sourcedKit.receiveAddress(), seedKit.receiveAddress(), "\(purpose)")
            if let expected = Self.firstAddresses[purpose] {
                XCTAssertEqual(sourcedKit.receiveAddress(), expected, "\(purpose)")
            }
            XCTAssertTrue(sourcedKit.watchAccount, "\(purpose)")

            // every stored key: the receive and change chains of account 0
            let seedKeys = try keys(walletId: seedWalletId, purpose: purpose)
            let sourcedKeys = try keys(walletId: sourcedWalletId, purpose: purpose)

            XCTAssertEqual(seedKeys.count, 40, "\(purpose)")
            XCTAssertEqual(sourcedKeys, seedKeys, "\(purpose)")
        }
    }

    @available(*, deprecated)
    func testExternalSignerOpensTheSeedKitDatabaseAndSignsTheSameTransaction() async throws {
        for purpose in Self.purposes {
            let walletId = newWalletId()
            let funded = 100_000

            // the wallet as it exists today: created from the seed, with a spendable output
            var seedKit: Kit? = try seedKit(walletId: walletId, purpose: purpose)
            let receivePublicKey = try XCTUnwrap(seedKit).receivePublicKey()
            seedKit = nil

            try fund(walletId: walletId, purpose: purpose, publicKey: receivePublicKey, value: funded)

            seedKit = try self.seedKit(walletId: walletId, purpose: purpose)
            XCTAssertEqual(seedKit?.balance.spendable, funded, "\(purpose)")
            let expected = try signedSynchronously(by: XCTUnwrap(seedKit))
            // account 0 is used now, so the seed kit has derived the next receive key and the keys of account 1
            let keysOfSeedKit = try keys(walletId: walletId, purpose: purpose)
            XCTAssertEqual(keysOfSeedKit.count, 81, "\(purpose)")
            seedKit = nil

            // the same wallet id without the seed: same database, same keys, same balance
            let signer = try KeyBackedSigner(wallet: wallet(purpose: purpose))
            let sourcedKit = try sourcedKit(walletId: walletId, purpose: purpose, signer: signer)

            XCTAssertFalse(sourcedKit.watchAccount, "\(purpose)")
            XCTAssertEqual(sourcedKit.balance.spendable, funded, "\(purpose)")
            XCTAssertEqual(try keys(walletId: walletId, purpose: purpose), keysOfSeedKit, "\(purpose)")

            let signed = try await sourcedKit.signedTransaction(params: sendParameters())
            XCTAssertEqual(TransactionSerializer.serialize(transaction: signed).hs.hex, expected.hs.hex, "\(purpose)")

            let requests = signer.requests
            XCTAssertEqual(requests.count, 1, "\(purpose)")
            XCTAssertEqual(requests.first?.publicKey, receivePublicKey.raw, "\(purpose)")
            XCTAssertEqual(requests.first.map { [$0.account, $0.index] }, [0, 0], "\(purpose)")
            XCTAssertEqual(requests.first?.external, true, "\(purpose)")
            XCTAssertEqual(requests.first?.scheme, purpose == .bip86 ? .schnorrTaprootKeyPath : .ecdsa, "\(purpose)")

            // the synchronous methods cannot wait for an external signer
            XCTAssertThrowsError(try signedSynchronously(by: sourcedKit)) { error in
                XCTAssertEqual(error as? BitcoinCore.SendError, .asyncSignerRequired, "\(purpose)")
            }

            // An account-level public key with the same signer signs the same transaction. It is a wallet of its own:
            // an account-level kit must not share the database of a multi-account one.
            let accountWalletId = newWalletId()
            let accountPublicKey = try wallet(purpose: purpose).privateKey(account: 0).publicKey()
            let newAccountKit = {
                try Kit(extendedKey: .public(key: accountPublicKey), inputSigner: signer, purpose: purpose, walletId: accountWalletId, hasher: nil, networkType: self.networkType, logger: nil)
            }

            _ = try newAccountKit() // derives and stores the keys
            try fund(walletId: accountWalletId, purpose: purpose, publicKey: receivePublicKey, value: funded)

            let accountKit = try newAccountKit()
            XCTAssertEqual(accountKit.balance.spendable, funded, "\(purpose)")
            let signedByAccountKit = try await accountKit.signedTransaction(params: sendParameters())
            XCTAssertEqual(TransactionSerializer.serialize(transaction: signedByAccountKit).hs.hex, expected.hs.hex, "\(purpose)")
        }
    }
}

private final class PublicKeySource: IHDPublicKeySource, @unchecked Sendable {
    private let wallet: HDWallet

    init(wallet: HDWallet) {
        self.wallet = wallet
    }

    func accountPublicKey(account: Int) -> HDPublicKey? {
        try? wallet.privateKey(account: account).publicKey()
    }

    func requestAccountPublicKey(account _: Int) {}
}

/// What the app's signer does: finds the private key by the position in the request and signs the digest.
private final class KeyBackedSigner: ITransactionInputSigner, @unchecked Sendable {
    private let wallet: HDWallet
    private let lock = NSLock()
    private var _requests = [InputSigningRequest]()

    init(wallet: HDWallet) {
        self.wallet = wallet
    }

    var requests: [InputSigningRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    private func record(_ requests: [InputSigningRequest]) {
        lock.lock()
        defer { lock.unlock() }
        _requests = requests
    }

    func sign(_ requests: [InputSigningRequest]) async throws -> [Data] {
        record(requests)

        return try requests.map { request in
            let privateKey = try wallet.privateKey(account: request.account, index: request.index, chain: request.external ? .external : .internal).raw

            switch request.scheme {
            case .ecdsa: return try Crypto.sign(data: request.digest, privateKey: privateKey, compact: true)
            case .schnorrTaprootKeyPath: return try SchnorrHelper.sign(data: request.digest, privateKey: privateKey, publicKey: request.publicKey)
            }
        }
    }
}
