import BigInt
import BitcoinCore
import Foundation

class ProofOfWorkValidator: IBlockValidator {
    var hasher: (Data) -> Data
    private let difficultyEncoder: IDifficultyEncoder

    init(hasher: @escaping (Data) -> Data, difficultyEncoder: IDifficultyEncoder) {
        self.hasher = hasher
        self.difficultyEncoder = difficultyEncoder
    }

    private func serializeHeader(block: Block) -> Data {
        var data = Data()

        // The header fields are 32-bit on the wire; `version` is stored as a signed value and is negative from 0x80000000 on
        data.append(Data(from: UInt32(truncatingIfNeeded: block.version)))
        data += block.previousBlockHash
        data += block.merkleRoot
        data.append(Data(from: UInt32(truncatingIfNeeded: block.timestamp)))
        data.append(Data(from: UInt32(truncatingIfNeeded: block.bits)))
        data.append(Data(from: UInt32(truncatingIfNeeded: block.nonce)))

        return data
    }

    func validate(block: Block, previousBlock _: Block) throws {
        let header = serializeHeader(block: block)
        let hash = hasher(header)

        // a failed scrypt (or a host hasher) can return fewer bytes than a hash; the size is checked before the difficulty
        guard hash.count == 32, difficultyEncoder.compactFrom(hash: hash) < block.bits else {
            throw BitcoinCoreErrors.BlockValidation.invalidProofOfWork
        }
    }
}
