import Foundation
import XCTest
@testable import SuperconnectMacCommercial

final class MacCommercialCheckoutCallbackTests: XCTestCase {
    func testParsesOnlyTheDirectCheckoutTransactionReference() throws {
        let callback = try MacCommercialCheckoutCallback(url: URL(
            string: "superconnect://checkout?transactionId=txn_0123456789abcdefghijklmnop"
        )!)

        XCTAssertEqual(callback.transactionID, "txn_0123456789abcdefghijklmnop")
        XCTAssertEqual(
            try MacCommercialLicenseServiceWire.encodeStoreVerification(
                transactionID: callback.transactionID
            ),
            Data(#"{"checkoutSessionId":"txn_0123456789abcdefghijklmnop","storefront":"approved-direct-checkout"}"#.utf8)
        )
    }

    func testRejectsWrongAuthorityShapeOrAdditionalFacts() throws {
        let invalidURLs = [
            "superconnect://other?transactionId=txn_0123456789abcdefghijklmnop",
            "superconnect://checkout?transactionId=txn_0123456789abcdefghijklmnop&price=6",
            "superconnect://checkout?transactionId=checkout-1",
        ]

        for rawURL in invalidURLs {
            XCTAssertThrowsError(
                try MacCommercialCheckoutCallback(url: XCTUnwrap(URL(string: rawURL))),
                rawURL
            )
        }
    }
}
