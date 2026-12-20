import Testing
@testable import DoughmetryCore

/// AI 가져오기 초안 보정·교차 검증 — 규칙 결과는 고정 레시피의 RecipeTextParser.parse, 초안은 그것을 손본 것
@Suite("AI 초안 보정·교차 검증")
struct ImportReconcileTests {
    /// F_total 1000 · W_total 720 (72%) · PFF 10% · 총 1740 g
    static let base = "강력분 900g\n물 620g\n르방 200g\n소금 20g"

    func rules(_ text: String = base) -> ParsedRecipeText { RecipeTextParser.parse(text) }

    /// 르방을 2k 늘리고 밀가루·물을 k씩 줄인다 — 총 밀가루·총 물·총 무게는 그대로, PFF만 k/10 %p 오른다
    func shiftLevain(_ input: DoughInput, by k: Double) -> DoughInput {
        var d = input
        d.levain.grams += 2 * k
        d.flours[0].grams -= k
        d.water -= k
        return d
    }

    @Test("규칙 결과와 같은 초안은 그대로 통과한다")
    func faithfulDraft() {
        let r = rules()
        #expect(r.matchedLineCount == 4)
        #expect(reconcileAIDraft(r.input, rules: r) == .success(r.input))
    }

    @Test("밀가루·르방·물이 없는 초안은 버린다")
    func emptyDraft() {
        let empty = DoughInput(
            flours: [], water: 0, salt: 10, levain: Levain(type: .liquide, hydration: 1, grams: 0))
        #expect(reconcileAIDraft(empty, rules: rules()) == .failure(.empty))
    }

    @Test("르방이 밀가루·액체·기타로 분류된 초안은 버린다")
    func levainMisfiled() {
        let r = rules()
        var asFlour = r.input
        asFlour.levain.grams = 0
        asFlour.flours.append(Flour(name: "르방", grams: 200))
        #expect(reconcileAIDraft(asFlour, rules: r) == .failure(.levainMisfiled))
        var asLiquid = r.input
        asLiquid.liquids = [Liquid(name: "르방 리퀴드", grams: 10, waterRatio: 0.5)]
        #expect(reconcileAIDraft(asLiquid, rules: r) == .failure(.levainMisfiled))
        var asExtra = r.input
        asExtra.extras = [Extra(name: "starter", grams: 10)]
        #expect(reconcileAIDraft(asExtra, rules: r) == .failure(.levainMisfiled))
    }

    @Test("규칙 결과가 정한 르방 수분율이 모델 추정보다 우선한다")
    func levainHydrationFromRules() {
        let explicit = rules("강력분 900g\n물 620g\n르방 뒤흐 200g\n소금 20g")
        #expect(explicit.levainHydrationExplicit)
        var draft = explicit.input
        draft.levain.hydration = 1.0
        draft.levain.type = .liquide
        let fixed = try? reconcileAIDraft(draft, rules: explicit).get()
        #expect(fixed?.levain.hydration == 0.5)
        #expect(fixed?.levain.type == .dur)

        // 르방 빌드 섹션의 물/밀가루 비로 추정한 수분율(명시는 아님)도 규칙 쪽을 쓴다
        let build = rules("르방 만들기\n스타터 20g\n밀가루 100g\n물 50g\n본반죽\n강력분 900g\n물 620g\n소금 20g")
        #expect(!build.levainHydrationExplicit)
        #expect(build.input.levain.grams == 170)
        #expect(build.input.levain.hydration == 0.5)
        var buildDraft = build.input
        buildDraft.levain.hydration = 1.0
        buildDraft.levain.type = .liquide
        #expect((try? reconcileAIDraft(buildDraft, rules: build).get())?.levain.hydration == 0.5)

        // 규칙 결과가 기본값(100%, 명시 없음)이면 모델 값을 둔다
        let plain = rules()
        var guessed = plain.input
        guessed.levain.hydration = 0.9
        #expect((try? reconcileAIDraft(guessed, rules: plain).get())?.levain.hydration == 0.9)
    }

    @Test("르방이 없는 초안은 수분율을 100%·리퀴드로 되돌린다")
    func noLevainResetsHydration() {
        let r = rules("강력분 500g\n물 350g\n소금 10g\n이스트 5g")
        var draft = r.input
        draft.levain = Levain(type: .dur, hydration: 0.5, grams: 0)
        let fixed = try? reconcileAIDraft(draft, rules: r).get()
        #expect(fixed?.levain.hydration == 1.0)
        #expect(fixed?.levain.type == .liquide)
    }

