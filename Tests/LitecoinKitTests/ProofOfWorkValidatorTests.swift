import BitcoinCore
import Foundation
@testable import LitecoinKit
import XCTest

final class ProofOfWorkValidatorTests: XCTestCase {
    private func block(version: Int, bits: Int = 0x1D00_FFFF) -> Block {
        let header = BlockHeader(
            version: version,
            headerHash: Data(repeating: 0, count: 32),
            previousBlockHeaderHash: Data(repeating: 0, count: 32),
            merkleRoot: Data(repeating: 0, count: 32),
            timestamp: 1_700_000_000,
            bits: bits,
            nonce: 0
        )

        return Block(withHeader: header, height: 1)
    }

    func testNegativeVersionIsSerializedAsItsUInt32BitPattern() throws {
        var hashedHeader: Data?
        let validator = ProofOfWorkValidator(hasher: { header in
            hashedHeader = header
            return Data(repeating: 0, count: 32)
        }, difficultyEncoder: DifficultyEncoder())

        // a header with version >= 0x80000000 is stored as a negative Int
        let block = block(version: -1)
        _ = try? validator.validate(block: block, previousBlock: block)

        let header = try XCTUnwrap(hashedHeader)
        XCTAssertEqual(header.count, 80)
        XCTAssertEqual(Data(header.prefix(4)), Data([0xFF, 0xFF, 0xFF, 0xFF]))
    }

    func testValidHashSizePassesThroughToDifficultyCheck() {
        // an all-zero hash meets any target
        let validator = ProofOfWorkValidator(hasher: { _ in Data(repeating: 0, count: 32) }, difficultyEncoder: DifficultyEncoder())
        let block = block(version: 0x2000_0000)

        XCTAssertNoThrow(try validator.validate(block: block, previousBlock: block))
    }

    func testShortHashThrowsInvalidProofOfWork() {
        for hash in [Data(), Data([0x01, 0x02])] {
            let validator = ProofOfWorkValidator(hasher: { _ in hash }, difficultyEncoder: DifficultyEncoder())
            let block = block(version: 1)

            XCTAssertThrowsError(try validator.validate(block: block, previousBlock: block), "hash of \(hash.count) bytes") { error in
                guard case .invalidProofOfWork = error as? BitcoinCoreErrors.BlockValidation else {
                    return XCTFail("unexpected error \(error)")
                }
            }
        }
    }
}
