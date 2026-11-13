import Foundation

/// 레시피 텍스트 → 배합 규칙 기반 파서.
/// Apple Intelligence를 쓸 수 없는 기기의 폴백이자, OCR 결과의 1차 해석기.
/// 키워드는 한국어·영어·프랑스어 제빵 용어를 커버한다.
/// 웹(src/lib/recipeParser.ts)과 규칙·테스트를 동일하게 유지할 것.
///
/// 처리 순서: 머리 기호 제거 → SNS 토큰·키캡 번호 제거 → 온도·시간·차수 표기 제거 → 구분자 분할
/// → 섹션 인식(르방 빌드/본반죽/공정) → 재료 분류.

public struct ParsedRecipeText: Equatable, Sendable {
    public var name: String?
    public var input: DoughInput
    /// 재료로 인식된 줄 수 — 0이면 인식 실패로 판단
    public var matchedLineCount: Int
    /// 르방 수분율을 텍스트가 직접 밝혔는지(30~150%, 리퀴드/뒤흐 키워드, 풀리시·비가) — 기본값·빌드 섹션 추정은 false
    public var levainHydrationExplicit: Bool
    /// 공정(만드는 법) 머리글부터 끝까지의 원문 — 레시피 노트로 저장한다. 없으면 nil
    public var methodNote: String?
    /// 분량 표기("2개 분량", "2 loaves", 배합표의 "분할 2개 — 개당")에서 읽은 분할 개수. 없으면 nil
    public var pieces: Double?

    public init(
        name: String?, input: DoughInput, matchedLineCount: Int, levainHydrationExplicit: Bool = false,
        methodNote: String? = nil, pieces: Double? = nil
    ) {
        self.name = name
        self.input = input
        self.matchedLineCount = matchedLineCount
        self.levainHydrationExplicit = levainHydrationExplicit
        self.methodNote = methodNote
        self.pieces = pieces
    }
}

public enum RecipeTextParser {
    static let rx = String.CompareOptions.regularExpression

    // MARK: 토큰

    /// percent: %, mass: 무게 단위(g로 환산), measure: 컵·스푼·개수(그램이 아님), bare: 단위 없음
    enum NumberKind: Sendable { case percent, mass, measure, bare }

    /// 단위별 분류·g 환산 계수 — 표에 없는 단위(컵·스푼·개수)는 measure
    static let units: [String: (kind: NumberKind, factor: Double)] = [
        "%": (.percent, 1),
        "kg": (.mass, 1000), "㎏": (.mass, 1000), "키로": (.mass, 1000), "킬로": (.mass, 1000),
        "g": (.mass, 1), "gr": (.mass, 1), "gram": (.mass, 1), "grams": (.mass, 1),
        "gramme": (.mass, 1), "grammes": (.mass, 1), "그램": (.mass, 1),
        "ml": (.mass, 1),
        "oz": (.mass, 28.349523125), "ounce": (.mass, 28.349523125), "ounces": (.mass, 28.349523125),
        "lb": (.mass, 453.59237), "lbs": (.mass, 453.59237),
        "pound": (.mass, 453.59237), "pounds": (.mass, 453.59237),
    ]

    static let kgUnits: Set<String> = ["kg", "㎏", "키로", "킬로"]
    static let lbUnits: Set<String> = ["lb", "lbs", "pound", "pounds"]
    static let ozUnits: Set<String> = ["oz", "ounce", "ounces"]

    /// 줄 단위 숫자 토큰.
    /// "T65"처럼 영문자에 붙은 숫자는 양이 아니므로 제외 — 경계 문자를 함께 매칭한다.
    /// 단위: % 는 수분율, kg류·oz·lb 는 g로 환산, 컵·스푼·개수·배합("1배합")은 그램이 아니다.
    /// 캡처 1: 분수("1/2", "3 3/4") — 두 자리까지만, "350/370g" 같은 범위·두 배합 표기는 분수가 아니다
    /// 캡처 2: 수 — 천 단위 구분은 쉼표·NBSP류 공백, 일반 공백은 무게 단위가 뒤따르고 앞자리가 한 자리일 때만
    ///   ("1 000 g" — "type 65 500 g"·"Farine 100 500 g"의 앞 수는 별개)
    /// 캡처 3: 단위 — 단어 중간("500g을", "gâteau")은 단위가 아니다
    static func numberTokens(in line: String) -> [(value: Double, kind: NumberKind)] {
        var tokens: [(Double, NumberKind)] = []
        let pattern = #/(?:^|[^A-Za-z0-9])(?:((?:[0-9]+[ \t]+)?[0-9]{1,2}/[0-9]{1,2}(?![0-9]))|([1-9](?:[ \u{A0}\u{202F}\u{2009}][0-9]{3})+(?=[ \t\u{A0}\u{202F}\u{2009}]*(?:kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml)(?![\p{L}\p{M}\p{N}_]))|[0-9]{1,3}(?:[\u{A0}\u{202F}\u{2009}][0-9]{3})+|[0-9]+(?:,[0-9]{3})*(?:[.,][0-9]+)?))(?:[ \t\u{A0}\u{202F}\u{2009}]*(%|(?:kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml|oz|ounces?|lbs?|pounds?|cups?|컵|tsp|tbsp|teaspoons?|tablespoons?|큰술|작은술|티스푼|개|덩어리|덩이|인분|판|배합|loaf|loaves|servings?|large|medium|small)(?![\p{L}\p{M}\p{N}_])))?/#
            .ignoresCase()
            // 웹(/u 정규식)과 같은 코드포인트 단위 — 자소 단위면 "500️g"(숫자+VS16)의 마지막 0을 숫자로 못 읽는다
            .matchingSemantics(.unicodeScalar)
        // "1 lb 2 oz"는 한 수량 — lb 바로 뒤(공백 하나)의 oz는 앞 토큰에 더한다
        var lbEnd: String.Index?
        for match in line.matches(of: pattern) {
            let unit = match.3.map { String($0).lowercased() }
            var v: Double
            if let frac = match.1 {
                let parts = frac.split(whereSeparator: { $0 == " " || $0 == "\t" })
                let ratio = parts[parts.count - 1].split(separator: "/")
                guard ratio.count == 2, let n = Double(ratio[0]), let d = Double(ratio[1]), d != 0
                else { continue }
                v = (parts.count == 2 ? Double(parts[0]) ?? 0 : 0) + n / d
            } else if let number = match.2 {
                var raw = String(number).filter { !" \u{00A0}\u{202F}\u{2009}".contains($0) }
                if unit.map({ kgUnits.contains($0) }) == true,
                    raw.wholeMatch(of: /[0-9]{1,3},[0-9]{3}/) != nil
                {
                    // 프랑스식 소수 쉼표 — "0,700 kg"·"1,000 kg"은 1000배가 아니다.
                    // 단위 없는 "0,700"은 kg 열 표("1,000 / 0,700")와 같은 배율이 되도록 천 단위로 둔다
                    raw = raw.replacingOccurrences(of: ",", with: ".")
                } else {
                    // 천 단위 쉼표 제거 (쉼표 뒤 3자리), 남은 쉼표는 소수점으로
                    while let r = raw.range(of: #",(?=[0-9]{3}(\D|$))"#, options: rx) {
                        raw.removeSubrange(r)
                    }
                    raw = raw.replacingOccurrences(of: ",", with: ".")
                }
                guard let parsed = Double(raw) else { continue }
                v = parsed
            } else {
                continue
            }
            let (kind, factor) = unit.map { units[$0] ?? (.measure, 1) } ?? (.bare, 1)
            v *= factor
            guard v.isFinite else { continue }
            if let unit, ozUnits.contains(unit), match.range.lowerBound == lbEnd,
                match.output.0.first?.isWhitespace == true
            {
                tokens[tokens.count - 1].0 += v
                lbEnd = nil
                continue
            }
            tokens.append((v, kind))
            lbEnd = unit.map { lbUnits.contains($0) } == true ? match.range.upperBound : nil
        }
        return tokens
    }

