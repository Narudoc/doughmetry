import Testing
@testable import DoughmetryCore

/// iOS 전용 — ICU가 웹(V8)보다 훨씬 느리게 되짚는 꼴의 긴 글. 웹 테스트의 '글자 수에 비례하는 시간' 묶음(RecipeTextParserTests — 긴
/// 공백 뒤의 끝말·합계·환산, 되풀이한 재료 낱말·고르는 말은 웹과 같은 테스트에 있다)에 더해, 이식하며 같은 뜻으로 고쳐 쓴 패턴
/// (RegexCache.rewritten)과 한 번에 훑는 도우미가 막는 꼴을 지킨다. 고치기 전에는 최적화 빌드에서도 한 글에 수 초~수 분이 걸렸다 (2026-12)
@Suite("긴 글 — ICU에서 되짚기가 길어지는 꼴")
struct RecipeTextParserLongInputTests {
    @Test("공백으로 이은 목록, 열을 나눈 긴 표도 글자 수에 비례하는 시간에 읽는다")
    func icuBacktrackingShapes() {
        let slow = slowInputs([
            // 공백으로 이은 목록 — 매치마다 줄 전체를 다시 준비하던 꼴
            fill("강력분 500 물 350 르방 100 소금 10 ", 80000),
            // 열을 나눈 표 — 행마다 묶음 전체를 베끼던 꼴
            "재료\t전체\t르방\t본반죽\n\(String(repeating: "강력분\t1000\t100\t900\n", count: 10000))",
        ])
        #expect(slow.isEmpty, "\(slow)")
    }

    @Test("고쳐 쓴 패턴도 웹과 같은 답을 낸다")
    func rewrittenPatternsAgree() {
        // 웹 파서의 결과와 같다
        #expect(read("강력분 500\n물 350 넣고 폴딩\n소금 10\n르방 100") == dough(500, 350, 10, 100))
        #expect(read("강력분 300 + 통밀 200 = 500g\n물 350g\n소금 10g\n르방 100g") == dough(500, 350, 10, 100))
        #expect(read("500g flour\n350g water\n100g starter\n10g salt\n\n1 cup = 240 ml") == dough(500, 350, 10, 100))
        #expect(read("Flour\n500g\nWater\n350g\nSalt\n10g\nStarter\n100g") == dough(500, 350, 10, 100))
        #expect(read("Water at room temp 330\nFlour 500\nSalt 10\nStarter 100") == dough(500, 330, 10, 100))
    }

    @Test("빨리 끝내는 조건도 웹 함수와 같은 값을 낸다 — 수를 낱말로 적은 분량 머리는 줄에 수가 없어도 머리다")
    func shortcutsKeepWebValues() {
        // 웹 yieldLeadLength의 값 (YIELD_POUR는 "one"·"un"도 받는다 — 줄에 수가 있어야 하는 것은 분량 낱말(Makes·Yield …) 머리뿐)
        #expect(RecipeTextParser.yieldLeadLength("For one loaf:") == 13)
        #expect(RecipeTextParser.yieldLeadLength("▪️ For two loaves:") == 18)
        #expect(RecipeTextParser.yieldLeadLength("Pour un pain : 500 g de farine") == 15)
        #expect(RecipeTextParser.yieldLeadLength("For one loaf - see below") == 15)
        #expect(RecipeTextParser.yieldLeadLength("Makes loaves:") == nil)
        #expect(RecipeTextParser.yieldLeadLength("Makes 2 loaves: 1000g flour") == 16)
    }
}