    @Test("우유·계란은 모델 수분율 대신 프리셋")
    func liquidPresets() {
        let r = rules("강력분 500g\n물 250g\n우유 100g\n계란 50g\n소금 10g")
        #expect(r.input.liquids.map(\.waterRatio) == [0.88, 0.76])
        var draft = r.input
        draft.liquids[0].waterRatio = 0.5
        draft.liquids[1].waterRatio = 0.5
        let fixed = try? reconcileAIDraft(draft, rules: r).get()
        #expect(fixed?.liquids.map(\.waterRatio) == [0.88, 0.76])
        #expect(RecipeTextParser.liquidPreset(forName: "Whole Milk") == .milk)
        #expect(RecipeTextParser.liquidPreset(forName: "달걀") == .egg)
        #expect(RecipeTextParser.liquidPreset(forName: "맥주") == nil)
    }

    @Test("프리셋은 규칙 파서가 우유·계란 액체로 읽는 이름에만 — 분유·밀크 초콜릿·eggplant는 아니다")
    func liquidPresetFollowsParser() {
        let names = [
            "우유", "Whole Milk", "lait entier", "buttermilk", "달걀", "전란", "eggs", "œufs", "egg yolk",
            "milk powder", "nonfat dry milk", "우유 분말", "우유가루", "분유", "lait en poudre", "milk chocolate chips",
            "chocolat au lait", "eggplant", "eggnog", "맥주", "Salt (dissolved in milk)",
        ]
        for name in names {
            // 같은 이름의 줄을 규칙 파서가 읽은 결과 — 액체로 읽으면 그 수분 비율, 아니면 nil
            let ruled = RecipeTextParser.parse("강력분 500g\n\(name) 100g").input.liquids.first?.waterRatio
            #expect(RecipeTextParser.liquidPreset(forName: name)?.waterRatio == ruled, "\(name)")
        }
        for name in ["milk powder", "우유 분말", "분유", "milk chocolate chips", "eggplant", "Salt (dissolved in milk)"] {
            #expect(RecipeTextParser.liquidPreset(forName: name) == nil, "\(name)")
        }
        #expect(RecipeTextParser.liquidPreset(forName: "egg yolk") == .egg)

        // 모델이 분유를 액체로 적어도 우유 프리셋(0.88)을 씌우지 않는다 — 재료 줄 2개라 교차 검증 없이 보정만 본다
        let r = rules("Milk powder 20g\nBread flour 500g")
        #expect(r.matchedLineCount == 2)
        #expect(r.input.liquids.isEmpty)
        var draft = r.input
        draft.extras = []
        draft.liquids = [Liquid(name: "Milk powder", grams: 20, waterRatio: 0.03)]
        #expect((try? reconcileAIDraft(draft, rules: r).get())?.liquids.map(\.waterRatio) == [0.03])
    }

    @Test("규칙 결과의 인스턴트 이스트가 이긴다")
    func instantYeastFromRules() {
        let r = rules("강력분 500g\n물 350g\n소금 10g\n인스턴트 이스트 5g")
        #expect(r.input.yeast.type == .instant)
        var draft = r.input
        draft.yeast.type = .fresh
        #expect((try? reconcileAIDraft(draft, rules: r).get())?.yeast.type == .instant)
    }

    @Test("총 무게 허용치 — max(5 g, 1%)")
    func weightThreshold() {
        let r = rules()  // 1740 g → 17.4 g
        var within = r.input
        within.extras = [Extra(name: "호두", grams: 17)]
        #expect((try? reconcileAIDraft(within, rules: r).get()) == within)
        var beyond = r.input
        beyond.extras = [Extra(name: "호두", grams: 18)]
        #expect(reconcileAIDraft(beyond, rules: r) == .failure(.weight))

        let small = rules("강력분 200g\n물 140g\n르방 40g\n소금 4g")  // 384 g → 1%는 3.84 g, 5 g
        var smallWithin = small.input
        smallWithin.extras = [Extra(name: "호두", grams: 5)]
        #expect((try? reconcileAIDraft(smallWithin, rules: small).get()) == smallWithin)
        var smallBeyond = small.input
        smallBeyond.extras = [Extra(name: "호두", grams: 6)]
        #expect(reconcileAIDraft(smallBeyond, rules: small) == .failure(.weight))
    }

