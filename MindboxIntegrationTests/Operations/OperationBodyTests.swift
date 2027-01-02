//
//  OperationBodyTests.swift
//  MindboxIntegrationTests
//
//  Copyright © 2027 Mindbox. All rights reserved.
//

import Foundation
import Testing
import Mindbox

extension OneAtATime.Operations {
    @MainActor
    @Suite("Body of an operation built from the types of the SDK")
    struct OperationBodyTests {
        private let app: App

        init() async throws {
            app = try await App()
            try app.launch()
            _ = try await app.server.operation("MobilePush.ApplicationInstalled")
        }

        @Test("The sections of the body reach the server under their documented names")
        func sectionsKeepTheirNames() async throws {
            let product = ProductRequest(ids: ["website": "sneakers-42"])
            let body = OperationBodyRequest()
            body.customAction = CustomerActionRequest(customFields: CustomFields(["source": "banner"]))
            body.pointOfContact = "main-screen"
            body.customer = CustomerRequest(sex: .female, firstName: "Anna", mobilePhone: "79990000000", ids: ["websiteId": "7"])
            body.segmentations = [SegmentationRequest(ids: ["externalId": "loyalty"])]
            body.viewProduct = ViewProductRequest(product: product)
            body.viewProductCategory = ViewProductCategoryRequest(productCategory: ProductCategoryRequest(ids: ["website": "shoes"]))
            body.productListItems = [ProductListRequest(product: product, count: 2, pricePerItem: 99.5)]
            body.addProductToList = ProductListRequest(product: product, count: 1, pricePerItem: 99.5)
            body.removeProductFromList = ProductListRequest(product: product, count: 3, pricePerItem: 99.5)
            body.setProductCountInList = ProductListRequest(product: product, count: 4, pricePerItem: 99.5)
            body.order = OrderRequest(
                ids: ["websiteId": "42"],
                totalPrice: 199,
                lines: [LineRequest(basePricePerItem: 99.5, quantity: .int(2), lineId: "1", product: product)]
            )
            body.discountCard = DiscountCardRequest(ids: ["number": "1234"])
            body.promoCode = PromoCodeRequest(ids: ["code": "SPRING"])
            body.recommendation = RecommendationRequest(limit: 5, product: product)

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Body", operationBody: body)

            #expect(try await app.server.operation("Integration.Body").bodyText == JSONText.of("""
            {
              "customerAction": {"customFields": {"source": "banner"}},
              "pointOfContact": "main-screen",
              "customer": {"sex": "female", "firstName": "Anna", "mobilePhone": "79990000000", "ids": {"websiteId": "7"}},
              "segmentations": [{"ids": {"externalId": "loyalty"}}],
              "viewProduct": {"product": {"ids": {"website": "sneakers-42"}}},
              "viewProductCategory": {"productCategory": {"ids": {"website": "shoes"}}},
              "productList": [{"product": {"ids": {"website": "sneakers-42"}}, "count": 2, "pricePerItem": 99.5}],
              "addProductToList": {"product": {"ids": {"website": "sneakers-42"}}, "count": 1, "pricePerItem": 99.5},
              "removeProductFromList": {"product": {"ids": {"website": "sneakers-42"}}, "count": 3, "pricePerItem": 99.5},
              "setProductCountInList": {"product": {"ids": {"website": "sneakers-42"}}, "count": 4, "pricePerItem": 99.5},
              "order": {
                "ids": {"websiteId": "42"},
                "totalPrice": 199,
                "lines": [{"basePricePerItem": 99.5, "quantity": 2, "quantityType": "int", "lineId": "1", "product": {"ids": {"website": "sneakers-42"}}}]
              },
              "discountCard": {"ids": {"number": "1234"}},
              "promoCode": {"ids": {"code": "SPRING"}},
              "recommendation": {"limit": 5, "product": {"ids": {"website": "sneakers-42"}}}
            }
            """))
        }

        @Test("The customer who invited another one reaches the server")
        func referencedCustomerIsSent() async throws {
            let body = OperationBodyRequest()
            body.referencedCustomer = CustomerRequest(ids: ["websiteId": "7"])

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Body", operationBody: body)
            let sent = try await app.server.operation("Integration.Body").bodyText

            withKnownIssue("OperationBodyRequest.encode(to:) leaves referencedCustomer out") {
                #expect(sent == JSONText.of(#"{"referencedCustomer": {"ids": {"websiteId": "7"}}}"#))
            }
        }

        @Test("A product list of a catalog takes the same place in the body as the list of items")
        func catalogListIsSentAsProductList() async throws {
            let body = OperationBodyRequest()
            body.productList = CatalogProductListRequest(
                area: AreaRequest(ids: ["externalId": "moscow"]),
                items: [ItemRequest(product: ProductRequest(ids: ["website": "sneakers-42"]), basePricePerItem: 99.5)]
            )

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Body", operationBody: body)

            #expect(try await app.server.operation("Integration.Body").bodyText == JSONText.of("""
            {
              "productList": {
                "area": {"ids": {"externalId": "moscow"}},
                "items": [{"product": {"ids": {"website": "sneakers-42"}}, "basePricePerItem": 99.5}]
              }
            }
            """))
        }

        @Test("What the app changes in the body after the call does not reach the server")
        func laterChangesAreNotSent() async throws {
            let body = ReusedBody()
            body.pointOfContact = "first-screen"

            Mindbox.shared.executeAsyncOperation(operationSystemName: "Integration.Body", operationBody: body)
            body.pointOfContact = "second-screen"
            body.isChanged.signal()

            #expect(try await app.server.operation("Integration.Body").bodyText == JSONText.of(#"{"pointOfContact": "first-screen"}"#))
        }

        private final class ReusedBody: OperationBodyRequest {
            let isChanged = DispatchSemaphore(value: 0)

            override func encode(to encoder: Encoder) throws {
                if !Thread.isMainThread {
                    isChanged.wait()
                }
                try super.encode(to: encoder)
            }
        }
    }
}
