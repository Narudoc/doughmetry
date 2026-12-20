import Foundation
import Testing
@testable import DoughmetryCore

/// 웹 recipeParser.test.ts와 케이스·기대값을 동일하게 유지할 것

@Suite("레시피 텍스트 파서 (규칙 기반)")
struct RecipeTextParserTests {
    @Test("표 형식 OCR 텍스트 — 사워도우 바게트 샘플")
    func baguetteSample() {
        let text = """
            G. 사워도우 바게트 (Baguette au levain)
            1. 재료
            재 료 양 (g)
            T65 트레디션 1000
            물 680
            르방 리퀴드 350
            소금 21
            바시나쥬 물 30
            """
        let r = RecipeTextParser.parse(text)
        #expect(r.name == "사워도우 바게트 (Baguette au levain)")
        #expect(r.input.flours.count == 1)
        #expect(r.input.flours[0].grams == 1000)
        #expect(r.input.flours[0].name.contains("T65"))
        #expect(r.input.water == 680)
        #expect(r.input.levain.grams == 350)
        #expect(r.input.levain.hydration == 1.0)
        #expect(r.input.salt == 21)
        #expect(r.input.bassinage == 30)
        #expect(r.matchedLineCount == 5)
        #expect(r.input.extras.isEmpty)  // "1. 재료" 헤더가 재료로 오인되지 않는다
        // 합산 수분율 검증: (680+30+175)/(1000+175) ≈ 75.3%
        let s = computeStats(r.input)
        #expect(abs(s.hydrationPct - (680.0 + 30 + 175) / 1175 * 100) < 1e-9)
    }

    @Test("자유 서술형 + 다중 밀가루 + 이스트·우유")
    func freeForm() {
        let text = """
            캉파뉴
            강력분 700g
            호밀가루 300 g
            물 650
            우유 100
            르방 뒤흐 200
            소금 20
            인스턴트 이스트 4
            호두 80
            총 반죽 무게 2054
            """
        let r = RecipeTextParser.parse(text)
        #expect(r.name == "캉파뉴")
        #expect(r.input.flours.count == 2)
        #expect(r.input.flours[1].grams == 300)
        #expect(r.input.water == 650)
        #expect(r.input.levain.hydration == 0.5)
        #expect(r.input.levain.type == .dur)
        #expect(r.input.yeast == Yeast(type: .instant, grams: 4))
        #expect(r.input.liquids.count == 1)
        #expect(r.input.liquids[0].waterRatio == 0.88)
        #expect(r.input.extras.count == 1)
        #expect(r.input.extras[0].name.contains("호두"))
        // "총 반죽 무게" 줄은 무시된다
        #expect(computeStats(r.input).doughWeight == 700 + 300 + 650 + 100 + 200 + 20 + 4 + 80)
    }

    @Test("천 단위 쉼표와 르방 수분율 % 표기")
    func commaAndPercent() {
        let text = """
            T65 1,000
            물 700
            르방 80% 300
            소금 20
            """
        let r = RecipeTextParser.parse(text)
        #expect(r.input.flours[0].grams == 1000)
        #expect(r.input.levain.grams == 300)
        #expect(abs(r.input.levain.hydration - 0.8) < 1e-9)
    }

    @Test("온도 표기가 있어도 재료 줄이 살아남는다")
    func temperatureAnnotations() {
        let r = RecipeTextParser.parse(
            """
            T65 1000
            물 680 (30°C)
            소금 20 30℃
            르방 리퀴드 200
            """)
        #expect(r.input.water == 680)
        #expect(r.input.salt == 20)
        #expect(r.input.flours[0].grams == 1000)
        #expect(r.matchedLineCount == 4)
    }

    @Test("물엿·시럽은 물이 아니라 기타 재료로 분류된다")
    func syrupNotWater() {
        let r = RecipeTextParser.parse(
            """
            강력분 500
            물 350
            물엿 30
            """)
        #expect(r.input.water == 350)
        #expect(r.input.extras.count == 1)
        #expect(r.input.extras[0].grams == 30)
    }

    @Test("인스타그램 스타일 — kg 단위·@멘션·stiff starter·숫자 선행")
    func instagramStyle() {
        let text = """
            Sun is shinning .... baguettes dough ... #dome action later !
            1kg flour ( @wessexmill )
            350 ferment ( starter stiff )
            730 water
            10 yeast fresh
            20 sea salt
            Large scoop of love or more...
            """
        let r = RecipeTextParser.parse(text)
        #expect(r.input.flours.count == 1)
        #expect(r.input.flours[0].grams == 1000)  // 1kg → 1000g
        #expect(!r.input.flours[0].name.contains("@"))
        #expect(!r.input.flours[0].name.contains("wessexmill"))
        #expect(r.input.levain.grams == 350)
        #expect(r.input.levain.hydration == 0.5)  // stiff starter → 뒤흐
        #expect(r.input.levain.type == .dur)
        #expect(r.input.water == 730)
        #expect(r.input.yeast == Yeast(type: .fresh, grams: 10))
        #expect(r.input.salt == 20)
        #expect(r.input.bassinage == 0)
        #expect(r.input.extras.isEmpty)
        // 첫 줄은 서술문이고, 재료 뒤의 맺음말은 이름이 아니다
        #expect(r.name == nil)
    }

    @Test("kg 표기 변형 — 1.5kg, 1키로, ㎏")
    func kgVariants() {
        let r = RecipeTextParser.parse(
            """
            강력분 1.5kg
            통밀 1키로
            물 1㎏
            소금 30
            """)
        #expect(r.input.flours[0].grams == 1500)
        #expect(r.input.flours[1].grams == 1000)
        #expect(r.input.water == 1000)
        #expect(r.input.salt == 30)
    }

    @Test("한국식 온도 표기 — '30도'가 물 양을 가리지 않는다")
    func koreanTemperature() {
        let a = RecipeTextParser.parse("강력분 500g\n물 350g (30도)\n소금 10g")
        #expect(a.input.water == 350)
        let b = RecipeTextParser.parse("강력분 500g\n물 350g 30도\n소금 10g")
        #expect(b.input.water == 350)
        // '도'로 끝나는 재료명은 건드리지 않는다
        let c = RecipeTextParser.parse("강력분 500\n물 350\n포도 100")
        #expect(c.input.extras.first?.grams == 100)
    }

    @Test("'수분율/hydration' 단어가 있어도 그램이 있는 재료 줄은 살아남는다")
    func hydrationWordOnIngredientLine() {
        let a = RecipeTextParser.parse("강력분 500g\n물 350g\n소금 10g\n르방 150g (수분율 100%)")
        #expect(a.input.levain.grams == 150)
        #expect(a.input.levain.hydration == 1.0)
        #expect(a.matchedLineCount == 4)

        let b = RecipeTextParser.parse("bread flour 500g\nwater 350g\nsalt 10g\n100% hydration starter 150g")
        #expect(b.input.levain.grams == 150)
        #expect(b.input.levain.hydration == 1.0)

        // 그램 없는 통계 줄은 여전히 걸러진다
        let c = RecipeTextParser.parse("강력분 500\n물 350\nHydration: 75%\n수분율 70%")
        #expect(c.matchedLineCount == 2)
    }

    @Test("괄호 안 분해 표기 — '500g (강력 400 + 통밀 100)'은 500g")
    func parenBreakdown() {
        let r = RecipeTextParser.parse("밀가루 500g (강력 400 + 통밀 100)\n물 350g\n소금 10g")
        #expect(r.input.flours.count == 1)
        #expect(r.input.flours[0].grams == 500)
        #expect(r.input.water == 350)
    }

    @Test("슬래시 한 줄 표기 분할 — '강력분 500 / 물 350 / 소금 10 / 르방 100'")
    func slashSeparated() {
        let r = RecipeTextParser.parse("강력분 500 / 물 350 / 소금 10 / 르방 100")
        #expect(r.input.flours.first?.grams == 500)
        #expect(r.input.water == 350)
        #expect(r.input.salt == 10)
        #expect(r.input.levain.grams == 100)
        #expect(r.matchedLineCount == 4)
        // 이름 속 슬래시는 분할하지 않는다
        let b = RecipeTextParser.parse("밀가루(강력/T65) 500g\n물 350")
        #expect(b.input.flours.count == 1)
        #expect(b.input.flours[0].grams == 500)
    }

    @Test("르방 빌드 섹션은 본반죽에 이중 합산되지 않는다")
    func levainBuildSection() {
        let r = RecipeTextParser.parse(
            """
            르방 만들기
            스타터 20g
            밀가루 60g
            물 60g

            본반죽
            밀가루 440g
            물 290g
            소금 9g
            르방 140g
            """)
        #expect(r.input.flours.count == 1)
        #expect(r.input.flours[0].grams == 440)
        #expect(r.input.water == 290)
        #expect(r.input.salt == 9)
        #expect(r.input.levain.grams == 140)
        #expect(r.input.levain.hydration == 1.0)  // 60/60에서 추정
        #expect(computeStats(r.input).doughWeight == 879)
    }

    @Test("빌드 섹션만 있으면 빌드 총량이 르방이 된다")
    func levainBuildOnly() {
        let r = RecipeTextParser.parse("르방 만들기\n스타터 20g\n밀가루 90g\n물 90g")
        #expect(r.input.levain.grams == 200)
        #expect(r.input.levain.hydration == 1.0)
        #expect(r.input.flours.isEmpty)
    }

    @Test("'만드는 법' 이후 서술부는 흡수하지 않는다")
    func methodSectionStops() {
        let r = RecipeTextParser.parse(
            """
            깜빠뉴
            강력분 500g
            물 350g
            소금 10g
            르방 100g

            만드는 법
            물 340g에 르방을 풀어주세요
            밀가루와 소금을 넣고 30분 휴지
            나머지 물 10g을 넣고 2분 믹싱
            """)
        #expect(r.name == "깜빠뉴")
        #expect(r.input.flours.first?.grams == 500)
        #expect(r.input.water == 350)
        #expect(r.input.salt == 10)
        #expect(r.input.levain.grams == 100)
        #expect(r.matchedLineCount == 4)
    }

    @Test("괄호 속 '~니다' 메모는 재료 줄을 지우지 않는다")
    func politeNoteInParens() {
        let r = RecipeTextParser.parse(
            """
            강력분 500g
            물 350g (나눠 넣습니다)
            소금 10g (취향껏 줄여도 됩니다)
            르방 100g (전날 밤 리프레시합니다)
            물 340g에 르방을 풀어주세요
            (반죽이 매끈해질 때까지 치댑니다)
            """)
        #expect(r.input.water == 350)
        #expect(r.input.salt == 10)
        #expect(r.input.levain.grams == 100)
        // 괄호 밖 서술문과 괄호뿐인 서술문은 여전히 건너뛴다 (괄호뿐인 줄이 제목으로 잡히지도 않는다)
        #expect(r.matchedLineCount == 4)
        #expect(r.name == nil)
    }

    @Test("조절수·조정수는 바시나주로 분류된다")
    func adjustmentWater() {
        let r = RecipeTextParser.parse("강력분 500g\n물 320g\n조절수 30g\n소금 10g\n르방 100g")
        #expect(r.input.water == 320)
        #expect(r.input.bassinage == 30)
        let s = computeStats(r.input)
        #expect(abs(s.hydrationPct - (320.0 + 30 + 50) / 550 * 100) < 1e-9)
    }

    @Test("재료가 없으면 matchedLineCount 0")
    func nothingMatched() {
        let r = RecipeTextParser.parse("오늘의 일기\n빵을 굽고 싶다")
        #expect(r.matchedLineCount == 0)
    }
}

/// 웹과 ICU 의미를 맞춘 회귀 케이스 — 적대적 검증 워크플로에서 발견된 차이들
@Suite("플랫폼 패리티 회귀")
struct RecipeTextParserParityTests {
    @Test("'lait fermenté'는 르방이 아니라 우유다 (유니코드 단어 경계)")
    func laitFermente() {
        let r = RecipeTextParser.parse("farine T80 450g\neau 340g\nsel 9g\nlait fermenté 250g")
        #expect(r.input.levain.grams == 0)
        #expect(r.input.liquids.count == 1)
        #expect(r.input.liquids.first?.grams == 250)
        #expect(r.input.liquids.first?.waterRatio == 0.88)
        #expect(r.input.flours.first?.grams == 450)
        #expect(r.input.water == 340)
    }

    @Test("'pâte fermentée'는 기타 재료로 분류된다 (iOS와 동일)")
    func pateFermentee() {
        let r = RecipeTextParser.parse("farine T80 450g\neau 340g\nsel 9g\npâte fermentée 150g")
        #expect(r.input.levain.grams == 0)
        #expect(r.input.extras.count == 1)
        #expect(r.input.extras.first?.grams == 150)
    }

    @Test("문자가 붙은 T번호('밀T65')는 밀가루 판정하지 않는다")
    func attachedT() {
        let r = RecipeTextParser.parse("밀T65 500g\n물 350")
        #expect(r.input.flours.isEmpty)
        #expect(r.input.extras.first?.grams == 500)
        #expect(r.input.water == 350)
    }

    @Test("아포스트로피 뒤 eau는 물이고, 문자에 붙은 dur·IDY는 낱말이 아니다 (iOS 17 단어 경계)")
    func apostropheAndAttachedWords() {
        for line in ["350 g d'eau", "350 g d’eau", "l'eau 350g"] {
            let r = RecipeTextParser.parse("farine T65 500g\n\(line)\nsel 10g")
            #expect(r.input.water == 350, "\(line)")
            #expect(r.input.extras.isEmpty, "\(line)")
            #expect(r.matchedLineCount == 3, "\(line)")
        }
        let dur = RecipeTextParser.parse("강력분 500g\n물 350g\n르방dur 200")
        #expect(dur.input.levain.grams == 200)
        #expect(dur.input.levain.hydration == 1.0)
        #expect(!dur.levainHydrationExplicit)
        let idy = RecipeTextParser.parse("강력분 500g\n물 350g\n이스트IDY 3g")
        #expect(idy.input.yeast == Yeast(type: .fresh, grams: 3))
    }

    @Test("대문자 I 키워드는 기기 지역과 무관하게 읽는다 (터키어 로캘의 I → ı)")
    func capitalIKeywords() {
        let r = RecipeTextParser.parse(
            "BREAD FLOUR 500G\nWATER 350G\nLIQUID LEVAIN 100G\nMILK 50G\nInstant yeast 2G\nSALT 10G")
        #expect(r.input.flours.map(\.grams) == [500])
        #expect(r.input.water == 350)
        #expect(r.input.levain.grams == 100)
        #expect(r.levainHydrationExplicit)
        #expect(r.input.liquids.map(\.waterRatio) == [0.88])
        #expect(r.input.yeast == Yeast(type: .instant, grams: 2))
        #expect(r.input.salt == 10)
        #expect(r.input.extras.isEmpty)
    }

    @Test("U+2028·단독 \\r 개행도 줄로 분리된다")
    func newlines() {
        let a = RecipeTextParser.parse("강력분 500\u{2028}물 350g\u{2028}소금 10g")
        #expect(a.input.flours.first?.grams == 500)
        #expect(a.input.water == 350)
        #expect(a.input.salt == 10)
        #expect(a.matchedLineCount == 3)
        let b = RecipeTextParser.parse("강력분 500\r물 350g\r소금 10g")
        #expect(b.input.water == 350)
        #expect(b.input.salt == 10)
    }

    @Test("이모지 한 글자 줄은 제목이 되지 않는다 (자소 기준 길이)")
    func emojiTitle() {
        let r = RecipeTextParser.parse("🥖\n깜빠뉴\n강력분 500\n물 350")
        #expect(r.name == "깜빠뉴")
    }

    @Test("'르방 100g (20%)'의 베이커스 퍼센트는 수분율로 오독하지 않는다")
    func bakersPercent() {
        let r = RecipeTextParser.parse("강력분 500\n물 350\n르방 100g (20%)")
        #expect(r.input.levain.grams == 100)
        #expect(r.input.levain.hydration == 1.0)
        #expect(r.input.levain.type == .liquide)
    }

    @Test("르방 빌드 섹션의 물엿은 수분율 추정에 들어가지 않는다")
    func buildSyrup() {
        let r = RecipeTextParser.parse("르방 만들기\n밀가루 100\n물엿 100\n물 50")
        #expect(r.input.levain.grams == 250)  // 총량에는 포함
        #expect(r.input.levain.hydration == 0.5)  // 50/100 — 물엿 제외
    }

    @Test("'총량 950g' 합계 줄은 유령 재료가 되지 않는다")
    func totalAmountLine() {
        let r = RecipeTextParser.parse("강력분 500\n물 350\n총량 950g")
        #expect(r.input.extras.isEmpty)
        #expect(r.matchedLineCount == 2)
    }

    @Test("시간 표기(6시간·30분)는 그램으로 합산되지 않는다")
    func durations() {
        let build = RecipeTextParser.parse("르방 만들기\n스타터 20g\n밀가루 90g\n물 90g\n실온 6시간 발효")
        #expect(build.input.levain.grams == 200)  // 6이 더해지면 206
        #expect(build.input.levain.hydration == 1.0)
        let main = RecipeTextParser.parse("강력분 500\n물 350\n벌크 발효 4시간")
        #expect(main.matchedLineCount == 2)
        #expect(main.input.extras.isEmpty)
    }

    @Test("'물 100g + 50g' 합산 표기는 더해서 계산한다")
    func plusSum() {
        let r = RecipeTextParser.parse("강력분 500\n물 100g + 50g\n소금 10")
        #expect(r.input.water == 150)
        // 괄호 분해 표기는 여전히 바깥 값 하나만
        let b = RecipeTextParser.parse("밀가루 500g (강력 400 + 통밀 100)\n물 350g")
        #expect(b.input.flours.first?.grams == 500)
    }

    @Test("NFD로 분해된 텍스트도 NFC 정규화 후 파싱된다")
    func nfd() {
        let r = RecipeTextParser.parse("강력분 500\n물 350".decomposedStringWithCanonicalMapping)
        #expect(r.input.water == 350)
        #expect(r.input.flours.first?.grams == 500)
    }

    @Test("CRLF는 줄바꿈 하나로 정리된다")
    func crlf() {
        #expect(RecipeTextParser.cleanForParsing("강력분 500\r\n물 350") == "강력분 500\n물 350")
        let r = RecipeTextParser.parse("강력분 500\r\n물 350\r\n소금 10")
        #expect(r.matchedLineCount == 3)
    }

    @Test("르방 빌드 섹션의 'gâteau'는 물(eau)이 아니다")
    func buildGateau() {
        let r = RecipeTextParser.parse("르방 만들기\n밀가루 100\n물 100\ngâteau 50")
        #expect(r.input.levain.grams == 250)
        #expect(r.input.levain.hydration == 1.0)
    }

    @Test("글자에 붙은 VS16·키캡 테두리는 걷어낸다 (iOS는 앞 글자와 한 자소로 묶는다)")
    func strayVariationSelectors() {
        for salt in ["소금\u{FE0F} 10g", "소금\u{20E3} 10g", "소금\u{FE0F}\u{20E3} 10g"] {
            #expect(RecipeTextParser.cleanForParsing(salt) == "소금 10g", "\(salt)")
            for r in [
                RecipeTextParser.parse(RecipeTextParser.cleanForParsing("강력분 500g\n물 350g\n\(salt)")),
                RecipeTextParser.parse("강력분 500g\n물 350g\n\(salt)"),
            ] {
                #expect(r.input.salt == 10, "\(salt)")
                #expect(r.input.extras.isEmpty, "\(salt)")
            }
        }
        #expect(RecipeTextParser.cleanForParsing("Levain\u{FE0F} liquide 200g") == "Levain liquide 200g")
        // 이모지·키캡 바탕 뒤의 VS16은 그대로 — 키캡 번호는 여전히 걷힌다
        #expect(RecipeTextParser.cleanForParsing("❤️ 캄파뉴\n✔️ 재료") == "❤️ 캄파뉴\n✔️ 재료")
        #expect(
            RecipeTextParser.cleanForParsing("1️⃣ 르방 만들기\n#️⃣ 물 300g\n🔟️ 소금 10g")
                == "르방 만들기\n물 300g\n소금 10g")
        #expect(RecipeTextParser.cleanForParsing("강력분 500\u{FE0F}g") == "강력분 500g")
        #expect(RecipeTextParser.parse("비가 20\u{FE0F}g").input.levain.grams == 20)
        // CRLF 뒤에 VS16·키캡 테두리가 붙어도 한 줄바꿈이다
        #expect(RecipeTextParser.cleanForParsing("소금 10g\r\n\u{FE0F}물 350g") == "소금 10g\n물 350g")
        // 분해 한글 음절 속에 끼인 VS16을 걷어내면 다시 한 음절로 합친다
        #expect(RecipeTextParser.cleanForParsing("\u{1106}\u{116E}\u{FE0F}\u{11AF} 350") == "물 350")
        let w = RecipeTextParser.parse("강력분 500\n\u{1106}\u{116E}\u{FE0F}\u{11AF} 350")
        #expect(w.input.water == 350)
        #expect(w.input.extras.isEmpty)
        let f = RecipeTextParser.parse(
            "\u{1100}\u{1161}\u{FE0F}\u{11BC}\u{1105}\u{1167}\u{11A8}\u{1107}\u{116E}\u{11AB} 500\n물 350")
        #expect(f.input.flours.map(\.name) == ["강력분"])
    }

    @Test("가수·가수율·수화율로 밝힌 수분율은 물의 %다 — 그 줄은 % 재료가 아니다 (줄 끝에 이모지가 붙어도)")
    func hydrationWordLines() {
        let cases: [(String, Double, Double)] = [
            ("강력분 500g\n가수 75%\n소금 2%\n르방 20%", 375, 0),
            ("강력분 500g\n수화율 75% ❤️\n소금 2%\n르방 20%", 375, 0),
            ("밀가루 500g🔥\n가수율 80% ❤️\n소금 2%\n이스트 0,5%", 400, 2.5),
        ]
        for (text, water, yeast) in cases {
            let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
            #expect(r.input.flours.map(\.grams) == [500], "\(text)")
            #expect(
                [r.input.water, r.input.salt, r.input.levain.grams, r.input.yeast.grams]
                    == [water, 10, yeast == 0 ? 100 : 0, yeast], "\(text)")
            #expect(r.input.extras.isEmpty, "\(text)")
        }
    }
}

/// 가져오기 오인식 회귀 — 리뷰에서 재현된 실사용 입력들
@Suite("가져오기 오인식 회귀")
struct RecipeTextParserImportRegressionTests {
    @Test("베이커스 % 표의 르방 %는 수분율이 아니다")
    func bakersPercentTable() {
        let a = RecipeTextParser.parse(
            "Bread flour 450g (90%) / Whole wheat 50g (10%) / Water 375g (75%) / Starter 100g (20%) / Salt 10g (2%)")
        #expect(a.input.levain.grams == 100)
        #expect(a.input.levain.hydration == 1.0)
        #expect(a.input.levain.type == .liquide)
        #expect(a.levainHydrationExplicit == false)
        #expect(abs(computeStats(a.input).hydrationPct - 425.0 / 550 * 100) < 1e-9)
        let b = RecipeTextParser.parse("강력분 1000g 100% / 물 700g 70% / 르방 200g 20% / 소금 20g 2%")
        #expect(b.input.levain.hydration == 1.0)
        #expect(abs(computeStats(b.input).hydrationPct - 800.0 / 1100 * 100) < 1e-9)
        let c = RecipeTextParser.parse("강력분 500\n물 350\n르방 20% 100g")
        #expect(c.input.levain.grams == 100)
        #expect(c.input.levain.hydration == 1.0)
    }

    @Test("levainHydrationExplicit — 텍스트가 밝힌 르방 수분율만 true")
    func hydrationExplicitFlag() {
        #expect(RecipeTextParser.parse("강력분 500\n물 350\n르방 리퀴드 200").levainHydrationExplicit)
        #expect(RecipeTextParser.parse("강력분 500\n물 350\n르방 뒤흐 200").levainHydrationExplicit)
        #expect(RecipeTextParser.parse("강력분 500\n물 350\n르방 80% 300").levainHydrationExplicit)
        #expect(!RecipeTextParser.parse("강력분 500\n물 350\n르방 200").levainHydrationExplicit)
        let build = RecipeTextParser.parse("르방 만들기\n스타터 20g\n밀가루 100g\n물 50g")
        #expect(build.input.levain.hydration == 0.5)
        #expect(!build.levainHydrationExplicit)
    }

    @Test("'만드는 방법'·'순서'·'Steps' 헤더도 서술부 파싱을 멈춘다")
    func methodHeaderVariants() {
        let steps = [
            "1. 물 350g에 르방 100g을 넣고 섞어줍니다",
            "2. 강력분 500g을 넣고 섞어요",
            "3. 소금 10g을 넣고 30분 뒤 폴딩",
        ]
        for header in ["만드는 방법", "순서"] {
            let r = RecipeTextParser.parse(
                (["깜빠뉴", "강력분 500g", "물 350g", "르방 100g", "소금 10g", "", header] + steps)
                    .joined(separator: "\n"))
            #expect(r.input.flours.count == 1)
            #expect(r.input.salt == 10)
            #expect(r.input.levain.grams == 100)
            #expect(computeStats(r.input).doughWeight == 960)
        }
        let en = RecipeTextParser.parse(
            """
            Country loaf
            Bread flour 500g
            Water 350g
            Levain 100g
            Salt 10g

            Steps
            1. Mix water 350g with levain 100g
            2. Add bread flour 500g and mix
            """)
        #expect(computeStats(en.input).doughWeight == 960)
    }

    @Test("합계·분할 줄은 유령 재료가 되지 않는다")
    func totalLines() {
        for total in [
            "총반죽무게 960g",
            "반죽 무게 960g",
            "전체 반죽 960g",
            "계 960",
            "총량 960g",
            "분할 480g x 2",
            "반죽 4분할 240g",
            "- 총량 960g",
            "• 총반죽무게 960g",
            "반죽 총 무게 960g",
            "반죽 총량 960g",
            "반죽총중량 960g",
            "밀가루 총 500g",
            "(합계 960g)",
            "(Total 960g)",
            "(총 반죽 960g)",
            "재료 (총 960g)",
            "재료 (합계 960g)",
            "Ingredients (total 960g)",
            "반죽 (총 960g)",
        ] {
            let r = RecipeTextParser.parse("강력분 500g\n물 350g\n르방 100g\n소금 10g\n\(total)")
            #expect(r.input.extras.isEmpty)
            #expect(r.matchedLineCount == 4)
            #expect(computeStats(r.input).doughWeight == 960)
        }
    }

    @Test("괄호 안 '총' 부연은 재료 줄을 지우지 않는다")
    func totalInsideParens() {
        let a = RecipeTextParser.parse("강력분 1000g\n물 700g (총 수분율 75%)\n소금 20g")
        #expect(a.input.water == 700)
        #expect(a.matchedLineCount == 3)
        let b = RecipeTextParser.parse("강력분 1000g\n물 700g\n소금 20g (총 밀가루 대비 2%)")
        #expect(b.input.salt == 20)
        let c = RecipeTextParser.parse("강력분 500g\n물 350g\n르방 100g (총 수분율 75%)\n소금 10g")
        #expect(c.input.levain.grams == 100)
        #expect(c.input.levain.hydration == 1.0)  // 반죽 전체의 %는 르방 수분율이 아니다
        #expect(!c.levainHydrationExplicit)
        #expect(c.matchedLineCount == 4)
        for note in ["(total hydration 75%)", "(hydratation totale 75%)"] {
            let d = RecipeTextParser.parse("강력분 500g\n물 350g\n르방 100g \(note)\n소금 10g")
            #expect(d.input.levain.grams == 100)
            #expect(d.input.levain.hydration == 1.0)
            #expect(!d.levainHydrationExplicit)
        }
    }

    @Test("컵·스푼 표기는 괄호 안 그램을 쓴다")
    func cupsWithGrams() {
        let r = RecipeTextParser.parse(
            "3 3/4 cups (450g) bread flour / 1 1/2 cups (340g) water / 1/2 cup (113g) starter / 2 tsp (12g) salt")
        #expect(r.input.flours.count == 1)
        #expect(r.input.flours.first?.grams == 450)
        #expect(r.input.flours.first?.name == "bread flour")
        #expect(r.input.water == 340)
        #expect(r.input.levain.grams == 113)
        #expect(r.input.salt == 12)
        #expect(r.matchedLineCount == 4)
    }

    @Test("개수·oz·분수·ml 단위를 그램으로 오독하지 않는다")
    func unitKinds() {
        let eggs = RecipeTextParser.parse("강력분 500g\n물 350g\n2 large eggs (100g)")
        #expect(eggs.input.liquids.count == 1)
        #expect(eggs.input.liquids.first?.grams == 100)
        #expect(eggs.input.liquids.first?.name == "eggs")
        let oz = RecipeTextParser.parse("Bread flour 17.6 oz\nWater 350g")
        #expect(abs((oz.input.flours.first?.grams ?? 0) - 17.6 * 28.349523125) < 1e-9)
        #expect(oz.input.flours.first?.name == "Bread flour")
        let half = RecipeTextParser.parse("강력분 500g\n물 350g\n이스트 1/2")
        #expect(half.input.yeast.grams == 0.5)
        let milk = RecipeTextParser.parse("강력분 500g\n물 350g\n우유 200ml")
        #expect(milk.input.liquids.first?.name == "우유")
        #expect(milk.input.liquids.first?.grams == 200)
        let times = RecipeTextParser.parse("강력분 500g x 2\n물 350g")
        #expect(times.input.flours.first?.grams == 500)
        // 개수만 있는 줄은 그램이 아니다
        let count = RecipeTextParser.parse("강력분 500g\n물 350g\n계란 2개")
        #expect(count.input.liquids.isEmpty)
        #expect(count.matchedLineCount == 2)
    }

    @Test("범위·두 배합 표기('350/370g')는 분수가 아니다")
    func slashRanges() {
        #expect(RecipeTextParser.parse("강력분 500g\n물 350/370g").input.water == 370)
        let fr = RecipeTextParser.parse("Eau 350/370 g\nFarine T65 500 g")
        #expect(fr.input.water == 370)
        #expect(fr.input.flours.first?.grams == 500)
        #expect(RecipeTextParser.parse("강력분 250/500g\n물 350g").input.flours.first?.grams == 500)
        #expect(RecipeTextParser.parse("강력분 500g\n물 350g\n이스트 1/2").input.yeast.grams == 0.5)
    }

    @Test("파운드·온스 복합 표기('1 lb 2 oz')는 한 수량")
    func poundsAndOunces() {
        let expected = 453.59237 + 2 * 28.349523125
        // 미터법 무게가 함께 적혀 있으면 환산값이 아니라 적힌 g을 쓴다
        let a = RecipeTextParser.parse("Bread flour 1 lb 2 oz (510g)\nWater 350g")
        #expect(a.input.flours.first?.grams == 510)
        let both = RecipeTextParser.parse("500g / 17.6 oz bread flour\n350g / 12.3 oz water")
        #expect(both.input.flours.map(\.name) == ["bread flour"])
        #expect(both.input.flours.map(\.grams) == [500])
        #expect(a.input.flours.first?.name == "Bread flour")
        let b = RecipeTextParser.parse("Bread flour 1 pound 2 ounces\nWater 350g")
        #expect(abs((b.input.flours.first?.grams ?? 0) - expected) < 1e-9)
    }

    @Test("프랑스식 kg 소수 쉼표 — '0,700 kg'은 700g")
    func frenchKgDecimalComma() {
        let r = RecipeTextParser.parse(
            "Farine T65 1,000 kg\nEau 0,700 kg\nLevain liquide 0,200 kg\nSel 0,020 kg")
        #expect(r.input.flours.first?.grams == 1000)
        #expect(r.input.water == 700)
        #expect(r.input.levain.grams == 200)
        #expect(r.input.salt == 20)
    }

    @Test("공백 천 단위 구분 — '1 000 g'")
    func spaceThousands() {
        for sep in [" ", "\u{00A0}", "\u{202F}"] {
            let r = RecipeTextParser.parse("Farine T65 1\(sep)000 g\nEau 700 g")
            #expect(r.input.flours.first?.grams == 1000)
            #expect(r.input.flours.first?.name == "Farine T65")
            #expect(r.input.water == 700)
        }
        let gr = RecipeTextParser.parse("Farine T65 1 000 gr\nEau 700 gr\nSel 20 gr")
        #expect(gr.input.flours.first?.grams == 1000)
        #expect(gr.input.salt == 20)
        #expect(gr.matchedLineCount == 3)
        #expect(RecipeTextParser.parse("Farine 1 000 grammes\nEau 700 grammes").input.flours.first?.grams == 1000)
        #expect(RecipeTextParser.parse("Eau 1 000 ml\nFarine 1 500 g").input.water == 1000)
    }

    @Test("공백 천 단위는 앞의 형번·% 열 수를 붙이지 않는다")
    func spaceThousandsNeighbors() {
        let type = RecipeTextParser.parse("Farine type 65 500 g\nEau 350 g")
        #expect(type.input.flours.first?.grams == 500)
        let table = RecipeTextParser.parse("Farine 100 500 g\nEau 70 350 g\nLevain 20 100 g\nSel 2 10 g")
        #expect(table.input.flours.first?.grams == 500)
        #expect(table.input.water == 350)
        #expect(table.input.levain.grams == 100)
        #expect(table.input.salt == 10)
    }

    @Test("kg 열 표의 단위 없는 소수 쉼표 — '0,700'은 '1,000'과 같은 배율")
    func kgColumnTable() {
        let r = RecipeTextParser.parse(
            "Ingrédients Quantité (kg)\nFarine T65 1,000\nEau 0,700\nLevain liquide 0,200\nSel 0,020")
        #expect(r.input.flours.first?.grams == 1000)
        #expect(r.input.water == 700)
        #expect(r.input.levain.grams == 200)
        #expect(r.input.salt == 20)
    }

    @Test("컵·스푼·개수만 있는 줄은 섹션 헤더가 되지 않는다")
    func measureOnlyLines() {
        let starter = RecipeTextParser.parse("스타터 2큰술 (리프레시 후 사용)\n강력분 500g\n물 350g\n소금 10g")
        #expect(starter.input.flours.first?.grams == 500)
        #expect(starter.input.water == 350)
        #expect(starter.input.salt == 10)
        #expect(starter.input.levain.grams == 0)
        let order = RecipeTextParser.parse("강력분 500\n물 350\n소금 1작은술 (넣는 순서 주의)\n르방 100")
        #expect(order.input.levain.grams == 100)
        // 괄호 속 개수는 분량 표기 — 섹션 머리글은 그대로 인식한다
        let servings = RecipeTextParser.parse(
            "르방 만들기\n르방 20g\n밀가루 50g\n물 50g\n본반죽 (빵 2개 분량)\n강력분 500g\n물 350g\n소금 10g")
        #expect(servings.input.flours.first?.grams == 500)
        #expect(servings.input.water == 350)
        #expect(servings.input.salt == 10)
        #expect(servings.input.levain.grams == 120)
    }

    @Test("르방 표기 변형 — 르뱅·Leaven·뒤르")
    func levainSpellings() {
        let a = RecipeTextParser.parse("강력분 500g\n물 350g\n르뱅 100g\n소금 10g")
        #expect(a.input.levain.grams == 100)
        #expect(a.input.extras.isEmpty)
        let tartine = RecipeTextParser.parse(
            "Leaven 200g\nBread flour 900g\nWhole wheat flour 100g\nWater 750g\nSalt 20g")
        #expect(tartine.input.levain.grams == 200)
        #expect(tartine.input.levain.flourName == nil)
        #expect(tartine.input.extras.isEmpty)
        #expect(abs(computeStats(tartine.input).hydrationPct - 850.0 / 1100 * 100) < 1e-9)
        let dur = RecipeTextParser.parse("강력분 500g\n물 350g\n르방 뒤르 150g")
        #expect(dur.input.levain.hydration == 0.5)
    }

    @Test("'leavening'·'르뱅쿠키'는 르방이 아니다")
    func notLevain() {
        let a = RecipeTextParser.parse("강력분 500g\n물 350g\nleavening 5g")
        #expect(a.input.levain.grams == 0)
        #expect(a.input.extras.count == 1)
        let cookie = RecipeTextParser.parse("르뱅쿠키 만들기\n박력분 200g\n버터 100g\n초코칩 80g")
        #expect(cookie.name == "르뱅쿠키 만들기")
        #expect(cookie.input.levain.grams == 0)
        #expect(cookie.input.flours.count == 1)
        #expect(cookie.input.flours.first?.grams == 200)
        #expect(cookie.input.extras.count == 2)
    }

    @Test("부분 문자열 오분류 — unsalted·곡물·식물성·durum·IDY·코코아가루")
    func substringMisclassification() {
        let butter = RecipeTextParser.parse("Bread flour 500g\nWater 350g\nUnsalted butter 60g\nSalt 9g")
        #expect(butter.input.salt == 9)
        #expect(butter.input.extras.map(\.name) == ["Unsalted butter"])
        #expect(butter.input.extras.map(\.grams) == [60])
        let grain = RecipeTextParser.parse("강력분 500\n물 380\n곡물 믹스 80\n식물성 오일 20\n소금 10")
        #expect(grain.input.water == 380)
        #expect(grain.input.extras.count == 2)
        let durum = RecipeTextParser.parse("T65 500g\nwater 350g\nDurum levain 100g")
        #expect(durum.input.levain.grams == 100)
        #expect(durum.input.levain.hydration == 1.0)
        let idy = RecipeTextParser.parse("T65 500g\nwater 350g\nIDY 3g")
        #expect(idy.input.yeast == Yeast(type: .instant, grams: 3))
        let cocoa = RecipeTextParser.parse("강력분 500g\n물 350g\n코코아가루 30g")
        #expect(cocoa.input.flours.count == 1)
        #expect(cocoa.input.extras.first?.grams == 30)
    }

    @Test("'@75%'는 멘션이 아니라 르방 수분율이다")
    func atPercent() {
        let r = RecipeTextParser.parse("T65 500g\nwater 350g\nLevain 150g @75%")
        #expect(r.input.levain.hydration == 0.75)
        #expect(RecipeTextParser.cleanForParsing("Levain 150g @75%") == "Levain 150g @75%")
        #expect(RecipeTextParser.cleanForParsing("flour @7thbakery 500g") == "flour  500g")
    }

    @Test("숫자가 앞서는 초코칩·분유는 시간 표기로 지우지 않는다")
    func numberFirstIngredients() {
        let chips = RecipeTextParser.parse("강력분 500\n물 350\n르방 100\n50 초코칩")
        #expect(chips.input.extras.map(\.name) == ["초코칩"])
        #expect(chips.input.extras.map(\.grams) == [50])
        #expect(chips.name == nil)
        #expect(chips.matchedLineCount == 4)
        let milk = RecipeTextParser.parse("강력분 500\n물 350\n20 분유")
        #expect(milk.input.extras.map(\.name) == ["분유"])
        #expect(milk.input.extras.map(\.grams) == [20])
        let more = RecipeTextParser.parse("강력분 500\n물 350\n100 초코칩")
        #expect(more.input.extras.map(\.name) == ["초코칩"])
        #expect(more.input.extras.map(\.grams) == [100])
        #expect(more.matchedLineCount == 3)
    }

    @Test("시간 표기만 남은 공정 줄은 재료도 제목도 아니다")
    func durationOnlyLines() {
        let rest = RecipeTextParser.parse("강력분 500\n물 350\n30분간 휴지")
        #expect(rest.input.extras.isEmpty)
        #expect(rest.matchedLineCount == 2)
        #expect(rest.name == nil)
        #expect(RecipeTextParser.parse("강력분 500\n물 350\n오토리즈 30분").name == nil)
        #expect(RecipeTextParser.parse("강력분 500\n물 350\n벌크 발효 4시간").name == nil)
        let build = RecipeTextParser.parse("르방 만들기\n스타터 20g\n밀가루 90g\n물 90g\n30분마다 저어주기")
        #expect(build.input.levain.grams == 200)
        let levain = RecipeTextParser.parse("강력분 500g\n물 350g\n르방 100g 12시간\n소금 10g")
        #expect(levain.input.levain.grams == 100)
    }

    @Test("차수·범위 표기가 남은 공정 줄은 재료가 아니다")
    func ordinalProcessLines() {
        let r = RecipeTextParser.parse(
            "캄파뉴\n강력분 500g\n물 350g\n소금 10g\n르방 100g\n1차 발효 3~4시간\n3회 폴딩")
        #expect(r.name == "캄파뉴")
        #expect(r.input.extras.isEmpty)
        #expect(r.matchedLineCount == 4)
        let en = RecipeTextParser.parse(
            "Sourdough\n500 g flour\n350 g water\n10 g salt\n100 g starter (100% hydration)\n1차 발효 4시간")
        #expect(en.input.extras.isEmpty)
        #expect(en.matchedLineCount == 4)
        let more = RecipeTextParser.parse(
            "강력분 500g\n물 350g\n르방 100g\n2차발효 1～2시간\n30분 간격으로 폴딩 3~4회\n2번째 접기\nBulk ferment 3-4 hours")
        #expect(more.input.extras.isEmpty)
        #expect(more.input.levain.grams == 100)
        #expect(more.matchedLineCount == 3)
        // 띄어 쓴 대시는 범위가 아니다 — 앞의 단위 없는 재료 양을 지우지 않는다
        #expect(RecipeTextParser.parse("강력분 500\n물 350 - 30분 후 투입").input.water == 350)
        let only = RecipeTextParser.parse("1차 발효")
        #expect(only.name == nil)
        #expect(only.matchedLineCount == 0)
        let tea = RecipeTextParser.parse("강력분 500g\n물 350g\n녹차 가루 10g\n말차 5g")
        #expect(tea.input.extras.map(\.name) == ["녹차 가루", "말차"])
        #expect(tea.input.extras.map(\.grams) == [10, 5])
    }

    @Test("시간 약어('Bulk 4h', 'Pointage 3h30')는 그램이 아니다")
    func hourAbbreviations() {
        let fr = RecipeTextParser.parse(
            "farine T65 500g\neau 350g\nsel 10g\nlevain 100g\nMix and fold. Bulk 4h.\nPointage 3h30 à 24°C\nApprêt 1h\nPousse 2 H\nPointage 2 h 30 à 24 °C\nApprêt 1 h 15\nRepos 3 heures\nCuisson 45 mn")
        #expect(fr.input.extras.isEmpty)
        #expect(fr.input.levain.grams == 100)
        #expect(fr.matchedLineCount == 4)
        #expect(fr.name == nil)
        #expect(computeStats(fr.input).doughWeight == 960)
        // 숫자 뒤 h로 시작하는 낱말은 시간이 아니다
        let nuts = RecipeTextParser.parse("farine 500g\neau 350g\n50 hazelnuts\nnoisettes 2 hachées 30g")
        #expect(nuts.input.extras.map(\.name) == ["hazelnuts", "noisettes hachées"])
        #expect(nuts.input.extras.map(\.grams) == [50, 30])
    }

    @Test("키캡 번호(1️⃣ …)는 수량이 아니라 섹션·단계 번호다")
    func keycapNumbers() {
        let r = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "🥖 캄파뉴\n1️⃣ 르방 만들기\n스타터 20g\n밀가루 100g\n물 100g\n2️⃣ 본반죽\n강력분 450g\n물 300g\n소금 10g\n"
                    + "3️⃣ 만드는 방법\n물 300g에 르방을 풀고 섞어요\n강력분 450g을 넣고 섞어요"))
        #expect(r.input.flours.map(\.name) == ["강력분"])
        #expect(r.input.flours.map(\.grams) == [450])
        #expect(r.input.water == 300)
        #expect(r.input.salt == 10)
        #expect(r.input.levain.grams == 220)
        #expect(r.input.levain.hydration == 1.0)
        #expect(r.input.extras.isEmpty)
        #expect(r.matchedLineCount == 6)
        let short = RecipeTextParser.parse("캄파뉴\n1️⃣ 강력분 450\n2️⃣ 물 300\n3️⃣ 르방\n4️⃣ 소금 10")
        #expect(short.input.flours.map(\.name) == ["강력분"])
        #expect(short.input.levain.grams == 0)
        #expect(
            RecipeTextParser.cleanForParsing("1️⃣ 르방 만들기\n2️⃣. 본반죽\n🔟 소금 10g\n#️⃣ 물 300g")
                == "르방 만들기\n본반죽\n소금 10g\n물 300g")
        // 숫자 뒤 VS16이 숫자를 끊지 않는다 — 양쪽 모두 코드포인트 단위로 토큰화
        #expect(RecipeTextParser.parse("강력분 500\u{FE0F}g\n물 350g").input.flours.first?.grams == 500)
    }

    @Test("줄 앞 소수 수량('1.5 kg', '10.5g')은 목록 번호로 떼지 않는다")
    func leadingDecimalAmounts() {
        let r = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "Loaf\n1.5 kg bread flour\n1050g water\n300g levain\n10.5g salt\n2.5g instant yeast"))
        #expect(r.input.flours.map(\.name) == ["bread flour"])
        #expect(r.input.flours.map(\.grams) == [1500])
        #expect(r.input.water == 1050)
        #expect(r.input.levain.grams == 300)
        #expect(r.input.salt == 10.5)
        #expect(r.input.yeast.grams == 2.5)
        // 숫자가 바로 붙지 않은 진짜 목록 번호는 여전히 뗀다
        let listed = RecipeTextParser.parse("Loaf\n1. 500g bread flour\n2) 350g water\n3.소금 10g")
        #expect(listed.input.flours.map(\.grams) == [500])
        #expect(listed.input.water == 350)
        #expect(listed.input.salt == 10)
    }
}

/// 웹 recipeParser.test.ts의 'SNS 캡션·앱 배합표 가져오기'와 케이스·기대값을 동일하게 유지할 것
@Suite("SNS 캡션·앱 배합표 가져오기")
struct RecipeImportTextTests {
    static let caption = """
        🍞 무화과 호두 캄파뉴 (2개 분량)
        오늘은 르방 리퀴드로 구운 캄파뉴 레시피 공유해요 🙌

        ✔️ 재료
        강력분 400g
        통밀가루 100g
        물 340g (+ 바시나주 25g)
        르방 100g
        소금 10g
        건무화과 80g
        호두 60g

        ✔️ 과정
        1. 오토리즈 1시간
        2. 르방, 소금 넣고 믹싱 후 바시나주
        3. 1차 발효 4시간 (30분 간격 폴딩 3회)
        4. 성형 후 냉장 12시간
        5. 250도 예열, 230도 40분

        #사워도우 #캄파뉴 #천연발효빵 #홈베이킹 @bakery_kim
        """

    @Test("물 줄의 바시나주 부연은 물과 바시나주로 나눈다")
    func bassinageClause() {
        func parse(_ water: String) -> ParsedRecipeText {
            RecipeTextParser.parse("강력분 500g\n\(water)\n르방 100g\n소금 10g")
        }
        for line in [
            "물 340g (+ 바시나주 25g)", "물 340g + 바시나주 25g", "물 365g (바시나주 25g 포함)",
            "물 340g (바시나주 25g 별도)", "Water 340g + bassinage 25g",
        ] {
            let r = parse(line)
            #expect(r.input.water == 340, "\(line)")
            #expect(r.input.bassinage == 25, "\(line)")
            // 괄호 밖에서 +로 이은 바시나주는 따로 적은 재료 줄과 같다
            #expect(r.matchedLineCount == (line.contains("g + ") ? 5 : 4), "\(line)")
        }
        let own = RecipeTextParser.parse("강력분 500g\n물 320g\n바시나주 30g")
        #expect(own.input.water == 320)
        #expect(own.input.bassinage == 30)
        // 키워드 뒤에 양이 없으면 줄 전체가 바시나주다 (이전과 같음)
        let bare = parse("물 30g (바시나주)")
        #expect(bare.input.water == 0)
        #expect(bare.input.bassinage == 30)
    }

    @Test("인스타그램 캡션 — 분량 괄호·서술문·글머리 이모지·공정 노트")
    func instagramCaption() {
        let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(Self.caption))
        #expect(r.name == "무화과 호두 캄파뉴")
        #expect(r.input.flours.map(\.name) == ["강력분", "통밀가루"])
        #expect(r.input.flours.map(\.grams) == [400, 100])
        #expect(r.input.water == 340)
        #expect(r.input.bassinage == 25)
        #expect(r.input.levain.grams == 100)
        #expect(r.input.salt == 10)
        #expect(r.input.extras.map(\.name) == ["건무화과", "호두"])
        #expect(r.input.extras.map(\.grams) == [80, 60])
        #expect(r.pieces == 2)
        #expect(
            r.methodNote == """
                ✔️ 과정
                1. 오토리즈 1시간
                2. 르방, 소금 넣고 믹싱 후 바시나주
                3. 1차 발효 4시간 (30분 간격 폴딩 3회)
                4. 성형 후 냉장 12시간
                5. 250도 예열, 230도 40분
                """)
        // 정리하지 않은 원문을 바로 넣어도 노트에 해시태그·멘션이 남지 않는다
        let raw = RecipeTextParser.parse(Self.caption)
        #expect(raw.methodNote?.contains("#") == false)
        #expect(raw.methodNote?.contains("@") == false)
        #expect(raw.methodNote?.hasSuffix("230도 40분") == true)
    }

    @Test("제목 — 분량 괄호는 걷어내고 서술문은 이름으로 고르지 않는다")
    func titleCandidates() {
        let servings = RecipeTextParser.parse("🍞 무화과 호두 캄파뉴 (2개 분량)\n강력분 400g\n물 300g")
        #expect(servings.name == "무화과 호두 캄파뉴")
        #expect(servings.pieces == 2)
        #expect(RecipeTextParser.parse("오늘은 캄파뉴 레시피 공유해요 🙌\n강력분 400g\n물 300g").name == nil)
        #expect(RecipeTextParser.parse("드디어 성공했어요!!\n강력분 400g\n물 300g").name == nil)
        #expect(RecipeTextParser.parse("이 빵 어때?\n강력분 400g\n물 300g").name == nil)
        #expect(RecipeTextParser.parse("Sourdough (2 loaves)\n500 g flour\n350 g water").name == "Sourdough")
        #expect(RecipeTextParser.parse("Sourdough (2 loaves)\n500 g flour\n350 g water").pieces == 2)
        // 괄호 속 개수는 분량 표기 — 섹션 머리글은 그대로 인식하고 분할 개수만 읽는다
        let header = RecipeTextParser.parse(
            "르방 만들기\n르방 20g\n밀가루 50g\n물 50g\n본반죽 (빵 2개 분량)\n강력분 500g\n물 350g\n소금 10g")
        #expect(header.name == nil)
        #expect(header.pieces == 2)
        #expect(header.input.water == 350)
        #expect(header.input.levain.grams == 120)
        // 분량 표기가 없으면 nil, 공정 머리글이 없으면 노트도 nil
        let plain = RecipeTextParser.parse("캄파뉴\n강력분 500g\n물 350g\n소금 10g")
        #expect(plain.pieces == nil)
        #expect(plain.methodNote == nil)
        // 세 자리 개수는 분량이 아니다 (1~99)
        #expect(RecipeTextParser.parse("모닝빵 (120개 분량)\n강력분 500g\n물 350g").pieces == nil)
        // 개수만 적은 괄호는 재료보다 앞선 줄에서만 분량 — 재료 사이의 "계란 (2개)"는 이름이 아니다
        #expect(RecipeTextParser.parse("강력분 500g\n계란 (2개)\n물 300g").name == nil)
        #expect(RecipeTextParser.parse("강력분 500g\n물 300g\n바나나 (1개)\n호두 50g").name == nil)
        #expect(RecipeTextParser.parse("캄파뉴 (2개)\n강력분 400g\n물 300g").name == "캄파뉴")
        // 덩이·덩어리·인분도 개수다 — 괄호 속 숫자를 그램으로 읽지 않는다
        let lump = RecipeTextParser.parse("캄파뉴 (2덩이 분량)\n강력분 500g\n물 300g")
        #expect(lump.name == "캄파뉴")
        #expect(lump.pieces == 2)
        #expect(lump.input.extras.isEmpty)
        let lumps = RecipeTextParser.parse("캄파뉴 (2덩어리 분량)\n강력분 400g\n물 300g")
        #expect(lumps.name == "캄파뉴")
        #expect(lumps.pieces == 2)
        #expect(lumps.input.extras.isEmpty)
        let three = RecipeTextParser.parse("🍞 무화과 호두 캄파뉴 (3덩이 분량)\n강력분 400g\n물 300g")
        #expect(three.name == "무화과 호두 캄파뉴")
        #expect(three.pieces == 3)
        #expect(three.input.extras.isEmpty)
        let serves = RecipeTextParser.parse("무화과 캄파뉴 (2인분)\n강력분 500g\n물 300g")
        #expect(serves.name == "무화과 캄파뉴")
        #expect(serves.input.extras.isEmpty)
        let lumpHeader = RecipeTextParser.parse("강력분 500g\n물 300g\n본반죽 (2덩이 분량)\n소금 10g")
        #expect(lumpHeader.input.extras.isEmpty)
        #expect(lumpHeader.matchedLineCount == 3)
        let lumpSection = RecipeTextParser.parse(
            "르방 만들기\n르방 20g\n밀가루 50g\n물 50g\n본반죽 (빵 2덩이 분량)\n강력분 500g\n물 350g\n소금 10g")
        #expect(lumpSection.pieces == 2)
        #expect(lumpSection.input.extras.isEmpty)
        #expect(lumpSection.input.levain.grams == 120)
        // 다·네로 끝나는 빵 이름은 서술문이 아니다
        for title in ["파네토네", "초코 파네토네", "할라피뇨 체다"] {
            #expect(RecipeTextParser.parse("\(title)\n강력분 500g\n물 300g").name == title, "\(title)")
        }
        #expect(RecipeTextParser.parse("오늘 파네토네 구웠다\n강력분 500g\n물 300g").name == nil)
        #expect(RecipeTextParser.parse("맛있네\n강력분 500g\n물 300g").name == nil)
        // 판·servings도 개수다 — 괄호 속 숫자를 그램으로 읽지 않는다
        let pizza = RecipeTextParser.parse("피자 도우 (3판 분량)\n강력분 400g\n물 300g")
        #expect(pizza.name == "피자 도우")
        #expect(pizza.input.extras.isEmpty)
        #expect(pizza.matchedLineCount == 2)
        #expect(RecipeTextParser.parse("포카치아 (1판)\n강력분 500g\n물 400g").name == "포카치아")
        let focaccia = RecipeTextParser.parse("Focaccia (2 servings)\n500 g flour\n350 g water")
        #expect(focaccia.name == "Focaccia")
        #expect(focaccia.input.extras.isEmpty)
        // 가운데의 분량 괄호를 걷어내도 공백이 겹치지 않는다
        #expect(RecipeTextParser.parse("치아바타 (2개 분량) 레시피\n강력분 400g\n물 300g").name == "치아바타 레시피")
        // 이름은 재료보다 앞선 줄에서만 — 첫 줄이 서술문이어도 재료 뒤의 맺음말을 이름으로 고르지 않는다
        #expect(RecipeTextParser.parse("Baked this today!\n500 g flour\n350 g water\nEnjoy").name == nil)
        #expect(RecipeTextParser.parse("오늘도 구웠어요!\n강력분 500g\n물 350g\n맛있는 캄파뉴").name == nil)
        #expect(RecipeTextParser.parse("🍞\n강력분 500g\n물 350g\n캄파뉴").name == nil)
        #expect(RecipeTextParser.parse("캄파뉴\n강력분 500g\n물 350g\nEnjoy").name == "캄파뉴")
    }

    @Test("글머리 이모지·기호는 재료 이름에 남지 않는다")
    func bulletNames() {
        let r = RecipeTextParser.parse("▪️강력분 400g\n• 물 300g\n- 르방 80g\n🔸호두 50g\n✔️ 건무화과 60g")
        #expect(r.input.flours.map(\.name) == ["강력분"])
        #expect(r.input.water == 300)
        #expect(r.input.levain.grams == 80)
        #expect(r.input.extras.map(\.name) == ["호두", "건무화과"])
        #expect(r.input.extras.map(\.grams) == [50, 60])
    }

    @Test("% 표기가 든 제목 줄도 이름이 된다 (재료보다 앞설 때)")
    func percentTitles() {
        for title in [
            "캉파뉴 75%", "통밀 30% 캉파뉴", "Pain de campagne au levain liquide 75% hydratation",
            "75% Hydration Sourdough", "캉파뉴 (수분율 75%)",
        ] {
            let r = RecipeTextParser.parse("\(title)\n강력분 500g\n물 350g")
            #expect(r.name == title, "\(title)")
            #expect(r.matchedLineCount == 2, "\(title)")
        }
        #expect(RecipeTextParser.parse("수분율 75%\n강력분 500g\n물 350g").name == nil)
        #expect(RecipeTextParser.parse("Hydration: 75%\n강력분 500g\n물 350g").name == nil)
        #expect(RecipeTextParser.parse("강력분 500g\n물 350g\nPFF 20%").name == nil)
        #expect(RecipeTextParser.parse("PFF 20%\n강력분 500g\n물 350g").name == nil)
        // 글자 없이 %만 있는 줄은 재료보다 앞서도 이름이 아니다
        #expect(RecipeTextParser.parse("75%\n강력분 500g\n물 350g").name == nil)
        #expect(RecipeTextParser.parse("수분율\n75%\n강력분 500g\n물 350g").name == nil)
        // 발효종·재료 머리글의 수분율 표기도 통계 줄이다
        for header in [
            "스타터 (수분율 100%)", "Starter (100% hydration)", "Poolish (100% hydration)", "재료 (수분율 75%)",
            "Ingredients (75% hydration)", "르방 리퀴드 (수분율 100%)", "르방 뒤흐 (수분율 50%)",
            "Levain liquide (100% hydration)", "Levain dur (50% hydration)",
        ] {
            #expect(RecipeTextParser.parse("\(header)\n강력분 500g\n물 350g").name == nil, "\(header)")
        }
        // 베이커스 % 표의 재료 한 줄은 이름이 아니다
        #expect(RecipeTextParser.parse("강력분 100%\n물 70%\n소금 2%\n르방 20%").name == nil)
        #expect(RecipeTextParser.parse("Levain liquide 100%\n강력분 500g\n물 350g").name == nil)
        #expect(RecipeTextParser.parse("르방 리퀴드 100%\n강력분 500g\n물 350g").name == nil)
        // 온도 줄은 글자가 남아도 통계 줄이다
        let temp = RecipeTextParser.parse("강력분 500g\n물 350g\n반죽 온도 24~25℃")
        #expect(temp.name == nil)
        #expect(temp.matchedLineCount == 2)
    }

    @Test("온도 범위('24-25도씨')는 물 양으로 읽지 않는다")
    func temperatureRanges() {
        for step in ["24-25도씨", "24~25℃", "24-25°C", "24도~25도"] {
            let r = RecipeTextParser.parse("강력분 500g\n물 180g\n1. \(step) 물과 밀가루를 섞는다")
            #expect(r.input.water == 180, "\(step)")
            #expect(r.input.extras.isEmpty, "\(step)")
            #expect(r.name == nil, "\(step)")
        }
        // 띄어 쓴 대시는 범위가 아니다 — 앞의 단위 없는 양을 지우지 않는다
        #expect(RecipeTextParser.parse("강력분 500\n물 350 - 30도 물").input.water == 350)
    }

    @Test("스레드 캡션 — '1배합, 1개 분량'은 재료가 아니다")
    func threadsCaption() {
        let text = """
            스친들이 궁금해하던 반죽기 없이 만드는 손반죽 사워도우 깜빠뉴 레시피
            🟡무반죽 사워도우 깜빠뉴 레시피
            1배합, 1개 분량
            강력분 150g
            T65 75g
            호밀가루 25g
            물 180g
            소금 5g
            르방 발효종 75g
            1. 24-25도씨 물과 밀가루 전량을 섞은 후 30분 휴지한다.
            2. 소금과 발효종을 넣어 소금 입자가 만져지지 않을 만큼 섞는다.
            """
        let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
        #expect(r.name == "스친들이 궁금해하던 반죽기 없이 만드는 손반죽 사워도우 깜빠뉴 레시피")
        #expect(r.input.flours.map(\.name) == ["강력분", "T65", "호밀가루"])
        #expect(r.input.flours.map(\.grams) == [150, 75, 25])
        #expect(r.input.water == 180)
        #expect(r.input.salt == 5)
        #expect(r.input.levain.grams == 75)
        #expect(r.input.extras.isEmpty)
        #expect(r.matchedLineCount == 6)
        #expect(r.pieces == 1)
    }

    @Test("풀리시·비가 — 발효종으로 읽고 수분율을 밝히지 않으면 관례값(100%·50%)")
    func preferments() {
        for line in ["비가 300g", "biga 300g", "Biga: 300g", "비가(수분율 50%) 300g"] {
            let r = RecipeTextParser.parse("강력분 500g\n물 300g\n\(line)\n소금 10g")
            #expect(r.input.levain.grams == 300, "\(line)")
            #expect(r.input.levain.hydration == 0.5, "\(line)")
            #expect(r.input.levain.type == .dur, "\(line)")
            #expect(r.levainHydrationExplicit, "\(line)")
            #expect(r.input.levain.flourName == nil, "\(line)")
            #expect(r.input.extras.isEmpty, "\(line)")
        }
        for line in ["폴리쉬 400g", "풀리시 400g", "풀리쉬 400g", "Poolish 400g"] {
            let r = RecipeTextParser.parse("강력분 500g\n물 300g\n\(line)\n소금 10g")
            #expect(r.input.levain.grams == 400, "\(line)")
            #expect(r.input.levain.hydration == 1.0, "\(line)")
            #expect(r.levainHydrationExplicit, "\(line)")
        }
        // 밝힌 수분율이 관례값보다 우선한다
        let stated = RecipeTextParser.parse("강력분 500g\n물 300g\n비가 (수분율 60%) 300g")
        #expect(abs(stated.input.levain.hydration - 0.6) < 1e-9)
        // '비가 와서 …'는 날씨 이야기다
        let rain = RecipeTextParser.parse("강력분 500g\n물 300g\n소금 10g\n비가 와서 2시간 더 발효")
        #expect(rain.input.levain.grams == 0)
        #expect(rain.input.extras.isEmpty)
        #expect(rain.matchedLineCount == 3)
        #expect(RecipeTextParser.parse("강력분 500g\n물 300g\n오늘은 비가 300mm").input.levain.grams == 0)
        #expect(!RecipeTextParser.matchesLevain("비가 와서 2시간 더 발효"))
        #expect(!RecipeTextParser.matchesLevain("오늘은 비가 300mm"))
        // 줄 머리의 '비가 3일째 …'도 날씨 이야기다 — 뒤의 르방 수분율을 바꾸지 않는다
        let weather = RecipeTextParser.parse("비가 3일째 오네요\n강력분 500g\n물 350g\n소금 10g\n르방 100g")
        #expect(weather.input.levain.grams == 100)
        #expect(weather.input.levain.hydration == 1.0)
        #expect(!weather.levainHydrationExplicit)
        #expect(!RecipeTextParser.matchesLevain("비가 3일째 오네요"))
        #expect(RecipeTextParser.matchesLevain("비가 300"))
        #expect(RecipeTextParser.matchesLevain("비가 1,2kg"))
        // 단위는 숫자 읽기와 같은 범위·대소문자 무시
        for (line, grams) in [("비가 300", 300.0), ("비가 1키로", 1000), ("비가 1KG", 1000), ("비가 300grams", 300)] {
            let r = RecipeTextParser.parse("강력분 500g\n물 300g\n\(line)\n소금 10g")
            #expect(r.input.levain.grams == grams, "\(line)")
            #expect(r.input.levain.hydration == 0.5, "\(line)")
            #expect(r.input.extras.isEmpty, "\(line)")
        }
        // 빌드 섹션의 물/밀가루 비가 관례값보다 먼저다
        let bigaBuild = RecipeTextParser.parse(
            "Biga build\nbread flour 300g\nwater 180g\nyeast 1g\nFinal dough\nbread flour 700g\nwater 450g\nsalt 20g\nbiga 481g")
        #expect(abs(bigaBuild.input.levain.hydration - 0.6) < 1e-9)
        let poolishBuild = RecipeTextParser.parse(
            "풀리시 만들기\n강력분 300g\n물 270g\n이스트 0.3g\n본반죽\n강력분 700g\n물 350g\n소금 20g\n풀리시 570g")
        #expect(abs(poolishBuild.input.levain.hydration - 0.9) < 1e-9)
    }
}

/// 앱이 공유한 배합표 텍스트를 앱이 다시 가져온다 — 픽스처는 FicheRows.swift ficheText·웹 fiche.ts가 내는 그대로.
/// 공유 형식이 바뀌면 이 픽스처와 웹 recipeParser.test.ts의 픽스처를 함께 고칠 것
@Suite("앱 배합표(fiche technique) 왕복")
struct FicheRoundTripTests {
    /// T65 900 · 통밀 100 · 물 620 · 바시나주 30 · 소금 20 · 르방 리퀴드 200 · 우유 50 · 인스턴트 이스트 2 · 분할 2,
    /// 0.1 g 자리, 총 밀가루 기준 %
    static let ko = """
        〔캉파뉴〕 fiche technique

        T65  900.0 g  (81.8%)
        통밀  100.0 g  (9.1%)
        본반죽 물  620.0 g
        바시나주  30.0 g
        소금  20.0 g  (1.8%)
        르방 리퀴드 100%  200.0 g  (18.2%)
          ↳ 속 밀가루  100.0 g  (PFF 9.1%)
        우유  50.0 g  (4.5%) · 수분 88.0%
        인스턴트 이스트  2.0 g  (0.2%)

        총 밀가루  1100.0 g
        총 물  794.0 g
        총 수분율  72.2%
        총 반죽 무게  1922.0 g
        분할 2개 — 개당 961.0 g

        — Doughmetry · narudoc.github.io/doughmetry
        """

    static let en = """
        〔Country loaf〕 fiche technique

        T65  900.0 g  (81.8%)
        Whole wheat  100.0 g  (9.1%)
        Mixing water  620.0 g
        Bassinage  30.0 g
        Salt  20.0 g  (1.8%)
        Liquid levain 100%  200.0 g  (18.2%)
          ↳ Flour in levain  100.0 g  (PFF 9.1%)
        Milk  50.0 g  (4.5%) · water 88.0%
        Instant yeast  2.0 g  (0.2%)

        Total flour  1100.0 g
        Total water  794.0 g
        Total hydration  72.2%
        Total dough weight  1922.0 g
        Divide by 2 — each 961.0 g

        — Doughmetry · narudoc.github.io/doughmetry
        """

    /// 웹 공유 텍스트(src/lib/fiche.ts)
    static let web = """
        〔캉파뉴〕 fiche technique

        T65  900.0 g  (81.8%)
        통밀  100.0 g  (9.1%)
        물 (본반죽)  620.0 g
        바시나주  30.0 g
        소금  20.0 g  (1.8%)
        르방 (리퀴드 liquide 100%)  200.0 g  (18.2%)
          ↳ 속 밀가루  100.0 g  (PFF 9.1%)
        우유  50.0 g  (4.5%) · 수분 88.0%
        이스트 (인스턴트 드라이)  2.0 g  (0.2%)

        총 밀가루  1100.0 g
        총 물  794.0 g
        총 수분율  72.2%
        총 반죽 무게  1922.0 g
        분할 2개 — 개당 961.0 g

        %는 총 밀가루 대비
        """

    @Test("한국어·영어·웹 공유 텍스트가 같은 배합으로 돌아온다", arguments: [
        (ko, "캉파뉴", "통밀", "우유"), (en, "Country loaf", "Whole wheat", "Milk"),
        (web, "캉파뉴", "통밀", "우유"),
    ])
    func roundTrip(fixture: (text: String, name: String, wholeWheat: String, milk: String)) {
        let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(fixture.text))
        #expect(r.name == fixture.name)
        #expect(r.input.flours.map(\.name) == ["T65", fixture.wholeWheat])
        #expect(r.input.flours.map(\.grams) == [900, 100])
        #expect(r.input.water == 620)
        #expect(r.input.bassinage == 30)
        #expect(r.input.salt == 20)
        #expect(r.input.levain.grams == 200)
        #expect(r.input.levain.hydration == 1.0)
        #expect(r.input.liquids.map(\.name) == [fixture.milk])
        #expect(r.input.liquids.map(\.grams) == [50])
        #expect(r.input.liquids.map(\.waterRatio) == [0.88])
        #expect(r.input.yeast == Yeast(type: .instant, grams: 2))
        #expect(r.input.extras.isEmpty)
        #expect(r.pieces == 2)
        let s = computeStats(r.input)
        #expect(abs(s.totalFlour - 1100) < 1e-9)
        #expect(abs(s.hydrationPct - 794.0 / 1100 * 100) < 1e-9)
        #expect(abs(s.doughWeight - 1922) < 1e-9)
    }

    /// Manitoba 500 · Tipo 00 400 · 물 500 · 소금 20 · 르방 리퀴드 80% 180 · 빈 이름 액체 100(수분 90%) · 꿀 30(수분 17%) · 호두 80
    static let customKo = """
        〔피자〕 fiche technique

        Manitoba  500.0 g  (50.0%)
        Tipo 00  400.0 g  (40.0%)
        본반죽 물  500.0 g
        소금  20.0 g  (2.0%)
        르방 리퀴드 80%  180.0 g  (18.0%)
          ↳ 속 밀가루  100.0 g  (PFF 10.0%)
        액체  100.0 g  (10.0%) · 수분 90.0%
        꿀  30.0 g  (3.0%) · 수분 17.0%
        호두  80.0 g  (8.0%)

        총 밀가루  1000.0 g
        총 물  675.1 g
        총 수분율  67.5%
        총 반죽 무게  1810.0 g

        — Doughmetry · narudoc.github.io/doughmetry
        """

    static let customEn = """
        〔Pizza〕 fiche technique

        Manitoba  500.0 g  (50.0%)
        Tipo 00  400.0 g  (40.0%)
        Mixing water  500.0 g
        Salt  20.0 g  (2.0%)
        Liquid levain 80%  180.0 g  (18.0%)
          ↳ Flour in levain  100.0 g  (PFF 10.0%)
        Liquid  100.0 g  (10.0%) · water 90.0%
        Honey  30.0 g  (3.0%) · water 17.0%
        Walnuts  80.0 g  (8.0%)

        Total flour  1000.0 g
        Total water  675.1 g
        Total hydration  67.5%
        Total dough weight  1810.0 g

        — Doughmetry · narudoc.github.io/doughmetry
        """

    static let customWeb = """
        〔피자〕 fiche technique

        Manitoba  500.0 g  (50.0%)
        Tipo 00  400.0 g  (40.0%)
        물 (본반죽)  500.0 g
        소금  20.0 g  (2.0%)
        르방 (리퀴드 liquide 80%)  180.0 g  (18.0%)
          ↳ 속 밀가루  100.0 g  (PFF 10.0%)
        액체 1  100.0 g  (10.0%) · 수분 90.0%
        꿀  30.0 g  (3.0%) · 수분 17.0%
        호두  80.0 g  (8.0%)

        총 밀가루  1000.0 g
        총 물  675.1 g
        총 수분율  67.5%
        총 반죽 무게  1810.0 g

        %는 총 밀가루 대비
        """

    @Test("이름이 키워드가 아닌 밀가루·액체도 종류와 수분 함량이 그대로 돌아온다", arguments: [
        (customKo, "피자", "액체", "꿀", "호두"), (customEn, "Pizza", "Liquid", "Honey", "Walnuts"),
        (customWeb, "피자", "액체 1", "꿀", "호두"),
    ])
    func customRowsRoundTrip(
        fixture: (text: String, name: String, blank: String, honey: String, walnuts: String)
    ) {
        let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(fixture.text))
        #expect(r.name == fixture.name)
        #expect(r.input.flours.map(\.name) == ["Manitoba", "Tipo 00"])
        #expect(r.input.flours.map(\.grams) == [500, 400])
        #expect(r.input.water == 500)
        #expect(r.input.salt == 20)
        #expect(r.input.levain.grams == 180)
        #expect(abs(r.input.levain.hydration - 0.8) < 1e-9)
        #expect(r.input.levain.type == .liquide)
        #expect(r.input.liquids.map(\.name) == [fixture.blank, fixture.honey])
        #expect(r.input.liquids.map(\.grams) == [100, 30])
        #expect(r.input.liquids.map(\.waterRatio) == [0.9, 0.17])
        #expect(r.input.extras.map(\.name) == [fixture.walnuts])
        #expect(r.input.extras.map(\.grams) == [80])
        let s = computeStats(r.input)
        #expect(abs(s.totalFlour - 1000) < 1e-9)
        #expect(abs(s.totalWater - 675.1) < 1e-9)
        #expect(abs(s.pffPct - 10) < 1e-9)
        #expect(abs(s.doughWeight - 1810) < 1e-9)
    }

    @Test("르방 행의 수분율이 50·100%가 아니어도 그대로 돌아온다")
    func levainHydrationRows() {
        for (line, h) in [
            ("르방 (리퀴드 liquide 80%)  200.0 g  (20.0%)", 0.8),
            ("르방 (뒤흐 dur 60%)  200.0 g  (20.0%)", 0.6),
            ("르방 (리퀴드 liquide 125%)  200.0 g  (20.0%)", 1.25),
            ("르방 리퀴드 80%  200.0 g  (20.0%)", 0.8),
            ("르방 뒤흐 60%  200.0 g  (20.0%)", 0.6),
            ("Liquid levain 80%  200.0 g  (20.0%)", 0.8),
            ("Stiff levain 65%  200.0 g  (20.0%)", 0.65),
            ("levain liquide à 80% 150g", 0.8),
            ("르방 뒤흐 (수분율 60%) 200g", 0.6),
            // 0.745~0.75 미만은 뒤흐로 분류되지만 75%로 찍힌다
            ("르방 (뒤흐 dur 75%)  200.0 g  (20.0%)", 0.75),
            ("르방 뒤흐 75%  200.0 g  (20.0%)", 0.75),
            ("Stiff levain 75%  200.0 g  (20.0%)", 0.75),
            // 양 뒤의 %는 베이커스 퍼센트 — 타입 낱말을 따른다
            ("르방 리퀴드 200g (40%)", 1.0),
            ("르방 뒤흐 200g (20%)", 0.5),
            // 양 앞의 %라도 타입 낱말과 어긋나면 베이커스 퍼센트다
            ("Levain liquide 40% 400g", 1.0),
            ("르방 뒤흐 100% 200g", 0.5),
            ("르방 리퀴드 20% 200g", 1.0),
        ] {
            let r = RecipeTextParser.parse("T65 1000g\n물 650g\n\(line)\n소금 20g")
            #expect(abs(r.input.levain.hydration - h) < 1e-9, "\(line)")
            #expect(r.input.levain.type == (h >= 0.75 ? .liquide : .dur), "\(line)")
            #expect(r.levainHydrationExplicit, "\(line)")
            #expect(r.input.extras.isEmpty, "\(line)")
        }
    }

    @Test("배합표의 밀가루 구간은 제목 줄 뒤, 밀가루가 아닌 첫 재료 앞까지다")
    func ficheFlourRows() {
        // 본반죽 물이 0 g이어도 그 행에서 끝난다
        let zero = RecipeTextParser.parse(
            """
            〔X〕 fiche technique

            Manitoba  500.0 g  (100.0%)
            물 (본반죽)  0.0 g
            소금  0.0 g  (0.0%)
            르방 (리퀴드 liquide 100%)  0.0 g  (0.0%)
              ↳ 속 밀가루  0.0 g  (PFF 0.0%)
            호두  50.0 g  (10.0%)
            """)
        #expect(zero.input.flours.map(\.name) == ["Manitoba"])
        #expect(zero.input.extras.map(\.name) == ["호두"])
        // 손으로 쓴 배합표에서 밀가루보다 앞선 다른 재료 — 그 뒤의 재료는 밀가루가 아니다
        let typed = RecipeTextParser.parse("Pain aux noix fiche technique\nlevain 200g\nnoix 100g\nfarine 1000g\neau 700g")
        #expect(typed.input.flours.map(\.name) == ["farine"])
        #expect(typed.input.extras.map(\.name) == ["noix"])
        // 배합표 제목이 없으면 이름으로만 분류한다 (이전과 같음)
        let plain = RecipeTextParser.parse("Petra 500g\n물 350g")
        #expect(plain.input.flours.isEmpty)
        #expect(plain.input.extras.map(\.name) == ["Petra"])
        #expect(plain.input.extras.map(\.grams) == [500])
    }

    @Test("'· 수분 N%' 표기가 붙은 줄은 이름과 무관하게 그 수분 함량의 액체다")
    func waterRatioNotes() {
        // 공유 텍스트 일부만 붙여 넣어도(제목 줄 없이) 액체로 읽는다
        let r = RecipeTextParser.parse(
            """
            강력분 500g
            물 300g
            Yogurt  100.0 g  (10.0%) · water 90.0%
            Yeast water  50.0 g  (5.0%) · water 100.0%
            우유  50.0 g  (5.0%) · 수분 90.0%
            르방 100g · 수분 100%
            """)
        #expect(r.input.water == 300)
        #expect(r.input.yeast.grams == 0)
        #expect(r.input.liquids.map(\.name) == ["Yogurt", "Yeast water", "우유"])
        #expect(r.input.liquids.map(\.grams) == [100, 50, 50])
        #expect(r.input.liquids.map(\.waterRatio) == [0.9, 1, 0.9])
        // 르방 줄은 수분 표기가 붙어도 르방이다
        #expect(r.input.levain.grams == 100)
        #expect(r.input.levain.hydration == 1.0)
        #expect(r.input.extras.isEmpty)
        // 퍼센트 괄호 없이 붙은 수분 표기는 배합표 행이 아니다 — 밀가루 그대로
        let flour = RecipeTextParser.parse("강력분 500g · 수분 70%")
        #expect(flour.input.flours.map(\.grams) == [500])
        #expect(flour.input.liquids.isEmpty)
    }

    @Test("공유 텍스트 끝의 앱 표기 줄은 재료도 레시피 이름도 아니다")
    func shareFooterIgnored() {
        let r = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing("T65 900 g\n물 620 g\n\n— Doughmetry · narudoc.github.io/doughmetry"))
        #expect(r.name?.contains("Doughmetry") != true)
        #expect(r.input.flours.map(\.grams) == [900])
        #expect(r.input.water == 620)
        #expect(r.input.liquids.isEmpty)
        #expect(r.input.extras.isEmpty)
    }

    @Test("배합표·인쇄 표의 속 밀가루·속 물 행은 재료가 아니다 (화살표가 빠져도)")
    func levainBreakdownRows() {
        for rows in [
            "↳ 속 밀가루 100 g 9.1% 발효종 밀가루 (PFF)\n↳ 속 물 100 g",
            "속 밀가루 100 g 9.1% 발효종 밀가루 (PFF)\n속 물 100 g",
            "Flour in levain 100 g (PFF 9.1%)\nWater in levain 100 g",
            // 옛 영문 라벨
            "Flour inside 100 g (PFF 9.1%)\nWater inside 100 g",
        ] {
            let r = RecipeTextParser.parse("T65 900 g\n물 (본반죽) 620 g\n르방 (리퀴드 liquide 100%) 200 g\n\(rows)")
            #expect(r.input.flours.map(\.grams) == [900], "\(rows)")
            #expect(r.input.water == 620, "\(rows)")
            #expect(r.input.levain.grams == 200, "\(rows)")
            #expect(r.matchedLineCount == 3, "\(rows)")
        }
        // 사용자 레시피의 "(PFF 9%)" 부연은 르방 줄을 지우지 않는다
        #expect(RecipeTextParser.parse("강력분 500g\n물 350g\n르방 200g (PFF 9%)").input.levain.grams == 200)
    }

    @Test("배합표 제목은 숫자·재료 낱말·섹션 낱말이 있어도 이름 그대로 읽는다")
    func ficheTitleIsNameOnly() {
        for title in [
            "캉파뉴 2", "10월 캉파뉴", "캉파뉴 900g", "호밀 100", "르방 캉파뉴 만들기", "Levain build", "바게트 4개",
            "캉파뉴 #2", "No. 2 @home", "Best sourdough ever!", "「주말」 캉파뉴",
        ] {
            for text in [Self.ko, Self.web] {
                let r = RecipeTextParser.parse(
                    RecipeTextParser.cleanForParsing(text.replacingOccurrences(of: "〔캉파뉴〕", with: "〔\(title)〕")))
                #expect(r.name == title, "\(title)")
                #expect(r.input.flours.map(\.name) == ["T65", "통밀"], "\(title)")
                #expect(r.input.flours.map(\.grams) == [900, 100], "\(title)")
                #expect(r.input.water == 620, "\(title)")
                #expect(r.input.salt == 20, "\(title)")
                #expect(r.input.levain.grams == 200, "\(title)")
                #expect(r.input.extras.isEmpty, "\(title)")
                // 분할은 제목이 아니라 배합표의 분할 줄에서 읽는다
                #expect(r.pieces == 2, "\(title)")
                #expect(r.matchedLineCount == 8, "\(title)")
            }
        }
        // 이름이 비면 nil — 꾸밈만 있는 제목
        #expect(
            RecipeTextParser.parse("〔〕 fiche technique\n\nT65  900.0 g  (100.0%)\n물 (본반죽)  620.0 g").name == nil)
    }

    @Test("배합표 행은 이름에 다른 종류의 낱말이 있어도 자리대로 돌아온다")
    func ficheRowsByPosition() {
        let r = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                """
                〔캉파뉴〕 fiche technique

                Baker's flour  450.0 g  (40.9%)
                Total wheat  50.0 g  (4.5%)
                소금빵 믹스  500.0 g  (45.5%)
                물레방아 통밀  100.0 g  (9.1%)
                분할용 덧가루  0.0 g  (0.0%)
                본반죽 물  620.0 g
                바시나주  30.0 g
                소금  20.0 g  (1.7%)
                르방 리퀴드 100%  200.0 g  (16.7%)
                  ↳ 속 밀가루  100.0 g  (PFF 8.3%)
                Yeast water  50.0 g  (4.2%) · 수분 100.0%
                르방 물  10.0 g  (0.8%) · 수분 90.0%
                생이스트  5.0 g  (0.4%)
                아몬드가루  50.0 g  (4.2%)
                토핑 소금  3.0 g  (0.3%)
                Egg wash  20.0 g  (1.7%)
                건조 르방  10.0 g  (0.8%)
                Nutritional yeast  5.0 g  (0.4%)
                우유버터  30.0 g  (2.5%)
                Total wheat bran  7.0 g  (0.6%)
                호두, 건포도 50/50  80.0 g  (6.7%)
                30분 불린 귀리  40.0 g  (3.3%)
                버터 82% 250g 블록  25.0 g  (2.1%)
                #씨앗 믹스  15.0 g  (1.3%)

                총 밀가루  1200.0 g
                총 물  829.0 g
                총 수분율  69.1%
                총 반죽 무게  2355.0 g

                — Doughmetry · narudoc.github.io/doughmetry
                """))
        #expect(r.input.flours.map(\.name) == ["Baker's flour", "Total wheat", "소금빵 믹스", "물레방아 통밀"])
        #expect(r.input.flours.map(\.grams) == [450, 50, 500, 100])
        #expect(r.input.water == 620)
        #expect(r.input.bassinage == 30)
        #expect(r.input.salt == 20)
        #expect(r.input.levain.grams == 200)
        #expect(r.input.liquids.map(\.name) == ["Yeast water", "르방 물"])
        #expect(r.input.liquids.map(\.grams) == [50, 10])
        #expect(r.input.liquids.map(\.waterRatio) == [1, 0.9])
        #expect(r.input.yeast == Yeast(type: .fresh, grams: 5))
        #expect(
            r.input.extras.map(\.name) == [
                "아몬드가루", "토핑 소금", "Egg wash", "건조 르방", "Nutritional yeast", "우유버터", "Total wheat bran",
                "호두, 건포도 50/50", "30분 불린 귀리", "버터 82% 250g 블록", "#씨앗 믹스",
            ])
        #expect(r.input.extras.map(\.grams) == [50, 3, 20, 10, 5, 30, 7, 80, 40, 25, 15])
        #expect(r.matchedLineCount == 22)
    }

    @Test("배합표의 꼬리 구간은 합계 행에서 끝나고, 물 행이 없어도 소금·르방 행은 밀가루가 아니다")
    func ficheTailEndsAtTotals() {
        let r = RecipeTextParser.parse(
            """
            〔X〕 fiche technique

            T65  900.0 g  (90.0%)
            소금  20.0 g  (2.0%)
            르방 리퀴드 100%  200.0 g  (20.0%)
              ↳ 속 밀가루  100.0 g  (PFF 10.0%)
            호두  80.0 g  (8.0%)
            총 밀가루  1000.0 g
            총 반죽 무게  1200.0 g
            """)
        #expect(r.input.flours.map(\.name) == ["T65"])
        #expect(r.input.flours.map(\.grams) == [900])
        #expect(r.input.salt == 20)
        #expect(r.input.levain.grams == 200)
        #expect(r.input.extras.map(\.name) == ["호두"])
        #expect(r.input.extras.map(\.grams) == [80])
        #expect(r.matchedLineCount == 4)
    }

    @Test("앱 제목(〔 〕)이 아닌 손으로 쓴 fiche technique 표는 예전처럼 낱말로 읽는다")
    func handWrittenFicheUsesKeywords() {
        let r = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                """
                Baguette de tradition — fiche technique

                Farine T65  1000 g  (100%)
                Eau  700 g  (70%)
                Sel  18 g  (1,8%)
                Levure  5 g  (0,5%)
                Levain liquide  100 g  (10%)
                """))
        #expect(r.name == "Baguette de tradition")
        #expect(
            RecipeTextParser.parse("Fiche technique : Pain au levain\nFarine T65 1000 g\nEau 700 g").name
                == "Pain au levain")
        #expect(r.input.flours.map(\.name) == ["Farine T65"])
        #expect(r.input.flours.map(\.grams) == [1000])
        #expect(r.input.water == 700)
        #expect(r.input.salt == 18)
        #expect(r.input.yeast.grams == 5)
        #expect(r.input.levain.grams == 100)
        // % 괄호가 없는 한 칸 띄움 줄(손으로 쓴 표)은 낱말로 읽는다
        let ocr = RecipeTextParser.parse("〔캉파뉴〕 fiche technique\n\nT65 900 g\n물 620 g\n소금 20 g\n르방 200 g\n호두 80 g")
        #expect(ocr.input.flours.map(\.grams) == [900])
        #expect(ocr.input.water == 620)
        #expect(ocr.input.salt == 20)
        #expect(ocr.input.levain.grams == 200)
        #expect(ocr.input.extras.map(\.name) == ["호두"])
        #expect(ocr.input.extras.map(\.grams) == [80])
        // 재료 뒤에 온 'fiche technique'로 끝나는 줄은 이름을 가로채지 않는다
        let link = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "Pain de campagne\nFarine T65 500 g\nEau 350 g\nSel 10 g\nLevain 100 g\n\nTélécharger la fiche technique"))
        #expect(link.name == "Pain de campagne")
        #expect(link.input.flours.map(\.grams) == [500])
    }

    @Test("붙여넣으며 모양이 바뀐 앱 배합표도 자리로 읽는다 — 인용 기호·NBSP·탭·줄 사이 빈 줄")
    func reshapedFiche() {
        let rows = [
            "〔피자〕 fiche technique",
            "",
            "Tipo 00  900.0 g  (90.0%)",
            "물 (본반죽)  620.0 g",
            "소금  20.0 g  (2.0%)",
            "르방 (리퀴드 liquide 100%)  200.0 g  (20.0%)",
            "  ↳ 속 밀가루  100.0 g  (PFF 10.0%)",
            "토핑 소금  5.0 g  (0.5%)",
            "Milk powder  20.0 g  (2.0%)",
            "",
            "총 밀가루  1000.0 g",
        ]
        for text in [
            rows.joined(separator: "\n"),
            // 메일·메신저 인용
            rows.map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n"),
            rows.map { "- \($0)" }.joined(separator: "\n"),
            // 두 칸 공백이 공백 + NBSP로, 또는 탭으로 바뀐 붙여넣기
            rows.joined(separator: "\n").replacingOccurrences(of: "  ", with: " \u{00A0}"),
            rows.joined(separator: "\n").replacingOccurrences(of: "  ", with: "\t"),
            // 줄마다 문단이 된 붙여넣기
            rows.filter { !$0.isEmpty }.joined(separator: "\n\n"),
        ] {
            let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
            #expect(r.name == "피자", "\(text)")
            #expect(r.input.flours.map(\.name) == ["Tipo 00"], "\(text)")
            #expect(r.input.flours.map(\.grams) == [900], "\(text)")
            #expect(r.input.water == 620, "\(text)")
            #expect(r.input.salt == 20, "\(text)")
            #expect(r.input.levain.grams == 200, "\(text)")
            #expect(r.input.liquids.isEmpty, "\(text)")
            #expect(r.input.extras.map(\.name) == ["토핑 소금", "Milk powder"], "\(text)")
            #expect(r.input.extras.map(\.grams) == [5, 20], "\(text)")
        }
    }

    @Test("배합표 르방 행의 수분율은 30~150% 밖이거나 타입 낱말과 어긋나도 적힌 그대로다")
    func ficheLevainRowHydration() {
        func fiche(_ levain: String) -> ParsedRecipeText {
            RecipeTextParser.parse(
                "〔캉파뉴〕 fiche technique\n\nT65  900.0 g  (90.0%)\n본반죽 물  600.0 g\n소금  20.0 g  (2.0%)\n\(levain)\n  ↳ 속 밀가루  100.0 g  (PFF 10.0%)"
            )
        }
        for (row, grams, hydration) in [
            ("르방 리퀴드 166%  266.0 g  (26.6%)", 266.0, 1.66),
            ("르방 (뒤흐 dur 25%)  125.0 g  (12.5%)", 125.0, 0.25),
            ("르방 뒤흐 80%  180.0 g  (18.0%)", 180.0, 0.8),
            ("Stiff levain 50%  150.0 g  (15.0%)", 150.0, 0.5),
        ] {
            let r = fiche(row)
            #expect(r.input.levain.grams == grams, "\(row)")
            #expect(r.input.levain.hydration == hydration, "\(row)")
            #expect(r.levainHydrationExplicit, "\(row)")
            #expect(r.input.flours.map(\.grams) == [900], "\(row)")
        }
        // 르방이 0 g이어도 수분율은 돌아온다
        let zero = fiche("르방 (뒤흐 dur 50%)  0.0 g  (0.0%)")
        #expect(zero.input.levain.grams == 0)
        #expect(zero.input.levain.hydration == 0.5)
    }

    @Test("배합표에서 르방 행이 밀가루 행보다 먼저 와도 밀가루는 밀가루다")
    func ficheLevainRowBeforeFlours() {
        let ko =
            "〔캉파뉴〕 fiche technique\n르방 리퀴드 (100%)  200.0 g  (20.0%)\n  ↳ 속 밀가루  100.0 g  (PFF 10.0%)\nT65  800.0 g  (80.0%)\n통밀  100.0 g  (10.0%)\n본반죽 물  620.0 g\n소금  20.0 g  (2.0%)"
        let r = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing("\(ko)\n우유  50.0 g  (5.0%) · 수분 88.0%\n호두  100.0 g  (10.0%)"))
        #expect(r.name == "캉파뉴")
        #expect(r.input.flours.map(\.name) == ["T65", "통밀"])
        #expect(r.input.flours.map(\.grams) == [800, 100])
        #expect(r.input.water == 620)
        #expect(r.input.salt == 20)
        #expect(r.input.levain.grams == 200)
        #expect(r.input.liquids.map(\.name) == ["우유"])
        #expect(r.input.liquids.map(\.grams) == [50])
        #expect(r.input.liquids.map(\.waterRatio) == [0.88])
        #expect(r.input.extras.map(\.name) == ["호두"])
        #expect(r.input.extras.map(\.grams) == [100])
        let en = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "〔Campagne〕 fiche technique\nLiquid levain (100%)  200.0 g  (20.0%)\n  ↳ Flour in levain  100.0 g  (PFF 10.0%)\nT65  800.0 g  (80.0%)\nWhole wheat  100.0 g  (10.0%)\nMixing water  620.0 g\nSalt  20.0 g  (2.0%)"
            ))
        #expect(en.input.flours.map(\.name) == ["T65", "Whole wheat"])
        #expect(en.input.flours.map(\.grams) == [800, 100])
        #expect(en.input.water == 620)
        #expect(en.input.extras.isEmpty)
    }

    @Test("손으로 순서를 바꾼 배합표 — 밀가루 행보다 먼저 르방·소금 행이 나오면 낱말 규칙으로 읽는다")
    func ficheReorderedRows() {
        // 앱은 늘 밀가루 → 물 → 소금 → 르방 → 액체·이스트·기타 순으로 쓴다. 그 순서가 아니면 자리를 믿지 않는다
        let levain = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "〔캉파뉴〕 fiche technique\n\n르방 (리퀴드 liquide 100%)  200.0 g  (20.0%)\nT65  1000.0 g  (100.0%)\n물 (본반죽)  620.0 g\n소금  20.0 g  (2.0%)\n아몬드가루  50.0 g  (5.0%)\n토핑 소금  5.0 g  (0.5%)"
            ))
        #expect(levain.name == "캉파뉴")
        #expect(levain.input.flours.map(\.name) == ["T65", "아몬드가루"])
        #expect(levain.input.flours.map(\.grams) == [1000, 50])
        #expect([levain.input.water, levain.input.salt, levain.input.levain.grams] == [620, 25, 200])
        #expect(levain.input.levain.hydration == 1)
    }

    @Test("손으로 고치거나 다른 곳을 거친 배합표 — % 열 삭제·글머리표·한 칸 띄움·대화 머리·제목 앞의 줄·두 번 붙여넣기")
    func ficheEditedOrForwarded() {
        struct Rows: Equatable {
            var name: String?
            var flours: [String]
            var core: [Double]
            var extras: [String]
        }
        func rows(_ r: ParsedRecipeText) -> Rows {
            Rows(
                name: r.name,
                flours: r.input.flours.map { "\($0.name) \(fmtGrams($0.grams, .whole))" },
                core: [r.input.water, r.input.salt, r.input.levain.grams],
                extras: r.input.extras.map { "\($0.name) \(fmtGrams($0.grams, .whole))" })
        }
        let expected = Rows(
            name: "호두 캉파뉴", flours: ["T65 900", "Manitoba 100"], core: [700, 20, 200], extras: ["소금 캐러멜 150"])
        let fiche = [
            "〔호두 캉파뉴〕 fiche technique",
            "",
            "T65  900 g  (81.8%)",
            "Manitoba  100 g  (9.1%)",
            "물 (본반죽)  700 g",
            "소금  20 g  (1.8%)",
            "르방 (리퀴드 liquide 100%)  200 g  (18.2%)",
            "  ↳ 속 밀가루  100 g  (PFF 9.1%)",
            "소금 캐러멜  150 g  (13.6%)",
        ]
        func parse(_ lines: [String]) -> Rows {
            rows(RecipeTextParser.parse(RecipeTextParser.cleanForParsing(lines.joined(separator: "\n"))))
        }
        func trimmed(_ l: String) -> String { l.trimmingCharacters(in: .whitespaces) }
        #expect(parse(fiche) == expected)
        // 행에만 글머리표가 붙은 글 (메모 앱이 목록으로 바꾼 행)
        #expect(parse([fiche[0]] + fiche.dropFirst().map { trimmed($0).isEmpty ? $0 : "- \(trimmed($0))" }) == expected)
        // 공백이 한 칸으로 줄어든 글 — % 괄호가 있는 행은 자리로 읽는다
        #expect(
            parse(fiche.map { trimmed($0).replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression) })
                == expected)
        // 공백이 전부 NBSP로 바뀐 글
        #expect(parse(fiche.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }) == expected)
        // 대화 머리·꼬리 글자가 붙은 제목 줄
        #expect(parse(["[지혜] [오후 3:15] \(fiche[0])"] + fiche.dropFirst()) == expected)
        #expect(parse(["\(fiche[0]) ✅"] + fiche.dropFirst()) == expected)
        // 제목 앞의 줄(메모 제목, 메일·대화 머리)은 배합이 아니다
        #expect(parse(["12월 12일에 구운 캉파뉴 (약 1.9kg 반죽)", ""] + fiche) == expected)
        // 배합표를 두 번 붙여넣으면(원본 + 변환본, 메일의 인용본) 첫 번째만 읽는다
        #expect(parse(fiche + [""] + fiche) == expected)
        // % 열을 지운 글 — 밀가루 구간은 물 행에서 닫히고, 그 뒤는 낱말로 읽는다
        let noPct = parse(
            fiche.map { $0.replacingOccurrences(of: #"  \([^)]*%\)$"#, with: "", options: .regularExpression) }
                .map { $0.replacingOccurrences(of: "소금 캐러멜", with: "호두") })
        var expectedNoPct = expected
        expectedNoPct.extras = ["호두 150"]
        #expect(noPct == expectedNoPct)
    }
}

@Suite("섹션 머리글·조리 문장")
struct SectionHeaderAndMethodTests {
    struct Totals: Equatable, CustomStringConvertible {
        var name: String?
        var flour: Double
        var water: Double
        var salt: Double
        var levain: Double
        var hydration: Double
        var extras: [String] = []

        var description: String {
            "name=\(name ?? "nil") flour=\(flour) water=\(water) salt=\(salt) levain=\(levain)@\(hydration) extras=\(extras)"
        }
    }

    func totals(_ text: String) -> Totals {
        let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
        return Totals(
            name: r.name, flour: r.input.flours.reduce(0) { $0 + $1.grams }, water: r.input.water,
            salt: r.input.salt, levain: r.input.levain.grams, hydration: r.input.levain.hydration,
            extras: r.input.extras.map { "\($0.name) \(fmtGrams($0.grams, .whole))" })
    }

    @Test("르방 낱말뿐인 머리글은 뒤에 반죽 머리글이 있을 때만 빌드 섹션이다")
    func bareLevainHeader() {
        #expect(
            totals(
                "Levain\n35g mature starter\n35g whole wheat flour\n35g bread flour\n70g water\n\nDough\n804g bread flour\n75g whole wheat flour\n691g water\n18g salt\n175g levain"
            ) == Totals(name: nil, flour: 879, water: 691, salt: 18, levain: 175, hydration: 1))
        for text in [
            "[르방]\n스타터 20g\n밀가루 50g\n물 50g\n\n[본반죽]\n강력분 500g\n물 350g\n소금 10g\n르방 120g",
            "Levain:\n20g starter\n50g flour\n50g water\n\nFinal dough:\n500g flour\n350g water\n10g salt\n120g levain",
            "스타터\n밀가루 50g\n물 50g\n스타터 20g\n본반죽\n강력분 500g\n물 350g\n소금 10g",
        ] {
            #expect(
                totals(text) == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 120, hydration: 1),
                "\(text)")
        }
        #expect(
            totals(
                "Country Loaf\nFor the levain\n20g starter\n50g flour\n50g water\nFor the dough:\n500g bread flour\n350g water\n10g salt"
            ) == Totals(name: "Country Loaf", flour: 500, water: 350, salt: 10, levain: 120, hydration: 1))
        // 반죽 머리글이 뒤에 없으면 제목이다 — 재료가 르방으로 빨려 들어가지 않는다
        for title in ["Levain", "르방", "Sourdough starter"] {
            #expect(
                totals("\(title)\n500g flour\n350g water\n10g salt\n100g starter")
                    == Totals(name: title, flour: 500, water: 350, salt: 10, levain: 100, hydration: 1),
                "\(title)")
        }
    }

    @Test("빌드 섹션은 '반죽'·'Dough' 같은 머리글에서도 끝난다")
    func genericDoughHeader() {
        for header in [
            "반죽", "[반죽 재료]", "메인 반죽", "Dough", "Dough:", "For the dough:", "Final mix", "도우", "본반죽",
            "MAIN DOUGH",
        ] {
            #expect(
                totals("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n\n\(header)\n강력분 500g\n물 350g\n소금 10g")
                    == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 120, hydration: 1),
                "\(header)")
        }
        // 빌드 섹션 밖에서는 그냥 제목이다
        // 섹션 머리글은 레시피 이름이 아니다
        #expect(totals("Dough\n500g flour\n350g water\n10g salt\n100g starter").name == nil)
    }

    @Test("머리글 없이 온 조리 문장의 온도·횟수·분량은 재료가 아니다")
    func methodSentences() {
        let ko = "통밀 캉파뉴\n강력분 500g\n물 350g\n소금 10g\n르방 100g\n"
        for line in [
            "230도에서 40분 굽기", "오븐을 250도로 예열한다", "1. 섞는다\n2. 230도에서 40분 굽는다",
            "250도까지 예열 후 230도에 20분", "실온 24도쯤에서 4시간", "오븐 250 예열", "30분 간격으로 3번 접기",
        ] {
            #expect(
                totals(ko + line)
                    == Totals(name: "통밀 캉파뉴", flour: 500, water: 350, salt: 10, levain: 100, hydration: 1),
                "\(line)")
        }
        let en = "Country Loaf\n450g bread flour\n375g water\n10g salt\n100g starter\n"
        for line in [
            "Bake at 450F for 45 minutes", "Bake at 230 C for 45 minutes", "Bake at 450 degrees for 45 minutes",
            "220-230C for 40 min", "Preheat oven to 250C.", "Preheat Dutch oven to 500", "Stretch and fold 3 times",
            "Do 4 sets of folds", "Rest 30 min, fold 3 times.", "Shape into 2 boules",
            "Score and bake 20 minutes covered, 25 uncovered", "Serves 8", "Makes 12 rolls", "Yield: 2",
            "Préchauffer le four à 250 C", "Faire 3 rabats",
        ] {
            #expect(
                totals(en + line)
                    == Totals(name: "Country Loaf", flour: 450, water: 375, salt: 10, levain: 100, hydration: 1),
                "\(line)")
        }
        // 르방 빌드 섹션의 온도 줄도 르방 무게에 더해지지 않는다
        #expect(
            totals("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n25도에서 8시간\n본반죽\n강력분 500g\n물 350g\n소금 10g").levain
                == 120)
    }

    @Test("온도·조리 낱말이 든 재료 줄은 그대로 읽는다")
    func ingredientLinesWithMethodWords() {
        let base = "강력분 500g\n소금 10g\n르방 100g\n"
        // 온도 뒤에 조사가 붙어도 앞의 양은 물이다
        #expect(totals(base + "물 350 30도로 데워서").water == 350)
        #expect(totals(base + "water 350 30C").water == 350)
        for (line, extra) in [
            ("구운 호두 80", "구운 호두 80"), ("발효 버터 50", "발효 버터 50"), ("오븐 건조 토마토 50", "오븐 건조 토마토 50"),
            ("포도 30", "포도 30"), ("도우 컨디셔너 5", "도우 컨디셔너 5"),
            ("Oven-dried tomatoes 50", "Oven-dried tomatoes 50"), ("Baking powder 5", "Baking powder 5"),
            ("Roasted walnuts 80", "Roasted walnuts 80"), ("Vitamin C 2g", "Vitamin C 2"),
            ("Bake-stable chocolate 80", "Bake-stable chocolate 80"),
        ] {
            #expect(totals(base + "물 350g\n" + line).extras == [extra], "\(line)")
        }
    }

    @Test("르방 낱말 머리글은 제목·재료 줄·베이커스 % 줄·공정 속 낱말과 헷갈리지 않는다")
    func bareLevainHeaderGuards() {
        // 뒤쪽 공정의 단계 제목 "1. 반죽"은 반죽 머리글이 아니다 — '재료' 머리글에서 빌드가 끝난다
        #expect(
            totals("르방\n스타터 20g\n강력분 40g\n물 40g\n\n재료\n강력분 500g\n물 350g\n소금 10g\n\n만드는 법\n1. 반죽\n2. 굽기")
                == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 100, hydration: 1))
        // 제목이 'Levain'뿐이고 공정에만 'Dough' 줄이 있다
        #expect(
            totals("Levain\n500g flour\n350g water\n10g salt\n100g starter\n\nMethod\nDough\nMix the final dough and rest.")
                == Totals(name: "Levain", flour: 500, water: 350, salt: 10, levain: 100, hydration: 1))
        // 베이커스 % 요약 줄 "Levain 20%"는 머리글이 아니다
        #expect(
            totals(
                "Country Sourdough\nHydration 75%\nLevain 20%\n\n500g bread flour\n375g water\n100g levain\n10g salt\n\nDough\nMix everything and rest 30 min."
            ) == Totals(name: "Country Sourdough", flour: 500, water: 375, salt: 10, levain: 100, hydration: 1))
        // 재료 목록 한가운데의 양 없는 르방 줄은 머리글이 아니다
        #expect(
            totals("[재료]\n강력분 500g\n물 350g\n소금 10g\n르방 (스타터)\n올리브오일 20g\n호두 80g\n\n[반죽]\n강력분 50g을 덧가루로 쓴다").extras
                == ["올리브오일 20", "호두 80"])
        // 본반죽 재료 뒤의 빌드 섹션 — 그 뒤 '반죽' 단계의 서술문은 재료가 아니다
        #expect(
            totals(
                "강력분 500g\n물 350g\n소금 10g\n르방 100g\n\n르방 만들기\n스타터 20g\n밀가루 40g\n물 40g\n\n반죽\n물 350g에 르방 100g을 풀고 강력분 500g을 넣어 섞는다\n소금 10g은 30분 뒤에 넣는다"
            ) == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 100, hydration: 1))
        // '르방 만들기' 바로 다음의 '재료'는 빌드의 머리글이다
        #expect(
            totals("르방 만들기\n재료\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n재료\n강력분 500g\n물 350g\n소금 10g")
                == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 120, hydration: 1))
    }

    @Test("르방·반죽 머리글의 여러 표기")
    func headerVariants() {
        for header in [
            "반죽 만들기", "반죽하기", "메인반죽", "빵 반죽", "Dough Mix", "Pâte", "Pétrissage", "재료", "Ingredients",
            "Final dough - 2 loaves", "Dough (makes 2 loaves)", "Autolyse", "Mix",
        ] {
            #expect(
                totals("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n\n\(header)\n강력분 500g\n물 350g\n소금 10g")
                    == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 120, hydration: 1),
                "\(header)")
        }
        for (levain, dough) in [
            ("Leaven", "Dough"), ("르방 (전날 밤)", "본반죽"), ("르방 준비", "반죽"), ("Pour le levain", "Pour la pâte"),
            ("Levain (8:00 a.m.)", "Dough (1:00 p.m.)"), ("**Levain**", "**Dough**"), ("Pre-ferment", "Final dough"),
        ] {
            #expect(
                totals("\(levain)\n스타터 20g\n밀가루 50g\n물 50g\n\n\(dough)\n강력분 500g\n물 350g\n소금 10g")
                    == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 120, hydration: 1),
                "\(levain)")
        }
        // 빌드 섹션은 빈 줄 뒤의 다른 섹션 머리글에서도 끝난다
        #expect(
            totals(
                "Multigrain Sourdough\n\nLevain\n20g starter\n50g flour\n50g water\n\nSoaker\n100g seed mix\n100g boiling water\n\nDough\n450g bread flour\n50g whole wheat flour\n300g water\n10g salt"
            )
                == Totals(
                    name: "Multigrain Sourdough", flour: 500, water: 400, salt: 10, levain: 120, hydration: 1,
                    extras: ["seed mix 100"]))
        // 본반죽 뒤에 온 르방 섹션
        #expect(
            totals(
                "Seeded Sourdough\n\nDough\n450g bread flour\n50g rye flour\n375g water\n10g salt\n100g levain\n\nLevain\n20g starter\n40g flour\n40g water"
            ) == Totals(name: "Seeded Sourdough", flour: 500, water: 375, salt: 10, levain: 100, hydration: 1))
    }

    @Test("조리 문장의 여러 표기 — 조사 붙은 온도·믹서 단수·쉼표로 이은 줄·분량 줄")
    func methodSentenceVariants() {
        let ko = "통밀 캉파뉴\n강력분 500g\n물 350g\n소금 10g\n르방 100g\n"
        for line in [
            "물은 30도가 좋아요", "230도에서는 뚜껑 덮고 20분", "28도를 넘지 않게 발효", "250도부터 시작해 230도로 낮춘다",
            "믹싱 1단 3분, 2단 5분", "스팀 250 15분", "물온도 30", "코일폴드 2세트", "오븐 250 예열, 230 20분, 210 20분",
        ] {
            #expect(
                totals(ko + line)
                    == Totals(name: "통밀 캉파뉴", flour: 500, water: 350, salt: 10, levain: 100, hydration: 1),
                "\(line)")
        }
        let en = "Country Loaf\n450g bread flour\n375g water\n10g salt\n100g starter\n"
        for line in [
            "Dutch oven 475, lid on 20, lid off 25", "Oven 450", "Then bake at 450", "Bake at 230c for 40 min",
            "Makes 2 loaves (900 g each)", "Makes 100 g levain", "Step 2: add 20 more", "Add salt, rest 30",
            "Use 2 bannetons", "Dough temp 78", "Enfournez 25", "Pour 2 pains",
            "Use when it has risen about 2.5 times.",
        ] {
            #expect(
                totals(en + line)
                    == Totals(name: "Country Loaf", flour: 450, water: 375, salt: 10, levain: 100, hydration: 1),
                "\(line)")
        }
        // 꾸밈말에 조리 낱말이 든 재료는 남는다
        #expect(totals(ko + "오븐에 구운 호두 80\n접기용 버터 250").extras == ["오븐에 구운 호두 80", "접기용 버터 250"])
        // 도 기호 없는 'C'가 컵·부피일 수 있는 줄은 건드리지 않는다
        let cc = RecipeTextParser.parse(RecipeTextParser.cleanForParsing("강력분 300g\n우유 200 c.c."))
        #expect(cc.input.liquids.map(\.grams) == [200])
        // 도 기호 없이 대문자 C·F를 붙인 온도
        #expect(totals(ko + "230C 45 min\nOven 250C, lid on 20 min, lid off 230C 20 min").extras == [])
    }

    @Test("여러 단계 르방 빌드는 한 빌드로 읽고, 탕종 같은 다른 섹션에서 끝난다")
    func multiStageBuild() {
        #expect(
            totals("르방 만들기\n스타터 10g\n밀가루 20g\n물 20g\n\n2차 리프레시\n밀가루 100g\n물 100g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g")
                == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 250, hydration: 1))
        // 먹이 낱말이 없어도 때를 적은 머리글 아래가 르방·밀가루·물뿐이면 다음 단계다
        #expect(
            totals(
                "르방 뒤흐 리프레시\n르방 100g\n밀가루 200g\n물 100g\n\n다음날\n르방 100g\n밀가루 200g\n물 100g\n\n본반죽\n강력분 1000g\n물 680g\n소금 20g\n르방 뒤흐 200g"
            ) == Totals(name: nil, flour: 1000, water: 680, salt: 20, levain: 200, hydration: 0.5))
        for header in ["Second build", "Evening"] {
            #expect(
                totals(
                    "Levain\n20g starter\n50g flour\n50g water\n\n\(header)\n100g flour\n100g water\n\nDough\n450g bread flour\n300g water\n10g salt"
                ) == Totals(name: nil, flour: 450, water: 300, salt: 10, levain: 320, hydration: 1),
                "\(header)")
        }
        // 탕종(밀가루 + 물)은 르방 빌드가 아니다 — 본반죽의 밀가루·물이다
        #expect(
            totals(
                "Levain\n20g starter\n50g flour\n50g water\n\nTangzhong\n25g flour\n125g water\n\nDough\n450g bread flour\n200g water\n10g salt"
            ) == Totals(name: nil, flour: 475, water: 325, salt: 10, levain: 120, hydration: 1))
    }

    @Test("분량 머리·조리 동사 뒤에 이어 쓴 배합은 머리만 떼고 읽는다")
    func ingredientsAfterYieldOrMethodLead() {
        let fr = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "Pour 2 pains : 1 kg de farine T65, 700 g d'eau, 20 g de sel, 200 g de levain"))
        #expect(fr.input.flours.map(\.name) == ["de farine T65"])
        #expect(fr.input.flours.map(\.grams) == [1000])
        #expect([fr.input.water, fr.input.salt, fr.input.levain.grams] == [700, 20, 200])
        let en = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing("Makes 2 loaves: 1000g flour, 700g water, 20g salt, 200g starter"))
        #expect(en.input.flours.map(\.name) == ["flour"])
        #expect(en.input.flours.map(\.grams) == [1000])
        #expect([en.input.water, en.input.salt, en.input.levain.grams] == [700, 20, 200])
        #expect(en.pieces == 2)
        // 쌍점 뒤가 배합이 아니면 분량 줄 그대로다
        for line in ["Yield: 2", "Makes 2: 900 g each"] {
            #expect(
                totals("Country Loaf\n\(line)\n450g bread flour\n375g water\n10g salt\n100g starter")
                    == Totals(name: "Country Loaf", flour: 450, water: 375, salt: 10, levain: 100, hydration: 1),
                "\(line)")
        }
        for text in [
            "Mix flour 500, water 350, salt 10, starter 100", "Mix: flour 500, water 350, salt 10, starter 100",
            "반죽온도 26 / 강력분 500 / 물 350 / 소금 10 / 르방 100",
        ] {
            #expect(
                totals(text) == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 100, hydration: 1),
                "\(text)")
        }
        #expect(
            RecipeTextParser.parse("Mix flour 500, water 350, salt 10, starter 100").input.flours.map(\.name)
                == ["flour"])
    }

    @Test("괄호 속 메모·꾸밈말에 든 조리 낱말은 재료 줄을 지우지 않는다")
    func methodWordsInNotes() {
        let r = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing("강력분 500g\n물 350g\n소금 10g\n르방 100g\n호두 80 (10분 굽기)\n크랜베리 60 (럼에 불리기)"))
        #expect(r.input.extras.map(\.grams) == [80, 60])
        for line in ["Room temp water 325", "Cool water 325", "Room temperature water 325"] {
            #expect(
                totals("Bread flour 450\n\(line)\nSalt 10\nStarter 100")
                    == Totals(name: nil, flour: 450, water: 325, salt: 10, levain: 100, hydration: 1),
                "\(line)")
        }
        // 재료가 뒤따르지 않는 cool·temperature 줄은 여전히 조리 문장이다
        #expect(
            totals("Bread flour 450g\nwater 325g\nSalt 10g\nStarter 100g\nCool 2 hours on a rack\nRoom temperature 24")
                == Totals(name: nil, flour: 450, water: 325, salt: 10, levain: 100, hydration: 1))
    }

    @Test("폭 없는 공백·BOM만 든 줄은 빈 줄이다")
    func zeroWidthLines() {
        #expect(
            totals("르방\n\u{200B}\n스타터 20g\n밀가루 50g\n물 50g\n\u{200B}\n본반죽\n\u{200B}\n강력분 500g\n물 350g\n소금 10g")
                == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 120, hydration: 1))
        #expect(
            totals("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n\u{200B}\n토핑\n오트밀 30g\n\u{200B}\n본반죽\n강력분 500g\n물 350g\n소금 10g")
                == Totals(
                    name: nil, flour: 500, water: 350, salt: 10, levain: 120, hydration: 1, extras: []))
        #expect(
            totals("450g bread flour\n375g water\n10g salt\n\u{FEFF}Step 2: add 20 more")
                == Totals(name: nil, flour: 450, water: 375, salt: 10, levain: 0, hydration: 1))
    }
    @Test("빌드의 다음 단계와 다른 준비 단계를 가린다")
    func buildStagesAndOtherPreps() {
        func t(_ flour: Double, _ water: Double, _ salt: Double, _ levain: Double) -> Totals {
            Totals(name: nil, flour: flour, water: water, salt: salt, levain: levain, hydration: 1)
        }
        // 때 낱말이 붙은 오토리즈·탕종·Soaker는 본반죽의 밀가루·물이다
        #expect(
            totals("Levain\nstarter 20g\nflour 50g\nwater 50g\n\nMorning autolyse\nbread flour 450g\nwater 330g\n\nMix\nlevain 100g\nsalt 10g")
                == t(450, 330, 10, 100))
        #expect(
            totals("르방 만들기\n스타터 20g\n강력분 50g\n물 50g\n\n탕종 (전날 밤)\n강력분 30g\n물 150g\n\n본반죽\n강력분 470g\n소금 9g")
                == t(500, 150, 9, 120))
        #expect(
            totals(
                "Levain\n20g starter\n50g flour\n50g water\n\nOvernight soaker\n100g flour\n100g water\n\nDough\n450g bread flour\n300g water\n10g salt"
            ) == t(550, 400, 10, 120))
        // 먹이·때 낱말의 여러 표기
        for header in ["2차 피딩", "2차 리프레쉬", "밥 주기"] {
            #expect(
                totals("르방 만들기\n스타터 10g\n강력분 20g\n물 20g\n\n\(header)\n강력분 100g\n물 100g\n\n본반죽\n강력분 800g\n물 600g\n소금 18g")
                    == t(800, 600, 18, 250), "\(header)")
        }
        #expect(
            totals(
                "Levain\n10g starter\n20g flour\n20g water\n\nAfternoon\n100g flour\n100g water\n\nDough\n800g bread flour\n600g water\n18g salt"
            ) == t(800, 600, 18, 250))
        #expect(
            totals("Levain\nLevain 20 g\nfarine 40 g\neau 40 g\n\nLe soir\nfarine 100 g\neau 100 g\n\nPâte\nfarine T65 900 g\neau 630 g\nsel 18 g")
                == t(900, 630, 18, 300))
        // 먹이 낱말이 있어도 반죽·믹싱 머리글이나 소금이 든 묶음은 본반죽이다
        #expect(
            totals(
                "Levain build\nstarter 20g\nflour 100g\nwater 100g\n\nSecond stage: dough\nbread flour 900g\nwater 650g\nlevain 200g\nsalt 20g"
            ) == t(900, 650, 20, 200))
        #expect(
            totals("Levain build\nstarter 20g\nflour 100g\nwater 100g\n\nMixing\nbread flour 900g\nwater 650g\nlevain 200g\n\nSalt 20g")
                == t(900, 650, 20, 200))
    }

    @Test("다음 단계가 넘겨받은 르방으로 시작하면 앞 단계는 그 양만 남는다")
    func carriedLevain() {
        #expect(
            totals("르방 만들기\n스타터 20g\n강력분 100g\n물 100g\n\n아침\n르방 40g\n강력분 100g\n물 100g\n\n본반죽\n강력분 800g\n물 600g\n소금 18g")
                .levain == 240)
        #expect(
            totals(
                "르방 만들기\n스타터 10g\n강력분 20g\n물 20g\n\n2차 리프레시\n1차 르방 50g\n강력분 100g\n물 100g\n\n본반죽\n강력분 800g\n물 600g\n르방 전량\n소금 18g"
            ).levain == 250)
        #expect(
            totals(
                "Levain\n20g starter\n50g flour\n50g water\n\nSecond build\nlevain 20g\nflour 100g\nwater 100g\n\nDough\n450g bread flour\n300g water\n10g salt"
            ) == Totals(name: nil, flour: 450, water: 300, salt: 10, levain: 220, hydration: 1))
    }

    @Test("머리글의 시각은 재료 양이 아니다")
    func clockTimesInHeaders() {
        for text in [
            "르방 (전날 밤 10시)\n스타터 20g\n강력분 50g\n물 50g\n\n본반죽 (아침 8시)\n강력분 500g\n물 350g\n소금 10g",
            "르방 만들기 (밤 10시)\n스타터 20g\n강력분 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g",
            "Levain (10 p.m.)\n20g starter\n50g flour\n50g water\n\nDough (8 a.m.)\n500g flour\n350g water\n10g salt",
        ] {
            #expect(
                totals(text) == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 120, hydration: 1),
                "\(text)")
        }
        for line in ["아침 8시에 반죽 시작", "아침 8시 반죽"] {
            #expect(totals("캉파뉴\n강력분 500\n물 350\n소금 10\n르방 100\n\(line)").extras.isEmpty, "\(line)")
        }
        // 시럽은 시각이 아니다
        #expect(totals("메이플 시럽 30g\n강력분 500g\n물 350g").extras == ["메이플 시럽 30"])
    }

    @Test("분량 줄 뒤의 배합 — 줄표 구분·액체나 이스트가 먼저 오는 목록")
    func yieldLeadVariants() {
        for (text, flour) in [
            ("Makes 2 loaves – 1000g flour, 700g water, 20g salt, 200g starter", 1000.0),
            ("Makes 2 loaves - 1000g flour, 700g water, 20g salt, 200g starter", 1000.0),
            ("Yield: 2 loaves: 1000g flour, 700g water, 20g salt, 200g starter", 1000.0),
            ("Serves 8 — 500g flour, 350g water, 10g salt, 100g starter", 500.0),
        ] {
            let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
            #expect(r.input.flours.map(\.name) == ["flour"], "\(text)")
            #expect(r.input.flours.map(\.grams) == [flour], "\(text)")
        }
        for line in ["Makes 2-3 loaves", "Yield: 2 loaves – about 900 g each"] {
            #expect(
                totals("Country Loaf\n\(line)\n450g bread flour\n375g water\n10g salt\n100g starter")
                    == Totals(name: "Country Loaf", flour: 450, water: 375, salt: 10, levain: 100, hydration: 1),
                "\(line)")
        }
        let milk = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing("Makes 12 rolls: 400g milk, 600g flour, 10g salt, 60g butter, 120g starter"))
        #expect(milk.input.liquids.map(\.name) == ["milk"])
        #expect(milk.input.liquids.map(\.grams) == [400])
        #expect(milk.input.liquids.map(\.waterRatio) == [0.88])
        #expect(milk.input.flours.map(\.grams) == [600])
        #expect(milk.input.extras.map(\.name) == ["butter"])
        #expect(milk.input.extras.map(\.grams) == [60])
        #expect(
            RecipeTextParser.parse(RecipeTextParser.cleanForParsing("Serves 4: 3g yeast, 500g flour, 325g water, 10g salt"))
                .input.yeast.grams == 3)
        let lait = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "Pour 6 personnes : 300 g de lait, 500 g de farine, 10 g de sel, 100 g de levain"))
        #expect(lait.input.liquids.map(\.grams) == [300])
    }

    @Test("조리 동사로 이어 쓴 배합 — 뒤 조각의 동사도 떼고, 굽기 줄의 스팀 물은 거른다")
    func methodLeadIngredientLists() {
        for text in [
            "Autolyse flour 500, water 350, add levain 100, salt 10",
            "Mélangez farine 500, eau 350, ajoutez sel 10, levain 100",
        ] {
            #expect(
                totals(text) == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 100, hydration: 1),
                "\(text)")
        }
        #expect(totals("Mix flour 500, water 350, add salt 10").salt == 10)
        // 머리 조각이 조리 문장이면 뒤 조각의 소금을 다시 더하지 않는다
        #expect(totals("Bread flour 500\nWater 350\nSalt 10\nStarter 100\nRest 30, add salt 10").salt == 10)
        for line in [
            "오븐 250 예열, 끓는 물 200 붓기", "Preheat oven 250, pour boiling water 200 into tray",
            "Four 250, eau 100 dans le lèche-frite",
        ] {
            #expect(totals("강력분 500\n물 350\n소금 10\n르방 100\n\n\(line)").water == 350, "\(line)")
        }
        // 괄호 밖에 글자가 없는 굽기 줄
        #expect(totals("강력분 500\n물 350\n소금 10\n르방 100\n230 (20분 굽기)\n250 (예열)").extras.isEmpty)
    }

    @Test("온도 낱말이 꾸미는 재료 줄은 남고 온도 줄은 걸러진다")
    func temperatureWords() {
        func line(_ l: String) -> Totals { totals("Bread flour 450\n\(l)\nSalt 10\nStarter 100") }
        for (l, water) in [
            ("Room temp. water 325", 325.0), ("Cool tap water 330", 330.0), ("Cool\u{00A0}water 325", 325.0),
            ("Room temp\u{00A0}water 325", 325.0), ("Water 350 room temp", 350.0), ("Water at room temp 330", 330.0),
            ("Water, room temp 325", 325.0),
        ] {
            #expect(line(l).water == water, "\(l)")
        }
        #expect(totals("Ingredients (grams)\nBread flour 450\nRoom temp active starter 100\nWater 300\nSalt 9").levain == 100)
        for l in ["Room temp whole milk 320", "Milk, room temperature 320"] {
            let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing("Bread flour 450\n\(l)\nSalt 10\nStarter 100"))
            #expect(r.input.liquids.map(\.grams) == [320], "\(l)")
        }
        #expect(
            totals(
                "Bread flour 450\nWater temp 30\nWater 330\nSalt 10\nStarter 100\nProof at room temp 24\nRoom temp 24\nDough temp 78\nTemp of the water 30\nCool 30\nCool on rack 2 hours"
            ) == Totals(name: nil, flour: 450, water: 330, salt: 10, levain: 100, hydration: 1))
    }

    @Test("로마자·숫자 옆의 폭 없는 공백은 띄어쓰기다")
    func zeroWidthSpaceAsSpace() {
        #expect(
            totals("Bread flour 450g\nWater 300g\n10g\u{200B}salt\nStarter 100g")
                == Totals(name: nil, flour: 450, water: 300, salt: 10, levain: 100, hydration: 1))
        #expect(totals("bread flour 450g\nwater\u{200B}300g\nsalt 9g").water == 300)
        #expect(
            totals("강\u{200B}력분 500g\n물\u{200B}350g\n소금 10g\n르방 100g")
                == Totals(name: nil, flour: 500, water: 350, salt: 10, levain: 100, hydration: 1))
    }
    @Test("빌드 단계 판정이 지나치지 않는다 — 때를 가리키는 반죽 낱말·이름 모를 밀가루·큰 오토리즈·뒤에 쓴 종")
    func buildStageGuards() {
        func t(_ flour: Double, _ water: Double, _ salt: Double, _ levain: Double) -> Totals {
            Totals(name: nil, flour: flour, water: water, salt: salt, levain: levain, hydration: 1)
        }
        #expect(
            totals(
                "르방 만들기\n스타터 20g\n강력분 50g\n물 50g\n\n2차 리프레시 (반죽 4시간 전)\n강력분 100g\n물 100g\n\n본반죽\n강력분 800g\n물 600g\n소금 18g\n르방 전량"
            ) == t(800, 600, 18, 320))
        // 먹이 머리글 아래의 밀가루 이름을 몰라도 소금이 없으면 빌드다
        #expect(
            totals(
                "Levain build\n20g starter\n50g bread flour\n50g water\n\nSecond build\n100g wholemeal\n100g water\n\nDough\n800g bread flour\n600g water\n18g salt\nall of the levain"
            ) == t(800, 600, 18, 320))
        #expect(
            totals(
                "르방 만들기\n스타터 20g\n강력분 50g\n물 50g\n\n2차 리프레시\n백밀 100g\n물 100g\n\n본반죽\n강력분 800g\n물 600g\n소금 18g\n르방 전량"
            ) == t(800, 600, 18, 320))
        // 때 낱말 아래의 큰 밀가루·물 묶음은 본반죽(오토리즈)이다
        #expect(
            totals(
                "Levain (la veille)\nchef 20 g\nfarine T80 50 g\neau 50 g\n\nLe lendemain matin\nfarine T65 900 g\neau 630 g\n\nPétrissage\nlevain 120 g\nsel 18 g"
            ) == t(900, 630, 18, 120))
        #expect(
            totals(
                "Levain build\n20g starter\n50g flour\n50g water\n\nSaturday afternoon\n900g bread flour\n630g water\n\nFinal mix\n120g levain\n18g salt"
            ) == t(900, 630, 18, 120))
        // 종을 뒤에 쓴 한 단계 빌드의 안내 줄은 단계가 아니다
        #expect(
            totals(
                "Levain (night before)\n100g bread flour\n100g water\nStir together, then add:\n20g mature starter\n\nDough\n800g bread flour\n560g water\n18g salt\nall of the levain"
            ) == t(800, 560, 18, 220))
    }

    @Test("분량·조리·온도 규칙이 지나치지 않는다 — 요약 줄·굽기 날·스팀·온도 메모·수 안의 폭 없는 공백")
    func yieldMethodTemperatureGuards() {
        #expect(
            totals(
                "Basic sourdough\nMakes 1 loaf – 500 g flour, 70% hydration\n\n450g bread flour\n50g rye\n350g water\n10g salt\n100g starter"
            ) == Totals(name: "Basic sourdough", flour: 500, water: 350, salt: 10, levain: 100, hydration: 1))
        #expect(
            totals("Sourdough schedule\nFriday night: starter 20, flour 50, water 50\nBake day: flour 500, water 350, salt 10, levain 100")
                == Totals(name: "Sourdough schedule", flour: 500, water: 350, salt: 10, levain: 100, hydration: 1))
        #expect(totals("Mix flour 500, water 350, levain 100, salt 10, bake at 230 with water 50 for steam").water == 350)
        let notes = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "Country sourdough\nBread flour 450\nWhole wheat 50\nWater 350\nSalt 10\nLevain 100\nTarget temp for water: 27\nCool the milk to 30\nKeep the levain at room temp (24-26)\nIf your room temp is above 26, use cold water"
            ))
        #expect([notes.input.water, notes.input.levain.grams] == [350, 100])
        #expect(notes.input.liquids.isEmpty)
        #expect(totals("Water 3\u{200B}50g\nBread flour 500g\nSalt 10g\nStarter 100g").water == 350)
    }

    @Test("손으로 순서를 바꾼 배합표 — 르방·소금 행 뒤의 밀가루 행")
    func ficheSaltBeforeFlours() {
        for text in [
            "〔캉파뉴〕 fiche technique\n\n르방 (리퀴드 liquide 100%)  200.0 g  (18.2%)\n소금  20.0 g  (1.8%)\nT65  900.0 g  (81.8%)\n통밀  100.0 g  (9.1%)\n물 (본반죽)  620.0 g\n호두  80.0 g  (7.3%)",
            "〔Country loaf〕 fiche technique\n\nLiquid levain 100%  200.0 g  (18.2%)\nSalt  20.0 g  (1.8%)\nT65  900.0 g  (81.8%)\nWhole wheat  100.0 g  (9.1%)\nMixing water  620.0 g\nWalnuts  80.0 g  (7.3%)",
        ] {
            let r = RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
            #expect(r.input.flours.map(\.grams) == [900, 100], "\(text)")
            #expect([r.input.water, r.input.salt, r.input.levain.grams] == [620, 20, 200], "\(text)")
            #expect(r.input.extras.map(\.grams) == [80], "\(text)")
        }
        let r = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "〔캉파뉴〕 fiche technique\n\n르방 (리퀴드 liquide 100%)  200.0 g  (20.0%)\n물 (본반죽)  650.0 g\n소금  20.0 g  (2.0%)\nT65  1000.0 g  (100.0%)\n호두  80.0 g  (8.0%)\n합계  1950.0 g"
            ))
        #expect(r.input.flours.map(\.name) == ["T65"])
        #expect(r.input.flours.map(\.grams) == [1000])
        #expect(r.input.extras.map(\.name) == ["호두"])
        #expect(r.input.extras.map(\.grams) == [80])
    }
    @Test("마지막 점검 — 밀가루 하나뿐인 분량 줄·양이 앞선 실온 재료·큰 둘째 먹이·이름 모를 종·액체가 먼저인 배합표")
    func finalChecks() {
        let rolls = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing("Makes 12 rolls: 500g flour, 300g milk, 60g butter, 7g yeast"))
        #expect(rolls.input.flours.map(\.grams) == [500])
        #expect(rolls.input.liquids.map(\.grams) == [300])
        #expect(rolls.input.yeast.grams == 7)
        #expect(rolls.input.extras.map(\.name) == ["butter"])
        #expect(rolls.input.extras.map(\.grams) == [60])
        #expect(
            RecipeTextParser.parse(
                RecipeTextParser.cleanForParsing(
                    "Makes 8 buns – 500g bread flour, 250g milk, 7g yeast, 50g sugar, 1 tsp salt")
            ).input.flours.map(\.grams) == [500])
        // 양이 앞서고 뒤에 실온 메모가 붙은 재료 줄
        #expect(totals("Bread flour 450\nSalt 9\nStarter 90\n330 water, room temp").water == 330)
        #expect(totals("Milk bread\n100 starter at room temp\nBread flour 500\nWater 100\nSalt 9").levain == 100)
        #expect(
            RecipeTextParser.parse(
                RecipeTextParser.cleanForParsing("Bread flour 450\nSalt 9\nStarter 90\nWater 300\n250 milk, at room temperature")
            ).input.liquids.map(\.grams) == [250])
        // 작은 첫 먹이 뒤의 큰 둘째 먹이도 빌드다 (뒤 본반죽보다 가볍다)
        #expect(
            totals(
                "Sourdough loaf\n\nLevain build\n10g starter\n10g whole wheat flour\n10g water\n\nNext morning\n100g bread flour\n100g water\n\nFinal dough\n900g bread flour\n650g water\n18g salt\nall of the levain"
            ) == Totals(name: "Sourdough loaf", flour: 900, water: 650, salt: 18, levain: 230, hydration: 1))
        #expect(
            totals(
                "캉파뉴\n\n르방 만들기\n스타터 10g\n통밀가루 10g\n물 10g\n\n다음날 아침\n강력분 100g\n물 100g\n\n본반죽\n강력분 900g\n물 650g\n소금 18g\n르방 전량"
            ) == Totals(name: "캉파뉴", flour: 900, water: 650, salt: 18, levain: 230, hydration: 1))
        // "Dough day" 아래 르방으로 시작하는 큰 묶음은 본반죽이다 (소금은 뒤 묶음에)
        #expect(
            totals(
                "Levain build\n20g starter\n100g flour\n100g water\n\nDough day\n220g levain\n900g bread flour\n100g whole wheat flour\n700g water\n\nAdd later\n20g salt\n50g water"
            ) == Totals(name: nil, flour: 1000, water: 750, salt: 20, levain: 220, hydration: 1))
        // 르방 낱말이 아닌 종(chef, 종) 뒤 단계의 넘겨받은 르방
        #expect(
            totals(
                "Levain\nchef 20 g\nfarine T65 50 g\neau 50 g\n\nDeuxième rafraîchi\nlevain 120 g\nfarine T80 100 g\neau 100 g\n\nPâte\nfarine T65 900 g\neau 650 g\nsel 18 g"
            ).levain == 320)
        #expect(
            totals("르방 만들기\n종 20g\n강력분 50g\n물 50g\n\n2차 리프레시\n르방 120g\n강력분 100g\n물 100g\n\n본반죽\n강력분 900g\n물 650g\n소금 18g")
                .levain == 320)
        // 손으로 섞은 배합표에서 밀가루보다 먼저 온 액체·이스트 행
        let fiche = RecipeTextParser.parse(
            RecipeTextParser.cleanForParsing(
                "〔캉파뉴〕 fiche technique\n\n르방 (리퀴드 liquide 100%)  200.0 g  (18.2%)\n  ↳ 속 밀가루  100.0 g  (PFF 9.1%)\n소금  20.0 g  (1.8%)\n우유  100.0 g  (9.1%) · 수분 88.0%\n물 (본반죽)  600.0 g\nT65  800.0 g  (72.7%)\nManitoba  200.0 g  (18.2%)\n이스트 (인스턴트 드라이)  2.0 g  (0.2%)\n호두  80.0 g  (7.3%)"
            ))
        #expect(fiche.input.liquids.map(\.name) == ["우유"])
        #expect(fiche.input.liquids.map(\.grams) == [100])
        #expect(fiche.input.yeast.grams == 2)
        #expect(fiche.input.flours.contains { $0.name == "T65" && $0.grams == 800 })
    }
}

// MARK: - 웹 recipeParser.test.ts의 뒤쪽 묶음 — read·dough·parsed 도우미도 웹과 같다

/// 웹 테스트 read의 결과 — 밀가루 합·물(바시나주 포함)·소금·르방·이스트·액체 합·기타 재료("이름 양")
struct ReadDough: Equatable, CustomStringConvertible {
    var flour: Double
    var water: Double
    var salt: Double
    var levain: Double
    var yeast: Double = 0
    var liquids: Double = 0
    var extras: [String] = []

    var description: String {
        "flour=\(flour) water=\(water) salt=\(salt) levain=\(levain) yeast=\(yeast) liquids=\(liquids) extras=\(extras)"
    }
}

/// 웹 `${n}` — 정수는 소수점 없이, 그 밖은 가장 짧은 표기 ("21.6", "0.05")
func jsNumberText(_ v: Double) -> String {
    v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : "\(v)"
}

/// 웹 테스트의 parsed — 정리한 글을 읽은 결과
func parsed(_ text: String) -> ParsedRecipeText {
    RecipeTextParser.parse(RecipeTextParser.cleanForParsing(text))
}

/// 웹 테스트의 read
func read(_ text: String) -> ReadDough {
    let i = parsed(text).input
    return ReadDough(
        flour: i.flours.reduce(0) { $0 + $1.grams }, water: i.water + i.bassinage, salt: i.salt,
        levain: i.levain.grams, yeast: i.yeast.grams, liquids: i.liquids.reduce(0) { $0 + $1.grams },
        extras: i.extras.map { "\($0.name) \(jsNumberText($0.grams))" })
}

/// 웹 테스트의 dough — 기대하는 read 결과
func dough(
    _ flour: Double, _ water: Double, _ salt: Double, _ levain: Double, yeast: Double = 0, liquids: Double = 0,
    extras: [String] = []
) -> ReadDough {
    ReadDough(flour: flour, water: water, salt: salt, levain: levain, yeast: yeast, liquids: liquids, extras: extras)
}

/// 긴 글을 읽는 데 걸린 시간의 상한 — 웹 테스트는 1.5초. 이 테스트는 최적화하지 않은 빌드(swift test)로 돌고 다른 테스트와 함께
/// 돌아 몇 배 느리다(최적화 빌드에서는 가장 느린 글도 0.8초 아래, 혼자 돈 최적화하지 않은 빌드에서 3초 아래 — 테스트가 늘어 함께 돌 때
/// 7초까지 걸린 적이 있다, 2026-12). 글 길이의 제곱으로 폭주하는 꼴은 이 길이(8만 자)에서 수 분이 걸려 이 상한으로도 잡힌다. CI의 옛 런타임
/// 시뮬레이터는 수십 배 느려 거기선 폭주만 잡는다 — 시뮬레이터 테스트는 CI를 TEST_RUNNER_CI로 받는다(ios.yml)
let longInputLimit: Duration = ProcessInfo.processInfo.environment["CI"] == nil ? .seconds(12) : .seconds(90)

/// 글마다 읽는 시간이 상한 아래인가 — 넘은 글의 머리와 걸린 시간. 검증 빌드(PARSER_CHECKS)는 빠른 길 옆에서 원래의 느린 계산도
/// 함께 돌리므로 시간을 재지 않는다
func slowInputs(_ texts: [String]) -> [String] {
    #if PARSER_CHECKS
    return []
    #else
    let clock = ContinuousClock()
    return texts.compactMap { text in
        let elapsed = clock.measure { _ = parsed(text) }
        return elapsed < longInputLimit ? nil : "\(text.prefix(40)) — \(elapsed)"
    }
    #endif
}

/// 웹 `unit.repeat(Math.ceil(length / unit.length)).slice(0, length)` — UTF-16 길이로 자른다
func fill(_ unit: String, _ length: Int) -> String {
    let count = (length + unit.utf16.count - 1) / unit.utf16.count
    let whole = String(repeating: unit, count: count)
    let units = whole.utf16
    return String(whole[..<units.index(units.startIndex, offsetBy: length)])
}

@Suite("조각 나누기·단위·표·줄 잇기")
struct SplitUnitTableTests {
    @Test("짝 없는 ')'(이모티콘·줄 안의 번호)는 괄호가 아니라 구분자를 가리지 않는다")
    func unmatchedParens() {
        for text in [
            "500g flour, 350g water, 10g salt, 100g starter :)",
            "재료: 1) 강력분 500g, 2) 물 350g, 3) 소금 10g, 4) 르방 100g",
            "강력분 500 / 물 350 / 소금 10 / 르방 100 :)",
            "강력분 500g, 물 350g, 소금 10g, 르방 100g 넣었어요:)",
            "- 500g flour, 350g water, 10g salt, 100g starter :-)",
            "Flour 500g; water 350g; salt 10g; starter 100g ;)",
            "Loaf / 1. 500g bread flour / 2) 350g water / 3. salt 10g / 4) starter 100g",
            "밀가루 500g + 물 350g + 소금 10g + 르방 100g ^^)",
            // 짝이 맞는 괄호 안의 구분자는 겹친 괄호 속에서도 부연이다
            "Flour 500g (400g bread (King Arthur, organic), 100g rye), water 350g, salt 10g, starter 100g",
            // 예전에 구분 표시로 쓰던 글자가 원문에 있어도 그대로 구분자다
            "강력분 500g \u{23AE} 물 350g \u{23AE} 소금 10g \u{23AE} 르방 100g",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
        #expect(RecipeTextParser.parse("재료: 1) 강력분 500g, 2) 물 350g").input.flours.first?.name == "강력분")
    }

    @Test("글 뒤의 이모지는 양이 적힌 다음 조각을 연다")
    func emojiSeparators() {
        for text in [
            "\u{2714}\u{FE0F} 강력분 500g \u{2714}\u{FE0F} 물 350g \u{2714}\u{FE0F} 소금 10g \u{2714}\u{FE0F} 르방 100g",
            "\u{1F33E} 강력분 500g \u{1F4A7} 물 350g \u{1F9C2} 소금 10g \u{1FAD9} 르방 100g",
            "강력분 500g \u{2764}\u{FE0F} 물 350g \u{2764}\u{FE0F} 소금 10g \u{2764}\u{FE0F} 르방 100g \u{2764}\u{FE0F}",
            "오늘은 캄파뉴 레시피 공유해요 \u{1F64C} 강력분 500g, 물 350g, 소금 10g, 르방 100g",
            // 이모지 뒤에 양이 없으면 앞 재료에 딸린 말이다
            "소금 10g \u{2764}\u{FE0F} 게랑드, 물 350g, 강력분 500g, 르방 100g \u{1F33E} 뒤흐",
            "Bob's Red Mill® bread flour 500g, water 350g, salt 10g, starter 100g",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
        #expect(RecipeTextParser.parse("소금 10g, 물 350g, 강력분 500g, 르방 100g \u{1F33E} 뒤흐").input.levain.hydration == 0.5)
        #expect(
            RecipeTextParser.parse("오늘은 캄파뉴 레시피 공유해요 \u{1F64C} 강력분 500g, 물 350g").input.flours.first?.name == "강력분")
        // 머리말의 르방 낱말이 첫 재료를 르방으로 만들지 않는다
        let caption = parsed(
            "르방 소금빵 레시피 저장해두세요\u{1F4CC} 강력분 250g, 박력분 50g, 설탕 20g, 소금 5g, 르방 60g, 우유 100g, 물 80g, 버터 20g \u{2795} 속버터 10g씩 8개, 펄솔트 약간. 1차 발효 4시간, 분할 8개, 2차 발효 2시간, 200도 15분!"
        )
        #expect(caption.input.flours.map { "\($0.name) \(jsNumberText($0.grams))" } == ["강력분 250", "박력분 50"])
        #expect(
            [caption.input.water, caption.input.salt, caption.input.levain.grams, caption.pieces ?? -1] == [80, 5, 60, 8])
        // 줄 머리의 이모지와 제목 속 이모지는 그대로다
        #expect(parsed("주말 캉파뉴 \u{1F35E} 레시피\n강력분 500g\n물 350g").name == "주말 캉파뉴 \u{1F35E} 레시피")
    }

    @Test("사진 인식 숫자 고치기는 낱말 'log'를 건드리지 않는다")
    func ocrDigitsKeepLog() {
        let log = parsed("Sourdough log\n\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g\nShape into a log and bake.")
        #expect(log.name == "Sourdough log")
        #expect(log.input.extras.isEmpty)
        #expect(
            read("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nBrush the log with water before baking.")
                == dough(500, 350, 10, 100))
        #expect(
            parsed("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nMethod\nRoll the dough into a tight log, seam side down.")
                .methodNote == "Method\nRoll the dough into a tight log, seam side down.")
        // 진짜 숫자나 대문자 O가 섞인 표기는 고친다
        for text in ["Flour 5OOg\nWater 35Og\nSalt lOg\nStarter l00g", "Flour 5oog\nWater 35og\nSalt 1og\nStarter IOOg"] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
    }

    @Test("이름 없이 이어 쓴 '+' 뒤의 양은 앞 재료에 더한다")
    func plusContinuation() {
        #expect(read("Flour 1000g\nWater 700g + 50g after autolyse\nSalt 20g\nLeaven 200g") == dough(1000, 750, 20, 200))
        for text in [
            "강력분 500g\n물 325g + 25g (조절)\n소금 10g\n르방 100g",
            "강력분 500g\n물 325g + 추가 25g\n소금 10g\n르방 100g",
            "강력분 500g\n물 300g + 나중에 50g\n소금 10g\n르방 100g",
            "Flour 500g\nWater 320g + 30g later\nSalt 10g\nStarter 80g + 20g extra",
            "Flour 500g\nWater 300g + 50g reserved\nSalt 10g\nStarter 100g",
            "Flour 500g\n320g water + 30g later\nSalt 10g\nStarter 100g",
            "Farine 500 g\nEau 325 g + 25 g après autolyse\nSel 10 g\nLevain 100 g",
            // 덧붙인 말의 재료 낱말(salt)이 줄의 종류를 바꾸지 않는다
            "Flour 500g\nWater 325g + 25g to dissolve the salt\nSalt 10g\nStarter 100g",
            // 바시나주 낱말이 있으면 바시나주다 (물 + 바시나주 = 350)
            "Farine 500 g\nEau 325 g + 25 g de bassinage\nSel 10 g\nLevain 100 g",
            // 더한 값과 같은 합계는 양이 아니고, 합계를 앞에 쓴 꼴은 내역만 읽는다
            "강력분 300 + 통밀 200 = 500g\n물 350g\n소금 10g\n르방 100g",
            "밀가루 500g = 강력분 400g + 통밀 100g\n물 350g\n소금 10g\n르방 100g",
            // 아는 재료 이름이 붙은 조각과 반죽 밖에 쓰는 조각은 따로 읽는다
            "Flour 450g + 50g whole wheat\nWater 350g\nSalt 10g\nStarter 100g",
            "Rye flour 100g + 20g for dusting\nBread flour 400g\nWater 350g\nSalt 10g\nStarter 100g",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
        #expect(RecipeTextParser.parse("Farine 500 g\nEau 325 g + 25 g de bassinage").input.bassinage == 25)
        #expect(
            RecipeTextParser.parse("Flour 400g + 100g\nWater 350g").input.flours.map {
                "\($0.name) \(jsNumberText($0.grams))"
            } == ["Flour 500"])
        // 같은 순서로 적은 다른 재료는 그대로 다른 재료다
        #expect(
            read("Flour 500g\n350g water + 20g honey\nSalt 10g\nStarter 100g")
                == dough(500, 350, 10, 100, extras: ["honey 20"]))
        #expect(read("Flour 500g\nWater 350g + 20g extra virgin olive oil\nSalt 10g\nStarter 100g").water == 370)
        #expect(
            read("500g flour\n350g water\n40 g sugar + 10 g salt + 1 egg (50 g)\n100g starter")
                == dough(500, 350, 10, 100, liquids: 50, extras: ["sugar 40"]))
    }

    @Test("괄호 앞 이름이 재료면 괄호 속 내역은 그 재료다 — 제목 뒤의 재료 목록은 아니다")
    func labelledParenthesis() {
        for text in [
            "Flour (400g bread, 100g whole wheat)\nWater 350g\nSalt 10g\nStarter 100g",
            "Flour (bread 400g, whole wheat 100g)\nWater (300g at first, 50g later)\nSalt 10g\nStarter 100g",
            "강력분 500g\n물 (처음 300g, 나중에 50g)\n소금 10g\n르방 100g",
            "Flour mix (400g bread, 50g spelt, 50g einkorn)\nWater 350g\nSalt 10g\nStarter 100g",
            "밀가루 (강력 400g, 통밀 100g)\n물 350g\n소금 10g\n르방 100g",
            // 겹친 괄호가 있는 목록, 뒤에 이모티콘이 붙은 목록
            "Autolyse (450g bread flour (King Arthur), 50g whole wheat, 350g water)\nSalt 10g\nStarter 100g",
            "오토리즈 (강력분 450g, 통밀 50g, 물 350g) :)\n소금 10g\n르방 100g",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
        // 제목에 밀가루·르방 낱말이 있어도 괄호 속의 다른 재료는 제 종류로 읽는다
        #expect(
            read("Rye bread (300g rye flour, 200g bread flour, 350g water, 10g salt, 100g starter, 8g caraway seeds)")
                == dough(500, 350, 10, 100, extras: ["caraway seeds 8"]))
        #expect(
            read(
                "Whole wheat sourdough (400g bread flour, 100g whole wheat, 350g water, 10g salt, 100g starter, 20g honey)"
            ) == dough(500, 350, 10, 100, extras: ["honey 20"]))
        #expect(
            read("오늘의 빵 \u{1F35E} 르방 식빵 (Farine T65 : 150 g | Sel : 10 g | 블랙올리브 80g)")
                == dough(150, 0, 10, 0, extras: ["블랙올리브 80"]))
        // 뒤 조각이 다른 재료면 이름을 물려받지 않는다
        #expect(
            read("Flour 500g\nMilk (200g whole, 50g cream)\nSalt 10g")
                == dough(500, 0, 10, 0, liquids: 200, extras: ["cream 50"]))
    }

    @Test("둘 중 하나를 고르는 표기는 앞의 것만 읽는다")
    func alternatives() {
        func yeast(_ text: String) -> Yeast { parsed(text).input.yeast }
        #expect(yeast("500g bread flour\n350g water\n10g salt\n7g instant yeast or 21g fresh yeast") == Yeast(type: .instant, grams: 7))
        #expect(yeast("Flour 500g\nWater 350g\nSalt 10g\n7g instant yeast, or 21g fresh yeast") == Yeast(type: .instant, grams: 7))
        #expect(
            yeast("500 g de farine\n350 g d'eau\n10 g de sel\n10 g de levure fraîche ou 4 g de levure sèche")
                == Yeast(type: .fresh, grams: 10))
        #expect(yeast("강력분 500g\n물 350g\n소금 10g\n인스턴트 이스트 3g 또는 생이스트 9g") == Yeast(type: .instant, grams: 3))
        #expect(
            read("500g bread flour or 500g all-purpose flour\n350g water\n10g fine sea salt or 12g kosher salt\n100g starter")
                == dough(500, 350, 10, 100))
        #expect(read("Flour 500g\nWater 350g or 350ml\nSalt 10g\nStarter 100g") == dough(500, 350, 10, 100))
        #expect(read("강력분 500g\n물 350g\n소금 10g\n버터 50g 혹은 올리브유 40g").extras == ["버터 50"])
        // 고르는 말이 다른 낱말의 일부이거나 뒤에 고를 것이 없으면 그대로다
        #expect(read("500g orange juice 350g water") == dough(0, 350, 0, 0, extras: ["orange juice 500"]))
        #expect(RecipeTextParser.parse("Sourdough Calculator or\nFlour 500g").name == "Sourdough Calculator or")
    }

    @Test("리터는 액체 재료 줄에서만 양이다 — 용기·오븐의 크기와 스팀 물은 아니다")
    func litresOnLiquidLines() {
        for text in [
            "Equipment: 5 qt (4.7 L) Dutch oven, banneton\n\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g",
            "강력분 500g\n물 350g\n소금 10g\n르방 100g\n2L 용기에 넣어 1차 발효\n스팀: 끓는 물 1L",
            "준비물: 20L 오븐, 5L 더치오븐\n강력분 500g\n물 350g\n소금 10g\n르방 100g",
            "Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n3 L eggs\nLoaf pan (1.5 L)\nProof in a 2 l container until doubled\nBake in a 5 L Dutch oven at 230C.",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
            #expect(parsed(text).name == nil, "\(text)")
        }
        #expect(read("Flour 1 kg\nWater 0.7 l\nSalt 20g\nStarter 200g") == dough(1000, 700, 20, 200))
        #expect(read("밀가루 1kg 물 0.7L 소금 20g 르방 200g") == dough(1000, 700, 20, 200))
        #expect(read("Farine 1 kg\n0,5 l de lait\n1 l d'eau\n20 g de sel") == dough(1000, 1000, 20, 0, liquids: 500))
        #expect(read("Flour 1 kg\nBeer 0.5 l\nSalt 20 g\nOlive oil 0.1 l").extras == ["Beer 500", "Olive oil 100"])
        // 쿼트는 컵처럼 그램이 아니다
        #expect(read("500g flour\n250g water\n10g salt\nFor boiling:\n2 quarts water").water == 250)
    }

    @Test("무게 열·% 열 표 — 띄어 쓴 천 단위·꾸민 무게 칸·단위가 적힌 칸·빗금 구분")
    func weightPercentTables() {
        for text in [
            "Ingrédients\tPoids (g)\t%\nFarine T65\t1 000\t100\nEau\t700\t70\nSel\t20\t2\nLevain\t200\t20",
            "Ingrédients\tPoids (g)\t%\nFarine T65\t1\u{00A0}000\t100\nEau\t700\t70\nSel\t20\t2\nLevain\t200\t20",
            "Ingrédients\tPoids (g)\t%\nFarine T65\t1\u{202F}000\t100\nEau\t700\t70\nSel\t20\t2\nLevain\t200\t20",
            "재료\t중량(g)\t비율(%)\n강력분\t1 000\t100\n물\t700\t70\n소금\t20\t2\n르방\t200\t20",
        ] {
            #expect(read(text) == dough(1000, 700, 20, 200), "\(text)")
        }
        for text in [
            "Ingredient\tWeight (g)\t%\nFlour\t500\t100\nWater\t350\t70\nSalt\t~10\t2\nStarter\t100\t20",
            "| Ingredient | Weight | Baker's % |\n| --- | --- | --- |\n| Flour | 500g | 100 |\n| Water | 350g | 70 |\n| Salt | 10g | 2 |\n| Starter | 100g | 20 |",
            // 단위를 괄호에 적은 머리글은 낱말이 무엇이든 무게 열이다
            "Item | Quantity (g) | %\nFlour | 500 | 100\nWater | 350 | 70\nSalt | 10 | 2\nStarter | 100 | 20",
            "재료\t분량(g)\t비율(%)\n강력분\t500\t100\n물\t350\t70\n소금\t10\t2\n르방\t100\t20",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
            // 표 머리글 줄은 레시피 이름이 아니다
            #expect(parsed(text).name == nil, "\(text)")
        }
        let exam = RecipeTextParser.parse(
            "식빵 (비상스트레이트법)\n재료 / 비율(%) / 무게(g)\n강력분 / 100 / 1200\n물 / 63 / 756\n이스트 / 5 / 60\n제빵개량제 / 2 / 24\n설탕 / 5 / 60\n쇼트닝 / 4 / 48\n탈지분유 / 3 / 36\n소금 / 1.8 / 21.6"
        )
        #expect(exam.name == "식빵 (비상스트레이트법)")
        #expect(
            [exam.input.flours.first?.grams ?? 0, exam.input.water, exam.input.salt, exam.input.yeast.grams]
                == [1200, 756, 21.6, 60])
        #expect(exam.input.extras.map(\.grams) == [24, 60, 48, 36])
        // 섹션 머리글 바로 아래의 표 — 머리글 줄이 섹션 판정을 가리지 않는다
        #expect(
            read(
                "Levain\nIngredient | Weight (g) | %\nFlour | 50 | 100\nWater | 50 | 100\nStarter | 10 | 20\n\nDough\nIngredient | Weight (g) | %\nFlour | 500 | 100\nWater | 350 | 70\nSalt | 10 | 2"
            ) == dough(500, 350, 10, 110))
    }

    @Test("and·with 뒤의 %가 앞 재료를 꾸미는 말이면 나누지 않는다")
    func percentQualifiers() {
        for text in [
            "Flour 500g, water 350g, salt 10g, starter with 100% hydration 100g",
            "Farine 500 g, eau 350 g, sel 10 g, levain avec 100 % d'hydratation 100 g",
            "Flour 500g, water 350g, salt 10g, levain with 50 percent hydration 100g",
            "Bread flour with 12% protein 500 g, water 350 g, salt 10 g, starter 100 g",
            "500g flour with 350g water, 10g salt and 100g starter",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
        let stiff = RecipeTextParser.parse("Flour 500g, water 350g, salt 10g, levain with 50 percent hydration 100g")
        #expect(stiff.input.levain.hydration == 0.5)
        #expect(stiff.levainHydrationExplicit)
        // % 뒤가 다른 재료면 그 재료의 조각이다
        #expect(read("70% Water 700 g with 2% Salt 20 g with 20% Levain 200 g") == dough(0, 700, 20, 200))
    }

    @Test("줄마다 갈린 이름과 양 — 만드는 법 머리글 앞에서만, 재료·반죽 머리글은 이름이 아니다")
    func pairedLines() {
        for text in [
            // 줄 사이에 빈 줄을 둔 붙여넣기 + 만드는 법
            "Flour\n\n500g\n\nWater\n\n350g\n\nSalt\n\n10g\n\nStarter\n\n100g\n\nMethod\n\nMix everything, rest 30 minutes, then fold 3 times.",
            "강력분\n\n500g\n\n물\n\n350g\n\n소금\n\n10g\n\n르방\n\n100g\n\n만드는 법\n\n전부 섞고 30분 휴지 후 폴딩 3번.",
            // 머리글·제목 바로 아래의 양 먼저 꼴
            "Ingredients\n500 g\nbread flour\n350 g\nwater\n100 g\nstarter\n10 g\nsalt",
            "재료\n500 g\n강력분\n350 g\n물\n100 g\n르방\n10 g\n소금",
            "My weekend bread\n500 g\nbread flour\n350 g\nwater\n100 g\nstarter\n10 g\nsalt",
            // 양이 아닌 수가 든 이름 줄
            "Bread flour (12.7% protein)\n500g\nWater\n350g\nSalt\n10g\nStarter\n100g",
            "Flour\n500g\nWater (filtered, at about 90°F / 32°C)\n350g\nSalt\n10g\nStarter (100% hydration)\n100g",
            "Bread flour 80%\n400g\nWhole wheat 20%\n100g\nWater 70%\n350g\nSalt 2%\n10g\nStarter 20%\n100g",
            "Type 55 flour\n500g\nWater\n350g\nSalt\n10g\nStarter\n100g",
            // 이름 묶음 + 양 묶음, 단위를 풀어 쓴 양 줄
            "Flour\nWater\nSalt\nStarter\n500g\n350g\n10g\n100g\nMethod\nMix everything and bake at 230C for 40 minutes.",
            "Flour\nWater\nSalt\nStarter\n---\n500\n350\n10\n100",
            "Bread flour\n500 grams\nWater\n350 grams\nSalt\n10 grams\nStarter\n100 grams",
            // 글머리표가 따로 떨어진 줄
            "•\nFlour\n500g\n•\nWater\n350g\n•\nSalt\n10g\n•\nStarter\n100g",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
        #expect(read("00 flour\n500g\nWater\n325g\nSalt\n10g\nYeast\n2g") == dough(500, 325, 10, 0, yeast: 2))
        // 양 묶음이 이름 묶음보다 먼저 읽힌 사진 (줄 수가 같을 때)
        #expect(
            read(
                "RYE & CARAWAY LOAF\n350g\n150g\n360g\n100g\n10g\n8g\nstrong white flour\ndark rye flour\nwater\nrye starter\nsalt\ncaraway seeds"
            ) == dough(500, 360, 10, 100, extras: ["caraway seeds 8"]))
        // 이름 없는 양이 하나 남는 구간 — 바로 옆의 긴 이름 줄이 그 양의 이름이고, 알 수 없으면 잇지 않는다 (한 줄씩 밀리지 않게)
        #expect(
            read("Extra-virgin olive oil, plus more for drizzling the pan\n30g\nWater\n350g\nSalt\n10g\nFlour\n500g")
                == dough(500, 350, 10, 0, extras: ["Extra-virgin olive oil, plus more for drizzling the pan 30"]))
        #expect(
            read("500 g\nbread flour\n350 g\nwater\n10 g\nsalt\n100 g\nripe starter, 100% hydration, fed 4 hours before")
                == dough(500, 350, 10, 100))
        // 어느 쪽이 이름인지 알 수 없으면 잇지 않는다 — 재료 이름 줄 바로 아래의 양만 이름 없는 양으로 남는다 (머리글 아래의 1000은 아니다)
        #expect(
            read("Dough\n1000\nFlour\n500\nWater\n350\nSalt\n10\nStarter\n100")
                == dough(0, 0, 0, 0, extras: [" 500", " 350", " 10", " 100"]))
        // 다른 섹션이 양 먼저 꼴이면 르방 머리글 아래도 양 먼저다
        #expect(
            read("Levain\n20 g\nstarter\n40 g\nflour\n40 g\nwater\n\nDough\n500 g\nflour\n350 g\nwater\n10 g\nsalt")
                == dough(500, 350, 10, 100))
        let method = parsed(
            "Flour\n\n500g\n\nWater\n\n350g\n\nSalt\n\n10g\n\nStarter\n\n100g\n\nMethod\n\nMix everything, rest 30 minutes, then fold 3 times."
        )
        #expect(method.name == nil)
        #expect(method.methodNote == "Method\n\nMix everything, rest 30 minutes, then fold 3 times.")
    }

    @Test("만드는 법의 번호와 단계가 줄마다 갈려 있어도 잇지 않는다")
    func methodNumbersNotPaired() {
        for (text, note) in [
            (
                "강력분 500g\n물 350g\n소금 10g\n르방 100g\n만드는 법\n1\n재료 섞기\n2\n휴지\n3\n폴딩\n4\n성형\n5\n굽기",
                "만드는 법\n1\n재료 섞기\n2\n휴지\n3\n폴딩\n4\n성형\n5\n굽기"
            ),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nMethod\n1)\nMix\n2)\nRest\n3)\nBake", "Method\n1)\nMix\n2)\nRest\n3)\nBake"),
            (
                "Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nDirections\n\n1.\n\nMix\n\n2.\n\nRest\n\n3.\n\nBake",
                "Directions\n\n1.\n\nMix\n\n2.\n\nRest\n\n3.\n\nBake"
            ),
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
            #expect(parsed(text).methodNote == note, "\(text)")
        }
    }

    @Test("붙여 쓴 메모·소수 쉼표·합자·대소문자가 다른 바시나주")
    func attachedDecimalLigature() {
        #expect(read("밀가루500 물375 르방100 소금10") == dough(500, 375, 10, 100))
        #expect(read("밀가루500g 물375g 르방100g 소금10g") == dough(500, 375, 10, 100))
        // 쉼표 뒤가 세 자리로 끝나지 않으면 소수 쉼표다
        #expect(read("Farine 1,000 kg\nEau 0,7250 kg\nSel 0,0185 kg\nLevain 0,200 kg") == dough(1000, 725, 18.5, 200))
        // PDF 합자
        let pdf = parsed(
            "Bread \u{FB02}our 500g\nWater 350g\nSalt 10g\nSti\u{FB00} starter 100g\n\nFor the \u{FB01}lling\nButter 50g")
        #expect(pdf.input.flours.map { "\($0.name) \(jsNumberText($0.grams))" } == ["Bread flour 500"])
        #expect(pdf.input.levain.grams == 100)
        #expect(pdf.input.levain.hydration == 0.5)
        #expect(pdf.methodNote == "For the filling\nButter 50g")
        // 소문자로 바꾸면 길이가 달라지는 글자가 앞에 있어도 바시나주 자리는 원문에서 찾는다
        let clause = RecipeTextParser.parse("İİİ 물 340g (+ Bassinage 25g)").input
        #expect([clause.water, clause.bassinage] == [340, 25])
    }

    @Test("줄바꿈 없는 긴 글도 글자 수에 비례하는 시간에 읽는다")
    func longLinesLinear() {
        let slow = slowInputs([
            String(repeating: "Mix the flour with 350g water and let it rest. ", count: 1700),
            "flour\(String(repeating: " ", count: 40000))500g\(String(repeating: " ", count: 40000))water 300g",
            "\(String(repeating: "1", count: 80000))g flour",
            "flour 500g, water 350g, \(String(repeating: "salt 10g, ", count: 4000)):)",
        ])
        #expect(slow.isEmpty, "\(slow)")
        // 줄 끝의 분량은 그대로 읽는다
        let rolls = RecipeTextParser.parse("Dinner rolls, makes 12\nFlour 500g\nWater 350g")
        #expect(rolls.name == "Dinner rolls")
        #expect(rolls.pieces == 12)
    }
}

@Suite("머리글 꼴·건너뛸 줄·제목·분량")
struct HeaderShapeSkipTitleTests {
    let LIST = "500g bread flour\n350g water\n100g starter\n10g salt"

    @Test("제목에 든 반죽 밖 낱말은 섹션을 열지 않는다")
    func asideWordsInTitles() {
        for title in [
            "Boiled Bagels",
            "New York Style Boiled Bagels",
            "Glazed Sourdough Donuts",
            "Maple Syrup Oat Bread",
            "Honey Glazed Challah",
            "Sourdough Cinnamon Rolls with Icing",
            "Sourdough Focaccia with Tomato Topping",
            "Cream Cheese Filling Babka",
            "Brioche à la dorure",
            "Brioche glaçage sucre",
            "글레이즈드 도넛",
            "메이플 시럽 식빵",
            "치즈 토핑 포카치아",
            "소보로 토핑 식빵",
            "크림치즈 필링 베이글",
            "마무리 반죽",
            "마무리까지 완벽한 캉파뉴",
        ] {
            for gap in ["\n", "\n\n", "\n\nIngredients\n"] {
                let text = "\(title)\(gap)\(LIST)"
                #expect(parsed(text).name == title, "\(title + gap)")
                #expect(read(text) == dough(500, 350, 10, 100), "\(title + gap)")
            }
        }
        // 제목이 첫 줄이 아니어도, 머리글 꼴의 낱말뿐이어도 그 아래가 글의 전부면 제목이다
        #expect(read("Sourdough Bagels\nChewy boiled bagels\n\n\(LIST)") == dough(500, 350, 10, 100))
        #expect(read("Recipe\n\nBoiled Bagels\n\(LIST)") == dough(500, 350, 10, 100))
        let glaze = parsed("Lemon glaze\n100g icing sugar\n20g lemon juice")
        #expect(glaze.name == "Lemon glaze")
        #expect(glaze.input.extras.map(\.grams) == [100, 20])
        #expect(glaze.methodNote == nil)
        #expect(parsed("소보로\n버터 60g\n설탕 80g\n박력분 120g").input.flours.first?.grams == 120)
        #expect(parsed("Maple Syrup\n\(LIST)").name == "Maple Syrup")
    }

    @Test("재료 목록 한가운데의 반죽 밖 낱말 줄은 그 줄만 건너뛴다")
    func asideLinesMidList() {
        for line in [
            "Olive oil for topping",
            "Rice flour, for dusting",
            "Semolina, for dusting",
            "Flaky salt for topping",
            "Egg wash",
            "Maple syrup",
            "Boiling water as needed",
            "olive oil, for the bowl (see note)",
            "덧가루 약간",
            "시럽 약간",
            "아이싱슈가 약간",
            "토핑은 취향껏",
            "마무리 발효 1시간",
            "마무리 반죽 온도 26도",
            "꿀팁 - 물은 미지근하게",
        ] {
            for text in [
                "Loaf\n500g bread flour\n350g water\n\(line)\n100g starter\n10g salt",
                "Loaf\n\(line)\n\(LIST)",
                "Loaf\n\nIngredients\n500g bread flour\n\(line)\n350g water\n100g starter\n10g salt\n\nMethod\nMix.",
            ] {
                #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
            }
        }
        // 쓰임을 밝힌 줄은 노트로 옮기고, 뒤의 재료는 그대로 읽는다
        let dusted = parsed("500 g bread flour\n375 g water\n100 g starter\nRice flour for dusting\n250g milk\n30g butter")
        #expect(dusted.input.liquids.first?.grams == 250)
        #expect(dusted.input.extras.first?.grams == 30)
        #expect(dusted.methodNote == "Rice flour for dusting")
        #expect(
            read("500g flour\n250g milk\n100g starter\nEgg wash\n8g salt\n50g butter")
                == dough(500, 0, 8, 100, liquids: 250, extras: ["butter 50"]))
        #expect(parsed("Butter, for greasing\n500g bread flour\n350g water").name == nil)
    }

    @Test("반죽 밖 섹션은 머리글 꼴의 줄에서 열리고, 그 안의 양 없는 줄에서 끝나지 않는다")
    func asideSections() {
        let DOUGH = "Dough\n500g flour\n350g water\n100g starter\n10g salt"
        for aside in [
            "Toppings\n30g sesame seeds\n20g flaky salt",
            "For the topping\n30g extra virgin olive oil\n200g cherry tomatoes, halved\na few sprigs of rosemary\n5g flaky sea salt",
            "Filling\nsoft butter\n100g brown sugar\n10g cinnamon",
            "Frangipane filling\n50g almond flour\n50g butter\n50g sugar",
            "Cream cheese frosting\n100g cream cheese\n50g powdered sugar",
            "Water bath\n2000g water\n20g baking soda\n10g salt",
            "For boiling:\n2000g water\n20g honey",
            "Egg wash\n1 egg\n10g milk",
            "Glaze for the top\n100g icing sugar\n20g milk",
            "Topping (optional)\n30g sesame seeds",
            "Glaçage au chocolat\n100 g de chocolat\n50 g de beurre",
            "[토핑]\n올리브오일 30g\n로즈마리 약간\n말돈 소금 3g\n방울토마토 10개",
            "토 핑\n참깨 30g",
            // 줄마다 빈 줄을 둔 글의 빈 줄은 묶음의 경계가 아니다
            "Topping\n\n30g olive oil\n\na few sprigs of rosemary\n\n5g flaky sea salt",
        ] {
            #expect(read("\(DOUGH)\n\n\(aside)") == dough(500, 350, 10, 100), "\(aside)")
            #expect(parsed("\(DOUGH)\n\n\(aside)").methodNote == aside.replacingOccurrences(of: "\n\n", with: "\n"), "\(aside)")
        }
        // 빈 줄 없이 이어 쓴 글에서도 머리글 꼴이면 섹션이다
        for aside in [
            "Toppings\nSesame seeds 30g\nFlaky salt 5g", "Glaze\n120g powdered sugar\n30g water",
            "For boiling\n2000g water\n20g honey", "토핑\n참깨 30g\n굵은 소금 5g",
        ] {
            #expect(read("500g flour\n350g water\n100g starter\n10g salt\n\(aside)") == dough(500, 350, 10, 100), "\(aside)")
        }
        // 반죽보다 앞에 온 섹션 — 뒤에 반죽 머리글이 있으면 그 안의 밀가루도 반죽이 아니다
        for aside in [
            "Topping\n30g sesame seeds", "Crumb topping\n50g flour\n40g butter\n30g sugar", "Toppings\n\nSesame seeds\nSea salt",
            "Glaze\n100g powdered sugar\n20g milk",
        ] {
            #expect(read("\(aside)\n\n\(DOUGH)") == dough(500, 350, 10, 100), "\(aside)")
            #expect(parsed("\(aside)\n\n\(DOUGH)").name == nil, "\(aside)")
        }
        // 섹션은 빈 줄 뒤의 다른 머리글, 반죽 머리글, 반죽의 밀가루를 가져오는 줄에서 끝난다
        let brioche = parsed("Filling\n100g sugar\n10g cinnamon\n\nBrioche\n500g flour\n300g milk\n8g salt\n100g starter")
        #expect(brioche.name == "Brioche")
        #expect(brioche.input.flours.first?.grams == 500)
        #expect(brioche.input.extras.isEmpty)
        #expect(read("Topping\n30g seeds\nBrioche\n500g flour\n350g water\n10g salt\n100g starter") == dough(500, 350, 10, 100))
        #expect(
            read("Filling\n100g sugar\n\nAdd-ins\n100g raisins\n\nDough\n500g flour\n350g water\n10g salt\n100g starter")
                == dough(500, 350, 10, 100, extras: ["raisins 100"]))
    }

    @Test("반죽 밖 낱말 — 속재료·소·소보로·소다물·속버터, cross, coating, finition·dessus")
    func asideVocabulary() {
        let danpat = parsed(
            "단팥빵 (10개)\n\n- 반죽 -\n강력분 300g\n설탕 45g\n소금 4g\n이스트 5g\n물 150g\n\n- 속재료 -\n팥앙금 400g (40g x 10)\n호두분태 30g\n\n- 토핑 -\n검은깨 약간\n계란물"
        )
        #expect(danpat.name == "단팥빵")
        #expect(danpat.pieces == 10)
        #expect(danpat.input.extras.map(\.grams) == [45])
        let soboro = parsed(
            "소보로빵 8개\n\n<빵 반죽>\n강력분 250g\n박력분 50g\n소금 4g\n우유 130g\n\n<소보로>\n버터 60g\n설탕 80g\n박력분 120g\n아몬드가루 20g")
        #expect(soboro.name == "소보로빵")
        #expect(soboro.pieces == 8)
        #expect(soboro.input.flours.map(\.grams) == [250, 50])
        #expect(soboro.input.extras.isEmpty)
        #expect(
            read("프레첼\n\n강력분 500g\n물 260g\n소금 10g\n이스트 5g\n\n소다물\n물 1L\n베이킹소다 40g\n\n토핑: 굵은 소금")
                == dough(500, 260, 10, 0, yeast: 5))
        #expect(read("호떡\n\n반죽\n강력분 200g\n물 180g\n소금 3g\n\n호떡 소\n흑설탕 80g\n계피가루 3g") == dough(200, 180, 3, 0))
        #expect(
            read("모카번\n\n[번 반죽]\n강력분 300g\n소금 4g\n우유 190g\n\n[속버터]\n가염버터 10g x 8\n\n[모카 토핑]\n버터 80g\n박력분 80g\n뜨거운 물 6g")
                == dough(300, 0, 4, 0, liquids: 190))
        #expect(read("소금빵\n강력분 300g\n물 190g\n소금 5g\n속버터 80g") == dough(300, 190, 5, 0))
        // '소'는 홀로 쓴 머리글만 — 양이 붙으면 재료다
        #expect(read("소 30g\n강력분 500g\n물 350g\n소금 10g") == dough(500, 350, 10, 0, extras: ["소 30"]))
        #expect(
            read(
                "Buns\n\nFor the buns\n500g flour\n10g salt\n250ml milk\n\nFor the cross\n75g plain flour\n75ml water\n\nFor the glaze\n3 tbsp apricot jam"
            ) == dough(500, 0, 10, 0, liquids: 250))
        #expect(
            read("Buns\n\nDough\n500g flour\n300g water\n8g salt\n\nCross paste\n75g flour\n75g water") == dough(500, 300, 8, 0))
        let seeded = parsed(
            "Seeded loaf\n500g flour\n350g water\n10g salt\n100g starter\n60 g toasted sesame seeds (in the dough)\n40 g raw sesame seeds, for coating the crust\n50g oats to coat\n30g seeds for rolling"
        )
        #expect(seeded.input.extras.map(\.grams) == [60])
        #expect(seeded.methodNote == "40 g raw sesame seeds, for coating the crust\n50g oats to coat\n30g seeds for rolling")
        #expect(
            read("Fougasse\n\nPour la pâte :\n500 g de farine T65\n320 g d'eau\n10 g de sel\n\nPour la finition :\n20 g d'huile d'olive\nfleur de sel")
                == dough(500, 320, 10, 0))
        #expect(
            read("Pain\n\nPour la pâte\n500 g de farine\n350 g d'eau\n10 g de sel\n\nPour le dessus\n20 g de graines de sésame")
                == dough(500, 350, 10, 0))
    }

    @Test("'이름: 양' 행의 이름에 든 낱말은 반죽 밖 라벨이 아니다")
    func nameAmountRows() {
        #expect(
            read("Shokupan (yudane)\nBread flour: 400g\nBoiling water: 80g\nMilk: 200g\nSugar: 30g\nSalt: 8g\nStarter: 80g")
                == dough(400, 80, 8, 80, liquids: 200, extras: ["Sugar 30"]))
        #expect(
            read("Yudane\nBread flour: 50g\nBoiling water: 50g\n\nDough\nBread flour: 450g\nMilk: 300g\nSalt: 9g\nInstant yeast: 5g")
                == dough(500, 50, 9, 0, yeast: 5, liquids: 300))
        for (row, name) in [
            ("Barley malt syrup: 15g", "Barley malt syrup"),
            ("Boiled potato: 15g", "Boiled potato"),
            ("Icing sugar: 15g", "Icing sugar"),
            ("Icing sugar (15g)", "Icing sugar"),
            ("Golden syrup: 15g", "Golden syrup"),
            ("Syrup: 15g", "Syrup"),
            ("몰트시럽: 15g", "몰트시럽"),
            ("아이싱슈가: 15g", "아이싱슈가"),
        ] {
            #expect(
                read("Bread flour: 500g\nWater: 300g\n\(row)\nSalt: 10g\nStarter: 100g")
                    == dough(500, 300, 10, 100, extras: ["\(name) 15"]), "\(row)")
        }
        #expect(
            read("Bread flour (500g)\nBoiling water (60g)\nCold water (290g)\nStarter (100g)\nSalt (10g)")
                == dough(500, 350, 10, 100))
        // 라벨 뒤에 재료를 적었으면 반죽 밖 구성요소다
        for row in [
            "Glaze: 30g honey + 20g water",
            "Toppings: 50g sesame seeds",
            "Topping: egg wash and sesame seeds",
            "Egg wash: 1 egg + 10g milk",
            "Boiling water: 2 L water + 1 tbsp honey",
            "데치는 물: 물 2000g + 꿀 20g",
            "데치기: 물 2L, 꿀 1큰술",
            "마무리: 올리브오일, 굵은소금, 로즈마리",
            "계란물 (계란 1개 + 물 1큰술)",
        ] {
            let text = "Dough: 500g flour, 300g water, 100g starter, 10g salt\n\(row)"
            #expect(read(text) == dough(500, 300, 10, 100), "\(row)")
            #expect(parsed(text).methodNote == row, "\(row)")
        }
    }

    @Test("반죽의 양 뒤에 덧붙인 반죽 밖 쓰임은 그 절만 뗀다")
    func asideRemarkClause() {
        for (line, name) in [
            ("강력분 500g, 덧가루 약간", "강력분"),
            ("500g bread flour, and a bit for dusting", "bread flour"),
            ("500g bread flour, plus extra for dusting", "bread flour"),
            ("Bread flour 500g (and some for dusting)", "Bread flour (and some for dusting)"),
        ] {
            let text = "Loaf\n\(line)\n350g water\n10g salt\n100g starter"
            #expect(read(text) == dough(500, 350, 10, 100), "\(line)")
            #expect(parsed(text).input.flours.first?.name == name, "\(line)")
        }
        #expect(read("포카치아\n강력분 500g\n물 400g\n소금 10g, 토핑용 펄솔트 약간\n르방 100g") == dough(500, 400, 10, 100))
        for line in [
            "Olive oil 50g, some for the pan", "Olive oil 50g and a little for the pan", "50g olive oil, and some for greasing the pan",
            "50g olive oil, plus more for greasing",
        ] {
            #expect(
                read("\(LIST)\n\(line)").extras.map { $0.hasPrefix("olive") ? "Olive" + $0.dropFirst(5) : $0 } == ["Olive oil 50"],
                "\(line)")
        }
        #expect(read("\(LIST)\nMilk 150g, a little for brushing").liquids == 150)
        // 쓰임이 줄 전체를 가리키면 줄을 통째로 뺀다
        for line in [
            "30g rice flour for dusting", "덧가루용 쌀가루 20g", "덧가루 30g", "Sesame seeds, 30g, for topping", "30g sesame seeds, for topping",
            "20g cornmeal, for dusting the peel",
        ] {
            #expect(read("\(LIST)\n\(line)") == dough(500, 350, 10, 100), "\(line)")
            #expect(parsed("\(LIST)\n\(line)").methodNote == line, "\(line)")
        }
    }

    @Test("달 이름으로 시작하는 재료는 날짜가 아니다")
    func monthNamedIngredients() {
        #expect(read("Pain de campagne\nFarine T65 500 g\nEau 350 g\nSel marin 9.5 g\nLevain 100 g") == dough(500, 350, 9.5, 100))
        #expect(read("Pain de campagne\nFarine T65 500 g\nEau 350 g\nSel marin 10 g\nLevain 100 g") == dough(500, 350, 10, 100))
        #expect(
            read(
                "\(LIST)\nDried apricots 80g\nMargarine 50g\nMarzipan 60g\nMayonnaise 30g\nMarmalade 40g\nMarrons 80 g\nMarg 50g\nMayo 30g\nFebrile 5g\nMay 5 g"
            ).extras == [
                "Dried apricots 80", "Margarine 50", "Marzipan 60", "Mayonnaise 30", "Marmalade 40", "Marrons 80", "Marg 50", "Mayo 30",
                "Febrile 5", "May 5",
            ])
        for title in [
            "Dec 12, 2026 bake", "March 3 loaf", "Baked Mar 3", "June 21 loaf", "Bake of Sept 5th, 2026", "Dec 12, sourdough",
            "Bake log May 5",
        ] {
            #expect(read("\(title)\n\(LIST)") == dough(500, 350, 10, 100), "\(title)")
        }
    }

    @Test("반죽에 쓰는 몫이라고 밝힌 괄호 속의 양은 그 재료의 양이다")
    func doughShareParens() {
        #expect(
            read("식빵\n강력분 (본반죽용 450g)\n물 300g\n소금 9g\n르방 100g\n버터 (반죽용 30g)")
                == dough(450, 300, 9, 100, extras: ["버터 (반죽용 ) 30"]))
        let en = parsed("Flour (500 g for the dough)\nWater (350 g for the dough)\nSalt 10 g\nLevain 100 g")
        #expect(en.name == nil)
        #expect(en.input.flours.first?.grams == 500)
        #expect(en.input.water == 350)
        #expect(
            read("Flour (500g for the dough, plus extra for dusting)\nWater (350g)\nStarter (100g)\nSalt (10g)")
                == dough(500, 350, 10, 100))
        #expect(
            read("Pain de campagne\nFarine T65 (500 g pour la pâte)\nEau (350 g)\nLevain (100 g)\nSel (10 g)")
                == dough(500, 350, 10, 100))
        #expect(
            read("Brioche\nFlour 500g\nMilk (120g, for the dough)\nButter (60g, for the dough)\nSalt 10g\nStarter (100g for the dough)")
                == dough(500, 0, 10, 100, liquids: 120, extras: ["Butter (, for the dough) 60"]))
        #expect(read("Flour 500g\nWater 350g\nSalt (8g for the dough, 2g for topping)") == dough(500, 350, 8, 0))
        #expect(read("식빵\n강력분 500g\n우유 (탕종용 100g, 반죽용 80g)\n소금 9g\n르방 100g") == dough(500, 0, 9, 100, liquids: 180))
        // 제목·머리글·공정의 반죽 무게와 분량 괄호는 그대로 걷는다
        for (title, name) in [
            ("식빵 (반죽 900g)", "식빵"),
            ("Focaccia (about 1kg dough)", "Focaccia"),
            ("Country loaf (for a 900 g dough)", "Country loaf"),
            ("Pizza (4 x 250g dough balls)", "Pizza"),
            ("소금빵 (개당 60g)", "소금빵"),
            ("Rye sourdough (1kg dough)", "Rye sourdough"),
            ("Panettone au levain (1 moule de 1 kg)", "Panettone au levain"),
        ] {
            #expect(parsed("\(title)\n\(LIST)").name == name, "\(title)")
            #expect(read("\(title)\n\(LIST)") == dough(500, 350, 10, 100), "\(title)")
        }
        #expect(read("재료 (1덩이, 약 950g 반죽)\n\(LIST)") == dough(500, 350, 10, 100))
        let bagels = parsed(
            "Bagels\n\(LIST)\n\nShaped into 8 bagels (~130g each), boiled 1 minute per side with honey in the water")
        #expect(bagels.input.water == 350)
        #expect(bagels.pieces == 8)
    }

    @Test("길이가 든 괄호는 크기 메모다 — 재료 줄이면 그 재료의 무게만, 제목이면 개수만 남는다")
    func lengthParens() {
        for (line, name, grams) in [
            ("Butter (150g, cut into 1cm cubes)", "Butter", 150),
            ("버터 (50g, 1cm 깍둑썰기)", "버터", 50),
            ("버터 (1cm 큐브, 차갑게 150g)", "버터 ( 차갑게 )", 150),
            ("Cold butter (150 g, cubed 1 cm)", "Cold butter", 150),
            ("Butter 150g (cut into 1cm cubes)", "Butter", 150),
            ("150g butter, cut into 1cm cubes", "butter, cut into cubes", 150),
        ] {
            #expect(read("Brioche\n\(LIST)\n\(line)") == dough(500, 350, 10, 100, extras: ["\(name) \(grams)"]), "\(line)")
        }
        for (title, name, pieces) in [
            ("Focaccia (30x20 pan)", "Focaccia", nil),
            ("Pullman loaf (9x4 inch pan, 900g)", "Pullman loaf", nil),
            ("Brioche (tin 20cm, 600g)", "Brioche", nil),
            ("식빵 (20cm 틀, 450g)", "식빵", nil),
            ("식빵 (21.5 x 9.5 x 9.5cm 틀, 반죽 500g)", "식빵", nil),
            ("Pullman Sandwich Loaf (13\" pan)", "Pullman Sandwich Loaf", nil),
            ("Focaccia (9\" x 13\" pan)", "Focaccia", nil),
            ("Pizza (30cm, 4 balls)", "Pizza", 4),
        ] as [(String, String, Double?)] {
            let r = parsed("\(title)\n\(LIST)")
            #expect(r.name == name, "\(title)")
            #expect(r.pieces == pieces, "\(title)")
            #expect(read("\(title)\n\(LIST)") == dough(500, 350, 10, 100), "\(title)")
        }
        let tin = parsed("✤ 재료 (16cm 원형 틀 / 2개)\n- 강력분 500g\n- 물 350g\n- 르방 100g\n- 소금 10g")
        #expect(tin.pieces == 2)
        #expect(tin.input.extras.isEmpty)
        #expect(read("깜빠뉴\n\n재료 (20cm 틀, 450g)\n강력분 250g\n물 170g\n소금 5g\n르방 50g") == dough(250, 170, 5, 50))
    }

    @Test("메모·팁 낱말은 머리글 꼴일 때만 머리글이고, 한 줄 메모는 그 줄만 건너뛴다")
    func notesHeaders() {
        for header in [
            "Notes", "Notes:", "Baker's notes", "Recipe notes", "Tips", "Tips & tricks", "Tips for success", "✤ Tip", "La recette :",
            "참고사항", "꿀팁", "팁", "노트:", "메모", "Nutrition Facts (per serving)", "영양정보",
        ] {
            let text = "\(LIST)\n\n\(header)\nUse 20g less water in summer. Salt 0.8g"
            #expect(read(text) == dough(500, 350, 10, 100), "\(header)")
            #expect(parsed(text).methodNote == "\(header)\nUse 20g less water in summer. Salt 0.8g", "\(header)")
        }
        for note in [
            "Note: use 20g less water when doubled",
            "Tip: use 30g less water with weak flour",
            "Note for next time: 380g water",
            "Astuce : ajoutez 20 g d'eau si la pâte est ferme",
            "(참고: 물은 여름엔 340g)",
            "* 팁: 버터는 50g까지 줄여도 됩니다",
            "꿀팁 - 물은 미지근하게",
        ] {
            let text = "Loaf\n500g bread flour\n350g water\n\(note)\n100g starter\n10g salt"
            #expect(read(text) == dough(500, 350, 10, 100), "\(note)")
            #expect(parsed(text).methodNote == nil, "\(note)")
        }
        // 섹션 사이의 메모는 멈추지 않는다
        #expect(
            read("Levain\n30g starter\n60g flour\n60g water\nNote: use when doubled\n\nDough\n500g flour\n350g water\n10g salt")
                == dough(500, 350, 10, 150))
        let between = parsed(
            "Levain\n30g starter\n60g flour\n60g water\n\nNotes\n* feed twice, 25g each time.\n\nDough\n500g flour\n350g water\n10g salt")
        #expect(
            [between.input.flours.first?.grams ?? 0, between.input.water, between.input.levain.grams] == [500, 350, 150])
        #expect(between.methodNote == "Notes\n* feed twice, 25g each time.")
        // 괄호 속에 든 낱말과 낱말로 시작하는 문장은 머리글이 아니다
        #expect(
            read("Dough\n500g flour\n350g water\n100g levain\n10g salt\n\nAdd-ins (optional, see notes)\n100g raisins\n50g walnuts")
                .extras == ["raisins 100", "walnuts 50"])
        #expect(parsed("\(LIST)\nTip the dough onto the counter and add 50g raisins").methodNote == nil)
        // 메모 머리 뒤에 적은 배합은 읽는다
        #expect(read("Notes from my last bake: 500g flour, 375g water, 10g salt, 100g starter") == dough(500, 375, 10, 100))
        // 글자마다 띄어 쓴 머리글, 통째로 괄호인 머리글, 붙여넣기에서 바뀐 공백
        let book = parsed(
            "재 료\n강력분 ····· 800g\n물 ····· 560g\n소금 ····· 16g\n르방 ····· 160g\n\n만 들 기\n1 믹싱 : 저속 5분\n2 1차 발효 : 실온 120분\n3 분할 : 500g\n4 성형 : 원형"
        )
        #expect(book.input.extras.isEmpty)
        #expect(book.pieces == nil)
        #expect(book.methodNote?.split(separator: "\n", omittingEmptySubsequences: false).first == "만 들 기")
        #expect(parsed("\(LIST)\n\n(만드는 법)\n1. Mix 20g more water.").methodNote == "(만드는 법)\n1. Mix 20g more water.")
        #expect(read("\(LIST)\n\nWater\u{00A0}bath\n3000g water") == dough(500, 350, 10, 100))
    }

    @Test("분할 개수는 재료 줄의 메모에서 읽지 않고, 분량을 밝힌 표기가 먼저다")
    func pieceCounts() {
        for line in [
            "250g butter, softened and cut into 16 pieces", "Butter 250g, cut into 16 pieces", "버터 250g (3등분해서 넣기)",
            "물 350g (2분할 투입)", "400g water (split into 2 additions)",
        ] {
            #expect(parsed("Brioche\n500g bread flour\n10g salt\n\(line)").pieces == nil, "\(line)")
        }
        #expect(parsed("500g flour\n10g salt\n115g cold butter, cut into 8 cubes\n\nMethod\nRoll up and cut into 12 rolls").pieces == 12)
        #expect(parsed("Dough\n500g flour\n350g water\n\nMethod\nDivide into 6 pieces and shape.").pieces == 6)
        #expect(parsed("Dough\n500g flour\n350g water\n\nDivide the dough into 2 pieces (900g each)").pieces == 2)
        #expect(parsed("강력분 500g\n물 350g\n\n반죽 900g을 2등분해서 성형").pieces == 2)
        #expect(parsed("강력분 500g\n물 350g\n\n1 믹싱\n2 발효\n3 분할 : 500g").pieces == nil)
        // 나누는 공정보다 분량 표기가 먼저다
        #expect(parsed("강력분 500g\n물 350g\n반죽을 4등분\n\n분량: 2개").pieces == 2)
        #expect(parsed("Yield: 2 loaves\n1000g flour\n700g water\n100g butter, cut into 8 pieces").pieces == 2)
        // 무게 × 개수, 시각 뒤의 분할
        #expect(parsed("분할 480g x 2").pieces == 2)
        #expect(parsed("캉파뉴\n강력분 1000g\n물 700g\nT+5:00 분할 (약 970g x 2)").pieces == 2)
    }

    @Test("분량뿐인 제목은 이름이 아니고, 제목의 괄호 속 수는 개수다")
    func yieldOnlyTitles() {
        for (title, name, pieces) in [
            ("For 2 loaves", nil, 2),
            ("Pour 2 pains", nil, 2),
            ("Recette pour 4 baguettes", nil, 4),
            ("Recipe for 2 loaves", nil, 2),
            ("Makes 2 loaves", nil, 2),
            ("Sourdough for 2 loaves", "Sourdough", 2),
            ("Baguettes (3)", "Baguettes", 3),
            ("Dinner rolls (12)", "Dinner rolls", 12),
            ("Pain de campagne (version 2)", "Pain de campagne", nil),
            ("레시피 이름: 호두 크랜베리 사워도우", "호두 크랜베리 사워도우", nil),
            ("Recipe: Seeded Sourdough", "Seeded Sourdough", nil),
            ("모닝빵 12개", "모닝빵", 12),
            ("노른자 2개", nil, nil),
        ] as [(String, String?, Double?)] {
            for gap in ["\n", "\n\n"] {
                let text = "\(title)\(gap)\(LIST)"
                let r = parsed(text)
                #expect(r.name == name, "\(title)")
                #expect(r.pieces == pieces, "\(title)")
                #expect(read(text) == dough(500, 350, 10, 100), "\(title)")
            }
        }
        // 머리글에 붙은 분량은 그대로 걷는다
        let header = parsed("재료 (1덩이 분량, 약 900g)\n강력분 500g\n물 350g")
        #expect(header.pieces == 1)
        #expect(header.input.extras.isEmpty)
    }

    @Test("줄마다 빈 줄을 둔 목록의 첫 재료는 제목이 아니다")
    func doubleSpacedFirstIngredient() {
        for (first, name) in [("버터 100", "버터"), ("Sugar 30", "Sugar"), ("Butter 100", "Butter"), ("Honey 20", "Honey")] {
            let text = "\(first)\n\n강력분 500\n\n물 350\n\n소금 10\n\n르방 100"
            #expect(parsed(text).name == nil, "\(first)")
            #expect(
                read(text) == dough(500, 350, 10, 100, extras: [name + String(first.drop(while: { $0 != " " }))]), "\(first)")
        }
        // 수가 섞인 제목은 그대로 제목이다
        for (title, name) in [("12/14 깜빠뉴 기록", "깜빠뉴 기록"), ("2026 겨울학기 깜빠뉴 클래스", "겨울학기 깜빠뉴 클래스"), ("캉파뉴 2", "캉파뉴")] {
            for list in ["강력분 500\n물 350\n소금 10\n르방 100", "강력분 500\n\n물 350\n\n소금 10\n\n르방 100"] {
                #expect(parsed("\(title)\n\n\(list)").name == name, "\(title)")
                #expect(read("\(title)\n\n\(list)") == dough(500, 350, 10, 100), "\(title)")
            }
        }
    }

    @Test("끝말이 붙은 단위 없는 한 줄 목록은 조각마다 읽는다")
    func unitlessOneLineList() {
        #expect(
            read("강력분 300, 우유 200, 설탕 30, 소금 5, 이스트 3, 버터 30 넣고 반죽해요")
                == dough(300, 0, 5, 0, yeast: 3, liquids: 200, extras: ["설탕 30", "버터 30"]))
        #expect(
            read("flour 500, milk 300, sugar 40, salt 8, yeast 5, butter 50 - so good!")
                == dough(500, 0, 8, 0, yeast: 5, liquids: 300, extras: ["sugar 40", "butter 50"]))
        #expect(read("강력분 500 / 물 350 / 소금 10 / 르방 100 / 꿀 20 ← 이게 제일 맛있어요").extras == ["꿀 20"])
        #expect(read("오늘의 식빵: 강력분 300, 우유 200, 설탕 30, 소금 5, 이스트 3, 버터 30 이렇게 했어요").extras.count == 2)
        #expect(read("Today's loaf: 500 flour, 350 water, 10 salt, 100 starter, 30 honey. Turned out great!").extras.count == 1)
        #expect(read("밀가루 500, 물 350, 소금 10, 르방 100, 올리브오일 20 넣었습니다").extras == ["올리브오일 20"])
        // 재료 목록 뒤의 글과 무게 단위가 섞인 서술문, 번호를 매긴 단계는 목록이 아니다
        #expect(
            read("강력분 500g\n물 350g\n소금 10g\n르방 100g\n\n댓글\n저는 강력분 600, 통밀 120, 물 500, 소금 14, 설탕 30 으로 했어요")
                == dough(500, 350, 10, 100))
        #expect(read("1. 오토리즈 1시간, 2. 르방 넣고 소금 넣어요, 3. 발효 4시간").extras.isEmpty)
        #expect(read("오븐 250, 20분 굽고 230, 20분 더 구워요").extras.isEmpty)
    }

    @Test("문장으로 쓴 배합 — 재료 하나에 무게를 붙인 조각은 공손한 끝말이 있어도 읽는다")
    func sentenceFormula() {
        #expect(
            read("오늘의 배합은 강력분 500g에 물 375g(75%), 르방 100g(20%), 소금 10g(2%)입니다.\n오토리즈 40분, 폴딩은 45분 간격 3회 했어요.")
                == dough(500, 375, 10, 100))
        #expect(read("오늘의 배합은 강력분 500g에 물 375g, 르방 100g, 소금 10g입니다.") == dough(500, 375, 10, 100))
        #expect(read("강력분 450g, 호밀가루 50g을 넣어 섞습니다.\n30분 뒤 소금 10g을 넣어 주세요.\n물 330g, 르방 100g") == dough(500, 330, 10, 100))
        // 재료가 둘이면 어느 쪽의 양인지 가릴 수 없고, 목록에 이미 있는 재료는 다시 더하지 않는다
        #expect(read("강력분 500g\n물 340g에 르방을 풀어주세요\n소금 10g\n르방 100g") == dough(500, 0, 10, 100))
        #expect(
            read("강력분 500g\n물 350g\n소금 10g\n르방 100g\n\n소금 10g은 나중에 넣어 주세요\n버터 20g을 넣어 주세요") == dough(500, 350, 10, 100))
        #expect(read("강력분 500g\n물 350g\n소금 10g\n르방 100g\n\n저는 물을 360g까지 늘려도 괜찮았습니다") == dough(500, 350, 10, 100))
    }

    @Test("영양 정보·평점·배수 고르기·환산·대체 안내·다음에 해 볼 것·분할 무게는 양이 아니다")
    func nonAmountNotes() {
        for tail in [
            "Per slice: 118kcal, fat 0.7g, saturates 0.1g, carbs 22g, sugars 0.9g, fibre 2.6g, protein 4.3g, salt 0.5g",
            "Per serving: 120 calories, 2g fat, 22g carbs, 4g protein, 240mg sodium",
            "Nutrition\nFat 1g\nCarbs 31g\nProtein 5g\nSalt 0.8g",
            "Calories: 152kcal | Carbohydrates: 31g | Protein: 5g | Fat: 1g | Sodium: 325mg | Fiber: 1g",
            "영양성분(100g당): 칼로리 265kcal, 탄수화물 48g, 단백질 9g, 지방 5g",
            "영양정보\n열량 265kcal\n탄수화물 48g\n단백질 9g\n지방 5g\n나트륨 300mg\n당류 3g",
            "탄수화물 48g\n단백질 9g",
            "4.8 from 212 reviews",
            "★★★★★ 4.8 (리뷰 127개)",
            "1x\n2x\n3x",
            "Original recipe (1X) yields 10 servings",
            "*계량컵 1컵 = 240ml\n*1큰술 = 15ml",
            "1 cup = 240 ml",
            "You can replace 100g of the bread flour with whole wheat.",
            "Substitute 50g of the flour with rye for more flavour.",
            "Sometimes I swap 50g of the flour for rye.",
            "다음엔 물 390g으로",
            "다음에는 물을 390g으로 늘려볼 것",
            "Next time: 380g water",
            "Ball at 280g after 2h, then fridge.",
        ] {
            #expect(read("Loaf\n\(LIST)\n\n\(tail)") == dough(500, 350, 10, 100), "\(tail)")
            // 머리글 아래에 줄마다 적은 영양 정보는 재료 목록 뒤에서만 섹션이다 — 한 줄짜리는 어디에 있어도 걸러진다
            if !(tail.hasPrefix("Nutrition\n") || tail.hasPrefix("영양정보\n")) {
                #expect(read("Loaf\n\(tail)\n\(LIST)") == dough(500, 350, 10, 100), "\(tail)")
            }
        }
        #expect(
            read("I use 500g of bread flour, 360g of water, 100g of starter and 10g of salt. Sometimes I swap 50g of the flour for rye.")
                == dough(500, 360, 10, 100))
        #expect(
            read("Pizza dough for tonight: 1kg 00 flour, 650g water, 30g salt, 2g dry yeast. Ball at 280g after 2h, then fridge.")
                == dough(1000, 650, 30, 0, yeast: 2))
        // 재료 이름에 든 낱말과 재료의 환산은 그대로 읽는다
        #expect(
            read(
                "\(LIST)\n20g protein powder\n5g fibre husk\n저칼로리 감미료 10g\n탄산수 50g\n100g rye flour (replaces 100g of the bread flour)\n1 stick butter = 113g\n50mg ascorbic acid"
            )
                == dough(
                    600, 350, 10, 100,
                    extras: [
                        "protein powder 20", "fibre husk 5", "저칼로리 감미료 10", "탄산수 50", "butter = 113", "ascorbic acid 0.05",
                    ]))
        #expect(read("500g flour\n350g water\n100g starter\n2 tsp = 10g salt") == dough(500, 350, 10, 100))
    }

    @Test("준비물을 통째로 가리키는 줄과 앞의 양을 풀어 쓴 조각은 다시 더하지 않는다")
    func wholePrepReferences() {
        #expect(
            read("르방 탕종 식빵\n\n탕종\n- 강력분 30g\n- 물 150g\n\n본반죽\n- 강력분 420g\n- 르방 120g\n- 소금 8g\n- 탕종 전량(약 170g)")
                == dough(450, 150, 8, 120))
        #expect(
            read("Tangzhong\n25g flour\n100g water\n\nDough\nAll of the tangzhong (125g)\n475g flour\n200g water\n10g salt")
                == dough(500, 300, 10, 0))
        #expect(read("\(LIST)\nWhole wheat soaker 100g\nTangzhong: 25g all-purpose flour, 100g water") == dough(625, 450, 10, 100))
        #expect(
            read("800g bread flour\n200g whole wheat\n780g water, divided (730g + 50g)\n200g levain\n20g salt") == dough(1000, 780, 20, 200))
        #expect(read("1000g flour, sifted (800g bread + 200g whole wheat)\n700g water\n20g salt") == dough(1000, 700, 20, 0))
    }

    @Test("머리글·제목·분량 규칙도 글자 수에 비례하는 시간에 읽는다")
    func headerRulesLinear() {
        let slow = slowInputs([
            "\(LIST)\n\(String(repeating: "Levain\nDough\nTopping\n", count: 1000))",
            "Final dough\n\(String(repeating: "all of the levain\n", count: 3000))\(LIST)",
            "\(LIST)\n\(String(repeating: "(1x1 ", count: 2000))",
            "\(LIST)\n\(String(repeating: "(1° ", count: 2500))",
            "Makes \(String(repeating: "1 ", count: 10000))",
            "bread\(String(repeating: " ", count: 50000))rolls 12 loaves\n\(LIST)",
            "bread\(String(repeating: " ", count: 50000))x\n\(LIST)",
            "\(String(repeating: "a", count: 50000)) 5\n\n\(LIST)",
            "\(LIST)\n\(String(repeating: "토핑", count: 40000))",
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}

@Suite("총배합 표·되풀이·르방 빌드·일정표·% 배합")
struct OverallRestatedBuildScheduleTests {
    let LIST = "500g flour\n350g water\n10g salt\n100g starter"
    let KO = "강력분 500g\n물 350g\n소금 10g\n르방 100g"
    let BUILD = "Levain build\n50g starter\n100g flour\n100g water"

    @Test("총배합 표는 재료가 딸린 최종 반죽 표가 있을 때만 건너뛴다")
    func overallTables() {
        // 공정의 단계 제목(Autolyse·Mix·Dough·반죽·Pétrissage)은 최종 반죽 표가 아니다 — 총배합 표가 그 글의 배합이다
        for (text, want) in [
            (
                "Total Formula\nBread flour 900g\nWhole wheat flour 100g\nWater 780g\nSalt 19g\nLevain 180g\n\nMethod\n1. Levain – 9:00 a.m.\n2. Autolyse – 12:00 p.m.\n3. Mix – 1:00 p.m.",
                dough(1000, 780, 19, 180)
            ),
            (
                "Overall formula\nBread flour 900g\nWhole wheat flour 100g\nWater 780g\nSalt 19g\nLevain 180g\n\nAutolyse\nMix the flour and water and rest 1 hour.",
                dough(1000, 780, 19, 180)
            ),
            ("전체 배합\n강력분 900g\n통밀 100g\n물 750g\n소금 20g\n르방 200g\n\n만드는 법\n1. 반죽\n르방을 물에 풀고 가루를 섞는다", dough(1000, 750, 20, 200)),
            (
                "Total Formula\nBread flour 900g\nWhole wheat 100g\nWater 750g\nSalt 20g\nLevain 200g\n\nAutolyse\nMix flour and water, rest 1 hour.\n\nMix\nAdd levain and salt.",
                dough(1000, 750, 20, 200)
            ),
            (
                "Overall Formula\n1000g bread flour\n750g water\n20g salt\n200g levain\n\nAutolyse\nCombine flour and water and rest 30 minutes.\n\nFinal Mix\nAdd the levain and salt and mix until combined.",
                dough(1000, 750, 20, 200)
            ),
            (
                "Total formula\nBread flour 1000g\nWater 750g\nSalt 20g\nLevain 200g\n\nDough\nMix all ingredients until combined.",
                dough(1000, 750, 20, 200)
            ),
            (
                "Total dough\nFlour 1000 g\nWater 700 g\nSalt 20 g\nStarter 200 g\n\nSchedule\nAutolyse 1 hour\nMix\nBulk 4 hours",
                dough(1000, 700, 20, 200)
            ),
            ("전체 배합\n강력분 500g\n물 350g\n르방 100g\n소금 10g\n\n반죽\n1. 밀가루와 물을 섞는다.\n2. 르방과 소금을 넣는다.", dough(500, 350, 10, 100)),
            ("총 배합\n강력분 500g\n물 350g\n르방 100g\n소금 10g\n\n도우\n재료를 모두 섞는다", dough(500, 350, 10, 100)),
            (
                "Formule totale\nFarine T65 1000 g\nEau 700 g\nSel 20 g\nLevain 200 g\n\nPétrissage\nMélanger la farine et l'eau.",
                dough(1000, 700, 20, 200)
            ),
            (
                "Overall formula\nBread flour 900g\nWhole wheat flour 100g\nWater 780g\nSalt 19g\nLevain 180g\n\nLevain build\nStarter 36g\nFlour 72g\nWater 72g\n\nMethod\n1. Mix\n2. Bulk",
                dough(1000, 780, 19, 180)
            ),
            (
                "Overall Formula\n1000g flour\n750g water\n20g salt\n200g levain\n\nDough\nMix 1000g flour with 700g water and rest.",
                dough(1000, 750, 20, 200)
            ),
            (
                "Total formula\nFlour 1000g\nWater 750g\nSalt 20g\nLevain 200g\n\nFinal dough\nflour, water, levain, salt",
                dough(1000, 750, 20, 200)
            ),
        ] {
            #expect(read(text) == want, "\(text)")
            #expect(parsed(text).name == nil, "\(text)")
        }
        // 최종 반죽 표가 있으면 그쪽만 읽는다
        for (text, want) in [
            (
                "Overall Formula\nFlour 1000g\nWater 750g\nSalt 20g\nLevain 200g\n\nFinal Dough\nFlour 900g\nWater 650g\nSalt 20g\nLevain 200g",
                dough(900, 650, 20, 200)
            ),
            (
                "Overall formula\n1000g flour\n750g water\n20g salt\n\nLevain\n20g starter\n100g flour\n100g water\n\nFinal dough\n900g flour\n650g water\n20g salt\n200g levain",
                dough(900, 650, 20, 200)
            ),
            (
                "Overall formula\n1000g flour\n750g water\n20g salt\n\nAutolyse\n900g flour\n600g water\n\nFinal mix\n50g water\n20g salt\n200g levain",
                dough(900, 650, 20, 200)
            ),
            (
                "Overall formula\n1000g flour\n750g water\n20g salt\n\nLevain\n20g starter\n100g flour\n100g water\n\nFinal dough: 900 g flour, 650 g water, 20 g salt, 220 g levain",
                dough(900, 650, 20, 220)
            ),
            (
                "Total formula\n1000g flour\n750g water\n20g salt\n\nLevain build\n20g starter\n100g flour\n100g water\n\nFinal dough\nAll of the levain\n900g flour\n650g water\n20g salt",
                dough(900, 650, 20, 220)
            ),
            (
                "전체 배합\n강력분 1000g\n물 750g\n소금 20g\n\n르방\n스타터 20g\n밀가루 100g\n물 100g\n\n본반죽\n강력분 900g\n물 650g\n소금 20g\n르방 220g",
                dough(900, 650, 20, 220)
            ),
        ] {
            #expect(read(text) == want, "\(text)")
        }
    }

    @Test("메모·느낌표가 붙었어도 재료 목록의 한 줄은 되풀이가 아니다")
    func remarkRows() {
        for (text, want) in [
            ("강력분 400g\nT80 100g 섞어 사용\n물 350g\n소금 10g\n르방 100g", dough(500, 350, 10, 100)),
            ("강력분 450g\n통밀 50g 넣었어요\n물 350g\n소금 10g\n르방 100g", dough(500, 350, 10, 100)),
            ("강력분 400g\n호밀 100g 넣으면 더 맛있어요\n물 350g\n소금 10g\n르방 100g", dough(500, 350, 10, 100)),
            ("강력분 250g\n통밀 250g 섞어 사용\n물 350g\n소금 10g\n르방 100g", dough(500, 350, 10, 100)),
            ("400g bread flour\n100g whole wheat flour - freshly milled is best!\n350g water\n10g salt\n100g starter", dough(500, 350, 10, 100)),
            ("450g bread flour\n50g whole wheat flour !\n350g water\n10g salt\n100g starter", dough(500, 350, 10, 100)),
            ("\u{2714}\u{FE0F} 강력분 400g\n\u{2714}\u{FE0F} T80 100g !\n\u{2714}\u{FE0F} 물 350g\n\u{2714}\u{FE0F} 소금 10g", dough(500, 350, 10, 0)),
            ("Flour 500g!\nWater 350g!\nSalt 10g!\nStarter 100g!", dough(500, 350, 10, 100)),
            ("Bread flour 500g\nWarm water 100g\nCool water 250g\nSalt 10g\nStarter 100g", dough(500, 350, 10, 100)),
            ("Bread flour 200g\nRest of the flour (whole wheat) 300g\nWater 350g\nSalt 10g\nStarter 100g", dough(500, 350, 10, 100)),
            ("Bread flour 450g\nWhole wheat flour 50g (I used spelt this time!)\nWater 350g\nSalt 10g\nStarter 100g", dough(500, 350, 10, 100)),
            ("Use 400g bread flour\nAdd 100g whole wheat\n350g water\n10g salt\n100g starter", dough(500, 350, 10, 100)),
            // 줄마다 빈 줄을 둔 목록
            ("강력분 400g\n\nT80 100g 섞어 사용\n\n물 350g\n\n소금 10g\n\n르방 100g", dough(500, 350, 10, 100)),
            // 목록의 끝 줄
            ("강력분 450g\n통밀 50g 넣었어요", dough(500, 0, 0, 0)),
            ("400g bread flour\n100g whole wheat flour - freshly milled is best!", dough(500, 0, 0, 0)),
            ("Warm water 100g\nCool water 250g", dough(0, 350, 0, 0)),
            ("Bread flour 200g\nRest of the flour (whole wheat) 300g", dough(500, 0, 0, 0)),
            ("\(KO)\n물 20g 더!", dough(500, 370, 10, 100)),
            ("\(KO)\n물 20g 추가했어요", dough(500, 370, 10, 100)),
            ("\(KO)\n소금 2g 더 넣었어요", dough(500, 350, 12, 100)),
            ("\(KO)\n르방 20g 더 넣었어요", dough(500, 350, 10, 120)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        // 느낌표 줄이 머리글 바로 아래여도 재료 줄이다 — 그 머리글이 섹션을 연다
        #expect(
            read(
                "Overnight Country Brown\n\nLEVAIN\nMature, active levain 100 g\nWhite flour 400 g !\nWhole wheat flour 100 g\nWater 400 g\n\nFINAL DOUGH\nWhite flour 604 g !\nWhole wheat flour 276 g !\nWater 684 g\nFine sea salt 22 g\nLevain 216 g !"
            ) == dough(880, 684, 22, 216))
        // 조리 문장이 되풀이한 양은 그대로 다시 더하지 않는다
        for tail in [
            "Mix leaven into 300g of the water.\nAdd salt and remaining 50g water.",
            "\nMix leaven into 300g of the water.\nAdd salt and remaining 50g water.",
            "\nMix 500g flour with 350g water and rest 30 minutes. Add 100g starter and 10g salt.",
            "Add water 50g\nThen add the remaining 50g water",
            "\nMethod\nMix 500g flour with 350g water and rest 30 minutes. Add 100g starter and 10g salt.",
        ] {
            #expect(read("\(LIST)\n\(tail)") == dough(500, 350, 10, 100), "\(tail)")
        }
        for tail in [
            "르방 100g을 물에 풀어주고\n밀가루 500g 넣고 섞기",
            "\n소금 10g은 나중에 넣어 주세요\n버터 20g을 넣어 주세요",
            "\n저는 물을 360g까지 늘려도 괜찮았습니다",
            "\n댓글\n저는 강력분 600, 통밀 120, 물 500, 소금 14, 설탕 30 으로 했어요",
            // 빈 줄 뒤의 덧붙임은 다음에 그렇게 하겠다는 메모일 수 있다
            "\n물 20g 더!",
        ] {
            #expect(read("\(KO)\n\(tail)") == dough(500, 350, 10, 100), "\(tail)")
        }
        // 르방 빌드 섹션에서도 목록에 적힌 재료를 되풀이한 문장은 더하지 않는다
        #expect(
            read("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n잘 섞어 물 50g을 다 흡수시킵니다\n\n본반죽\n강력분 500g\n물 350g\n소금 10g")
                == dough(500, 350, 10, 120))
        #expect(
            read(
                "Levain\n20g starter\n50g flour\n50g water\nMix the 20g starter into the 50g water, then add the flour.\n\nDough\n500g flour\n350g water\n10g salt"
            ) == dough(500, 350, 10, 120))
    }

    @Test("번호 없는 목록 뒤의 번호 붙은 단계와 다음번 계획은 배합이 아니다")
    func numberedStepsAfterList() {
        #expect(
            read(
                "재료\n강력분 450g\n통밀 50g\n물 380g\n바시나주 30g\n르방 100g\n소금 11g\n\n1) 밀가루 + 물 380g 오토리즈 2시간\n2) 르방 넣고 믹싱, 30분 뒤 소금과 바시나주 물 30g 넣기"
            ) == dough(500, 410, 11, 100))
        #expect(
            read(
                "재료\n강력분 450g\n통밀 50g\n물 380g\n르방 100g\n소금 11g\n\n1. 물 380g에 르방 100g 풀기\n2. 밀가루 500g 섞기\n3. 소금 11g 넣기\n4. 호두 80g 넣기"
            ) == dough(500, 380, 11, 100, extras: ["호두 넣기 80"]))
        #expect(
            read("Ingredients\n\(LIST)\n\n1. Autolyse: 500g flour, 300g water\n2. Add 100g starter, 50g water\n3. 10g salt")
                == dough(500, 350, 10, 100))
        // 앱 배합표 뒤에 덧붙인 단계
        #expect(
            read(
                "〔캉파뉴〕 fiche technique\n\n강력분  450.0 g  (81.8%)\n통밀가루  50.0 g  (9.1%)\n물 (본반죽)  350.0 g\n소금  10.0 g  (1.8%)\n르방 (리퀴드 liquide 100%)  100.0 g  (18.2%)\n\n1) 밀가루 500g + 물 350g 오토리즈 1시간\n2) 소금 넣고 폴딩 3회"
            ) == dough(500, 350, 10, 100))
        // 번호를 매긴 재료 목록과, 번호 붙은 단계로만 쓴 배합은 그대로 읽는다
        #expect(read("1. 강력분 500g\n2. 물 350g\n3. 소금 10g\n4. 르방 100g\n5. 통밀 50g") == dough(550, 350, 10, 100))
        #expect(read("1. 밀가루 500g, 물 350g 섞고 30분 오토리즈\n2. 르방 100g, 소금 10g 넣고 믹싱\n3. 물 20g 추가") == dough(500, 370, 10, 100))
        // 날짜로 시작하는 제목과, 문장 뒤에 이어 쓴 다음번 계획
        let log = parsed(
            "12/3 굽기 기록\n반죽: T65 400g, 통밀 100g, 물 375g, 르방 100g, 소금 10g\n실온 22도 / 반죽온도 24.5도\n벌크 6시간 30분 (부피 70% 증가)\n냉장 15시간\n결과: 오븐스프링 좋음, 크럼 약간 촘촘. 다음엔 물 390g으로."
        )
        #expect(log.name == "굽기 기록")
        #expect(log.input.water == 375)
        #expect(log.input.extras.isEmpty)
        #expect(parsed("12/14 깜빠뉴 기록\n\(KO)").name == "깜빠뉴 기록")
        #expect(parsed("12/25 크리스마스 슈톨렌\n강력분 500g\n우유 200g\n이스트 5g").name == "크리스마스 슈톨렌")
        #expect(read("물 375g. 다음엔 390g으로.\n강력분 500g\n소금 10g\n르방 100g") == dough(500, 375, 10, 100))
        #expect(read("\(LIST)\nLoved it. Next time 380g water.") == dough(500, 350, 10, 100))
        // 분수로 시작하는 재료 줄은 날짜가 아니다
        #expect(read("1/2 lemon\n500g flour").extras == ["lemon 0.5"])
        #expect(parsed("1/2 cup starter\n500g flour\n350g water\n10g salt").name == nil)
        #expect(read("Butter 30 may be softened\nFlour 500\nMilk 300\nSalt 8\nYeast 5").extras == ["Butter may be softened 30"])
    }

    @Test("앞에서 만든 르방을 가리키는 줄은 머리글이 아니다")
    func levainReferences() {
        for (text, want) in [
            ("\(BUILD)\n\nFinal dough\nLevain (all of it)\n1000g flour\n700g water\n20g salt", dough(1000, 700, 20, 250)),
            ("\(BUILD)\n\nFinal dough\nLevain (all)\n1000g flour\n700g water\n20g salt", dough(1000, 700, 20, 250)),
            ("\(BUILD)\n\nFinal dough\nAll of the levain\n1000g flour\n700g water\n20g salt", dough(1000, 700, 20, 250)),
            ("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n르방 (전량)\n강력분 500g\n물 350g\n소금 10g", dough(500, 350, 10, 120)),
            ("르방\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n르방 (위에서 만든 것 전부)\n강력분 500g\n물 350g\n소금 10g", dough(500, 350, 10, 120)),
            ("Levain\n30g starter\n60g flour\n60g water\n\nDough\nLevain (from above)\n500g flour\n350g water\n10g salt", dough(500, 350, 10, 150)),
            ("Biga\n300g flour\n150g water\n1g instant yeast\n\nFinal dough\nBiga (all)\n700g flour\n550g water\n20g salt", dough(700, 550, 20, 450, yeast: 1)),
            (
                "Ciabatta\n\nBiga\n300g bread flour\n180g water\n1g dry yeast\n\nDough\nbiga (all)\n200g bread flour\n220g water\n10g salt\n2g dry yeast\n15g olive oil",
                dough(200, 220, 10, 480, yeast: 3, extras: ["olive oil 15"])
            ),
            ("Poolish\n200g flour\n200g water\n1g yeast\n\nDough\nPoolish (see above)\n800g flour\n450g water\n20g salt", dough(800, 450, 20, 400, yeast: 1)),
            // 반죽 머리글 바로 아래의 르방 낱말뿐인 줄은 그 반죽에 넣는 르방이다
            ("Levain\n20g starter\n100g flour\n100g water\n\nFinal mix\nLevain\n800g flour\n600g water\n20g salt", dough(800, 600, 20, 220)),
            ("Levain\n20g starter\n100g flour\n100g water\n\nAutolyse\n800g flour\n600g water\n\nFinal mix\nLevain\n20g salt", dough(800, 600, 20, 220)),
            // 양이 적힌 재료 뒤에 덧붙인 가리키는 말
            ("밀가루 500g\n물 350g\n소금 10g + 르방 전량", dough(500, 350, 10, 0)),
            ("500g flour\n350g water\n10g salt and all of the levain", dough(500, 350, 10, 0)),
            ("Levain: 20g starter, 50g flour, 50g water\n\n500g flour\n350g water\n10g salt + all the levain", dough(500, 350, 10, 120)),
            ("Dough: 500g flour, 350g water, 10g salt, the whole levain", dough(500, 350, 10, 0)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        #expect(
            parsed("Ciabatta\n\nBiga\n300g bread flour\n180g water\n1g dry yeast\n\nDough\nbiga (all)\n200g bread flour\n220g water\n10g salt")
                .name == "Ciabatta")
        // 가리키는 줄과 반죽 머리글 바로 아래의 르방 줄은 레시피 이름이 아니다
        #expect(parsed("Dough\nbiga (all)\n200g bread flour\n220g water\n10g salt").name == nil)
        #expect(parsed("Final dough\nLevain\n800g flour\n600g water\n\nLevain\n20g starter\n100g flour\n100g water").name == nil)
        // 밀가루 이름의 all·whole은 가리키는 말이 아니다 — 머리글 그대로
        for header in [
            "Whole wheat levain", "Levain (whole wheat)", "Levain (all-purpose flour)", "Levain (all rye)", "Levain (whole milk)",
        ] {
            #expect(
                read("\(header)\n20g starter\n50g flour\n50g water\n\nFinal dough\n500g flour\n350g water\n10g salt")
                    == dough(500, 350, 10, 120), "\(header)")
        }
        #expect(
            read("Ingredients\nLevain\n20g starter\n50g flour\n50g water\n\nDough\n500g flour\n350g water\n10g salt")
                == dough(500, 350, 10, 120))
        #expect(read("재료\n르방\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g") == dough(500, 350, 10, 120))
        #expect(read(LIST.replacingOccurrences(of: "100g starter", with: "all-purpose levain 100g")) == dough(500, 350, 10, 100))
        // 탕종을 통째로 가리키는 줄도 그대로 건너뛰고, 통밀 소커는 재료다
        #expect(
            read("Tangzhong\n25g flour\n100g water\n\nDough\nAll of the tangzhong (125g)\n475g flour\n200g water\n10g salt")
                == dough(500, 300, 10, 0))
        #expect(
            read("\(LIST)\nSoaker: 50g whole flax seeds, 100g water")
                == dough(500, 450, 10, 100, extras: ["Soaker: whole flax seeds 50"]))
        #expect(
            read("Soaker\n50g oats\n100g water\n\nDough\n\(LIST)\nSoaker from above (150g)")
                == dough(500, 450, 10, 100, extras: ["oats 50"]))
    }

    @Test("빌드 낱말이 든 머리글은 수분율을 괄호 없이 적어도 빌드 머리글이다")
    func buildHeadersWithPercent() {
        for (text, want, hydration) in [
            (
                "Levain build - 100% hydration\n40g starter\n80g flour\n80g water\n\nFinal dough\n900g flour\n650g water\n20g salt",
                dough(900, 650, 20, 200), 1.0
            ),
            (
                "Levain build (100% hydration)\n40g starter\n80g flour\n80g water\n\nFinal dough\n900g flour\n650g water\n20g salt",
                dough(900, 650, 20, 200), 1
            ),
            ("르방 만들기 - 수분율 100%\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g", dough(500, 350, 10, 120), 1),
            ("스타터 리프레시 100%\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g", dough(500, 350, 10, 120), 1),
            (
                "Liquid levain build 100%:\n20g starter\n50g flour\n50g water\n\nFinal dough\n500g flour\n350g water\n10g salt",
                dough(500, 350, 10, 120), 1
            ),
            (
                "Stiff levain build, 50% hydration\n30g starter\n100g flour\n50g water\n\nFinal dough\n500g flour\n350g water\n10g salt\n180g stiff levain",
                dough(500, 350, 10, 180), 0.5
            ),
        ] {
            let r = parsed(text)
            #expect(read(text) == want, "\(text)")
            #expect(r.name == nil, "\(text)")
            #expect(r.input.levain.hydration == hydration, "\(text)")
        }
        // 그램이 함께 적힌 베이커스 % 줄은 재료 줄이다
        #expect(read("강력분 100% 1000g\n물 70% 700g\n르방 빌드 20% 200g\n소금 2% 20g") == dough(1000, 700, 20, 200))
        #expect(parsed("Flour 100%\nWater 75%\nLevain build 20%\nSalt 2%").name == nil)
    }

    @Test("빌드 안에서 반죽을 기준으로 때를 적은 줄은 빌드의 다음 단계다")
    func buildTimingLines() {
        for (text, want) in [
            (
                "르방 만들기\n전전날 밤\n스타터 10g\n밀가루 20g\n물 20g\n반죽 전날 밤\n1차 르방 20g\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n르방 100g\n소금 10g",
                dough(500, 350, 10, 100)
            ),
            (
                "Levain build\n20g starter\nMix in\n40g flour\n40g water\n\nFinal dough\n500g flour\n350g water\n100g levain\n10g salt",
                dough(500, 350, 10, 100)
            ),
            (
                "Levain build\n10g starter\n30g flour\n30g water\nFeed before mixing the dough\n50g flour\n50g water\n\nFinal dough\n500g flour\n350g water\n100g levain\n10g salt",
                dough(500, 350, 10, 100)
            ),
            (
                "르방 만들기\n스타터 10g\n밀가루 20g\n물 20g\n믹싱 직전 한 번 더\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n르방 100g\n소금 10g",
                dough(500, 350, 10, 100)
            ),
            (
                "르방 만들기\n스타터 10g\n밀가루 20g\n물 20g\n\n반죽 전 한 번 더\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g",
                dough(500, 350, 10, 150)
            ),
            // 반죽 머리글과 다른 준비 단계에서는 그대로 빌드가 끝난다
            (
                "Levain build\n20g starter\n100g flour\n100g water\n\nMix in the morning\n1000g flour\n700g water\n20g salt\n220g levain",
                dough(1000, 700, 20, 220)
            ),
            ("Levain build\n20g starter\n40g flour\n40g water\n\nAfter mixing\n500g flour\n350g water\n10g salt", dough(500, 350, 10, 100)),
            (
                "Levain\n20g starter\n50g flour\n50g water\n\nTangzhong\n25g flour\n125g water\n\nDough\n475g flour\n200g water\n10g salt",
                dough(500, 325, 10, 120)
            ),
            ("Levain\n20g starter\n50g flour\n50g water\n\nAutolyse\n500g flour\n350g water\n\nFinal mix\n10g salt", dough(500, 350, 10, 120)),
            ("르방\n스타터 20g\n밀가루 50g\n물 50g\n\n빵 반죽하기\n강력분 500g\n물 350g\n소금 10g", dough(500, 350, 10, 120)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
    }

    @Test("르방·물·밀가루 낱말 — 사워 크림·discarded는 르방이 아니고, 생수는 물, 낱말뿐인 밀가루 이름은 밀가루다")
    func levainWaterFlourWords() {
        #expect(
            read("강력분 300g\n우유 120g\n사워 크림 60g\n소금 5g\n이스트 4g")
                == dough(300, 0, 5, 0, yeast: 4, liquids: 120, extras: ["사워 크림 60"]))
        #expect(read("\(KO)\n사워 체리 80g") == dough(500, 350, 10, 100, extras: ["사워 체리 80"]))
        #expect(
            read("\(LIST)\n120g raisins (soaked, liquid discarded)")
                == dough(500, 350, 10, 100, extras: ["raisins (soaked, liquid discarded) 120"]))
        #expect(read("\(LIST)\n30g raisins (soak, then discard the liquid)").levain == 100)
        #expect(read("Kefir culture 100g\n500g flour\n300g water\n10g salt") == dough(500, 300, 10, 0, extras: ["Kefir culture 100"]))
        #expect(read("Sponge cake flour 200g\nSugar 100g").flour == 200)
        // 르방으로 읽는 낱말은 그대로
        #expect(read("강력분 500g\n물 350g\n사워 100g\n소금 10g") == dough(500, 350, 10, 100))
        #expect(read("300g flour\n150g milk\n100g sourdough discard\n5g salt") == dough(300, 0, 5, 100, liquids: 150))
        #expect(
            read("호밀 사워 (전날 저녁)\n호밀가루 150g\n물 150g\n호밀 스타터 15g\n\n본반죽\n호밀 사워 전량\n호밀가루 250g\n강력분 100g\n물 220g\n소금 10g\n이스트 2g")
                == dough(350, 220, 10, 315, yeast: 2))
        // 물·밀가루
        #expect(
            read("맥선 유기농 강력분 350g\n밥스레드밀 통밀가루 100g\n곰표 호밀가루 50g\n생수 380g\n게랑드 소금 11g\n르방 리퀴드 110g")
                == dough(500, 380, 11, 110))
        #expect(read("강력분 300g\n탄산수 100g\n생수 100g\n소금 6g\n이스트 3g") == dough(300, 100, 6, 0, yeast: 3, extras: ["탄산수 100"]))
        #expect(read("스펠트 캉파뉴\n강력분 350g\n스펠트밀 100g\n카무트 50g\n물 365g\n르방 100g\n소금 10g") == dough(500, 365, 10, 100))
        #expect(
            read("Pain du dimanche : 500 g T65, 50 g seigle, 400 g eau, 110 g levain, 11 g sel. Pointage 5 h, frigo la nuit.")
                == dough(550, 400, 11, 110))
        #expect(read("500 g T65\n100 g de seigle\n50 g d'épeautre\n400 g eau\n110 g levain\n11 g sel") == dough(650, 400, 11, 110))
        #expect(
            read("600g strong white\n200g whole grain\n100g white spelt\n100g einkorn\n750g water\n20g salt\n200g starter")
                == dough(1000, 750, 20, 200))
        #expect(
            read("Bread flour\t425g\tShipton Mill No.4\nWholemeal\t75g\t\nWater\t370g\t30°C\nLevain\t100g\tfed 1:5:5 the night before\nSalt\t10g\t")
                == dough(500, 370, 10, 100))
        // 그 낱말이 이름의 전부가 아니면 밀가루가 아니다
        #expect(read("100g whole grain mustard\n\(LIST)").extras == ["whole grain mustard 100"])
        #expect(read("Flocons d'épeautre 50 g\nFarine T65 500 g\nEau 350 g\nSel 10 g\nLevain 100 g").extras == ["Flocons d'épeautre 50"])
    }

    @Test("일정표 — 줄 머리의 시각·날 표시는 단계의 머리이고, 재료가 딸리지 않은 먹이 주기 줄과 소금이 든 묶음은 빌드가 아니다")
    func schedules() {
        let ampm = parsed(
            "오전 8시  르방 밥주기 1:3:3\n오후 1시  밀가루 600g + 물 420g 섞기 (오토리즈)\n오후 2시  르방 120g 추가\n오후 2시 30분  소금 12g 추가\n오후 3시~7시  30분마다 접기 4회, 이후 그대로 발효\n오후 7시  분할 2개, 성형\n밤새 냉장\n다음날 오전  예열 250도 1시간, 굽기 45분"
        )
        #expect(ampm.input.flours.map { "\($0.name) \(jsNumberText($0.grams))" } == ["밀가루 600"])
        #expect([ampm.input.water, ampm.input.salt, ampm.input.levain.grams] == [420, 12, 120])
        #expect(ampm.input.extras.isEmpty)
        #expect(ampm.pieces == 2)
        #expect(ampm.name == nil)
        for (text, want) in [
            (
                "D-1 22:00  르방: 스타터 20 + 물 40 + 밀가루 40\nD-day 08:00  본반죽: 강력분 500 / 물 340 / 르방 100 / 소금 10\nD-day 08:30  폴딩 시작, 30분 간격 4회\nD-day 13:00  성형, 냉장고\nD+1 07:00  굽기",
                dough(500, 340, 10, 100)
            ),
            (
                "[1일차]\n21:00 르방 빌드 — 스타터 25g, 강력분 50g, 물 50g\n\n[2일차]\n07:00 오토리즈 — 강력분 400g, 통밀 100g, 물 360g\n08:00 르방 넣기 — 르방 100g\n08:30 소금 넣기 — 소금 10g + 물 15g",
                dough(500, 375, 10, 100)
            ),
            (
                "[1일차]\n21:00 르방 빌드\n스타터 25g, 강력분 50g, 물 50g\n\n[2일차]\n07:00 오토리즈 — 강력분 400g, 통밀 100g, 물 360g\n08:00 르방 넣기 — 르방 100g\n08:30 소금 넣기 — 소금 10g + 물 15g",
                dough(500, 375, 10, 100)
            ),
            ("금요일 밤 10시 르방 빌드\n스타터 20g\n밀가루 50g\n물 50g\n토요일 아침 8시 강력분 500g, 물 350g 오토리즈\n9시 소금 10g", dough(500, 350, 10, 120)),
            ("오전 8시 르방: 스타터 20g + 물 40g + 밀가루 40g\n오후 1시 본반죽: 강력분 500g, 물 340g, 르방 100g, 소금 10g", dough(500, 340, 10, 100)),
            (
                "Day 1 9pm - levain: 20g starter, 40g flour, 40g water\nDay 2 8am - dough: 500g flour, 350g water, 100g levain, 10g salt",
                dough(500, 350, 10, 100)
            ),
            ("1. 르방 먹이주기\n2. 밀가루 500g, 물 350g 섞기\n3. 르방 100g, 소금 10g 넣기", dough(500, 350, 10, 100)),
            ("08:00 르방 먹이주기\n12:00 밀가루 500g, 물 350g 오토리즈\n13:00 르방 100g, 소금 10g", dough(500, 350, 10, 100)),
            ("전날 밤: 르방 밥주기\n밀가루 500g\n물 350g\n르방 100g\n소금 10g", dough(500, 350, 10, 100)),
            // 머리글 없이 이어진 반죽 — 묶음 사이의 빈 줄에서 빌드가 끝난다
            ("\(BUILD)\n\n1000g flour\n700g water\n20g salt", dough(1000, 700, 20, 250)),
            ("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n\n강력분 500g\n물 350g\n소금 10g", dough(500, 350, 10, 120)),
            ("Levain build\n20g starter\n50g flour\n50g water\n\n2 tsp salt\n500g flour\n350g water", dough(500, 350, 0, 120)),
            // 제목의 르방 낱말 — 그 아래 묶음에 소금이 있으면 머리글이 아니다
            ("르방 캉파뉴\n\n강력분 500g\n물 350g\n르방 100g\n소금 10g\n\n반죽: 저속 3분, 중속 5분", dough(500, 350, 10, 100)),
            ("르방 만들기\n물 300g\n소금 10g", dough(0, 300, 10, 0)),
            // 단계 번호가 붙은 머리글로 연 빌드는 그대로 다음 단계 머리글에서 가린다
            (
                "Step 1: Build the levain\n20g starter\n40g flour\n40g water\nStep 2: Feed again\n100g flour\n100g water\nStep 3: Final dough\n1000g flour\n700g water\n20g salt",
                dough(1000, 700, 20, 300)
            ),
            ("1단계: 르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n2단계: 본반죽\n강력분 500g\n물 350g\n소금 10g", dough(500, 350, 10, 120)),
            (
                "르방 만들기\n전날 밤 10시\n스타터 10g\n밀가루 20g\n물 20g\n아침 8시\n1차 르방 20g\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n르방 100g\n소금 10g",
                dough(500, 350, 10, 100)
            ),
            (
                "[1차 르방] 아침 8시\n스타터 10g, 밀가루 20g, 물 20g\n\n[2차 르방] 오후 2시\n1차 르방 전량, 밀가루 50g, 물 50g\n\n[본반죽] 저녁 8시\n강력분 500g\n물 350g\n소금 10g\n르방 120g",
                dough(500, 350, 10, 120)
            ),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        let tplus = parsed("T+0:00 믹싱: 강력분 500g, 물 350g, 르방 100g\nT+0:30 소금 10g\nT+5:00 분할 2개")
        #expect([tplus.input.water, tplus.input.salt, tplus.pieces ?? -1] == [350, 10, 2])
        #expect(tplus.input.extras.isEmpty)
        // 밀가루 등급 "T-65"는 날 표시가 아니다
        #expect(read("T-65 flour 500g\nWater 350g\nSalt 10g\nLevain 100g") == dough(500, 350, 10, 100))
    }

    @Test("한 줄에 쓴 빌드 — 라벨 뒤의 괄호 메모·줄표, 이스트가 든 풀리시·스펀지·중종")
    func oneLineBuilds() {
        let D = "Dough:\n- 350g water\n- 100g levain\n- 450g bread flour\n- 50g rye flour\n- 10g salt"
        for label in ["Levain (night before):", "Levain (1:5:5):", "Levain build -", "Levain:", "Levain, night before:", "Levain build —"] {
            #expect(read("\(label) 10g starter, 50g flour, 50g water\n\(D)") == dough(500, 350, 10, 100), "\(label)")
        }
        for (text, want) in [
            ("르방 빌드 — 스타터 25g, 강력분 50g, 물 50g\n본반죽: 강력분 400g, 통밀 100g, 물 360g, 르방 100g, 소금 10g", dough(500, 360, 10, 100)),
            (
                "#치아바타 #폴리쉬법\n폴리쉬: 강력분 100g 물 100g 이스트 0.2g (12시간)\n본반죽: 강력분 400g 물 280g 소금 10g 이스트 1g 올리브오일 20g",
                dough(400, 280, 10, 200, yeast: 1.2, extras: ["올리브오일 20"])
            ),
            (
                "Poolish (night before): 150g flour, 150g water, 0.2g instant yeast\nFinal dough: 350g flour, 190g water, 10g salt, 2g instant yeast, all of the poolish",
                dough(350, 190, 10, 300, yeast: 2.2)
            ),
            (
                "Sponge: 200g flour, 200g water, 1g yeast\nDough: 300g flour, 130g water, 10g salt, 3g yeast, 400g sponge",
                dough(300, 130, 10, 400, yeast: 4)
            ),
            ("스펀지: 강력분 200g, 물 200g, 이스트 1g\n본반죽: 강력분 300g, 물 130g, 소금 10g", dough(300, 130, 10, 400, yeast: 1)),
            ("Biga - 300g flour, 150g water, 1g yeast\nFinal dough: 700g flour, 550g water, 20g salt", dough(700, 550, 20, 450, yeast: 1)),
            (
                "중종법 식빵\n\n<중종>\n강력분 280g\n물 170g\n이스트 4g\n\n<본반죽>\n강력분 120g\n설탕 24g\n소금 7g\n탈지분유 8g\n물 90g\n버터 20g",
                dough(120, 90, 7, 450, yeast: 4, extras: ["설탕 24", "탈지분유 8", "버터 20"])
            ),
            (
                "Overnight Sponge White Bread\n\nSponge\n200g bread flour\n200g water\n1g instant yeast\n\nDough\nAll of the sponge\n300g bread flour\n130g water\n10g salt\n3g instant yeast\n15g butter",
                dough(300, 130, 10, 400, yeast: 4, extras: ["butter 15"])
            ),
            // 줄표 뒤가 빌드가 아니면 재료 줄 그대로
            ("Sourdough starter – 120 g, flour – 500 g, water – 350 g, salt – 10 g", dough(500, 350, 10, 120)),
            ("Starter - 100g\nFlour - 500g\nWater - 350g\nSalt - 10g", dough(500, 350, 10, 100)),
            ("Levain: 100g levain, 3g yeast\nFlour: 500g\nWater: 350g\nSalt: 10g", dough(500, 350, 10, 100, yeast: 3)),
            ("Dough (day 2): 500g flour, 350g water, 100g starter, 10g salt", dough(500, 350, 10, 100)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        let pizza = parsed(
            "나폴리 피자 도우 (250g x 4)\n\n풀리쉬: 00밀가루 150g, 물 150g, 생이스트 1g → 실온 1시간 후 냉장 16시간\n본반죽: 00밀가루 450g, 물 240g, 소금 16g")
        #expect(pizza.name == "나폴리 피자 도우")
        #expect([pizza.pieces ?? -1, pizza.input.water, pizza.input.levain.grams, pizza.input.yeast.grams] == [4, 240, 300, 1])
        #expect(pizza.input.extras.isEmpty)
        let vitoText =
            "Poolish pizza dough (Vito style)\nPoolish: 300g water, 300g 00 flour, 5g dry yeast - 1h room temp then 16-24h fridge\nNext day: 700g water, 1250g flour, 40g salt + all the poolish\nMakes 10 balls of 260g"
        #expect(read(vitoText) == dough(1250, 700, 40, 600, yeast: 5))
        #expect(parsed(vitoText).pieces == 10)
        let log = parsed(
            "Bake log 12 Oct\nKitchen 23C, dough temp 26C\nLevain fed 7:10 (15 g starter, 45 g flour, 45 g water), peaked 13:00\nMixed 13:15: 450 g T65-style white, 50 g wholemeal, 365 g water, 100 g levain\nSalt 10 g in at 13:50 with 10 g water\nFolds 14:20, 15:00, 15:40\nShaped 18:10, fridge 18:40\nBaked 13 Oct 8:30, 240C/45 min\nResult: good ear, slightly tight crumb"
        )
        #expect(log.name == "Bake log")
        #expect(
            [log.input.flours.reduce(0) { $0 + $1.grams }, log.input.water, log.input.salt, log.input.levain.grams]
                == [500, 375, 10, 100])
        #expect(log.input.extras.isEmpty)
        // 반죽 밖 구성요소의 라벨은 괄호 메모가 끼어도 그대로 노트로 간다
        let topped = parsed("Topping (optional): 50g sesame seeds\nDough: 500g flour, 300g water, 100g starter, 10g salt")
        #expect(topped.input.extras.isEmpty)
        #expect(topped.methodNote == "Topping (optional): 50g sesame seeds")
    }

    @Test("열을 나눈 표 — 머리글 줄은 섹션 머리글이 아니고, 르방·본반죽 열은 두 묶음으로 읽는다")
    func componentColumnTables() {
        for (text, want) in [
            ("재료\t전체\t르방\t본반죽\n강력분\t1000\t100\t900\n물\t700\t100\t600\n소금\t20\t-\t20\n스타터\t-\t20\t-\n르방\t-\t-\t220", dough(900, 600, 20, 220)),
            ("재료 | 전체 | 르방 | 본반죽\n강력분 | 1000 | 100 | 900\n물 | 700 | 100 | 600\n소금 | 20 | - | 20\n스타터 | - | 20 | -\n르방 | - | - | 220", dough(900, 600, 20, 220)),
            ("재료  전체  르방  본반죽\n강력분  1000  100  900\n물  700  100  600\n소금  20  -  20\n르방  -  -  220", dough(900, 600, 20, 220)),
            (
                "| Ingredient | Total | Levain | Final dough |\n| --- | --- | --- | --- |\n| Bread flour | 1000 g | 100 g | 900 g |\n| Water | 700 g | 100 g | 600 g |\n| Salt | 20 g | | 20 g |\n| Starter | | 20 g | |\n| Levain | | | 220 g |",
                dough(900, 600, 20, 220)
            ),
            (
                "Ingredient | Levain | Final Dough | Total\nFlour | 100 | 900 | 1000\nWater | 100 | 650 | 750\nSalt | | 20 | 20\nStarter | 20 | | 20",
                dough(900, 650, 20, 220)
            ),
            (
                "| | Levain | Dough |\n|---|---|---|\n| Flour | 50g | 500g |\n| Water | 50g | 350g |\n| Starter | 20g | - |\n| Salt | - | 10g |",
                dough(500, 350, 10, 120)
            ),
            (
                "Ingredient | Baker's % | Total | Final dough\nFlour | 100% | 1000 g | 900 g\nWater | 75% | 750 g | 650 g\nSalt | 2% | 20 g | 20 g\nLevain | 20% | | 200 g",
                dough(900, 650, 20, 200)
            ),
            // 머리글 줄만 표의 것이고 행은 그대로 읽는 표
            ("품목\t수량\t비고\n강력분\t500g\t유기농\n물\t350g\t\n소금\t10g\t\n르방\t100g\t", dough(500, 350, 10, 100)),
            ("재료\t르방\t본반죽\n\n강력분 500g\n물 350g", dough(500, 350, 0, 0)),
        ] {
            #expect(read(text) == want, "\(text)")
            #expect(parsed(text).name == nil, "\(text)")
        }
        let book = parsed(
            "Country loaf\n\nIngredient\tOverall\tLevain build\tFinal dough\nFlour\t1000g\t100g\t900g\nWater\t750g\t100g\t650g\nSalt\t20g\t\t20g\nLevain\t\t\t200g\n\nMethod\nMix 900g flour with 650g water."
        )
        #expect(book.name == "Country loaf")
        #expect(book.input.flours.map(\.grams) == [900])
        #expect([book.input.water, book.input.salt, book.input.levain.grams] == [650, 20, 200])
        #expect(book.methodNote == "Method\nMix 900g flour with 650g water.")
        // 세로줄을 쓴 제목과 앱 배합표 제목은 표 머리글이 아니다
        #expect(parsed("주말 캉파뉴 | 르방 | 고수분\n\(KO)").name == "주말 캉파뉴 | 르방 | 고수분")
        let fiche = parsed(
            "〔캉파뉴\t더블\t스페이스〕\tfiche technique\n\nT65\t800.0 g\t(80.0%)\nT80\t200.0 g\t(20.0%)\n본반죽 물\t700.0 g\n소금\t20.0 g\t(2.0%)")
        #expect(fiche.name == "캉파뉴\t더블\t스페이스")
        #expect(fiche.isAppFiche)
        #expect(fiche.input.water == 700)
    }

    @Test("밀가루만 그램으로 적고 나머지를 %로만 적은 배합은 밀가루 합에 대한 비율로 읽는다")
    func percentOnlyFormulas() {
        for (text, want) in [
            ("500g flour, 75% water, 20% starter, 2% salt", dough(500, 375, 10, 100)),
            ("밀가루 1000g 기준\n물 70%\n르방 20%\n소금 2%", dough(1000, 700, 20, 200)),
            ("바게트 (베이커스 퍼센트)\n밀가루 100%\n물 70%\n소금 2%\n르방 20%\n\n※ 밀가루 1kg 기준으로 계산하세요", dough(1000, 700, 20, 200)),
            ("Flour 500g\nWater 75%\nStarter 20%\nSalt 2%", dough(500, 375, 10, 100)),
            ("Flour: 500g\nWater: 75%\nStarter: 20%\nSalt: 2%", dough(500, 375, 10, 100)),
            ("500g bread flour with 70% water, 20% levain and 2% salt", dough(500, 350, 10, 100)),
            ("Farine 1 kg, eau 70 %, sel 2 %, levain 20 %", dough(1000, 700, 20, 200)),
            ("Pain de campagne\nFarine T65 1000 g\nEau 72 %\nSel 2 %\nLevain 20 %", dough(1000, 720, 20, 200)),
            ("T65 900g\nT80 100g\n물 72%\n소금 2.2%\n르방 20%\n올리브오일 3%", dough(1000, 720, 22, 200, extras: ["올리브오일 30"])),
            ("Flour 500g, water 75%, salt 2%, yeast 1%, olive oil 3%", dough(500, 375, 10, 0, yeast: 5, extras: ["olive oil 15"])),
            ("강력분 (단백질 12.5%) 500g\n물 72%\n소금 2%\n르방 20%", dough(500, 360, 10, 100)),
            // 물은 그램, 르방·소금만 %
            ("500g flour\n375g water\n20% starter\n2% salt", dough(500, 375, 10, 100)),
            ("Levain build: 20g starter, 40g flour, 40g water\n500g flour, 75% water, 20% levain, 2% salt", dough(500, 375, 10, 100)),
            // 같은 %를 다시 적은 요약은 한 번만 읽는다
            ("밀가루 1000g\n물 70%\n소금 2%\n르방 20%\n\nSalt: 2%\nLevain: 20%", dough(1000, 700, 20, 200)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        // 르방 줄의 괄호 속 %와 타입 낱말은 수분율이다
        for (line, hydration) in [("르방 20% (수분율 100%)", 1.0), ("르방 뒤흐 20%", 0.5), ("20% levain (80% hydration)", 0.8)] {
            let r = parsed("강력분 500g\n물 75%\n\(line)\n소금 2%")
            #expect(r.input.levain.grams == 100, "\(line)")
            #expect(r.input.levain.hydration == hydration, "\(line)")
            #expect(r.levainHydrationExplicit, "\(line)")
        }
        // 그램이 적힌 재료의 %는 통계다 — 바꾸지 않는다. 밀가루 그램이 없거나 %뿐인 재료가 하나면 바꾸지 않는다
        for (text, want) in [
            ("강력분 500g\n물 375g (75%)\n르방 100g (20%)\n소금 10g (2%)", dough(500, 375, 10, 100)),
            ("Flour 1000g\nWater 750g\nSalt 20g\nLevain 200g\n\nBaker's percentages\nWater 75%\nSalt 2%\nLevain 20%", dough(1000, 750, 20, 200)),
            ("\(KO)\n\n수분율 75%\n르방 20%\n소금 2%", dough(500, 350, 10, 100)),
            ("Flour 500g\nWater 350g\nSalt 10g\nLevain 100g\n\nFinal dough hydration 75%, salt 2%, PFF 9%", dough(500, 350, 10, 100)),
            (
                "Dough formula\nHydration: 80%\nPrefermented flour: 9%\nBread flour 90% | 450g\nWhole wheat 10% | 50g\nWater 80% | 400g\nLevain 20% | 100g\nSalt 2% | 10g",
                dough(500, 400, 10, 100)
            ),
            ("Flour 100%\nWater 75%\nStarter 20%\nSalt 2%", dough(0, 0, 0, 0)),
            ("Flour 500g, water 75%", dough(500, 0, 0, 0)),
            ("T65 500 g, sel 2 %\nEau 350 g\nLevain 100 g", dough(500, 350, 0, 100)),
            ("강력분 500g\n물 350g\n소금 2%\n르방 100g", dough(500, 350, 0, 100)),
            ("Levain 100g, 100% hydration\nFlour 500g\nWater 350g\nSalt 10g", dough(500, 350, 10, 100)),
            ("500g flour, 75% hydration, 20% starter, 2% salt", dough(500, 375, 10, 100)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        // 제목에 붙인 통계와 앱 배합표 액체 행의 수분 표기는 재료가 아니다
        #expect(
            parsed("Country loaf — 75% hydration, 20% levain, 2% salt\n\(LIST)").name
                == "Country loaf — 75% hydration, 20% levain, 2% salt")
        #expect(parsed("Sourdough 75%\n\(LIST)").name == "Sourdough 75%")
        let noted = parsed("강력분 500g\n물 300g\n코코넛 워터  50 g  (10.0%) · water 95.0%")
        #expect(noted.input.water == 300)
        #expect(noted.input.liquids.map { "\($0.name) \(jsNumberText($0.grams)) \($0.waterRatio)" } == ["코코넛 워터 50 0.95"])
    }

    @Test("섹션·빌드·표·% 규칙도 글자 수에 비례하는 시간에 읽는다")
    func sectionRulesLinear() {
        let slow = slowInputs([
            "\(String(repeating: "르방 만들기\n", count: 3000))\(LIST)",
            "\(String(repeating: "Levain build\n10g starter\n", count: 1500))\(LIST)",
            "21:00 르방 빌드\n\(String(repeating: "강력분 10g\n", count: 3000))07:00 소금 10g",
            "Levain build\n\(String(repeating: "flour 10g\nwater 10g\n", count: 3000))salt 10g",
            String(repeating: "50g whole wheat flour !\n", count: 3000),
            String(repeating: "강력분 100g\n통밀 50g 넣었어요\n", count: 1500),
            "Flour 1000g\n\(String(repeating: "Water 70%\nSalt 2%\nLevain 20%\n", count: 1000))",
            "500g flour, \(String(repeating: "75% water, 20% starter, 2% salt, ", count: 1000))",
            "\(String(repeating: "재료\t전체\t르방\t본반죽\n\n\n", count: 3000))\(LIST)",
            "재료\t전체\t르방\t본반죽\n\(String(repeating: "강력분\t1000\t100\t900\n", count: 5000))",
            "Levain (night before): \(String(repeating: "10g starter, 50g flour, 50g water, ", count: 2400))",
            "Levain build - \(String(repeating: "10g starter, 50g flour, 50g water, ", count: 2400))",
            "\(LIST)\nGood. \(String(repeating: "Next time 380g water. ", count: 3000))",
            "\(LIST)\n10g salt\(String(repeating: " + all the poolish", count: 3000))",
            "\(LIST)\n50g flour \(String(repeating: "!", count: 40000))a",
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}

@Suite("재검토 1차 — 괄호 속의 양·단계의 되풀이·한 줄 먹이·% 배합·고르기")
struct ReviewOneTests {
    let LIST = "500g flour\n350g water\n10g salt\n100g starter"
    let KO = "강력분 500g\n물 350g\n소금 10g\n르방 100g"
    let FR = "500 g de farine\n350 g d'eau\n100 g de levain\n10 g de sel"

    @Test("재료 줄의 괄호 속 무게는 그 재료의 양이다 — 분량·반죽·온도·합계 낱말이 함께 있어도")
    func parenthesisedAmounts() {
        for text in [
            "Flour 500g\nWater 350g\nSalt (10g, added after the dough has rested)\nStarter 100g",
            "강력분 500g\n물 350g\n소금 (10g, 반죽 30분 후 투입)\n르방 100g",
            "Farine 500 g\nEau 350 g\nSel (10 g, à ajouter quand la pâte est lisse)\nLevain 100 g",
            "강력분 500g\n물 350g\n소금 10g\n르방 (100g, 반죽 4시간 전 리프레시)",
            "Flour 500g\nWater 350g\nSalt 10g\nStarter (100g, stirred in once the dough has rested 30 min)",
            "Flour (500g – this dough is forgiving)\nWater 350g\nSalt 10g\nStarter 100g",
            "Flour (500g, enough for 2 small loaves)\nWater 350g\nSalt 10g\nStarter 100g",
            "강력분 (본반죽 450g, 덧가루 50g)\n물 350g\n소금 10g\n르방 100g",
            // 온도와 한 괄호에 든 양, 합계라고 적은 양
            "Flour 500g\nWater (350g, 30°C)\nSalt 10g\nStarter 100g",
            "Flour 500g\nWater (warm, about 30°C, 350g)\nSalt 10g\nStarter 100g",
            "강력분 (500g)\n물 (30도, 350g)\n소금 (10g)\n르방 (100g)",
            "Farine (500 g, T65)\nEau (350 g à 30°C)\nSel (10 g)\nLevain (100 g, rafraîchi 2 fois)",
            "Flour (500g total)\nWater (350g total)\nSalt 10g\nLevain 100g",
            // 괄호 속에서는 양이 먼저고 메모가 따른다
            "Flour 500g\nWater (350g; hold back 25g until the dough comes together)\nSalt 10g\nStarter 100g",
        ] {
            let flour: Double = text.contains("450g") ? 450 : 500
            #expect(read(text) == dough(flour, 350, 10, 100), "\(text)")
        }
        for (first, flour) in [
            ("Bread flour (1kg for 2 loaves)", 1000.0),
            ("Farine T65 (1 kg, pour 3 baguettes)", 1000),
            ("Pizza flour (1kg, 6 pizzas)", 1000),
            ("강력분 (1개당 250g)", 250),
            ("밀가루 (2개 분량 600g)", 600),
            ("밀가루 (틀 1개당 300g)", 300),
        ] {
            let r = parsed("\(first)\nWater 700g\nSalt 20g\nStarter 200g")
            #expect(r.name == nil, "\(first)")
            #expect(r.input.flours.map(\.grams) == [flour], "\(first)")
        }
        // 재료 목록 속의 모르는 재료도 그렇다 — 개수는 재료 줄의 메모에서 읽지 않는다
        for (line, extra) in [
            ("Butter (30g each loaf)", "Butter ( each loaf) 30"),
            ("Butter (113g, cut into 8 pieces)", "Butter (, cut into ) 113"),
            ("Mozzarella (2 balls, 250g)", "Mozzarella (, ) 250"),
            ("Sugar (50g, 25g per dough half)", "Sugar (, per dough half) 50"),
            ("버터 (50g, 반죽이 뭉치면 투입)", "버터 (, 반죽이 뭉치면 투입) 50"),
            ("Walnuts (80g, toasted at 180°C for 10 min)", "Walnuts 80"),
        ] {
            #expect(read("\(LIST)\n\(line)") == dough(500, 350, 10, 100, extras: [extra]), "\(line)")
            #expect(parsed("\(LIST)\n\(line)").pieces == nil, "\(line)")
        }
        // 제목·머리글·나누는 단계의 분량 괄호는 그대로 걷는다 — 빈 줄 뒤의 다른 구성요소 제목도
        #expect(parsed("포카치아 (약 1kg 반죽)\n\(KO)").name == "포카치아")
        #expect(read("Pain de campagne\n\nDough (makes 2 loaves of 900g each)\n\(LIST)") == dough(500, 350, 10, 100))
        #expect(read("\(KO)\n\n파네토네 (500g 틀 2개)\n\n[1차 반죽]\n설탕 70g").extras == ["설탕 70"])
    }

    @Test("첫 줄의 분량 꼬리는 글자에 붙은 수가 아니고, 시키는 말 make는 빵을 셀 때만 분량이다")
    func titleYieldTails() {
        for title in ["T65 baguettes", "T55 pizza", "T80 loaf", "W300 pizzas", "v2 loaves"] {
            let r = parsed("\(title)\n\(LIST)")
            #expect(r.name == title, "\(title)")
            #expect(r.pieces == nil, "\(title)")
        }
        #expect(parsed("Tipo 00 pizza\n\(LIST)").pieces == nil)
        #expect(parsed("Pizza au levain – 3 pâtons\n\(LIST)").pieces == 3)
        for text in [
            "Ciabatta with Biga\n\nBiga (make 12-16 hours ahead)\n300g bread flour\n180g water\n1g instant yeast\n\nDough\n200g bread flour\n220g water\n12g salt\nbiga (all)",
            "Country Loaf\n\nLevain (make 8-10 hours before mixing)\n20g starter\n40g flour\n40g water\n\nDough\n\(LIST)",
            "500g bread flour\n350g water\n100g levain (make it 12 hours ahead)\n10g salt",
            "\(LIST)\n\nMake the levain 12 hours ahead.",
        ] {
            #expect(parsed(text).pieces == nil, "\(text)")
        }
        #expect(parsed("Brioche (make 12)\n\(LIST)").pieces == 12)
        #expect(parsed("Makes 2 loaves\n\(LIST)").pieces == 2)
    }

    @Test("리터는 양이 이름 옆에 적힌 재료 줄에서만 양이고, 물을 그램으로 적은 글에서는 데치는 물·스팀이다")
    func litresBathAndSteam() {
        for tail in [
            "Pour 1 l of boiling water into the tray for steam",
            "1 L water for the steam tray",
            "Boil 2 L of water with 20g baking soda",
            "Poach in 3 L water with 2 tbsp honey",
            "1 l d'eau + 30 g de bicarbonate",
            "Verser 1 l d'eau bouillante dans la lèchefrite",
            "물 2L (데치기용)",
            "데칠 물 2L, 베이킹소다 20g",
            "손에 묻힐 물 1L 준비",
            "Keep 1 L of water handy for wetting your hands",
            "Starter water 1 L jar",
            "스팀용 물 200ml",
            "200g boiling water for steam",
            "Steam: 250ml boiling water",
            "100 g d'eau pour la buée",
        ] {
            #expect(read("\(LIST)\n\(tail)") == dough(500, 350, 10, 100), "\(tail)")
        }
        #expect(parsed("\(LIST)\n물 2L (데치기용)").methodNote == "물 2L (데치기용)")
        // 물을 리터로만 적은 배합은 그대로 읽는다
        #expect(read("Flour 1 kg\nWater 0.7 L\nSalt 20 g\nStarter 200 g") == dough(1000, 700, 20, 200))
        #expect(read("1 kg de farine\n1,5 l d'eau\n20 g de sel\n200 g de levain") == dough(1000, 1500, 20, 200))
        #expect(read("Farine 1 kg\nLait 0,5 l\nEau 0,2 l\nSel 20 g\nLevure 20 g") == dough(1000, 200, 20, 0, yeast: 20, liquids: 500))
    }

    @Test("단계에 적은 양 — 목록이 준 것과 그 일부는 되풀이고, 목록에 없으면 더 넣은 것이다")
    func stepAmounts() {
        for (text, want) in [
            // 단계만으로 쓴 글
            ("08:00 오토리즈 - 강력분 450g, 통밀 50g, 물 350g\n09:00 르방 100g 넣고 믹싱\n09:30 소금 10g, 물 25g 넣고 섞는다", dough(500, 375, 10, 100)),
            (
                "Sat 8:00 AM - autolyse: 900g bread flour, 100g whole wheat, 720g water\n9:00 AM - add 200g levain\n9:30 AM - add 22g salt + 30g water",
                dough(1000, 750, 22, 200)
            ),
            ("Autolyse: 500g flour + 340g water\nAdd 100g starter\nAdd 10g salt + 15g water\nBulk 5h, shape, fridge overnight", dough(500, 355, 10, 100)),
            (
                "Yudane (night before): 100g bread flour + 100g boiling water\nNext day add: 400g bread flour, 220g water, 9g salt, 4g instant yeast",
                dough(500, 320, 9, 0, yeast: 4)
            ),
            // 재료 목록 뒤의 일정표·단계 라벨·조리 문장
            (
                "강력분 500g\n물 375g\n르방 100g\n소금 10g\n\n08:00 오토리즈 - 강력분 500g, 물 350g\n09:00 르방 100g 투입\n09:30 소금 10g + 물 25g\n14:00 성형",
                dough(500, 375, 10, 100)
            ),
            (
                "500g bread flour\n375g water\n100g levain\n10g salt\n\nSchedule\n8:00 autolyse (500g flour + 350g water)\n9:00 add levain (100g)\n9:30 add salt (10g) + water (25g)",
                dough(500, 375, 10, 100)
            ),
            (
                "500g bread flour\n375g water\n100g levain\n10g salt\n\nAutolyse: 500g flour + 350g water\nMix: add 100g levain, 10g salt, 25g water",
                dough(500, 375, 10, 100)
            ),
            ("강력분 500g\n물 375g\n르방 100g\n소금 10g\n\n오토리즈: 강력분 500g + 물 350g\n믹싱: 르방 100g, 소금 10g, 물 25g", dough(500, 375, 10, 100)),
            ("\(LIST)\n\nAfter the autolyse, add 100g starter and 10g salt.", dough(500, 350, 10, 100)),
            ("\(LIST)\n\nIn the morning, mix 500g flour with 350g water and rest 1 hour.", dough(500, 350, 10, 100)),
            ("\(FR)\n\nAprès l'autolyse, ajouter 100 g de levain et 10 g de sel.", dough(500, 350, 10, 100)),
            // 목록보다 앞에 온 문장 — 목록이 같은 양을 적었으면 목록을 미리 말한 것이다
            ("기본 사워도우\n\n밀가루 500g 기준 레시피입니다. 2배로 하려면 전부 2배 하세요.\n\n강력분 500g\n물 350g\n르방 100g\n소금 10g", dough(500, 350, 10, 100)),
            (
                "Simple Sourdough\n\nThis recipe uses 500g of flour and 350g of water, so the hydration is 70%.\n\nIngredients\n\(LIST)",
                dough(500, 350, 10, 100)
            ),
            (
                "Simple Sourdough\n\nThe dough is 500g flour, 350g water, 100g starter and 10g salt - nothing else.\n\nIngredients\n\(LIST)",
                dough(500, 350, 10, 100)
            ),
            (
                "Pain au levain\n\nPour 500 g de farine, je compte 350 g d'eau et 100 g de levain.\n\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel",
                dough(500, 350, 10, 100)
            ),
            // 섹션 머리글 바로 아래의 번호 붙은 재료 줄
            ("Tangzhong\n20g flour\n100g water\n\nDough\n1. 300g flour\n2. 100g water\n3. 5g salt\n4. 4g yeast", dough(320, 200, 5, 0, yeast: 4)),
            ("탕종: 강력분 20g, 물 100g\n\n본반죽\n1) 강력분 300g\n2) 우유 120g\n3) 소금 5g\n4) 이스트 4g", dough(320, 100, 5, 0, yeast: 4, liquids: 120)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        #expect(
            parsed(
                "Pain au levain\n\nPour 500 g de farine, je compte 350 g d'eau et 100 g de levain.\n\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel"
            ).name == "Pain au levain")
        // 서술문과 말로 옮긴 목록은 양이 달라도 되풀이다
        #expect(read("\(KO)\n\n저는 물을 360g까지 늘려도 괜찮았습니다") == dough(500, 350, 10, 100))
        #expect(read("\(LIST)\nMix leaven into 300g of the water.\nAdd salt and remaining 50g water.") == dough(500, 350, 10, 100))
    }

    @Test("한 줄에 쓴 르방 먹이는 그 줄만의 빌드다 — 르방·밀가루·물뿐이고 밀가루와 물의 양이 같다")
    func oneLineFeeds() {
        for text in [
            "Feed starter 20g + 40g flour + 40g water\nMix 500g flour, 350g water\nAdd 100g levain, 10g salt",
            "9pm: feed starter 20g + 40g flour + 40g water\n8am: mix 500g flour, 350g water\n9am: add 100g levain, 10g salt",
            "8pm: Levain (20g starter, 40g flour, 40g water)\n8am: Autolyse (500g flour, 350g water)\n9am: Mix (100g levain, 10g salt)",
            "Step 1: feed 20g starter with 40g flour and 40g water\nStep 2: mix 500g flour and 350g water\nStep 3: add 100g levain and 10g salt",
            "21:00 starter 20g + flour 40g + water 40g\n08:00 mix flour 500g + water 350g\n09:00 add levain 100g + salt 10g",
            "40g flour, 40g water, 20g starter - mix and leave overnight\nMix 500g flour with 350g water\nAdd 100g of the levain and 10g salt",
            "The night before, mix 15g starter with 45g flour and 45g water and leave it on the counter.\n\n\(LIST)",
            "\(LIST)\nTo make the levain, mix 20g starter with 40g flour and 40g water.",
            // 르방의 양이 내역의 합 이상이면 그 양이 르방이다
            "500g bread flour\n350g water\n10g salt\n100g starter fed with 40g flour and 40g water",
            "500 g de farine\n350 g d'eau\n10 g de sel\n100 g de levain rafraîchi avec 40 g de farine et 40 g d'eau",
            "500g bread flour\n350g water\n10g salt\nLevain 100g = 20g starter + 40g flour + 40g water",
            "강력분 500g\n물 350g\n소금 10g\n밀가루 40g과 물 40g으로 만든 르방 100g",
            "강력분 500g\n물 350g\n소금 10g\n르방 100g = 스타터 20 + 밀 40 + 물 40",
            // 때를 적은 라벨·시각 뒤의 한 줄 빌드 (되게 먹인 것도)
            "오후 9시 : 르방 밥주기 (스타터 10g + 밀가루 50g + 물 25g)\n\(KO)",
            "Night before: levain build (10g starter + 50g flour + 25g water)\n\(LIST)",
            "전날 밤: 르방 빌드 (스타터 10g + 밀가루 50g + 물 25g)\n\(KO)",
            "21h : rafraîchi du levain (20 g levain + 50 g farine + 25 g eau)\n\(FR)",
            "Levain 1:2:1: 10g starter, 50g flour, 25g water\n\(LIST)",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
        // 반죽이 르방의 양을 적지 않았으면 먹인 양의 합이 르방이다
        #expect(
            read("La veille, mélanger 15 g de levain chef avec 45 g de farine et 45 g d'eau.\n500 g de farine\n360 g d'eau\n10 g de sel")
                == dough(500, 360, 10, 105))
        #expect(
            read(
                "Planning\nJ-1 21h : rafraîchi du levain (20 g levain + 50 g farine + 50 g eau)\nJ 8h : autolyse 500 g farine T65 + 350 g eau\n9h : levain 100 g\n9h30 : sel 10 g + eau de bassinage 20 g"
            ) == dough(500, 370, 10, 100))
        // 르방 머리글 아래의 먹이 문장
        let builtText = "Levain\nMix 40g starter with 80g flour and 80g water\n\nDough\n900g flour\n650g water\n20g salt"
        #expect(parsed(builtText).name == nil)
        #expect(read(builtText) == dough(900, 650, 20, 200))
        // 밀가루와 물의 양이 다른 줄은 반죽이다
        #expect(read("Mix 500g flour, 350g water and 100g starter\nAdd 10g salt") == dough(500, 350, 10, 100))
    }

    @Test("르방 머리글 — 수분율을 적은 머리글은 빌드를 열고, 밀가루를 혼자 품은 묶음은 제목 아래의 본반죽이다")
    func levainHeaders() {
        let DOUGH = "\n\nFinal dough\n900g flour\n650g water\n20g salt"
        for header in [
            "Levain – 100% hydration", "Levain 100% hydration", "Levain, 100% hydration", "100% hydration levain", "Night before - levain",
            "Levain (100% hydration)",
        ] {
            #expect(read("\(header)\n40g starter\n80g flour\n80g water\(DOUGH)") == dough(900, 650, 20, 200), "\(header)")
        }
        #expect(read("르방 - 수분율 100%\n스타터 40g\n밀가루 80g\n물 80g\n\n본반죽\n강력분 900g\n물 650g\n소금 20g") == dough(900, 650, 20, 200))
        #expect(read("Stiff levain 50% hydration:\n40g starter\n80g flour\n40g water\(DOUGH)") == dough(900, 650, 20, 160))
        // %만 적은 배합의 르방 줄은 재료다
        #expect(read("Flour 500g\nLevain 20%\nWater 70%\nSalt 2%") == dough(500, 350, 10, 100))
        // 르방 낱말이 든 제목 — 뒤 섹션에 제 밀가루가 없으면 빌드가 아니다
        for (text, name, want) in [
            ("Levain country loaf\n1000g flour\n750g water\n200g levain\n\nFinal mix\n20g salt\n50g water", "Levain country loaf", dough(1000, 800, 20, 200)),
            (
                "Pain au levain\n500 g de farine T65\n350 g d'eau\n100 g de levain\n\nPétrissage\n10 g de sel\n15 g d'eau", "Pain au levain",
                dough(500, 365, 10, 100)
            ),
            ("르방 캉파뉴\n강력분 500g\n물 350g\n르방 100g\n\n본반죽\n소금 10g\n물 25g", "르방 캉파뉴", dough(500, 375, 10, 100)),
            ("Poolish baguettes\n500g flour\n350g water\n\nDough\n10g salt\n2g yeast", "Poolish baguettes", dough(500, 350, 10, 0, yeast: 2)),
            (
                "Sourdough starter bread\n\n100g starter\n500g flour\n350g water\n\nFinal dough\n10g salt", "Sourdough starter bread",
                dough(500, 350, 10, 100)
            ),
        ] {
            #expect(parsed(text).name == name, "\(text)")
            #expect(read(text) == want, "\(text)")
        }
        #expect(
            read("Levain\n20g starter\n50g flour\n50g water\n\nDough\n500g Sir Lancelot\n350g water\n10g salt")
                == dough(0, 350, 10, 120, extras: ["Sir Lancelot 500"]))
        // 반죽 머리글이 없는 글 — 르방·밀가루·물뿐인 묶음 뒤에 제 밀가루와 소금이 든 묶음이 오면 빌드다
        for (text, want) in [
            ("Levain\n20g starter\n100g flour\n100g water\n\n900g flour\n650g water\n20g salt", dough(900, 650, 20, 220)),
            ("르방\n스타터 20g\n밀가루 50g\n물 50g\n\n강력분 500g\n물 350g\n소금 10g", dough(500, 350, 10, 120)),
            ("Poolish\n150g flour\n150g water\n0.5g instant yeast\n\n350g flour\n200g water\n10g salt\n3g instant yeast", dough(350, 200, 10, 300, yeast: 3.5)),
            ("Starter feed\n10g starter\n45g flour\n45g water\n\n500g bread flour\n375g water\n100g starter\n10g salt", dough(500, 375, 10, 100)),
            // 제목은 그대로다
            ("Pain au levain\n\n500 g de farine\n350 g d'eau\n100 g de levain\n10 g de sel", dough(500, 350, 10, 100)),
            ("르방 캉파뉴\n스타터 100g\n강력분 500g\n물 350g\n\n소금 10g\n물 25g", dough(500, 375, 10, 100)),
            ("Sourdough sandwich loaf\n100g starter\n300g water\n\n500g flour\n10g salt", dough(500, 300, 10, 100)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
    }

    @Test("총배합 표는 최종 반죽 표의 앞에 있든 뒤에 있든 건너뛴다")
    func overallBeforeOrAfter() {
        let FINAL = "White flour 804 g\nWhole wheat flour 26 g\nRye flour 50 g\nWater 684 g\nFine sea salt 22 g\nLevain 216 g"
        let OVERALL =
            "White flour 890 g (89%)\nWhole wheat flour 60 g (6%)\nRye flour 50 g (5%)\nWater 780 g (78%)\nFine sea salt 22 g (2.2%)"
        for text in [
            "Overnight Country Blonde\n\nFinal Dough Mix\n\(FINAL)\n\nOverall Formula\n\(OVERALL)",
            "Final dough\n\(FINAL)\n\nTotal formula\n\(OVERALL)",
            "Dough\n\(FINAL)\n\nOverall formula\n\(OVERALL)",
            "Levain\n50g starter\n100g flour\n100g water\n\nFinal dough\n\(FINAL)\n\nOverall formula\n\(OVERALL)",
            "Overall formula\n\(OVERALL)\n\nFinal Dough Mix\n\(FINAL)",
        ] {
            #expect(read(text) == dough(880, 684, 22, 216), "\(text)")
        }
        #expect(
            read("본반죽\n강력분 800g\n통밀 100g\n물 650g\n소금 20g\n르방 200g\n\n전체 배합\n강력분 900g\n통밀 100g\n물 750g\n소금 20g")
                == dough(900, 650, 20, 200))
        #expect(read("Overall formula\n1000g flour\n750g water\n20g salt\n\nMethod\nMix everything.") == dough(1000, 750, 20, 0))
    }

    @Test("%만 적은 배합 — 조리 문장·상태의 %는 재료가 아니고, 수분율만 밝힌 배합은 그 수분율이 물이다")
    func percentStatesAndHydration() {
        let PCT = "Flour 500g\nWater 70%\nSalt 2%\nLevain 20%"
        for tail in [
            "Bulk until 75% rise",
            "Bulk ferment to 50% increase in volume",
            "Proof until 50% bigger",
            "Room humidity 60%",
            "Fridge at 80% proofed",
            "Baked at 100% steam for 20 min",
            "Rise 50%",
            "1차 발효 50%",
            "부피 75% 증가할 때까지 발효",
            "Pointage jusqu'à 50 % de volume en plus",
            "Final proof: 80% proofed, then fridge",
        ] {
            #expect(read("\(PCT)\n\(tail)") == dough(500, 350, 10, 100), "\(tail)")
        }
        // %만 적은 재료 줄도 읽은 재료다 — 만드는 법 머리글에서 멈춘다
        let method = parsed("\(PCT)\n\nMethod\n1. Autolyse 1 hour\n2. Bulk until 50% rise\n3. Shape, proof, bake")
        #expect(method.methodNote?.split(separator: "\n", omittingEmptySubsequences: false).first == "Method")
        #expect(method.input.extras.isEmpty)
        #expect(
            read("1000g flour\n75% water\n20% levain\n2% salt\n\nInstructions:\nMix everything and add 50g extra water if the dough feels stiff.")
                == dough(1000, 750, 20, 200))
        for (text, want) in [
            ("500g flour, 78% hydration, 2% salt, 20% levain", dough(500, 390, 10, 100)),
            ("Flour 500g\nHydration 78%\nSalt 2%\nLevain 20%", dough(500, 390, 10, 100)),
            ("밀가루 500g, 수분율 75%, 소금 2%, 르방 20%", dough(500, 375, 10, 100)),
            ("밀가루 500g\n수분 75%\n르방 20%\n소금 2%", dough(500, 375, 10, 100)),
            ("Farine 500 g, hydratation 75 %, sel 2 %, levain 20 %", dough(500, 375, 10, 100)),
            ("1kg flour at 70% hydration, 2% salt, 20% levain", dough(1000, 700, 20, 200)),
            ("Flour 500g\nWater 75% of flour weight\nSalt 2% of total flour\nStarter 20%", dough(500, 375, 10, 100)),
            ("Flour: 500g\nWater: 70-75%\nSalt: 2%\nLevain: 20%", dough(500, 350, 10, 100)),
            // 물을 그램으로 적었으면 수분율은 통계다
            ("Flour 500g\nWater 350g\nSalt 10g\nLevain 100g\nHydration 78%", dough(500, 350, 10, 100)),
            ("Flour 1000g\nWater 70%\nLevain 20% (100% hydration)\nSalt 2%\nOlive oil 3%", dough(1000, 700, 20, 200, extras: ["Olive oil 30"])),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        #expect(
            parsed("Loaf 12 - 80% hydration\n\(LIST)").input.extras.map { "\($0.name) \(jsNumberText($0.grams))" }
                == ["Loaf - hydration 12"])
    }

    @Test("'+' 뒤 조각의 양 앞이 꾸밈말뿐이면 앞 재료에 이어 쓴 양이고, 양 뒤에 덧붙인 쓰임·때의 낱말은 재료를 바꾸지 않는다")
    func plusFillerWords() {
        for water in [
            "Water 700g + an additional 50g after autolyse",
            "Water 700g + up to 50g more",
            "Water 700g + an extra 50g",
            "Water 700g + about 50g later",
            "Water 700g + the other 50g",
            "Water 700g + another 50g with the salt",
            "Water 700g + a further 50 g with the salt",
            "Water 700g + remaining 50g with salt",
            "Water 700g + 50g more water with the salt",
            "Water 700g plus 50g to dissolve the salt",
            "물 700g + 약 50g",
            "Eau 700 g + environ 50 g",
            "Eau 700 g + encore 50 g avec le sel",
        ] {
            #expect(read("Flour 1000g\n\(water)\nSalt 20g\nLeaven 200g") == dough(1000, 750, 20, 200), "\(water)")
        }
        #expect(read("Flour 1000g\nFlour 450g + 50g whole wheat\nSalt 20g\nLeaven 200g").flour == 1500)
        for (line, want) in [
            ("Salt 20g, added with the levain", dough(900, 650, 20, 200)),
            ("Salt 20g - add after levain", dough(900, 650, 20, 200)),
            ("50g water with the salt\nSalt 20g", dough(900, 700, 20, 200)),
            ("25g water for the salt\nSalt 20g", dough(900, 675, 20, 200)),
            ("25 g d'eau pour dissoudre le sel\nSel 20 g", dough(900, 675, 20, 200)),
            ("Salt 20g\n20g baking soda for the water bath", dough(900, 650, 20, 200)),
            ("Salt 20g\n40 g de beurre demi-sel", dough(900, 650, 20, 200, extras: ["de beurre demi-sel 40"])),
            ("Salt 20g\n20g milk powder", dough(900, 650, 20, 200, extras: ["milk powder 20"])),
            ("Salt 20g\n100g milk chocolate chips", dough(900, 650, 20, 200, extras: ["milk chocolate chips 100"])),
            ("Salt 20g\n60g eggplant, roasted", dough(900, 650, 20, 200, extras: ["eggplant, roasted 60"])),
            ("소금 20g\n충전물 150g", dough(900, 650, 20, 200, extras: ["충전물 150"])),
            ("소금 20g\n치즈가루 20g", dough(900, 650, 20, 200, extras: ["치즈가루 20"])),
        ] {
            #expect(read("Flour 900g\nWater 650g\n\(line)\nLevain 200g") == want, "\(line)")
        }
        #expect(read("강력분 500g\n물 350g\n소금 10g\n천연효모 100g") == dough(500, 350, 10, 100))
        #expect(read("Farine 500 g\nEau 300 g\nSel 10 g\nLevure chimique 10 g") == dough(500, 300, 10, 0, extras: ["Levure chimique 10"]))
    }

    @Test("줄마다 갈린 이름과 양 — 재료 낱말이 든 제목 아래의 목록은 소금 비율로 앞뒤를 가린다")
    func pairedLinesSaltRatio() {
        for (text, name, want) in [
            ("Pain au levain\n500 g\nfarine\n350 g\neau\n10 g\nsel\n100 g\nlevain", "Pain au levain", dough(500, 350, 10, 100)),
            ("Rye bread\n500g\nrye flour\n350g\nwater\n10g\nsalt\n100g\nstarter", "Rye bread", dough(500, 350, 10, 100)),
            ("통밀빵\n500g\n통밀가루\n350g\n물\n10g\n소금\n100g\n르방", "통밀빵", dough(500, 350, 10, 100)),
            ("소금빵\n300g\n강력분\n200g\n물\n5g\n소금\n4g\n이스트", "소금빵", dough(300, 200, 5, 0, yeast: 4)),
            ("Milk bread\n300g\nbread flour\n200g\nmilk\n5g\nsalt\n4g\nyeast", "Milk bread", dough(300, 0, 5, 0, yeast: 4, liquids: 200)),
            ("Flour tortillas\n300g\nflour\n150g\nwater\n5g\nsalt\n40g\nlard", "Flour tortillas", dough(300, 150, 5, 0, extras: ["lard 40"])),
            ("Levain\n500g\nflour\n350g\nwater\n10g\nsalt\n100g\nstarter", "Levain", dough(500, 350, 10, 100)),
            // 이름이 앞인 표는 그대로다 — 끝에 양 없는 줄이 남아도
            ("Rye flour\n500g\nWater\n350g\nSalt\n10g\nStarter\n100g\nCaraway", nil, dough(500, 350, 10, 100)),
            ("Starter\n100g\nFlour\n500g\nWater\n350g\nSalt\n10g\nSeeds", nil, dough(500, 350, 10, 100)),
            ("Flour\n500g\nWater\n350g\nSalt\n10g\nStarter", nil, dough(500, 350, 10, 0)),
        ] as [(String, String?, ReadDough)] {
            #expect(parsed(text).name == name, "\(text)")
            #expect(read(text) == want, "\(text)")
        }
    }

    @Test("수뿐인 줄·날짜·주소·평점은 재료가 아니다")
    func numberOnlyLines() {
        for text in [
            "24.12.19\n\(KO)",
            "Sourdough\n4.8\n(120)\n\(LIST)",
            "\(LIST)\n- 12 -",
            "\(LIST)\n2024",
            "\(LIST)\n010-1234-5678",
            "\(LIST)\n230\n40",
            "Servings\n12\n\(LIST)",
            "\(LIST)\n= 960g",
            "\(LIST)\n★★★★☆ 4.5",
            "24.12.19 캄파뉴\n\(KO)",
            "12.19 캄파뉴\n\(KO)",
            "24-12-19 sourdough\n\(LIST)",
            "\(KO)\n24.12.19 구움",
            "12 décembre 2024\n\(FR)",
            "3 mars 2024 - pain de campagne\n\(FR)",
            "https://blog.naver.com/breadlover/223456789012\n\(KO)",
            "\(KO)\nSource: https://www.youtube.com/watch?v=a1B2c3D4e5F&t=120s",
            "\(KO)\n조회수 1,234\n댓글 12\n좋아요 300\n스크랩 45",
            "\(LIST)\n12 comments\nSaved 1,204 times",
            "\(LIST)\n\nNutritional information per 100g\nEnergy 1035kJ / 245kcal\nFat 1.0g\nof which saturates 0.2g\nCarbohydrate 49g\nSalt 1.2g",
            "\(FR)\n\nValeurs nutritionnelles (pour 100 g)\nÉnergie 245 kcal\nGlucides 49 g\nProtéines 8 g\nLipides 1 g\nSel 1,2 g",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
        }
        #expect(parsed("24.12.19 캄파뉴\n\(KO)").name == "캄파뉴")
        #expect(parsed("12.19 캄파뉴\n\(KO)").name == "캄파뉴")
        // 칸마다 줄이 나뉜 표의 양은 이름과 이은 것만 읽고, 재료 이름 줄 바로 아래의 양만 이름 없는 양으로 남는다
        #expect(read("500g\n350g\n10g\n100g\n강력분\n물\n소금\n르방") == dough(500, 350, 10, 100))
        #expect(read("강력분 500g\n물\n360") == dough(500, 0, 0, 0, extras: [" 360"]))
        #expect(read("Dough\n500\n350") == dough(0, 0, 0, 0))
        // 글자가 있는 줄의 단위 붙은 조각과 앱 배합표 행의 꼴은 이름을 읽지 못해도 양을 버리지 않는다
        #expect(read("\(LIST)\nLev. 5 g").extras == [" 5"])
        #expect(read("00  500.0 g  (100.0%)\nMixing water  350.0 g\nSalt  10.0 g  (2.0%)") == dough(0, 350, 10, 0, extras: [" 500"]))
        // 열량 낱말이 든 재료 이름은 재료다
        #expect(read("\(LIST)\n50g zero-calorie sweetener").extras == ["zero-calorie sweetener 50"])
        #expect(read("\(KO)\n제로 칼로리 감미료 30g").extras == ["제로 칼로리 감미료 30"])
    }

    @Test("고르는 표기는 조각마다 앞의 것만 읽는다 — 순서가 다른 두 표기, 괄호, 따로 적은 줄")
    func alternativesPerPiece() {
        func yeast(_ text: String) -> Yeast { parsed(text).input.yeast }
        for (line, want) in [
            ("Starter 100g or 2g instant yeast", dough(500, 350, 10, 100)),
            ("Starter 100g, or 2g instant yeast", dough(500, 350, 10, 100)),
            ("Levain 100 g ou 5 g de levure fraîche", dough(500, 350, 10, 100)),
            ("르방 100g 또는 3g 이스트", dough(500, 350, 10, 100)),
        ] {
            #expect(read("Flour 500g\nWater 350g\nSalt 10g\n\(line)") == want, "\(line)")
        }
        #expect(read("Flour 500g\nWater 350g\nStarter 100g\nSalt 10g or 12g kosher salt") == dough(500, 350, 10, 100))
        #expect(read("Flour 500g\nWater 350g or 370g milk\nSalt 10g\nStarter 100g") == dough(500, 350, 10, 100))
        #expect(yeast("Flour 500g\nWater 350g\nSalt 10g\nYeast 3g or 9g fresh") == Yeast(type: .fresh, grams: 3))
        #expect(
            yeast("Flour 500g\nWater 350g\nSalt 10g\n1 packet (7g) instant yeast or 20g fresh yeast") == Yeast(type: .instant, grams: 7))
        #expect(yeast("Flour 500g\nWater 350g\nSalt 10g\n7g instant yeast / 21g fresh yeast") == Yeast(type: .instant, grams: 7))
        #expect(yeast("강력분 500g\n물 350g\n소금 10g\n생이스트 9g (또는 인스턴트 3g)") == Yeast(type: .fresh, grams: 9))
        #expect(yeast("Flour 500g\nWater 350g\nSalt 10g\nYeast (3g instant, or 9g fresh)") == Yeast(type: .instant, grams: 3))
        #expect(read("Flour 500g\nWater 350g\nSalt 10g\nYeast (3g instant, or 9g fresh)").extras.isEmpty)
        for line in ["or all-purpose flour 500g", "(or all-purpose flour 500g)", "또는 중력분 500g", "ou farine T55 500 g"] {
            #expect(read("Bread flour 500g\n\(line)\nWater 350g\nSalt 10g\nStarter 100g") == dough(500, 350, 10, 100), "\(line)")
        }
        // 한 줄 목록에서는 고르는 조각만 버린다. 이름을 고르는 말은 그대로다
        #expect(read("500g flour, 7g instant yeast or 21g fresh yeast, 10g salt, 350g water") == dough(500, 350, 10, 0, yeast: 7))
        #expect(read("\(LIST)\nHoney or sugar 20g").extras == ["Honey or sugar 20"])
        #expect(read("\(LIST)\n20g honey or maple syrup").extras == ["honey or maple syrup 20"])
    }

    @Test("공백으로 이은 목록은 끝말·머리 기호가 붙어도 나누고, 한 줄에 이어 쓴 문장은 문장마다 읽는다")
    func spacedRunsAndSentences() {
        for (text, want) in [
            (
                "강력분 300g 우유 200g 설탕 30g 소금 5g 이스트 3g 버터 30g 넣고 반죽해주세요",
                dough(300, 0, 5, 0, yeast: 3, liquids: 200, extras: ["설탕 30", "버터 30"])
            ),
            ("강력분 500 물 350 소금 10 르방 100 올리브유 20 넣고 섞었어요", dough(500, 350, 10, 100, extras: ["올리브유 20"])),
            ("밀가루500 물350 르방100 소금10 구웠어요!!", dough(500, 350, 10, 100)),
            ("강력분 1kg 물 700g 소금 20g 르방 200g 넣고 치댄다", dough(1000, 700, 20, 200)),
            ("강력분 500g이랑 물 350g, 소금 10g, 르방 100g 넣었습니다", dough(500, 350, 10, 100)),
            ("- 강력분 500g 물 350g 르방 100g 소금 10g", dough(500, 350, 10, 100)),
            ("[나] [오후 3:15] 강력분 500g 물 350g 르방 100g 소금 10g", dough(500, 350, 10, 100)),
            ("2026년 12월 3일 오후 3:15, 나 : 강력분 500g 물 350g 르방 100g 소금 10g", dough(500, 350, 10, 100)),
            ("[3:15 PM] Me: 500g bread flour 350g water 100g starter 10g salt", dough(500, 350, 10, 100)),
            ("✔ 500g bread flour 350g water 100g starter 10g salt", dough(500, 350, 10, 100)),
            ("> 강력분 500g 물 350g 르방 100g 소금 10g", dough(500, 350, 10, 100)),
            // 문장마다
            (
                "Mix 500 grams of bread flour with 350 grams of water and let it rest for 30 minutes. Then add 100 grams of sourdough starter and 10 grams of salt.",
                dough(500, 350, 10, 100)
            ),
            ("강력분 500g에 물 350g, 르방 100g 넣고 섞어주세요. 30분 뒤에 소금 10g 넣어주시면 됩니다.", dough(500, 350, 10, 100)),
            ("강력분 500g, 물 350g, 르방 100g을 섞습니다. 30분 후 소금 10g을 넣습니다.", dough(500, 350, 10, 100)),
            ("강력분 450g과 통밀 50g을 섞고 물 350g을 부어 오토리즈합니다. 30분 뒤 르방 100g과 소금 10g을 넣어 주세요.", dough(500, 350, 10, 100)),
            (
                "Autolyse 500g flour with 335g water for 1 hour. Add 100g starter, rest 30 min, then add 10g salt and 15g water.",
                dough(500, 350, 10, 100)
            ),
            (
                "hey here's the recipe I used: 400g bread flour, 100g whole wheat, 350g water, 100g starter, 10g salt. autolyse 1 hr, 4 folds, fridge overnight. bake 450 in the dutch oven 20 on 25 off",
                dough(500, 350, 10, 100)
            ),
            // 단위에 점을 찍은 줄은 문장의 끝이 아니다
            ("500 gr. de farine, 350 gr. d'eau, 10 gr. de sel, 100 gr. de levain", dough(500, 350, 10, 100)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        // 서술어가 붙었어도 재료 목록의 묶음 안에 있는 줄은 재료다 — 무게 단위에 조사가 붙은 양, 양만 적은 줄 사이의 줄
        #expect(
            read("강력분 300g\n소금 5g\n이스트 4g\n우유 200g은 미지근하게 데워서 준비해요\n버터 30g은 실온에 꺼내 둬요\n설탕 30g")
                == dough(300, 0, 5, 0, yeast: 4, liquids: 200, extras: ["버터 30", "설탕 30"]))
        #expect(read("강력분 300\n우유 200\n설탕 30 넣었어요\n소금 5\n이스트 3").extras == ["설탕 30"])
        #expect(
            read("\(KO)\n\n미니 오븐인데 900g은 너무 클까요? 반으로 줄여서 2개로 하면 시간은 어떻게 되나요?") == dough(500, 350, 10, 100))
    }

    @Test("반죽 밖 낱말 — 목록 한가운데의 재료 꼴 낱말은 그 줄만 건너뛰고, 구성요소 머리글에서 섹션이 끝난다")
    func asideItemsAndComponentHeaders() {
        for (text, want, note) in [
            (
                "Brioche buns\n500g bread flour\n10g salt\n10g instant yeast\n50g sugar\negg wash\n250g milk\n60g butter",
                dough(500, 0, 10, 0, yeast: 10, liquids: 250, extras: ["sugar 50", "butter 60"]), "egg wash"
            ),
            ("500g flour\n10g salt\n7g yeast\nEgg wash\n300g water\n50g butter", dough(500, 300, 10, 0, yeast: 7, extras: ["butter 50"]), "Egg wash"),
            (
                "모닝빵\n강력분 300g\n소금 5g\n이스트 4g\n설탕 30g\n계란물\n우유 180g\n버터 30g",
                dough(300, 0, 5, 0, yeast: 4, liquids: 180, extras: ["설탕 30", "버터 30"]), "계란물"
            ),
            ("\(LIST)\nMaple syrup (optional)\n50g walnuts\n30g butter", dough(500, 350, 10, 100, extras: ["walnuts 50", "butter 30"]), "Maple syrup (optional)"),
            ("\(LIST)\nFlaky salt, to finish\n30g olive oil\n5g rosemary", dough(500, 350, 10, 100, extras: ["olive oil 30", "rosemary 5"]), "Flaky salt, to finish"),
            ("\(KO)\n메이플시럽\n호두 50g\n버터 30g", dough(500, 350, 10, 100, extras: ["호두 50", "버터 30"]), "메이플시럽"),
            // 구성요소 머리글에서 끝나는 섹션
            ("Dough\n\(LIST)\nTopping\n30g oats\nSoaker\n50g flax seeds\n100g water", dough(500, 450, 10, 100, extras: ["flax seeds 50"]), "Topping\n30g oats"),
            ("Dough\n\(LIST)\nTopping\n50g sesame seeds\nAdd-ins\n100g walnuts", dough(500, 350, 10, 100, extras: ["walnuts 100"]), "Topping\n50g sesame seeds"),
            ("본반죽\n\(KO)\n토핑\n오트밀 30g\n탕종\n강력분 25g\n물 100g", dough(525, 450, 10, 100), "토핑\n오트밀 30g"),
            // 머리글 꼴의 섹션은 그대로다
            ("\(LIST)\nToppings\n30g sesame seeds\n20g poppy seeds", dough(500, 350, 10, 100), "Toppings\n30g sesame seeds\n20g poppy seeds"),
            ("\(LIST)\n\nEgg wash:\n1 egg\n10g milk", dough(500, 350, 10, 100), "Egg wash:\n1 egg\n10g milk"),
        ] {
            #expect(read(text) == want, "\(text)")
            #expect(parsed(text).methodNote == note, "\(text)")
        }
        for (header, rows) in [
            ("쿠키 반죽", "박력분 200g\n버터 60g\n설탕 90g\n계란 50g"),
            ("Cookie dough", "Cake flour 200g\nButter 60g\nSugar 90g\nEgg 50g"),
            ("커스터드 크림", "우유 300g\n노른자 60g\n설탕 60g\n박력분 25g"),
            ("Crème pâtissière", "250 g de lait\n50 g de sucre\n20 g de farine"),
            ("Streusel", "100g flour\n80g butter\n80g sugar"),
            ("Piping paste", "75g flour\n75g water"),
            ("Tiger paste", "100g rice flour\n100g water\n5g yeast\n10g sugar\n5g salt"),
            ("Sauce", "400g tomatoes\n5g salt"),
        ] {
            #expect(read("Buns\n\(LIST)\n\n\(header)\n\(rows)") == dough(500, 350, 10, 100), "\(header)")
        }
        // 반죽에 섞는 부재료는 기타 재료다
        #expect(read("본반죽\n\(KO)\n\n충전물\n호두 100g\n크랜베리 50g").extras == ["호두 100", "크랜베리 50"])
    }

    @Test("메모 줄 — 다음번·지난번·조건을 단 줄은 통째로 재료가 아니고, 재료의 양 뒤의 나눠 넣기·대체품·따옴표·온도는 양을 지우지 않는다")
    func remarkLinesAndNotes() {
        for tail in [
            "다음엔 르방 120g, 물 360g으로 해보기",
            "Next bake: try 12g salt and 110g starter",
            "다음 번에는 소금 12g",
            "Last time I used 400g water and it was too slack",
            "La dernière fois : 380 g d'eau, trop collant",
            "If using whole wheat, increase water by 25g",
            "Si vous utilisez de la T80, ajoutez 25 g d'eau",
            "swap 50g of the flour for rye",
            "You can substitute 100g of the bread flour with whole wheat",
            "Pointage à 24 à 25°C",
        ] {
            #expect(read("\(LIST)\n\(tail)") == dough(500, 350, 10, 100), "\(tail)")
        }
        for (text, want) in [
            ("물 350g, 3번에 분할해서 넣기\n강력분 500g\n소금 10g\n르방 100g", dough(500, 350, 10, 100)),
            ("물 350g 2회 분할 투입\n강력분 500g\n소금 10g\n르방 100g", dough(500, 350, 10, 100)),
            ("버터 100g 깍둑썰기 후 4분할\n강력분 500g\n소금 10g", dough(500, 0, 10, 0, extras: ["버터 깍둑썰기 후 분할 100"])),
            ("500g flour\n300g water\n10g salt\nEgg substitute 60g\nButter substitute 100g", dough(500, 300, 10, 0, liquids: 60, extras: ["Butter substitute 100"])),
            ("\"flour 500, water 350, salt 10\"", dough(500, 350, 10, 0)),
            ("eau 350 à 25°C\nfarine 500\nsel 10\nlevain 100", dough(500, 350, 10, 100)),
            ("lait 250 à 30°C\nfarine 500\nsel 10\nlevure 10", dough(500, 0, 10, 0, yeast: 10, liquids: 250)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        #expect(parsed("강력분 500\n물 350 (2분할 투입)\n소금 10\n르방 100").pieces == nil)
        #expect(parsed("\(KO)\n5) 반죽이 2배가 되면 덧가루 넉넉히 뿌리고 4등분").pieces == 4)
        #expect(parsed("Brioche (13\" pan)\n\(LIST)").name == "Brioche")
    }

    @Test("표 — 왼쪽 위 칸을 비운 머리글과 쌍반점으로 가른 표, 르방용이라고 밝힌 밀가루·물, 달걀 이름")
    func tablesTagsEggNames() {
        for (text, want) in [
            ("\tLevain\tDough\tTotal\nFlour\t100\t900\t1000\nWater\t100\t650\t750\nSalt\t\t20\t20\nStarter\t20\t\t20", dough(900, 650, 20, 220)),
            (
                "            Levain   Dough   Total\nFlour       100      900     1000\nWater       100      650     750\nSalt        -        20      20\nStarter     20       -       20",
                dough(900, 650, 20, 220)
            ),
            ("\t르방\t본반죽\t전체\n강력분\t50\t450\t500\n물\t50\t300\t350\n소금\t\t10\t10\n스타터\t10\t\t10", dough(450, 300, 10, 110)),
            ("\tWeight (g)\tBaker's %\nFlour\t500\t100\nWater\t350\t70\nSalt\t10\t2\nLevain\t100\t20", dough(500, 350, 10, 100)),
            (
                "Ingrédient ; Poids ; %\nFarine complète T150 ; 700 g ; 70\nFarine T65 ; 300 g ; 30\nEau ; 780 g ; 78\nLevain ; 250 g ; 25\nSel ; 22 g ; 2,2",
                dough(1000, 780, 22, 250)
            ),
            ("Ingredient;Grams;%\nBread flour;450;90\nSpelt flour;50;10\nWater;380;76\nStarter;90;18\nSalt;10;2", dough(500, 380, 10, 90)),
            // 두 칸짜리 머리글도 무게 열이 있으면 표의 것이다 — 섹션 머리글에 단위를 붙인 줄은 아니다
            (
                "Levain\n49g | Bread flour\n49g | Water\n10g | Starter\n\nMain dough\nWeight | Ingredient\n684g | Bread flour\n500g | Water\n18g | Salt",
                dough(684, 500, 18, 108)
            ),
            (
                "Levain build\tg\nStarter\t20\nFlour\t80\nWater\t80\n\nFinal dough\tg\nBread flour\t800\nWhole wheat\t200\nWater\t740\nLevain\t180\nSalt\t20",
                dough(1000, 740, 20, 180)
            ),
            // 밀가루와 물을 모두 르방용이라고 밝힌 글
            ("Flour (dough) 900g\nFlour (levain) 100g\nWater (dough) 650g\nWater (levain) 100g\nStarter 20g\nSalt 20g", dough(900, 650, 20, 220)),
            ("밀가루 (르방용) 100g\n물 (르방용) 100g\n스타터 20g\n강력분 900g\n물 650g\n소금 20g", dough(900, 650, 20, 220)),
            ("T65 (르방용) 900g\n물 650g\n소금 20g\n르방 200g", dough(900, 650, 20, 200)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        func names(_ text: String) -> [String] { parsed(text).input.liquids.map(\.name) }
        #expect(names("\(LIST)\n1 egg (50g)") == ["egg"])
        #expect(names("\(LIST)\n3 œufs (150 g)") == ["œufs"])
        #expect(names("\(LIST)\n1 egg yolk (18g)") == ["egg yolk"])
        #expect(names("\(LIST)\nœuf : 50 g (1 œuf)") == ["œuf"])
    }

    @Test("먹이를 준다는 동사는 빌드의 재료가 바로 따를 때만 머리글이고, 라벨 없는 조리 문장은 목록보다 큰 양을 적어도 되풀이다")
    func feedVerbAndRestatedSentences() {
        for text in [
            "\(LIST)\n\nFeed your starter the night before.\nMix 500g flour and 350g water, rest 1 hour.\nAdd 100g starter and 10g salt.",
            "Ingredients\n\(LIST)\n\nSchedule\nFeed starter 8 pm\nMix dough 8 am: 500g flour, 350g water\nAdd salt 9 am",
            "\(LIST)\n\nFeed your starter\nMix the dough\nAdd 10g salt and 25g water\nBulk 4 hours",
            "Feed your starter\n\n\(LIST)",
            "500g flour\n350g water\nFeed your starter\n10g salt\n100g starter",
            "\(LIST)\n\nAdd salt and remaining 50g.",
            "\(LIST)\n\nMix starter into 300g of the water, add flour, rest 30 minutes.\nAdd salt and remaining 50g water.\nBulk 3-4 hours.",
        ] {
            #expect(read(text) == dough(500, 350, 10, 100), "\(text)")
            #expect(parsed(text).input.levain.hydration == 1, "\(text)")
        }
        #expect(
            read("Sourdough\n\nFeed starter\n20g starter\n50g flour\n50g water\n\nDough\n500g flour\n350g water\n10g salt")
                == dough(500, 350, 10, 120))
        #expect(read("Feed starter: 20g starter, 50g flour, 50g water\n500g flour\n350g water\n10g salt") == dough(500, 350, 10, 120))
    }

    @Test("붙여넣기에서 바뀐 공백(NBSP류)은 보통 공백으로 읽는다 — 천 단위를 가른 자리만 그대로다")
    func nonBreakingSpaces() {
        func nb(_ text: String) -> String {
            text.replacingOccurrences(
                of: #"(?<=[0-9]) (?=(?:g|kg|l|°C)(?![a-z]))"#, with: "\u{00A0}", options: .regularExpression)
        }
        for (text, want) in [
            ("Farine (1 kg pour 2 pains)\nEau 700 g\nSel 20 g\nLevain 200 g", dough(1000, 700, 20, 200)),
            ("Farine 500 g\nEau 350 g\nSel (10 g, à ajouter quand la pâte est lisse)\nLevain 100 g", dough(500, 350, 10, 100)),
            ("Farine 500 g\nEau (350 g, tiède 30 °C)\nSel 10 g\nLevain 100 g", dough(500, 350, 10, 100)),
            ("Bretzels\n500 g de farine\n300 g d'eau\n10 g de sel\n5 g de levure\n1 l d'eau + 30 g de bicarbonate", dough(500, 300, 10, 0, yeast: 5)),
            ("Pain au levain\n500 g\nfarine\n350 g\neau\n10 g\nsel\n100 g\nlevain", dough(500, 350, 10, 100)),
            ("farine T65 500 g\neau 350 g\nsel 10 g\nlevain 100 g\nPointage 2 h 30 à 24 °C", dough(500, 350, 10, 100)),
        ] {
            #expect(nb(text) != text, "\(text)")
            #expect(read(nb(text)) == want, "\(text)")
            #expect(read(nb(text).replacingOccurrences(of: "\u{00A0}", with: "\u{202F}")) == want, "\(text)")
        }
        #expect(read("5\u{00A0}eggs\u{00A0}(250\u{00A0}g)").liquids == 250)
        #expect(parsed("Pain\u{00A0}de\u{00A0}campagne\n500\u{00A0}g de farine\n350\u{00A0}g d'eau").name == "Pain de campagne")
        #expect(read("Farine : 1\u{00A0}000\u{00A0}g\nEau : 680\u{00A0}g\nSel : 20\u{00A0}g") == dough(1000, 680, 20, 0))
        #expect(read("Farine : 1\u{202F}000 g\nEau : 680 g") == dough(1000, 680, 0, 0))
    }

    @Test("새 규칙도 글자 수에 비례하는 시간에 읽는다")
    func newRulesLinear() {
        let slow = slowInputs([
            "Water 700g \(String(repeating: "+ 50g after autolyse ", count: 4000))",
            "Levain build\nstarter 10g\n\(String(repeating: "Morning\nflour 10g\nwater 10g\n", count: 4000))Final dough\nflour 500g\nwater 300g\nsalt 10g\n",
            fill("| 강력분 | 500g | 100% ", 80000),
            fill("강력분 450 / 호밀 50 / 물 360 / ", 80000),
            fill("강력분 300g에 물 210g을 ", 80000),
            fill("Farine ; 700 g ; 70 ; ", 80000),
            fill("강력분 500 물 350 르방 100 소금 10 ", 80000),
            "\(fill("강력분 300, 우유 200, 설탕 30, 소금 5, ", 80000)) 넣고 반죽해요",
            fill("Mix 500 g flour with 350 g water. Then add 100 g levain and 10 g salt. ", 80000),
            fill("7g instant yeast or 21g fresh yeast, ", 80000),
            String(repeating: "Feed starter 20g + 40g flour + 40g water\n", count: 5000),
            "\(LIST)\n\(String(repeating: "Mix 500g flour and 350g water with 10g salt today\n", count: 3000))",
            String(repeating: "9:00 add 10g salt and 25g water\n", count: 3000),
            "\(String(repeating: "Levain\n20g starter\n50g flour\n50g water\n\n", count: 600))900g flour\n20g salt\n",
            "\(String(repeating: "(", count: 40000))1g",
            "\(String(repeating: "(", count: 20000))1g\(String(repeating: ")", count: 20000))",
        ])
        #expect(slow.isEmpty, "\(slow)")
    }

    @Test("긴 공백 뒤의 끝말·합계·환산, 되풀이한 재료 낱말·고르는 말도 글자 수에 비례하는 시간에 읽는다")
    func longBlankRunsLinear() {
        let blanks = String(repeating: " ", count: 80000)
        let slow = slowInputs([
            // 끝말(폴딩·접기) — 공백 뒤 자리마다 공백을 다시 훑던 꼴
            "Add salt\(blanks)x 10 폴딩 y",
            "또는\(blanks)x 10 또는 ",
            // 재료 낱말마다 줄 끝까지 수를 찾던 꼴
            "room temp 1 \(String(repeating: "water ", count: 25000))",
            // 양만 적힌 줄·환산 메모·덧셈의 합계 — 수 뒤의 공백을 단위·꼬리 기호와 나누는 자리마다 되짚던 꼴
            "00 \(blanks)x 10 00 ",
            "1,000 \(blanks)x 10 1,000 ",
            "1 cup = 240\(blanks)x",
            "a 300 + b 200 = 500\(blanks)x",
            // 고르는 말 — 늘어나는 앞 조각의 수를 조각마다 다시 읽던 꼴
            String(repeating: "또는 ", count: 30000),
        ])
        #expect(slow.isEmpty, "\(slow)")
    }

    @Test("반죽 밖 섹션 뒤의 만드는 법 머리글에서 멈춘다 — 노트에 섹션과 만드는 법 사이의 빈 줄이 남는다")
    func asideEndsAtMethodHeader() {
        for (text, want, note) in [
            (
                "포카치아\n\(KO)\n\n토핑\n올리브오일 30g\n로즈마리 약간\n\n만드는 법\n1. 모두 섞어 20분 쉰다\n2. 올리브오일 30g을 두르고 굽는다",
                dough(500, 350, 10, 100),
                "토핑\n올리브오일 30g\n로즈마리 약간\n\n만드는 법\n1. 모두 섞어 20분 쉰다\n2. 올리브오일 30g을 두르고 굽는다"
            ),
            (
                "[사워도우 포카치아]\n\n✔️ 재료\n\(KO)\n\n✔️ 토핑\n방울토마토, 로즈마리, 올리브오일\n\n✔️ 과정\n- 재료 전부 섞고 30분 휴지\n- 230도 25분",
                dough(500, 350, 10, 100),
                "✔️ 토핑\n방울토마토, 로즈마리, 올리브오일\n\n✔️ 과정\n- 재료 전부 섞고 30분 휴지\n- 230도 25분"
            ),
            (
                "Focaccia\n\(LIST)\n\nToppings\nOlive oil 30g\nFlaky salt\n\nMethod\nMix, rest, bake.",
                dough(500, 350, 10, 100),
                "Toppings\nOlive oil 30g\nFlaky salt\n\nMethod\nMix, rest, bake."
            ),
            // 빈 줄 없이 이어 써도 만드는 법 머리글에서 끝난다
            (
                "Bagels\n\(LIST)\n\nWater bath\n2 liters water\n1 tbsp honey\nMethod\nBoil 1 minute each side, then bake.",
                dough(500, 350, 10, 100),
                "Water bath\n2 liters water\n1 tbsp honey\n\nMethod\nBoil 1 minute each side, then bake."
            ),
            (
                "Pain\n\(FR)\n\nGlaçage\n100 g de sucre glace\n20 g de lait\n\nPréparation\nMélanger, pétrir, cuire.",
                dough(500, 350, 10, 100),
                "Glaçage\n100 g de sucre glace\n20 g de lait\n\nPréparation\nMélanger, pétrir, cuire."
            ),
            // 만드는 법이 없으면 섹션의 줄만 노트다
            ("Focaccia\n\(LIST)\n\nToppings\nOlive oil 30g\nFlaky salt", dough(500, 350, 10, 100), "Toppings\nOlive oil 30g\nFlaky salt"),
            ("포카치아\n\(KO)\n\n토핑\n올리브오일 30g\n로즈마리 약간", dough(500, 350, 10, 100), "토핑\n올리브오일 30g\n로즈마리 약간"),
            // 재료를 둘 이상 읽기 전의 만드는 법 머리글은 멈추지 않는다 — 뒤의 반죽을 읽는다
            ("Topping\n30g sesame seeds\n\nMethod\nMix and bake.\n\nDough\n\(LIST)", dough(500, 350, 10, 100), "Topping\n30g sesame seeds\nMethod\nMix and bake."),
        ] {
            #expect(read(text) == want, "\(text)")
            #expect(parsed(text).methodNote == note, "\(text)")
        }
    }
}

@Suite("알려진 퇴행 — 서술어를 붙인 목록·한국어 발효종 머리글·메모 줄의 이름·반죽 밖 섹션 뒤의 만드는 법")
struct KnownRegressionTests {
    let LIST = "500g flour\n350g water\n10g salt\n100g starter"
    let KO = "강력분 500g\n물 350g\n소금 10g\n르방 100g"

    @Test("줄마다 서술어를 붙인 목록은 줄마다 읽는다 — 양만 적은 줄이 글에 없을 때 첫 묶음만, 이름은 양 앞까지")
    func politeRowLists() {
        let polite = "강력분 300g 넣어주세요\n우유 200g 넣어주세요\n설탕 30g 넣어주세요\n소금 5g 넣어주세요\n이스트 4g 넣어주세요\n버터 30g 넣어주세요"
        for (text, want) in [
            (polite, dough(300, 0, 5, 0, yeast: 4, liquids: 200, extras: ["설탕 30", "버터 30"])),
            ("모닝빵\n\n\(polite)", dough(300, 0, 5, 0, yeast: 4, liquids: 200, extras: ["설탕 30", "버터 30"])),
            (
                "우유 200g을 데워요\n설탕 30g을 넣어요\n버터 50g을 녹여요\n강력분 300g을 넣어요\n소금 5g을 넣어요",
                dough(300, 0, 5, 0, liquids: 200, extras: ["설탕 30", "버터 50"])
            ),
            // 목록 뒤의 같은 꼴 묶음은 목록을 따라가는 단계다
            (
                "\(polite)\n\n버터 30g은 실온에 두세요\n우유 200g을 데워요\n설탕 20g을 넣어요",
                dough(300, 0, 5, 0, yeast: 4, liquids: 200, extras: ["설탕 30", "버터 30"])
            ),
            // 양만 적은 재료 줄이 있는 글의 서술문 묶음은 목록이 아니다
            ("\(KO)\n\n소금 10g은 나중에 넣어 주세요\n버터 20g을 넣어 주세요\n건포도 50g을 넣어 주세요", dough(500, 350, 10, 100)),
            // 목록 끝의 조건 절은 뗀다 — 목록 꼴이 아닌 맺음말의 수는 양이 아니다
            ("Flour 500\nWater 350\nSalt 10\nHoney 20, if you like it sweeter!", dough(500, 350, 10, 0, extras: ["Honey 20"])),
            ("\(LIST)\nI did 4 folds at 30, 60 and 90 minutes!", dough(500, 350, 10, 100)),
        ] {
            #expect(read(text) == want, "\(text)")
        }
        #expect(parsed(polite).input.flours.map(\.name) == ["강력분"])
        #expect(parsed("500 g de farine\n350 g d'eau, si la farine est forte\n10 g de sel").input.water == 350)
    }

    @Test("한국어 발효종 머리글 — 꾸밈 기호·번호를 붙인 비가·중종·스펀지·사전 반죽도 영어 머리글처럼 발효종 섹션이다")
    func koreanPrefermentHeaders() {
        func biga(_ header: String) -> String {
            "치아바타 (비가법)\n\n\(header)\n강력분 300g\n물 180g\n이스트 1g\n\n[본반죽]\n강력분 200g\n물 220g\n소금 10g\n이스트 2g\n올리브오일 20g\n비가 전량"
        }
        for header in ["[비가]", "<비가>", "*비가*", "① 비가", "비가 재료", "[비가 반죽]", "[중종반죽]", "[스펀지반죽]", "[사전 반죽]", "[폴리쉬]", "1. 풀리시", "Biga"] {
            #expect(read(biga(header)) == dough(200, 220, 10, 480, yeast: 3, extras: ["올리브오일 20"]), "\(header)")
        }
        #expect(abs(parsed(biga("[비가]")).input.levain.hydration - 0.6) < 1e-9)
        // 반죽 머리글이 없어도 — 발효종 묶음 뒤에 빈 줄을 두고 제 밀가루와 소금이 든 묶음
        #expect(read("치아바타\n\n[비가]\n강력분 300g\n물 180g\n이스트 1g\n\n강력분 200g\n물 220g\n소금 10g\n이스트 2g") == dough(200, 220, 10, 480, yeast: 3))
        // 재료 줄의 붙여 쓴 이름은 발효종이다
        #expect(read("강력분 500g\n물 350g\n소금 10g\n비가 반죽 300g\n이스트 2g") == dough(500, 350, 10, 300, yeast: 2))
        #expect(read("강력분 500g\n물 350g\n소금 10g\n중종반죽 300g\n이스트 2g") == dough(500, 350, 10, 300, yeast: 2))
        // 낱말이 든 제목·문장은 머리글이 아니다
        for (text, name) in [
            ("[비가 오는 날 식빵]\n강력분 500g\n물 350g\n소금 10g\n이스트 5g", "비가 오는 날 식빵"),
            ("비가 오는 날의 치아바타\n강력분 500g\n물 350g\n소금 10g\n이스트 5g", "비가 오는 날의 치아바타"),
            ("[중종반죽 식빵]\n강력분 500g\n물 350g\n소금 10g\n이스트 5g", "중종반죽 식빵"),
            ("[비가]\n강력분 500g\n물 350g\n소금 10g\n이스트 5g", "비가"),
        ] {
            #expect(read(text) == dough(500, 350, 10, 0, yeast: 5), "\(text)")
            #expect(parsed(text).name == name, "\(text)")
        }
    }

    @Test("메모·지시 줄의 서술어는 재료 이름이 아니고, 베이커스 % 를 괄호에 단 제목은 이름이다")
    func remarkNamesAndBakersTitles() {
        let pct = parsed("바게트 (베이커스 퍼센트)\n밀가루 100%\n물 70%\n소금 2%\n르방 20%\n\n※ 밀가루 1kg 기준으로 계산하세요")
        #expect(pct.name == "바게트 (베이커스 퍼센트)")
        #expect(pct.input.flours.map { "\($0.name) \(jsNumberText($0.grams))" } == ["밀가루 1000"])
        #expect(pct.input.water == 700 && pct.input.salt == 20 && pct.input.levain.grams == 200)
        for (title, name) in [
            ("Baguette (baker's percentages)", "Baguette (baker's percentages)"),
            ("캉파뉴 (베이커스 %)", "캉파뉴 (베이커스 %)"),
            ("바게트 (비율)", "바게트 (비율)"),
        ] {
            #expect(parsed("\(title)\n\(KO)").name == name, "\(title)")
        }
        // 베이커스 % 머리글·표 머리글은 그대로 이름이 아니다
        #expect(parsed("Baker's %\n\(KO)").name == nil)
        #expect(parsed("(베이커스 퍼센트)\n\(KO)").name == nil)
        // 양 앞이 라벨이거나 양 뒤가 재료 이름이면 양 앞만 이름으로 삼지 않는다
        #expect(
            parsed("Recipe: 500g KA bread flour, 365g water, 100g starter, 11g salt. Autolyse 30 min, 3 coil folds.").input.flours[0].name
                .contains("KA bread flour"))
        #expect(parsed("2. 강력분 500g을 넣고 섞어요").input.flours.map(\.name) == ["강력분"])
    }

    @Test("재료를 읽기 전의 반죽 밖 섹션 뒤 만드는 법은 메모 묶음이다 — 뒤의 반죽을 읽고, 본반죽 섹션이 거르는 줄에서는 멈추지 않는다")
    func earlyMethodInAside() {
        for (text, want, note) in [
            ("Topping\n30g sesame seeds\n\nMethod\nMix and bake.\n\nDough\n\(LIST)", dough(500, 350, 10, 100), "Topping\n30g sesame seeds\nMethod\nMix and bake."),
            ("토핑\n참깨 30g\n\n만드는 법\n섞어서 굽는다.\n\n본반죽\n\(KO)", dough(500, 350, 10, 100), "토핑\n참깨 30g\n만드는 법\n섞어서 굽는다."),
            // 반죽 머리글이 없어도 뒤의 재료를 읽는다
            ("Topping\n30g sesame seeds\n\nMethod\nMix and bake.\n\n\(LIST)", dough(500, 350, 10, 100), "Topping\n30g sesame seeds\nMethod"),
            // 서술문("…같습니다")은 본반죽 섹션에서처럼 만드는 법 머리글이 아니다
            (
                "Rolls\n\(LIST)\n\nTopping\n30g sesame seeds\n\n만드는 방법은 아래와 같습니다\n1. 섞기\n2. 굽기", dough(500, 350, 10, 100),
                "Topping\n30g sesame seeds\n만드는 방법은 아래와 같습니다\n1. 섞기\n2. 굽기"
            ),
            ("Rolls\n\(LIST)\n\nTopping\n30g sesame seeds\n\nMethod\n1. Mix\n2. Bake", dough(500, 350, 10, 100), "Topping\n30g sesame seeds\n\nMethod\n1. Mix\n2. Bake"),
        ] {
            #expect(read(text) == want, "\(text)")
            #expect(parsed(text).methodNote == note, "\(text)")
        }
    }

    @Test("서술어 목록·조건 절·발효종 머리글·괄호 메모 제목 규칙도 글자 수에 비례하는 시간에 읽는다")
    func knownRegressionRulesLinear() {
        let blanks = String(repeating: " ", count: 80000)
        let slow = slowInputs([
            String(repeating: "강력분 300g 넣어주세요\n우유 200g을 데워요\n", count: 4000),
            String(repeating: "강력분 300g 넣어주세요\n우유 200g을 데워요\n설탕 30g을 넣어요\n\n", count: 3000),
            String(repeating: "Honey 20, if you like it sweeter! ", count: 2400),
            // 비가 뒤의 공백과 꾸밈 기호 — 공백 자리마다 줄 끝까지 다시 훑던 꼴
            "비가\(blanks)x",
            "[비가\(String(repeating: "]", count: 80000))x",
            "①\(blanks)x",
            "：\(blanks)20g 넣어요",
            "바게트 (\(String(repeating: "베이커스 퍼센트 ", count: 8000)))\n강력분 500g",
            "\(String(repeating: "Topping\n30g sesame seeds\n\nMethod\nMix and bake.\n\n", count: 1500))Dough\n500g flour\n350g water",
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}

// MARK: - 웹 재검토 묶음의 brief

/// 웹 `String(Math.round(v * 100) / 100)` — 소수 둘째 자리까지 (반올림은 웹 Math.round와 같이 .5에서 올린다)
func jsRound2(_ v: Double) -> String {
    let x = v * 100
    let f = x.rounded(.down)
    return jsNumberText((x - f >= 0.5 ? f + 1 : f) / 100)
}

/// 웹 재검토 묶음의 brief — 밀가루/물(바시나주 포함)/소금/르방 + 있을 때만: b 바시나주, h 밝힌 르방 수분율(%), y 이스트(i 인스턴트),
/// l 액체, x 기타 재료 합, p 분할 개수, "이름"
func briefParts(_ text: String) -> [String] {
    let r = parsed(text)
    let i = r.input
    func sum(_ xs: [Double]) -> Double { xs.reduce(0, +) }
    return [
        "\(jsRound2(sum(i.flours.map(\.grams))))/\(jsRound2(i.water + i.bassinage))/\(jsRound2(i.salt))/\(jsRound2(i.levain.grams))",
        i.bassinage != 0 && !i.bassinage.isNaN ? "b\(jsRound2(i.bassinage))" : "",
        r.levainHydrationExplicit ? "h\(jsRound2(i.levain.hydration * 100))" : "",
        i.yeast.grams != 0 && !i.yeast.grams.isNaN ? "y\(jsRound2(i.yeast.grams))\(i.yeast.type == .instant ? "i" : "")" : "",
        i.liquids.isEmpty ? "" : "l\(jsRound2(sum(i.liquids.map(\.grams))))",
        i.extras.isEmpty ? "" : "x\(jsRound2(sum(i.extras.map(\.grams))))",
        r.pieces.map { "p\(jsNumberText($0))" } ?? "",
        r.name.map { "\"\($0)\"" } ?? "",
    ].filter { !$0.isEmpty }
}

func briefRead(_ text: String) -> String { briefParts(text).joined(separator: " ") }

/// 이름 정리 묶음의 brief — 끝에 밀가루 이름들 ("| 강력분, 통밀")
func briefNamed(_ text: String) -> String {
    (briefParts(text) + ["| " + parsed(text).input.flours.map(\.name).joined(separator: ", ")]).joined(separator: " ")
}

// MARK: - 웹 recipeParser.test.ts의 재검토 2·3·4차, 봉인 묶음 채점 뒤, 이름 정리 묶음 — 벡터는 웹과 같다
// (웹 테스트의 벡터·제목을 그대로 옮겼다 — 한쪽을 바꾸면 함께 바꿀 것. brief는 웹 묶음의 brief와 같은 요약이다)

@Suite("재검토 2차 — 이어진 메모 줄·첫 줄의 재료·빌드의 증거·% 배합·표·공정의 수")
struct ReviewTwoTests {
    func brief(_ text: String) -> String { briefRead(text) }

    @Test("메모·서술어가 붙은 재료 줄이 이어져도 목록의 줄이다 — 양만 적은 줄 사이에 끼었거나, 뒤따르는 같은 꼴의 줄이 목록에 없는 재료를 적었을 때")
    func review001() {
        let cases: [(String, String)] = [
            ("Bread flour 400g\nWhole wheat flour 100g - freshly milled is best!\nRye flour 50g - dark rye works too!\nWater 350g\nSalt 10g\nStarter 100g", "550/350/10/100"),
            ("캉파뉴\n\n재료\n강력분 400g\n통밀가루 100g 넣었어요\n호밀가루 50g도 넣었어요\n물 375g\n소금 11g\n르방 110g\n\n만드는 법\n1. 섞는다", "550/375/11/110 \"캉파뉴\""),
            ("Pain de campagne\n\nFarine T65 400 g\nFarine T110 100 g, c'est mieux fraîchement moulue !\nFarine de seigle 50 g, la T130 marche aussi !\nEau 375 g\nSel 11 g\nLevain 110 g", "550/375/11/110 \"Pain de campagne\""),
            ("강력분 450g\n통밀 50g 넣었어요\n물 350g 넣었어요\n소금 10g\n르방 100g", "500/350/10/100"),
            ("강력분 450g\n물 350g 넣었어요\n통밀 50g 넣었어요\n소금 10g\n르방 100g", "500/350/10/100"),
            ("강력분 400g\n통밀가루 100g 섞어서 사용\n물 350g 미지근하게\n소금 10g\n르방 100g", "500/350/10/100"),
            ("Bread flour 450g\nWhole wheat flour 50g, I added it!\nWater 350g, I added it!\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("강력분 400g\n물 300g\n물 50g 더 넣었어요\n소금 10g 넣었어요\n르방 100g", "400/350/10/100"),
            ("강력분 450g\n통밀 50g 넣었어요\n물 350g 넣었어요\n소금 10g 넣었어요\n르방 100g 넣었어요", "500/350/10/100"),
            ("강력분 450g\n통밀 50g 넣었어요\n우유 100g 넣었어요\n물 250g\n소금 10g\n르방 100g", "500/250/10/100 l100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n\n1. 르방 100g을 물에 풀어요\n2. 소금 10g을 넣고 섞어요", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nMix the flour with 325g of the water. Add the salt with the remaining 25g of water.", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("단위 없이 적은 목록의 줄도 서로를 증거로 삼는다 — 서술어·느낌표가 붙은 줄, 목록의 첫 줄과 끝 줄")
    func review002() {
        let cases: [(String, String)] = [
            ("강력분 300\n우유 200 넣었어요\n설탕 30\n소금 5\n이스트 3", "300/0/5/0 y3 l200 x30"),
            ("강력분 300\n우유 200\n설탕 30\n소금 5\n이스트 3 넣었어요", "300/0/5/0 y3 l200 x30"),
            ("강력분 300\n우유 200\n설탕 30\n소금 5\n이스트 3\n버터 30 넣었어요", "300/0/5/0 y3 l200 x60"),
            ("강력분 300\n우유 200\n설탕 30\n소금 5\n이스트 3\n계란 50 넣어요", "300/0/5/0 y3 l250 x30"),
            ("강력분 500\n물 350\n소금 10\n르방 100\n설탕 30 넣었어요", "500/350/10/100 x30"),
            ("강력분 500\n물 350\n소금 10\n르방 100\n꿀 20 넣어요", "500/350/10/100 x20"),
            ("Flour 500\nWater 350\nSalt 10\nStarter 100\nWalnuts 80!", "500/350/10/100 x80"),
            ("Flour 500\nWater 350\nSalt 10\nStarter 100\nWalnuts 80?", "500/350/10/100 x80"),
            ("버터 50!\n강력분 500\n물 350\n소금 10\n르방 100", "500/350/10/100 x50"),
            ("Farine 500\nEau 350\nSel 10\nLevain 100\nNoix 80 !", "500/350/10/100 x80"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nWalnuts 80?", "500/350/10/100 x80"),
            ("우유 200\n설탕 30 넣었어요\n소금 5\n강력분 300", "300/0/5/0 l200 x30"),
            ("Flour 500\nWater 350\nSalt 10\nStarter 100\n\nBest loaf so far 10!", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("글의 첫 줄이어도 재료 줄의 괄호 속 무게는 그 재료의 양이다 — 틀의 크기를 적은 제목은 그대로 제목")
    func review003() {
        let cases: [(String, String)] = [
            ("Butter (150g, cut into 1cm cubes)\nBread flour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x150"),
            ("Flour (500g, sifted through a 1mm sieve)\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("Water (350g, in a 20cm bowl)\nFlour 500g\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("Whole wheat flour (100g, 1mm sieve)\nBread flour 400g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("버터 (150g, 1cm 깍둑썰기)\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100 x150"),
            ("Beurre (150 g, en dés de 1 cm)\nFarine T65 500 g\nEau 350 g\nSel 10 g\nLevain 100 g", "500/350/10/100 x150"),
            ("Butter (150g - 1cm cubes)\nBread flour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x150"),
            ("- Butter (60g, 1cm cubes)\n- Milk 200g\n- Flour 300g\n- Salt 5g\n- Yeast 3g", "300/0/5/0 y3 l200 x60"),
            ("Dark chocolate (120g, chopped into 1 cm chunks)\nBread flour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x120"),
            ("Butter (2 sticks, 226g, 1/2\" cubes)\nBread flour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x226"),
            ("Brioche (tin 20cm, 600g)\n\nFlour 300g\nMilk 100g\nSalt 5g\nYeast 5g", "300/0/5/0 y5 l100 \"Brioche\""),
            ("Brioche (tin 20cm, 600g)\nFlour 300g\nMilk 100g\nSalt 5g\nYeast 5g", "300/0/5/0 y5 l100 \"Brioche\""),
            ("포카치아 (30x20 팬)\n강력분 500g\n물 400g\n소금 10g", "500/400/10/0 \"포카치아\""),
            ("식빵 (16cm 원형 틀 / 2개)\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 p2 \"식빵\""),
            ("Butter (150g, cubed)\nBread flour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x150"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("빌드 안의 'Mix with:'는 다음 먹이로 이어지는 말이고, 문장을 나눈 조각은 머리글이 아니다")
    func review004() {
        let cases: [(String, String)] = [
            ("Levain build\n20g ripe starter\nMix together with:\n100g bread flour\n100g water\n\nFinal dough\n900g flour\n650g water\n20g salt\nAll of the levain", "900/650/20/220"),
            ("Levain\n20g starter\nMix with:\n100g flour\n100g water\n\nDough\n900g flour\n650g water\n20g salt", "900/650/20/220"),
            ("Levain\n20g starter\nMixed with\n100g flour\n100g water\n\nFinal dough\n900g flour\n650g water\n20g salt", "900/650/20/220"),
            ("Levain build\n20g starter\nMix with 100g flour and 100g water\n\nDough\n900g flour\n650g water\n20g salt", "900/650/20/220"),
            ("Levain\n20g starter\n50g flour\n50g water\nDough mix\n400g flour\n300g water\n8g salt", "400/300/8/120"),
            ("Levain build\n20g starter\n50g flour\n50g water\n\nMix\n400g flour\n300g water\n8g salt", "400/300/8/120"),
            ("Levain build\n20g starter\nAdd 100g flour and 100g water\n\nDough\n900g flour\n650g water\n20g salt", "900/650/20/220"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("남겨 두라는 문장의 양은 목록에 적힌 양의 일부다")
    func review005() {
        let cases: [(String, String)] = [
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nHold back 25g of the water for the salt.", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nKeep 30g of water aside to dissolve the salt.", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nSave 25 g of the water for adding the salt later.", "500/350/10/100"),
            ("Farine 500 g\nEau 350 g\nSel 10 g\nLevain 100 g\n\nGarder 25 g d'eau pour le sel.", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n\nReserve 50g of the water for later.", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nHold back 25g water", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nWithhold 25g water until after autolyse.", "500/350/10/100"),
            ("Reserved raisin water 50g\nFlour 500g\nWater 300g\nSalt 10g\nStarter 100g", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("익히거나 불린 카무트 알곡·플레이크는 밀가루가 아니다")
    func review006() {
        let cases: [(String, String)] = [
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n삶은 카무트 80g", "500/350/10/100 x80"),
            ("불린 카무트 50g\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100 x50"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n카무트 쌀 80g (불려서)", "500/350/10/100 x80"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n카무트 플레이크 40g", "500/350/10/100 x40"),
            ("강력분 400g\n카무트 100g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("강력분 400g\n카무트 가루 100g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("강력분 400g\n통카무트가루 100g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("강력분 400g\n카무트밀 100g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("때를 앞세운 비가 머리글과 '비가종'도 발효종 머리글이다")
    func review007() {
        let cases: [(String, String)] = [
            ("전날 비가 만들기\n강력분 200g\n물 100g\n이스트 1g\n\n본반죽\n비가 전량\n강력분 300g\n물 250g\n소금 10g\n이스트 2g", "300/250/10/300 y3"),
            ("비가종\n강력분 200g\n물 100g\n이스트 1g\n\n본반죽\n강력분 300g\n물 250g\n소금 10g\n이스트 2g", "300/250/10/300 y3"),
            ("전날 풀리시 만들기\n강력분 200g\n물 200g\n이스트 1g\n\n본반죽\n강력분 300g\n물 150g\n소금 10g\n이스트 2g", "300/150/10/400 y3"),
            ("어제 비가 와서 반죽이 질었어요\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("양 없는 르방 낱말 뒤의 '100% water 100g'은 그 르방의 수분율과 양이다")
    func review008() {
        let cases: [(String, String)] = [
            ("flour 500g, water 350g, salt 10g, starter with 100% water 100g", "500/350/10/100 h100"),
            ("Farine 500 g, eau 350 g, sel 10 g, levain liquide avec 100 % d'eau 100 g", "500/350/10/100 h100"),
            ("flour 500g, water 350g, salt 10g, 100g starter with 100% water", "500/350/10/100"),
            ("500g flour with 70% water, 2% salt, 20% starter", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("줄마다 갈린 이름과 양 — 양 뒤의 %·%뿐인 줄·번호 붙은 이름 줄")
    func review009() {
        let cases: [(String, String)] = [
            ("Flour\n500g (100%)\nWater\n350g (70%)\nSalt\n10g (2%)\nStarter\n100g (20%)", "500/350/10/100"),
            ("Flour\n500 g\n100%\nWater\n350 g\n70%\nSalt\n10 g\n2%\nStarter\n100 g\n20%", "500/350/10/100"),
            ("1. Flour\n500g\n2. Water\n350g\n3. Salt\n10g\n4. Starter\n100g", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("첫 줄의 '이름 N개'는 제목이라는 증거가 있을 때만 분량이다 — 빈 줄, 빵 낱말, '개분'")
    func review010() {
        let cases: [(String, String)] = [
            ("사과 2개\n강력분 300g\n물 180g\n소금 5g\n이스트 4g", "300/180/5/0 y4"),
            ("바나나 3개\n강력분 300g\n설탕 80g\n소금 3g\n버터 100g", "300/0/3/0 x180"),
            ("당근 1개\n강력분 300g\n물 180g\n소금 5g", "300/180/5/0"),
            ("아보카도 2개\n강력분 300g\n물 180g\n소금 5g", "300/180/5/0"),
            ("호두 10개\n강력분 300g\n물 180g\n소금 5g\n르방 60g", "300/180/5/60"),
            ("레몬 1개\n\n강력분 300g\n물 180g\n소금 5g", "300/180/5/0 p1 \"레몬\""),
            ("모닝빵 12개\n강력분 300g\n물 180g\n소금 5g\n이스트 4g", "300/180/5/0 y4 p12 \"모닝빵\""),
            ("버터 2덩이\n강력분 300g\n우유 200g\n소금 5g", "300/0/5/0 l200"),
            ("바나나 3개\n강력분 300g\n우유 100g\n소금 4g\n이스트 4g", "300/0/4/0 y4 l100"),
            ("피자 도우 4장\n강력분 500g\n물 325g\n소금 10g", "500/325/10/0 p4 \"피자 도우\""),
            ("베이글 6개\n\n강력분 400g\n물 220g\n소금 8g", "400/220/8/0 p6 \"베이글\""),
            ("소금빵 8개\n강력분 300g\n물 180g\n소금 5g", "300/180/5/0 p8 \"소금빵\""),
            ("캄파뉴 2덩이\n강력분 900g\n물 650g\n소금 18g\n르방 180g", "900/650/18/180 p2 \"캄파뉴\""),
            ("버터롤 12개분\n강력분 300g, 설탕 36g, 소금 5g, 생이스트 9g, 계란 30g, 우유 165g, 버터 45g\n40g씩 분할 → 둥글리기 → 벤치 15분 → 성형 → 2차 40분 → 190도 10분", "300/0/5/0 y9 l195 x81 p12 \"버터롤\""),
            ("모닝빵 16개분\n\n강력분 500g\n설탕 60g\n소금 8g", "500/0/8/0 x60 p16 \"모닝빵\""),
            ("베이글 8개분\n강력분 400g\n물 220g\n소금 8g", "400/220/8/0 p8 \"베이글\""),
            ("베이글 (8개분)\n강력분 400g\n물 220g\n소금 8g", "400/220/8/0 p8 \"베이글\""),
            ("Challah (2 braided loaves)\n600g bread flour\n180g water\n12g salt", "600/180/12/0 p2 \"Challah\""),
            ("Milk bread (2 pullman loaves)\n600g bread flour\n400g milk\n12g salt", "600/0/12/0 l400 p2 \"Milk bread\""),
            ("Rolls (12 soft dinner rolls)\n500g flour\n300g milk\n10g salt", "500/0/10/0 l300 p12 \"Rolls\""),
            ("식빵틀 1개분\n강력분 300g\n우유 200g\n소금 5g", "300/0/5/0 l200 p1"),
            ("계란 2개분\n강력분 300g\n우유 200g\n소금 5g", "300/0/5/0 l200"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("이름 뒤에 날짜를 적은 첫 줄은 제목이다")
    func review011() {
        let cases: [(String, String)] = [
            ("깜빠뉴 12/14\n강력 450\n호밀 50\n물 375\n르방 100\n소금 10\n- 벌크 5시간 (24도)\n- 냉장 14시간\n- 다음엔 물 390으로", "500/375/10/100 \"깜빠뉴\""),
            ("Sourdough 3/7\n400g bread flour\n100g whole wheat\n350g water\n10g salt\n100g starter", "500/350/10/100 \"Sourdough\""),
            ("사워도우 3/7\n강력분 400g\n물 300g\n소금 8g", "400/300/8/0 \"사워도우\""),
            ("Country loaf 12/14\nflour 450\nwater 320\nsalt 9\nstarter 90", "450/320/9/90 \"Country loaf\""),
            ("Butter 1/2\nflour 450\nwater 320\nsalt 9", "450/320/9/0 x0.5"),
            ("Milk 3/4 cup\nflour 450g\nsalt 9g", "450/0/9/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("괄호 속 메모 끝의 ':('는 괄호를 열지 않는다")
    func review012() {
        let cases: [(String, String)] = [
            ("Flour 500g\nWater 350g (I only had 340g :( )\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("500g flour, 350g water (I used 340g :( ), 10g salt, 100g starter", "500/350/10/100"),
            ("Flour 500g\nWater 350g (I used 340g) :)\nSalt 10g", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("리터로 적은 물은 그램으로 적은 물과 더해 밀가루보다 많을 때만 데치는 물이다")
    func review013() {
        let cases: [(String, String)] = [
            ("Levain: 100g flour, 100g water, 20g starter\nDough: 1.5kg flour, 1 litre water, 30g salt", "1500/1000/30/220"),
            ("Tangzhong\n25g flour\n125g water\n\nDough\n1 kg bread flour\n0.5 l water\n20g salt\n10g yeast", "1025/625/20/0 y10 \"Tangzhong\""),
            ("탕종\n강력분 30g\n물 150g\n\n본반죽\n강력분 1kg\n물 0.6L\n소금 18g\n이스트 10g", "1030/750/18/0 y10 \"탕종\""),
            ("Levain\n50 g de farine\n50 g d'eau\n10 g de levain chef\n\nPâte\n1 kg de farine T65\n0,65 l d'eau\n20 g de sel", "1000/650/20/110"),
            ("Poolish\nFarine 200 g\nEau 200 g\nLevure 1 g\n\nPétrissage\nFarine 800 g\nEau 0,5 l\nSel 20 g\nLevure 5 g", "800/500/20/400 y6"),
            ("1.5kg flour\n1 litre water\n30g salt\n15g yeast\n50g water (to dissolve the yeast)", "1500/1050/30/0 y15"),
            ("Flour 2kg\nWater 1.2L (plus 100g water for the salt)\nSalt 40g", "2000/1200/40/0"),
            ("Poolish : 500 g de farine, 500 g d'eau, 2 g de levure\nPâte : 1,5 kg de farine, 1 l d'eau, 40 g de sel, 10 g de levure", "1500/1000/40/1000 y12"),
            ("500 g de farine\n300 g d'eau\n10 g de sel\n5 g de levure\n\n1 l d'eau + 30 g de bicarbonate", "500/300/10/0 y5"),
            ("강력분 400g\n물 280g\n소금 8g\n이스트 3g\n\n물 2L (데치기용)\n꿀 1큰술", "400/280/8/0 y3"),
            ("Flour 500g\nWater 300g\nSalt 10g\nYeast 5g\nBoiling: 2 l water, 20g baking soda", "500/300/10/0 y5"),
            ("강력분 400g\n물 220g\n설탕 16g\n소금 8g\n이스트 3g\n\n데치는 물\n물 1L\n꿀 1큰술", "400/220/8/0 y3 x16"),
            ("Bagels\n500g bread flour\n290g water\n10g salt\n4g yeast\n2 litres water\n1 tbsp barley malt syrup", "500/290/10/0 y4 \"Bagels\""),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("그 글의 밀가루가 그 줄뿐이면 밀가루·물의 양이 같아도 먹이가 아니라 반죽이다")
    func review014() {
        let cases: [(String, String)] = [
            ("Rye bread\n500g rye flour, 500g water, 100g starter\nSalt 12g\nCaraway 5g", "500/500/12/100 x5 \"Rye bread\""),
            ("500g whole rye flour, 500g warm water, 100g rye starter\n10g salt", "500/500/10/100"),
            ("호밀가루 400g, 물 400g, 르방 80g\n소금 8g, 캐러웨이 4g", "400/400/8/80 x4"),
            ("Farine de seigle 500 g, eau 500 g, levain 100 g\nSel 10 g", "500/500/10/100"),
            ("Ciabatta: 400g flour, 400g water, 80g starter\nOlive oil 20g\nSalt 8g", "400/400/8/80 x20"),
            ("100% hydration focaccia\n500g flour, 500g water, 100g starter\n12g salt\n30g olive oil", "500/500/12/100 x30 \"100% hydration focaccia\""),
            ("Flour 500g | Water 500g | Starter 100g\nSalt 10g", "500/500/10/100"),
            ("강력분 500 물 500 르방 100\n소금 10", "500/500/10/100"),
            ("30g starter, 150g rye flour, 150g water\n350g bread flour, 200g water, 10g salt", "350/200/10/330"),
            ("Feed starter 20g + 40g flour + 40g water\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/100"),
            ("21:00 starter 20g + flour 40g + water 40g\n08:00 flour 500g, water 350g, salt 10g", "500/350/10/100"),
            ("The night before, mix 15g starter with 45g flour and 45g water.\nNext morning: 450g flour, 300g water, 9g salt.", "450/300/9/105"),
            ("Sourdough schedule\nFriday night: starter 20, flour 50, water 50\nBake day: flour 500, water 350, salt 10, levain 100", "500/350/10/100 \"Sourdough schedule\""),
            ("20g starter, 50g flour, 50g water", "50/50/0/20"),
            ("500g flour, 500g water, 100g starter", "500/500/0/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("'La recette :' 아래가 재료 줄이면 재료 머리글이고, 조리 문장이면 만드는 법이다")
    func review015() {
        let cases: [(String, String)] = [
            ("Pain au levain\nLevain : 50 g de farine, 50 g d'eau, 10 g de chef\n\nLa recette :\n500 g de farine T65\n350 g d'eau\n10 g de sel", "500/350/10/110 \"Pain au levain\""),
            ("Levain : 100 g de farine, 100 g d'eau, 20 g de chef\n\nRecette :\n500 g de farine\n350 g d'eau\n10 g de sel", "500/350/10/220"),
            ("Poolish (la veille) : 100 g de farine, 100 g d'eau, 1 g de levure\n\nLa recette\nFarine 400 g\nEau 250 g\nSel 10 g\nLevure 3 g", "400/250/10/200 y4"),
            ("Levain\n100g flour\n100g water\n20g starter\n\nRecette\n500 g de farine\n350 g d'eau\n10 g de sel", "500/350/10/220"),
            ("Flour 500g\nWater 350g\nSalt 10g\nLevain 100g\n\nNotes\nNext bake try 380g water and 12g salt", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nLevain 100g\n\nTips\n- 20g honey makes it softer\n- 5g diastatic malt helps browning", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nLevain 100g\n\nRéalisation\nMélanger 500 g de farine et 350 g d'eau.", "500/350/10/100"),
            ("Farine 500 g\nEau 350 g\nSel 10 g\nLevain 100 g\n\nRecette\n1. Mélanger la farine et l'eau\n2. Ajouter 10 g de sel", "500/350/10/100"),
            ("Mon pain au levain\n\nIl vous faut :\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel\n\nLa recette :\nDans un saladier, mélangez la farine et 325 g d'eau.\nAjoutez le levain, le sel et les 25 g d'eau restants.", "500/350/10/100 \"Mon pain au levain\""),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("양이 하나뿐인 줄에 재료가 둘 나오면 양이 적힌 절의 재료다")
    func review016() {
        let cases: [(String, String)] = [
            ("D-1 22:00 르방 빌드: 스타터 20g + 밀가루 50g + 물 50g\nD-day 08:00 강력분 500g + 물 350g 오토리즈\n09:00 르방 전량, 소금 10g", "500/350/10/120"),
            ("르방: 스타터 20g, 밀가루 50g, 물 50g\n강력분 500g\n물 350g\n09:00 르방 전량, 소금 10g", "500/350/10/120"),
            ("Levain: 20g starter, 50g flour, 50g water\n500g flour\n350g water\nAll of the levain, 10g salt", "500/350/10/120"),
            ("Levain: 20g starter, 50g flour, 50g water\n500g flour\n350g water\n9am: add levain and 10g salt", "500/350/10/120"),
            ("Levain: 20g starter, 50g flour, 50g water\n500g flour\n350g water\n10g salt and the levain", "500/350/10/120"),
            ("Levain : 20 g de chef, 50 g de farine, 50 g d'eau\n500 g de farine\n350 g d'eau\nAjouter le levain et 10 g de sel", "500/350/10/120"),
            ("Day 1\n9pm: feed starter 20g with 50g flour and 50g water\nDay 2\n8am: mix 500g flour, 350g water\n9am: add levain and 10g salt", "500/350/10/120"),
            ("500g flour\n350g water\n100g levain\nAdd the levain and 10g salt after autolyse", "500/350/10/100"),
            ("500g flour\n350g water\nSalted levain 100g\n10g salt", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nLevain 100g\nMix the levain into the water, then the flour. Add salt with 20g water.", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("수분율은 물도 다른 액체도 없을 때만 물의 %다")
    func review017() {
        let cases: [(String, String)] = [
            ("Milk bread\n500g bread flour\n300g milk\n1 egg\n60g sugar\n2 tsp salt\n7g yeast\n50g butter\n\nHydration: 65%\nSalt: 2%", "500/0/0/0 y7 l300 x110 \"Milk bread\""),
            ("식빵\n강력분 300g\n우유 200g\n소금 1작은술\n이스트 4g\n\n수분율 68%\n소금 2%", "300/0/0/0 y4 l200 \"식빵\""),
            ("Flour 500g\nMilk 350g\nSalt 2%\nYeast 1%\nHydration 70%", "500/0/0/0 l350"),
            ("500g bread flour\n300g milk\n1 tsp salt\n7g yeast\n\nHydration: 68%\nSalt: 2%", "500/0/0/0 y7 l300"),
            ("500g flour, 75% hydration, 20% starter, 2% salt", "500/375/10/100"),
            ("500g flour\n1 1/2 cups water\n20% starter\n2% salt\nHydration 75%", "500/0/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("%만 적은 줄의 통계 이름은 재료가 아니고, 수분율·접종량의 다른 이름을 알아본다")
    func review018() {
        let cases: [(String, String)] = [
            ("강력분 500g\n가수율 75%\n소금 2%\n르방 20%", "500/375/10/100"),
            ("강력분 500g, 가수율 75%, 소금 2%, 르방 20%", "500/375/10/100"),
            ("강력분 500g\n수화율 75%\n소금 2%\n르방 20%", "500/375/10/100"),
            ("T65 500 g\nTH 70 %\nSel 2 %\nLevain 20 %", "500/350/10/100"),
            ("Flour 500g\nInoculation 20%\nWater 75%\nSalt 2%", "500/375/10/100"),
            ("밀가루 500g\n물 75%\n소금 2%\n접종량 20%", "500/375/10/100"),
            ("Flour 500g\nWater 75%\nSalt 2%\nSourdough 20%", "500/375/10/100"),
            ("Flour 1000g\nExtraction 85%\nWater 75%\nSalt 2%\nLevain 20%", "1000/750/20/200"),
            ("Flour 500g\nWater 75%\nSalt 2%\nLevain 20%\nAsh 0.55%\nGluten 12%", "500/375/10/100"),
            ("밀가루 500g\n물 75%\n소금 2%\n르방 20%\n손실률 15%", "500/375/10/100"),
            ("500g flour\n1 1/2 cups water\n1 tbsp salt\n\nFermentation 75%\nSalt 2%\nWater 70%", "500/350/10/0"),
            ("Flour 500g\nWater 75%\nSalt 2%\nLevain 20%\nOlive oil 3%\nHoney 2%", "500/375/10/100 x25"),
            ("밀가루 1000g\n물 70%\n소금 2%\n르방 20%\n올리브유 3%\n설탕 5%", "1000/700/20/200 x80"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("%만 적은 르방 줄의 괄호 없는 수분율과, '+'로 이은 바시나주 %")
    func review019() {
        let cases: [(String, String)] = [
            ("500 g bread flour\n75 % water\n2 % salt\n20 % levain at 100 % hydration", "500/375/10/100 h100"),
            ("Flour 500g\nWater 75%\nSalt 2%\nLevain 100% hydration 20%", "500/375/10/100 h100"),
            ("Flour 500g\nWater 75%\nSalt 2%\nStiff levain 20% at 50% hydration", "500/375/10/100 h50"),
            ("밀가루 500g\n물 75%\n소금 2%\n르방 20% 수분율 100%", "500/375/10/100 h100"),
            ("Flour 500g\nWater 75% + 5% bassinage\nSalt 2%\nLevain 20%", "500/400/10/100 b25"),
            ("밀가루 500g\n물 70% + 후가수 5%\n소금 2%\n르방 20%", "500/375/10/100 b25"),
            ("밀가루 500g\n물 75%\n소금 2%\n르방(수분 100%) 20%", "500/375/10/100 h100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("재료 이름 뒤에 쓰임을 덧붙인 줄은 쉼표가 없어도 그 줄만의 메모다")
    func review020() {
        let cases: [(String, String)] = [
            ("Focaccia\n500g flour\n400g water\n10g salt\n5g yeast\nFlaky sea salt to finish\n40g olive oil", "500/400/10/0 y5 x40 \"Focaccia\""),
            ("500g flour\n325g water\n10g salt\n3g yeast\nOlive oil to finish\n20g sugar", "500/325/10/0 y3 x20"),
            ("500g flour\n325g water\n10g salt\n3g yeast\nSesame seeds to garnish\n20g sugar\n30g butter", "500/325/10/0 y3 x50"),
            ("Focaccia\n500g flour\n400g water\n10g salt\n5g yeast\nRosemary to garnish\n40g olive oil", "500/400/10/0 y5 x40 \"Focaccia\""),
            ("Focaccia\n500g flour\n400g water\n10g salt\n5g yeast\n\nTo finish\n20g olive oil\nflaky salt", "500/400/10/0 y5 \"Focaccia\""),
            ("Buns\n500g flour\n300g milk\n10g salt\n5g yeast\n\nTo garnish:\n30g sesame seeds", "500/0/10/0 y5 l300 \"Buns\""),
            ("Focaccia\n500g flour\n400g water\n10g salt\n5g yeast\nFlaky sea salt, to finish\n40g olive oil", "500/400/10/0 y5 x40 \"Focaccia\""),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("고르는 표기에서 버린 쪽에만 적힌 재료 이름은 남긴 쪽에 붙는다")
    func review021() {
        let cases: [(String, String)] = [
            ("500g flour\n350g water\n10g salt\n7g instant or 21g fresh yeast", "500/350/10/0 y7i"),
            ("500g flour\n350g water\n10g salt\n7g dry or 20g fresh yeast", "500/350/10/0 y7i"),
            ("500g flour\n350g water\n10g salt\n10g fresh or 4g dried yeast", "500/350/10/0 y10"),
            ("강력분 500g\n물 350g\n소금 10g\n인스턴트 3g 또는 생이스트 9g", "500/350/10/0 y3i"),
            ("500g flour\n350g water\n10g salt\n7g instant yeast or 21g fresh yeast", "500/350/10/0 y7i"),
            ("500g flour\n350g water\n10g salt\n20g honey or maple syrup", "500/350/10/0 x20"),
            ("500g flour\n350g water\n10g salt\n100g starter or 2g instant yeast", "500/350/10/100"),
            ("500 g de farine\n350 g d'eau\n10 g de sel\n10 g de fraîche ou 4 g de levure sèche", "500/350/10/0 y10"),
            ("500g bread or 500g all-purpose flour\n350g water\n10g salt", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("글의 첫 줄에 놓인 빌드 낱말 머리글은 증거가 있어야 빌드다 — 아니면 제목이다")
    func review022() {
        let cases: [(String, String)] = [
            ("르방 캉파뉴 만들기\n\n강력분 500g\n물 350g\n\n르방 100g\n소금 10g", "500/350/10/100 \"르방 캉파뉴 만들기\""),
            ("르방으로 식빵 만들기\n\n강력분 300g\n우유 200g\n르방 100g\n\n설탕 30g\n소금 6g\n버터 30g", "300/0/6/100 l200 x60 \"르방으로 식빵 만들기\""),
            ("르방 식빵 만들기\n\n강력분 300g\n우유 200g\n르방 100g\n\n설탕 30g\n소금 6g\n버터 30g", "300/0/6/100 l200 x60 \"르방 식빵 만들기\""),
            ("사워도우 스타터로 빵 만들기\n\n밀가루 500g\n물 350g\n스타터 100g\n\n소금 10g\n올리브유 20g", "500/350/10/100 x20 \"사워도우 스타터로 빵 만들기\""),
            ("천연발효종 식빵 만들기\n\n강력분 300g\n물 190g\n발효종 90g\n\n설탕 20g\n소금 6g\n버터 20g", "300/190/6/90 x40 \"천연발효종 식빵 만들기\""),
            ("Refreshed levain loaf\n\n500g flour\n350g water\n100g levain\n\n10g salt", "500/350/10/100 \"Refreshed levain loaf\""),
            ("르방 리프레시 후 굽는 빵\n\n강력분 500g\n물 350g\n르방 100g\n\n소금 10g", "500/350/10/100 \"르방 리프레시 후 굽는 빵\""),
            ("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g", "500/350/10/120"),
            ("르방 만들기\n스타터 20g\n밀가루 50g\n물 50g\n\n강력분 500g\n물 350g\n소금 10g", "500/350/10/120"),
            ("Levain build\n20g starter\n100g flour\n100g water\n\n1000g flour\n700g water\n20g salt", "1000/700/20/220"),
            ("르방 만들기\n\n스타터 20g\n밀가루 50g\n물 50g\n\n강력분 500g\n물 350g\n소금 10g", "500/350/10/120"),
            ("스타터 리프레시\n스타터 20g\n밀가루 50g\n물 50g", "0/0/0/120"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("총 밀가루를 적은 줄이 %만 적은 배합의 기준이 되고, 띄어만 쓴 한 줄 % 배합도 나눈다")
    func review023() {
        let cases: [(String, String)] = [
            ("Total flour: 1000g\nWater: 72%\nSalt: 2%\nLevain: 20%", "1000/720/20/200"),
            ("총 밀가루 1000g\n물 72%\n소금 2%\n르방 20%", "1000/720/20/200"),
            ("Farine totale : 1000 g\nEau : 72 %\nSel : 2 %\nLevain : 20 %", "1000/720/20/200"),
            ("Flour 100%\nWater 75%\nSalt 2%\nLevain 20%\nTotal flour: 500g", "500/375/10/100"),
            ("밀가루 1kg 기준 물 70% 소금 2% 르방 20%", "1000/700/20/200"),
            ("1kg flour 70% water 2% salt 20% levain", "1000/700/20/200"),
            ("Bread flour 900g\nRye 100g\nTotal flour 1000g\nWater 720g\nSalt 20g\nLevain 200g", "1000/720/20/200"),
            ("사워도우 기본 배합 알려드릴게요. 밀가루 500g에 물 75%, 르방 20%, 소금 2% 넣으시면 돼요!", "500/375/10/100"),
            ("밀가루 500g에 물 75%, 르방 20%, 소금 2%", "500/375/10/100"),
            ("밀가루 500g 기준으로 물 75%, 르방 20%, 소금 2% 넣으시면 돼요", "500/375/10/100"),
            ("밀가루 500g에 수분 75%, 르방 20%, 소금 2%로 잡았어요", "500/375/10/100"),
            ("밀가루 500g에 물 75%\n르방 20%\n소금 2%", "500/375/10/100"),
            ("Pain au levain, base 1 kg de farine\nEau : 72 %\nLevain : 25 %\nSel : 2 %", "1000/720/20/250"),
            ("500g of flour plus 75% water, 20% starter, 2% salt", "500/375/10/100"),
            ("밀가루 500g, 물 75%, 르방 20%, 소금 2%", "500/375/10/100"),
            ("Base : 1 kg de farine T65\nEau : 72 %\nLevain : 25 %\nSel : 2 %", "1000/720/20/250"),
            ("I do 800g flour at 72% hydration with 18% levain and 2% salt.", "800/576/16/144"),
            ("밀가루 1kg에 물 700g, 소금 20g, 르방 200g", "1000/700/20/200"),
            ("강력분 1kg에 물 700g 넣고 반죽", "1000/700/0/0"),
            ("강력분 1kg을 넣는다\n물 700g\n소금 20g", "1000/700/20/0"),
            ("밀가루 1kg에 물 70%, 소금 2%, 르방 20%", "1000/700/20/200"),
            ("강력분 500g을 넣고\n물 350g과 소금 10g을 넣어요", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("낱개 단위 줄임말 뒤의 점은 문장의 끝이 아니다")
    func review024() {
        let cases: [(String, String)] = [
            ("500g flour\n350g water\n10g salt\n1 pkg. yeast (7g)", "500/350/10/0 y7"),
            ("500 g de farine\n350 g d'eau\n10 g de sel\n1 sach. de levure 5 g", "500/350/10/0 y5"),
            ("500g flour, 1 pkt. instant yeast 7g, 10g salt, 350g water", "500/350/10/0 y7i"),
            ("500 g de farine\n350 g d'eau\n10 g de sel\n1 c. à s. de miel (20 g)\n1 sach. de levure (5 g)", "500/350/10/0 y5 x20"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("구분 열이 있는 표 — 첫 칸을 비운 행은 열을 맞추고, 구분 칸은 묶음의 머리글이다. 양 낱말 머리글의 표")
    func review025() {
        let cases: [(String, String)] = [
            ("구분\t재료\t비율\t중량\n본반죽\t강력분\t90\t900\n\t호밀\t10\t100\n\t물\t70\t700\n\t르방\t20\t200\n\t소금\t2.2\t22", "1000/700/22/200"),
            ("Stage\tIngredient\t%\tGrams\nDough\tBread flour\t90\t900\n\tRye\t10\t100\n\tWater\t70\t700\n\tLevain\t20\t200\n\tSalt\t2.2\t22", "1000/700/22/200"),
            ("구분\t재료\t비율\t중량\n르방\t강력분\t10\t100\n\t물\t10\t100\n\t스타터\t2\t20\n본반죽\t강력분\t90\t900\n\t호밀\t10\t100\n\t물\t70\t700\n\t르방\t20\t200\n\t소금\t2.2\t22", "1000/700/22/200"),
            ("재료\t비율\t중량\n강력분\t90\t900\n호밀\t10\t100\n물\t70\t700\n르방\t20\t200\n소금\t2.2\t22", "1000/700/22/200"),
            ("\t구분\t재료\t비율\t중량\n\t본반죽\t강력분\t90\t900\n\t\t호밀\t10\t100\n\t\t물\t70\t700", "1000/700/0/0"),
            ("| Ingredient | Grams | % |\n|---|---|---|\n| Flour | 500 | 100 |\n| Water | 350 | 70 |\n| Salt | 10 | 2 |", "500/350/10/0"),
            ("| Ingredient | Amount | % |\n|---|---|---|\n| Bread flour | 425 g | 85 |\n| Spelt flour | 75 g | 15 |\n| Water | 365 g | 73 |\n| Levain | 100 g | 20 |\n| Salt | 10 g | 2 |", "500/365/10/100"),
            ("Ingredient | Amount | %\nBread flour | 425 g | 85\nSpelt flour | 75 g | 15\nWater | 365 g | 73\nLevain | 100 g | 20\nSalt | 10 g | 2", "500/365/10/100"),
            ("| Ingredient | Grams | Baker's % |\n|---|---|---|\n| Bread flour | 425 | 85% |\n| Water | 365 | 73% |\n| Salt | 10 | 2% |", "425/365/10/0"),
            ("| Ingredient | Amount |\n|---|---|\n| Bread flour | 425 g |\n| Water | 365 g |\n| Salt | 10 g |", "425/365/10/0"),
            ("| 재료 | 양 |\n|---|---|\n| 강력분 | 425g |\n| 물 | 365g |\n| 소금 | 10g |", "425/365/10/0"),
            ("| 재료 | 양 | 비율 |\n|---|---|---|\n| 강력분 | 500g | 100 |\n| 물 | 365g | 73 |\n| 소금 | 10g | 2 |", "500/365/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("밀가루 등급 뒤의 and·et·with·avec도 구분자다")
    func review026() {
        let cases: [(String, String)] = [
            ("Dans un saladier, mélanger 400 g de farine T80 avec 300 g d'eau.\nAjouter 80 g de levain et 8 g de sel.", "400/300/8/80"),
            ("mélanger 400 g de farine T80 avec 300 g d'eau", "400/300/0/0"),
            ("Mix 400g of tipo 00 with 300g water\n80g starter\n8g salt", "400/300/8/80"),
            ("13h00 : autolyse — 500 g de farine T65 et 340 g d'eau\n14h00 : 100 g de levain et 10 g de sel", "500/340/10/100"),
            ("Mélanger 500 g de farine T65 et 340 g d'eau, laisser reposer 1 h.", "500/340/0/0"),
            ("1. Mélanger 500 g de farine T65 et 350 g d'eau.", "500/350/0/0"),
            ("오토리즈 — 강력분 500g과 물 340g", "500/340/0/0"),
            ("mélanger 400 g de farine avec 300 g d'eau", "400/300/0/0"),
            ("Farine T65 500 g\nEau 350 g\nSel 10 g", "500/350/10/0"),
            ("500g flour and 350g water and 10g salt", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("나눈다는 말 바로 앞의 무게는 덩이 무게이고, N등분도 나누는 줄이다")
    func review027() {
        let cases: [(String, String)] = [
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n\n1차 발효 4시간 → 450g 분할 → 성형", "500/350/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n450g 분할", "500/350/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n벤치타임 20분, 450g 분할, 성형", "500/350/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n1차 발효 후 450g 분할", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nBulk 4h / 450g divide / shape", "500/350/10/100"),
            ("강력분 1000g\n물 700g\n소금 20g\n르방 200g\n반죽 온도 28도 / 플로어타임 30분 / 850g 분할 / 2차 발효 50분 / 240도→210도 50분", "1000/700/20/200"),
            ("강력분 500g\n물 350g, 3번에 분할해서 넣기\n소금 10g\n르방 100g", "500/350/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n버터 100g 깍둑썰기 후 4분할", "500/350/10/100 x100"),
            ("강력분 500g\n물 350g (2분할 투입)\n소금 10g\n르방 100g", "500/350/10/100"),
            ("플레인 베이글 6개\n\n강력분 400g\n물 220g\n설탕 16g\n소금 8g\n이스트 3g\n\n데치는 물\n물 1L\n꿀 1큰술\n\n1. 모든 재료를 넣고 10분 반죽\n2. 6등분 후 성형\n3. 발효 30분\n4. 끓는 물에 앞뒤 30초씩 데치기\n5. 210도 15분", "400/220/8/0 y3 x16 p6 \"플레인 베이글\""),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n1차 발효 60분, 3등분해서 성형, 2차 발효 50분, 170도 30분", "500/350/10/100 p3"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n3등분 후 성형", "500/350/10/100 p3"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n2등분해서 둥글리기", "500/350/10/100 p2"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n2개로 분할 후 성형", "500/350/10/100 p2"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("지난 일로 적은 공정의 수와 틀의 크기는 양이 아니다")
    func review028() {
        let cases: [(String, String)] = [
            ("500g bread flour\n350g water\n10g salt\n100g starter\nmixed around 6pm, 4 folds, shaped at 10 and into the fridge. baked this morning at 450 for 40 min total", "500/350/10/100"),
            ("500g bread flour\n350g water\n10g salt\n100g starter\nBulk 5h. Shaped into 2. Baked at 240.", "500/350/10/100 p2"),
            ("500g bread flour\n350g water\n10g salt\n100g starter\nbaked at 450 for 45 min", "500/350/10/100"),
            ("500g bread flour\n350g water\n10g salt\n100g starter\nBaked at 230 for 40 min", "500/350/10/100"),
            ("500g bread flour\n350g water\n10g salt\n100g starter\nbaked 45 min @ 450", "500/350/10/100"),
            ("500g bread flour\n350g water\n10g salt\n100g starter\nfolded 4 times, shaped at 6pm, baked 475 next morning", "500/350/10/100"),
            ("500g bread flour\n350g water\n10g salt\n100g starter\nMixed at 9, folded 3 times, shaped at 2.", "500/350/10/100"),
            ("500g bread flour\n350g water\n10g salt\n100g starter\nToasted walnuts 80\nMixed seeds 50\nBaked beans 100\nRoasted garlic 30\nRested dough 100", "500/350/10/100 x360"),
            ("Big batch white (6 loaves)\n3 kg strong white flour\n2.1 L water\n600 g leaven\n66 g salt\nBake in 2 lb tins, 5L steam tray on the oven floor", "3000/2100/66/600 p6 \"Big batch white\""),
            ("500g flour\n350g water\n10g salt\nBake in 2 lb tins", "500/350/10/0"),
            ("500g flour\n350g water\n10g salt\nBake in a 2 lb loaf tin for 40 min", "500/350/10/0"),
            ("500g flour\n350g water\n10g salt\nShape and place into two 1 lb loaf pans.", "500/350/10/0"),
            ("1 lb bread flour\n12 oz water\n2 tsp salt", "453.59/340.19/0/0"),
            ("Flour 1 lb 2 oz (510g)\nWater 350g", "510/350/0/0"),
            ("Add 1 lb flour and 12 oz water\nSalt 10g", "453.59/340.19/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("카드의 곁다리 줄 — 영양 정보 머리글, 배수 고르기, 재료 줄 아래의 괄호 메모")
    func review029() {
        let cases: [(String, String)] = [
            ("우유 식빵\n\n분량: 식빵틀 1개 (옥수수 식빵틀)\n준비 시간 20분 · 발효 2시간 · 굽기 35분\n난이도 ★★☆\n\n재료\n강력분 300g\n우유 200g\n설탕 30g\n소금 5g\n인스턴트 드라이이스트 4g\n무염버터 30g\n\n영양정보 (1조각 기준)\n열량 180kcal\n탄수화물 30g\n단백질 6g\n지방 4g\n나트륨 210mg", "300/0/5/0 y4i l200 x60 p1 \"우유 식빵\""),
            ("우유 식빵\n\n재료\n강력분 300g\n우유 200g\n소금 5g\n\n영양정보 (1조각 기준)\n열량 180kcal", "300/0/5/0 l200 \"우유 식빵\""),
            ("버터롤 (12개)\n1배 2배 3배\n\n강력분 300g\n설탕 36g\n소금 5g", "300/0/5/0 x36 p12 \"버터롤\""),
            ("FINAL DOUGH\nBread flour 665 g\nWater 415 g\nSalt 17 g\nLiquid levain 305 g\n(all less 27 g)\nTOTAL 1,502 g", "665/415/17/305 h100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("분량뿐인 첫 줄과 대괄호 머리글은 이름이 아니다")
    func review030() {
        let cases: [(String, String)] = [
            ("Hi Sarah, here's the recipe you asked for!\n\nFor one loaf:\n- bread flour: 475 g\n- dark rye: 25 g\n- water: 350 g (hold back 25 g)\n- starter: 95 g\n- salt: 10 g\n\nLet me know how it goes. If you want two loaves just double everything.\nxx Mum", "500/350/10/95"),
            ("[재료] 종이컵 계량 아님! 저울 필수\n\n강력분 500g\n물 350ml\n소금 10g", "500/350/10/0"),
            ("For two loaves:\n1000g flour\n700g water\n20g salt", "1000/700/20/0"),
            ("Pour un pain :\n500 g de farine\n350 g d'eau\n10 g de sel", "500/350/10/0"),
            ("For a crusty loaf\n500g flour\n350g water\n10g salt", "500/350/10/0 \"For a crusty loaf\""),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("이름·노트 — 메모가 붙은 줄의 이름은 양 앞까지, 쓰임을 덧붙인 줄과 데치는 물은 노트로")
    func review031() {
        func names(_ text: String) -> [String] { parsed(text).input.flours.map(\.name) }
        #expect(names("강력분 400g\n통밀가루 100g 넣었어요\n호밀가루 50g도 넣었어요\n물 375g\n소금 11g\n르방 110g") == ["강력분", "통밀가루", "호밀가루"])
        #expect(names("Bread flour 400g\nWhole wheat flour 100g - freshly milled is best!\nWater 350g\nSalt 10g") == ["Bread flour", "Whole wheat flour"])
        #expect(names("밀가루 1kg에 물 700g, 소금 20g, 르방 200g") == ["밀가루"])
        #expect(names("구분\t재료\t비율\t중량\n본반죽\t강력분\t90\t900\n\t호밀\t10\t100\n\t물\t70\t700") == ["강력분", "호밀"])
        #expect(parsed("Butter (150g, cut into 1cm cubes)\nBread flour 500g\nWater 350g\nSalt 10g").input.extras.map(\.name) == ["Butter"])
        #expect(parsed("Focaccia\n500g flour\n400g water\n10g salt\n5g yeast\nFlaky sea salt to finish\n40g olive oil").methodNote == "Flaky sea salt to finish")
        #expect(parsed("500 g de farine\n300 g d'eau\n10 g de sel\n\n1 l d'eau + 30 g de bicarbonate").methodNote == "1 l d'eau + 30 g de bicarbonate")
        #expect(parsed("Levain: 100g flour, 100g water, 20g starter\nDough: 1.5kg flour, 1 litre water, 30g salt").methodNote == nil)
        // "La recette :" 아래의 조리 문장은 노트다
        #expect(parsed("Farine 500 g\nEau 350 g\nSel 10 g\nLevain 100 g\n\nLa recette :\nMélangez la farine et 325 g d'eau.").methodNote == "La recette :\nMélangez la farine et 325 g d'eau.")
    }

    @Test("이번 규칙들도 글자 수에 비례하는 시간에 읽는다")
    func review032() {
        let slow = slowInputs([
            // 수 뒤의 따옴표와 합계 괄호 — 자리마다 줄 머리부터 다시 훑던 꼴
            fill("13\" pan 9\" tin ", 79500),
            fill("13” pan 9” tin ", 79500),
            fill("flour (total 500g) ", 79800),
            fill("물 (총 350g, 300g 먼저) ", 80000),
            ("강력분 500g\n" + (String(repeating: "통밀 50g 넣었어요\n", count: 4000)) + "소금 10g"),
            ("강력분 500\n" + (String(repeating: "설탕 30 넣었어요\n", count: 4000)) + "소금 10"),
            ("밀가루 500g에 " + (fill("물 75%, 르방 20%, 소금 2%, ", 80000)) + " 넣어요"),
            ("밀가루 1kg 기준 " + (fill("물 70% 소금 2% 르방 20% ", 80000))),
            ("강력분 500g\n물 300g\n" + (fill("물 1L, ", 80000))),
            ("구분\t재료\t비율\t중량\n본반죽\t강력분\t90\t900\n" + (String(repeating: "\t호밀\t10\t100\n", count: 5000))),
            String(repeating: "Flour\n500g (100%)\n", count: 2000),
            ("Flour" + (String(repeating: " ", count: 80000)) + "70%"),
            fill("7g instant or 21g fresh yeast, ", 80000),
            fill("400 g de farine T80 avec 300 g d eau ", 80000),
            ("add levain " + (fill("and the levain ", 80000)) + "and 10g salt"),
            ("Water 350g (" + (fill(":( ", 80000)) + ")"),
            ("강력분 500g\n" + (String(repeating: "(all less 27 g)\n", count: 4000))),
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}

@Suite("재검토 3차 — 한 줄 빌드·수분율·이어 쓴 양·메모 속 낱말·덩이 무게·제목과 분량")
struct ReviewThreeTests {
    // 밀가루/물(바시나주 포함)/소금/르방 + b 바시나주, h 밝힌 르방 수분율 %, y 이스트(i 인스턴트), l 액체 합, x 기타 합, p 분할 개수, "이름"

    func brief(_ text: String) -> String { briefRead(text) }

    @Test("한 줄에 쓴 스펀지·중종 — 우유·설탕이 들어도 빌드이고, 라벨 뒤의 밀가루는 르방의 양이 아니다")
    func review033() {
        let cases: [(String, String)] = [
            ("중종: 강력분 350g, 우유 230g, 이스트 4g\n본반죽: 강력분 150g, 물 100g, 소금 9g, 설탕 30g", "150/100/9/580 y4 x30"),
            ("Sponge: 200g flour, 200g milk, 5g yeast\nDough: 300g flour, 60g sugar, 8g salt, 80g butter", "300/0/8/400 y5 x140"),
            ("Sponge - 200g flour, 200g milk, 5g yeast\nDough - 300g flour, 60g sugar, 8g salt, 80g butter", "300/0/8/400 y5 x140"),
            ("스펀지: 강력분 200g, 우유 200g, 이스트 5g\n본반죽: 강력분 300g, 설탕 60g, 소금 8g, 버터 80g", "300/0/8/400 y5 x140"),
            ("Sponge: 200g flour, 120g milk, 80g water, 5g yeast\nDough: 300g flour, 8g salt, 60g sugar", "300/0/8/400 y5 x60"),
            ("Sponge: 200g flour, 200g water, 5g yeast, 10g honey\nDough: 300g flour, 100g water, 8g salt", "300/100/8/410 y5"),
            ("Sponge (night before): 200g flour, 200g milk, 2g yeast\nDough: all of the sponge, 300g flour, 100g water, 8g salt", "300/100/8/400 y2"),
            ("Sponge: 200g flour, 200g water, 5g yeast\nDough: 300g flour, 100g milk, 8g salt", "300/0/8/400 y5 l100"),
            ("중종\n강력분 350g\n우유 230g\n이스트 4g\n\n본반죽\n강력분 150g\n물 100g\n소금 9g\n설탕 30g", "150/100/9/580 y4 x30"),
            ("Poolish: 100g flour, 100g water, 1g yeast\nDough: 400g flour, 250g water, 10g salt, 20g olive oil", "400/250/10/200 y1 x20"),
            ("Levain: 20g starter, 50g flour, 50g water\nDough: 500g flour, 350g water, 10g salt, 100g levain", "500/350/10/100"),
            ("Starter: 100g, flour 500g, water 350g, salt 10g", "500/350/10/100"),
            ("Levain: 100g flour, 100g water, 20g starter, 5g sugar\nDough: 500g flour, 300g water, 10g salt", "500/300/10/225"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("수분율만 밝힌 배합 — 물이 어디에도 없으면 다른 재료가 그램이어도 물로 읽고, 르방·합계의 수분율은 읽지 않는다")
    func review034() {
        let cases: [(String, String)] = [
            ("500g flour at 75% hydration, 100g starter, 10g salt", "500/375/10/100"),
            ("밀가루 500g, 수분율 75%, 르방 100g, 소금 10g", "500/375/10/100"),
            ("500g flour (75% hydration), 20% starter, 2% salt", "500/375/10/100"),
            ("500g flour at 75% hydration with 100g starter and 10g salt", "500/375/10/100"),
            ("75% hydration sourdough\nFlour 500g\nStarter 100g\nSalt 10g", "500/375/10/100 \"75% hydration sourdough\""),
            ("1000g flour, 78% hydration, 2% salt, 20% levain", "1000/780/20/200"),
            ("Flour 500g\nHydration 75%\nSalt 2%\nStarter 20%", "500/375/10/100"),
            ("Farine 500 g, hydratation 75 %, levain 20 %, sel 2 %", "500/375/10/100"),
            ("500g flour, 75% hydration, 10g salt, 100g starter", "500/375/10/100"),
            ("80% hydration ciabatta\n500g flour\n10g salt\n100g starter", "500/400/10/100 \"80% hydration ciabatta\""),
            ("강력분 500g\n수분율 75%\n소금 10g\n르방 100g", "500/375/10/100"),
            ("T65 1kg\nTaux d'hydratation : 70%\nSel 20g\nLevain 200g", "1000/700/20/200"),
            ("500g flour\n70% hydration\n2% salt", "500/350/10/0"),
            ("Starter\nHydration: 100%\n\nDough\n500g flour\n2% salt\n20% starter", "500/0/10/100 \"Starter\""),
            ("Flour 500g\nSalt 2%\nStarter 20%\nStarter is 100% hydration, dough is 75% hydration", "500/0/10/100"),
            ("Flour 500g\nSalt 2%\nStarter 20%\nFinal hydration (incl. starter) 80%", "500/0/10/100"),
            ("Flour 500g\nSalt 10g\nStarter 100g\nStarter hydration: 100%", "500/0/10/100"),
            ("Flour 500g\nSalt 10g\nLevain: 100% hydration\nLevain 100g", "500/0/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nHydration 75%", "500/350/10/100"),
            ("Flour 500g\nSalt 10g\nStarter 100g\n\nMethod\nMix. This is a 75% hydration dough.", "500/0/10/100"),
            ("Flour 500g\nMilk 300g\nSalt 10g\nYeast 5g\nHydration 60%", "500/0/10/0 y5 l300"),
            ("Flour 500g\nSalt 10g\nStarter 100g (100% hydration)", "500/0/10/100 h100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("기준을 밝힌 말 뒤의 양은 목록의 양을 되풀이한 것이다")
    func review035() {
        let cases: [(String, String)] = [
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n* based on 500g flour, scale as needed", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n(All percentages are based on 500g of flour.)", "500/350/10/100"),
            ("Farine 500 g\nEau 350 g\nSel 10 g\nLevain 100 g\n* pour 500 g de farine", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nNB: quantities are for 500g flour.", "500/350/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n※ 르방은 100g 기준으로 계산했어요", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n* plus 50g rye flour", "550/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n* based on 1000g flour", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("말로 이어 쓴 양 — plus·then·추가로·그리고 뒤의 이름 없는 양은 앞 재료의 것이다")
    func review036() {
        let cases: [(String, String)] = [
            ("Flour 1000g\nWater 700g and another 50g with the salt\nSalt 20g\nLevain 200g", "1000/750/20/200"),
            ("Flour 1000g\nWater 700g, plus 50g with the salt\nSalt 20g\nLevain 200g", "1000/750/20/200"),
            ("Farine 1000 g\nEau 700 g, plus 50 g avec le sel\nSel 20 g\nLevain 200 g", "1000/750/20/200"),
            ("밀가루 1000g\n물 700g 그리고 50g 더\n소금 20g\n르방 200g", "1000/750/20/200"),
            ("밀가루 1000g\n물 700g, 추가로 50g\n소금 20g\n르방 200g", "1000/750/20/200"),
            ("Flour 1000g\nWater 700g, then 50g more after autolyse\nSalt 20g\nLevain 200g", "1000/750/20/200"),
            ("Flour 1000g\nWater 700g plus 50g later\nSalt 20g", "1000/750/20/0"),
            ("Flour 1000g\nWater 700g (plus 50g for the salt)\nSalt 20g", "1000/700/20/0"),
            ("밀가루 1000g\n물 700g + 50g (소금 넣을 때)\n소금 20g", "1000/750/20/0"),
            ("Flour 1000g\nWater 700g + 50g bassinage\nSalt 20g", "1000/750/20/0 b50"),
            ("Flour 300g\nWater 180g plus 20g\nSalt 6g", "300/200/6/0"),
            ("Farine 1000 g\nEau 700 g plus 50 g\nSel 20 g", "1000/750/20/0"),
            ("강력분 1000g\n물 700g 플러스 50g\n소금 20g", "1000/750/20/0"),
            ("1000g flour\n700g water plus 50g to dissolve the salt\n20g salt", "1000/750/20/0"),
            ("1000g flour\n700g water, plus 50g for later\n20g salt\n200g levain", "1000/750/20/200"),
            ("Flour 300g\nWater 180g, plus 20g reserved\nSalt 6g", "300/200/6/0"),
            ("1000g flour\n700g water plus 50g\n20g salt", "1000/750/20/0"),
            ("Flour 1000g\nWater 700g plus 50g after autolyse\nSalt 20g", "1000/750/20/0"),
            ("Flour 500g, water 350g, plus 10g salt", "500/350/10/0"),
            ("Flour 500g\nWater 350g, plus 100g starter\nSalt 10g", "500/350/10/100"),
            ("500g flour plus 50g rye\n350g water\n10g salt", "550/350/10/0"),
            ("Flour 500g\nWater 350g and 10g salt", "500/350/10/0"),
            ("Flour 500g\nWater 350g, then 20g olive oil\nSalt 10g", "500/350/10/0 x20"),
            ("Flour 500g, plus extra for dusting\nWater 350g", "500/350/0/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("르방 머리글에 붙은 만드는 양과 차례 번호는 재료의 양이 아니다")
    func review037() {
        let cases: [(String, String)] = [
            ("Levain (100% hydration) - makes 120g\nStarter 20g\nFlour 50g\nWater 50g\n\nDough\nFlour 500g\nWater 350g\nSalt 10g\nLevain 100g", "500/350/10/100"),
            ("르방 (수분율 100%) 120g 만들기\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n밀가루 500g\n물 350g\n소금 10g", "500/350/10/120"),
            ("Levain 100% hydration\nStarter 20g\nFlour 50g\nWater 50g\n\nDough\nFlour 500g\nWater 350g\nSalt 10g\nLevain 100g", "500/350/10/100"),
            ("Levain build (makes 120g)\nStarter 20g\nFlour 50g\nWater 50g\n\nDough\nFlour 500g\nWater 350g\nSalt 10g\nLevain 100g", "500/350/10/100"),
            ("Levain - makes 120g\nStarter 20g\nFlour 50g\nWater 50g\n\nDough\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/120"),
            ("Levain build 1\n10g starter\n20g flour\n20g water\n\nLevain build 2\n50g levain from build 1\n100g flour\n100g water\n\nFinal dough\n800g flour\n560g water\n18g salt", "800/560/18/250"),
            ("Build 1\n10g starter\n20g flour\n20g water\n\nBuild 2\nall of build 1\n100g flour\n100g water\n\nFinal dough\n800g flour\n560g water\n18g salt\nall of the levain", "800/560/18/250"),
            ("Stage 1 levain\n10g starter\n20g flour\n20g water\n\nStage 2 levain\n50g levain\n100g flour\n100g water\n\nDough\n800g flour\n560g water\n18g salt", "800/560/18/250"),
            ("Levain 1\n10g starter\n20g flour\n20g water\n\nDough\n500g flour\n350g water\n10g salt", "500/350/10/50"),
            ("Part 1\n500g flour\n350g water\n\nPart 2\n100g levain\n10g salt", "500/350/10/100"),
            ("1차 르방\n스타터 10g\n밀가루 20g\n물 20g\n\n2차 르방\n1차 르방 50g\n밀가루 100g\n물 100g\n\n본반죽\n밀가루 800g\n물 560g\n소금 18g", "800/560/18/250"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("괄호 속 메모와 다른 낱말 속의 '물'·water는 그 재료를 물로 만들지 않는다")
    func review038() {
        let cases: [(String, String)] = [
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nRaisins 100g (soaked, water discarded)", "500/350/10/0 y5 x100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n올리브 100g (물기 제거)\n치즈 80g", "500/350/10/100 x180"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n물기 뺀 블랙올리브 80g", "500/350/10/100 x80"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n불린 건포도 100g (물기를 꼭 짜서)", "500/350/10/100 x100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n크랜베리 60g (물에 10분 불림)", "500/350/10/100 x60"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n호두 80g (끓는 물에 데쳐서)", "500/350/10/100 x80"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n삶은 감자 100g (물 버리고 으깬 것)", "500/350/10/100 x100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n바닐라 추출물 5g", "500/350/10/100 x5"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n맥아추출물 3g", "500/350/10/100 x3"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n100g raisins (soaked in warm water, drained)", "500/350/10/100 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n100g cooked potato, mashed (reserve the cooking water)", "500/350/10/100 x100"),
            ("Farine 500 g\nEau 350 g\nSel 10 g\nLevain 100 g\n100 g de raisins secs (trempés dans l'eau tiède puis égouttés)", "500/350/10/100 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n80g olives, drained and patted dry", "500/350/10/100 x80"),
            ("강력분 500g\n소금 10g\n르방 100g\n물 (미지근한) 350g", "500/350/10/100"),
            ("Flour 500g\nSalt 10g\nWarm water (30C) 350g", "500/350/10/0"),
            ("Flour 500g\nSalt 10g\n350g (warm water)", "500/350/10/0"),
            ("강력분 500g\n소금 10g\n찬물 350g\n얼음물 20g", "500/370/10/0"),
            ("강력분 500g\n소금 10g\n끓는 물 100g\n따뜻한 물 250g", "500/350/10/0"),
            ("Flour 500g\nSalt 10g\nLiquid (water or milk) 350g", "500/0/10/0 l350"),
            ("Flour 500g\nSalt 10g\nRaisin soaking water 50g\nWater 300g", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("재료 줄 사이에 낀 공정 낱말 줄은 그 줄만 건너뛴다")
    func review039() {
        let cases: [(String, String)] = [
            ("강력분 500g\n물 350g\n만드는 법은 아래에\n소금 10g\n르방 100g", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nInstructions below\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n과정 사진 참고\n르방 100g", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("문장으로 쓴 재료 줄뿐인 글은 줄 수가 적어도 목록이다")
    func review040() {
        let cases: [(String, String)] = [
            ("우유 200g을 데워요\n버터 30g을 녹여요", "0/0/0/0 l200 x30"),
            ("우유 200g을 데워요\n버터 30g을 녹여요\n설탕 20g을 넣어요", "0/0/0/0 l200 x50"),
            ("강력분 300g 준비해주세요\n물 200g 넣어주세요\n소금 5g 넣어주세요\n이스트 3g 넣어주세요", "300/200/5/0 y3"),
            ("강력분 300g 넣어주세요\n물 200g 넣어주세요\n소금 5g 넣어주세요\n이스트 3g 넣어주세요\n설탕 20g 넣어주세요\n버터 30g 넣어주세요\n180도에서 30분 구워주세요", "300/200/5/0 y3 x50"),
            ("Flour 500g please\nWater 350g please\nSalt 10g please\nHoney 20, if you like it sweeter!", "500/350/10/0 x20"),
            ("오늘은 식빵을 구웠어요\n강력분 300g에 물 200g을 넣어요", "300/200/0/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("나눈 덩이의 무게는 재료가 아니다 — 모양 잡는 동사, 센 덩이에 붙인 무게, 무게 × 개수")
    func review041() {
        let cases: [(String, String)] = [
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\n\nBall up at 250g each and proof 24h.", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nShape into balls of 250g each.", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nPreshape into 250g balls", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nEach loaf about 860g", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\n6 buns at 120g", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\n4 dough balls, 430g each", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nShape 4 baguettes at 350g each", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\n120g x 14개", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\n한 덩이 430g", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\n둥글리기 60g씩", "500/350/10/0 y5"),
            ("4 pizzas de 250 g\nFlour 500g\nWater 350g\nSalt 10g\nYeast 5g\n", "500/350/10/0 y5"),
            ("모닝빵 12개 (개당 45g)\nFlour 500g\nWater 350g\nSalt 10g\nYeast 5g\n", "500/350/10/0 y5"),
            ("12 rolls (45g each)\nFlour 500g\nWater 350g\nSalt 10g\nYeast 5g\n", "500/350/10/0 y5"),
            ("Bagels x 8\nFlour 500g\nWater 350g\nSalt 10g\nYeast 5g\n", "500/350/10/0 y5 p8 \"Bagels\""),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nScale at 430g", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\n개당 120g", "500/350/10/0 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nDivide into 4 pieces of 430g", "500/350/10/0 y5 p4"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nButter 30g each loaf", "500/350/10/0 y5 x30"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nButter, 2 sticks at 113g each", "500/350/10/0 y5 x113"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nRaisins 50g per loaf", "500/350/10/0 y5 x50"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\n버터 10g씩 12개", "500/350/10/0 y5 x10"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("카드의 칸 줄·달과 해는 재료가 아니다")
    func review042() {
        let cases: [(String, String)] = [
            ("Prep 20 min | Cook 45 min | Serves 12\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g\n", "500/350/10/100"),
            ("Préparation 20 min, cuisson 45 min, pour 6 personnes\nFarine 500 g\nEau 350 g\nSel 10 g", "500/350/10/0"),
            ("Recipe from March 2024\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g\n", "500/350/10/100 \"Recipe from\""),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("제목의 개수 — 곱하기로 적은 것, 개수뿐인 첫 줄, 괄호 앞의 'for N loaves'")
    func review043() {
        let cases: [(String, String)] = [
            ("Baguettes x 4\n\nFlour 1000g\nWater 700g\nSalt 20g\nYeast 5g", "1000/700/20/0 y5 p4 \"Baguettes\""),
            ("Baguettes x4\nFlour 1000g\nWater 700g\nSalt 20g", "1000/700/20/0 p4 \"Baguettes\""),
            ("4 baguettes\nFlour 1000g\nWater 700g\nSalt 20g", "1000/700/20/0 p4"),
            ("Country loaf for 2 loaves (900g each)\nFlour 1000g\nWater 700g\nSalt 20g", "1000/700/20/0 p2 \"Country loaf\""),
            ("2 loaves\nFlour 1000g\nWater 700g", "1000/700/0/0 p2"),
            ("Baguettes (3)\nFlour 1000g\nWater 700g", "1000/700/0/0 p3 \"Baguettes\""),
            ("계란 1개\n강력분 300g\n우유 100g\n소금 5g", "300/0/5/0 l100"),
            ("식빵 2개\n\n강력분 600g\n물 400g\n소금 10g\n이스트 6g", "600/400/10/0 y6 p2 \"식빵\""),
            ("바게트 4개\n밀가루 1000g\n물 700g\n소금 20g", "1000/700/20/0 p4 \"바게트\""),
            ("모닝빵 12개\n\n강력분 300g\n우유 200g\n소금 5g", "300/0/5/0 l200 p12 \"모닝빵\""),
            ("호떡 8장\n\n강력분 300g\n물 200g\n소금 3g", "300/200/3/0 p8 \"호떡\""),
            ("바나나 2개\n\n강력분 300g\n\n우유 100g\n\n소금 5g", "300/0/5/0 l100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("분량 낱말로 시작해도 재료를 적은 조각은 재료다 — Make dough: …, Portion out …")
    func review044() {
        let cases: [(String, String)] = [
            ("Make dough: 500g bread flour, 350g water, 10g salt, 100g starter", "500/350/10/100"),
            ("Step 1. Make the dough - 500g flour, 350g water, 10g salt", "500/350/10/0"),
            ("Day 2: make the dough - 500g flour, 350g water, 100g levain, 10g salt", "500/350/10/100"),
            ("Make the levain: 20g starter, 50g flour, 50g water\nMake the dough: 500g flour, 350g water, 10g salt, all of the levain", "500/350/10/120"),
            ("Portion out 500g flour, 350g water, 10g salt and 100g starter.", "500/350/10/100"),
            ("Yield the following: 500g flour, 350g water", "500/350/0/0 \"Yield the following\""),
            ("Make the final dough: 900g flour, 600g water, 20g salt", "900/600/20/0"),
            ("Makes 2 loaves: 1000g flour, 700g water, 20g salt", "1000/700/20/0 p2"),
            ("Makes 100 g levain", "0/0/0/0"),
            ("Serves 8\nFlour 500g\nWater 350g", "500/350/0/0"),
            ("Makes about 900g dough\nFlour 500g\nWater 350g", "500/350/0/0"),
            ("Portions: 12\nFlour 500g", "500/0/0/0"),
            ("Make 8 bagels\nFlour 500g\nWater 300g", "500/300/0/0 p8"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("미터법과 나란히 적은 fl oz·분수 글자는 같은 양의 다른 단위다")
    func review045() {
        let cases: [(String, String)] = [
            ("500g/1lb 2oz strong white bread flour\n10g/¼oz salt\n7g sachet instant yeast\n40ml/1½fl oz olive oil\n300ml/10fl oz water", "500/300/10/0 y7i x40"),
            ("500g/1lb 2oz strong white bread flour, plus extra for dusting\n10g salt\n320ml/11fl oz cool water", "500/320/10/0"),
            ("300ml / 10 fl oz warm water\n500g / 1lb 2oz flour\n10g salt", "500/300/10/0"),
            ("450g/1lb strong white flour\n1 tsp salt\n7g fast-action dried yeast\n300ml/10fl oz warm water", "450/300/0/0 y7"),
            ("500g flour\n300ml/½ pint warm water", "500/300/0/0"),
            ("500g flour\n300ml (10fl oz) warm water", "500/300/0/0"),
            ("강력분 500 / 물 350 / 소금 10", "500/350/10/0"),
            ("500g flour / 350g water / 10g salt", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("틀의 무게는 그 낱말에서 구가 끝날 때만 걷는다 — 통조림 재료의 양은 남긴다")
    func review046() {
        let cases: [(String, String)] = [
            ("500g flour\n200g milk\n8g salt\n7g yeast\n397g tin condensed milk", "500/0/8/0 y7 l597"),
            ("500g flour\n300g water\n8g salt\n1 x 400g tin chopped tomatoes", "500/300/8/0 x400"),
            ("500g flour\n300g water\n200g tin sweetcorn, drained", "500/300/0/0 x200"),
            ("Makes 1 loaf\n500g flour\n300g water\n1 x 397g tin condensed milk", "500/300/0/0 l397 p1"),
            ("500g flour\n300g water\nBake in a 900g loaf tin", "500/300/0/0"),
            ("Bake in a 900g loaf tin\n500g flour\n300g water", "500/300/0/0 \"Bake in\""),
            ("500g flour\n300g water\n8g salt\nScrape into a greased 2lb tin", "500/300/8/0"),
            ("500g flour\n300g water\nBake in two 1 lb loaf pans", "500/300/0/0"),
            ("500g flour\n300g water\n500g banneton", "500/300/0/0"),
            ("500g flour\n300g water\n400g can of chickpeas", "500/300/0/0 x400"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("양이 적힌 머리말 뒤의 쌍점, 이스트·기타 재료가 섞인 % 줄")
    func review047() {
        let cases: [(String, String)] = [
            ("Pour 1 kg de farine : 70 % d'eau, 2 % de sel, 20 % de levain", "1000/700/20/200"),
            ("For 1kg flour: 70% water, 2% salt, 20% levain", "1000/700/20/200"),
            ("Pour 1 kg de farine : 70 % d'eau, 2 % de sel, 1 % de levure", "1000/700/20/0 y10"),
            ("Pour 500 g de farine : 350 g d'eau, 10 g de sel, 100 g de levain", "500/350/10/100"),
            ("For 1kg of flour: 700g water, 20g salt, 200g levain", "1000/700/20/200"),
            ("밀가루 1kg 기준: 물 70%, 소금 2%, 르방 20%", "1000/700/20/200"),
            ("Flour 1kg\nWater 70%, salt 2%, yeast 1%", "1000/700/20/0 y10"),
            ("Flour 500g\nWater 75%, salt 2%, levain 20%, olive oil 3%", "500/375/10/100 x15"),
            ("Flour 500g\nwater 75%, salt 2%, sugar 5%, butter 5%", "500/375/10/0 x50"),
            ("강력분 500g\n물 70%, 소금 2%, 이스트 1%, 설탕 5%", "500/350/10/0 y5 x25"),
            ("Farine 500 g\neau 70 %, sel 2 %, levure 1 %", "500/350/10/0 y5"),
            ("Flour 500g\nWater: 75%; Salt: 2%; Yeast: 0.5%", "500/375/10/0 y2.5"),
            ("Flour 500g\nWater 75%\nSalt 2%\nStarter 20%\nOil 3%", "500/375/10/100 x15"),
            ("Flour 1kg\nWater 70%, salt 2%, levain 20%, yeast 0.1%", "1000/700/20/200 y1"),
            ("Flour 1kg\nWater 70%, salt 2%, levain 20%", "1000/700/20/200"),
            ("Flour 500g, water 75%, salt 2%, yeast 1%", "500/375/10/0 y5"),
            ("Flour 500g\nWater 65% to 70%\nSalt 2%\nLevain 20%", "500/325/10/100"),
            ("Country loaf — 75% hydration, 20% levain, 2% salt\nFlour 500g\nWater 375g\nSalt 10g\nLevain 100g", "500/375/10/100 \"Country loaf — 75% hydration, 20% levain, 2% salt\""),
            ("Flour 500g\nWater 350g\nSalt 10g\nprotein 12%, ash 0.5%, extraction 85%", "500/350/10/0"),
            ("Flour 500g\nrise 50%, humidity 80%, salt 2%", "500/0/0/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("조사·&로 이은 두 재료는 따로 읽는다")
    func review048() {
        let cases: [(String, String)] = [
            ("강력분 300g\n물 200g\n소금 6g과 이스트 3g을 넣어주세요", "300/200/6/0 y3"),
            ("강력분 300g\n물 200g\n소금 6g과 이스트 3g", "300/200/6/0 y3"),
            ("강력분 300g에 물 200g\n소금 6g에 이스트 3g", "300/200/6/0 y3"),
            ("밀가루 300g이랑 물 200g\n소금 6g이랑 이스트 3g", "300/200/6/0 y3"),
            ("강력분 300g\n물 200g\n설탕 30g과 소금 5g을 넣고 섞어요", "300/200/5/0 x30"),
            ("강력분 300g\n물 200g\n버터 30g과 설탕 30g을 넣어요", "300/200/0/0 x60"),
            ("Flour 300g\nWater 200g\nSalt 6g & sugar 20g", "300/200/6/0 x20"),
            ("Flour 300g\nButter 30g & sugar 20g", "300/0/0/0 x50"),
            ("Flour 300g\nWater 200g\nSalt 6g and yeast 3g", "300/200/6/0 y3"),
            ("강력분 300g과 물 200g을 섞어주세요", "300/200/0/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("밀가루 줄이 없으면 총 밀가루 줄이 밀가루다 — 합계 묶음의 것은 아니다")
    func review049() {
        let cases: [(String, String)] = [
            ("밀가루 총 500g (강력 400 + 통밀 100)\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("Total flour: 500g\nWater: 350g\nSalt: 10g\nStarter: 100g", "500/350/10/100"),
            ("총 밀가루 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("Total wheat flour 500g\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("밀가루 총 500g\n물 75%\n소금 2%\n르방 20%", "500/375/10/100"),
            ("총 밀가루 500g\n물 75%\n소금 2%\n르방 20%", "500/375/10/100"),
            ("Total flour: 500g\nWater: 75%\nSalt: 2%\nLevain: 20%", "500/375/10/100"),
            ("Flour 400g\nRye 100g\nTotal flour 500g\nWater 350g\nSalt 10g", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("재료 꼴의 반죽 밖 낱말 아래에 제 액체가 딸려 있으면 그 묶음의 머리글이다")
    func review050() {
        let cases: [(String, String)] = [
            ("강력분 500g\n우유 300g\n소금 10g\n이스트 5g\n시럽\n설탕 50g\n물 50g", "500/0/10/0 y5 l300"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nSyrup\nSugar 100g\nWater 100g", "500/350/10/100"),
            ("Farine 500 g\nLait 300 g\nSel 10 g\nLevure 5 g\nSirop\nSucre 50 g\nEau 50 g", "500/0/10/0 y5 l300"),
            ("Flour 500g\nMilk 300g\nSalt 10g\nYeast 5g\nEgg wash\n1 egg\nMilk 20g", "500/0/10/0 y5 l300"),
            ("Flour 500g\n50g sugar\negg wash\n250g milk\n10g salt\n5g yeast", "500/0/10/0 y5 l250 x50"),
            ("Flour 500g\nMilk 300g\nMaple syrup\nSalt 10g\nYeast 5g", "500/0/10/0 y5 l300"),
            ("강력분 500g\n우유 300g\n소금 10g\n이스트 5g\n\n시럽\n설탕 50g\n물 50g", "500/0/10/0 y5 l300"),
            ("Flour 500g\nWater 300g\nEgg wash\nSalt 10g\nStarter 100g", "500/300/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("목록 뒤의 먹이·곁들임 문장은 배합이 아니다")
    func review051() {
        let cases: [(String, String)] = [
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nFeed the starter with 50g flour and 50g water the night before.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nNote: my starter is 100% hydration, fed with 50g flour and 50g water the night before.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nNote: my starter was fed with 50g flour and 50g water.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nMy starter is fed with 50g flour and 50g water the night before.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nNB: feed the starter with 50g flour and 50g water 8 hours before mixing.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nTip: feed your starter with 50g flour and 50g water the night before.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nThe night before, feed your starter with 50g flour and 50g water.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nI also dust the banneton with 20g rice flour and 20g wheat flour.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nTop with 30g of oats and 20g of seeds before baking.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nMix the starter with 50g flour and 50g water the night before.", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nFeed 20g starter with 50g flour and 50g water the night before.", "500/350/10/100"),
            ("The night before, feed your starter with 50g flour and 50g water.\n\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100"),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nServe with 50g butter and 20g honey.", "500/350/10/100"),
            ("500g bread flour\n350g water\n10g salt\n\nThen add 100g starter and 50g walnuts.", "500/350/10/100 x50"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("괄호 속에 내역으로 적은 바시나주만 바시나주다")
    func review052() {
        let cases: [(String, String)] = [
            ("강력분 500g\n물 380g (오토리즈 350g + 바시나주 30g)\n르방 100g\n소금 10g", "500/380/10/100 b30"),
            ("강력분 500\n물 380 (오토리즈 350 + 바시나주 30)\n르방 100\n소금 10", "500/380/10/100 b30"),
            ("강력분 500g\n물 380g (350g + 바시나주 30g)\n르방 100g", "500/380/0/100 b30"),
            ("Flour 500g\nWater 380g (350g for autolyse + 30g bassinage)\nSalt 10g", "500/380/10/0 b30"),
            ("Farine 500 g\n380 g d'eau (350 g à l'autolyse + 30 g de bassinage)\nSel 10 g", "500/380/10/0 b30"),
            ("Flour 500g\nWater 380g (350g autolyse, 30g with salt)\nSalt 10g", "500/380/10/0"),
            ("Flour 500g\n400 g water, divided (375 g + 25 g)", "500/400/0/0"),
            ("Flour 500g\nwater 750g (700 + 50)", "500/750/0/0"),
            ("물 340g (+ 바시나주 25g)\n강력분 500g", "500/365/0/0 b25"),
            ("물 365g (바시나주 25g 포함)\n강력분 500g", "500/365/0/0 b25"),
            ("Flour 500g (400g bread + 100g rye)\nWater 350g", "500/350/0/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("괄호로 묶은 비가 머리글·번호를 붙인 물·묶음 글자 뒤의 괄호 머리글·소금물")
    func review053() {
        let cases: [(String, String)] = [
            ("비가 치아바타\n\n[비가] 전날 저녁, 16시간\n강력분 200g\n물 100g\n이스트 0.5g\n\n[본반죽]\n강력분 300g\n물 300g\n소금 10g\n이스트 2g\n올리브오일 15g\n비가 전량", "300/300/10/300 y2.5 x15 \"비가 치아바타\""),
            ("비가 치아바타\n\n[비가] 전날 저녁\n강력분 200g\n물 100g\n이스트 0.5g\n\n[본반죽]\n강력분 300g\n물 300g\n소금 10g\n이스트 2g\n비가 전량", "300/300/10/300 y2.5 \"비가 치아바타\""),
            ("비가 와서 오늘은 집에서 빵을 구웠다\n강력분 500g\n물 350g\n소금 10g\n이스트 5g", "500/350/10/0 y5"),
            ("<비가> 전날 밤\n강력분 200g\n물 100g\n이스트 0.5g\n\n<본반죽>\n강력분 300g\n물 300g\n소금 10g", "300/300/10/300 y0.5"),
            ("Bread flour 450 g\nWhole wheat flour 50 g\nWater 1 375 g\nWater 2 25 g\nLevain 100 g\nSalt 10 g", "500/400/10/100"),
            ("강력분 450g\n통밀 50g\n물1 350g\n물2 25g\n르방 100g\n소금 10g", "500/375/10/100"),
            ("Eau 1 350 g\nEau 2 25 g\nFarine T65 500 g\nLevain 100 g\nSel 10 g", "500/375/10/100"),
            ("Farine T65 1 000 g\nEau 700 g\nSel 20 g", "1000/700/20/0"),
            ("Flour 1 000 g\nWater 1 350 g\nWater 2 50 g", "1000/400/0/0"),
            ("모카번\n\nA (반죽)\n강력분 300g\n설탕 40g\n소금 5g\n이스트 5g\n우유 190g\n버터 40g\n\nB (모카 토핑)\n버터 80g\n설탕 70g\n계란 60g\n박력분 80g\n커피 5g", "300/0/5/0 y5 l190 x80 \"모카번\""),
            ("Mocha buns\n\nA (dough)\n300g bread flour\n40g sugar\n5g salt\n5g yeast\n190g milk\n\nB (coffee topping)\n80g butter\n70g sugar\n80g cake flour", "300/0/5/0 y5 l190 x40 \"Mocha buns\""),
            ("Part 1: Dough\n300g bread flour\n200g water\n5g salt\n3g yeast\n\nPart 2: Topping\n80g butter\n70g sugar", "300/200/5/0 y3"),
            ("Step 1 - Dough\n300g bread flour\n200g water\n5g salt\n\nStep 2 - Topping\n80g butter\n70g sugar", "300/200/5/0"),
            ("B. 모카 토핑\n버터 80g\n\nA. 반죽\n강력분 300g\n물 200g\n소금 5g", "300/200/5/0"),
            ("Focaccia\n\n500g 00 flour\n400g water\n10g salt\n5g yeast\n\nBrine: 50g water + 5g salt + 30g olive oil, poured over before baking", "500/400/10/0 y5 \"Focaccia\""),
            ("500g flour\n400g water\n10g salt\n5g yeast\n\nBrine\n50g water\n5g salt\n30g olive oil", "500/400/10/0 y5"),
            ("500g flour\n400g water\n10g salt\n5g yeast\nSalamoia: 50g water, 5g salt, 30g olive oil", "500/400/10/0 y5"),
            ("500g flour\n400g water\n10g salt\n\nGlaze: 50g sugar + 30g water", "500/400/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("한 줄에 다 적은 배합의 머리 라벨은 제목이고, 문장 사이의 분량도 읽는다")
    func review054() {
        let cases: [(String, String)] = [
            ("호두 무화과 깜빠뉴: 강력분 400g, 호밀 50g, 통밀 50g, 물 370g, 르방 120g, 소금 10g, 호두 70g, 건무화과 80g", "500/370/10/120 x150 \"호두 무화과 깜빠뉴\""),
            ("Country loaf: 500g bread flour, 350g water, 100g starter, 10g salt", "500/350/10/100 \"Country loaf\""),
            ("호두 깜빠뉴 - 강력분 400g, 통밀 100g, 물 370g, 르방 120g, 소금 10g, 호두 70g", "500/370/10/120 x70 \"호두 깜빠뉴\""),
            ("Pain de campagne : 500 g de farine, 350 g d'eau, 100 g de levain, 10 g de sel", "500/350/10/100 \"Pain de campagne\""),
            ("Me: 300g bread flour, 210g water, 60g starter, 6g salt", "300/210/6/60"),
            ("준비물: 강력분 500g, 물 350g, 소금 10g", "500/350/10/0"),
            ("Today: 500g flour, 350g water, 10g salt", "500/350/10/0"),
            ("Autolyse: 500g flour, 350g water\nThen: 100g starter, 10g salt", "500/350/10/100"),
            ("Rye flour: 100g, wheat flour 400g, water 350g", "500/350/0/0"),
            ("My Loaf\n\nThis is easy. Makes 1 large loaf.\n\n500g flour\n350g water\n100g starter\n10g salt", "500/350/10/100 p1 \"My Loaf\""),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("이름·노트 — 한 줄 빌드와 머리말 뒤의 재료 이름, 노트로 옮기는 문장")
    func review055() {
        func names(_ text: String) -> [String] { parsed(text).input.flours.map(\.name) }
        #expect(names("Make dough: 500g bread flour, 350g water, 10g salt, 100g starter") == ["bread flour"])
        #expect(names("Sponge - 200g flour, 200g milk, 5g yeast\nDough - 300g flour, 60g sugar, 8g salt, 80g butter") == ["flour"])
        #expect(names("For 1kg flour: 70% water, 2% salt, 20% levain") == ["flour"])
        #expect(names("호두 무화과 깜빠뉴: 강력분 400g, 호밀 50g, 통밀 50g, 물 370g, 르방 120g, 소금 10g") == ["강력분", "호밀", "통밀"])
        #expect(names("밀가루 총 500g (강력 400 + 통밀 100)\n물 350g\n소금 10g\n르방 100g") == ["밀가루"])
        #expect(parsed("500g flour\n300ml/10fl oz water\n40ml/1½fl oz olive oil").input.extras.map(\.name) == ["olive oil"])
        #expect(parsed("500g bread flour\n350g water\n100g starter\n10g salt\n\nTop with 30g of oats and 20g of seeds before baking.").methodNote == "Top with 30g of oats and 20g of seeds before baking.")
        #expect(parsed("강력분 500g\n우유 300g\n소금 10g\n이스트 5g\n시럽\n설탕 50g\n물 50g").methodNote == "시럽\n설탕 50g\n물 50g")
        #expect(parsed("500g flour\n400g water\n10g salt\n5g yeast\n\nBrine\n50g water\n5g salt\n30g olive oil").methodNote == "Brine\n50g water\n5g salt\n30g olive oil")
        // 먹이 문장으로 시작한 글의 그 문장은 이름이 아니다
        #expect(parsed("The night before, feed your starter with 50g flour and 50g water.\n\n500g bread flour\n350g water\n100g starter\n10g salt").name == nil)
    }

    @Test("이번 규칙들도 글자 수에 비례하는 시간에 읽는다")
    func review056() {
        let slow = slowInputs([
            ("Flour 500g\nWater 300g\n" + (String(repeating: "Topping\n", count: 20000))),
            ("Flour 500g\nWater 300g\n" + (String(repeating: "Topping\nsesame seeds\n", count: 10000))),
            ("Water 700g " + (fill("plus 50g later ", 80000))),
            ("Water 700g" + (fill(", then 50g more", 80000))),
            fill("Salt 6g & sugar 20g & ", 80000),
            fill("10g/¼oz salt 40ml/1½fl oz oil ", 80000),
            String(repeating: "Water 1 375 g\nWater 2 25 g\n", count: 2500),
            ("Water" + (String(repeating: " ", count: 80000)) + "1 375 g"),
            ("For 1kg flour: " + (fill("70% water, 2% salt, ", 80000))),
            String(repeating: "Feed the starter with 50g flour and 50g water the night before.\n", count: 4000),
            ("Top " + (fill("the loaf and ", 80000)) + " with 30g oats"),
            ("Levain - makes" + (String(repeating: " ", count: 80000)) + "120g"),
            ("Raisins 100g " + (fill("(soaked, water discarded) ", 80000))),
            String(repeating: "Flour 500g\nMethod\nWater 300g\n", count: 4000),
            ("Flour 500g\nMilk 300g\n" + (String(repeating: "Syrup\nSugar 50g\nWater 50g\n", count: 3000))),
            fill("6 buns at 120g, ", 80000),
            ("Baguettes" + (String(repeating: " ", count: 80000)) + "x 4"),
            ("Makes 2" + (String(repeating: " ", count: 80000)) + "loaves"),
            ("Water 1" + (String(repeating: " ", count: 80000)) + "375 g\nWater 2 25 g"),
            ("Stage 2" + (String(repeating: "\t", count: 80000)) + "levain\n10g starter"),
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}

@Suite("재검토 4차 — 붙여 쓴 물·얹는 단계·소금물·쌍점 내역·르방 라벨·대괄호 머리글·만드는 법 머리글")
struct ReviewFourTests {
    // 밀가루/물(바시나주 포함)/소금/르방 + b 바시나주, h 밝힌 르방 수분율 %, y 이스트(i 인스턴트), l 액체 합, x 기타 합, p 분할 개수, "이름"

    func brief(_ text: String) -> String { briefRead(text) }

    @Test("꾸미는 말에 붙여 쓴 물도 물이다 — 물이 아닌 이름씨의 끝 글자만 아니다")
    func review057() {
        let cases: [(String, String)] = [
            ("강력분 500g\n차가운물 350g\n소금 10g\n이스트 5g", "500/350/10/0 y5"),
            ("강력분 500g\n소금 10g\n이스트 5g\n1차물 300g\n2차물 50g", "500/350/10/0 y5"),
            ("강력분 500g\n물 300g\n추가물 50g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n실온물 350g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n30도물 350g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n오토리즈물 350g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n탕종물 100g\n물 250g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n밀가루물 350g\n소금 10g", "500/350/10/0"),
            ("강력분 500g, 차가운물 350g, 소금 10g, 이스트 5g", "500/350/10/0 y5"),
            ("강력분 250 실온물 170 소금 5 이스트 3", "250/170/5/0 y3"),
            ("강력분 500g\n미온수 350g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n온수 100g\n냉수 250g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n바닐라 추출물 5g", "500/350/10/100 x5"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n해물 믹스 100g", "500/350/10/100 x100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n건어물 30g", "500/350/10/100 x30"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n전분물 20g", "500/350/10/100 x20"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n물기 뺀 올리브 80g", "500/350/10/100 x80"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n꿀물 30g", "500/350/10/100 x30"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n결과물은 2개 나와요", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("얹거나 곁들이라는 단계만 노트로 옮긴다 — 제목·재료 이름의 꾸밈과 반죽에 넣는 소금·물은 아니다")
    func review058() {
        let cases: [(String, String)] = [
            ("Focaccia topped with rosemary: 500g flour, 400g water, 10g salt, 5g yeast", "500/400/10/0 y5 \"Focaccia topped with rosemary\""),
            ("Brush a large bowl with oil. Combine 500g bread flour, 350g water, 100g starter and 10g salt.", "500/350/10/100"),
            ("Dust your work surface with flour. Mix 500g flour with 350g water, 100g levain and 10g salt until shaggy.", "500/350/10/100"),
            ("Pan de cristal - brushed with olive oil - 1000g flour, 1000g water, 20g salt, 3g yeast", "1000/1000/20/0 y3 \"Pan de cristal\""),
            ("Yeast (sprinkle with a pinch of sugar) 7g\nBread flour 500g\nWater 350g\nSalt 10g", "500/350/10/0 y7"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nWalnuts, toasted and coated with honey 100g", "500/350/10/100 x100"),
            ("Country loaf dusted with rice flour, 78% hydration\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Country loaf dusted with rice flour, 78% hydration\""),
            ("500g bread flour\n350g water\n100g starter\n10g salt\nTop up with 20g water if the dough feels dry", "500/370/10/100"),
            ("Flour 500g\nWater 350g\nStarter 100g\nAfter 30 minutes, sprinkle the dough with 10g salt", "500/350/10/100"),
            ("500g bread flour\n375g water\n100g starter\n\nMix flour, water and starter. Rest 30 min.\nSprinkle with 10g salt and 15g water, then squeeze through.", "500/390/10/100"),
            ("500g flour\n350g water\n100g starter\nSprinkle with 10g salt and pinch in", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 5g\nCoat the bowl with oil, then add 100g starter", "500/350/10/100 y5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nTop with 50g grated cheese before baking", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nBrush with 30g melted butter", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nCoat with 80g sesame seeds", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nI also dust the banneton with 20g rice flour", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nServe with 50g butter", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nTopped with 30g oats", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nSesame seeds, to sprinkle with 20g", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("소금물의 소금이 그 글의 하나뿐인 소금이면 반죽의 소금이다")
    func review059() {
        let cases: [(String, String)] = [
            ("강력분 500g\n물 325g\n르방 100g\n소금물: 소금 10g, 물 25g", "500/350/10/100"),
            ("Flour 500g\nWater 325g\nLevain 100g\n\nBrine\n10g salt\n25g water", "500/350/10/100"),
            ("강력분 500g\n오토리즈 물 325g\n소금물 (소금 10g + 물 25g)\n르방 100g", "500/350/10/100"),
            ("강력분 500g\n물 325g\n르방 100g\n\n소금물\n소금 10g\n물 25g", "500/350/10/100"),
            ("Flour 500g\nWater 325g\nLevain 100g\nBrine: 10g salt + 25g water", "500/350/10/100"),
            ("Farine 500 g\nEau 325 g\nLevain 100 g\nSaumure : 10 g de sel + 25 g d'eau", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nYeast 3g\nBrine: 30g water, 3g salt", "500/350/10/0 y3"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("양 뒤의 쌍점 — 내역이면 한 번만 읽고, 괄호마다 적은 양은 저마다의 것이다")
    func review060() {
        let cases: [(String, String)] = [
            ("Flour 500g: 400g bread flour, 100g whole wheat\nWater 350g\nSalt 10g\nLevain 100g", "500/350/10/100"),
            ("밀가루 500g: 강력분 400g, 통밀 100g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("밀가루 500g: 강력분 400g + 통밀 100g\n물 350g\n소금 10g", "500/350/10/0"),
            ("Farine 500 g : 400 g de T65 + 100 g de T80\nEau 350 g\nSel 10 g", "500/350/10/0"),
            ("Flours 500g: 300g bread, 150g whole wheat, 50g rye\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("Bread flour 500g\nWater 350g\nSalt 10g\nPoolish 200g: 100g flour, 100g water, 0.1g yeast", "500/350/10/200 h100"),
            ("Bread flour 500g\nWater 350g\nSalt 10g\nLevain 100g: 50g rye + 50g white", "500/350/10/100"),
            ("Flour 500g\nWater 350g: 325g for autolyse, 25g with the salt\nSalt 10g", "500/350/10/0"),
            ("Flour 500g\nWater 350g\nSalt 10g: 8g in dough, 2g on top", "500/350/10/0"),
            ("강력분 500g\n물 350g: 300g 먼저, 나머지 50g은 나중에\n소금 10g", "500/350/10/0"),
            ("Flour 500g\nMilk 300g: 250g for the dough, 50g for brushing\nSalt 10g", "500/0/10/0 l300"),
            ("Flour (500g): bread flour 400g, whole wheat 100g\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("Flour 500g: 350g water, 10g salt", "500/350/10/0"),
            ("Flour 1kg: 70% water, 2% salt, 1% yeast", "1000/700/20/0 y10"),
            ("Flour 500g: 80% bread, 20% rye\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("Flour: 100% (1000g) – 80% bread flour (800g), 20% whole wheat (200g)\nWater: 76% (760g)\nLevain: 18% (180g)\nSalt: 2.1% (21g)", "1000/760/21/180"),
            ("밀가루: 100% (1000g) – 강력분 80% (800g), 통밀 20% (200g)\n물: 76% (760g)\n르방: 18% (180g)\n소금: 2.1% (21g)", "1000/760/21/180"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("르방 라벨 뒤의 밀가루 이름은 르방을 꾸미고, 대괄호 머리글 뒤에 이어 쓴 재료는 그 섹션의 것이다")
    func review061() {
        let cases: [(String, String)] = [
            ("Bread flour 500g\nWater 350g\nSalt 10g\nLevain: 150g whole wheat", "500/350/10/150"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter - 120 g rye", "500/350/10/120"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter – 100g wholemeal", "500/350/10/100"),
            ("Farine 500g\nEau 350g\nSel 10g\nLevain : 100 g de seigle", "500/350/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방: 통밀 100g", "500/350/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 - 통밀 100g", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStiff starter: 80g at 50% water", "500/350/10/80 h50"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter: 100g mature in milk", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nLevain - rye flour 100g", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nLevain - stiff, 50% water, 100g", "500/350/10/100 h50"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter - fed with 50g flour - 100g", "500/350/10/100"),
            ("Sponge: 200g flour, 200g water, 5g yeast, 8g salt\n300g flour\n100g water", "500/300/8/0 y5"),
            ("[비가] 강력분 200g\n물 100g\n이스트 1g\n[본반죽] 강력분 300g\n물 250g\n소금 10g", "300/250/10/300 y1"),
            ("[비가] 강력분 200g, 물 100g, 이스트 1g\n[본반죽] 강력분 300g, 물 250g, 소금 10g", "300/250/10/300 y1"),
            ("<비가> 강력분 200g, 물 100g, 이스트 1g\n<본반죽> 강력분 300g, 물 250g, 소금 10g, 올리브오일 15g", "300/250/10/300 y1 x15"),
            ("[비가]강력분 200g 물 100g 이스트 1g\n[본반죽]강력분 300g 물 250g 소금 10g", "300/250/10/300 y1"),
            ("풀리쉬 식빵\n[풀리쉬] 강력분 150g, 물 150ml, 이스트 0.5g → 실온 12시간\n[본반죽] 강력분 350g, 우유 200ml, 설탕 30g, 소금 9g, 이스트 3g, 버터 35g, 풀리쉬 전량", "350/0/9/300 y3.5 l200 x65 \"풀리쉬 식빵\""),
            ("[Poolish] 150g flour, 150g water, 0.5g yeast\n[Dough] 350g flour, 200g water, 9g salt, 3g yeast, all of the poolish", "350/200/9/300 y3.5"),
            ("[중종] 강력분 350g, 물 210g, 이스트 4g\n[본반죽] 강력분 150g, 물 100g, 소금 9g", "150/100/9/560 y4"),
            ("[르방] 밀가루 50g, 물 50g, 스타터 10g\n[본반죽] 강력분 500g, 물 350g, 소금 10g", "500/350/10/110"),
            ("[본반죽] 강력분 500g, 물 350g, 소금 10g, 르방 100g", "500/350/10/100"),
            ("[르방] 스타터 20g, 밀가루 50g, 물 50g\n강력분 500g\n물 350g\n소금 10g", "500/350/10/120"),
            ("[탕종] 강력분 30g, 끓는물 150g\n강력분 470g\n물 200g\n소금 10g", "500/350/10/0"),
            ("[비가] 300g\n강력분 300g\n물 250g\n소금 10g", "300/250/10/300 h50"),
            ("[비가] 전날 저녁, 16시간\n강력분 200g\n물 100g\n이스트 1g\n\n[본반죽]\n강력분 300g\n물 250g\n소금 10g", "300/250/10/300 y1"),
            ("[지혜] 강력분 500g\n물 350g\n소금 10g", "500/350/10/0"),
            ("[재료] 종이컵 계량 아님! 저울 필수\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("만드는 법·메모 머리글 아래의 문장은 목록에 더하지 않는다")
    func review062() {
        let cases: [(String, String)] = [
            ("500g bread flour\n375g water\n100g starter\n10g salt\nMethod\n100g starter dissolved in the water\nAdd flour, rest 1 hour\nAdd salt", "500/375/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nDirections\n500g flour goes in first\n350g water next", "500/350/10/100"),
            ("Farine 500g\nEau 350g\nSel 10g\nLevain 100g\nPréparation\n350g eau tiède dans le bol\n100g levain délayé", "500/350/10/100"),
            ("Farine 500g\nEau 350g\nSel 10g\nLevain 100g\nÉtapes\n500g farine + eau, autolyse 1h\nsel 10g ensuite", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nMethod\n20g extra water if the dough is stiff\nmix well", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nMethod:\n25g water (reserved) added with salt", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g starter\nNotes\n50g rye can replace some flour", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g starter\nNotes:\n20g honey makes it softer", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g starter\nTips\n10g more water in winter", "500/350/10/100"),
            ("Farine 500g\nEau 350g\nSel 10g\nLevain 100g\nNotes\n20g de miel en option", "500/350/10/100"),
            ("강력분 500g\n물 350g\n만드는 법은 아래에\n소금 10g\n르방 100g", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nMethod below\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nMethod\nMilk 180g\nEgg 50g\nLevain 100g", "500/350/10/100 l230"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("종 없는 먹이의 증거·재료가 따르지 않는 만들기 양·번호를 붙인 빌드를 가리키는 줄")
    func review063() {
        let cases: [(String, String)] = [
            ("Mélanger le levain avec 300g d'eau et 300g de farine\n200g farine\n10g sel", "500/300/10/0 \"Mélanger le levain\""),
            ("Add starter, 400g flour and 400g water\nSalt 8g\nMore flour 100g", "500/400/8/0 \"Add starter\""),
            ("Combine starter and 350g water and 350g flour\n10g salt\n150g flour", "500/350/10/0 \"Combine starter\""),
            ("Mix levain with 500g flour and 500g water for a 100% hydration dough\nSalt 10g\nFlour 20g for dusting", "500/500/10/0 \"Mix levain\""),
            ("500g bread flour\n350g water\n100g starter\n10g salt\n\nMix the starter with 50g flour and 50g water the night before.", "500/350/10/100"),
            ("Nourrir le levain avec 50g de farine et 50g d'eau\n\n500g farine\n350g eau\n10g sel\n100g levain", "500/350/10/100"),
            ("르방 150g 만들기\n\n본반죽\n강력분 500g\n물 350g\n소금 10g", "500/350/10/150"),
            ("르방 100g 만들기\n강력분 500g\n물 350g\n소금 10g", "500/350/10/100"),
            ("Levain - makes 100g\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/100"),
            ("Levain (makes 100g)\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/100"),
            ("르방 150g 만들기 (전날 밤)\n\n강력분 500g\n물 350g\n소금 10g", "500/350/10/150"),
            ("Levain (makes 120g)\n20g starter\n50g flour\n50g water\n\nDough\n500g flour\n350g water\n10g salt\n100g levain", "500/350/10/100"),
            ("르방 200g 만들기\n스타터 40g\n밀가루 80g\n물 80g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g", "500/350/10/200"),
            ("르방 1\n스타터 20g\n밀가루 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g\n르방 1 전량", "500/350/10/120"),
            ("Levain 1\n20g starter\n50g flour\n50g water\n\nDough\n500g bread flour\n350g water\n10g salt\nall of levain 1", "500/350/10/120"),
            ("Poolish 1\n100g flour\n100g water\n1g yeast\n\nDough\n400g flour\n250g water\n10g salt\npoolish 1 (all)", "400/250/10/200 y1"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 5", "500/350/10/5"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    // 르방 재료 줄 아래의 수분율은 물을 적지 않은 글에서만 쓰인다 — 그 글의 물을 알 길이 그것뿐이라 반죽의 수분율로 읽는다
    // (르방 머리글 바로 아래의 수분율만 르방의 것이다)
    @Test("물을 적지 않은 글의 수분율은 르방 줄 아래에 있어도 반죽의 것이고, 밀가루 등급의 수는 % 범위가 아니다")
    func review064() {
        let cases: [(String, String)] = [
            ("Flour 500g\nSalt 10g\nLevain 100g\nHydration 100%", "500/500/10/100"),
            ("Flour 500g\nSalt 10g\nYeast 3g\nPoolish 200g\nHydration 100%", "500/500/10/200 h100 y3"),
            ("Starter 100g\n100% hydration\nFlour 500g\nSalt 10g", "500/500/10/100"),
            ("Flour 500g\nSalt 10g\nStiff starter 100g\n50% hydration", "500/250/10/100 h50"),
            ("Flour 500g\nSalt 10g\nBiga 150g\nHydration 50%", "500/250/10/150 h50"),
            ("Farine 500g\nSel 10g\nLevain liquide 100g\nHydratation 100%", "500/500/10/100 h100"),
            ("Flour 500g\nSalt 10g\nStarter 100g\nHydration: 100% (starter)", "500/500/10/100"),
            ("Flour 500g\nSalt 10g\nLevain 100g\nFed at 1:5:5, 100% hydration", "500/500/10/100"),
            ("Flour 500g\nSalt 10g\nStarter 100g\nI keep it at 100% hydration", "500/500/10/100"),
            ("강력분 500g\n소금 10g\n르방 100g\n*수분율 100% 기준", "500/500/10/100"),
            ("Flour 500g\nStarter 100g\nHydration 75%\nSalt 10g", "500/375/10/100"),
            ("Flour 500g\nSalt 10g\nStarter 100g\n\nHydration 75%", "500/375/10/100"),
            ("Flour 500g\nHydration 75%\nSalt 2%\nStarter 20%", "500/375/10/100"),
            ("500 g de farine T80 à 70% d'hydratation\n10 g de sel\n100 g de levain", "500/350/10/100"),
            ("Farine T65 à 70 % d'hydratation : 500 g\nSel 10 g\nLevain 100 g", "500/350/10/100"),
            ("Type 00 to 65% hydration\nFlour 1000g\nSalt 25g\nYeast 2g", "1000/650/25/0 y2"),
            ("Flour 500g\nHydration: 70 to 75%\nSalt 10g", "500/350/10/0"),
            ("밀가루 1000g\n물70~75%\n소금 2%", "1000/700/20/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("이름 뒤·양 앞의 괄호는 길어도 이름의 풀이다 — 전치사 뒤·분사 앞의 재료 낱말은 메모다")
    func review065() {
        let cases: [(String, String)] = [
            ("Atta (Indian whole wheat flour) 500g\nWater 350g\nSalt 10g\nLevain 100g", "500/350/10/100"),
            ("Sir Lancelot (high-gluten flour from King Arthur) 500g\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("Tritordeum (farine de blé dur et orge) 500g\nEau 350g\nSel 10g", "500/350/10/0"),
            ("코끼리표 (강력분으로 대체 가능) 500g\n물 350g\n소금 10g", "0/350/10/0 x500"),
            ("Agua (lukewarm water from the tap) 350g\nBread flour 500g\nSalt 10g", "500/350/10/0"),
            ("Sale (fine sea salt from Trapani) 10g\nBread flour 500g\nWater 350g", "500/350/10/0"),
            ("Farina (unbleached flour) 500g\nWater 350g", "500/350/0/0"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nRaisins 100g (soaked in water)", "500/350/10/100 x100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n크랜베리 60g (물에 불림)", "500/350/10/100 x60"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nOlives (drained, in brine with salt) 80g", "500/350/10/100 x80"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nChocolate chips (dust with flour first) 100g", "500/350/10/100 x100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n건포도 (물에 불린 것) 100g", "500/350/10/100 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nSeeds (soaked overnight, water drained) 100g", "500/350/10/100 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nWalnuts (toasted, tossed in flour) 100g", "500/350/10/100 x100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("이어 쓴 양·액량 온스·천 단위·날짜·덩이 무게·알곡·% 줄·총 밀가루·기준·덧말·빵 크기·냉장 온도")
    func review066() {
        let cases: [(String, String)] = [
            ("Bread flour 500g\nWater 350g, then 10 minutes later salt 10g\nLevain 100g", "500/350/10/100"),
            ("Water 350g then after 30 minutes salt 10g\nFlour 500g", "500/350/10/0"),
            ("Flour 500g\nWater 350g, then 2 hours later 10g salt", "500/350/10/0"),
            ("Flour 1000g\nWater 700g, then 50g more with the salt\nSalt 20g", "1000/750/20/0"),
            ("강력분 500g\n설탕 30g 그리고 꿀 10g\n르방 100g", "500/0/0/100 x40"),
            ("16 oz bread flour\n12 fl oz water\n0.3 oz salt\n0.1 oz instant yeast", "453.59/354.88/8.5/0 y2.83i"),
            ("Bread flour 500g\nMilk 8 fl oz\nWater 4 fl oz\nSalt 10g\nYeast 7g", "500/118.29/10/0 y7 l236.59"),
            ("Flour 20 oz\nWater 14 fluid ounces\nSalt 0.4 oz\nStarter 4 oz", "566.99/414.03/11.34/113.4"),
            ("500g strong white flour\n10g salt\n7g fast-action yeast\n300ml/10fl oz water\n40ml/1½fl oz olive oil", "500/300/10/0 y7 x40"),
            ("Bread flour 500g\nWater 12 fl oz (355ml)\nSalt 10g\nYeast 7g", "500/355/10/0 y7"),
            ("Flour 500g\nWater 300g\nSalt 10g\nYeast 5g\n2 pints of boiling water for the tray", "500/300/10/0 y5"),
            ("450g flour\n1 pint milk\n1 tsp salt", "450/0/0/0"),
            ("강력분1 000g\n물 700g\n소금 20g", "1000/700/20/0"),
            ("T65 밀가루1 000g\n물 700g\n소금 20g", "1000/700/20/0"),
            ("강력분 500g\n물1 300g\n물2 50g\n소금 10g", "500/350/10/0"),
            ("Batch 12 loaves\nFlour 6000g\nWater 4200g\nSalt 120g\nLevain 1200g", "6000/4200/120/1200 p12"),
            ("Batch 2 – Country Sourdough\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("Sourdough 3 May 2024\n500g flour\n350g water\n10g salt\n100g starter", "500/350/10/100 \"Sourdough\""),
            ("Sourdough - 3 May 2024\n500g flour\n350g water\n10g salt", "500/350/10/0 \"Sourdough\""),
            ("March 12, 2025\n500g flour\n350g water\n10g salt", "500/350/10/0"),
            ("October 2024\n500g flour\n350g water\n10g salt", "500/350/10/0"),
            ("강력분 500g\n물 350g\n소금 10g\n버터 한 덩이 100g", "500/350/10/0 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nBall mozzarella 125g", "500/350/10/100 x125"),
            ("Flour 500g\nWater 350g\nSalt 10g\n모짜렐라 한 덩어리 125g", "500/350/10/0 x125"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nRound of brie 250g", "500/350/10/100 x250"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nForm 250g cold butter into a slab", "500/350/10/100 x250"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nScale: 5g diastatic malt", "500/350/10/100 x5"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nper pizza 100g mozzarella", "500/350/10/100 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n1 bun 50g butter", "500/350/10/100 x50"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nEach loaf 860g", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nBall of 500g dough", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nScale at 280g", "500/350/10/100"),
            ("Bread dough - 2 loaves, 900g each\n1000g flour\n700g water\n20g salt\n200g starter", "1000/700/20/200 p2"),
            ("Cooked kamut berries 100g\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/0 x100"),
            ("Rye berries 100g (soaked)\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/0 x100"),
            ("Spelt flakes 50g\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/0 x50"),
            ("Kamut flour 100g\nFlour 400g\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("Flour\n500g\nWater\n75%\nSalt\n2%\nStarter\n20%", "500/375/10/100"),
            ("강력분\n1000g\n물\n70%\n소금\n2%\n르방\n20%", "1000/700/20/200"),
            ("Flour\n100%\n500g\nWater\n70%\n350g\nSalt\n2%\n10g", "500/350/10/0"),
            ("Flour\n500g\n100%\nWater\n350g\n70%\nSalt\n10g\n2%", "500/350/10/0"),
            ("Water 350g\nSalt 10g\nStarter 100g\nTotal dough 960g\nTotal flour 500g", "500/350/10/100"),
            ("Flour total 500g\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("밀가루 합계 500g\n물 350g\n소금 10g", "500/350/10/0"),
            ("Farine totale 500g\nEau 350g\nSel 10g", "500/350/10/0"),
            ("배합표 (밀가루 1kg 기준)\n재료 | % | g\n강력분 | 80 | 800\n통밀 | 20 | 200\n물 | 75 | 750\n르방 | 25 | 250\n소금 | 2 | 20", "1000/750/20/250"),
            ("밀가루 1kg 기준\n강력분 800g\n통밀 200g\n물 750g\n르방 250g\n소금 20g", "1000/750/20/250"),
            ("캉파뉴 (밀가루 1000g 기준)\n강력분 800g\n통밀 200g\n물 750g\n르방 250g\n소금 20g", "1000/750/20/250"),
            ("Formula (based on 1000g flour)\nBread flour 800g\nWhole wheat 200g\nWater 750g\nLevain 250g\nSalt 20g", "1000/750/20/250"),
            ("밀가루 1000g 기준\n물 70%\n르방 20%\n소금 2%", "1000/700/20/200"),
            ("캉파뉴 배합 (밀가루 1kg 기준)\n물 70%\n르방 20%\n소금 2%", "1000/700/20/200"),
            ("오늘 구운 통밀빵🍞 배합 공유해요! 강력분200 통밀100 물225 르방60 소금6 👉 수분율 75% #통밀빵 #사워도우 #홈베이킹그램", "300/225/6/60"),
            ("강력분 200g 통밀 100g 물 225g 르방 60g 소금 6g 👉 수분율 75%", "300/225/6/60"),
            ("강력분 200 통밀 100 물 225 르방 60 소금 6 - 수분율 75%", "300/225/6/60"),
            ("flour 500g water 375g starter 100g salt 10g - 75% hydration", "500/375/10/100"),
            ("500g flour 375g water 100g starter 10g salt 👉 75% hydration", "500/375/10/100"),
            ("강력분 500g 물 375g 르방 100g 소금 10g ✨ 통밀 조금 섞어도 좋아요", "500/375/10/100"),
            ("Whole Wheat Bread (2 lb loaf)\n3 cups (360g) whole wheat flour\n1 1/4 cups (300g) water\n1 1/2 tsp (9g) salt\n2 tsp (6g) instant yeast", "360/300/9/0 y6i \"Whole Wheat Bread\""),
            ("Bread Machine White Bread - 1.5 lb loaf\n400g bread flour\n260g water\n8g salt\n5g instant yeast", "400/260/8/0 y5i \"Bread Machine White Bread\""),
            ("Milk bread (1.5 lb loaf)\nStrong flour 375g\nWater 260g\nSalt 7g", "375/260/7/0 \"Milk bread\""),
            ("Country loaf\nMakes 2 x 900 g loaves\n\n900g flour\n650g water\n180g starter\n18g salt", "900/650/18/180 p2 \"Country loaf\""),
            ("Sandwich loaf 2 x 900g tin\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Sandwich loaf\""),
            ("Pizza\nFlour 1000 g\nWater 620 g\nSalt 28 g\nYeast 2 g\nCold ferment 24h at 4C", "1000/620/28/0 y2 \"Pizza\""),
            ("Dough\n1000g flour\n620g water\n28g salt\n200g starter\nFridge at 4C for 24h", "1000/620/28/200"),
            ("Flour 500g\nWater 350g\nVitamin C 2g\nSalt 10g", "500/350/10/0 x2"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    // ── 4차 고침의 검증에서 나온 퇴행 — 좁힌 규칙들 ──
    @Test("만드는 양을 적은 빌드 머리글은 빈 줄 없이 반죽 머리글이 이어져도 빌드다 — 이어진 줄에 소금이 있으면 반죽이다")
    func review067() {
        let cases: [(String, String)] = [
            ("Levain (makes 100g)\n20g starter\n40g flour\n40g water\nDough\n500g flour\n350g water\n10g salt", "500/350/10/100"),
            ("Levain (makes 100g):\n20g starter\n40g flour\n40g water\nFinal dough:\n500g flour\n350g water\n10g salt\n100g levain", "500/350/10/100"),
            ("르방 150g 만들기\n스타터 30g\n밀가루 60g\n물 60g\n본반죽\n강력분 500g\n물 350g\n소금 10g\n르방 150g", "500/350/10/150"),
            ("Levain – makes 200 g\n40 g starter\n80 g flour\n80 g water\nMain dough\n1000 g flour\n700 g water\n20 g salt", "1000/700/20/200"),
            ("Poolish (makes 200g)\n100g flour\n100g water\n0.2g yeast\nFinal dough\n400g flour\n250g water\n10g salt\n2g yeast", "400/250/10/200 y2.2"),
            ("LEVAIN (makes 120g)\n• 20g starter\n• 50g flour\n• 50g water\nDOUGH\n• 500g bread flour\n• 375g water\n• 11g salt", "500/375/11/120"),
            ("Levain build (makes 150g)\n30g starter\n60g flour\n60g water\nAutolyse\n500g flour\n350g water\nFinal mix\n10g salt\n150g levain", "500/350/10/150"),
            ("르방 150g 만들기\n강력분 500g\n물 350g\n소금 10g", "500/350/10/150"),
            ("Levain (makes 100g)\n500g flour\n350g water\n10g salt", "500/350/10/100"),
            ("Levain (makes 100g)\n20g starter\n40g flour\n40g water\n\nDough\n500g flour\n350g water\n10g salt", "500/350/10/100"),
            ("Levain (makes 100g)\nFlour 500g\nWater 350g\nSalt 10g\nYeast 2g", "500/350/10/100 y2"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("얹는 단계는 앞에 말이 붙어도 노트로 옮긴다 — 반죽의 소금이 따로 있으면 그 줄의 소금·물은 위에 쓰는 것이다")
    func review068() {
        let cases: [(String, String)] = [
            ("Focaccia\n500g flour\n400g water\n10g salt\n5g yeast\n40g olive oil\nSprinkle with 5g flaky sea salt", "500/400/10/0 y5 x40 \"Focaccia\""),
            ("Focaccia\n500g bread flour\n400g water\n10g fine salt\n4g instant yeast\nTop with 5g flaky salt and rosemary before baking", "500/400/10/0 y4i \"Focaccia\""),
            ("Pretzels\n500g flour\n280g water\n10g salt\n5g yeast\nSprinkle with 10g pretzel salt", "500/280/10/0 y5 \"Pretzels\""),
            ("Focaccia\n500g flour\n400g water\n10g salt\n5g yeast\nSprinkle with 5g flaky salt and 2g rosemary.", "500/400/10/0 y5 \"Focaccia\""),
            ("Bagels\n500g flour\n280g water\n10g salt\n5g yeast\nBrush with 20g water and sprinkle with sesame seeds", "500/280/10/0 y5 \"Bagels\""),
            ("Bagels\n500g flour\n340g water\n10g salt\n5g yeast\nBrush with 10g water, then top with 20g oats", "500/340/10/0 y5 \"Bagels\""),
            ("500g flour\n350g water\n10g salt\n100g levain\nBefore baking, dust the loaf with 20g rice flour", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nGenerously dust the banneton with 30g rice flour", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nLightly dust with 15g flour before scoring", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nDusting the banneton with 20g rice flour helps.", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nOnce baked, dust with 10g icing sugar.", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nThe loaves are topped with 40g rolled oats.", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nJust before baking, top with 30g grated cheese", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nOptional: top with 30g pumpkin seeds", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nEgg wash, then sprinkle with 15g pearl sugar", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nAfter shaping, brush with 30g melted butter and top with 20g oats.", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nBefore baking brush with 20g milk", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nEach loaf gets topped with 15g seeds", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nLet cool, then dust with 10g powdered sugar", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nStep 6: sprinkle with 5g flaky salt", "500/350/10/100"),
            ("500g flour\n350g water\n10g salt\n100g levain\nMist with water and top with 20g oats", "500/350/10/100"),
            ("500g flour\n350g water\n100g levain\nSprinkle with 10g salt and 15g water, then squeeze through", "500/365/10/100"),
            ("Flour 500g\nWater 350g\nLevain 100g\nSesame seeds, to sprinkle with 20g\nSalt 10g", "500/350/10/100"),
            ("Sourdough topped with 30g seeds\n500g flour\n350g water\n10g salt\n100g starter", "500/350/10/100"),
            ("500g flour\n350g water\n100g starter\nSpread the dough out, top with 100g raisins and 10g salt, fold", "500/350/10/100 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nBrush with 1 egg (50g)", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nStarter topped up with 50g flour and 50g water the night before", "500/350/10/100"),
            ("Flour 500g\nWater 350g\n1 tsp salt\nStarter 100g\nSprinkle with 5g flaky salt", "500/350/0/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("이름 뒤 괄호의 메모(부정·전치사·이음말·붙임표 낱말)는 길어도 풀이가 아니다")
    func review069() {
        let cases: [(String, String)] = [
            ("Olives (kalamata, pitted, rinsed of salt) 80g\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x80"),
            ("Cranberries (dried, no added sugar or salt) 80g\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x80"),
            ("Capers (salt-packed) 20g\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x20"),
            ("Anchovies (the salt-cured kind) 30g\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x30"),
            ("Olives (pitted, patted dry — they carry a lot of salt) 100g\nFlour 500g\nWater 350g\nSalt 8g\nStarter 100g", "500/350/8/100 x100"),
            ("Oats (rolled, plus water to cover) 50g\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x50"),
            ("Scald (rye flour + boiling water) 200g\nFlour 500g\nWater 300g\nSalt 10g\nStarter 100g", "500/300/10/100 x200"),
            ("Cheddar (sharp, cubed — not pre-shredded which has starch/flour coating) 100g\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x100"),
            ("Chocolate chips (dairy and egg free) 100g\nFlour 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100 x100"),
            ("견과류 (무염, 소금 없는 것) 80g\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100 x80"),
            ("건포도 (물 약간 뿌려 둔 것) 80g\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100 x80"),
            ("오트밀 (우유 대신 물 사용 가능) 50g\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100 x50"),
            ("Atta (Indian whole wheat flour) 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("Maida (all-purpose flour) 500g\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("T65 (French bread flour) 500g\nWater 350g\nSalt 10g\nLevain 100g", "500/350/10/100"),
            ("아타 (인도 통밀가루) 500g\n물 350g\n소금 10g", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("양 바로 뒤 쌍점의 메모·나란한 괄호의 메모·조건 절 속의 양은 앞 재료의 양을 바꾸지 않는다")
    func review070() {
        let cases: [(String, String)] = [
            ("Water 350g: hold back 25g for the salt\nFlour 500g\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("Water 375g: 25g held back\nFlour 500g\nSalt 10g\nStarter 100g", "500/375/10/100"),
            ("Water 350g: reserve 30g\nFlour 500g\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("Milk 300g: warm 100g of it with the butter\nFlour 500g\nSalt 10g\nYeast 5g", "500/0/10/0 y5 l300"),
            ("물 350g: 오토리즈 325g, 소금 넣을 때 25g\n강력분 500g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("물 350g: 오토리즈 325g, 소금과 함께 25g\n강력분 500g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("Water 350g: 325g for autolyse, 25g with the salt\nFlour 500g\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("물 350g : 1차 320g, 2차 30g\n강력분 500g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("Flour 500g: 350g water\nSalt 10g", "500/350/10/0"),
            ("Flour 1kg: 70% water, 2% salt, 20% levain", "1000/700/20/200"),
            ("Flour 500g: 400g bread flour, 100g whole wheat flour\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("Levain 100g: 20g starter, 40g flour, 40g water\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/100"),
            ("Levain: 150g whole wheat\nFlour 500g\nWater 350g\nSalt 10g", "500/350/10/150"),
            ("For 500g flour: 350g water, 10g salt, 100g levain", "500/350/10/100"),
            ("Water (350g) (reserve 25g)\nFlour (500g)\nSalt (10g)\nStarter (100g)", "500/350/10/100"),
            ("Salt (10g) (I use 12g in summer)\nFlour (500g)\nWater (350g)", "500/350/10/0"),
            ("Sugar (50g) (25g per half)\nFlour (500g)\nWater (350g)\nSalt (10g)", "500/350/10/0 x50"),
            ("Water (350g) (use 330g for wholemeal-free version)\nFlour (500g)\nSalt (10g)", "500/350/10/0"),
            ("Flour (17.6 oz) (500g)\nWater (350g)\nSalt (10g)", "500/350/10/0"),
            ("Flour (500g) (17.6 oz)\nWater (350g)\nSalt (10g)", "500/350/10/0"),
            ("Starter (100g) (or 50g in summer)\nFlour (500g)\nWater (350g)\nSalt (10g)", "500/350/10/100"),
            ("Flour: 100% (1000g) – 80% bread flour (800g), 20% whole wheat (200g)\nWater 700g\nSalt 20g", "1000/700/20/0"),
            ("Water 350g + 20g if using whole wheat flour\nFlour 500g\nSalt 10g\nStarter 100g", "500/370/10/100"),
            ("Water 350g, plus 25g more if your flour is thirsty\nFlour 500g\nSalt 10g\nStarter 100g", "500/375/10/100"),
            ("Milk 200g + 50g if using whole wheat flour\nFlour 500g\nSalt 10g\nYeast 5g", "500/0/10/0 y5 l250"),
            ("Water 350g, then 10 minutes later salt 10g\nFlour 500g\nStarter 100g", "500/350/10/100"),
            ("Flour 500g\nWater 350g then salt 10g\nStarter 100g", "500/350/10/100"),
            ("설탕 30g 그리고 꿀 10g\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 x40"),
            ("Water 700g + 50g after autolyse\nFlour 1000g\nSalt 20g", "1000/750/20/0"),
            ("Flour 500g\nWater 350g\nStarter 100g\nSalt 10g: use 8g if using salted butter", "500/350/10/100"),
            ("Flour 500g\nWater 350g: about 30C\nSalt 10g", "500/350/10/0"),
            ("Flour 500g\nWater 350g: 300g now, rest later\nSalt 10g", "500/350/10/0"),
            ("Flour 500g: I use 100g whole wheat in it\nWater 350g\nSalt 10g", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("대괄호 라벨 뒤에 양이 먼저 오면 그 라벨의 양이다 — 덧말이 붙어도")
    func review071() {
        let cases: [(String, String)] = [
            ("[르방] 100g (리퀴드)\n[강력분] 500g\n[물] 350g\n[소금] 10g", "500/350/10/100 h100"),
            ("[Levain] 100g (100% hydration)\n[Flour] 500g\n[Water] 350g\n[Salt] 10g", "500/350/10/100 h100"),
            ("[스타터] 100g - 피크일 때 사용\n[강력분] 500g\n[물] 350g\n[소금] 10g", "500/350/10/100"),
            ("[르방] 100g 활성 상태\n[강력분] 500g\n[물] 350g\n[소금] 10g", "500/350/10/100"),
            ("[Starter] 100g ripe\n[Flour] 500g\n[Water] 350g\n[Salt] 10g", "500/350/10/100"),
            ("[Levain] 100g, fed the night before\n[Flour] 500g\n[Water] 350g\n[Salt] 10g", "500/350/10/100"),
            ("[비가] 300g (전날 만들어 둔 것)\n[강력분] 300g\n[물] 250g\n[소금] 10g", "300/250/10/300 h50"),
            ("[Levain] 100g, [Flour] 500g, [Water] 350g, [Salt] 10g", "500/350/10/100"),
            ("[비가] 강력분 200g, 물 100g, 이스트 1g\n[본반죽] 강력분 300g, 물 250g, 소금 10g", "300/250/10/300 y1"),
            ("[비가] 강력분 200g\n물 100g\n이스트 1g\n[본반죽]\n강력분 300g\n물 250g\n소금 10g", "300/250/10/300 y1"),
            ("[Poolish] 100g flour, 100g water, 0.1g yeast\n[Dough] 400g flour, 250g water, 10g salt", "400/250/10/200 y0.1"),
            ("[비가] 300g\n강력분 300g\n물 250g\n소금 10g", "300/250/10/300 h50"),
            ("[르방] (스타터 20g + 밀가루 50g + 물 50g)\n[본반죽] 강력분 500g, 물 350g, 소금 10g", "500/350/10/120"),
            ("[르방] (전날 밤) 스타터 20g, 밀가루 50g, 물 50g\n[본반죽] (아침) 강력분 500g, 물 350g, 소금 10g", "500/350/10/120"),
            ("[Levain] (20g starter, 50g flour, 50g water)\n[Dough] (500g flour, 350g water, 10g salt)", "500/350/10/120"),
            ("[본반죽] (강력분 500g, 물 350g, 소금 10g, 르방 100g)", "500/350/10/100"),
            ("[르방] 리퀴드 100g\n[강력분] 500g\n[물] 350g\n[소금] 10g", "500/350/10/100 h100"),
            ("[Levain] ripe 100g\n[Flour] 500g\n[Water] 350g\n[Salt] 10g", "500/350/10/100"),
            ("[반죽] 설탕 30g, 강력분 300g, 물 200g, 소금 5g", "300/200/5/0 x30"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("소금물 — 반죽의 소금을 스푼으로 적었어도 소금물은 반죽 밖이다")
    func review072() {
        let cases: [(String, String)] = [
            ("Focaccia\n500g flour\n400g water\n2 tsp fine salt\n5g yeast\n\nBrine\n5g salt\n30g water", "500/400/0/0 y5 \"Focaccia\""),
            ("포카치아\n강력분 500g\n물 400g\n소금 1작은술\n이스트 5g\n\n소금물\n소금 5g\n물 30g", "500/400/0/0 y5 \"포카치아\""),
            ("Pretzels\n500g flour\n280g water\n1.5 tsp salt\n5g yeast\n\nBrine\n1 litre water\n30g salt", "500/280/0/0 y5 \"Pretzels\""),
            ("Bagels\n500g flour\n280g water\n2 tsp salt\n5g yeast\nBoiling brine: 2L water, 20g salt, 1 tbsp honey", "500/280/0/0 y5 \"Bagels\""),
            ("Focaccia\n500g flour\n380g water\n5g yeast\n\nBrine\n10g salt\n30g water", "500/410/10/0 y5 \"Focaccia\""),
            ("Focaccia\n500g flour\n380g water\n5g yeast\nBrine: 10g salt, 30g water", "500/410/10/0 y5 \"Focaccia\""),
            ("Focaccia\n500g flour\n400g water\n10g salt\n5g yeast\n\nBrine\n5g salt\n30g water", "500/400/10/0 y5 \"Focaccia\""),
            ("포카치아\n강력분 500g\n물 380g\n이스트 5g\n소금물: 소금 10g, 물 30g", "500/410/10/0 y5 \"포카치아\""),
            ("Flour 500g\nWater 350g\nStarter 100g\nAdd salt after 30 minutes\nBrine: 10g salt, 25g water", "500/375/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("물을 적지 않은 글에서는 르방 줄 아래의 수분율이 반죽의 물이다")
    func review073() {
        let cases: [(String, String)] = [
            ("Bagels\nFlour 1000g\nStarter 200g\nHydration 58%\nSalt 20g\nMalt 10g", "1000/580/20/200 x10 \"Bagels\""),
            ("베이글\n강력분 1000g\n르방 200g\n수분율 55%\n소금 20g\n설탕 30g", "1000/550/20/200 x30 \"베이글\""),
            ("Flour 500g\nStarter 20%\nHydration 60%\nSalt 2%", "500/300/10/100"),
            ("500g flour, 20% starter, 2% salt\n60% hydration", "500/300/10/100"),
            ("Flour 500g\nSalt 10g\nLevain 20%\nHydration 100%", "500/500/10/100"),
            ("Semolina 500g\nSalt 10g\nLievito madre 100g\nHydration 55%", "500/275/10/100"),
            ("Pan de cristal\nFlour 500g\nSalt 10g\nStarter 100g\nHydration 105%", "500/525/10/100 \"Pan de cristal\""),
            ("Flour 1000g\nLevain 200g, Salt 20g\nHydration 100%", "1000/1000/20/200"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nHydration 100%", "500/350/10/100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nPoolish 200g\nHydration 100%", "500/350/10/200 h100"),
            ("Starter 100g\nHydration 75%\nFlour 500g\nSalt 10g", "500/375/10/100"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n수분율 100%", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("덩이 무게 뒤에 이어 쓴 단계·빻아 쓰는 알곡·물이 아닌 '~물'")
    func review074() {
        let cases: [(String, String)] = [
            ("500g flour\n325g water\n10g salt\n2g yeast\nShape 2 loaves 430g each, seam side up", "500/325/10/0 y2 p2"),
            ("500g flour\n325g water\n10g salt\n2g yeast\nScale 280g pieces and round", "500/325/10/0 y2"),
            ("500g flour\n325g water\n10g salt\n2g yeast\nForm 250g balls", "500/325/10/0 y2"),
            ("500g flour\n325g water\n10g salt\n2g yeast\nRound the dough, 430g per loaf", "500/325/10/0 y2"),
            ("500g flour\n325g water\n10g salt\n2g yeast\nBall up 4 pieces at 210g, rest 20 min", "500/325/10/0 y2"),
            ("500g flour\n325g water\n10g salt\n2g yeast\n6 buns at 120g, proof 1 hour", "500/325/10/0 y2"),
            ("500g flour\n325g water\n10g salt\n2g yeast\nEach loaf about 430g before baking", "500/325/10/0 y2"),
            ("500g de farine\n325g d'eau\n10g de sel\n2g de levure\n4 pizzas de 250 g chacune, à bouler", "500/325/10/0 y2"),
            ("500g flour\n325g water\n10g salt\n2g yeast\nBall mozzarella 125g", "500/325/10/0 y2 x125"),
            ("강력분 500g\n물 325g\n소금 10g\n버터 한 덩이 100g", "500/325/10/0 x100"),
            ("500g flour\n325g water\n10g salt\n1 bun 50g butter", "500/325/10/0 x50"),
            ("500g flour\n325g water\n10g salt\nRound steak 200g", "500/325/10/0 x200"),
            ("500g flour\n325g water\n10g salt\nForm 250g butter into a block", "500/325/10/0 x250"),
            ("500g flour\n325g water\n10g salt\nBall at 280g after 2h", "500/325/10/0"),
            ("500g wheat kernels, milled\n350g water\n10g salt\n100g starter", "500/350/10/100"),
            ("Whole spelt berries, freshly milled 500g\nWater 350g\nSalt 10g\nStarter 100g", "500/350/10/100"),
            ("400g bread flour\n100g fresh-milled wheat berries (ground fine)\n350g water\n10g salt\n100g starter", "500/350/10/100"),
            ("Rye flakes flour 100g\nBread flour 400g\nWater 350g\nSalt 10g", "500/350/10/0"),
            ("Flour 500g\nWater 350g\nSalt 10g\nCooked kamut berries 100g", "500/350/10/0 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nRye berries (soaked) 80g", "500/350/10/0 x80"),
            ("Flour 500g\nWater 350g\nSalt 10g\nRye flakes 50g", "500/350/10/0 x50"),
            ("Flour 500g\nWater 350g\nSalt 10g\nWheat berries, sprouted 80g", "500/350/10/0 x80"),
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n구운 채소 건더기 50g, 국물 20g", "500/350/10/100 x70"),
            ("강력분 500g\n물 350g\n소금 10g\n생물 오징어 먹물 10g", "500/350/10/0 x10"),
            ("강력분 500g\n물 350g\n소금 10g\n보물 같은 꿀 20g", "500/350/10/0 x20"),
            ("강력분 500g\n물 350g\n소금 10g\n사물함에 둔 올리브 50g", "500/350/10/0 x50"),
            ("강력분 500g\n물 350g\n소금 10g\n유물 같은 건포도 50g", "500/350/10/0 x50"),
            ("강력분 500g\n차가운물 350g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n1차물 300g\n2차물 50g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n실온물 350g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n쌀뜨물 350g\n소금 10g", "500/350/10/0"),
            ("강력분 500g\n발효물 50g\n물 350g\n소금 10g", "500/350/10/0 x50"),
            ("Flour 500g\nWater 350g\nSalt 10g\n4 pizzas de 250 g, 100g mozzarella", "500/350/10/0 x100"),
            ("Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\nShape 500g flour dough into a ball", "500/350/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("노트와 이름 — 옮긴 줄, 멈춘 자리, 떼어 낸 대괄호 머리글")
    func review075() {
        let E = "Flour 500g\nWater 350g\nSalt 10g\nStarter 100g\n"
        #expect(parsed(E + "Top with 50g grated cheese before baking").methodNote == "Top with 50g grated cheese before baking")
        #expect(parsed(E + "Topped with 30g oats").methodNote == "Topped with 30g oats")
        #expect(parsed("Flour 500g\nWater 350g\nStarter 100g\nAfter 30 minutes, sprinkle the dough with 10g salt").methodNote == nil)
        #expect(parsed("Focaccia topped with rosemary: 500g flour, 400g water, 10g salt, 5g yeast").methodNote == nil)
        #expect(parsed("Flour 500g\nWater 325g\nLevain 100g\n\nBrine\n10g salt\n25g water").methodNote == nil)
        #expect(parsed("500g flour\n400g water\n10g salt\n5g yeast\n\nBrine\n50g water\n5g salt\n30g olive oil").methodNote == "Brine\n50g water\n5g salt\n30g olive oil")
        #expect(parsed(E + "Method\n20g extra water if the dough is stiff\nmix well").methodNote == "Method\n20g extra water if the dough is stiff\nmix well")
        #expect(parsed("500g flour\n350g water\n10g salt\n100g starter\nNotes\n50g rye can replace some flour").methodNote == "Notes\n50g rye can replace some flour")
        // 대괄호 머리글은 이름도 밀가루 이름의 일부도 아니다
        let biga = parsed("[비가] 강력분 200g, 물 100g, 이스트 1g\n[본반죽] 강력분 300g, 물 250g, 소금 10g")
        #expect(biga.name == nil)
        #expect(biga.input.flours.map(\.name) == ["강력분"])
        #expect(abs(biga.input.levain.hydration - 0.5) < 0.005)
        #expect(parsed("[르방] 스타터 20g, 밀가루 50g, 물 50g\n강력분 500g\n물 350g\n소금 10g").name == nil)
        #expect(parsed("[지혜] 강력분 500g\n물 350g\n소금 10g").input.flours.map(\.name) == ["지혜] 강력분"])
        // 내역을 읽은 밀가루는 내역의 이름을, 기준을 되풀이한 줄은 목록의 이름을 남긴다
        #expect(parsed("Flour 500g: 400g bread flour, 100g whole wheat\nWater 350g").input.flours.map(\.name) == ["bread flour", "whole wheat"])
        #expect(parsed("밀가루 1kg 기준\n강력분 800g\n통밀 200g\n물 750g").input.flours.map(\.name) == ["강력분", "통밀"])
        #expect(parsed("Farine totale 500g\nEau 350g\nSel 10g").input.flours.map(\.name) == ["Farine"])
        #expect(parsed("Flour 500g\nWater 350g\nSalt 10g\n1 bun 50g butter").input.extras.map(\.name) == ["butter"])
        // 앞에 말이 붙은 얹는 단계와, 반죽의 소금을 스푼으로 적은 글의 소금물은 노트로 간다
        #expect(parsed(E + "Before baking, dust the loaf with 20g rice flour").methodNote == "Before baking, dust the loaf with 20g rice flour")
        #expect(parsed(E + "Sprinkle with 5g flaky sea salt").methodNote == "Sprinkle with 5g flaky sea salt")
        #expect(parsed("500g flour\n350g water\n100g levain\nSprinkle with 10g salt and 15g water, then squeeze through").methodNote == nil)
        #expect(parsed("Focaccia\n500g flour\n400g water\n2 tsp fine salt\n5g yeast\n\nBrine\n5g salt\n30g water").methodNote == "Brine\n5g salt\n30g water")
        // 라벨 뒤에 양이 먼저 오는 줄은 나누지 않는다 — 덧말이 기타 재료가 되지 않는다
        #expect(parsed("[르방] 100g (리퀴드)\n[강력분] 500g\n[물] 350g\n[소금] 10g").input.extras.isEmpty)
        #expect(parsed("Water 350g: hold back 25g for the salt\nFlour 500g\nSalt 10g").input.extras.isEmpty)
    }

    @Test("4차 규칙들도 글자 수에 비례하는 시간에 읽는다")
    func review076() {
        let slow = slowInputs([
            String(repeating: "[비가] 강력분 200g, 물 100g, 이스트 1g\n", count: 2000),
            ("[본반죽] " + (fill("강력분 300g, 물 250g, ", 80000))),
            ("[" + (fill("강력분 ", 80000)) + " 300g"),
            ("Flour 500g: " + (fill("400g bread flour, 100g whole wheat, ", 80000))),
            ("Water 350g: " + (fill("300g + 50g + ", 80000))),
            ("Flour\n500g\n" + (String(repeating: "Water\n75%\nSalt\n2%\n", count: 4000))),
            String(repeating: "Levain - makes 120g\n", count: 4000),
            ("Flour 500g\nWater 300g\n" + (String(repeating: "소금물: 소금 10g, 물 25g\n", count: 4000))),
            ("Sprinkle " + (fill("the top ", 80000)) + " with 10g salt"),
            fill("차가운물 350g 결과물 3 ", 80000),
            ("Atta (" + (fill("Indian whole wheat flour from the mill, ", 80000)) + ") 500g"),
            fill("한 덩이 430g 버터 ", 80000),
            ("all of levain" + (String(repeating: " ", count: 80000)) + "1"),
            ("Flour 500g\n" + (String(repeating: "Starter 100g\nHydration 100%\n", count: 3000))),
            ("Flour 500g\nWater 300g\n" + (String(repeating: "Method\n100g starter dissolved in the water\n", count: 2000))),
            fill("12 fl oz water ", 80000),
            ((fill("강력분 500g 물 350g ", 80000)) + "👉 수분율 75%"),
            ("500g flour\n" + (String(repeating: "Mix the starter with 50g flour and 50g water\n", count: 2000))),
            ("Water 350g" + (fill(", then later salt 10g", 80000))),
            fill("2 lb loaf ", 80000),
            ("Before baking, dust " + (fill("the top ", 80000)) + " with 10g flour"),
            ((fill("dust the loaf with ", 80000)) + "10g flour"),
            ("Flour 500g\nSalt 10g\n" + (String(repeating: "Sprinkle with 5g flaky salt\n", count: 3000))),
            ("Water 350g: " + (fill("hold back 25g if the flour is weak ", 80000))),
            ("Water 350g + 20g " + (fill("if using whole wheat flour ", 80000))),
            ("Water (350g) " + (fill("(reserve 25g) ", 80000))),
            ("Shape " + (fill("2 loaves 430g each, ", 80000))),
            ("6 buns at 120g, " + (fill("proof 1 hour ", 80000))),
            ("Olives (" + (fill("rinsed of salt or no salt, ", 80000)) + ") 80g"),
            ("[르방] 100g " + (fill("활성 상태 ", 80000))),
            String(repeating: "Levain (makes 100g)\n20g starter\n", count: 3000),
            ("Levain (makes 100g)\n" + (String(repeating: "20g starter\n", count: 6000))),
            ("Focaccia\n500g flour\n2 tsp salt\n" + (String(repeating: "Brine\n5g salt\n", count: 3000))),
            fill("wheat berries milled ", 80000),
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}

@Suite("봉인 묶음 채점 뒤 — 제목 아래의 빈 빌드·문장 속 빌드 낱말·이끄는 문장·합계 괄호·말로 이은 양·조리 문장의 수")
struct SealedHoldoutTests {
    // 밀가루/물(바시나주 포함)/소금/르방 + b 바시나주, h 밝힌 르방 수분율 %, y 이스트(i 인스턴트), l 액체 합, x 기타 합, p 분할 개수, "이름"

    func brief(_ text: String) -> String { briefRead(text) }

    @Test("르방 낱말이 든 제목 아래의 분량·낱개 줄은 빌드의 재료가 아니다 — 재료가 딸리지 않은 머리글은 빌드를 열지 않는다")
    func review077() {
        let cases: [(String, String)] = [
            ("Levain Bagels\n8 bagels\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Levain Bagels\""),
            ("르방 베이글\n8개 분량\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 p8 \"르방 베이글\""),
            ("르방 베이글\n8개 분량\n\n[반죽]\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 p8 \"르방 베이글\""),
            ("Bagels au levain\nPour 8 bagels\n\nPâte\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 p8 \"Bagels au levain\""),
            ("Pain au levain\n1 pain\n\nPour la pâte\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"Pain au levain\""),
            ("Levain pizza dough\n4 pizzas\n\nIngredients\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Levain pizza dough\""),
            ("Wild yeast loaf\n1 loaf\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Wild yeast loaf\""),
            ("Poolish baguettes\n3 baguettes\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Poolish baguettes\""),
            ("Levain Bagels\n\n8 bagels\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Levain Bagels\""),
            ("스타터 식빵\n식빵 2개\n\n[반죽]\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 \"스타터 식빵\""),
            ("발효종 식빵\n식빵틀 1개\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 \"발효종 식빵\""),
            ("르방 깜빠뉴\n반느통 1개\n\n재료\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 \"르방 깜빠뉴\""),
            ("발효종 시나몬롤\n9개 분량\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g\n\n필링\n흑설탕 80g", "500/270/10/100 p9 \"발효종 시나몬롤\""),
            ("스타터 팬케이크\n계란 2개\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 \"스타터 팬케이크\""),
            ("Levain Bagels\n2 eggs\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Levain Bagels\""),
            ("No-levain baguettes\n3 baguettes\n\nDough\n500g bread flour\n350g water\n10g salt\n5g instant yeast", "500/350/10/0 y5i \"No-levain baguettes\""),
            ("스타터 없어도 OK\n2개 분량\n\n반죽\n강력분 500g\n물 350g\n소금 10g\n이스트 5g", "500/350/10/0 y5 p2 \"스타터 없어도 OK\""),
            ("Brioche au levain\nPour 2 brioches\n\nPâte\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 p2 \"Brioche au levain\""),
            ("Levain Bagels\n8 bagels\n\nFinal dough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Levain Bagels\""),
            ("르방 베이글\n8개 분량\n\n본반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 p8 \"르방 베이글\""),
            ("르방 캉파뉴 만들기\n\n본반죽\n강력분 500g\n물 350g\n르방 100g\n소금 10g", "500/350/10/100 \"르방 캉파뉴 만들기\""),
            ("Bagels au levain\nPour 8 bagels\n\nPâte\n500 g de farine T65\n280 g d'eau\n100 g de levain\n20 g de miel\n10 g de sel\n2 g de levure sèche\n\nBain de pochage\n2 L d'eau\n1 c. à soupe de miel\n1 c. à café de bicarbonate\n\nGarniture : graines de sésame, graines de pavot, 1 blanc d'œuf battu\n\nPétrir 10 min (pâte ferme). Pointage 2 h, diviser en 8 pâtons d'environ 115 g, bouler, former les anneaux. Une nuit au frigo. Pocher 1 min de chaque côté dans l'eau frémissante, égoutter, passer au blanc d'œuf puis dans les graines. Cuire 20 min à 230 °C.", "500/280/10/100 y2i x20 p8 \"Bagels au levain\""),
            ("Babka chocolat au levain\nPour 2 babkas\n\nPâte\n400 g de farine T45\n120 g de lait\n3 œufs (150 g)\n100 g de levain\n60 g de sucre\n6 g de sel\n100 g de beurre mou\n\nGarniture\n150 g de chocolat noir\n80 g de beurre\n40 g de sucre\n20 g de cacao en poudre\n\nSirop\n60 g d'eau\n60 g de sucre\n\nPétrir la pâte, incorporer le beurre, pointage 2 h puis une nuit au frigo. Fondre le chocolat avec le beurre, ajouter le sucre et le cacao. Diviser la pâte en 2, étaler en rectangle, garnir, rouler, couper en deux dans la longueur et torsader. Apprêt 3 h dans 2 moules. Cuire 35 min à 175 °C, badigeonner de sirop à la sortie du four.", "400/0/6/100 l270 x450 p2 \"Babka chocolat au levain\""),
            ("Country Bread\n\nLevain\n1 tbsp starter\n1/2 cup flour\n1/4 cup water\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Country Bread\""),
            ("Country Bread\n\nLevain\n1 tbsp starter\n1/2 cup flour\n1/4 cup water\n\nFinal dough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Country Bread\""),
            ("Levain build\n20g starter\n50g flour\n50g water\n\n2 tsp salt\n500g flour\n350g water", "500/350/0/120"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("빌드 낱말이 든 문장·덧말은 머리글이 아니다 — 머리글 꼴이고 그 아래가 빌드의 재료일 때만 빌드다")
    func review078() {
        let cases: [(String, String)] = [
            ("Rafraîchir le levain la veille.\n\nIngrédients\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"Rafraîchir le levain la veille.\""),
            ("Pain maison\nRafraîchir le levain 6 h avant de commencer.\n\nPâte\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"Pain maison\""),
            ("Pain débutant\nLevain : rafraîchi 4 h avant\n\nPâte\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"Pain débutant\""),
            ("Pain rustique\nUtiliser un levain rafraîchi 6 h plus tôt\n\nPâte\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"Pain rustique\""),
            ("Pain de campagne\n(rafraîchi du levain non compris)\n\nPâte\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"Pain de campagne\""),
            ("Avant de commencer : rafraîchir le levain deux fois.\nIngrédients\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"Avant de commencer : rafraîchir le levain deux fois.\""),
            ("Sans levain ni rafraîchi, juste de la levure.\n\nIngrédients\n500 g de farine\n350 g d'eau\n10 g de sel\n5 g de levure", "500/350/10/0 y5 \"Sans levain ni rafraîchi, juste de la levure.\""),
            ("Pancakes au levain\nRafraîchir le levain la veille.\n200 g de farine\n250 g de lait\n100 g de levain\n30 g de sucre", "200/0/0/100 l250 x30 \"Pancakes au levain\""),
            ("Gaufres au levain (sans rafraîchi)\n200 g de farine\n250 g de lait\n100 g de levain\n30 g de sucre", "200/0/0/100 l250 x30 \"Gaufres au levain (sans rafraîchi)\""),
            ("Starter refreshed twice, 1:2:2\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Starter refreshed twice\""),
            ("Country loaf\nBuild the levain the night before (I do 1:2:2).\n\nThe next day, mix:\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Country loaf\""),
            ("르방 리프레시 2회, 1:2:2\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100"),
            ("르방은 미리 리프레시 해주세요.\n박력분 200g\n우유 250g\n르방 100g\n설탕 30g", "200/0/0/100 l250 x30"),
            ("My daily bread\nRefresh the levain 6 hours before mixing.\n\nIngredients\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"My daily bread\""),
            ("Refresh your starter the night before.\n\nIngredients\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Refresh your starter the night before.\""),
            ("Country Bread\n(levain build not included)\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Country Bread\""),
            ("Recipe from my levain building class\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Recipe from my levain building class\""),
            ("Levain build: night before\n\nDough\n500g bread flour\n350g water\n100g starter\n10g salt", "500/350/10/100 \"Levain build: night before\""),
            ("전날 밤 르방 리프레시 해두세요.\n\n재료\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100"),
            ("아침에 르방 밥주기 잊지 마세요.\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100"),
            ("깜빠뉴\n(르방 빌드는 따로)\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 \"깜빠뉴\""),
            ("르방 키우기 클래스에서 배운 레시피\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 \"르방 키우기 클래스에서 배운 레시피\""),
            ("르방 없이 만드는 식빵\n1개\n\n반죽\n강력분 500g\n물 350g\n소금 10g\n이스트 5g", "500/350/10/0 y5 \"르방 없이 만드는 식빵\""),
            ("Refresh your starter first.\n200g flour\n250g milk\n100g starter\n30g sugar", "200/0/0/100 l250 x30 \"Refresh your starter first.\""),
            ("8h rafraîchi du levain\n14h pétrissage :\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100"),
            ("J1 : rafraîchir le levain\nJ2 : pétrir\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"J1 : rafraîchir le levain\""),
            ("르방 깜빠뉴 만들기\n\n재료\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 \"르방 깜빠뉴 만들기\""),
            ("르방 깜빠뉴 만들기\n\n[재료]\n강력분 500g\n물 270g\n르방 100g\n소금 10g\n\n[만드는 법]\n1. 섞는다", "500/270/10/100 \"르방 깜빠뉴 만들기\""),
            ("르방 식빵 만들기 (초보용)\n\n재료 (1개 분량)\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 p1 \"르방 식빵 만들기 (초보용)\""),
            ("사워도우 식빵 만들기 | 르방으로 만드는 부드러운 우유식빵\n\n재료\n강력분 500g\n물 270g\n르방 100g\n소금 10g", "500/270/10/100 \"사워도우 식빵 만들기 | 르방으로 만드는 부드러운 우유식빵\""),
            ("Le pain de campagne parfait pour débutants (recette pas à pas) 🥖\n\nDans cette vidéo je vous montre toutes les étapes, du rafraîchi du levain jusqu'à la cuisson en cocotte. Si la vidéo vous a plu, abonnez-vous et activez la cloche 🔔\n\n📌 INGRÉDIENTS (pour 2 pains)\n• 700 g de farine T65\n• 200 g de farine T110\n• 100 g de farine de seigle\n• 750 g d'eau\n• 200 g de levain\n• 20 g de sel\n\n⏱ CHAPITRES\n00:00 Intro\n01:12 Le levain\n03:40 Autolyse\n06:05 Pétrissage\n09:30 Rabats\n12:48 Façonnage\n16:20 Cuisson\n19:55 Dégustation\n\n🛒 Mon matériel : banneton 1 kg, cocotte 26 cm, grigne (liens affiliés)\n#pain #levain #boulangerie", "1000/750/20/200 p2 \"Le pain de campagne parfait pour débutants (recette pas à pas)\""),
            ("르방 만들기\n재료\n스타터 20g\n강력분 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g", "500/350/10/120"),
            ("르방 만들기\n\n재료\n스타터 20g\n강력분 50g\n물 50g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g", "500/350/10/120"),
            ("스펀지 만들기\n\n재료\n강력분 100g\n우유 100g\n이스트 2g\n\n본반죽\n강력분 400g\n물 200g\n소금 8g", "400/200/8/200 y2"),
            ("Levain build\n\n20g starter\n50g flour\n50g water\n\nDough\n500g flour\n350g water\n10g salt", "500/350/10/120"),
            ("Rafraîchi du levain\n20 g de levain\n50 g de farine\n50 g d'eau\n\nPâte\n500 g de farine\n350 g d'eau\n10 g de sel", "500/350/10/120"),
            ("Build the levain.\n20g starter\n50g flour\n50g water\n\nDough\n500g flour\n350g water\n10g salt", "500/350/10/120"),
            ("Refresh the starter!\n20g starter\n50g flour\n50g water\n\n500g flour\n350g water\n10g salt", "500/350/10/120"),
            ("르방 만들기\n스타터 20g에 밀가루 50g, 물 50g을 섞어 둡니다.\n\n본반죽\n강력분 500g\n물 350g\n소금 10g", "500/350/10/120"),
            ("Levain build\nNight before\n20g starter\n50g flour\n50g water\n\nDough\n500g flour\n350g water\n10g salt", "500/350/10/120"),
            ("Levain (night-before build)\n20g starter\n50g flour\n50g water\n\nDough\n500g flour\n350g water\n10g salt", "500/350/10/120"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("빌드 머리글과 재료 사이의 이끄는 문장 한 줄은 건너 본다 — 라벨 뒤의 반죽 낱말도 반죽 머리글이다")
    func review079() {
        let cases: [(String, String)] = [
            ("Step 1: Build your levain\nBefore bed, mix together in a clean jar:\n- 20g of your starter\n- 50g bread flour\n- 50g whole wheat flour\n- 100g water\n\nStep 2: Mix the dough\n- 450g bread flour\n- 50g whole wheat flour\n- 380g water\n- 10g sea salt\n- 200g of your levain", "500/380/10/200"),
            ("Step 1 — Levain build (8pm)\nBefore bed, mix together in a clean jar:\n- 20g of your starter\n- 50g bread flour\n- 50g whole wheat flour\n- 100g water\n\nStep 2: Mix the dough\n- 450g bread flour\n- 50g whole wheat flour\n- 380g water\n- 10g sea salt\n- 200g of your levain", "500/380/10/200"),
            ("Step 1. Starter build\nBefore bed, mix together in a clean jar:\n- 20g of your starter\n- 50g bread flour\n- 50g whole wheat flour\n- 100g water\n\nStep 2: Mix the dough\n- 450g bread flour\n- 50g whole wheat flour\n- 380g water\n- 10g sea salt\n- 200g of your levain", "500/380/10/200"),
            ("1단계: 르방 만들기 (전날 밤)\n자기 전에 깨끗한 병에 섞어 주세요:\n- 스타터 20g\n- 강력분 50g\n- 통밀가루 50g\n- 물 100g\n\n2단계: 반죽하기\n- 강력분 450g\n- 통밀가루 50g\n- 물 380g\n- 소금 10g\n- 르방 200g", "500/380/10/200"),
            ("STEP 1 르방 먹이주기\n자기 전에 깨끗한 병에 섞어 주세요:\n- 스타터 20g\n- 강력분 50g\n- 통밀가루 50g\n- 물 100g\n\nSTEP 2 반죽하기\n- 강력분 450g\n- 통밀가루 50g\n- 물 380g\n- 소금 10g\n- 르방 200g", "500/380/10/200"),
            ("1일차: 르방\n자기 전에 깨끗한 병에 섞어 주세요:\n- 스타터 20g\n- 강력분 50g\n- 통밀가루 50g\n- 물 100g\n\n2일차: 반죽\n- 강력분 450g\n- 통밀가루 50g\n- 물 380g\n- 소금 10g\n- 르방 200g", "500/380/10/200"),
            ("My Loaf\n\nStep 1: Build the levain\nThe night before, mix:\n25g starter\n100g flour\n100g water\n\nStep 2: Mix the dough\n800g bread flour\n200g whole wheat flour\n720g water\n200g levain\n22g salt", "1000/720/22/200 \"My Loaf\""),
            ("통밀 사워도우\n\nSTEP 1. 르방 만들기\n전날 밤에 아래 재료를 섞어 둡니다.\n스타터 20g\n강력분 50g\n물 50g\n\nSTEP 2. 본반죽\n강력분 700g\n통밀가루 300g\n물 750g\n소금 20g\n르방 120g", "1000/750/20/120 \"통밀 사워도우\""),
            ("My Loaf\n\nStep 1: Build the levain\nThe night before, mix:\n25g starter\n100g flour\n100g water\nLeave covered for 10-12 hours.\n\nStep 2: Autolyse\n800g bread flour\n200g whole wheat flour\n720g water\n\nStep 3: Final mix\n200g levain\n22g salt", "1000/720/22/200 \"My Loaf\""),
            ("Étape 1 : le levain\nLa veille, mélanger :\n20 g de levain\n100 g de farine\n100 g d'eau\n\nÉtape 2 : la pâte\n1000 g de farine\n780 g d'eau\n20 g de sel\n220 g de levain", "1000/780/20/220"),
            ("Levain\nThe night before, mix:\n20g starter\n50g flour\n50g water\n\nDough\n500g flour\n350g water\n10g salt", "500/350/10/120"),
            ("The Only Sourdough Recipe You'll Ever Need\n\nPosted March 4 by Jess | 14 Comments | Jump to Recipe\n\nI still remember my very first loaf. It came out of the oven flat, pale and gummy, and my husband politely called it \"a really nice frisbee.\" That was six years and roughly four hundred loaves ago, and I've learned a thing or two since then.\n\nThis is the recipe I bake every single week. It's the one my kids ask for, the one I bring to potlucks, and the one I teach in my local community class. It's forgiving, it's flexible, and it makes a gorgeous, crackly, blistered crust.\n\nA quick note before we start: please, please use a kitchen scale. I know cups are tempting, but sourdough is a numbers game, and a $15 scale will change your baking life.\n\nWhat you'll need\n- A digital kitchen scale\n- A 5-quart Dutch oven\n- A banneton (or a bowl lined with a floured tea towel)\n- A bench scraper\n- A lame or a very sharp knife\n\nStep 1: Build your levain (the night before)\nBefore bed, mix together in a clean jar:\n- 20g of your starter\n- 50g bread flour\n- 50g whole wheat flour\n- 100g water\nCover loosely and leave it on the counter for 10 to 12 hours. In the morning it should be domed, bubbly and smell slightly sweet.\n\nStep 2: Mix the dough\nIngredients\n- 450g bread flour\n- 50g whole wheat flour\n- 365g water, plus 15g reserved\n- 10g sea salt\n- 200g of your levain (you'll have a little left over — just add it back to your starter jar)\n\nIn a large bowl, mix the flours with the 365g of water until no dry bits remain. Cover and let it rest for an hour (this is called the autolyse). Then add the 200g of levain, the salt and the reserved 15g of water, and squeeze it all through your fingers until it comes together again.\n\nStep 3: Stretch and folds\nOver the next two hours, do four sets of stretch and folds, 30 minutes apart. Wet your hand, grab one side of the dough, stretch it up and fold it over. Rotate the bowl and repeat on all four sides.\n\nStep 4: Bulk ferment\nLet the dough rise until it has grown by about 50% and looks jiggly and domed. At 75°F (24°C) this takes me around 5 hours total from mixing.\n\nStep 5: Shape and cold proof\nTurn the dough out, pre-shape it into a round, rest 20 minutes, then shape it tightly and place it seam-side up in your banneton. Cover and refrigerate for 12 to 16 hours.\n\nStep 6: Bake\nPreheat your oven with the Dutch oven inside to 500°F (260°C) for an hour. Score, bake covered for 20 minutes at 450°F (230°C), then uncovered for another 20 to 25 minutes until deep golden.\n\nFAQ\nCan I use all-purpose flour instead of bread flour? Yes! Swap it 1:1 but reduce the water by about 25g.\nCan I make it more sour? Try a longer cold proof — up to 48 hours.\nWhy is my loaf flat? Usually under-fermentation. Give bulk more time.\n\nIf you make this recipe, tag me on Instagram! Happy baking ❤\u{FE0F}", "500/380/10/200 \"The Only Sourdough Recipe You'll Ever Need\""),
            ("Night before: levain\n- 20g of your starter\n- 50g bread flour\n- 50g whole wheat flour\n- 100g water\n\nMorning: dough\n- 450g bread flour\n- 50g whole wheat flour\n- 380g water\n- 10g sea salt\n- 200g of your levain", "500/380/10/200"),
            ("STEP ONE: LEVAIN\n- 20g of your starter\n- 50g bread flour\n- 50g whole wheat flour\n- 100g water\n\nSTEP TWO: DOUGH\n- 450g bread flour\n- 50g whole wheat flour\n- 380g water\n- 10g sea salt\n- 200g of your levain", "500/380/10/200"),
            ("La veille : le levain\n- 20g of your starter\n- 50g bread flour\n- 50g whole wheat flour\n- 100g water\n\nLe matin : la pâte\n- 450g bread flour\n- 50g whole wheat flour\n- 380g water\n- 10g sea salt\n- 200g of your levain", "500/380/10/200"),
            ("전날 밤: 르방\n- 스타터 20g\n- 강력분 50g\n- 통밀가루 50g\n- 물 100g\n\n아침: 반죽\n- 강력분 450g\n- 통밀가루 50g\n- 물 380g\n- 소금 10g\n- 르방 200g", "500/380/10/200"),
            ("Levain\n- 20g of your starter\n- 50g bread flour\n- 50g whole wheat flour\n- 100g water\n\nMorning: dough\n- 450g bread flour\n- 50g whole wheat flour\n- 380g water\n- 10g sea salt\n- 200g of your levain", "500/380/10/200"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("낱개로 센 재료 뒤의 합계 괄호는 그 재료의 무게다 — 노른자·흰자도 달걀이다")
    func review080() {
        let cases: [(String, String)] = [
            ("500g bread flour\n3 eggs (150g total)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l270"),
            ("500g bread flour\n3 eggs + 1 yolk (165g total)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l285"),
            ("500g bread flour\n4 egg yolks (72g total)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l192"),
            ("500g bread flour\n2 whole eggs and 1 yolk (120 g total)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l240"),
            ("500g bread flour\nEggs: 3 (about 150g total)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l270"),
            ("500g bread flour\n3 œufs + 1 jaune (165 g au total)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l285"),
            ("500g bread flour\n4 jaunes d'œufs (72 g au total)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l192"),
            ("500g bread flour\n2 sticks butter (226g total)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l120 x226"),
            ("500g bread flour\n계란 3개 (총 150g)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l270"),
            ("500g bread flour\n계란 3개 + 노른자 1개 (총 165g)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l285"),
            ("500g bread flour\n노른자 4개 (총 72g)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l192"),
            ("500g bread flour\n3 eggs, beaten (150g total weight)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l270"),
            ("500g bread flour\n2 eggs (100g) + 1 yolk (20g)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l240"),
            ("500g bread flour\n2 œufs (100 g) + 1 jaune (20 g)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l240"),
            ("500g bread flour\n계란 2개(100g) + 노른자 1개(20g)\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l240"),
            ("500g bread flour\nyolks 40g\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l160"),
            ("500g bread flour\nsucre jaune 30 g\n120g milk\n10g salt\n5g instant yeast", "500/0/10/0 y5i l120 x30"),
            ("본반죽 (총 900g)\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0"),
            ("Dough for 2 loaves (total 1800g)\n1000g flour\n700g water\n20g salt", "1000/700/20/0 p2"),
            ("2 loaves (1800g total)\n1000g flour\n700g water\n20g salt", "1000/700/20/0 p2"),
            ("Flour 500 (total 1000g)\nWater 350\nSalt 10", "500/350/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("말로 이은 자리는 뒤가 양일 때만 가른다 — 배합을 적은 문장 뒤의 조리 문장은 재료가 아니다")
    func review081() {
        let cases: [(String, String)] = [
            ("500g flour\n350g water\n100g starter then wait 30\n10g salt", "500/350/10/100"),
            ("flour 500, water 350, starter 100, salt 10, bake 20 lid on then 25 lid off", "500/350/10/100"),
            ("1kg flour\n750g water\n200g starter\n20g salt\nrest 30 then 3 folds every 45", "1000/750/20/200"),
            ("ok so the recipe is 1kg flour, 750 water, 200 starter, 20 salt. preheat to 250 then drop to 220 after 20", "1000/750/20/200"),
            ("ok so the recipe is 1kg flour, 750 water, 200 starter, 20 salt. that's it lol. oh and bake at 250 for 20 lid on then 25 lid off", "1000/750/20/200"),
            ("ok so the recipe is 1kg flour, 750 water, 200 starter, 20 salt. 20 min lid on then 25 off at 230", "1000/750/20/200"),
            ("ok so the recipe is 1kg flour, 750 water, 200 starter, 20 salt. rest 30 then 3 folds every 45", "1000/750/20/200"),
            ("ok so the recipe is 1kg flour, 750 water, 200 starter, 20 salt. and then 45 in the oven at 230", "1000/750/20/200"),
            ("500 flour, 350 water, 100 starter, 10 salt. 4 folds then fridge then bake 240 for 40", "500/350/10/100"),
            ("recipe: flour 500, water 350, starter 100, salt 10. oh and proof 2 then bake 45", "500/350/10/100"),
            ("alors la recette : 1 kg de farine, 750 eau, 200 levain, 20 sel. puis cuire 250/20 + 230/25", "1000/750/20/200 \"alors la recette\""),
            ("alors la recette : 1 kg de farine, 750 eau, 200 levain, 20 sel. et ensuite 45 au four à 230", "1000/750/20/200 \"alors la recette\""),
            ("레시피는 밀가루 1kg, 물 750, 르방 200, 소금 20이에요. 오토리즈 30 후 믹싱", "1000/750/20/200"),
            ("레시피는 밀가루 1kg, 물 750, 르방 200, 소금 20이에요. 그다음 오븐에서 230으로 45", "1000/750/20/200"),
            ("1kg flour\n750g water\n200g starter\n20g salt\nthat's it lol. oh and bake at 250 for 20 lid on then 25 lid off", "1000/750/20/200"),
            ("flour 500, water 350, starter 100, salt 10. I bake at 230, 20 with steam", "500/350/10/100"),
            ("Bread\n500g flour\n350g water\n100g starter\n10g salt\n\nbaked 20 lid on / 22 lid off at 450", "500/350/10/100 \"Bread\""),
            ("Bread\n500g flour\n350g water\n100g starter\n10g salt\n\nautolyse 1hr, 4 folds, bulk 5.5h at 76F, overnight retard, baked 20 lid on / 22 lid off at 450", "500/350/10/100 \"Bread\""),
            ("Mixed 500 flour, 350 water, 10 salt, 100 starter", "500/350/10/100"),
            ("Water 700g plus 50g later", "0/750/0/0"),
            ("Water 700g, then 50g more after autolyse", "0/750/0/0"),
            ("물 700g 그리고 50g 더", "0/750/0/0"),
            ("Water 700g and another 50g", "0/750/0/0"),
            ("Water 350g, then 10 minutes later salt 10g", "0/350/10/0"),
            ("500g flour, then 20g olive oil", "500/0/0/0 x20"),
            ("물 700 그리고 50 더\n밀가루 1000\n소금 20", "1000/750/20/0"),
            ("flour 500, water 350 then 25 later, salt 10, starter 100", "500/375/10/100"),
            ("Flour 500, water 350, salt 10, starter 100. Honey 20.", "500/350/10/100 x20"),
            ("flour 500, water 350, salt 10, starter 100, fold in 100 cheese", "500/350/10/100 x100"),
            ("Baked potato 100, flour 500, water 300, salt 10", "500/300/10/0 x100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("나누는 줄·도구 줄·분량 줄·대화 머리·나란히 놓인 두 묶음")
    func review082() {
        let cases: [(String, String)] = [
            ("우유 식빵\n강력분 500g\n물 270g\n르방 100g\n소금 10g\n\n280g x 4 로 분할, 둥글리기 후 벤치 20분", "500/270/10/100 p4 \"우유 식빵\""),
            ("우유 식빵\n강력분 500g\n물 270g\n르방 100g\n소금 10g\n\n280g x 4로 분할", "500/270/10/100 p4 \"우유 식빵\""),
            ("우유 식빵\n강력분 500g\n물 270g\n르방 100g\n소금 10g\n\n분할 280g x 4", "500/270/10/100 p4 \"우유 식빵\""),
            ("강력분 500g\n물 270g\n르방 100g\n소금 10g\n버터 100g 깍둑썰기 후 4분할", "500/270/10/100 x100"),
            ("강력분 500g\n물 270g\n르방 100g\n소금 10g\n물 350g, 3번에 분할해서 넣기", "500/620/10/100"),
            ("Pain\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel\n\nMatériel : cocotte en fonte 24 cm, banneton 750 g, lame de boulanger", "500/350/10/100 \"Pain\""),
            ("깜빠뉴\n강력분 500g\n물 270g\n르방 100g\n소금 10g\n\n도구: 반느통 1kg용, 무쇠냄비 24cm", "500/270/10/100 \"깜빠뉴\""),
            ("Equipment: scale, 1 kg banneton\n500g flour\n350g water\n100g starter\n10g salt", "500/350/10/100"),
            ("Pain de mie au levain\nPour un moule de 500 g\n\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 \"Pain de mie au levain\""),
            ("500g flour\n350g water\n100g starter\n10g salt\nA 5-quart Dutch oven", "500/350/10/100"),
            ("Brioche\nPour 2 brioches\n\nPâte\n500 g de farine T65\n350 g d'eau\n10 g de sel\n5 g de levure sèche", "500/350/10/0 y5i p2 \"Brioche\""),
            ("Naans\nPour 10 naans\n\nIngrédients\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel", "500/350/10/100 p10 \"Naans\""),
            ("Pain de campagne\n500 g de farine T65\n350 g d'eau\n100 g de levain\n10 g de sel\nPour 4 personnes", "500/350/10/100 \"Pain de campagne\""),
            ("Bakery sourdough - batch of 12\n\n500g flour\n350g water\n100g starter\n10g salt", "500/350/10/100 p12 \"Bakery sourdough\""),
            ("[엄마] [오후 3:12] 강력분 500g에 물 350g, 르방 150g, 소금 10g 넣으면 돼\n[엄마] [오후 3:13] 물은 날씨 봐서 20g 정도 더 넣어도 되고", "500/350/10/150"),
            ("[빵순이] [오후 3:24] 깜빠뉴 레시피\n[빵순이] [오후 3:24] 강력분 400g\n통밀 100g\n물 360g\n르방 100g\n소금 10g\n[빵순이] [오후 3:25] 250도 20분 230도 20분이야", "500/360/10/100 \"깜빠뉴 레시피\""),
            ("Country loaf\nBaker's notes\nTotal dough weight is about 1,800 g, which makes 2 loaves of roughly 900 g each.\n\n500g flour\n350g water\n100g starter\n10g salt", "500/350/10/100 p2 \"Country loaf\""),
            ("르방               본반죽\n스타터 20g          강력분 400g\n강력분 60g          통밀 100g\n물 60g              물 360g\n                    르방 140g\n                    소금 10g", "500/360/10/140"),
            ("Levain\tDough\n20g starter\t400g flour\n60g flour\t100g whole wheat\n60g water\t360g water\n\t140g levain\n\t10g salt", "500/360/10/140"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("아는 재료의 양 뒤에 말로 이어 쓴 조리 문장은 그 재료의 양이 아니다 — %만 적은 다른 재료는 그대로 읽는다")
    func review083() {
        let cases: [(String, String)] = [
            ("flour 500, water 350, starter 100 then wait 30, salt 10", "500/350/10/100"),
            ("Starter 100 then shape and proof 2 more\nFlour 500\nWater 350\nSalt 10", "500/350/10/100"),
            ("Water 700 then some 50 extra\nFlour 1000\nSalt 20", "1000/700/20/0"),
            ("Flour 500\nWater 350 then rest 30 then 20g salt", "500/350/20/0"),
            ("500g of flour plus 75% water, 20% starter, 2% salt", "500/375/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("읽은 재료의 이름과 종류 — 합계 괄호의 달걀, 대화 머리를 뗀 밀가루, 나란히 놓인 묶음의 르방 수분율")
    func review084() {
        #expect(parsed("500g bread flour\n3 eggs + 1 yolk (165g total)\n120g milk\n10g salt").input.liquids.map({ "\($0.name) \(jsNumberText($0.grams)) \(jsNumberText($0.waterRatio))" }) == ["eggs + yolk 165 0.76", "milk 120 0.88"])
        #expect(parsed("500 g de farine\n3 œufs + 1 jaune (165 g au total)\n10 g de sel").input.liquids.map({ "\($0.name) \(jsNumberText($0.grams))" }) == ["œufs + jaune 165"])
        #expect(parsed("강력분 500g\n계란 2개(100g) + 노른자 1개(20g)\n소금 10g").input.liquids.map({ "\($0.name) \(jsNumberText($0.grams))" }) == ["계란 100", "노른자 20"])
        #expect(parsed("500g bread flour\n2 sticks butter (226g total)\n10g salt").input.extras.map({ "\($0.name) \(jsNumberText($0.grams))" }) == ["butter 226"])
        #expect(parsed("[엄마] [오후 3:12] 강력분 500g에 물 350g, 르방 150g, 소금 10g 넣으면 돼").input.flours.map(\.name) == ["강력분"])
        let side = parsed("르방               본반죽\n스타터 20g          강력분 400g\n강력분 60g          통밀 100g\n물 60g              물 360g\n                    르방 140g\n                    소금 10g")
        #expect(side.input.flours.map({ "\($0.name) \(jsNumberText($0.grams))" }) == ["강력분 400", "통밀 100"])
        #expect(side.input.levain.hydration == 1)
        // 반죽 밖 묶음과 만드는 법은 노트로 옮긴다
        #expect(parsed("발효종 시나몬롤\n9개 분량\n\n반죽\n강력분 500g\n물 270g\n르방 100g\n소금 10g\n\n필링\n흑설탕 80g").methodNote == "필링\n흑설탕 80g")
    }

    @Test("지난 일로 적은 굽기 줄은 뒤 조각이 재료의 양이 아닐 때만 통째로 조리 문장이다 — 'Baked this morning, 500 flour, …'는 그날의 배합이다")
    func review085() {
        let cases: [(String, String)] = [
            ("Baked this morning, 500 flour, 350 water, 10 salt, 100 starter", "500/350/10/100 \"Baked this morning\""),
            ("baked in the dutch oven, 1000 flour, 750 water, 200 levain, 22 salt", "1000/750/22/200 \"baked in the dutch oven\""),
            ("Baked the 80% loaf again, 500 flour, 400 water, 100 starter, 10 salt", "500/400/10/100 \"Baked the 80% loaf again\""),
            ("Baked at 230 for 40, 500 flour, 350 water, 100 starter, 10 salt", "500/350/10/100"),
            ("Baked at 240, flour 500, water 375, salt 10, starter 100, came out great", "500/375/10/100"),
            ("Baked 12/14, flour 500, water 375, salt 10, starter 100", "500/375/10/100"),
            ("Baked 3 loaves with 1500 flour, 1050 water, 300 starter, 30 salt", "1500/1050/30/300 p3"),
            ("Baked with 500 flour, 350 water, 100 starter, 10 salt", "500/350/10/100 \"Baked\""),
            ("baked today - 450 bread flour, 50 rye, 350 water, 100 starter, 10 salt", "500/350/10/100 \"baked today\""),
            ("Baked today. 500 flour, 350 water, 100 starter, 10 salt", "500/350/10/100"),
            ("500 flour, 350 water, 100 starter, 10 salt. baked 20 lid on, 22 lid off at 450", "500/350/10/100"),
            ("500 flour, 350 water, 100 starter, 10 salt\nbaked 20 lid on, 22 lid off at 450", "500/350/10/100"),
            ("baked 20 lid on, 22 lid off at 450", "0/0/0/0"),
            ("Preheated the oven, 500 flour, 350 water, 10 salt, 100 starter", "500/350/10/100 \"Preheated the oven\""),
            ("flour 500\nwater 350\nsalt 10\nstarter 100\nbaked at 450, 20 lid on, 25 lid off", "500/350/10/100"),
            ("flour 500\nwater 350\nsalt 10\nstarter 100\nBaked 2 loaves, 20 covered, 25 uncovered", "500/350/10/100 p2"),
            ("Baked Saturday, 400 bread flour, 100 whole wheat, 380 water, 10 salt, 90 levain, 80 walnuts", "500/380/10/90 x80 \"Baked Saturday\""),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("문장으로 끝난 빌드 머리글 — 묶음에 설탕·꿀이 들어 있어도 뒤에 반죽 머리글이 있으면 빌드다")
    func review086() {
        let cases: [(String, String)] = [
            ("Build the levain!\n15g starter\n45g bread flour\n45g water\n8g honey\n\nFinal dough\n450g bread flour\n50g whole wheat\n360g water\n10g salt\n100g levain", "500/360/10/100"),
            ("Levain build.\n20g mother\n50g T80\n50g water\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("Sweet levain build.\n30g starter\n90g flour\n40g water\n15g sugar\n\nDough\n400g flour\n150g milk\n2 eggs (100g)\n60g sugar\n8g salt\n80g butter", "400/0/8/175 l250 x140"),
            ("Step 1: Build the stiff levain.\n25g starter\n75g flour\n35g water\n12g sugar\n\nStep 2: Mix the dough.\n350g flour\n120g milk\n8g salt\n120g levain", "350/0/8/120 l120"),
            ("**Levain build.**\n20g starter\n50g flour\n50g water\n5g brown sugar\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("Levain build (overnight).\n20g starter\n50g flour\n50g water\n1g diastatic malt\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("Levain build (sweet).\n20g starter\n50g flour\n25g water\n10g sugar\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("Levain build (milk levain).\n20g starter\n50g flour\n40g milk\n10g sugar\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("(Levain build)\n20g starter\n50g flour\n50g water\n5g sugar\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("르방 빌드 해요\n스타터 20g\n밀가루 50g\n물 50g\n설탕 5g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("스타터 밥주기!\n스타터 20g\n밀가루 50g\n물 50g\n요거트 5g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("스타터 리프레시.\n스타터 20g\n밀가루 50g\n물 50g\n몰트 1g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("르방 빌드 (스위트 스티프).\n스타터 20g\n밀가루 60g\n물 30g\n설탕 15g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("사워도우 스타터 먹이주기.\n스타터 20g\n밀가루 50g\n물 50g\n꿀 5g\n\n본반죽\n강력분 500g\n물 350g\n소금 10g\n르방 100g", "500/350/10/100"),
            ("Rafraîchi du levain (la veille au soir).\n20 g de levain chef\n50 g de farine T65\n50 g d'eau\n5 g de miel\n\nPâte\n500 g de farine\n350 g d'eau\n10 g de sel\n120 g de levain", "500/350/10/120"),
            ("Levain build (sweet)\n20g starter\n50g flour\n25g water\n10g sugar\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("Sweet levain build\n30g starter\n90g flour\n40g water\n15g sugar\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("I fed my starter last night.\n500g flour\n350g water\n10g salt\n100g starter", "500/350/10/100 \"I fed my starter last night.\""),
            ("Gaufres au levain (sans rafraîchi)\n250 g de farine\n300 g de lait\n100 g de levain\n5 g de sel\n30 g de sucre", "250/0/5/100 l300 x30 \"Gaufres au levain (sans rafraîchi)\""),
            ("Levain Bagels\n8 bagels\n\nDough\n500g flour\n280g water\n100g levain\n10g salt", "500/280/10/100 \"Levain Bagels\""),
            ("Don't forget to feed your starter!\n500g flour\n350g water\n10g salt\n100g starter\n20g honey", "500/350/10/100 x20"),
            ("Remember to build the levain the night before.\n500g flour\n350g water\n10g salt\n100g levain\n20g honey\n\nMethod\nMix.", "500/350/10/100 x20 \"Remember to build the levain the night before.\""),
            ("스타터 밥 주는 거 잊지 마세요!\n강력분 500g\n물 350g\n소금 10g\n르방 100g\n꿀 20g", "500/350/10/100 x20"),
            ("Levain build.\n20g starter\n50g flour\n50g water\n5g honey\n\nNotes\nKeep warm.\n\nDough\n500g flour\n375g water\n10g salt\n100g levain", "500/375/10/100"),
            ("Remember to feed your starter!\n500g flour\n350g water\n100g starter\n20g honey\n\nToppings\n30g sesame seeds\n20g oats", "500/350/0/100 x20"),
            ("Remember to feed your starter!\n500g flour\n350g water\n100g starter\n20g honey\n\nTopping\n30g sesame seeds", "500/350/0/100 x20"),
            ("Don't forget to refresh the levain.\n500g flour\n350g water\n100g levain\n20g honey\n\nFor the filling\n100g walnuts\n50g raisins", "500/350/0/100 x20 \"Don't forget to refresh the levain.\""),
            ("Feed your starter the night before.\n500g bread flour\n375g water\n100g starter\n30g olive oil\n\nAdd-ins\n100g olives\n10g rosemary", "500/375/0/100 x140 \"Feed your starter the night before.\""),
            ("르방은 미리 리프레시 해주세요.\n강력분 500g\n물 350g\n르방 100g\n꿀 20g\n\n토핑\n참깨 30g", "500/350/0/100 x20"),
            ("Rafraîchir le levain la veille.\n500 g de farine\n350 g d'eau\n100 g de levain\n20 g de miel\n\nGarniture\n100 g de noix", "500/350/0/100 x120 \"Rafraîchir le levain la veille.\""),
            ("Feed your starter the night before.\n500g bread flour\n375g water\n100g starter\n30g olive oil\n\nDay 2\n10g salt\n20g water", "500/395/10/100 x30 \"Feed your starter the night before.\""),
            ("Build the levain the night before.\n20g starter\n50g flour\n50g water\n5g sugar\n\nIngredients\n500g flour\n350g water\n10g salt\n100g levain", "500/350/10/100"),
            ("Build your levain.\n20g starter\n50g flour\n50g milk\n\nMain dough\n500g flour\n350g water\n10g salt", "500/350/10/120"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("배합 문장 뒤의 조각 — 이름에 양 하나가 붙었으면 나중에 넣는 부재료다 (온도·시간 자리의 수가 있어야 조리 문장)")
    func review087() {
        let cases: [(String, String)] = [
            ("강력분 300, 우유 200, 설탕 30, 소금 5, 이스트 3. 발효버터 30", "300/0/5/0 y3 l200 x60"),
            ("flour 500, water 350, salt 10, starter 100. olives 80 at the second fold", "500/350/10/100 x80"),
            ("flour 500, water 350, salt 10, starter 100. seed mix 60", "500/350/10/100 x60"),
            ("flour 500, water 350, salt 10, starter 100. Also add seeds 60.", "500/350/10/100 x60"),
            ("flour 500, water 350, salt 10, starter 100. add 100 raisins and 80 walnuts at the second fold", "500/350/10/100 x180"),
            ("500 flour, 375 water, 100 starter, 10 salt. I also add 30 olive oil", "500/375/10/100 x30"),
            ("farine 500, eau 350, sel 10, levain 100. graines au four 60", "500/350/10/100 x60"),
            ("밀가루 500, 물 350, 소금 10, 르방 100. 성형할 때 치즈 80", "500/350/10/100 x80"),
            ("밀가루 500, 물 350, 소금 10, 르방 100. 올리브 80은 폴딩 때", "500/350/10/100 x80"),
            ("강력분 500, 물 350, 소금 10, 르방 100. 폴딩 때 호두 80", "500/350/10/100 x80"),
            ("강력분 300, 우유 200, 설탕 30, 소금 5, 이스트 3. 버터 30은 믹싱 후반에", "300/0/5/0 y3 l200 x60"),
            ("밀가루 500, 물 350, 소금 10, 르방 100. 오븐에 구운 호두 80, 건포도 50", "500/350/10/100 x130"),
            ("강력분 500 물 350 소금 10 르방 100. 발효 후 치즈 100 넣기", "500/350/10/100 x100"),
            ("flour 500, water 350, salt 10, starter 100. toasted walnuts 100 added with the salt", "500/350/10/100 x100"),
            ("flour 500, water 350, salt 10, starter 100. steamed potato 120", "500/350/10/100 x120"),
            ("밀가루 500, 물 350, 소금 10, 르방 100. 구운 호두 80", "500/350/10/100 x80"),
            ("강력분 300, 우유 200, 소금 5, 이스트 3. 버터 30 나중에 넣기", "300/0/5/0 y3 l200 x30"),
            ("500 flour, 350 water, 100 starter, 10 salt. Baked at 450 for 20 then 425 for 25", "500/350/10/100"),
            ("flour 500, water 375, salt 10, starter 100. bake 20 lid on, 25 lid off at 230", "500/375/10/100"),
            ("flour 500, water 350, salt 10, starter 100. baked 230 for 45", "500/350/10/100"),
            ("flour 500, water 350, salt 10, starter 100. Bulk 5 hours, shape, fridge overnight, bake at 240.", "500/350/10/100"),
            ("밀가루 500, 물 350, 소금 10, 르방 100. 230도에서 45분 굽기", "500/350/10/100"),
            ("밀가루 500, 물 350, 르방 100, 소금 10. 발효 4시간, 230 오븐 40", "500/350/10/100"),
            ("밀가루 500, 물 350, 소금 10, 르방 100. 오븐 230", "500/350/10/100"),
            ("밀가루 500, 물 350, 소금 10, 르방 100. 폴딩 3", "500/350/10/100"),
            ("flour 500, water 350, salt 10, starter 100. fold 4", "500/350/10/100"),
            ("flour 500, water 350, salt 10, starter 100. oven 230", "500/350/10/100"),
            ("flour 500, water 350, salt 10, starter 100. bake 45", "500/350/10/100"),
            ("flour 500, water 350, salt 10, starter 100. rest 30", "500/350/10/100"),
            ("500 flour, 350 water, 100 starter, 10 salt\nbaked 20 lid on / 22 lid off at 450", "500/350/10/100"),
            ("1000 flour 750 water 200 levain 22 salt. mixed by hand, 4 folds, baked 250 20 min then 230 25 min", "1000/750/22/200"),
            ("flour 500, water 350, starter 100, salt 10. baked 45 covered", "500/350/10/100"),
            ("flour 500, water 350, starter 100, salt 10. Proof 12 in the fridge", "500/350/10/100"),
            ("flour 500, water 350, starter 100, salt 10. rest 30 then fold 4", "500/350/10/100"),
            ("flour 500, water 350, starter 100, salt 10. seeds 60 plus raisins 40", "500/350/10/100 x100"),
            ("flour 500, water 350, starter 100, salt 10. sugar 50 for 2 loaves", "500/350/10/100 x50 p2"),
            ("farine 500, eau 350, sel 10, levain 100. cuisson 45 à 240", "500/350/10/100"),
            ("farine 500, eau 350, sel 10, levain 100. noix 80 à la fin", "500/350/10/100 x80"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("더한다는 말로 이은 두 재료는 둘 다 읽는다 — then은 뒤가 아는 재료이거나 아는 재료 뒤에 양이 먼저 올 때만")
    func review088() {
        let cases: [(String, String)] = [
            ("우유 200 그리고 버터 30\n강력분 300\n설탕 30\n소금 5\n이스트 3", "300/0/5/0 y3 l200 x60"),
            ("flour 500 plus 100 raisins\nwater 350\nsalt 10\nstarter 100", "500/350/10/100 x100"),
            ("water 300 then 30 oil\nflour 500\nsalt 10\nstarter 100", "500/300/10/100 x30"),
            ("호두 80 그리고 크랜베리 60\n밀가루 500\n물 350\n소금 10\n르방 100", "500/350/10/100 x140"),
            ("Raisins 100 plus walnuts 80\nflour 500\nwater 350\nsalt 10\nstarter 100", "500/350/10/100 x180"),
            ("Sugar 50 plus honey 20\nflour 500\nwater 350\nsalt 10\nstarter 100", "500/350/10/100 x70"),
            ("butter 50 plus sugar 30\nflour 500\nwater 350\nsalt 10\nstarter 100", "500/350/10/100 x80"),
            ("500g flour plus 50g rye\n350g water\n10g salt\n100g starter", "550/350/10/100"),
            ("강력분 500g 그리고 통밀 50g\n물 350g\n소금 10g\n르방 100g", "550/350/10/100"),
            ("flour 500 plus rye 50\nwater 350\nsalt 10\nstarter 100", "550/350/10/100"),
            ("밀가루 500 그리고 통밀 50\n물 350\n소금 10\n르방 100", "550/350/10/100"),
            ("flour 500, water 350, salt 10, starter 100, rest 30 then 3 folds every 45", "500/350/10/100"),
            ("500 flour, 350 water, 100 starter, 10 salt, autolyse 30 then mix", "500/350/10/100"),
            ("water 350 then wait 30\nflour 500\nsalt 10\nstarter 100", "500/350/10/100"),
            ("물 350 그리고 30분 휴지\n밀가루 500\n소금 10\n르방 100", "500/350/10/100"),
            ("밀가루 500, 물 350, 르방 100, 소금 10, 오토리즈 30 그리고 폴딩 4", "500/350/10/100"),
            ("Water 700g then 50g after autolyse\nflour 1000g\nsalt 20g\nlevain 200g", "1000/750/20/200"),
            ("flour 500, water 350, starter 100, salt 10, bulk 4 then shape then fridge 12", "500/350/10/100"),
            ("bake 20 then 25 uncovered\nflour 500\nwater 350\nsalt 10\nstarter 100", "500/350/10/100"),
            ("flour 500\nwater 350 then rest 45\nsalt 10\nstarter 100", "500/350/10/100"),
            ("water 350 plus 20 later\nflour 500\nsalt 10\nstarter 100", "500/370/10/100"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("Pour N 뒤가 시간이면 분량이 아니다 — 틀 크기를 적은 줄은 제목도 재료도 아니다")
    func review089() {
        let cases: [(String, String)] = [
            ("Pour 12 heures\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100"),
            ("Pour 2 jours\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100"),
            ("Pour 30 minutes d'autolyse\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100"),
            ("Pour un moule à cake de 1 kg :\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100"),
            ("Pour 2 brioches\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100 p2"),
            ("Pour 10 pièces\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100 p10"),
            ("Pour 6 personnes\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100"),
            ("Pour un moule de 500 g\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100"),
            ("Pour 4 pains de campagne\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100 p4"),
            ("Pour 8 petits pains\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100 p8"),
            ("Brioche\nPour 2 brioches\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100 p2 \"Brioche\""),
            ("Pour 3 baguettes :\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100 p3"),
            ("Pour 12 h au frigo\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100"),
            ("Pour 2 nuits\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100"),
            ("Pain de mie\nPour 2 moules à cake de 500 g\n500 g de farine\n300 g d'eau\n10 g de sel\n100 g de levain", "500/300/10/100 \"Pain de mie\""),
            ("Pour 1 moule\n500 g de farine\n300 g d'eau\n10 g de sel", "500/300/10/0 p1"),
            ("Beurre pour le moule\n500 g de farine\n300 g d'eau\n10 g de sel", "500/300/10/0 \"Beurre pour le moule\""),
            ("500 g de farine\n300 g d'eau\n10 g de sel\n20 g de beurre pour le moule", "500/300/10/0 x20"),
            ("Ingrédients pour un moule de 28 cm :\n500 g de farine\n300 g d'eau\n10 g de sel", "500/300/10/0"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("새 규칙들도 글자 수에 비례하는 시간에 읽는다")
    func review090() {
        let slow = slowInputs([
            ("Water 700 " + (fill("then wait 30 ", 80000))),
            ("물 700 " + (fill("그리고 50 더 ", 80000))),
            ("flour 500, water 350, salt 10. " + (fill("bake at 250 for 20 then 25. ", 80000))),
            ("flour 500, water 350, salt 10. " + (fill("water 20g + 10g, ", 80000))),
            ("levain build " + (fill(". ", 80000)) + "b\n20g starter\n50g flour\n50g water"),
            ("levain build\n" + (fill(": ", 80000)) + "b\n20g starter\n50g flour\n50g water"),
            String(repeating: "Levain Bagels\n8 bagels\n\nDough\n500g flour\n350g water\n10g salt\n\n", count: 1300),
            ((String(repeating: "Rafraîchir le levain la veille\n\nIngrédients\n", count: 1800)) + "500 g de farine\n10 g de sel"),
            String(repeating: "르방 만들기\n", count: 11000),
            String(repeating: "Step 1: Build your levain\nBefore bed, mix together:\n20g starter\n50g flour\n50g water\n\n", count: 1000),
            ("Levain build\n" + (String(repeating: "Before bed, mix together:\n", count: 3000))),
            ("르방               본반죽\n" + (String(repeating: "스타터 20g          강력분 400g\n", count: 2800))),
            String(repeating: "르방               본반죽\n", count: 3800),
            fill("3 eggs (150g total) ", 80000),
            ("Matériel : " + (fill("banneton 750 g, cocotte 24 cm, ", 80000))),
            String(repeating: "[엄마] [오후 3:12] 강력분 500g\n", count: 3300),
            String(repeating: "Pour 2 brioches\n", count: 5000),
            ((fill("280g x 4 ", 80000)) + "로 분할"),
            fill("moule de 500 g ", 80000),
            String(repeating: "Morning: dough\n500g flour\n", count: 3000),
            fill("2 eggs (100g) + 1 yolk (20g) + ", 80000),
            ("baked 20 lid on " + (fill("/ 22 lid off at 450 ", 80000))),
            String(repeating: "Levain\n1 tbsp starter\n1/2 cup flour\n1/4 cup water\n\nDough\n500g flour\n10g salt\n\n", count: 1000),
            ("Baked this morning, " + (fill("500 flour, 350 water, ", 80000))),
            ("honey 20 " + (fill("plus oil 30 ", 80000))),
            ("flour 500, water 350, salt 10. " + (fill("olives 80 at the second fold, ", 80000))),
            String(repeating: "Levain build.\n20g starter\n50g flour\n50g water\n5g honey\n\n", count: 1300),
            ((String(repeating: "Build the levain!\n20g starter\n50g flour\n5g honey\n\nNotes\n", count: 1300)) + "Dough\n500g flour"),
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}

@Suite("이름 정리 — 일정 머리말·틀 크기")
struct NameCleanupTests {
    // 밀가루/물(바시나주 포함)/소금/르방 + b 바시나주, h 밝힌 르방 수분율 %, y 이스트(i 인스턴트), l 액체 합, x 기타 합, p 분할 개수, "이름",
    // | 뒤는 밀가루 이름
    let ko = "밀가루 600g, 물 390g, 르방 90g, 소금 17g"
    let en = "600g flour, 390g water, 90g levain, 17g salt"
    let fr = "600 g de farine, 390 g d'eau, 90 g de levain, 17 g de sel"

    func brief(_ text: String) -> String { briefNamed(text) }

    @Test("요일·날·때 뒤의 반죽 라벨은 시각만 적은 라벨처럼 머리글이다 — 첫 재료의 이름에 남지 않는다")
    func review091() {
        let cases: [(String, String)] = [
            ("사워도우 피자\n금 20:00 반죽: 밀가루 600g, 물 390g, 르방 90g, 소금 17g", "600/390/17/90 \"사워도우 피자\" | 밀가루"),
            ("금 20:00 반죽: 00 밀가루(카푸토) 600g, 물 390g, 르방 90g, 소금 17g", "600/390/17/90 | 밀가루(카푸토)"),
            ("사워도우 피자\n금요일 20:00 반죽: 밀가루 600g, 물 390g, 르방 90g, 소금 17g", "600/390/17/90 \"사워도우 피자\" | 밀가루"),
            ("사워도우 피자\n20:00 반죽: 밀가루 600g, 물 390g, 르방 90g, 소금 17g", "600/390/17/90 \"사워도우 피자\" | 밀가루"),
            ("사워도우 피자\n토요일 오후 8시 본반죽: 밀가루 600g, 물 390g, 르방 90g, 소금 17g", "600/390/17/90 \"사워도우 피자\" | 밀가루"),
            ("Pizza\n아침 반죽: 밀가루 600g, 물 390g, 르방 90g, 소금 17g", "600/390/17/90 \"Pizza\" | 밀가루"),
            ("피자\n2일차 아침 반죽: 밀가루 600g, 물 390g, 르방 90g, 소금 17g", "600/390/17/90 \"피자\" | 밀가루"),
            ("피자\n토 저녁 8시: 반죽: 밀가루 600g, 물 390g, 르방 90g, 소금 17g", "600/390/17/90 \"피자\" | 밀가루"),
            ("식빵\n전날 밤 반죽: 강력분 500g, 물 350g, 르방 100g, 소금 10g", "500/350/10/100 \"식빵\" | 강력분"),
            ("[1일차]\n저녁 9시: 르방 만들기 (스타터 25g, 밀가루 50g, 물 50g)\n\n[2일차]\n아침 9시: 본반죽 — 강력분 500g, 물 365g, 르방 100g, 소금 11g", "500/365/11/100 | 강력분"),
            ("Pizza\nFri 20:00 dough: flour 600g, water 390g, levain 90g, salt 17g", "600/390/17/90 \"Pizza\" | flour"),
            ("Pizza\nFri 8pm Dough: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
            ("Pizza\nMorning: dough: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
            ("Pizza\nSat morning dough: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
            ("Pizza\nFriday night 10pm: dough: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
            ("Pizza\nDay 1 evening dough: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
            ("Pizza\n- Sun, morning: final dough: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
            ("Pizza\nThu. night – dough – 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
            ("Saturday bake schedule\n\nFri 9:00 PM - feed starter: 20g starter, 60g flour, 60g water\nSat 8:00 AM - autolyse: 900g bread flour, 100g whole wheat, 720g water\n9:00 AM - add 200g levain\n9:30 AM - add 22g salt + 30g water", "1000/750/22/200 \"Saturday bake schedule\" | bread flour, whole wheat"),
            ("Pizza\nVen 20h pâte : 600 g de farine, 390 g d'eau, 90 g de levain, 17 g de sel", "600/390/17/90 \"Pizza\" | de farine"),
            ("Pain\nVendredi soir : pâte : 600 g de farine, 390 g d'eau, 90 g de levain, 17 g de sel", "600/390/17/90 \"Pain\" | de farine"),
            ("Pain\nLe matin pâte : 600 g de farine, 390 g d'eau, 90 g de levain, 17 g de sel", "600/390/17/90 \"Pain\" | de farine"),
            ("Pain\nJ1 20h pâte : 600 g de farine, 390 g d'eau, 90 g de levain, 17 g de sel", "600/390/17/90 \"Pain\" | de farine"),
            // 첫 줄의 일정 라벨은 제목이 아니다
            ("Le lendemain – pétrissage : 500 g de farine, 350 g d'eau, 10 g de sel, 100 g de levain", "500/350/10/100 | de farine"),
            // 시각만 적은 라벨처럼 반죽 머리글이라 앞의 토핑은 반죽 밖이다
            ("Pizza\nTopping\nMozzarella 200g\nNight dough: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
            ("Pizza\nTopping\nMozzarella 200g\n20:00 dough: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 \"Pizza\" | flour"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("요일·때 뒤의 르방 라벨은 지금처럼 빌드를 연다")
    func review092() {
        let cases: [(String, String)] = [
            ("Fri 20:00 levain: 50g flour, 50g water, 10g starter\nSat 09:00 dough: 450g flour, 300g water, 100g levain, 9g salt", "450/300/9/100 | flour"),
            ("Pizza\nMorning: levain: 20g starter, 100g flour, 100g water\nEvening: dough: 500g flour, 350g water, 10g salt", "500/350/10/220 \"Pizza\" | flour"),
            ("Fri: levain build: 10g starter, 50g flour, 50g water\nSat: dough: 500g flour, 350g water, 10g salt", "500/350/10/110 | flour"),
            ("Thu night poolish: 100g flour, 100g water, 0.1g yeast\nFri dough: 400g flour, 250g water, 10g salt", "400/250/10/200 y0.1 | flour"),
            ("Night before: levain build (10g starter + 50g flour + 50g water)\nDough: 500g flour, 350g water, 10g salt", "500/350/10/110 | flour"),
            ("식빵\n전날 밤: 르방: 스타터 20g, 밀가루 100g, 물 100g\n아침: 본반죽: 강력분 500g, 물 350g, 소금 10g, 르방 200g", "500/350/10/200 \"식빵\" | 강력분"),
            ("금 21:00 르방: 스타터 20g, 밀가루 50g, 물 50g\n토 09:00 반죽: 강력분 500g, 물 350g, 소금 10g", "500/350/10/120 | 강력분"),
            ("전날 밤: 르방 빌드 (스타터 10g + 밀가루 50g + 물 50g)\n반죽: 강력분 500g, 물 350g, 소금 10g", "500/350/10/110 | 강력분"),
            ("Pain\nVendredi soir : levain : 20 g de levain chef, 100 g de farine, 100 g d'eau\nSamedi matin : pâte : 500 g de farine, 350 g d'eau, 10 g de sel, 200 g de levain", "500/350/10/200 \"Pain\" | de farine"),
            ("J1 levain : 10 g de levain chef, 50 g de farine, 50 g d'eau\nJ2 pâte : 500 g de farine, 350 g d'eau, 10 g de sel", "500/350/10/110 | de farine"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("뒤가 반죽·르방 라벨이 아니거나 긴 이름이면 요일·때 낱말을 떼지 않는다")
    func review093() {
        let cases: [(String, String)] = [
            ("Sunday bread: 500g flour, 350g water, 10g salt, 100g levain", "500/350/10/100 \"Sunday bread\" | flour"),
            ("Dim sum dough: 300g flour, 150g water, 3g salt", "300/150/3/0 \"Dim sum dough\" | flour"),
            ("Morning bun dough: 500g flour, 300g milk, 8g salt", "500/0/8/0 l300 \"Morning bun dough\" | flour"),
            ("Morning: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 | Morning: flour"),
            ("Night before: 20g starter, 50g flour, 50g water\nDough: 500g flour, 350g water, 10g salt", "500/350/10/120 | flour"),
            ("Sun-dried tomato loaf\nSun dried tomato dough: 500g flour, 350g water, 10g salt, 100g levain", "500/350/10/100 \"Sun-dried tomato loaf\" | Sun dried tomato dough: flour"),
            ("오늘 반죽: 강력분 500g, 물 350g, 소금 10g", "500/350/10/0 \"오늘 반죽\" | 강력분"),
            ("아침 르방 50g, 강력분 500g, 물 350g, 소금 10g", "500/350/10/50 | 강력분"),
            // 프랑스어 mon(내)은 월요일이 아니다 — 떼면 짧은 르방 라벨이 되는 제목은 그대로 읽는다
            ("Mon pain au levain du dimanche : 500 g de farine, 350 g d'eau, 10 g de sel, 100 g de levain", "500/350/10/100 | de farine"),
            ("Mon pain au levain du dimanche 🥖: Eau : 400 g, • 400g water\nBeginner's Sourdough\n\nLevain:\nStarter: 20g\nBread flour: 40g\nWater: 40g", "40/840/0/20 | Bread flour"),
            ("Mon levain : 20 g de levain chef, 50 g de farine, 50 g d'eau\nPâte : 500 g de farine, 350 g d'eau, 10 g de sel, 100 g de levain", "500/350/10/100 | de farine"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("제목 끝의 틀(pour un moule …, for a … loaf tin)은 이름이 아니다 — 제목이 아닌 줄은 그대로")
    func review094() {
        let fr4 = "\nFarine 500 g\nEau 300 g\nSel 10 g\nLevain 100 g"
        let en4 = "\nBread flour 500g\nWater 300g\nSalt 10g\nLevain 100g"
        let cases: [(String, String)] = [
            ("Pain de mie pour un moule de 900 g" + fr4, "500/300/10/100 \"Pain de mie\" | Farine"),
            ("Pain de mie pour un moule à cake" + fr4, "500/300/10/100 \"Pain de mie\" | Farine"),
            ("Pain de mie pour un moule à cake de 1 kg" + fr4, "500/300/10/100 \"Pain de mie\" | Farine"),
            ("Brioche pour 2 moules de 500 g" + fr4, "500/300/10/100 \"Brioche\" | Farine"),
            ("Brioche pour un moule de 24 cm" + fr4, "500/300/10/100 \"Brioche\" | Farine"),
            ("Brioche pour deux moules" + fr4, "500/300/10/100 \"Brioche\" | Farine"),
            ("Pain de mie (pour un moule de 900 g)" + fr4, "500/300/10/100 \"Pain de mie\" | Farine"),
            ("Brioche, pour un moule de 900 g" + fr4, "500/300/10/100 \"Brioche\" | Farine"),
            ("Pain de mie - pour un moule de 900g" + fr4, "500/300/10/100 \"Pain de mie\" | Farine"),
            ("Brioche pour 1 moule" + fr4, "500/300/10/100 \"Brioche\" | Farine"),
            ("Pain de mie pour un moule de 30 x 10 cm" + fr4, "500/300/10/100 \"Pain de mie\" | Farine"),
            ("Sandwich loaf for a 900g loaf tin" + en4, "500/300/10/100 \"Sandwich loaf\" | Bread flour"),
            ("Honey oat bread for one 2 lb loaf pan" + en4, "500/300/10/100 \"Honey oat bread\" | Bread flour"),
            ("Brioche for 2 loaf tins" + en4, "500/300/10/100 \"Brioche\" | Bread flour"),
            ("Sandwich bread for a 9x5 loaf pan" + en4, "500/300/10/100 \"Sandwich bread\" | Bread flour"),
            ("Sandwich loaf for a loaf tin" + en4, "500/300/10/100 \"Sandwich loaf\" | Bread flour"),
            ("Sourdough sandwich loaf (for a 2 lb loaf tin)" + en4, "500/300/10/100 \"Sourdough sandwich loaf\" | Bread flour"),
            ("Sandwich loaf - for a 900g tin" + en4, "500/300/10/100 \"Sandwich loaf\" | Bread flour"),
            ("Pullman loaf for one 9x4 inch Pullman pan" + en4, "500/300/10/100 \"Pullman loaf\" | Bread flour"),
            ("Focaccia for a 9x13 pan" + en4, "500/300/10/100 \"Focaccia\" | Bread flour"),
            // 제목이 아닌 줄 — 틀뿐인 첫 줄은 분량 줄, 재료 줄의 틀 메모는 그대로
            ("Pour un moule de 900 g" + fr4, "500/300/10/100 | Farine"),
            ("Pain de mie\nPour un moule de 900 g" + fr4, "500/300/10/100 \"Pain de mie\" | Farine"),
            ("Pain de mie\nPour 2 moules à cake de 500 g" + fr4, "500/300/10/100 \"Pain de mie\" | Farine"),
            ("Pain de mie" + fr4 + "\nBeurre 30 g pour un moule de 900 g", "500/300/10/100 x30 \"Pain de mie\" | Farine"),
            ("Beurre 30 g pour un moule de 900 g" + fr4, "500/300/10/100 x30 | Farine"),
            ("Beurre pour le moule" + fr4, "500/300/10/100 \"Beurre pour le moule\" | Farine"),
            ("Sandwich loaf" + en4 + "\nButter 20g for a 900g loaf tin", "500/300/10/100 x20 \"Sandwich loaf\" | Bread flour"),
            ("Sandwich loaf\nFor a 900g loaf tin" + en4, "500/300/10/100 \"Sandwich loaf\" | Bread flour"),
            ("Sandwich loaf for 2 loaves" + en4, "500/300/10/100 p2 \"Sandwich loaf\" | Bread flour"),
            ("Bread for a crowd" + en4, "500/300/10/100 \"Bread for a crowd\" | Bread flour"),
            ("우유식빵 (식빵틀 1개)\n\n강력분 350g\n설탕 35g\n소금 6g\n드라이이스트 5g\n우유 230g\n무염버터 35g", "350/0/6/0 y5i l230 x70 p1 \"우유식빵\" | 강력분"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("일정 머리말·틀 규칙도 글자 수에 비례하는 시간에 읽는다")
    func review095() {
        let slow = slowInputs([
            ("Fri" + (String(repeating: " ", count: 80000)) + "x"),
            ("Fri" + (String(repeating: " ", count: 80000)) + "dough: 500g flour, 350g water"),
            ("금" + (String(repeating: " ", count: 80000)) + "반죽: 밀가루 500g"),
            ("전날" + (String(repeating: " ", count: 80000)) + "x"),
            ("Fri," + (String(repeating: " ", count: 80000)) + ",x"),
            ((fill("Fri ", 80000)) + "dough: 500g flour"),
            ("Pain" + (String(repeating: " ", count: 80000)) + "x\nFarine 500 g"),
            ("Pain " + (fill("pour ", 80000)) + "\nFarine 500 g"),
            ("Bread " + (fill("for a 1 ", 80000)) + "z\nFlour 500 g"),
            ("Bread for " + (fill("1x", 80000)) + " z\nFlour 500 g"),
            ("Pain " + (fill("pour un moule de 1 x ", 80000)) + "\nFarine 500 g"),
            ("Pain" + (fill(" -", 80000)) + " pour\nFarine 500 g"),
            ("Pain" + (fill(" (", 80000)) + "pour\nFarine 500 g"),
            String(repeating: "Sat morning dough: 5g flour, 3g water\n", count: 2000),
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}

@Suite("입력 정리 — 이름 끝 기호·전각 숫자")
struct InputCleanupTests {
    // 밀가루/물(바시나주 포함)/소금/르방 + b 바시나주, h 밝힌 르방 수분율 %, y 이스트(i 인스턴트), l 액체 합, x 기타 합, p 분할 개수, "이름",
    // | 뒤는 밀가루 이름, | l 액체 이름, | x 기타 재료 이름
    func brief(_ text: String) -> String {
        let i = parsed(text).input
        return (briefParts(text) + [
            "| " + i.flours.map(\.name).joined(separator: ", "),
            i.liquids.isEmpty ? "" : "| l " + i.liquids.map(\.name).joined(separator: ", "),
            i.extras.isEmpty ? "" : "| x " + i.extras.map(\.name).joined(separator: ", "),
        ]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    @Test("재료 이름 끝의 이모지·전각 공백은 걷고 겹친 공백은 한 칸으로 줄인다 — 이름 속의 괄호·숫자는 남긴다")
    func trailingSymbolsInNames() {
        let cases: [(String, String)] = [
            ("강력분 500g\n물 350g\n올리브유 20g ❤️\n소금 10g", "500/350/10/0 x20 | 강력분 | x 올리브유"),
            ("강력분\u{3000}500g\n물\u{3000}350g\n버터\u{3000}30g\n소금\u{3000}10g", "500/350/10/0 x30 | 강력분 | x 버터"),
            ("강력분 500g\n물 350g\n버터 30g ✌🏻\n커피 10g ☕︎\n소금 10g", "500/350/10/0 x40 | 강력분 | x 버터, 커피"),
            ("Bread flour 500g 👍🏽\nWater 350g\nMilk 100g 🥛\nEgg 50g ❤️‍🔥\nRaisins 50g 🇫🇷", "500/350/0/0 l150 x50 | Bread flour | l Milk, Egg | x Raisins"),
            ("Farine T80 500 g 🌾\nEau 350 g 💧\nSel 10 g 🧂\nLevain 100 g 🫙", "500/350/10/100 | Farine T80"),
            ("Pain de campagne\nFarine T80 500 g ✨\nEau 350 g\nSel 10 g\nLevain dur 100 g 🫙", "500/350/10/100 h50 \"Pain de campagne\" | Farine T80"),
            // %로 적어 그램으로 바꾼 재료도 같다
            ("강력분 500g\n물 70%\n소금 2%\n올리브유 3% 🫒", "500/350/10/0 x15 | 강력분 | x 올리브유"),
            ("Farine 500 g\nEau 70 %\nSel 2 %\nHuile d'olive 3 % 🫒", "500/350/10/0 x15 | Farine | x Huile d'olive"),
            // 이름의 일부 — 등급 번호·괄호는 남고, 수를 걷은 자리의 겹친 공백만 한 칸이 된다
            ("T80 500g ❤️\nWater 350g\nSalt 10g", "500/350/10/0 | T80"),
            ("Farine T65 (bio) 500 g 🌾\nEau 350 g\nSel 10 g", "500/350/10/0 | Farine T65 (bio)"),
            ("강력분  (코끼리표) 500g\n물 350g\n소금 10g", "500/350/10/0 | 강력분 (코끼리표)"),
            ("Morning: 600g flour, 390g water, 90g levain, 17g salt", "600/390/17/90 | Morning: flour"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("레시피 이름도 끝의 이모지·공백을 걷는다 — 이름 속의 이모지·%·괄호·마침표와 앱 배합표가 쓴 이름은 그대로")
    func trailingSymbolsInTitles() {
        let cases: [(String, String)] = [
            ("🍞 Country loaf 🍞\nBread flour 500g\nWater 350g\nSalt 10g", "500/350/10/0 \"Country loaf\" | Bread flour"),
            ("캉파뉴 75% 🍞\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"캉파뉴 75%\" | 강력분"),
            ("Pain de campagne (T80) 🥖\nFarine 500 g\nEau 350 g\nSel 10 g", "500/350/10/0 \"Pain de campagne (T80)\" | Farine"),
            ("Pain du dim. 🥖\nFarine 500 g\nEau 350 g\nSel 10 g", "500/350/10/0 \"Pain du dim.\" | Farine"),
            ("Pain de mie 🍞 :\nFarine 500 g\nEau 300 g", "500/300/0/0 \"Pain de mie\" | Farine"),
            ("Pain au levain\u{3000}\nFarine 500 g\nEau 350 g\nSel 10 g", "500/350/10/0 \"Pain au levain\" | Farine"),
            ("주말  캉파뉴 🍞 레시피\n강력분 500g\n물 350g", "500/350/0/0 \"주말 캉파뉴 🍞 레시피\" | 강력분"),
            // 걷고 나서 한 자소만 남으면 걷지 않는다
            ("A 🍞\nBread flour 500g\nWater 350g", "500/350/0/0 \"A 🍞\" | Bread flour"),
            // 앱이 쓴 이름 — 배합표 제목 줄(〔 〕를 지운 것도), 바로 아래가 앱 배합표 행인 줄
            ("〔캉파뉴 🍞〕 fiche technique\n\nT65  500 g  (100.0%)\n물 (본반죽)  350 g\n소금  10 g  (2.0%)", "500/350/10/0 \"캉파뉴 🍞\" | T65"),
            ("Baguette 🥖 — fiche technique\n\nT65  500 g  (100.0%)\nEau  350 g\nSel  10 g  (2.0%)", "500/350/10/0 \"Baguette 🥖\" | T65"),
            ("Pain 🥖\n\nT65  500 g  (100.0%)\nEau  350 g\nSel  10 g  (2.0%)", "500/350/10/0 \"Pain 🥖\" | T65"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("통계를 적은 % 줄은 끝에 이모지·전각 공백이 붙어도 재료가 아니다")
    func decoratedStatisticLines() {
        let cases: [(String, String)] = [
            ("강력분 500g\n손실률 3% 🔥\n물 70%\n소금 2%", "500/350/10/0 | 강력분"),
            ("강력분 500g\n물 70%\n소금 2%\n손실률\u{3000}3%", "500/350/10/0 | 강력분"),
            ("Bread flour 500g\nWater 70%\nSalt 2%\nExtraction 85% 🌾", "500/350/10/0 | Bread flour"),
            ("Bread flour 500g\nWater 70%\nSalt 2%\nProtein 12% 💪", "500/350/10/0 | Bread flour"),
            ("Farine T65 500 g\nEau 70 %\nSel 2 %\nTaux de cendres 0,55 % ✨", "500/350/10/0 | Farine T65"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("전각 숫자·％·（）·，·：와 전각 로마자 단위는 반각처럼 읽는다 — ½·㎏·위 첨자 같은 다른 호환 글자는 그대로")
    func fullWidthCharacters() {
        let cases: [(String, String)] = [
            ("강력분 ５００g\n물 ３５０g\n소금 １０g\n르방 １００g", "500/350/10/100 | 강력분"),
            ("강력분 ５００ｇ\n물 ３５０ｇ\n소금 １．５ｇ\n르방 １００ｇ", "500/350/1.5/100 | 강력분"),
            ("밀가루 １，０００ｇ\n물 ７００ｍｌ\n소금 ２０ｇ", "1000/700/20/0 | 밀가루"),
            ("강력분（T６５） ５００g\n물 ３５０g，소금 １０g", "500/350/10/0 | 강력분(T65)"),
            ("강력분 500g，물 350g，소금 10g，르방 100g", "500/350/10/100 | 강력분"),
            ("강력분 500g\n물（３０도） ３５０g\n소금 10g", "500/350/10/0 | 강력분"),
            ("Bread flour ５００ｇ\nWater ７０％\nSalt ２％\nStarter ２０％", "500/350/10/100 | Bread flour"),
            ("Farine T６５ : ５００ g\nEau : ３５０ g\nSel : １０ g\nLevain : １００ g", "500/350/10/100 | Farine T65"),
            ("Farine ５００ｇ\nEau ３５０ｇ（３０°C）\nSel １０ｇ", "500/350/10/0 | Farine"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
        #expect(RecipeTextParser.cleanForParsing("강력분 ５００ｇ（７０％）：１，０００ｇ，물 ３５０ｇ") == "강력분 500g(70%):1,000g, 물 350g")
        #expect(RecipeTextParser.cleanForParsing("밀가루 1㎏\n버터 ½컵\nＦｉｎ．\nx²") == "밀가루 1㎏\n버터 1/2컵\nFin．\nx²")
    }

    @Test("전각 마침표·쉼표 — 줄 머리의 차례 번호와, 단위가 따르지 않는 두 수 사이는 소수점·천 단위가 아니다")
    func fullWidthPeriodsAndCommas() {
        let cases: [(String, String)] = [
            // 줄 머리 차례 번호 + 소수로는 어색한 그램(세 자리, 0으로 끝나는 두 자리)
            ("1．500g 강력분\n2．350g 물\n3．10g 소금", "500/350/10/0 | 강력분"),
            ("１．５００ｇ 강력분\n２．３５０ｇ 물\n３．１０ｇ 소금", "500/350/10/0 | 강력분"),
            ("1．200g 밀가루\n2．100g 물", "200/100/0/0 | 밀가루"),
            ("3．10g 소금\n강력분 500g", "500/0/10/0 | 강력분"),
            ("step 1．500g flour\n2．350g water", "500/350/0/0 | flour"),
            ("１．강력분\u{3000}５００ｇ\n２．물\u{3000}３５０ｇ\n３．소금\u{3000}１０ｇ", "500/350/10/0 | 강력분"),
            // 소수는 그대로 — 킬로그램, 한 자리
            ("１．５ｋｇ 강력분\n물 1000g", "1500/1000/0/0 | 강력분"),
            ("0．5g 이스트\n강력분 500g", "500/0/0/0 y0.5 | 강력분"),
            // 단위가 따르지 않는 두 수 사이의 쉼표는 띄어 쓴 쉼표다
            ("강력분 500g\n물 350g\n소금 10g\n3，4등분", "500/350/10/0 p4 | 강력분"),
            ("강력분 500g\n물 350g\n소금 10g\n２，３개로 분할", "500/350/10/0 p3 | 강력분"),
            ("강력분 300，200 물，소금 5", "300/200/5/0 | 강력분"),
            ("강력분 ５００，３５０ 물，１０ 소금", "500/350/10/0 | 강력분"),
            ("물 350，10 소금，강력분 500", "500/350/10/0 | 강력분"),
            // 단위가 따르는 수와, 앞 묶음이 한두 자리인 천 단위는 수 안의 쉼표다
            ("밀가루 1，000\n물 700", "1000/700/0/0 | 밀가루"),
            ("밀가루 12，500\n물 9000", "12500/9000/0/0 | 밀가루"),
            ("강력분 1，5kg\n물 1000g", "1500/1000/0/0 | 강력분"),
            ("소금 9，5g\n강력분 500g", "500/0/9.5/0 | 강력분"),
            // 글자가 따르지 않는 한두 자리 소수는 수 안의 쉼표다 — 날짜("３，２０２４")는 아니다
            ("Farine T65 1000 g\nEau 700 g\nSel ２１，５\nLevain 200 g", "1000/700/21.5/200 | Farine T65"),
            ("５００ｇ flour\n３５０g water\n１０ｇ salt\n１００ｇ starter\nPosted on March ３，２０２４", "500/350/10/100 | flour"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("옮기지 않는 전각 기호가 수에 붙었거나 재료를 가르고 잇는 줄은 쓴 그대로 둔다 — 수만 반각이 되어 엉뚱한 재료가 되지 않게")
    func fullWidthLinesKeptAsWritten() {
        let cases: [(String, String)] = [
            // 가르고 잇는 기호(＝ ／ ＋ ＆)나 수에 붙은 기호(． ＄)가 남는 줄
            ("강력분 500g\n물 350g\n소금 10g\n계량컵 １컵 ＝ ２４０ｍｌ", "500/350/10/0 | 강력분"),
            ("강력분 500g\n버터 １／２컵\n물 350g\n소금 10g", "500/350/10/0 | 강력분"),
            ("１２／３ 굽기 기록\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"１２／３ 굽기 기록\" | 강력분"),
            ("식빵 Ｎｏ．２\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"식빵 Ｎｏ．２\" | 강력분"),
            ("Ｎｏ．１ 식빵\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"Ｎｏ．１ 식빵\" | 강력분"),
            ("식빵 ｖｅｒ．２\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"식빵 ｖｅｒ．２\" | 강력분"),
            ("강력분\u{3000}５００ｇ\n물\u{3000}３５０ｇ\n소금\u{3000}１／２\u{3000}작은술\n이스트\u{3000}１／４\u{3000}ｔｓｐ", "500/350/0/0 | 강력분"),
            ("강력분 500g\n물 350g\n소금 10g\n＄５\u{3000}정도", "500/350/10/0 | 강력분"),
            // 그 줄은 읽지 않는다 — 수만 반각으로 바꾸면 물이 50g, 소금이 20g, 우유가 '버터 ／ 우유'가 된다
            ("강력분 500g\n물 ３００ｇ＋５０ｇ\n소금 10g", "500/0/10/0 | 강력분"),
            ("강력분 300g\n버터 ３０ｇ ／ 우유 ２００ｇ", "300/0/0/0 | 강력분"),
            ("강력분 500g\n소금 １０ｇ ＆ 설탕 ２０ｇ", "500/0/0/0 | 강력분"),
            // 수에 붙지 않은 꾸밈 기호는 남겨 두고 읽는다
            ("강력분\u{3000}５００ｇ\u{3000}＜유기농＞\n물\u{3000}３５０ｇ", "500/350/0/0 | 강력분 ＜유기농＞"),
            ("ｅ．ｇ．\u{3000}강력분\u{3000}５００ｇ\n물\u{3000}３５０ｇ", "500/350/0/0 | e．g． 강력분"),
            ("강력분\u{3000}５００ｇ\u{3000}＠코끼리\n물\u{3000}３５０ｇ", "500/350/0/0 | 강력분 ＠코끼리"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("앱 배합표의 제목 줄과 재료 행은 전각 글자가 든 이름도 앱이 쓴 그대로다")
    func appFicheFullWidthNames() {
        let cases: [(String, String)] = [
            ("〔빵：실험，２차〕 fiche technique\n\nＴ６５  500.0 g  (90.9%)\n물 (본반죽)  350.0 g\n바시나주  20.0 g\n소금  10.0 g  (1.8%)\n르방 (리퀴드 liquide 100%)  100.0 g  (18.2%)\n  ↳ 속 밀가루  50.0 g  (PFF 9.1%)\n우유（전지）  50.0 g  (9.1%) · 수분 88.0%\n이스트 (인스턴트 드라이)  2.0 g  (0.4%)\n호두，건포도  30.0 g  (5.5%)\n\n총 밀가루  550.0 g\n총 물  464.0 g\n총 수분율  84.4%\n총 반죽 무게  1062.0 g\n분할 2개 — 개당 531.0 g\n\n%는 총 밀가루 대비", "500/370/10/100 b20 h100 y2i l50 x30 p2 \"빵：실험，２차\" | Ｔ６５ | l 우유（전지） | x 호두，건포도"),
            ("〔ＡＢＣ 식빵 １．５배〕 fiche technique\n\n１００％ 호밀  500.0 g  (100.0%)\n물 (본반죽)  350.0 g\n소금  10.0 g  (2.0%)\n토핑：깨  30.0 g  (6.0%)", "500/350/10/0 x30 \"ＡＢＣ 식빵 １．５배\" | １００％ 호밀 | x 토핑：깨"),
            ("> 〔No．２ 빵〕 fiche technique\n> \n> 통밀 １．５  500.0 g  (100.0%)\n> 물 (본반죽)  350.0 g\n> 소금，후추  10.0 g  (2.0%)", "500/350/10/0 \"No．２ 빵\" | 통밀 １．５"),
            // 전각으로 옮겨 쓴 배합표 행과, 한 수 안에 두 폭이 섞인 행은 쓴 그대로가 아니라 반각으로 읽는다
            ("〔shokupan 배합〕 fiche technique\n\n강력분  ５００.０ ｇ  (１００.０％)\nMixinｇ water  ３５０.０ ｇ\nSalt  １０.０ ｇ  (２.０％)\nLiquid levain １００％  １００.０ ｇ  (２０.０％)", "500/350/10/100 h100 \"shokupan 배합\" | 강력분"),
            ("〔Everyday Rye〕 fiche technique\n\nrye flour  300.0 g  (60.0%)\nbread flour  200.0 g  (40.0%)\n물 (본반죽)  350.0 g\n소금  10.0 g  (2.0%)\n르방 (리퀴드 liquide １０0%)  100.0 g  (20.0%)", "500/350/10/100 h100 \"Everyday Rye\" | rye flour, bread flour"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("한 자소 제목·상표 기호·모르는 이름 자리의 그림 글자는 남긴다 — 재료 이름은 아는 재료 이름 뒤와 양 뒤에 붙인 꾸밈만 걷는다")
    func namesKeptAsWritten() {
        let cases: [(String, String)] = [
            // 걷고 한 자소만 남는 제목은 그대로
            ("빵 🍞\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"빵 🍞\" | 강력분"),
            ("中 🍞\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"中 🍞\" | 강력분"),
            ("🍞a🍞\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"a🍞\" | 강력분"),
            ("👨\u{200D}🍳a 🍞\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"a 🍞\" | 강력분"),
            ("A 🍞\n분할 2개\n\nT65  500 g  (100.0%)\n물  350 g\n소금  10 g  (2.0%)", "500/350/10/0 p2 \"A 🍞\" | T65"),
            // 상표 기호는 이름의 일부다
            ("KAMUT® 500g\nWater 350g\nSalt 10g", "500/350/10/0 | KAMUT®"),
            ("500g KAMUT®\n350g water", "500/350/0/0 | KAMUT®"),
            ("Bread flour 500g\nWater 350g\nNutella® 50g\nPhiladelphia™ 100g", "500/350/0/0 x150 | Bread flour | x Nutella®, Philadelphia™"),
            ("Farine de Kamut® 500 g\nEau 350 g\nSel 10 g", "500/350/10/0 | Farine de Kamut®"),
            ("Pain au Kamut®\nFarine 500 g\nEau 350 g\nSel 10 g", "500/350/10/0 \"Pain au Kamut®\" | Farine"),
            ("Weizenbrot ©\nBread flour 500g\nWater 350g", "500/350/0/0 \"Weizenbrot ©\" | Bread flour"),
            // 유니코드 17이 그림 글자에서 뺀 기호(★ ♪ ☐ …)는 기기의 유니코드 자료(iOS 17·18은 아직 그림 글자)와 상관없이 이름의 일부다 —
            // 그림 글자로 남은 ♥는 걷는다
            ("식빵 ★\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"식빵 ★\" | 강력분"),
            ("식빵 ♥\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"식빵\" | 강력분"),
            ("강력분 500g ♪\n물 350g\n버터 30g ★", "500/350/0/0 x30 | 강력분 ♪ | x 버터 ★"),
            // 모르는 이름 뒤(양 앞)의 그림 글자는 이름일 수 있다 — 아는 재료 이름 뒤의 것과 양 뒤에 붙인 꾸밈(그 수만큼)만 걷는다
            ("강력분 500g\n물 350g\n무염 🧈 30g\n구운 🥜 50g", "500/350/0/0 x80 | 강력분 | x 무염 🧈, 구운 🥜"),
            ("Flour 500g\nWater 350g\nDried 🍅 30g\nUnsalted 🧈 30g", "500/350/0/0 x60 | Flour | x Dried 🍅, Unsalted 🧈"),
            ("500g Raisins 🇫🇷\n500g flour\n350g water", "500/350/0/0 x500 | flour | x Raisins 🇫🇷"),
            ("강력분 500g\n물 350g\n우유 (전지) 🥛 100g\n소금 10g", "500/350/10/0 l100 | 강력분 | l 우유 (전지)"),
            ("500g bread flour 🌾\n350g water 💧\n10g salt 🧂\n100g starter", "500/350/10/100 | bread flour"),
            ("강력분 🌾 500g\n물 350g\n소금 10g", "500/350/10/0 | 강력분"),
            ("강력분 500g\n물 350g\n무염 🧈 30g 👍\n소금 10g", "500/350/10/0 x30 | 강력분 | x 무염 🧈"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("물·소금·르방의 비율을 적은 줄은 그 재료의 %다 — 그 밖의 비율·통계 줄은 재료가 아니다")
    func ingredientRatioLines() {
        let cases: [(String, String)] = [
            ("강력분 500g\n물 70%\n소금 2%\n르방 비율 20% ✨", "500/350/10/100 | 강력분"),
            ("강력분 500g\n물 비율 70%\n소금 비율 2%\n르방 비율 20%", "500/350/10/100 | 강력분"),
            ("Farine 500 g\nEau 70 %\nTaux de sel 2 %\nLevain 20 %", "500/350/10/100 | Farine"),
            // 그 밖의 비율·통계 줄은 여전히 재료가 아니다
            ("강력분 500g\n물 70%\n소금 2%\n설탕 비율 5% 🍬", "500/350/10/0 | 강력분"),
            ("강력분 500g\n물 70%\n소금 2%\n손실률 3%", "500/350/10/0 | 강력분"),
            ("Farine 500 g\nEau 70 %\nSel 2 %\nTaux de cendres 0,55 %", "500/350/10/0 | Farine"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("전각 마침표 — 번호가 이어지는 줄의 차례 번호와, 단위가 아닌 글자가 붙은 수 앞의 외톨이 번호는 소수점이 아니다")
    func fullWidthListNumbers() {
        let cases: [(String, String)] = [
            // 번호가 이어지는 줄은 무엇이 따르든 차례 번호다 — 빈 줄·글머리 기호·들여쓰기를 건너 본다
            ("강력분 500g\n물 350g\n소금 10g\n르방 100g\n\n１．오토리즈 １시간\n２．１차 발효 ４시간\n３．２차 발효 １시간\n４．２３０도 ４０분", "500/350/10/100 | 강력분"),
            ("강력분 ５００ｇ\n물 ３５０ｇ\n소금 １０ｇ\n\n１．오토리즈 ３０분\n２．６개로 분할\n３．２３０도 ２０분", "500/350/10/0 p6 | 강력분"),
            ("1．350 ml 물\n2．500 g 강력분\n3．9 g 소금", "500/350/9/0 | 강력분"),
            ("1．500 강력분\n2．350 물\n3．10 소금", "500/350/10/0 | 강력분"),
            ("1．500그램 강력분\n2．350그램 물\n3．10그램 소금", "500/350/10/0 | 강력분"),
            ("1．500 grams flour\n2．350 grams water", "500/350/0/0 | flour"),
            ("1．9g 소금\n2．3g 이스트\n3．500g 강력분\n4．350g 물", "500/350/9/0 y3 | 강력분"),
            ("1．1kg 강력분\n2．700g 물\n3．20g 소금", "1000/700/20/0 | 강력분"),
            ("- 1．500g 강력분\n- 2．350g 물", "500/350/0/0 | 강력분"),
            ("\u{3000}1．500g 강력분\n\u{3000}2．350g 물", "500/350/0/0 | 강력분"),
            ("１．８ｇ 소금\n\n２．４００ｇ 강력분\n３．２８０ｇ 물", "400/280/8/0 | 강력분"),
            // 단위가 붙은 한두 자리 소수끼리는 번호가 이어져도 소수다
            ("１．５ｋｇ 강력분\n２．５ｇ 이스트\n물 １０５０ｇ", "1500/1050/0/0 y2.5 | 강력분"),
            ("０．５ｇ 이스트\n１．５ｋｇ 강력분", "1500/0/0/0 y0.5 | 강력분"),
            // 이어지는 번호가 없고 단위가 아닌 글자가 붙은 수가 따르는 줄은 쓴 그대로 둔다 — 날짜·표 칸의 소수는 소수점이다
            ("강력분 500g\n물 350g\n소금 10g\n\n2．6개로 분할", "500/350/10/0 p6 | 강력분"),
            ("강력분 500g\n물 350g\n소금 10g\n\n3．4등분해서 성형", "500/350/10/0 p4 | 강력분"),
            ("１．５배 식빵\n강력분 750g\n물 525g\n소금 15g", "750/525/15/0 \"１．５배 식빵\" | 강력분"),
            ("２４．１２．１９ 캄파뉴\n강력분 500g\n물 350g\n소금 10g", "500/350/10/0 \"캄파뉴\" | 강력분"),
            ("％\tIngrｅdiｅnｔ\tg\n100\tFlouｒ\t10０0\n７8\tＷａｔｅr\t７80\n２0\tＬevaiｎ\t200\n2．２\tSalt\t２2", "1000/780/22/200 | Flour"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("전각 쉼표가 단위 앞의 두 수를 가르는 줄은 쓴 그대로 둔다 — 전각 숫자 줄의 물결표·전각 공백·해시태그는 반각처럼 읽는다")
    func fullWidthCommaBeforeUnit() {
        let cases: [(String, String)] = [
            // 단위 앞의 두 수를 가르는 쉼표 — 한 자리 묶음의 천 단위와 0으로 끝나지 않는 소수만 수 안이다
            ("물 350，370g\n강력분 500g\n소금 10g", "500/370/10/0 | 강력분"),
            ("강력분 100，500g\n물 70，350g\n소금 2，10g", "500/350/10/0 | 강력분 ，"),
            ("설탕 30，40g\n강력분 500g", "500/0/0/0 x40 | 강력분 | x 설탕 ，"),
            ("우유 200，250ml\n강력분 500g", "500/0/0/0 l250 | 강력분 | l 우유 ，"),
            ("통밀 50，350g 물\n강력분 500g", "500/350/0/0 | 강력분"),
            ("T65，４００ｇ\nT80，１００ｇ\n물，３５０ｇ", "500/350/0/0 | T65,, T80,"),
            ("Pain complet\n300 g de farine T150，200 g de farine T65，380 g d'eau，150 g de levain dur，10 g de sel", "500/380/10/150 h50 \"Pain complet\" | de farine T150, de farine T65"),
            // 전각 숫자를 쓴 줄의 물결표는 범위, 전각 공백은 띄어쓰기, 글자 앞의 샵은 해시태그다 — 반각 숫자 줄은 쓴 그대로
            ("강력분 ５００ｇ\n물 ３５０～３７０ｇ\n소금 １０ｇ", "500/370/10/0 | 강력분"),
            ("강력분 ５００ｇ\n물 ３５０ｇ（３０～３５도）\n소금 １０ｇ", "500/350/10/0 | 강력분"),
            ("이스트 １～２ｇ\n강력분 ５００ｇ\n물 ３５０ｇ\n소금 ９～１０ｇ", "500/350/10/0 y2 | 강력분"),
            ("버터 10～20g\n강력분 500g", "500/0/0/0 x20 | 강력분 | x 버터 ～"),
            ("＃홈베이킹 ＃사워도우 ＃르방１００ｇ\n강력분 500g\n물 350g", "500/350/0/0 | 강력분"),
            ("강력분 ５００ｇ ＃홈베이킹\n물 ３５０ｇ", "500/350/0/0 | 강력분"),
            ("강력분 500g\n물 350g\n소금 10g\n＊\u{3000}２５０ｇ\u{3000}ｘ\u{3000}２개", "500/350/10/0 | 강력분"),
            ("강력분\u{3000}５００\u{3000}ｇ\n물\u{3000}３５０\u{3000}ｇ", "500/350/0/0 | 강력분"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("물·소금·르방 낱말 하나의 비율만 그 재료다 — 그 재료가 든 다른 비율·통계는 % 배합에서도 재료가 아니다")
    func singleWordRatioLines() {
        let cases: [(String, String)] = [
            ("강력분 500g\n물 70%\n소금 2%\n르방 20%\n물 흡수율 62%", "500/350/10/100 | 강력분"),
            ("밀가루 1000g 기준\n물 70%\n소금 2%\n르방 20%\n르방 팽창률 200%", "1000/700/20/200 | 밀가루 기준"),
            ("강력분 500g\n물 70%\n소금 2%\n르방 20%\n르방 내 물 비율 50%", "500/350/10/100 | 강력분"),
            ("강력분 500g\n물 70%\n소금 2%\n르방 20%\n소금물 비율 5%", "500/350/10/100 | 강력분"),
            ("강력분 500g\n물 70%\n소금 2%\n르방 20%\n통밀 르방 비율 50%", "500/350/10/100 | 강력분"),
            ("Farine T65 500 g\nEau 70 %\nSel 2 %\nLevain 20 %\nTaux de perte en eau 15 %", "500/350/10/100 | Farine T65"),
            ("Farine T65 500 g\nEau 70 %\nSel 2 %\nLevain 20 %\nTaux d'absorption d'eau 62 %", "500/350/10/100 | Farine T65"),
            // 낱말 하나의 비율은 붙여 써도, 프랑스어 taux d'…도 그 재료다
            ("Farine 500 g\nTaux d'eau 70 %\nTaux de sel 2 %\nTaux de levain 20 %", "500/350/10/100 | Farine"),
            ("강력분 500g\n물비율 70%\n소금비율 2%\n르방비율 20%", "500/350/10/100 | 강력분"),
        ]
        for (text, want) in cases {
            #expect(brief(text) == want, "\(text)")
        }
    }

    @Test("이름 끝 정리·전각 글자도 글자 수에 비례하는 시간에 읽는다")
    func cleanupInputsStayLinear() {
        // 이모지(서로게이트 쌍)를 반으로 자르지 않게 단위의 배수로 늘인다
        let slow = slowInputs([
            ("강력분 500g" + (String(repeating: "❤️", count: 40000)) + "\n물 350g"),
            ("버터" + (String(repeating: "\u{3000}", count: 80000)) + "30g\n강력분 500g"),
            ((String(repeating: "５", count: 80000)) + "ｇ flour"),
            ("강력분 500g\n손실률 3%" + (String(repeating: " 🔥", count: 27000)) + "\n물 70%\n소금 2%"),
            ("Pain" + (String(repeating: " 🍞 -", count: 16000)) + "\nFarine 500 g"),
            ("Pain" + (String(repeating: "🍞]", count: 27000)) + "\nFarine 500 g"),
            ("강력분 " + (String(repeating: "５，", count: 40000)) + "g"),
            ((String(repeating: "，", count: 80000)) + "\n강력분 500g"),
            ("강력분" + (String(repeating: " \u{3000}", count: 40000)) + "x 500g\n물 350g"),
            ("강력분 " + (String(repeating: "1，", count: 40000)) + "000g"),
            ("강력분 " + (String(repeating: "１，０００", count: 16000))),
            ((String(repeating: "１２，", count: 27000)) + "\n강력분 500g"),
            ("1．" + (String(repeating: "0", count: 80000)) + "g 강력분"),
            ("강력분 500g\n" + (String(repeating: "Ｎｏ．２ ", count: 16000))),
            ("강력분 500g\n버터 " + (String(repeating: "🧈", count: 20000)) + " 30g " + (String(repeating: "❤️", count: 20000))),
            ("〔빵〕 fiche technique\n" + (String(repeating: "Ｔ６５  500.0 g  (100.0%)\n", count: 3400))),
            String(repeating: "１．５ｇ\n２．５ｇ\n", count: 13000),
            String(repeating: "１．ａ\n\n\n\n", count: 10000),
            ("１．오토리즈\n" + (String(repeating: "\u{3000}\n", count: 40000)) + "２．１차"),
            ("１．" + (String(repeating: "５", count: 80000)) + "ｇ 강력분"),
            ("７０，" + (String(repeating: "３", count: 80000)) + "ｇ"),
            ("물 " + (String(repeating: "１～", count: 40000)) + "ｇ"),
            ("강력분 500g\n물 70%\n소금 2%\n" + (String(repeating: "물", count: 80000)) + " 비율 3%"),
        ])
        #expect(slow.isEmpty, "\(slow)")
    }
}
