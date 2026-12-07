import XCTest
@testable import Klopydrome
import NavidromeClient

final class SmartQueryTests: XCTestCase {

    // MARK: JSON round-trip

    func testDSLDecodesFromServerForm() throws {
        let json = """
        {"all":[{"gt":{"duration":180}},{"any":[{"contains":{"artist":"artist one"}},{"is":{"genre":"rock"}}]} ]}
        """
        let query = try JSONDecoder().decode(SmartQuery.self, from: Data(json.utf8))
        XCTAssertTrue(query.root.isGroup)
        XCTAssertEqual(query.root.groupLogic, .all)
        XCTAssertEqual(query.root.children.count, 2)
        XCTAssertEqual(query.root.children[0].op, .gt)
        XCTAssertEqual(query.root.children[0].field, "duration")
        XCTAssertEqual(query.root.children[0].value, .number(180))
    }

    func testJSONReencodesToCanonicalForm() throws {
        let query = try JSONDecoder().decode(SmartQuery.self, from: Data(
            #"{"all":[{"contains":{"artist":"ref"}}]}"#.utf8))
        let data = try JSONEncoder().encode(query)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let all = try XCTUnwrap(dict["all"] as? [[String: Any]])
        let contains = try XCTUnwrap(all[0]["contains"] as? [String: Any])
        XCTAssertEqual(contains["artist"] as? String, "ref")
    }

    func testSortMetaRoundTrip() throws {
        let payload = Data(#"{"all":[],"sort":"-random","limit":42,"liveUpdate":false}"#.utf8)
        let query = try JSONDecoder().decode(SmartQuery.self, from: payload)
        XCTAssertEqual(query.sort, "-random")
        XCTAssertEqual(query.limit, 42)
        // The deprecated `liveUpdate` meta key is tolerated on decode but not
        // modelled: an empty limit (absent) means unlimited, not a flag.
    }

    func testSmartSortRoundTripsDirectionPrefix() {
        // A server sort with a direction prefix must map back to the same
        // field (with its original direction), not fall back to title/ascending.
        XCTAssertEqual(SmartSort(json: "-year")?.json(descending: true), "-year")
        XCTAssertEqual(SmartSort(json: "-year"), .year)
        XCTAssertEqual(SmartSort(json: "+rating"), .rating)
        XCTAssertEqual(SmartSort(json: "playCount"), .playCount)
        XCTAssertEqual(SmartSort(json: "-random"), .random)
        // Multi-field sorts aren't a single picker field; they stay verbatim.
        XCTAssertNil(SmartSort(json: "-year,title"))
    }

    func testJSONValueEmpty() {
        XCTAssertTrue(JSONValue.string("  ").isEmpty)
        XCTAssertTrue(JSONValue.number(0).isEmpty)
        XCTAssertFalse(JSONValue.string("x").isEmpty)
        XCTAssertFalse(JSONValue.number(3).isEmpty)
    }

    // MARK: Server round-trip bridge

    func testNDJSONDecodesToQuery() throws {
        let ndjson = NDJSON.object([
            "all": .array([
                .object(["gt": .object(["duration": .number(180)])])
            ]),
            "sort": .string("-rating,title"),
            "limit": .number(42)
        ])
        let query = try SmartQuery(decodingNDJSON: ndjson)
        XCTAssertTrue(query.root.isGroup)
        XCTAssertEqual(query.root.children[0].op, .gt)
        XCTAssertEqual(query.sort, "-rating,title")
        XCTAssertEqual(query.limit, 42)
    }

    func testNDJSONEncodesQueryLosslessly() throws {
        let json = """
        {"all":[{"contains":{"artist":"ref"}}],"sort":"-year,title",\
        "limitPercent":10,"offset":5,"refreshDelay":"30m","order":"desc","limit":7}
        """
        let payload = Data(json.utf8)
        let query = try JSONDecoder().decode(SmartQuery.self, from: payload)
        let roundTripped = query.ndjsonValue
        let data = try JSONEncoder().encode(roundTripped)
        let reparsed = try JSONDecoder().decode(SmartQuery.self, from: data)
        XCTAssertEqual(reparsed, query)
    }

    func testOrderMetaRoundTrip() throws {
        let payload = Data(#"{"all":[{"is":{"loved":true}}],"sort":"year","order":"desc","limit":25}"#.utf8)
        let query = try JSONDecoder().decode(SmartQuery.self, from: payload)
        XCTAssertEqual(query.sort, "year")
        XCTAssertEqual(query.order, "desc")
        let reparsed = try JSONDecoder().decode(
            SmartQuery.self, from: try JSONEncoder().encode(query))
        XCTAssertEqual(reparsed.order, "desc")
    }

    // MARK: - Visual Tree Fixture Round-Trip

    func testVisualTreeFixtureRoundTripsNativeEditorContract() throws {
        let document = """
        {
          "all": [
            {"contains": {"artist": "Artist"}},
            {"inTheRange": {"year": [1993, 2001]}},
            {"any": [
              {"is": {"vendorMood": "immersive"}},
              {"all": [
                {"gt": {"playcount": 3}},
                {"contains": {"genre": "electronic"}}
              ]}
            ]}
          ],
          "sort": "-year,title",
          "order": "desc",
          "limit": 25
        }
        """

        let query = try JSONDecoder().decode(SmartQuery.self, from: Data(document.utf8))
        let root = QueryNode(query: query)
        let reencoded = SmartQuery(
            root: root.mapExpr(),
            sort: query.sort,
            limit: query.limit,
            limitPercent: query.limitPercent,
            offset: query.offset,
            refreshDelay: query.refreshDelay,
            order: query.order
        )

        XCTAssertEqual(root.logic, .all)
        XCTAssertEqual(root.children.count, 3)
        XCTAssertEqual(root.children[0].rule?.field, .artist)
        XCTAssertEqual(root.children[0].rule?.op, .contains)
        XCTAssertEqual(root.children[0].rule?.value.text, "Artist")
        XCTAssertEqual(root.children[1].rule?.op, .inTheRange)
        XCTAssertEqual(root.children[1].rule?.value.range, [.number(1993), .number(2001)])

        let anyGroup = try XCTUnwrap(root.children[2])
        XCTAssertEqual(anyGroup.logic, .any)
        XCTAssertEqual(anyGroup.children[1].logic, .all)
        XCTAssertEqual(anyGroup.children[1].children.count, 2)

        let customRule = try XCTUnwrap(anyGroup.children[0].rule)
        XCTAssertEqual(customRule.field, .custom)
        XCTAssertEqual(customRule.customField, "vendorMood")
        XCTAssertEqual(customRule.op, .is)
        XCTAssertEqual(customRule.value.text, "immersive")

        XCTAssertEqual(reencoded, query)
        XCTAssertEqual(reencoded.sort, "-year,title")
        XCTAssertEqual(reencoded.order, "desc")
        XCTAssertEqual(reencoded.limit, 25)
    }

    func testBooleanQueryValueRoundTripsAsTrueJSONBool() throws {
        let json = #"{"all":[{"is":{"loved":true}},{"isMissing":{"lyrics":false}}],"name":"Favorites","comment":"Auto","public":true}"#
        let query = try JSONDecoder().decode(SmartQuery.self, from: Data(json.utf8))
        let root = QueryNode(query: query)

        XCTAssertEqual(root.children[0].rule?.value.bool, true)
        XCTAssertEqual(root.children[1].rule?.value.bool, false)

        let reencoded = SmartQuery(root: root.mapExpr())
        XCTAssertEqual(reencoded.root.children[0].value, .bool(true))
        XCTAssertEqual(reencoded.root.children[1].value, .bool(false))
    }

    func testExplicitStatusFieldAndCaseInsensitiveDSL() {
        XCTAssertEqual(QueryField(dsl: "explicitStatus"), .explicitStatus)
        XCTAssertEqual(QueryField(dsl: "EXPLICITSTATUS"), .explicitStatus)
        XCTAssertEqual(QueryField.explicitStatus.style, .string)
        XCTAssertEqual(QueryField(dsl: "PlayCount"), .playCount)
        XCTAssertFalse(QueryField.editableCases.contains(.random))
        XCTAssertFalse(QueryField.editableCases.contains(.custom))
    }
}