    /// 줄의 그램 수량 — 괄호 밖 무게 단위 → 전체 무게 단위 → 괄호 밖 단위 없는 수 → 전체 단위 없는 수 순.
    /// 괄호 안 부연("500g (강력 400 + 통밀 100)")이 그램을 가리지 않고,
    /// "1 1/2 cups (340g)"에서는 컵 수가 아니라 괄호 안 340g을 쓴다.
    /// 같은 그룹에 수가 2개 이상이고 '+'가 있으면 합산("물 100g + 50g"), 아니면 마지막 값.
    static func pickGrams(_ line: String) -> Double? {
        let outer = line.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: rx)
        let outerTokens = numberTokens(in: outer)
        let allTokens = numberTokens(in: line)
        let groups: [(values: [Double], source: String)] = [
            (outerTokens.filter { $0.kind == .mass }.map(\.value), outer),
            (allTokens.filter { $0.kind == .mass }.map(\.value), line),
            (outerTokens.filter { $0.kind == .bare }.map(\.value), outer),
            (allTokens.filter { $0.kind == .bare }.map(\.value), line),
        ]
        for (values, source) in groups where !values.isEmpty {
            return values.count >= 2 && source.contains("+") ? values.reduce(0, +) : values.last
        }
        return nil
    }

    static func hasAmount(_ tokens: [(value: Double, kind: NumberKind)]) -> Bool {
        tokens.contains { $0.kind == .mass || $0.kind == .bare }
    }

    /// 로캘과 무관한 대소문자 무시 (웹 toLowerCase와 같음) — localized 비교는 기기 지역이 터키어면 'I'를 'ı'로 접어
    /// "Instant"·"MILK"를 놓친다
    static func contains(_ line: String, _ keywords: [String]) -> Bool {
        keywords.contains { line.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// 단어 경계는 \b 대신 웹과 같은 lookaround로 — iOS 17의 String.range는 \b를 NSRegularExpression과 다르게 읽어
    /// "d'eau"의 eau는 낱말로 못 보고 "르방dur"의 dur은 낱말로 본다 (18부터는 같다)
    static func containsWord(_ line: String, _ word: String) -> Bool {
        line.range(of: "(?i)(?<![\\p{L}\\p{M}\\p{N}_])\(word)(?![\\p{L}\\p{M}\\p{N}_])", options: rx) != nil
    }

    static func matchesFlour(_ line: String) -> Bool {
        // "코코아가루"·"시나몬가루"는 가루지만 밀가루가 아니다
        if contains(line, ["코코아", "카카오", "시나몬", "계피", "말차", "녹차", "커피"]) {
            return false
        }
        if line.range(of: #"(?i)(?<![\p{L}\p{M}\p{N}_])t[0-9]{2,3}(?![\p{L}\p{M}\p{N}_])"#, options: rx) != nil {
            return true  // T45/T65/T110 … — "밀T65"처럼 문자가 붙으면 아니다
        }
        return contains(line, [
            "밀가루", "가루", "강력", "중력", "박력", "호밀", "통밀", "스펠트", "세몰리나", "듀럼",
            "트레디션", "flour", "farine", "rye", "wheat", "spelt", "semolina", "durum",
            "tradition", "grau", "메밀", "옥수수가루",
        ])
    }

    static let poolishKeywords = ["풀리시", "풀리쉬", "폴리쉬", "폴리시", "poolish"]

    static let levainKeywords = [
        "르방", "levain", "스타터", "starter", "발효종", "사전반죽", "biga",
    ] + poolishKeywords

    /// 비가(biga) — '비가'는 흔한 낱말("비가 와서 …", "비가 3일째 …")이라 줄 머리에서 양(숫자 + 단위 또는
    /// 숫자만)·괄호·쌍점·'만들기'가 뒤따르거나 그 낱말만 있을 때만 발효종으로 본다
    static func matchesBiga(_ line: String) -> Bool {
        contains(line, ["biga"])
            || line.range(
                of: #"(?i)^[^\p{L}\p{N}]*비가(?=[ \t]*(?:[(:]|만들기|$|[0-9][0-9.,]*[ \t]*(?:%|kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml|oz|ounces?|lbs?|pounds?)?(?![\p{L}\p{N}])))"#,
                options: rx) != nil
    }

    /// 르방(사전발효종) 줄·이름 — '르뱅쿠키'는 과자 이름, 'leavening'은 팽창제라 제외
    public static func matchesLevain(_ line: String) -> Bool {
        contains(line, levainKeywords) || matchesBiga(line)
            || containsWord(line, "ferment") || containsWord(line, "leaven")
            || line.range(of: #"르뱅(?!\s*쿠키)"#, options: rx) != nil
    }

    /// 르방 타입 낱말이 밝힌 수분율 — 리퀴드 100%, 뒤흐 50%
    static func typeHydration(_ line: String) -> Double? {
        if contains(line, ["리퀴드", "liquide", "liquid"]) { return 1.0 }
        if contains(line, ["뒤흐", "뒤르", "듀르", "스티프", "stiff"]) || containsWord(line, "dur") { return 0.5 }
        return nil
    }

    /// 수분율을 밝히지 않은 풀리시·비가의 관례 수분율 — 풀리시 100%, 비가 50%
    static func prefermentHydration(_ line: String) -> Double? {
        if contains(line, poolishKeywords) { return 1.0 }
        if matchesBiga(line) { return 0.5 }
        return nil
    }

    /// 물 — 물엿·시럽과 '물'이 들어간 다른 단어(곡물·식물성 …)는 제외, eau는 단어 단위(gâteau 방지)
    static func matchesWater(_ line: String) -> Bool {
        contains(line, ["물", "water"])
            && !contains(line, ["물엿", "시럽", "syrup", "곡물", "식물성", "동물성", "해산물"])
            || containsWord(line, "eau")
    }

    static func matchesSalt(_ line: String) -> Bool {
        contains(line, ["소금", "천일염", "소곰"]) || containsWord(line, "salt") || containsWord(line, "sel")
    }

    static let bassinageKeywords = ["바시나주", "바시나쥬", "bassinage", "조절수", "조정수"]

    /// 액체 재료 키워드 — 파서의 액체 분기와 AI 초안 보정(reconcileAIDraft)이 같은 표를 쓴다
    static let milkKeywords = ["우유", "milk", "lait"]
    static let eggKeywords = ["계란", "달걀", "전란", "egg", "oeuf", "œuf"]

    /// 이름으로 고른 액체 프리셋(우유·계란) — 해당 없으면 nil
    public static func liquidPreset(forName name: String) -> LiquidPreset? {
        if contains(name, milkKeywords) { return .milk }
        if contains(name, eggKeywords) { return .egg }
        return nil
    }

    // MARK: 전처리

    /// SNS 표기 제거 — @멘션은 재료 이름이 아니고, #해시태그는 잡음이다 ("@75%"처럼 숫자뿐이면 멘션이 아니다).
    /// 키캡 번호("1️⃣ 르방 만들기", 🔟)는 섹션·단계 번호라 수량이 아니다
    static func stripSocialTokens(_ line: String) -> String {
        var s = line
        // 글자·숫자에 붙은 VS16과 바탕 없는 키캡 테두리("소금\u{FE0F}", "20\u{FE0F}g") — 앞 글자와 한 자소로 묶여
        // 키워드·숫자를 놓친다. 키캡(1️⃣)은 남긴다
        s = s.replacingOccurrences(
            of: #"(?<![\p{Extended_Pictographic}0-9#*]|[0-9#*]\x{FE0F})[\x{FE0F}\x{20E3}]|(?<=[0-9])\x{FE0F}(?!\x{20E3})"#,
            with: "", options: rx)
        // 걷어낸 자리가 분해 한글 자모 사이였으면 다시 합친다 — Foundation NFC는 완성 음절 + 받침 자모를
        // 합치지 않으므로 먼저 분해한다
        s = s.decomposedStringWithCanonicalMapping.precomposedStringWithCanonicalMapping
        s = s.replacingOccurrences(
            of: #"(?:[0-9#*]\x{FE0F}?\x{20E3}|\x{1F51F}\x{FE0F}?)[.)]?[ \t]*"#, with: "", options: rx)
        s = s.replacingOccurrences(of: #"@(?=[A-Za-z0-9_.]*[A-Za-z_])[A-Za-z0-9_.]+"#, with: "", options: rx)
        s = s.replacingOccurrences(of: #"#\S+"#, with: "", options: rx)
        return s
    }

    /// 줄 분리 — NFC로 정규화하고 CRLF를 한 줄바꿈으로 본다
    /// (components(separatedBy: .newlines)는 \r\n 사이에 빈 줄을 만든다).
    /// 폭 없는 공백(U+200B)·BOM(U+FEFF)은 지운다 — 두 글자는 웹(trim·\s)과 iOS(CharacterSet.whitespaces)가
    /// 공백으로 보는지가 서로 반대라, 그것만 든 줄(편집기가 빈 문단에 넣는다)을 한쪽만 빈 줄로 본다.
    /// 로마자·숫자 옆이면 띄어쓰기 대신 쓴 것으로 보고 공백으로 바꾼다("10g⟨U+200B⟩salt", "water⟨U+200B⟩300g") —
    /// 수 안("3⟨U+200B⟩50g")과 한글 낱말 안("강⟨U+200B⟩력분")은 그냥 붙인다
    static func lines(of text: String) -> [String] {
        text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: #"(?<=[0-9])[\u200B\uFEFF]+(?=[0-9])"#, with: "", options: rx)
            .replacingOccurrences(
                of:
                    #"(?<=[A-Za-z0-9])[\u200B\uFEFF]+(?=[\p{L}\p{N}])|(?<=[\p{L}\p{N}])[\u200B\uFEFF]+(?=[A-Za-z0-9])"#,
                with: " ", options: rx)
            .replacingOccurrences(of: #"[\u200B\uFEFF]"#, with: "", options: rx)
            .replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .components(separatedBy: .newlines)
    }

    /// 파싱 전 전체 텍스트 정리 — AI 경로도 같은 전처리를 쓰도록 공개.
    /// 앱 배합표의 제목 줄과 재료 행은 이름을 그대로 돌려줘야 하므로("캉파뉴 #2") SNS 토큰을 걷지 않는다
    public static func cleanForParsing(_ text: String) -> String {
        var prefix: String?
        return lines(of: text)
            .map { line in
                if let title = appFicheTitle(line) {
                    prefix = title.prefix
                    return line
                }
                if let prefix, ficheRow(line, prefix: prefix) != nil { return line }
                return stripSocialTokens(line)
            }
            .joined(separator: "\n")
    }

    /// 온도 표기 제거 — "물 350g (30°C)"·"물 350g 30도" 같은 줄이 오염되지 않도록
    /// 괄호 안 온도와 "30°C"/"30℃"/"30도"/"450 degrees" 토큰을 걷어낸다
    /// ("도" 뒤에 글자가 이어지면(포도·도우 등) 매칭하지 않는다 — 조사 "230도에서"·"250도로"·"24도쯤에서"·"30도가"는 온도다).
    /// 범위("24-25도씨", "24~25℃")는 앞 수까지 지운다 — 대시는 붙여 쓴 것만 (시간 범위와 같은 규칙).
    /// 도 기호 없는 "230C"·"450 F"는 두세 자리 수 + 대문자이고, at·to 뒤이거나 줄 끝·구두점·for/until 앞일 때만 온도로 본다 —
    /// "12 C bread flour"의 C는 컵, "200 c.c."는 부피다
    static func stripTemperatures(_ line: String) -> String {
        var s = line
        s = s.replacingOccurrences(
            of: #"\([^)]*(?:°|℃|온도|[0-9][ \t]*도)[^)]*\)"#, with: "", options: rx)
        s = s.replacingOccurrences(
            of: #"(?:[0-9]+(?:[.,][0-9]+)?(?:[ \t]*(?:°[CcFf]?|℃|도))?(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]+(?:[.,][0-9]+)?[ \t]*(?:°[CcFf]?|℃|도씨?(?:쯤|정도|에서는|에서|에선|에는|에|로는|로|까지|부터|보다|의|가|는|를|이상|이하|면)*(?![가-힣A-Za-z]))"#,
            with: "", options: rx)
        s = s.replacingOccurrences(
            of: #"[0-9]+(?:[.,][0-9]+)?[ \t]*(?:degrees?|degrés?)(?:[ \t]*[CF])?(?![A-Za-z])"#,
            with: "", options: [rx, .caseInsensitive])
        s = s.replacingOccurrences(
            of: #"(?<![A-Za-z0-9.,])(?:[0-9]{2,3}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{2,3}[ \t]?[CF](?![A-Za-z0-9])(?:(?<=(?:[Aa][Tt]|[Tt][Oo]|@)[ \t][0-9~〜～–\- \t]{2,10}[CF])|(?=[ \t]*(?:$|[,.;:)]|(?:for|until|and|with|then|fan|convection)(?![A-Za-z]))))"#,
            with: "", options: rx)
        return s
    }

    /// 시간·차수 표기 제거 — "실온 6시간 발효", "30분 휴지", "Pointage 3h30", "Apprêt 1 h 15", "1차 발효 3~4시간", "3회 폴딩" 같은 줄의 숫자가
    /// 그램으로 합산되지 않도록 한다 (르방 빌드 섹션에서 특히 치명적). 범위("3~4시간", "3-4 hours" — 대시는 붙여 쓴 것만)는 앞 수까지 지운다.
    /// 숫자가 앞서는 재료("50 초코칩", "20 분유", "4분할")는 시간이 아니고,
    /// 차·회·번·단(믹서 "1단")·세트 뒤에 다른 글자가 붙으면("1회분", "번데기", "1단계") 차수가 아니다.
    static func stripDurations(_ line: String) -> String {
        var s = line
        s = s.replacingOccurrences(
            of: #"(?:[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]+(?:[.,][0-9]+)?[ \t]*(?:시간|분(?!유|당|말|할)|초(?!코|콜)|hours?|hrs?|heures?|h(?:[ \t]?[0-5][0-9](?![0-9]))?|minutes?|mins?|mn|seconds?|secs?)(?![A-Za-z])"#,
            with: "", options: [rx, .caseInsensitive])
        // 시각 — "르방 (전날 밤 10시)", "본반죽 (아침 8시 반)", "Levain (10 p.m.)" (머리글의 시각을 재료 양으로 읽지 않게)
        s = s.replacingOccurrences(
            of: #"(?<![0-9.,:])[0-9]{1,2}(?::[0-5][0-9])?[ \t]*(?:시(?:[ \t]*반)?(?=[^가-힣]|$|에|부터|까지|쯤|경|께)|[ap]\.?m\.?(?![\p{L}\p{N}]))"#,
            with: "", options: [rx, .caseInsensitive])
        s = s.replacingOccurrences(
            of: #"(?<![0-9.,])(?:[0-9]{1,2}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{1,2}[ \t]*(?:차|회차?|번째?|단|세트)(?=[^가-힣A-Za-z0-9]|$|발효|반죽|폴딩|접기|펀칭|성형|휴지|믹싱|오토리즈)"#,
            with: "", options: rx)
        // 횟수 — "Stretch and fold 3 times", "4 sets of folds", "3 fois" (시각 "14:30 fold"의 분은 횟수가 아니다)
        s = s.replacingOccurrences(
            of: #"(?<![0-9.,:])(?:[0-9]{1,2}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{1,2}(?:[.,][0-9])?[ \t]*(?:times?|sets?|folds?|turns?|rounds?|fois|rabats?|tours?)(?![\p{L}\p{N}])"#,
            with: "", options: [rx, .caseInsensitive])
        return s
    }

    /// 한 줄에 여러 재료를 쓰는 표기("강력분 500 / 물 350 / 소금 10") 분할.
    /// 그램 수량을 가진 조각이 2개 이상일 때만 분할을 채택한다 —
    /// "밀가루(강력/T65) 500g" 같은 줄은 그대로 둔다. 분수(1/2)의 /는 구분자가 아니다.
    static func splitSegments(_ line: String) -> [String] {
        var work = line.replacingOccurrences(of: #",(?=\s)"#, with: "⎮", options: rx)
        work = work.replacingOccurrences(of: #"(?<![0-9])/|/(?![0-9])"#, with: "⎮", options: rx)
        for sep in ["|", "·", "•", ";"] {
            work = work.replacingOccurrences(of: sep, with: "⎮")
        }
        let parts = work.components(separatedBy: "⎮")
        guard parts.count > 1 else { return [line] }
        let numeric = parts.filter { hasAmount(numberTokens(in: $0)) }
        return numeric.count >= 2 ? parts : [line]
    }

    /// 앱 배합표의 르방 속 밀가루·물 행("  ↳ 속 밀가루  100.0 g  (PFF 9.1%)", "↳ Flour in levain …") —
    /// 르방 무게에 이미 들어 있다. OCR이 화살표를 놓쳐도 앱 라벨(Localization의 속 밀가루·속 물, 옛 영문
    /// "Flour inside" 포함)로 알아본다
    static func isLevainBreakdownRow(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("↳")
            || t.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: rx).range(
                of: #"(?i)(?<!\p{L})속\s*(?:밀가루|물)(?!\p{L})|(?<!\p{L})(?:flour|water)\s+in(?:side|\s+levain)(?!\p{L})"#,
                options: rx) != nil
    }

    /// 조리 문장 — 무게 단위 없이 맨 숫자만 남은 줄이 조리 동사로 시작하거나("Shape into 2 boules",
    /// "Preheat Dutch oven to 500", "Enfournez 25") 조리 낱말 바로 뒤가 수이거나("오븐 250", "폴딩 3", "Oven 450") 조리 서술어로
    /// 끝나면("오븐 250 예열") 재료가 아니다. 줄 안 어디에나 있는 낱말로는 보지 않는다 —
    /// "Oven-dried tomatoes 50"·"오븐에 구운 호두 80"·"접기용 버터 250"은 재료다
    static let methodLead =
        #"(?i)^(?:(?:then|and|next|now|finally)[ \t]+)?(?:bake|preheat|heat|shape|score|stretch|fold|knead|proof|add|mix|combine|rest|let|cover|uncover|place|transfer|remove|turn|reduce|lower|cool(?!,?(?:[ \t\u00A0\u202F\u3000]+(?!(?:of|for|the|your|a|an|down|to|in|at|with)(?![\p{L}\p{N}]))\p{L}+){0,2}?[ \t\u00A0\u202F\u3000]+(?:water|milk|butter)(?![\p{L}\p{N}]))|dissolve|autolyse|bulk|refrigerate|retard|steam|slash|use|préchauff(?:er|ez)|enfourn(?:er|ez)|cuire|cuisson|façonn(?:er|ez)|laiss(?:er|ez)|ajout(?:er|ez)|mélang(?:er|ez)|four|vitesse)(?![\p{L}\p{N}-])"#
    static let methodLeadKo = #"^(?:오븐|예열|굽기|폴딩|접기|스팀)(?:은|는|을|를|이|가|도)?[^\p{L}\p{N}]*[0-9]"#
    /// 오븐 낱말 바로 뒤가 수인 줄 — "Oven 450", "Dutch oven 475, lid on 20"
    static let methodNoun = #"(?i)^(?:(?:dutch|the)[ \t]+)?oven[^\p{L}\p{N}]*[0-9]"#
    /// temp/temperature가 든 줄 — "Dough temp 78", "Water temp 30", "Keeps 3 days at room temperature" (줄 어디서나 본다).
    /// 뒤에 재료 낱말이 오면("Room temp water 325", "Room temp. whole milk 320", "Room temperature unsalted butter 50")
    /// 재료를 꾸미는 말이다
    static let methodTemp =
        #"(?i)(?<![\p{L}\p{N}])temp(?:erature)?(?![\p{L}\p{N}])(?!\.?(?:[ \t\u00A0\u202F\u3000]+(?!(?:of|for|the|your|a|an|down|to|in|at|with)(?![\p{L}\p{N}]))\p{L}+){0,2}?[ \t\u00A0\u202F\u3000]+(?:water|butter(?:milk)?|milk|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}]))"#
    /// "room temp(erature)" — 재료 낱말 뒤에 양이 오거나("Water at room temp 330", "Milk, room temperature 200") 양이 줄 맨 앞에서
    /// 재료 낱말을 꾸미면("330 water, room temp", "2 eggs, room temperature") 재료 줄이다.
    /// "Keep the levain at room temp (24-26)"처럼 재료 낱말과 (괄호 밖) 양이 이어지지 않으면 온도 줄
    static let roomTemp = #"(?i)(?<![\p{L}\p{N}])room[ \t\u00A0\u202F\u3000-]+temp(?:erature)?(?![\p{L}\p{N}])"#
    static let temperedIngredient =
        #"(?i)(?<![\p{L}\p{N}])(?:water|milk|butter(?:milk)?|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}]).*?[0-9]|^[0-9][^\p{L}]*(?:\p{L}+[ \t]+){0,2}?(?:water|milk|butter(?:milk)?|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}])"#
    static let methodTail =
        #"(?:굽기|굽는다|굽습니다|구워요?|굽고|예열(?:하기|한다|해요)?|접기|폴딩)[^\p{L}\p{N}]*$"#
    /// 굽기 단계 머리 — 이 줄의 물은 스팀용이지 배합이 아니다 ("Preheat oven 250, pour boiling water 200 into tray", "오븐 250 예열, 끓는 물 200 붓기")
    static let bakeLead =
        #"(?i)^(?:(?:then|and|next|now|finally)[ \t]+)?(?:bake|preheat|steam|préchauff(?:er|ez)|enfourn(?:er|ez)|cuire|cuisson|four|(?:(?:dutch|the)[ \t]+)?oven)(?![\p{L}\p{N}-])|^(?:오븐|예열|굽기|스팀)"#

    /// 분량 줄 머리 — "Serves 8", "Makes 12 rolls", "Yield: 2", "Makes 100 g levain", "Pour 2 pains"
    static let yieldLead =
        #"(?i)^(?:serves?|servings?|yields?|makes?|portions?)(?![\p{L}\p{N}])|^pour[ \t]+[0-9]+[ \t]+(?:pains?|personnes?|baguettes?|pièces?|parts?)(?![\p{L}\p{N}])"#

    /// 분량 머리 + 쌍점 — "Makes 2 loaves: …", "Pour 2 pains : …", "Yield: 2 loaves: …", "Makes 2 loaves — 900 g each: …"
    /// (쌍점 앞에 수가 있을 때만)
    static let yieldColonRegex = try? NSRegularExpression(
        pattern:
            #"^[^\p{L}\p{N}]*(?:(?:serves?|servings?|yields?|makes?|portions?)(?![\p{L}\p{N}])(?:[ \t]*:)?[^:]*[0-9][^:]*|pour[ \t]+[0-9]+[ \t]+(?:pains?|personnes?|baguettes?|pièces?|parts?)(?![\p{L}\p{N}])[^:]*):[ \t]*"#,
        options: [.caseInsensitive])
    /// 분량 머리 + 줄표 — "Makes 2 loaves – …", "Serves 8 - …" (쌍점이 없을 때. 줄표는 엔·엠 대시, 붙임표는 앞에 공백이
    /// 있을 때 — "2-3 loaves"는 구분이 아니다)
    static let yieldDashRegex = try? NSRegularExpression(
        pattern:
            #"^[^\p{L}\p{N}]*(?:(?:serves?|servings?|yields?|makes?|portions?)(?![\p{L}\p{N}])(?:[ \t]*:)?[^:–—]*?[0-9][^:–—]*?|pour[ \t]+[0-9]+[ \t]+(?:pains?|personnes?|baguettes?|pièces?|parts?)(?![\p{L}\p{N}])[^:–—]*?)(?:[ \t]*[:–—]|[ \t]+-)[ \t]*"#,
        options: [.caseInsensitive])

    /// 양이 적힌 밀가루·물·소금·르방 조각인가 — 조리 줄·분량 줄에 이어 쓴 배합을 알아보는 데 쓴다
    static func isCoreIngredient(_ part: String) -> Bool {
        guard let grams = pickGrams(part), grams > 0 else { return false }
        return matchesFlour(part) || matchesWater(part) || matchesSalt(part) || matchesLevain(part)
    }

    /// 분량 줄에서 개당·반죽 전체 무게를 가리키는 낱말 — "900 g each", "1800 g dough", "1.8 kg total"
    static let yieldWeightWord = #"(?i)(?<![\p{L}\p{N}])(?:each|dough|total|chacun|pâte)(?![\p{L}\p{N}])"#

    /// 분량 머리 뒤에 배합을 이어 쓴 줄("Makes 2 loaves: 1000g flour, 700g water, …", "Makes 12 rolls: 500g flour, 300g milk, …")은
    /// 머리만 뗀다 — 줄을 통째로 분량 줄로 거르면 첫 재료가 빠진다. 구분 뒤에 밀가루·물·소금·르방이 하나 이상, 무게가 적힌
    /// 재료가 둘 이상 있어야 배합이다. 아니면 요약이라("Yield: 2", "Makes 2: 900 g each",
    /// "Makes 1 loaf – 500 g flour, 70% hydration") 그대로
    static func stripYieldLead(_ line: String) -> String {
        let ns = line as NSString
        for re in [yieldColonRegex, yieldDashRegex] {
            guard let m = re?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let rest = ns.substring(from: m.range.length)
            let segs = splitSegments(rest)
            let weighed = segs.filter {
                isCoreIngredient($0)
                    || ((pickGrams($0) ?? 0) > 0 && $0.range(of: yieldWeightWord, options: rx) == nil)
            }
            if segs.contains(where: isCoreIngredient), weighed.count >= 2 { return rest }
        }
        return line
    }

    /// 무게 단위 없이 맨 숫자만 남은 조리 문장인가 (온도·시간·횟수는 이미 걷힌 줄)
    static func isMethodSentence(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        let tokens = numberTokens(in: t)
        if tokens.contains(where: { $0.kind == .mass }) || !tokens.contains(where: { $0.kind == .bare }) {
            return false
        }
        let lead = stripLeadingSymbols(t.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: rx))
        return lead.range(of: methodLead, options: rx) != nil
            || lead.range(of: methodLeadKo, options: rx) != nil
            || lead.range(of: methodNoun, options: rx) != nil
            || (lead.range(of: methodTemp, options: rx) != nil
                && !(lead.range(of: roomTemp, options: rx) != nil
                    && lead.range(of: temperedIngredient, options: rx) != nil))
            // 괄호 속 메모("호두 80 (10분 굽기)")의 서술어는 재료 줄을 지우지 않는다 — 괄호 밖에 글자가 없으면
            // ("230 (20분 굽기)") 괄호 속 서술어로 본다
            || lead.range(of: methodTail, options: rx) != nil
            || (lead.range(of: #"\p{L}"#, options: rx) == nil && t.range(of: methodTail, options: rx) != nil)
            || t.contains("온도")
    }

    /// 재료가 아닌 줄 (헤더·합계 등).
    /// 수분율/hydration/온도는 무게 단위가 붙은 양이 함께 있으면 재료 줄이므로 거르지 않는다
    /// (단위 없는 수만 있는 온도 줄은 isMethodSentence가 거른다).
    static func shouldSkip(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return true }
        if isLevainBreakdownRow(t) { return true }
        // 합계 표기는 괄호 밖·머리 기호("- ", "• ") 뒤에서 본다 — "물 700g (총 수분율 75%)"는 재료 줄.
        // 괄호 밖에 양이 없으면("재료 (총 960g)"·"(합계 960g)") 괄호 안까지 본다
        var outer = t.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: rx)
        if outer.range(of: #"\p{L}"#, options: rx) == nil || !hasAmount(numberTokens(in: outer)) {
            outer = t.replacingOccurrences(of: #"[()]"#, with: " ", options: rx)
        }
        outer = outer.replacingOccurrences(of: #"^[^\p{L}\p{N}]+"#, with: "", options: rx)
        if outer.range(
            of: #"(?<![가-힣A-Za-z0-9])총|총\s*(?:계|량|중량|무게)|합\s*계|^계(?![가-힣A-Za-z0-9])"#,
            options: rx) != nil
        {
            return true
        }
        if !matchesLevain(outer),
            outer.range(
                of: #"(?i)전체\s*반죽|반죽\s*(?:무게|중량)|분할|(?<!\p{L})divide(?!\p{L})"#, options: rx) != nil
        {
            return true
        }
        if contains(outer, ["total", "재 료", "베이커", "baker"]) {
            return true
        }
        // "수분율 75%" 같은 통계·표기 줄 — 통계 낱말 말고 다른 글자가 남으면("75% Hydration Sourdough") 제목일 수 있다.
        // 온도 줄("반죽 온도 24℃")은 글자가 남아도 통계 줄이다
        if !hasAmount(numberTokens(in: t)),
            contains(t, ["온도"])
                || contains(t, ["수분율", "hydration", "hydratation", "PFF"])
                    && t.replacingOccurrences(
                        of: #"(?i)수분율|hydration|hydratation|levain|르방|르뱅|리퀴드|liquide|뒤흐|dur|스타터|starter|발효종|사전반죽|풀리시|풀리쉬|폴리쉬|폴리시|poolish|biga|비가|pff|반죽|dough|재료|ingredients?|[^\p{L}]"#,
                        with: "",
                        options: rx
                    ).isEmpty
        {
            return true
        }
        // "물 340g에 르방을 풀어주세요" 같은 서술문 — 합계 판정처럼 괄호 밖에서 본다.
        // "물 350g (나눠 넣습니다)"의 괄호 속 메모는 재료 줄을 지우지 않는다
        if outer.range(of: #"(하세요|해주세요|주세요|해 주세요|니다)"#, options: rx) != nil {
            return true
        }
        // "양 (g)" / "g" 같은 표 헤더
        if t.range(of: #"^(재\s*료|양|무게|amount|quantity|ingr)[^0-9]*$"#, options: [rx, .caseInsensitive]) != nil {
            return true
        }
        // 분량 줄("Serves 8", "Makes 100 g levain")과 무게 단위가 없는 조리 문장("Shape into 2 boules", "오븐 250 예열")
        if outer.range(of: yieldLead, options: rx) != nil { return true }
        if isMethodSentence(t) { return true }
        return false
    }

    /// 숫자·단위를 걷어낸 재료 이름
    static func ingredientName(from line: String) -> String {
        var s = line
        s = s.replacingOccurrences(
            of: #"(?<![A-Za-z0-9])(?:[0-9]+[ \t]+)?[0-9]+(?:/[0-9]+|(?:[ \u00A0\u202F\u2009][0-9]{3})*(?:[.,][0-9]+)?)[ \t\u00A0\u202F\u2009]*(?:%|(?:kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml|oz|ounces?|lbs?|pounds?|cups?|컵|tsp|tbsp|teaspoons?|tablespoons?|큰술|작은술|티스푼|개|덩어리|덩이|인분|판|배합|loaf|loaves|servings?|large|medium|small)(?![\p{L}\p{M}\p{N}_]))?"#,
            with: "", options: [rx, .caseInsensitive])
        s = s.replacingOccurrences(of: #"\([ \t]*\)"#, with: "", options: rx)
        s = stripLeadingSymbols(s)
        return s.trimmingCharacters(in: nameTrim)
    }

    static let nameTrim = CharacterSet(charactersIn: " \t\u{00A0}\u{202F}\u{2009}:·.-—|")

    /// 재료 이름 — 앱 배합표 행은 두 칸 띄운 그램 앞까지라("Tipo 00  400.0 g  (40.0%)") 이름 속 단독 숫자를 양으로
    /// 걷어내지 않는다. 두 칸 구분이 없으면(OCR·손으로 고친 줄) 일반 규칙
    /// (String.range(of:)는 숫자에 결합 문자가 붙으면("1\u{200D}92.0 g") 앞보기 매치를 놓쳐 웹과 갈린다 — NSRegularExpression)
    static func rowName(_ line: String, fiche: Bool) -> String {
        let ns = line as NSString
        guard fiche, let re = try? NSRegularExpression(pattern: #"^.*?[^ \t](?=[ \t]{2,}[0-9])"#),
            let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
        else { return ingredientName(from: line) }
        return stripLeadingSymbols(ns.substring(with: m.range)).trimmingCharacters(in: nameTrim)
    }

    /// 제목 후보에서 "G." "1)" 같은 머리 기호와 앱 배합표 제목 줄의 꾸밈("〔캉파뉴〕 fiche technique") 제거.
    /// 마침표 바로 뒤에 숫자가 오면 머리 기호가 아니라 소수다 — "7.5g salt"의 "7."을 떼면 소금 5g이 된다
    static func cleanTitle(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        s = s.replacingOccurrences(of: #"^[A-Za-z0-9]{1,3}(?:\.(?![0-9])|\))[ \t]*"#, with: "", options: rx)
        // 단계 표기("Step 2: add water", "Étape 1 —", "2단계.")의 번호는 양이 아니다
        s = s.replacingOccurrences(
            of: #"(?i)^(?:(?:step|étape|etape)[ \t]*[0-9]{1,2}|[0-9]{1,2}[ \t]*단계)[ \t]*[:.)–—-]?[ \t]*"#,
            with: "", options: rx)
        s = s.replacingOccurrences(of: #"[〔〕【】「」]"#, with: "", options: rx)
        s = s.replacingOccurrences(of: #"(?i)[ \t]*fiche[ \t]+technique[ \t]*$"#, with: "", options: rx)
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// 줄 머리의 이모지·글머리표("🍞 ", "▪️", "• ", "✔️ ") — 여는 괄호는 남긴다
    static func stripLeadingSymbols(_ s: String) -> String {
        s.replacingOccurrences(of: #"^[^\p{L}\p{N}(]+"#, with: "", options: rx)
    }

    /// 제목 후보에서 걷어낼 분량 괄호 하나 — "무화과 호두 캄파뉴 (2개 분량)", "캄파뉴 (2개)"
    static let countParenthetical =
        #"(?i)\([^)]*(?:분량|인분|개|판|덩어리|덩이|loaf|loaves|servings?)[^)]*\)"#

    /// 재료보다 앞선, 그램 없는 줄이 레시피 이름이면 그 이름, 아니면 nil.
    /// % 표기만 있는 줄("캉파뉴 75%")도 이름이 된다
    static func titleCandidate(_ line: String) -> String? {
        var s = line
        if let r = s.range(of: countParenthetical, options: rx) {
            s.replaceSubrange(r, with: " ")
            s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: rx)
        }
        let tokens = numberTokens(in: s)
        guard tokens.allSatisfy({ $0.kind == .percent }) else { return nil }
        let t = stripLeadingSymbols(cleanTitle(s))
        guard t.count >= 2 else { return nil }
        // 베이커스 % 표의 재료 한 줄("강력분 100%", "르방 20%")은 이름이 아니다
        if !tokens.isEmpty {
            let rest = ingredientName(from: t)
                .replacingOccurrences(of: #"(?i)(?<!\p{L})(?:liquide|dur|리퀴드|뒤흐)(?!\p{L})"#, with: "", options: rx)
                .trimmingCharacters(in: .whitespaces)
            // 글자 없이 %만 남은 줄("75%", "(75%)")은 이름이 아니다
            if rest.range(of: #"\p{L}"#, options: rx) == nil { return nil }
            if !rest.contains(where: \.isWhitespace),
                matchesFlour(rest) || matchesLevain(rest) || matchesWater(rest) || matchesSalt(rest)
            {
                return nil
            }
        }
        // "…레시피 공유해요 🙌" 같은 서술문은 이름이 아니다 — 끝의 이모지·문장부호를 걷어내고 본다
        let end = t.replacingOccurrences(of: #"[^\p{L}\p{N}!?]+$"#, with: "", options: rx)
        if isChatty(end) { return nil }
        // 주소가 든 줄(앱 공유 텍스트의 끝줄 "— Doughmetry · narudoc.github.io/…", 블로그 링크)은 이름이 아니다
        if t.range(of: webAddress, options: rx) != nil { return nil }
        return t
    }

    /// 서술문 끝 — 요·죠·!·?는 늘, 다·네는 앞 글자가 '니'이거나 받침이 ㄴ·ㅄ·ㅆ일 때만
    /// (한다·섞는다·없다·구웠다·맛있네·입니다). '파네토네'·'할라피뇨 체다' 같은 빵 이름은 남긴다
    static func isChatty(_ end: String) -> Bool {
        let scalars = Array(end.unicodeScalars)
        guard let last = scalars.last else { return false }
        if "요죠!?".unicodeScalars.contains(last) { return true }
        guard last == "다" || last == "네", scalars.count >= 2 else { return false }
        let prev = scalars[scalars.count - 2]
        if prev == "니" { return true }
        let c = Int(prev.value) - 0xAC00
        return c >= 0 && c < 11172 && [4, 18, 20].contains(c % 28)
    }

    static let webAddress =
        #"(?i)https?://|www\.|(?<![\p{L}\p{N}])[a-z0-9-]+\.(?:com|net|org|io|kr|co|me|app|ly)(?![\p{L}\p{N}])"#

    /// 물 줄에 붙은 바시나주 부연 — "물 340g (+ 바시나주 25g)", "물 340g + 바시나주 25g",
    /// "물 365g (바시나주 25g 포함)". 키워드 앞이 물 줄이고 앞뒤에 각자 양이 있을 때만 나눈다
    /// ('포함'이면 앞의 양에서 뺀다). 아니면 nil — 줄 전체가 바시나주다
    static func bassinageClause(_ line: String) -> (water: Double, bassinage: Double)? {
        guard let kw = bassinageKeywords
            .compactMap({ line.range(of: $0, options: .caseInsensitive) })
            .min(by: { $0.lowerBound < $1.lowerBound })
        else { return nil }
        let head = String(line[..<kw.lowerBound])
        let tail = String(line[kw.upperBound...])
        guard matchesWater(head), let water = pickGrams(head), water > 0,
            let extra = pickGrams(tail), extra > 0
        else { return nil }
        if tail.contains("포함") {
            return water > extra ? (water - extra, extra) : nil
        }
        return (water, extra)
    }

    /// 배합표 제목 줄 — "〔캉파뉴〕 fiche technique" (손으로 쓴 "Baguette — fiche technique" 포함)
    static let ficheTitle = #"(?i)fiche[ \t]+technique[ \t]*$"#

    /// 앱이 쓴 배합표 제목 줄 — 이름을 〔 〕로 감싼다. 1: 줄 머리의 인용·글머리 기호("> ", "- "), 2: 레시피 이름.
    /// 이 제목은 이름으로만 읽고(이름에 숫자·재료 낱말·섹션 낱말이 있어도 — "캉파뉴 2", "호밀 100", "르방 캉파뉴 만들기"),
    /// 그 뒤의 재료 행은 자리로 읽는다(ficheRow). 손으로 쓴 배합표는 예전처럼 낱말로 읽는다
    static let appFicheTitleRegex = try? NSRegularExpression(
        pattern: #"^([^\p{L}\p{N}〔]*)〔(.*)〕[ \t]*fiche[ \t]+technique[ \t]*$"#, options: [.caseInsensitive])

    static func appFicheTitle(_ line: String) -> (prefix: String, name: String)? {
        let ns = line as NSString
        guard let m = appFicheTitleRegex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    /// 앱 배합표의 재료 행 — "이름␠␠900.0 g␠␠(90.0%)". 이름과 그램 사이가 두 칸이고 단위는 늘 g다.
    /// 1: 이름, 2: 그램, 3: % 괄호 안(밀가루·소금·르방·액체·이스트·기타 행 — 물·바시나주·합계 행에는 없다).
    /// 액체 행은 끝에 "· 수분 88.0%"가 붙는다. OCR·손으로 고친 줄(한 칸 띄움)은 해당하지 않아 일반 규칙으로 읽는다
    /// (rowName처럼 NSRegularExpression — String.range(of:)는 결합 문자가 붙은 숫자에서 웹과 갈린다)
    static let ficheRowRegex = try? NSRegularExpression(
        pattern:
            #"^[ \t]*(.*?[^ \t])[ \t]{2,}([0-9]+(?:\.[0-9]+)?)[ \t]*g(?:[ \t]+\(([^()]*%)\))?(?:[ \t]*·[ \t]*(?:수분|water)[ \t]*[0-9]+(?:\.[0-9]+)?[ \t]*%)?[ \t]*$"#,
        options: [.caseInsensitive])

    /// text: 제목 줄과 같은 머리 기호를 떼고 공백을 맞춘 줄, pct: % 괄호가 있는 행인가
    typealias FicheRow = (text: String, name: String, grams: Double, pct: Bool)

    /// 앱 배합표 제목 뒤의 줄이 재료 행이면 그 값. 제목 줄과 같은 머리 기호(prefix — 메일 인용 "> ")는 떼고,
    /// 붙여넣기에서 바뀐 공백(NBSP류·탭)은 두 칸 구분으로 맞춘다
    static func ficheRow(_ rawLine: String, prefix: String) -> FicheRow? {
        let raw = rawLine as NSString
        let body = !prefix.isEmpty && raw.hasPrefix(prefix) ? raw.substring(from: (prefix as NSString).length) : rawLine
        let text = body.replacingOccurrences(of: #"[\u00A0\u202F\u2009]"#, with: " ", options: rx)
            .replacingOccurrences(of: "\t", with: "  ", options: .literal)
        let ns = text as NSString
        guard let m = ficheRowRegex?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
            let grams = Double(ns.substring(with: m.range(at: 2)))
        else { return nil }
        return (text, ns.substring(with: m.range(at: 1)), grams, m.range(at: 3).location != NSNotFound)
    }

    /// 배합표의 이스트 행 이름 — 웹 "이스트 (생이스트)"·iOS "인스턴트 이스트"·영어 "Fresh yeast"처럼 이스트 낱말뿐인 이름
    static func isFicheYeastLabel(_ label: String) -> Bool {
        label.range(of: #"(?i)이스트|yeast|levure"#, options: rx) != nil
            && label.replacingOccurrences(
                of: #"(?i)생이스트|이스트|인스턴트|드라이|yeast|fresh|instant|dry|levure|sèche|fraîche|[^\p{L}]"#,
                with: "", options: rx
            ).isEmpty
    }

    /// 배합표 르방 행 이름에 적힌 수분율(0~) — "르방 (리퀴드 liquide 100%)", "Stiff levain 50%". 르방 행이 아니면 nil
    static func ficheLevainHydration(_ label: String) -> Double? {
        guard matchesLevain(label) else { return nil }
        let ns = label as NSString
        guard let re = try? NSRegularExpression(pattern: #"([0-9]+(?:\.[0-9]+)?)[ \t]*%"#),
            let m = re.firstMatch(in: label, range: NSRange(location: 0, length: ns.length)),
            let pct = Double(ns.substring(with: m.range(at: 1)))
        else { return nil }
        return pct / 100
    }

    /// 배합표에서 이름과 무관하게 밀가루가 아닌 행 — 수분 표기가 붙은 액체 행, 이스트 낱말뿐인 행 (자리가 밀가루 구간이어도)
    static func isFicheTailRow(_ line: String, _ label: String) -> Bool {
        waterRatioNote(line) != nil || isFicheYeastLabel(label)
    }

    /// 배합표의 고정 행 이름 — 소금·물 행과 수분율이 적힌 르방 행은 밀가루 구간에 있어도(물 행을 지우거나 물 행에 %를
    /// 붙인 텍스트) 밀가루가 아니다
    static func isFicheFixedLabel(_ label: String) -> Bool {
        label.range(
            of: #"(?i)^(?:소금|salt|sel|물|물 \(본반죽\)|본반죽 물|mixing water|water|eau)$"#, options: rx) != nil
            || ficheLevainHydration(label) != nil
    }

    /// 앱 배합표 액체 행의 수분 표기 — "요거트  100.0 g  (10.0%) · 수분 90.0%"(영어 "· water 90.0%").
    /// 표기를 뗀 줄과 수분 비율(0~1), 없으면 nil
    static func waterRatioNote(_ line: String) -> (rest: String, ratio: Double)? {
        // 배합표가 늘 앞에 쓰는 퍼센트 괄호에 묶는다 — "강력분 500g · 수분 70%"는 밀가루다
        let pattern = #/\)[ \t]*·[ \t]*(?:수분|water)[ \t]*([0-9]+(?:\.[0-9]+)?)[ \t]*%[ \t]*$/#
            .ignoresCase()
            .matchingSemantics(.unicodeScalar)
        guard let m = line.firstMatch(of: pattern), let v = Double(m.1), v <= 100 else { return nil }
        return (String(line[...m.range.lowerBound]), v / 100)
    }

    /// 분량 표기 — "빵 2개 분량", "2 loaves", 앱 배합표의 "분할 2개 — 개당"·"Divide by 2 — each"
    static func servings(in line: String) -> Double? {
        let pattern =
            #"(?:빵\s*)?(?<![0-9])([0-9]{1,2})\s*(?:개|덩이|덩어리)\s*분량|(?<![\p{L}\p{N}])([0-9]{1,2})\s+loaves?(?!\p{L})|(?:분할\s*([0-9]{1,2})\s*개|(?<!\p{L})divide\s+by\s+([0-9]{1,2}))\s*[—–-]\s*(?:개당|each)"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
            let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        else { return nil }
        for i in 1..<m.numberOfRanges {
            if let r = Range(m.range(at: i), in: line), let n = Double(line[r]), n >= 1, n <= 99 {
                return n
            }
        }
        return nil
    }

    /// 공정 서술부를 노트로 — SNS 토큰만 걷어내고 시간·온도("1시간", "230도")는 남긴다.
    /// 앞뒤 빈 줄은 버리고 이어진 빈 줄은 하나로
    static func methodText(_ lines: ArraySlice<String>) -> String? {
        var out: [String] = []
        for raw in lines {
            let l = stripSocialTokens(raw).trimmingCharacters(in: .whitespaces)
            if l.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(l)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

    // MARK: 섹션 헤더

    /// 르방 빌드 섹션 헤더 — "르방 만들기", "스타터 리프레시" 등 (숫자 없는 줄)
    static func isLevainBuildHeader(_ line: String) -> Bool {
        matchesLevain(line)
            && contains(line, ["만들기", "만드는", "빌드", "build", "리프레시", "refresh", "키우기", "밥주기", "먹이주기"])
    }

    /// 본반죽 섹션 헤더
    static func isMainDoughHeader(_ line: String) -> Bool {
        contains(line, ["본반죽", "본 반죽", "최종반죽", "최종 반죽", "main dough", "final dough"])
    }

    /// 르방 낱말뿐인 머리글 — "Levain", "르방", "[스타터]", "Levain:", "For the levain", "르방 (전날 밤)", "Leaven".
    /// 레시피 제목("Levain")이나 베이커스 % 줄("Levain 20%")일 수도 있어, 숫자가 없고 바로 뒤가 재료 줄이며
    /// 반죽 머리글이 따로 있을 때만 빌드 섹션으로 본다 (parse의 isPlainHeader·doughHeaderExists)
    static func isBareLevainHeader(_ line: String) -> Bool {
        matchesLevain(line)
            && line.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: rx)
                .replacingOccurrences(
                    of: #"(?i)르방|르뱅|levain|leaven|스타터|starter|발효종|사전반죽|풀리시|풀리쉬|폴리쉬|폴리시|poolish|biga|비가|sourdough|ferment|리퀴드|뒤흐|liquide|liquid|stiff|ingredients?|재료|준비|pour|for|the|dur|pre|종|le|la|du|[^\p{L}]"#,
                    with: "", options: rx
                ).isEmpty
    }

    /// 반죽·재료 낱말뿐인 머리글 — "Dough", "For the dough:", "Dough Mix", "반죽", "반죽 만들기", "[반죽 재료]", "재료",
    /// "Pour la pâte". 빌드 섹션을 끝낼 때만 쓴다 (섹션 밖에서는 제목이나 표 머리글이다)
    static func isGenericDoughHeader(_ line: String) -> Bool {
        let t = line.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: rx)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: rx)
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        return t.range(
            of: #"^(?:(?:for )?(?:the )?(?:main |final |bread )?dough(?: (?:ingredients|mix))?|(?:final |main |dough )?mix|autolyse|for the bread|(?:main )?ingredients|(?:pour )?(?:la )?pâte(?: finale)?|pétrissage(?: final)?|(?:메인 ?|본 ?|최종 ?|빵 )?반죽(?: ?(?:재료|만들기|하기|배합))?|(?:메인 ?)?도우|(?:본 ?|나머지 ?)?재료)$"#,
            options: rx) != nil
    }

    /// 공정(만드는 법) 섹션 헤더 — 이후 줄은 서술부로 보고 파싱을 멈춘다
    static func isMethodHeader(_ line: String) -> Bool {
        !matchesLevain(line)
            && (contains(line, [
                "만드는 법", "만드는법", "방법", "만들기", "순서", "공정", "과정",
                "method", "instruction", "direction", "préparation", "étapes",
            ])
                || containsWord(line, "steps")
                || containsWord(line, "how to")
                || containsWord(line, "procedures?"))
    }

    // MARK: 파싱

    public static func parse(_ text: String) -> ParsedRecipeText {
        var name: String?
        var flours: [Flour] = []
        var water = 0.0
        var bassinage = 0.0
        var salt = 0.0
        var levainGrams = 0.0
        var levainHydration = 1.0
        var levainHydrationExplicit = false
        var levainName: String?
        var liquids: [Liquid] = []
        var yeast = Yeast()
        var extras: [Extra] = []
        var matched = 0
        var pieces: Double?
        var methodStart: Int?

        // 섹션 상태 — 르방 빌드 섹션 재료는 본반죽에 합산하지 않는다
        enum Section { case main, levainBuild, stopped }
        var section = Section.main
        var buildFlour = 0.0
        var buildWater = 0.0
        var buildTotal = 0.0
        // 빌드 안의 다음 단계 머리글("2차 리프레시", "아침") 바로 뒤 — 앞 단계에 종이 있었으면 그 단계의 첫 르방 줄은
        // 앞 단계에서 넘겨받은 양이다 ("Stir together, then add: / 20g starter"처럼 종을 뒤에 쓴 한 단계 빌드는 아니다)
        var buildStageStart = false
        var buildSeedSeen = false
        // 풀리시·비가의 관례 수분율 — 빌드 섹션의 물/밀가루 비가 있으면 그쪽이 먼저다
        var prefermentDefault: Double?
        // 앱 배합표 제목 줄 다음의 첫 재료들은 이름과 무관하게("Manitoba", "Tipo 00") 밀가루 행이다 — 배합표는 밀가루 행
        // 다음에 늘 본반죽 물 행(0 g이어도)을 쓰므로, 물 줄이나 밀가루가 아닌 첫 재료에서 이 구간이 끝난다
        var ficheFlours = true
        // 르방 행(또는 르방 속 밀가루 행) 다음의 % 괄호 행은 이름과 무관하게 액체(수분 표기)·이스트·기타 재료다 —
        // % 괄호가 없는 합계 행에서 끝난다
        var ficheTail = false
        // 밀가루·소금 행을 읽기 전에 온 르방 행(손으로 순서를 바꾼 배합표)은 구간을 바로 바꾸지 않는다 — 뒤의 밀가루 행이
        // 기타 재료가 되지 않게. 대신 밀가루 구간이 닫힌 뒤의 첫 % 행(소금·물·르방 라벨 말고)에서 꼬리 구간을 연다
        var ficheFlourSeen = false
        var ficheSaltSeen = false
        var ficheTailPending = false

        // 전처리 + 구분자 분할
        let rawLines = lines(of: text)
        /// row: 앱 배합표의 재료 행 — 이름·그램을 자리로 읽은 값 (전처리·구분자 분할을 거치지 않는다)
        typealias Segment = (text: String, hadDuration: Bool, lineIndex: Int, fiche: Bool, row: FicheRow?)
        var segments: [Segment] = []
        var ficheTitleSeen = false
        // 앱 배합표 제목 줄 앞의 인용·글머리 기호 — nil이면 앱 배합표가 아니다
        var appFichePrefix: String?
        for (index, rawLine) in rawLines.enumerated() {
            if let appTitle = appFicheTitle(rawLine) {
                // 앱 배합표 제목은 이름으로만 읽는다 — 첫 제목이 이름이다
                if appFichePrefix == nil {
                    let title = appTitle.name.trimmingCharacters(in: .whitespaces)
                    name = title.isEmpty ? nil : title
                }
                appFichePrefix = appTitle.prefix
                ficheTitleSeen = true
                continue
            }
            let fiche = ficheTitleSeen
            if rawLine.range(of: ficheTitle, options: rx) != nil { ficheTitleSeen = true }
            if let prefix = appFichePrefix, let row = ficheRow(rawLine, prefix: prefix) {
                segments.append((row.text, false, index, fiche, row))
                continue
            }
            // "G." "1)" 같은 머리 기호를 먼저 떼야 헤더("1. 재료")를 제대로 거른다
            let pre = stripTemperatures(stripSocialTokens(cleanTitle(rawLine)))
            if pieces == nil { pieces = servings(in: pre) }
            let body = stripYieldLead(pre)
            let line = stripDurations(body)
            // 시간·차수만 남았던 공정 줄("벌크 발효 4시간", "1차 발효")은 제목 후보가 아니다
            let hadDuration = line != body
            var parts = splitSegments(line)
            // 쉼표·슬래시로 이어 쓴 조리 줄("오븐 250 예열, 230 20분, 210 20분")은 통째로 조리 문장이다 —
            // 첫 조각만 걸러지고 나머지 수가 이름 없는 재료로 남지 않게.
            // 뒤 조각에 배합이 있으면("Mix flour 500, water 350, …") 머리 동사만 떼고 조각별로 읽는다 — 굽기 단계 줄의 물은
            // 스팀용이라("Preheat oven 250, pour boiling water 200 into tray") 그대로 거른다
            if parts.count > 1, !numberTokens(in: line).contains(where: { $0.kind == .mass }),
                isMethodSentence(parts[0])
            {
                func stripLead(_ p: String) -> String {
                    stripLeadingSymbols(p)
                        .replacingOccurrences(of: methodLead, with: "", options: rx)
                        .replacingOccurrences(of: #"^[ \t]*:"#, with: "", options: rx)
                }
                func isBake(_ p: String) -> Bool { stripLeadingSymbols(p).range(of: bakeLead, options: rx) != nil }
                if !parts.dropFirst().contains(where: isCoreIngredient)
                    || (isBake(parts[0]) && !isCoreIngredient(stripLead(parts[0])))
                {
                    continue
                }
                parts[0] = stripLead(parts[0])
                // 머리 조각이 배합이면("Bake day: flour 500, …") 뒤 조각의 조리 동사도 뗀다("…, add salt 10") —
                // "Rest 30, add salt 10"과 굽기 조각("…, bake at 230 with water 50 for steam")은 그대로 거른다
                if isCoreIngredient(parts[0]) {
                    for i in 1..<parts.count
                    where isMethodSentence(parts[i]) && isCoreIngredient(parts[i]) && !isBake(parts[i]) {
                        parts[i] = stripLead(parts[i])
                    }
                }
            }
            segments.append(contentsOf: parts.map { ($0, hadDuration, index, fiche, nil) })
        }

        // 섹션 머리글 판정 (미리 보기와 본 루프가 같은 기준을 쓴다)
        /// 숫자 없는 머리글 줄인가 — 양이 없고 괄호 밖에 수·단위가 없다 ("Levain 20%"·"계란 2개"는 아니다).
        /// 본반죽 머리글은 분량 표기가 붙어도 머리글이다 ("Final dough - 2 loaves")
        func isPlainHeader(_ seg: Segment) -> Bool {
            if seg.row != nil { return false }
            let line = seg.text.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { return false }
            if let grams = pickGrams(line), grams > 0 { return false }
            let outer = numberTokens(in: line.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: rx))
            return outer.isEmpty || (isMainDoughHeader(line) && outer.allSatisfy { $0.kind == .measure })
        }
        /// 양이 적힌 재료 줄인가 — 서술문("…넣어 섞는다", "Mix 500g flour …")은 아니다
        func isIngredientLine(_ seg: Segment) -> Bool {
            if let row = seg.row { return row.grams > 0 }
            let line = seg.text.trimmingCharacters(in: .whitespaces)
            if shouldSkip(line) { return false }
            guard let grams = pickGrams(line), grams > 0 else { return false }
            if isChatty(line.replacingOccurrences(of: #"[^\p{L}\p{N}!?]+$"#, with: "", options: rx)) { return false }
            return stripLeadingSymbols(line).range(of: methodLead, options: rx) == nil
        }
        /// 머리글 바로 다음(빈 줄 건너)이 재료 줄인가 — 공정의 단계 제목("1. 반죽")·서술 속 낱말은 섹션 머리글이 아니다
        func startsIngredients(_ index: Int) -> Bool {
            for k in (index + 1)..<max(index + 1, segments.count)
            where !segments[k].text.trimmingCharacters(in: .whitespaces).isEmpty {
                return isIngredientLine(segments[k])
            }
            return false
        }
        /// 바로 앞 줄이 재료 줄인가 — 재료 목록 한가운데의 양 없는 줄("르방 (스타터)")은 섹션 머리글이 아니다
        func followsIngredient(_ index: Int) -> Bool {
            index > 0 && !segments[index - 1].text.trimmingCharacters(in: .whitespaces).isEmpty
                && isIngredientLine(segments[index - 1])
        }
        /// from 뒤 첫 반죽 머리글("Final dough", "본반죽") 아래 묶음의 재료 무게 합 (없으면 0) — 때 낱말 묶음이 그보다 작으면
        /// 본반죽 오토리즈가 아니라 빌드의 다음 단계다 ("다음날 아침 / 강력분 100g / 물 100g" 뒤 "본반죽 / 강력분 900g …")
        func laterDoughGrams(_ from: Int) -> Double {
            for k in from..<max(from, segments.count) {
                let t = segments[k].text.trimmingCharacters(in: .whitespaces)
                guard isPlainHeader(segments[k]), isMainDoughHeader(t) || isGenericDoughHeader(t) else { continue }
                var j = k + 1
                while j < segments.count, segments[j].text.trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                var sum = 0.0
                while j < segments.count, !segments[j].text.trimmingCharacters(in: .whitespaces).isEmpty {
                    if isIngredientLine(segments[j]) { sum += pickGrams(segments[j].text) ?? 0 }
                    j += 1
                }
                return sum
            }
            return 0
        }
        /// 빌드 섹션 안의 머리글이 빌드의 다음 단계인가 — 그 아래 묶음(다음 빈 줄까지)이
        /// - 먹이 낱말 머리글("2차 리프레시", "Second build", "2차 피딩") 아래에서는 소금이 없을 때,
        /// - 그 밖에는 밀가루·물·르방뿐이면서 첫 재료가 넘겨받은 르방이거나, 머리글이 "Stage 2"이거나,
        ///   머리글이 때 낱말("다음날", "Evening", "Le soir")이고 묶음이 먹이 크기일 때 — 앞 빌드의 다섯 배 이하이거나 뒤 본반죽
        ///   묶음보다 가벼울 때(본반죽 오토리즈가 아니게). 때를 가리키는 반죽 낱말 머리글("Dough day")의 르방 첫 묶음도 먹이 크기여야 한다.
        /// 다른 준비 단계(탕종·오토리즈·Soaker)나 반죽·믹싱 머리글은 때 낱말이 붙어도("Morning autolyse", "탕종 (전날 밤)")
        /// 빌드가 아니다 — 반죽 낱말이 때를 가리키면("2차 리프레시 (반죽 4시간 전)", "Dough day morning") 그대로 단계다
        func continuesBuild(_ index: Int) -> Bool {
            let header = segments[index].text.trimmingCharacters(in: .whitespaces)
            if header.range(
                of:
                    #"(?i)탕종|탕중|유다네|오토리즈|tangzhong|yudane|scald|soaker|autoly|(?<!(?:before|avant)[ \t]{1,3}(?:(?:the|la|le)[ \t]{1,3})?)(?:믹싱|반죽|mix|dough|pâte|pétri)(?!\p{L}*[ \t]*(?:전|당일|하는[ \t]*날|day))"#,
                options: rx) != nil
            {
                return false
            }
            let feedHeader =
                header.range(
                    of: #"(?i)빌드|build|리프레[시쉬]|refresh|rafra[iî]ch|먹이|밥 ?주기|키우기|피딩|feed|급여"#, options: rx)
                != nil
            var any = false
            var levainFirst = false
            var blockGrams = 0.0
            var k = index + 1
            while k < segments.count, !segments[k].text.trimmingCharacters(in: .whitespaces).isEmpty {
                defer { k += 1 }
                guard isIngredientLine(segments[k]) else { continue }
                let l = segments[k].text
                if matchesLevain(l) {
                    if !any { levainFirst = true }
                } else if !matchesWater(l), !matchesFlour(l), !feedHeader || matchesSalt(l) {
                    return false
                }
                blockGrams += pickGrams(l) ?? 0
                any = true
            }
            guard any else { return false }
            func feedSized() -> Bool { blockGrams <= 5 * buildTotal || blockGrams < laterDoughGrams(k) }
            return
                (levainFirst
                && (header.range(of: #"(?i)믹싱|반죽|mix|dough|pâte|pétri"#, options: rx) == nil || feedSized()))
                || feedHeader
                || header.range(of: #"(?i)stage"#, options: rx) != nil
                || (header.range(
                    of:
                        #"(?i)아침|저녁|밤|오전|오후|새벽|다음 ?날|당일|morning|afternoon|noon|evening|night|next day|matin|soir|lendemain|veille|nuit"#,
                    options: rx) != nil
                    && feedSized())
        }
        func isDoughHeader(at index: Int) -> Bool {
            let seg = segments[index]
            guard isPlainHeader(seg), startsIngredients(index) else { return false }
            let line = seg.text.trimmingCharacters(in: .whitespaces)
            return isMainDoughHeader(line) || isGenericDoughHeader(line)
        }
        // 반죽 머리글이 (공정 머리글 앞에) 하나라도 있는가 — 르방 낱말뿐인 머리글("Levain")을 빌드 섹션으로 읽을 조건
        var doughHeaderExists = false
        var amounts = 0
        for (k, seg) in segments.enumerated() {
            if isDoughHeader(at: k) {
                doughHeaderExists = true
                break
            } else if amounts >= 2, isPlainHeader(seg), isMethodHeader(seg.text.trimmingCharacters(in: .whitespaces)) {
                break
            } else if isIngredientLine(seg) {
                amounts += 1
            }
        }

        for (index, segment) in segments.enumerated() {
            let line = segment.text.trimmingCharacters(in: .whitespaces)
            if section == .stopped { continue }
            if let row = segment.row {
                // 앱 배합표 행은 자리로 읽는다 — 이름에 다른 종류의 낱말이 있어도("아몬드가루", "토핑 소금", "Baker's flour")
                // 밀가루 구간에서는 밀가루, 르방 행 뒤에서는 액체·이스트·기타 재료다
                let beforeFlours = !ficheFlourSeen && !ficheSaltSeen
                if isLevainBreakdownRow(line) {
                    if beforeFlours {
                        ficheTailPending = true
                    } else {
                        ficheFlours = false
                        ficheTail = true
                    }
                    continue
                }
                if ficheTailPending, row.pct,
                    !ficheFlours || (ficheSaltSeen && !flours.isEmpty && !matchesFlour(row.name)),
                    !isFicheFixedLabel(row.name)
                {
                    ficheFlours = false
                    ficheTail = true
                    ficheTailPending = false
                }
                if row.pct, ficheFlours, !isFicheFixedLabel(row.name), !isFicheTailRow(line, row.name) {
                    ficheFlourSeen = true
                    if row.grams > 0 {
                        flours.append(Flour(name: row.name, grams: row.grams))
                        matched += 1
                    }
                    continue
                }
                if row.pct, ficheTail {
                    if row.grams > 0 {
                        if let ratio = waterRatioNote(line) {
                            liquids.append(Liquid(name: row.name, grams: row.grams, waterRatio: ratio.ratio))
                        } else if isFicheYeastLabel(row.name) {
                            yeast.grams += row.grams
                            if contains(row.name, ["인스턴트", "드라이", "instant", "dry", "sèche"]) {
                                yeast.type = .instant
                            }
                        } else {
                            extras.append(Extra(name: row.name, grams: row.grams))
                        }
                        matched += 1
                    }
                    continue
                }
                if row.pct, let rowHydration = ficheLevainHydration(row.name) {
                    // 르방 행 — 수분율은 행 이름에 적힌 그대로다 (30~150% 밖이어도, 타입 낱말과 어긋나도)
                    if beforeFlours {
                        ficheTailPending = true
                    } else {
                        ficheFlours = false
                        ficheTail = true
                    }
                    levainHydration = rowHydration
                    levainHydrationExplicit = true
                    if row.grams > 0 {
                        levainGrams += row.grams
                        matched += 1
                    }
                    continue
                }
                // % 괄호가 없는 행(합계)에서 꼬리 구간이 끝난다 — 물·바시나주·소금 행은 아래 일반 규칙으로
                if !row.pct { ficheTail = false }
                if row.pct, matchesSalt(row.name) { ficheSaltSeen = true }
            }
            // 빌드 섹션을 끝내는 재료 머리글("재료", "Ingredients")은 표 머리글 거르기보다 먼저 본다 —
            // 빌드 재료가 나오기 전의 "르방 만들기 / 재료"는 빌드의 머리글이다
            if section == .levainBuild, buildTotal > 0, isDoughHeader(at: index) {
                section = .main
                continue
            }
            if shouldSkip(line) { continue }
            // 밀가루 행보다 먼저 온 물 행과 액체·이스트 행은 밀가루 구간을 닫지 않는다 (섞는 순서로 고친 배합표)
            let holdFlourZone = segment.row.map { !ficheFlourSeen || isFicheTailRow(line, $0.name) } ?? false
            if segment.fiche, matchesWater(line), !holdFlourZone { ficheFlours = false }

            let grams = pickGrams(line)
            // %는 괄호 안("(수분율 100%)")에도 오므로 전체에서 찾되,
            // "(총 수분율 75%)"처럼 반죽 전체를 가리키는 괄호는 이 재료의 %가 아니다
            let pctTokens = numberTokens(
                in: line.replacingOccurrences(
                    of: #"\([^)]*(?:총|반죽|total)[^)]*\)"#, with: " ", options: [rx, .caseInsensitive]))
            let percent = pctTokens.first(where: { $0.kind == .percent })?.value
            let firstQty =
                pctTokens.firstIndex(where: { $0.kind == .mass || $0.kind == .bare }) ?? pctTokens.endIndex
            let leadPct = pctTokens[..<firstQty].first(where: { $0.kind == .percent })?.value

            guard let grams, grams > 0 else {
                // 괄호 밖에 컵·스푼·개수만 있는 줄은 그램을 모르는 재료 줄 — 섹션 헤더·제목 후보가 아니다
                // ("본반죽 (빵 2개 분량)"은 머리글)
                let outer = line.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: rx)
                if numberTokens(in: outer).contains(where: { $0.kind == .measure }), !isMainDoughHeader(line) {
                    continue
                }
                // 숫자 없는 줄: 섹션 헤더 또는 제목 후보
                if isLevainBuildHeader(line)
                    || (doughHeaderExists && isBareLevainHeader(line) && isPlainHeader(segment)
                        && !followsIngredient(index) && startsIngredients(index))
                {
                    section = .levainBuild
                } else if isMainDoughHeader(line) {
                    section = .main
                } else if section == .levainBuild, buildTotal > 0, !matchesLevain(line), !isMethodHeader(line),
                    isPlainHeader(segment), segment.lineIndex > 0,
                    rawLines[segment.lineIndex - 1].trimmingCharacters(in: .whitespaces).isEmpty,
                    line.components(separatedBy: .whitespaces).filter({ !$0.isEmpty }).count <= 4,
                    startsIngredients(index), !continuesBuild(index)
                {
                    // 빌드 섹션은 빈 줄 뒤의 다른 섹션 머리글("Soaker", "토핑")에서도 끝난다 — 그 재료가 르방 무게에 들어가지 않게
                    section = .main
                } else if section == .levainBuild, buildTotal > 0, isPlainHeader(segment), !isMethodHeader(line) {
                    buildStageStart = true
                } else if matched >= 2, isMethodHeader(line) {
                    section = .stopped
                    methodStart = segment.lineIndex
                } else if name == nil, matched == 0, section == .main, !segment.hadDuration {
                    // 이름은 재료보다 앞선 줄에서만 — 재료 뒤의 맺음말("Enjoy", "PFF 20%")·"계란 (2개)"는 이름이 아니다
                    name = titleCandidate(line)
                }
                continue
            }

            // 글자 없이 수만 있는 조각("…, 230 20분")은 재료가 아니다
            if segment.row == nil, line.range(of: #"\p{L}"#, options: rx) == nil { continue }

            matched += 1

            // 르방 빌드 섹션: 밀가루/물 비율로 수분율을 추정하고 총량만 기억한다
            if section == .levainBuild {
                // 다음 단계가 앞 단계 르방의 일부로 시작하면("아침 / 르방 40g / 강력분 100g / 물 100g") 앞 단계는 그 양만 남는다 —
                // 넘겨받은 르방을 종으로 다시 더하지 않게 (밀가루·물도 같은 비율로 줄인다)
                let carried = buildStageStart && buildSeedSeen && matchesLevain(line) && grams <= buildTotal
                buildStageStart = false
                if carried {
                    let k = grams / buildTotal
                    buildFlour *= k
                    buildWater *= k
                    buildTotal = grams
                    continue
                }
                buildTotal += grams
                if matchesLevain(line) {
                    // 종(chef) — 총량에만 반영
                    buildSeedSeen = true
                } else if matchesWater(line) {
                    buildWater += grams
                } else if matchesFlour(line) {
                    buildFlour += grams
                } else {
                    // 르방 낱말이 아닌 종("chef", "종", "lievito madre")도 종이다
                    buildSeedSeen = true
                }
                continue
            }

            let note = waterRatioNote(line)
            let flourCount = flours.count
            if contains(line, bassinageKeywords) {
                if let clause = bassinageClause(line) {
                    water += clause.water
                    bassinage += clause.bassinage
                } else {
                    bassinage += grams
                }
            } else if matchesLevain(line) {
                levainGrams += grams
                levainName = ingredientName(from: line)
                let typeH = typeHydration(line)
                if let leadPct, leadPct >= 30, leadPct <= 150,
                    typeH.map({ $0 >= 0.75 ? leadPct >= 75 : leadPct <= 75 }) ?? true
                {
                    // 양보다 앞선 30~150%는 이 르방의 수분율 — "르방 (리퀴드 liquide 80%)  200.0 g", "levain liquide à 80% 150g".
                    // 타입 낱말과 어긋나면("Levain liquide 40% 400g") 베이커스 퍼센트다. 뒤흐도 정확히 75%는 받는다 —
                    // 0.745~0.75 미만은 뒤흐로 분류되지만 %는 반올림해 75로 찍힌다
                    levainHydration = leadPct / 100
                    levainHydrationExplicit = true
                } else if let typeH {
                    levainHydration = typeH
                    levainHydrationExplicit = true
                } else if let percent, percent >= 30, percent <= 150 {
                    // 30~150% 밖의 %는 수분율이 아니라 베이커스 퍼센트 표기일 가능성이 높다
                    // (예: "르방 100g (20%)") — 무시하고 기본 수분율을 유지한다
                    levainHydration = percent / 100
                    levainHydrationExplicit = true
                } else if let h = prefermentHydration(line) {
                    prefermentDefault = h
                }
            } else if let note {
                // 수분 표기가 이름의 키워드보다 먼저다 — "Yeast water", "코코넛 워터", 수분율을 고친 우유
                liquids.append(
                    Liquid(name: rowName(note.rest, fiche: segment.fiche), grams: grams, waterRatio: note.ratio))
            } else if matchesSalt(line) {
                salt += grams
            } else if contains(line, ["이스트", "yeast", "levure", "효모"]) || containsWord(line, "IDY") {
                yeast.grams += grams
                if contains(line, ["인스턴트", "드라이", "instant", "dry", "sèche"]) || containsWord(line, "IDY") {
                    yeast.type = .instant
                }
            } else if contains(line, milkKeywords) {
                liquids.append(
                    Liquid(name: rowName(line, fiche: segment.fiche), grams: grams,
                           waterRatio: LiquidPreset.milk.waterRatio))
            } else if contains(line, eggKeywords) {
                liquids.append(
                    Liquid(name: rowName(line, fiche: segment.fiche), grams: grams,
                           waterRatio: LiquidPreset.egg.waterRatio))
            } else if matchesWater(line) {
                water += grams
            } else if matchesFlour(line) || (segment.fiche && ficheFlours) {
                flours.append(Flour(name: rowName(line, fiche: segment.fiche), grams: grams))
            } else {
                extras.append(Extra(name: rowName(line, fiche: segment.fiche), grams: grams))
            }
            if flours.count == flourCount, !holdFlourZone { ficheFlours = false }
        }

        // 르방 빌드 섹션 정산:
        // 본반죽에 르방 g가 명시돼 있으면 빌드 재료는 그 내역이므로 버리고,
        // 없으면 빌드 총량이 곧 르방이다. 수분율은 빌드의 물/밀가루 비로 추정.
        var usedBuildRatio = false
        if buildTotal > 0 {
            if levainGrams == 0 { levainGrams = buildTotal }
            if !levainHydrationExplicit, buildFlour > 0 {
                let h = buildWater / buildFlour
                if h >= 0.3, h <= 1.5 {
                    levainHydration = h
                    usedBuildRatio = true
                }
            }
        }
        if !levainHydrationExplicit, !usedBuildRatio, let d = prefermentDefault {
            levainHydration = d
            levainHydrationExplicit = true
        }

        let input = DoughInput(
            flours: flours,
            water: water,
            bassinage: bassinage,
            salt: salt,
            levain: Levain(
                type: levainTypeFor(hydration: levainHydration),
                hydration: levainHydration,
                grams: levainGrams,
                flourName: levainName?.isEmpty == true ? nil : levainName.flatMap {
                    // "르방 리퀴드" 자체는 표시용 이름으로 의미 없음
                    matchesLevain($0) ? nil : $0
                }),
            liquids: liquids,
            yeast: yeast,
            extras: extras)
        return ParsedRecipeText(
            name: name, input: input, matchedLineCount: matched,
            levainHydrationExplicit: levainHydrationExplicit,
            methodNote: methodStart.flatMap { methodText(rawLines[$0...]) },
            pieces: pieces)
    }
}