    @Test("총 수분율 허용치 — 2%p")
    func hydrationThreshold() {
        let r = rules()
        // 밀가루 → 물로 옮긴다 — 총 무게는 그대로
        var within = r.input
        within.flours[0].grams -= 10
        within.water += 10  // 730 / 990 = 73.74%
        #expect((try? reconcileAIDraft(within, rules: r).get()) == within)
        var beyond = r.input
        beyond.flours[0].grams -= 12
        beyond.water += 12  // 732 / 988 = 74.09%
        #expect(reconcileAIDraft(beyond, rules: r) == .failure(.hydration))
    }

    @Test("PFF 허용치 — 2%p")
    func pffThreshold() {
        let r = rules()
        // PFF 11.9% — PFF는 통과하고 르방 무게(+38 g)에서 걸린다
        #expect(reconcileAIDraft(shiftLevain(r.input, by: 19), rules: r) == .failure(.levainMass))
        // PFF 12.1%
        #expect(reconcileAIDraft(shiftLevain(r.input, by: 21), rules: r) == .failure(.pff))
    }

    @Test("르방 무게 허용치 — max(10 g, 10%)")
    func levainMassThreshold() {
        let r = rules()  // 200 g → 20 g
        let within = shiftLevain(r.input, by: 10)
        #expect((try? reconcileAIDraft(within, rules: r).get()) == within)
        #expect(reconcileAIDraft(shiftLevain(r.input, by: 11), rules: r) == .failure(.levainMass))

        let small = rules("강력분 900g\n물 620g\n르방 50g\n소금 20g")  // 50 g → 10%는 5 g, 10 g
        let smallWithin = shiftLevain(small.input, by: 5)
        #expect((try? reconcileAIDraft(smallWithin, rules: small).get()) == smallWithin)
        #expect(reconcileAIDraft(shiftLevain(small.input, by: 6), rules: small) == .failure(.levainMass))
    }

    @Test("기타 재료 가짓수가 규칙 결과보다 적으면 버린다")
    func extrasMissing() {
        let r = rules(Self.base + "\n호두 50g\n건포도 50g")
        #expect(r.input.extras.count == 2)
        var merged = r.input
        merged.extras = [Extra(name: "견과·건과일", grams: 100)]
        #expect(reconcileAIDraft(merged, rules: r) == .failure(.extrasMissing))
    }

    @Test("배합표의 '· 수분 N%'가 모델 수분율을 이기고, 액체를 빠뜨린 초안은 버린다")
    func liquidRatiosFromRules() {
        let r = rules(
            "〔X〕 fiche technique\nT65  900.0 g  (85.7%)\nMixing water  600.0 g\nSalt  20.0 g  (1.9%)\n"
                + "Liquid levain 100%  300.0 g  (28.6%)\nHoney  50.0 g  (4.8%) · water 17.0%\nMilk  50.0 g  (4.8%) · water 90.0%")
        #expect(r.input.liquids.map(\.waterRatio) == [0.17, 0.9])
        var draft = r.input
        draft.liquids[0].waterRatio = 0.048
        draft.liquids[1].waterRatio = 0.5
        #expect((try? reconcileAIDraft(draft, rules: r).get())?.liquids.map(\.waterRatio) == [0.17, 0.9])
        var honeyAsExtra = r.input
        honeyAsExtra.liquids.removeFirst()
        honeyAsExtra.extras.append(Extra(name: "Honey", grams: 50))
        #expect(reconcileAIDraft(honeyAsExtra, rules: r) == .failure(.liquidsMissing))
    }

    @Test("규칙 결과에 있는 이스트를 빠뜨리면 버린다 — 무게 허용치에 묻히는 소량")
    func yeastMissing() {
        let r = rules(Self.base + "\n이스트 2g")
        var draft = r.input
        draft.yeast.grams = 0
        #expect(reconcileAIDraft(draft, rules: r) == .failure(.yeastMissing))
    }

