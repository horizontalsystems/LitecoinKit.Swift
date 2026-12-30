import BitcoinCore
import Foundation
import HdWalletKit
import HsToolKit
import Scrypt

public class Kit: AbstractKit {
    private static let heightInterval = 2016 // Default block count in difficulty change circle
    private static let targetSpacing = Int(2.5 * 60) // Time to mining one block
    private static let maxTargetBits = 0x1E0F_FFFF // Initially and max. target difficulty for blocks

    public static let defaultScryptParams = (length: 32, N: UInt64(1024), r: UInt32(1), p: UInt32(1))
    static let defaultHasher: (Data) -> Data = { data in
        let pass = data.hs.bytes
        let bytes = try? Scrypt.scrypt(
            password: pass,
            salt: pass,
            length: defaultScryptParams.length,
            N: defaultScryptParams.N,
            r: defaultScryptParams.r,
            p: defaultScryptParams.p
        )
        return Data(bytes ?? [])
    }

    private static let name = "LitecoinKit"

    public enum NetworkType: String, CaseIterable {
        case mainNet, testNet

        var network: INetwork {
            switch self {
            case .mainNet:
                return MainNet()
            case .testNet:
                return TestNet()
            }
        }
    }

    public weak var delegate: BitcoinCoreDelegate? {
        didSet {
            bitcoinCore.delegate = delegate
        }
    }

    private init(extendedKey: HDExtendedKey?, watchAddressPublicKey: WatchAddressPublicKey?, publicKeySource: IHDPublicKeySource? = nil, inputSigner: ITransactionInputSigner? = nil, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, hasher: ((Data) -> Data)?, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        let network = networkType.network
        let logger = logger ?? Logger(minLogLevel: .verbose)
        let databaseFilePath = try DirectoryHelper.directoryURL(for: Kit.name).appendingPathComponent(Kit.databaseFileName(walletId: walletId, networkType: networkType, purpose: purpose, syncMode: syncMode)).path
        let storage = try GrdbStorage(databaseFilePath: databaseFilePath)
        let apiSyncStateManager = ApiSyncStateManager(storage: storage, restoreFromApi: network.syncableFromApi && syncMode != BitcoinCore.SyncMode.full)

        let apiTransactionProvider: IApiTransactionProvider
        let blockchairApi = BlockchairApi(chainId: network.blockchairChainId, logger: logger)
        let sendType = BitcoinCore.SendType.api(blockchairApi: blockchairApi)
        switch networkType {
        case .mainNet:
            let blockchairBlockHashFetcher = BlockchairBlockHashFetcher(blockchairApi: blockchairApi)

            apiTransactionProvider = BlockchairTransactionProvider(blockchairApi: blockchairApi, blockHashFetcher: blockchairBlockHashFetcher)

        case .testNet:
            apiTransactionProvider = BCoinApi(url: "", logger: logger)
        }

        let paymentAddressParser = PaymentAddressParser(validScheme: "litecoin", removeScheme: true)
        let difficultyEncoder = DifficultyEncoder()

        let blockValidatorSet = BlockValidatorSet()
        let hasher = hasher ?? Self.defaultHasher
        blockValidatorSet.add(blockValidator: ProofOfWorkValidator(hasher: hasher, difficultyEncoder: difficultyEncoder))

        let blockValidatorChain = BlockValidatorChain()
        let blockHelper = BlockValidatorHelper(storage: storage)

        let difficultyAdjustmentValidator = LegacyDifficultyAdjustmentValidator(
            encoder: difficultyEncoder,
            blockValidatorHelper: blockHelper,
            heightInterval: Kit.heightInterval,
            targetTimespan: Kit.heightInterval * Kit.targetSpacing,
            maxTargetBits: Kit.maxTargetBits
        )

        switch networkType {
        case .mainNet:
            blockValidatorChain.add(blockValidator: difficultyAdjustmentValidator)
            blockValidatorChain.add(blockValidator: BitsValidator())
        case .testNet:
            blockValidatorChain.add(blockValidator: difficultyAdjustmentValidator)
            blockValidatorChain.add(blockValidator: LegacyTestNetDifficultyValidator(blockHelper: blockHelper, heightInterval: Kit.heightInterval, targetSpacing: Kit.targetSpacing, maxTargetBits: Kit.maxTargetBits))
        }

        blockValidatorSet.add(blockValidator: blockValidatorChain)

        let bitcoinCore = try BitcoinCoreBuilder(logger: logger)
            .set(network: network)
            .set(apiTransactionProvider: apiTransactionProvider)
            .set(checkpoint: Checkpoint.resolveCheckpoint(network: network, syncMode: syncMode, storage: storage))
            .set(apiSyncStateManager: apiSyncStateManager)
            .set(extendedKey: extendedKey)
            .set(watchAddressPublicKey: watchAddressPublicKey)
            .set(publicKeySource: publicKeySource)
            .set(inputSigner: inputSigner)
            .set(paymentAddressParser: paymentAddressParser)
            .set(walletId: walletId)
            .set(confirmationsThreshold: confirmationsThreshold)
            .set(peerSize: 10)
            .set(syncMode: syncMode)
            .set(sendType: sendType)
            .set(storage: storage)
            .set(blockValidator: blockValidatorSet)
            .set(purpose: purpose)
            .build()

        super.init(bitcoinCore: bitcoinCore, network: network)

        let scriptConverter = ScriptConverter()
        let base58AddressConverter = Base58AddressConverter(addressVersion: network.pubKeyHash, addressScriptVersion: network.scriptHash)
        let bech32AddressConverter = SegWitBech32AddressConverter(prefix: network.bech32PrefixPattern, scriptConverter: scriptConverter)

        switch purpose {
        case .bip44:
            bitcoinCore.add(restoreKeyConverter: Bip44RestoreKeyConverter(addressConverter: base58AddressConverter))
        case .bip49:
            bitcoinCore.add(restoreKeyConverter: Bip49RestoreKeyConverter(addressConverter: base58AddressConverter))
        case .bip84:
            bitcoinCore.add(restoreKeyConverter: Bip84RestoreKeyConverter(addressConverter: bech32AddressConverter))
        case .bip86:
            bitcoinCore.add(restoreKeyConverter: Bip86RestoreKeyConverter(addressConverter: bech32AddressConverter))
        }
    }

