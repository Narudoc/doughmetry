import Foundation
import Testing
@testable import DoughmetryCore

/// 웹과 함께 읽는 파서 고정 결과 — Fixtures/parser-cases.json은 웹 테스트(src/lib/recipeParser.fixture.test.ts)도 읽는다.
/// 두 파서는 같은 글에 글자 하나까지 같은 결과를 내야 한다. 규칙을 바꾸면 웹에서 `npm run parser:fixture`로 파일을 다시 만들고
/// (scripts/parserProbe.ts의 probe가 결과 모양을 정한다) 이쪽 파서를 맞춘다
@Suite("레시피 텍스트 파서 — 웹과 같은 고정 결과")
struct RecipeTextParserFixtureTests {
    struct Fixture {
        var coreFloor: Int
        var cases: [[String: Any]]
    }

    static func load() throws -> Fixture {
        let url = try #require(
            Bundle.module.url(forResource: "parser-cases", withExtension: "json", subdirectory: "Fixtures"))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return Fixture(
            coreFloor: try #require(root["coreFloor"] as? Int), cases: try #require(root["cases"] as? [[String: Any]]))
    }

    /// C `%.9g` — 웹 probe의 num과 같다
    static func num(_ v: Double) -> String { String(format: "%.9g", v) }

    /// 플랫폼과 무관한 모양의 파서 결과 (웹 scripts/parserProbe.ts의 probe)
    static func probe(_ text: String) -> [String: Any] {
        let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
        let i = r.input
        return [
            "name": r.name ?? NSNull(),
            "flours": i.flours.map { "\($0.name)=\(num($0.grams))" },
            "water": num(i.water),
            "bassinage": num(i.bassinage),
            "salt": num(i.salt),
            "levain":
                "\(num(i.levain.grams))@\(num(i.levain.hydration))/\(i.levain.type.rawValue)/\(i.levain.flourName ?? "")",
            "explicit": r.levainHydrationExplicit,
            "liquids": i.liquids.map { "\($0.name)=\(num($0.grams))*\(num($0.waterRatio))" },
            "yeast": "\(i.yeast.type.rawValue):\(num(i.yeast.grams))",
            "extras": i.extras.map { "\($0.name)=\(num($0.grams))" },
            "pieces": r.pieces.map { $0 == $0.rounded() ? Int($0) as Any : $0 as Any } ?? NSNull(),
            "matched": r.matchedLineCount,
            "note": r.methodNote ?? NSNull(),
            "appFiche": r.isAppFiche,
        ]
    }

    static func json(_ value: Any?) -> String {
        guard let value,
            let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
        else { return "undefined" }
        return String(decoding: data, as: UTF8.self)
    }

    @Test("모든 글에서 고정 결과와 같다")
    func pinnedResults() throws {
        let fixture = try Self.load()
        var diffs: [String] = []
        for c in fixture.cases {
            let id = c["id"] as? String ?? "?"
            guard let text = c["text"] as? String, let expected = c["out"] as? [String: Any] else {
                diffs.append("\(id) · 읽지 못한 항목")
                continue
            }
            let out = Self.probe(text)
            for key in expected.keys.sorted() {
                let (want, got) = (Self.json(expected[key]), Self.json(out[key]))
                if want != got { diffs.append("\(id) · \(key): expected \(want), got \(got)") }
            }
        }
        #expect(diffs.isEmpty, "\(diffs.count)곳이 다르다:\n\(diffs.prefix(20).joined(separator: "\n"))")
        #expect(fixture.cases.count > 900)
    }

    @Test("정답이 적힌 글의 정확도가 바닥 아래로 내려가지 않는다")
    func accuracyFloor() throws {
        let fixture = try Self.load()
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(0.05, abs(b) * 0.001) }
        var right = 0
        for c in fixture.cases {
            guard let gold = c["gold"] as? [String: Any], let text = c["text"] as? String else { continue }
            let i = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text)).input
            let got: [String: Double] = [
                "flour": i.flours.reduce(0) { $0 + $1.grams }, "water": i.water + i.bassinage, "salt": i.salt,
                "levain": i.levain.grams,
            ]
            // 밀가루·물·소금·르방이 모두 맞은 글
            if got.allSatisfy({ close($0.value, (gold[$0.key] as? NSNumber)?.doubleValue ?? 0) }) { right += 1 }
        }
        #expect(right >= fixture.coreFloor)
    }

    #if PARSER_CHECKS
    /// 검증 빌드(`swift test -Xswiftc -DPARSER_CHECKS`) — 파서의 빠른 길(정규식을 건너뛰는 필요조건 quick·mayContain,
    /// 뜻이 같게 고쳐 쓴 패턴 RegexCache.rewritten·digitFirst)이 원래 계산과 어긋난 곳이 없어야 한다.
    /// 빠른 길을 더하거나 고치면 이 빌드로 한 번 돌릴 것 (다른 테스트가 파싱한 글도 함께 센다)
    @Test("빠른 길이 원래 계산과 어긋나지 않는다")
    func fastPathsAgree() throws {
        let fixture = try Self.load()
        for c in fixture.cases {
            if let text = c["text"] as? String { _ = Self.probe(text) }
        }
        let violations = ParserChecks.violations
        #expect(violations.isEmpty, "\(violations.count)곳이 어긋난다:\n\(violations.prefix(20).joined(separator: "\n"))")
    }
    #endif
}