    /// 모델 지시문이 "발효종에 든 이스트는 yeastGrams에 더한다"고 이르는 까닭 (RecipeImporter.makeLanguageSession)
    @Test("중종·풀리시에 든 이스트는 규칙 결과의 이스트다 — 초안이 르방 무게에 넣고 이스트를 빠뜨리면 버린다")
    func prefermentYeast() {
        let r = rules("중종\n강력분 350g\n물 230g\n생이스트 10g\n\n본반죽\n강력분 150g\n우유 100g\n소금 10g\n설탕 40g")
        #expect(r.input.levain.grams == 580)
        #expect(r.input.yeast.grams == 10)
        #expect((try? reconcileAIDraft(r.input, rules: r).get()) == r.input)
        var folded = r.input
        folded.levain.grams += 10
        folded.yeast.grams = 0
        #expect(reconcileAIDraft(folded, rules: r) == .failure(.yeastMissing))
    }

    /// 옛 스키마(르방 무게만 묻는 levainGrams)에서 온디바이스 모델이 내던 초안 — '르방 리퀴드'·'starter' 줄을
    /// 통째로 빠뜨리고 나머지는 맞게 읽는다. 빠진 르방은 무게 검증에서 걸려야 한다
    @Test("르방 줄을 빠뜨린 초안은 무게에서 버리고, 르방을 읽은 초안은 통과한다")
    func droppedLevainLine() {
        let r = rules("통밀 캉파뉴\nT65 밀가루 400g\n통밀가루 100g\n물 350g\n르방 리퀴드 100g\n소금 10g")
        #expect(r.matchedLineCount == 5)
        #expect(r.input.levain.grams == 100)
        var dropped = r.input
        dropped.levain.grams = 0
        #expect(reconcileAIDraft(dropped, rules: r) == .failure(.weight))
        // 모델이 밀가루 이름을 줄여 적어도("T65 밀가루" → "밀가루") 수치가 같으면 받고, 이름은 규칙 파서의 긴 이름으로 되돌린다
        var read = r.input
        read.flours[0].name = "밀가루"
        #expect((try? reconcileAIDraft(read, rules: r).get())?.flours.map(\.name) == ["T65 밀가루", "통밀가루"])

        let stiff = rules("800g bread flour\n150 starter (stiff)\n600 water\n5 instant yeast\n18 salt")
        #expect(stiff.input.levain.grams == 150)
        var stiffDropped = stiff.input
        stiffDropped.levain.grams = 0
        #expect(reconcileAIDraft(stiffDropped, rules: stiff) == .failure(.weight))
    }

    @Test("규칙 결과의 재료 줄이 3개 미만이면 교차 검증하지 않는다")
    func fewRuleLinesSkipCrossCheck() {
        let r = rules("강력분 500g\n물 350g")
        #expect(r.matchedLineCount == 2)
        var draft = r.input
        draft.water = 100
        draft.extras = []
        #expect((try? reconcileAIDraft(draft, rules: r).get())?.water == 100)
    }
}

/// AI 가져오기가 모델을 건너뛰는 글 — 밀가루 대비 %로 양을 정한 결과 (iOS 전용, ParsedRecipeText.amountsFromPercent).
/// 모델은 모든 양을 g로 읽어 이런 글의 초안은 늘 교차 검증에서 버려진다 — 앱은 앱 배합표(isAppFiche)처럼 규칙 결과를 바로 보인다
@Suite("AI 건너뛰기 — 밀가루 대비 %로 정한 양")
struct AmountsFromPercentTests {
    func parsed(_ text: String) -> ParsedRecipeText {
        RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
    }

    @Test("%만 적은 배합은 %로 정한 양이 있다")
    func percentOnlyFormula() {
        let en = parsed("500g flour, 75% water, 20% starter, 2% salt")
        #expect([en.input.water, en.input.levain.grams, en.input.salt] == [375, 100, 10])
        #expect(en.amountsFromPercent)
        let ko = parsed("밀가루 1000g 기준\n물 70%\n르방 20%\n소금 2%")
        #expect([ko.input.water, ko.input.levain.grams, ko.input.salt] == [700, 200, 20])
        #expect(ko.amountsFromPercent)
        // 르방만 그램으로 적었어도 물·소금이 %에서 나왔다
        let mixed = parsed("500g flour\n75% water\n100g starter\n2% salt")
        #expect([mixed.input.water, mixed.input.levain.grams, mixed.input.salt] == [375, 100, 10])
        #expect(mixed.amountsFromPercent)
        #expect(!mixed.isAppFiche)
    }

    @Test("물 줄 없이 밝힌 수분율로 정한 물도 %로 정한 양이다")
    func statedHydration() {
        let p = parsed("500g flour, 75% hydration, 20% starter, 2% salt")
        #expect([p.input.water, p.input.levain.grams, p.input.salt] == [375, 100, 10])
        #expect(p.amountsFromPercent)
    }