    @available(*, deprecated, message: "Use init(publicKeySource:inputSigner:purpose:walletId:syncMode:hasher:networkType:confirmationsThreshold:logger:), which keeps the seed out of the kit.")
    public convenience init(seed: Data, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, hasher: ((Data) -> Data)?, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        let version: HDExtendedKeyVersion
        switch purpose {
        case .bip44: version = .Ltpv
        case .bip49: version = .Mtpv
        case .bip84: version = .zprv
        case .bip86: version = .xprv
        }
        let masterPrivateKey = HDPrivateKey(seed: seed, xPrivKey: version.rawValue)

        try self.init(
            extendedKey: .private(key: masterPrivateKey),
            purpose: purpose,
            walletId: walletId,
            syncMode: syncMode,
            hasher: hasher,
            networkType: networkType,
            confirmationsThreshold: confirmationsThreshold,
            logger: logger
        )
    }

    /// A wallet whose private keys stay outside the kit. `publicKeySource` supplies the account-level extended public keys
    /// (`m/purpose'/coin'/account'`, where `coin` is 2 on mainNet and 1 on testNet). The key of account 0 must be available already:
    /// without it the initializer throws `BitcoinCore.PublicKeySourceError.accountPublicKeyNotAvailable(account: 0)`. When the source
    /// learns the key of another account later, call `publicKeysUpdated()`.
    /// `inputSigner` signs the inputs of outgoing transactions; without it the kit is watch-only. With a signer, transactions are sent
    /// with the async methods; the synchronous ones throw `BitcoinCore.SendError.asyncSignerRequired`.
    /// The kit opens the same database as `init(seed:)` does for the same `walletId`, `purpose`, `networkType` and `syncMode`.
    public convenience init(publicKeySource: IHDPublicKeySource, inputSigner: ITransactionInputSigner?, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, hasher: ((Data) -> Data)?, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        let network = networkType.network

        try self.init(extendedKey: nil, watchAddressPublicKey: nil,
                      publicKeySource: publicKeySource,
                      inputSigner: inputSigner,
                      purpose: purpose,
                      walletId: walletId,
                      syncMode: syncMode,
                      hasher: hasher,
                      networkType: networkType,
                      confirmationsThreshold: confirmationsThreshold,
                      logger: logger)

        let scriptConverter = ScriptConverter()
        let bech32AddressConverter = SegWitBech32AddressConverter(prefix: network.bech32PrefixPattern, scriptConverter: scriptConverter)

        bitcoinCore.prepend(addressConverter: bech32AddressConverter)
    }

