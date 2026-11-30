import XCTest
@testable import ArcaSDK

/// The two take-profit/stop-loss owner prompts, built by the venue client's
/// own transaction builder (sdk/testdata/atlas-advanced-orders, shared with
/// Go, TypeScript and Kotlin): accepted as built, refused when changed.
final class AtlasAdvancedOrdersTests: XCTestCase {
    private func vectors() throws -> [[String: Any]] {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/atlas-advanced-orders/vectors.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("vectors not present") }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try XCTUnwrap(root["vectors"] as? [[String: Any]])
    }

    private func expectation(_ v: [String: Any]) throws -> AtlasAdvancedOrderExpectation {
        let e = try XCTUnwrap(v["expected"] as? [String: Any])
        let cap = try XCTUnwrap(e["builderFeeCap"] as? [String: String])
        return AtlasAdvancedOrderExpectation(wallet: e["wallet"] as! String, account: e["account"] as! String, agentAddress: e["agentAddress"] as! String,
                                             orderServiceAddress: e["orderServiceAddress"] as! String,
                                             builderFeeCapPerpBps: cap["perpBps"]!, builderFeeCapSpotBps: cap["spotBps"]!)
    }

    private func prepared(_ v: [String: Any], request: [String: Any]? = nil, typedData: [String: Any]? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["request": request ?? v["request"]!, "typedData": typedData ?? v["typedData"]!])
    }

    func testTheVenuesOwnPromptsHashToTheirTxIdAndPass() throws {
        for v in try vectors() {
            let request = try XCTUnwrap(v["request"] as? [String: Any])
            XCTAssertEqual(try TypedData.hash(document: try XCTUnwrap(v["typedData"] as? [String: Any])), request["txId"] as? String, v["name"] as! String)
            XCTAssertEqual(verifyAtlasAdvancedOrderAction(prepared: try prepared(v), expected: try expectation(v)), [], v["name"] as! String)
        }
    }

    func testAnotherWalletAccountKeyOrChangedTypedDataIsRefused() throws {
        for v in try vectors() {
            let name = v["name"] as! String
            var e = try expectation(v); e.wallet = "0x" + String(repeating: "9", count: 40)
            XCTAssertFalse(verifyAtlasAdvancedOrderAction(prepared: try prepared(v), expected: e).isEmpty, name)
            e = try expectation(v); e.account = "0x" + String(repeating: "9", count: 40)
            XCTAssertFalse(verifyAtlasAdvancedOrderAction(prepared: try prepared(v), expected: e).isEmpty, name)
            e = try expectation(v); e.orderServiceAddress = "0x" + String(repeating: "9", count: 40)
            XCTAssertFalse(verifyAtlasAdvancedOrderAction(prepared: try prepared(v), expected: e).isEmpty, name)
            var typed = try XCTUnwrap(v["typedData"] as? [String: Any])
            var message = try XCTUnwrap(typed["message"] as? [String: Any])
            if name == "bindOrderService" {
                var tx = try XCTUnwrap(message["transaction"] as? [String: Any]); var cmd = try XCTUnwrap(tx["command"] as? [String: Any])
                cmd["instructionKey"] = "0x" + String(repeating: "9", count: 40); tx["command"] = cmd; message["transaction"] = tx
            } else {
                var action = try XCTUnwrap(message["action"] as? [String: Any])
                action["instructionKey"] = "0x" + String(repeating: "9", count: 40); message["action"] = action
            }
            typed["message"] = message
            XCTAssertTrue(verifyAtlasAdvancedOrderAction(prepared: try prepared(v, typedData: typed), expected: try expectation(v)).joined(separator: " ").contains("txId"), name)
        }
    }

    func testAWiderFeeCapOrAnotherTradingKeyIsRefused() throws {
        let all = try vectors()
        let bind = try XCTUnwrap(all.first { $0["name"] as? String == "bindOrderService" })
        var e = try expectation(bind); e.builderFeeCapPerpBps = "1"
        XCTAssertFalse(verifyAtlasAdvancedOrderAction(prepared: try prepared(bind), expected: e).isEmpty)
        let allow = try XCTUnwrap(all.first { $0["name"] as? String == "allowAdvancedOrders" })
        e = try expectation(allow); e.agentAddress = "0x" + String(repeating: "9", count: 40)
        XCTAssertFalse(verifyAtlasAdvancedOrderAction(prepared: try prepared(allow), expected: e).isEmpty)
    }

    func testDecimalBasisPointsScaleAsTheVenueSignsThem() {
        XCTAssertEqual(atlasScaledBps("2.5"), "250000000")
        XCTAssertEqual(atlasScaledBps("2"), "200000000")
        XCTAssertEqual(atlasScaledBps("0"), "0")
        XCTAssertNil(atlasScaledBps("2.123456789"))
        XCTAssertNil(atlasScaledBps("1."))
    }

    func testIntegerWordsEncodeSignedAndUnsigned() throws {
        XCTAssertEqual(try TypedData.integerWord("-1", bits: 64, signed: true), [UInt8](repeating: 0xff, count: 32))
        XCTAssertEqual(try TypedData.integerWord("0x80eb", bits: 256, signed: false).suffix(2), [0x80, 0xeb])
        XCTAssertThrowsError(try TypedData.integerWord("256", bits: 8, signed: false))
        XCTAssertNoThrow(try TypedData.integerWord("-128", bits: 8, signed: true))
        XCTAssertThrowsError(try TypedData.integerWord("128", bits: 8, signed: true))
    }
}