    @Test("가수·가수율·수화율로 밝힌 수분율도 물의 %다 — 그 줄은 % 재료가 아니다 (웹 RATIO_WORD는 수분율 낱말을 모두 품는다)")
    func statedHydrationWords() {
        for text in [
            "강력분 500g\n가수 75%\n소금 2%\n르방 20%",
            "강력분\u{3000}500g\n가수율\u{3000}75%\n소금\u{3000}2%\n르방\u{3000}20%",
            "강력분 500g\n수화율 75% ❤️\n소금 2%\n르방 20%",
        ] {
            let p = parsed(text)
            #expect([p.input.water, p.input.levain.grams, p.input.salt] == [375, 100, 10], "\(text)")
            #expect(p.input.extras.isEmpty, "\(text)")
            #expect(p.amountsFromPercent, "\(text)")
        }
    }

    @Test("그램 목록은 % 열·수분율 메모가 같이 있어도 아니다 — 앱 배합표도")
    func gramListsAreNot() {
        for text in [
            "강력분 900g\n물 620g\n르방 200g\n소금 20g",
            "강력분 1000g 100%\n물 700g 70%\n르방 200g 20%\n소금 20g 2%",
            "500g flour\n375g water\n10g salt\n100g starter\nWater 75%\nSalt 2%",
            "강력분 500g\n물 375g\n르방 100g\n소금 10g\n수분율 75%",
            "Bread flour 500g\nWater 375g\nStarter 100g\nSalt 10g\nHydration 75%",
            "강력분 500g\n물 350g\n르방 100g (수분율 100%)\n소금 10g",
        ] {
            let p = parsed(text)
            #expect(p.input.water > 0, "\(text)")
            #expect(!p.amountsFromPercent, "\(text)")
        }
        let fiche = parsed(
            "〔X〕 fiche technique\nT65  900.0 g  (85.7%)\nMixing water  600.0 g\nSalt  20.0 g  (1.9%)\n"
                + "Liquid levain 100%  300.0 g  (28.6%)\nHoney  50.0 g  (4.8%) · water 17.0%")
        #expect(fiche.isAppFiche)
        #expect(fiche.input.water == 600)
        #expect(!fiche.amountsFromPercent)
    }
    @Test("밀가루 대비 %를 양으로 바꾸는 다른 길 — 한 줄 % 배합·총 밀가루 기준·'+'로 이은 %·줄마다 갈린 %·쌍점 머리말·서술문·르방 수분율")
    func otherPercentPaths() {
        for (text, water, salt, levain) in [
            ("1kg flour 70% water 2% salt 20% levain", 700.0, 20.0, 200.0),
            ("Total flour: 1000g\nWater: 72%\nSalt: 2%\nLevain: 20%", 720, 20, 200),
            ("Flour 500g\nWater 75% + 5% bassinage\nSalt 2%", 375, 10, 0),
            ("Flour\n500g\nWater\n75%\nSalt\n2%", 375, 10, 0),
            ("For 1kg flour: 70% water, 2% salt, 20% levain", 700, 20, 200),
            ("밀가루 500g에 물 75%, 르방 20%, 소금 2% 넣으시면 돼요", 375, 10, 100),
            ("Flour 500g\nLevain 20% at 100% hydration\nWater 70%\nSalt 2%", 350, 10, 100),
        ] {
            let p = parsed(text)
            #expect([p.input.water, p.input.salt, p.input.levain.grams] == [water, salt, levain], "\(text)")
            #expect(p.amountsFromPercent, "\(text)")
        }
    }

    @Test("물이 어디에도 없으면 다른 재료가 그램이어도 밝힌 수분율이 물의 %다 — 총 밀가루 줄의 그램 배합은 아니다")
    func statedHydrationWithGrams() {
        let p = parsed("500g flour at 75% hydration, 100g starter, 10g salt")
        #expect([p.input.water, p.input.levain.grams, p.input.salt] == [375, 100, 10])
        #expect(p.amountsFromPercent)
        let grams = parsed("Total flour: 500g\nWater: 350g\nSalt: 10g")
        #expect(grams.input.flours.map(\.grams) == [500])
        #expect(grams.input.water == 350)
        #expect(!grams.amountsFromPercent)
    }
}