    /// Passing a private key is deprecated: use `init(publicKeySource:inputSigner:...)` in place of a master private key, and the
    /// account's public key together with `inputSigner` in place of an account private key.
    /// `inputSigner` signs the inputs of outgoing transactions of an account-level key and takes precedence over a private key.
    /// With a signer, transactions are sent with the async methods.
    public convenience init(extendedKey: HDExtendedKey, inputSigner: ITransactionInputSigner? = nil, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, hasher: ((Data) -> Data)?, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        let network = networkType.network

        try self.init(extendedKey: extendedKey, watchAddressPublicKey: nil,
                      inputSigner: inputSigner,
                      purpose: purpose,
                      walletId: walletId,
                      syncMode: syncMode,
                      hasher: hasher,
                      networkType: networkType,
                      confirmationsThreshold: confirmationsThreshold,
                      logger: logger)

        let scriptConverter = ScriptConverter()
        let bech32AddressConverter = SegWitBech32AddressConverter(prefix: network.bech32PrefixPattern, scriptConverter: scriptConverter)

        bitcoinCore.prepend(addressConverter: bech32AddressConverter)
    }

    public convenience init(watchAddress: String, purpose: Purpose, walletId: String, syncMode: BitcoinCore.SyncMode = .api, hasher: ((Data) -> Data)?, networkType: NetworkType = .mainNet, confirmationsThreshold: Int = 6, logger: Logger?) throws {
        let network = networkType.network
        let scriptConverter = ScriptConverter()
        let bech32AddressConverter = SegWitBech32AddressConverter(prefix: network.bech32PrefixPattern, scriptConverter: scriptConverter)
        let base58AddressConverter = Base58AddressConverter(addressVersion: network.pubKeyHash, addressScriptVersion: network.scriptHash)
        let parserChain = AddressConverterChain()
        parserChain.prepend(addressConverter: base58AddressConverter)
        parserChain.prepend(addressConverter: bech32AddressConverter)

        let address = try parserChain.convert(address: watchAddress)
        let publicKey = try WatchAddressPublicKey(data: address.lockingScriptPayload, scriptType: address.scriptType)

        try self.init(extendedKey: nil, watchAddressPublicKey: publicKey,
                      purpose: purpose,
                      walletId: walletId,
                      syncMode: syncMode,
                      hasher: hasher,
                      networkType: networkType,
                      confirmationsThreshold: confirmationsThreshold,
                      logger: logger)

        bitcoinCore.prepend(addressConverter: bech32AddressConverter)
    }
}

extension Kit {
    public static func clear(exceptFor walletIdsToExclude: [String] = []) throws {
        try DirectoryHelper.removeAll(inDirectory: Kit.name, except: walletIdsToExclude)
    }
    
    static func databaseFileName(walletId: String, networkType: NetworkType, purpose: Purpose, syncMode: BitcoinCore.SyncMode) -> String {
        "\(walletId)-\(networkType.rawValue)-\(purpose.description)-\(syncMode)"
    }
    
    private static func addressConverter(purpose: Purpose, network: INetwork) -> AddressConverterChain {
        let addressConverter = AddressConverterChain()
        switch purpose {
        case .bip44, .bip49:
            addressConverter.prepend(addressConverter: Base58AddressConverter(addressVersion: network.pubKeyHash, addressScriptVersion: network.scriptHash))
        case .bip84, .bip86:
            let scriptConverter = ScriptConverter()
            addressConverter.prepend(addressConverter: SegWitBech32AddressConverter(prefix: network.bech32PrefixPattern, scriptConverter: scriptConverter))
        }
        return addressConverter
    }

    public static func firstAddress(seed: Data, purpose: Purpose, networkType: NetworkType) throws -> Address {
        let network = networkType.network

        return try BitcoinCore.firstAddress(
            seed: seed,
            purpose: purpose,
            network: network,
            addressCoverter: addressConverter(purpose: purpose, network: network)
        )
    }
    
    public static func firstAddress(extendedKey: HDExtendedKey, purpose: Purpose, networkType: NetworkType) throws -> Address {
        let network = networkType.network
        
        return try BitcoinCore.firstAddress(
            extendedKey: extendedKey,
            purpose: purpose,
            network: network,
            addressCoverter: addressConverter(purpose: purpose, network: network)
        )
    }

    /// The first receive address (`m/purpose'/coin'/0'/0/0`) of the account whose extended public key (`m/purpose'/coin'/0'`) is
    /// given, where `coin` is 2 on mainNet and 1 on testNet. A key of another depth throws
    /// `BitcoinCore.PublicKeySourceError.invalidAccountPublicKey(account: 0)`.
    public static func firstAddress(accountPublicKey: HDPublicKey, purpose: Purpose, networkType: NetworkType) throws -> Address {
        guard accountPublicKey.depth == 3 else {
            throw BitcoinCore.PublicKeySourceError.invalidAccountPublicKey(account: 0)
        }

        return try firstAddress(extendedKey: .public(key: accountPublicKey), purpose: purpose, networkType: networkType)
    }
}