/// AI 가져오기에서 모델에 주는 글 — 규칙 파서가 반죽 밖 구성요소로 뺀 줄을 모델도 보지 않는다 (iOS 전용, RecipeTextParser.modelInput)
@Suite("AI 입력 — 반죽 밖 구성요소 줄을 뺀 글")
struct ModelInputTests {
    /// 앱과 같은 길 — 정리한 글, 그 글의 규칙 결과, 모델에 줄 글
    func prepared(_ text: String) -> (cleaned: String, rules: ParsedRecipeText, prompt: String) {
        let cleaned = RecipeTextParser.cleanForParsing(text)
        let rules = RecipeTextParser.parse(cleaned)
        return (cleaned, rules, RecipeTextParser.modelInput(cleaned, excluding: rules))
    }

    @Test("토핑 섹션의 머리글과 그 줄은 빠지고, 반죽 줄과 만드는 법은 남는다")
    func toppingSectionRemoved() {
        let p = prepared(
            "포카치아\n강력분 500g\n물 400g\n소금 10g\n르방 100g\n\n토핑\n올리브오일 30g\n로즈마리 약간\n굵은 소금 5g\n\n만드는 법\n1. 모두 섞어 20분 쉰다\n2. 올리브오일 30g을 두르고 굽는다")
        #expect(p.rules.asideLineIndexes == [6, 7, 8, 9])
        #expect(
            p.prompt
                == "포카치아\n강력분 500g\n물 400g\n소금 10g\n르방 100g\n\n\n만드는 법\n1. 모두 섞어 20분 쉰다\n2. 올리브오일 30g을 두르고 굽는다")
        // 규칙 결과와 노트는 그대로다 — 토핑은 노트에 남는다 (반죽 밖 섹션은 만드는 법 머리글에서 끝나 만드는 법은 섹션의 줄이 아니다 —
        // 웹과 같다). 만드는 법은 모델에도 보인다
        #expect(
            [p.rules.input.flours.first?.grams ?? 0, p.rules.input.water, p.rules.input.salt, p.rules.input.levain.grams]
                == [500, 400, 10, 100])
        #expect(
            p.rules.methodNote
                == "토핑\n올리브오일 30g\n로즈마리 약간\n굵은 소금 5g\n\n만드는 법\n1. 모두 섞어 20분 쉰다\n2. 올리브오일 30g을 두르고 굽는다")

        let en = prepared(
            "Sesame loaf\nDough\n500g flour\n350g water\n100g starter\n10g salt\n\nToppings\n30g sesame seeds\n20g flaky salt\n\nGlaze\n1 egg\n10g milk\n\nMethod\nMix, rest, bake.")
        #expect(en.prompt == "Sesame loaf\nDough\n500g flour\n350g water\n100g starter\n10g salt\n\n\n\nMethod\nMix, rest, bake.")
    }

    @Test("반죽보다 앞선 반죽 밖 섹션 뒤의 만드는 법은 메모 묶음이라 모델에도 보인다 — 섹션의 줄만 빠진다")
    func earlyMethodStaysInPrompt() {
        let p = prepared("Topping\n30g sesame seeds\n\nMethod\nMix and bake.\n\nDough\n500g flour\n350g water\n10g salt\n100g starter")
        #expect(p.rules.asideLineIndexes == [0, 1])
        #expect(p.prompt == "\nMethod\nMix and bake.\n\nDough\n500g flour\n350g water\n10g salt\n100g starter")
        // 규칙 결과와 노트는 웹과 같다
        #expect(p.rules.methodNote == "Topping\n30g sesame seeds\nMethod\nMix and bake.")
        #expect([p.rules.input.water, p.rules.input.salt, p.rules.input.levain.grams] == [350, 10, 100])
    }

    @Test("데치는 물·스팀 물과 그 줄만의 쓰임(덧가루·볼에 바를 기름)도 빠진다")
    func bathAndUseLinesRemoved() {
        let bagels = prepared("Boiled Bagels\n500g bread flour\n300g water\n10g salt\n5g yeast\n\nFor boiling:\n2000g water\n20g honey")
        #expect(bagels.prompt == "Boiled Bagels\n500g bread flour\n300g water\n10g salt\n5g yeast\n")
        #expect(bagels.rules.input.water == 300)
        let dusted = prepared("500 g bread flour\n375 g water\n100 g starter\nRice flour for dusting\n250g milk\n30g butter")
        #expect(dusted.prompt == "500 g bread flour\n375 g water\n100 g starter\n250g milk\n30g butter")
        let bowl = prepared("500g flour\n350g water\n10g salt\n100g starter\nolive oil, for the bowl")
        #expect(bowl.prompt == "500g flour\n350g water\n10g salt\n100g starter")
        let bath = prepared("강력분 500g\n물 280g\n소금 10g\n이스트 5g\n물 2L (데치기용)")
        #expect(bath.prompt == "강력분 500g\n물 280g\n소금 10g\n이스트 5g")
        let steam = prepared("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nSteam: 250ml boiling water")
        #expect(steam.prompt == "Flour 500g\nWater 350g\nSalt 10g\nStarter 100g")
        // 반죽의 양 뒤에 덧붙인 쓰임만 뗀 줄은 반죽 줄이라 남는다
        let remark = prepared("강력분 500g, 덧가루 약간\n물 350g\n소금 10g\n르방 100g")
        #expect(remark.prompt == remark.cleaned)
    }

    @Test("반죽 밖 구성요소가 없는 글은 그대로다 — 만드는 법·메모 묶음·서술문도")
    func unchangedWithoutAsides() {
        for text in [
            "캉파뉴\n강력분 900g\n물 620g\n르방 200g\n소금 20g",
            "Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nMethod\nMix everything, rest 30 minutes, then fold 3 times.",
            "Levain\n30g starter\n60g flour\n60g water\n\nNotes\n* feed twice, 25g each time.\n\nDough\n500g flour\n350g water\n10g salt",
            "Overall formula\n1000g flour\n750g water\n20g salt\n\nFinal dough\n900g flour\n650g water\n20g salt\n200g levain",
            "오늘의 배합은 강력분 500g에 물 375g, 르방 100g, 소금 10g입니다.",
        ] {
            let p = prepared(text)
            #expect(p.rules.asideLineIndexes.isEmpty, "\(text)")
            #expect(p.prompt == p.cleaned, "\(text)")
        }
    }

    @Test("반죽 밖 낱말이 든 제목은 빠지지 않는다 — 'Boiled Bagels', '글레이즈드 도넛'")
    func titlesStay() {
        for title in ["Boiled Bagels", "글레이즈드 도넛", "Honey Glazed Challah", "메이플 시럽 식빵", "치즈 토핑 포카치아", "Lemon glaze"] {
            let p = prepared("\(title)\n500g bread flour\n350g water\n100g starter\n10g salt")
            #expect(p.rules.name == title, "\(title)")
            #expect(p.rules.asideLineIndexes.isEmpty, "\(title)")
            #expect(p.prompt == p.cleaned, "\(title)")
        }
        // 제목은 남고 그 아래의 진짜 섹션만 빠진다
        let donuts = prepared("글레이즈드 도넛\n강력분 300g\n우유 150g\n소금 5g\n이스트 5g\n\n글레이즈\n슈가파우더 100g\n우유 20g")
        #expect(donuts.prompt == "글레이즈드 도넛\n강력분 300g\n우유 150g\n소금 5g\n이스트 5g\n")
    }

    @Test("줄마다 갈린 이름과 양을 이은 줄도, 섹션의 원문 줄을 모두 뺀다")
    func pairedAsideLinesMapBack() {
        let p = prepared(
            "Flour\n500g\nWater\n350g\nSalt\n10g\nStarter\n100g\n\nTopping\nSesame seeds\n30g\nFlaky salt\n5g\nPoppy seeds\n20g")
        #expect(p.rules.input.flours.first?.grams == 500)
        #expect([p.rules.input.water, p.rules.input.salt, p.rules.input.levain.grams] == [350, 10, 100])
        #expect(p.rules.methodNote == "Topping\nSesame seeds 30g\nFlaky salt 5g\nPoppy seeds 20g")
        #expect(p.rules.asideLineIndexes == Array(9...15))
        #expect(p.prompt == "Flour\n500g\nWater\n350g\nSalt\n10g\nStarter\n100g\n")
    }

    @Test("얹거나 바르라는 단계는 빠진다 — 그 줄의 소금이 반죽의 하나뿐인 소금이면 반죽 줄이라 남는다")
    func asideVerbLines() {
        let top = prepared(
            "500g bread flour\n350g water\n100g starter\n10g salt\n\nTop with 30g of oats and 20g of seeds before baking.")
        #expect(top.rules.asideLineIndexes == [5])
        #expect(top.prompt == "500g bread flour\n350g water\n100g starter\n10g salt\n")
        #expect(top.rules.methodNote == "Top with 30g of oats and 20g of seeds before baking.")
        let brush = prepared("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nBrush with 20g water before baking")
        #expect(brush.rules.asideLineIndexes == [4])
        #expect(brush.rules.input.water == 350)
        let salted = prepared("500g flour\n350g water\n100g levain\nSprinkle with 10g salt and 15g water, then squeeze through")
        #expect(salted.rules.input.salt == 10)
        #expect(salted.rules.input.water == 365)
        #expect(salted.rules.asideLineIndexes.isEmpty)
        #expect(salted.prompt == salted.cleaned)
    }

    @Test("소금물 섹션은 빠진다 — 반죽의 소금을 그 묶음에만 적었으면 반죽이라 남는다")
    func brineSections() {
        let brine = prepared("500g flour\n400g water\n10g salt\n5g yeast\n\nBrine\n50g water\n5g salt\n30g olive oil")
        #expect(brine.rules.asideLineIndexes == [5, 6, 7, 8])
        #expect(brine.prompt == "500g flour\n400g water\n10g salt\n5g yeast\n")
        // 반죽의 소금을 스푼으로 적었어도 소금물은 반죽 밖이다
        let spoon = prepared("Focaccia\n500g flour\n400g water\n2 tsp fine salt\n5g yeast\n\nBrine\n5g salt\n30g water")
        #expect(spoon.rules.asideLineIndexes == [6, 7, 8])
        let dough = prepared("Flour 500g\nWater 325g\nLevain 100g\n\nBrine\n10g salt\n25g water")
        #expect([dough.rules.input.water, dough.rules.input.salt] == [350, 10])
        #expect(dough.rules.asideLineIndexes.isEmpty)
        #expect(dough.prompt == dough.cleaned)
    }

    @Test("재료 꼴 낱말 아래에 제 액체가 딸린 묶음(시럽)은 통째로 빠진다")
    func ownLiquidBlock() {
        let p = prepared("강력분 500g\n우유 300g\n소금 10g\n이스트 5g\n시럽\n설탕 50g\n물 50g")
        #expect(p.rules.input.water == 0)
        #expect(p.rules.input.liquids.map(\.grams) == [300])
        #expect(p.rules.asideLineIndexes == [4, 5, 6])
        #expect(p.prompt == "강력분 500g\n우유 300g\n소금 10g\n이스트 5g")
    }

    @Test("도구 줄은 빠진다 — 틀·바구니의 크기는 재료가 아니다. 만드는 법 뒤의 도구 줄은 만드는 법이라 남는다")
    func equipmentLines() {
        let fr = prepared("Pain de campagne\nMatériel : cocotte 24 cm, banneton 750 g\nFarine 500 g\nEau 350 g\nSel 10 g\nLevain 100 g")
        #expect(fr.rules.asideLineIndexes == [1])
        #expect(fr.prompt == "Pain de campagne\nFarine 500 g\nEau 350 g\nSel 10 g\nLevain 100 g")
        #expect(fr.rules.methodNote == nil)
        #expect(fr.rules.input.extras.isEmpty)
        let en = prepared("Equipment: 900g loaf tin, Dutch oven\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nMethod\nMix.")
        #expect(en.rules.asideLineIndexes == [0])
        #expect(en.rules.methodNote == "Method\nMix.")
        let late = prepared("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nMethod\nMix.\nEquipment: Dutch oven 24 cm")
        #expect(late.rules.asideLineIndexes.isEmpty)
        #expect(late.prompt == late.cleaned)
    }

    @Test("규칙 파서가 읽지 않은 글(정리하지 않은 글)은 건드리지 않는다")
    func uncleanedTextUntouched() {
        let raw = "Dough\n500g flour\r\n350g water\n\nToppings\n30g sesame seeds"
        let rules = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(raw))
        #expect(!rules.asideLineIndexes.isEmpty)
        // 줄 수가 같으면 그 자리를 뺀다 — CRLF도 한 줄바꿈이라 자리가 맞는다
        #expect(RecipeTextParser.modelInput(raw, excluding: rules) == "Dough\n500g flour\n350g water\n")
    }
}
