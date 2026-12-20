import Foundation
import os

/// 레시피 텍스트 → 배합 규칙 기반 파서.
/// Apple Intelligence를 쓸 수 없는 기기의 폴백이자, OCR 결과의 1차 해석기.
/// 키워드는 한국어·영어·프랑스어 제빵 용어를 커버한다.
/// 웹(src/lib/recipeParser.ts)의 이식본 — 규칙·테스트를 동일하게 유지할 것 (같은 글에 같은 결과:
/// Tests/DoughmetryCoreTests/Fixtures/parser-cases.json을 두 파서가 함께 읽는다).
///
/// 처리 순서: 머리 기호 제거 → SNS 토큰·키캡 번호 제거 → 온도·시간·차수 표기 제거 → 구분자 분할
/// → 섹션 인식(르방 빌드/본반죽/공정) → 재료 분류.
///
/// 웹과 글자 하나까지 같게 하려고 문자열은 웹(JS)의 뜻으로 다룬다 — 정규식은 ICU(코드포인트 단위, RegexCache),
/// 자리·길이는 UTF-16 단위, 공백 떼기는 `trim`(JS trim과 같은 공백), 낱말 찾기는 소문자로 바꾼 글의 바이트 비교(`contains`).
/// `hasPrefix`·`contains(_:)`·`trimmingCharacters(in:)`·`range(of:options:)`는 자소 단위·정준 동등 비교라 쓰지 않는다

public struct ParsedRecipeText: Equatable, Sendable {
    public var name: String?
    public var input: DoughInput
    /// 재료로 인식된 줄 수 — 0이면 인식 실패로 판단
    public var matchedLineCount: Int
    /// 르방 수분율을 텍스트가 직접 밝혔는지(30~150%, 리퀴드/뒤흐 키워드, 풀리시·비가) — 기본값·빌드 섹션 추정은 false
    public var levainHydrationExplicit: Bool
    /// 레시피 노트로 저장할 원문 — 반죽 밖 구성요소(토핑·필링·데치는 물)의 줄과, 공정(만드는 법) 머리글부터 끝까지.
    /// 없으면 nil
    public var methodNote: String?
    /// 분량 표기("2개 분량", "2 loaves", 배합표의 "분할 2개 — 개당")에서 읽은 분할 개수. 없으면 nil
    public var pieces: Double?
    /// 앱이 쓴 배합표(〔이름〕 fiche technique + 재료 행)를 자리로 읽었는가 — 이런 글은 규칙 결과가 곧 원본이라
    /// Apple Intelligence 초안을 거치지 않는다
    public var isAppFiche: Bool
    /// 반죽 밖 구성요소로 읽어 배합에서 뺀 줄의 자리 — 토핑·필링·글레이즈·데치는 물·소금물 같은 섹션의 머리글과 그 줄, 그 줄만의 쓰임
    /// ("Rice flour for dusting", "olive oil, for the bowl"), 데치는 물·스팀 물, 얹거나 바르라는 단계("Top with 30g oats before baking",
    /// "Brush with 20g water"), 도구 줄("Matériel : cocotte 24 cm, banneton 750 g"). 파싱한 글(cleanForParsing의 결과)을 줄로 나눈
    /// 자리(0부터, 오름차순)다. 섹션 사이의 메모 묶음("Notes")과 만드는 법은 들지 않는다 — 반죽의 하나뿐인 소금을 적은 소금물·뿌리기
    /// 줄은 반죽 줄이라 들지 않는다.
    /// iOS 전용 — 웹 파서에는 없고 공유 고정 결과(parser-cases.json)에도 들지 않는다. Apple Intelligence에 줄 글에서 이
    /// 줄들을 뺀다 (`modelInput`)
    public var asideLineIndexes: [Int]
    /// 결과의 양 가운데 밀가루 대비 %로 정한 것이 있는가 — %만 적은 재료("500g flour, 75% water, 20% starter, 2% salt")나,
    /// 물 줄 없이 밝힌 반죽 수분율("75% hydration")로 정한 물. 모델은 모든 양을 g로 읽어 초안이 늘 규칙 결과와 어긋나므로
    /// 이런 글은 Apple Intelligence 초안을 거치지 않는다. iOS 전용 — 웹 파서에는 없고 공유 고정 결과(parser-cases.json)에도
    /// 들지 않는다
    public var amountsFromPercent: Bool

    public init(
        name: String?, input: DoughInput, matchedLineCount: Int, levainHydrationExplicit: Bool = false,
        methodNote: String? = nil, pieces: Double? = nil, isAppFiche: Bool = false, asideLineIndexes: [Int] = [],
        amountsFromPercent: Bool = false
    ) {
        self.name = name
        self.input = input
        self.matchedLineCount = matchedLineCount
        self.levainHydrationExplicit = levainHydrationExplicit
        self.methodNote = methodNote
        self.pieces = pieces
        self.isAppFiche = isAppFiche
        self.asideLineIndexes = asideLineIndexes
        self.amountsFromPercent = amountsFromPercent
    }
}

public enum RecipeTextParser {
    // MARK: 문자열 도우미 (웹 JS와 같은 뜻)

    /// 웹 `trim`·`\s`가 공백으로 보는 글자 — 탭·줄바꿈류·Zs·BOM
    @inline(__always)
    static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    /// 웹 `String.prototype.trim`
    static func trim(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.first, let last = scalars.last else { return s }
        if !isSpace(first), !isSpace(last) { return s }
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end, isSpace(scalars[start]) { start = scalars.index(after: start) }
        while end > start {
            let before = scalars.index(before: end)
            guard isSpace(scalars[before]) else { break }
            end = before
        }
        return String(scalars[start..<end])
    }

    /// 웹 `trimEnd`
    static func trimEnd(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let last = scalars.last, isSpace(last) else { return s }
        var end = scalars.endIndex
        while end > scalars.startIndex {
            let before = scalars.index(before: end)
            guard isSpace(scalars[before]) else { break }
            end = before
        }
        return String(scalars[scalars.startIndex..<end])
    }

    /// 앞뒤에서 chars의 글자를 걷어낸다 (웹 trimCharacters)
    static func trimCharacters(_ s: String, _ chars: Set<Unicode.Scalar>) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.first, let last = scalars.last else { return s }
        if !chars.contains(first), !chars.contains(last) { return s }
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end, chars.contains(scalars[start]) { start = scalars.index(after: start) }
        while end > start {
            let before = scalars.index(before: end)
            guard chars.contains(scalars[before]) else { break }
            end = before
        }
        return String(scalars[start..<end])
    }

    /// 글자 하나까지 같은 글인가 (웹 `===`) — Swift의 ==는 정준 동등 비교라 쓰지 않는다
    @inline(__always)
    static func same(_ a: String, _ b: String) -> Bool {
        a.utf8.count == b.utf8.count && a.utf8.elementsEqual(b.utf8)
    }

    /// 이웃한 두 바이트가 조건에 맞는 곳이 있는가 — "숫자 바로 뒤의 글자" 같은 필요조건을 싸게 본다
    @inline(__always)
    static func hasPair(_ s: String, first: (UInt8) -> Bool, second: (UInt8) -> Bool) -> Bool {
        var previous = false
        for byte in s.utf8 {
            if previous, second(byte) { return true }
            previous = first(byte)
        }
        return false
    }

    /// ASCII 숫자가 하나라도 있는가 — 수는 늘 ASCII 숫자로 읽으므로, 없으면 수를 찾는 정규식을 돌릴 것도 없다
    @inline(__always)
    static func hasDigit(_ s: String) -> Bool {
        for byte in s.utf8 where byte &- 0x30 < 10 { return true }
        return false
    }

    /// 첫 ASCII 숫자의 자리(UTF-16) — 웹 `search(/[0-9]/u)`. 없으면 -1
    static func firstDigit(_ s: String) -> Int {
        var i = 0
        for unit in s.utf16 {
            if unit &- 0x30 < 10 { return i }
            i += 1
        }
        return -1
    }

    /// 글자(scalar)가 들어 있는가 — 웹 `includes('+')` 같은 한 글자 찾기
    static func hasScalar(_ s: String, _ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII {
            let target = UInt8(scalar.value)
            for byte in s.utf8 where byte == target { return true }
            return false
        }
        // UTF-8로 적은 글자를 바이트로 찾는다 (잘 만들어진 UTF-8에서는 글자 경계에서만 맞는다)
        var needle: [UInt8] = []
        UTF8.encode(scalar) { needle.append($0) }
        var hay = s
        return hay.withUTF8 { h in
            guard let base = h.baseAddress, needle.count <= h.count else { return false }
            return memmem(base, h.count, needle, needle.count) != nil
        }
    }

    /// 한 글자(scalar)로 나눈다 — 웹 `split('|')` (빈 조각도 남긴다)
    static func split(_ s: String, by separator: Unicode.Scalar) -> [String] {
        let scalars = s.unicodeScalars
        var parts: [String] = []
        var start = scalars.startIndex
        var i = start
        while i < scalars.endIndex {
            let next = scalars.index(after: i)
            if scalars[i] == separator {
                parts.append(String(scalars[start..<i]))
                start = next
            }
            i = next
        }
        if parts.isEmpty { return [s] }
        parts.append(String(scalars[start...]))
        return parts
    }

    /// 소문자로 바꿔 둔 낱말 표 — `contains`가 바이트로 찾는다
    struct Keywords: Sendable {
        let words: [[UInt8]]

        init(_ words: [String]) {
            self.words = words.map { Array($0.lowercased().utf8) }
        }
    }

    /// 웹 `toLowerCase` — 로캘과 무관하다 (localized 비교는 기기 지역이 터키어면 'I'를 'ı'로 접어 "Instant"·"MILK"를 놓친다)
    static func lowered(_ line: String) -> String {
        let lower = fastLowered(line)
        #if PARSER_CHECKS
        if !same(lower, line.lowercased()) { ParserChecks.record("lowered: \"\(line)\"") }
        #endif
        return lower
    }

    private static func fastLowered(_ line: String) -> String {
        // 대문자가 없는 글(한글·소문자·숫자·기호뿐)은 그대로이고, 대문자가 ASCII·라틴-1(À–Þ)뿐이면 그 바이트만 바꾼다 —
        // 그 밖의 글자(대소문자가 있을 수 있는 다른 문자)가 있을 때만 일반 변환을 쓴다
        var upper = false
        for scalar in line.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, 0xC0...0xD6, 0xD8...0xDE:
                upper = true
            case 0x00...0x7F, 0xA0...0xBF, 0xD7, 0xDF...0xFF, 0x1100...0x11FF, 0x2000...0x206F, 0x3000...0x9FFF,
                0xAC00...0xD7FF, 0xFE00...0xFE0F, 0x1F000...0x1FAFF:
                continue
            default:
                return line.lowercased()
            }
        }
        if !upper { return line }
        var bytes = Array(line.utf8)
        var previous: UInt8 = 0
        for i in bytes.indices {
            let byte = bytes[i]
            if byte >= 0x41, byte <= 0x5A {
                bytes[i] = byte + 0x20
            } else if previous == 0xC3, byte >= 0x80, byte <= 0x9E, byte != 0x97 {
                // À(C3 80)…Þ(C3 9E) → à(C3 A0)…þ(C3 BE) — ×(C3 97)는 글자가 아니다
                bytes[i] = byte + 0x20
            }
            previous = byte
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// 소문자로 바꾼 글(lower)에 낱말이 하나라도 들어 있는가 (웹 `lower.includes(k)`)
    static func has(_ lower: String, _ keywords: Keywords) -> Bool {
        var hay = lower
        return hay.withUTF8 { h in
            guard let base = h.baseAddress, h.count > 0 else { return false }
            for word in keywords.words {
                let found = word.withUnsafeBufferPointer { n in
                    n.count <= h.count && memmem(base, h.count, n.baseAddress, n.count) != nil
                }
                if found { return true }
            }
            return false
        }
    }

    /// 대소문자 무시하고 낱말이 하나라도 들어 있는가 (웹 contains — toLowerCase 뒤 includes)
    static func contains(_ line: String, _ keywords: Keywords) -> Bool {
        has(lowered(line), keywords)
    }

    /// 글자 그대로의 낱말이 들어 있는가 (웹 `includes`) — 정규식을 돌리기 전에 꼭 있어야 하는 글자를 싸게 확인할 때도 쓴다
    static func includes(_ line: String, _ word: String) -> Bool {
        var hay = line
        var needle = word
        return hay.withUTF8 { h in
            needle.withUTF8 { n in
                guard let base = h.baseAddress, n.count <= h.count else { return n.count == 0 }
                return memmem(base, h.count, n.baseAddress, n.count) != nil
            }
        }
    }

    /// 싼 필요조건(hint)이 거짓이면 계산을 건너뛰고 fallback을 돌려준다 — hint가 거짓일 때 계산 결과가 늘 fallback과 같은
    /// 곳에만 쓴다(정규식이 맞으려면 꼭 있어야 하는 글자가 없을 때 등). 검증 빌드(PARSER_CHECKS)는 늘 계산해 견준다
    @inline(__always)
    static func quick<T: Equatable>(_ hint: Bool, _ fallback: T, line: UInt = #line, _ compute: () -> T) -> T {
        #if PARSER_CHECKS
        ParserChecks.countHint()
        let value = compute()
        if !hint, value != fallback { ParserChecks.record("hint at line \(line): \(value) != \(fallback)") }
        return value
        #else
        return hint ? compute() : fallback
        #endif
    }

    /// 매치를 찾는 계산의 quick — hint가 거짓이면 매치가 없어야 한다
    @inline(__always)
    static func quickMatch(_ hint: Bool, line: UInt = #line, _ compute: () -> RxMatch?) -> RxMatch? {
        #if PARSER_CHECKS
        ParserChecks.countHint()
        let value = compute()
        if !hint, let value { ParserChecks.record("hint at line \(line): matched \"\(value.text)\" in \"\(value.source)\"") }
        return value
        #else
        return hint ? compute() : nil
        #endif
    }

    /// 대소문자를 가리지 않는 정규식이 맞으려면 꼭 있어야 하는 낱말 조각(hints 가운데 하나)이 있는가 — 정규식보다 싸게 먼저 본다.
    /// ICU는 'ſ'(U+017F)도 s로 읽는데 소문자 변환은 그 글자를 그대로 두므로, 그 글자가 든 줄은 늘 정규식을 돌린다
    static func mayContain(_ line: String, _ hints: Keywords) -> Bool {
        includes(line, "ſ") || contains(line, hints)
    }

    /// 낱말 힌트를 여러 번 볼 줄 — 소문자로 바꾼 글과 'ſ'가 있는지를 한 번만 계산한다
    struct Hinted {
        let line: String
        let lower: String
        let odd: Bool

        init(_ line: String) {
            self.line = line
            lower = RecipeTextParser.lowered(line)
            odd = RecipeTextParser.includes(line, "ſ")
        }

        /// mayContain과 같다
        func may(_ hints: Keywords) -> Bool { odd || RecipeTextParser.has(lower, hints) }
    }

    /// 대소문자를 가리지 않는 정규식(hint 낱말이 꼭 있어야 맞는다)을 돌린다 — 웹 `RE.test(line)`
    static func test(_ line: String, _ pattern: String, _ hints: Keywords, line source: UInt = #line) -> Bool {
        quick(mayContain(line, hints), false, line: source) { line.rxTest(pattern) }
    }

    /// 로마자로 시작하는가 — 줄 머리(^)에서 로마자 낱말을 찾는 대소문자 무시 정규식의 필요조건
    /// (ICU는 'ſ'·'K'(켈빈 기호)도 s·k로 읽는다)
    static func startsWithLatin(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first else { return false }
        switch first.value {
        case 0x41...0x5A, 0x61...0x7A, 0x017F, 0x212A: return true
        default: return false
        }
    }

    /// 글자·숫자가 하나라도 있는가 (웹 `/[\p{L}\p{N}]/u.test`) — 로마자·숫자·한글은 정규식 없이 안다
    static func hasLetterOrDigit(_ s: String) -> Bool {
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xAC00...0xD7A3: return true
            default: continue
            }
        }
        return s.rxTest(#"[\p{L}\p{N}]"#)
    }

    /// 글자(\p{L})가 하나라도 있는가 (웹 `/\p{L}/u.test`) — 로마자·한글은 정규식 없이 안다
    static func hasLetter(_ s: String) -> Bool {
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xAC00...0xD7A3: return true
            default: continue
            }
        }
        return s.rxTest(#"\p{L}"#)
    }

    /// 글자 낱말 수 (웹 `(s.match(/\p{L}+/gu) ?? []).length`)
    static func letterWords(_ s: String) -> Int {
        s.rxCount(#"\p{L}+"#)
    }

    /// 글 → 계산 결과를 잠깐 기억해 두는 작은 표 — 같은 줄과 그 조각을 여러 판정이 되풀이해 읽는다. 값은 글만으로 정해지는
    /// 순수 함수의 결과여야 한다. 칸마다 마지막 글 하나만 남긴다 (크기가 늘지 않는다)
    final class Memo<Value: Sendable>: Sendable {
        private struct Entry: Sendable {
            var hash: UInt64
            var key: String
            var value: Value
        }

        private let mask: Int
        private let slots: OSAllocatedUnfairLock<[Entry?]>

        /// size는 2의 거듭제곱
        init(size: Int) {
            mask = size - 1
            slots = OSAllocatedUnfairLock(initialState: [Entry?](repeating: nil, count: size))
        }

        func value(for key: String, _ compute: (String) -> Value) -> Value {
            // FNV-1a — String의 Hashable은 유니코드 정규화를 거쳐 느리다
            var fnv: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in key.utf8 { fnv = (fnv ^ UInt64(byte)) &* 0x100_0000_01b3 }
            let hash = fnv
            let index = Int(truncatingIfNeeded: hash) & mask
            let hit = slots.withLock { entries -> Value? in
                guard let entry = entries[index], entry.hash == hash, RecipeTextParser.same(entry.key, key) else {
                    return nil
                }
                return entry.value
            }
            if let hit { return hit }
            let value = compute(key)
            slots.withLock { $0[index] = Entry(hash: hash, key: key, value: value) }
            return value
        }
    }

    // MARK: 토큰

    /// percent: %, mass: 무게 단위(g로 환산), measure: 컵·스푼·개수(그램이 아님), bare: 단위 없음
    enum NumberKind: Sendable { case percent, mass, measure, bare }

    struct NumberToken: Sendable, Equatable {
        var value: Double
        var kind: NumberKind
        /// oz·lb로 적힌 무게
        var imperial: Bool
        /// 리터로 적힌 양 (그램으로 읽었든 아니든)
        var litre: Bool
        /// 조사가 붙은 무게 단위로 적힌 양 ("100g을") — 단위 없는 수(bare)로 치지만 같은 줄의 맨 수보다 먼저다
        var written = false
    }

    /// 단위별 분류·g 환산 계수 — 표에 없는 단위(컵·스푼·개수)는 measure
    static let units: [String: (kind: NumberKind, factor: Double)] = [
        "%": (.percent, 1), "percent": (.percent, 1), "퍼센트": (.percent, 1),
        "kg": (.mass, 1000), "㎏": (.mass, 1000), "키로": (.mass, 1000), "킬로": (.mass, 1000),
        "mg": (.mass, 0.001), "㎎": (.mass, 0.001),
        "g": (.mass, 1), "gr": (.mass, 1), "gram": (.mass, 1), "grams": (.mass, 1),
        "gramme": (.mass, 1), "grammes": (.mass, 1), "그램": (.mass, 1),
        "ml": (.mass, 1), "cc": (.mass, 1), "cl": (.mass, 10), "dl": (.mass, 100),
        "l": (.mass, 1000), "ℓ": (.mass, 1000), "리터": (.mass, 1000),
        "liter": (.mass, 1000), "liters": (.mass, 1000), "litre": (.mass, 1000), "litres": (.mass, 1000),
        "oz": (.mass, 28.349523125), "ounce": (.mass, 28.349523125), "ounces": (.mass, 28.349523125),
        "lb": (.mass, 453.59237), "lbs": (.mass, 453.59237),
        "pound": (.mass, 453.59237), "pounds": (.mass, 453.59237),
    ]

    static let kgUnits: Set<String> = ["kg", "㎏", "키로", "킬로"]
    /// 미터법 무게가 함께 적혀 있으면 버리는 단위 — "500g / 17.6 oz", "1 lb 2 oz (510g)"
    static let imperialUnits: Set<String> = ["oz", "ounce", "ounces", "lb", "lbs", "pound", "pounds"]
    static let lbUnits: Set<String> = ["lb", "lbs", "pound", "pounds"]
    static let ozUnits: Set<String> = ["oz", "ounce", "ounces"]
    static let litreUnits: Set<String> = ["l", "ℓ", "리터", "liter", "liters", "litre", "litres"]
    /// 액량 온스(US)의 ml
    static let fluidOunce = 29.5735
    /// 리터 단위가 있을 수 있는 글인가 (싸게 먼저 걸러 본다)
    /// (원래 패턴(from)과 같은 뜻으로 고쳐 쓴 것 — 수 뒤의 공백을 되돌려 주지 않는다: 단위는 공백으로 시작하지 않는다. 공백이 길게 이어진
    /// 줄에서 공백마다 단위를 다시 견주지 않게 한다. parenMass·writtenMass·basisMark도 같다)
    static let litreHint = RegexCache.rewritten(#"(?i)[0-9][ \t]*+(?:l|ℓ|리터)"#, from: #"(?i)[0-9][ \t]*(?:l|ℓ|리터)"#)
    /// 물·우유 말고 리터로 적는 액체
    static let litreLiquid =
        #"(?i)(?<![\p{L}\p{N}])(?:beer|bière|cream|crème|juice|jus|oil|huile|cider|cidre|whey|kefir|wine|vin)(?![\p{L}\p{N}])|맥주|크림|주스|오일|기름|유청"#

    /// 리터가 양인 줄인가 — 물·우유 같은 액체 재료 줄에서만 그램으로 읽는다. 용기·오븐의 크기("5 qt (4.7 L) Dutch oven",
    /// "2L 용기에 넣어", "20L 오븐")와 굽기 단계의 스팀 물("스팀: 끓는 물 1L")은 양이 아니다. 재료 줄은 양이 이름의 앞이나 뒤에
    /// 온다 — 양의 앞뒤에 모두 글이 있으면("Pour 1 l of boiling water into the tray", "Soak the cloth in 1 l water", "손에 묻힐 물
    /// 1L 준비") 문장이다
    static func litreIsAmount(_ line: String) -> Bool {
        if !(matchesWater(line) || matchesMilk(line) || line.rxTest(litreLiquid)) { return false }
        if hasBakeLead(stripLeadingSymbols(line)) { return false }
        let shape = amountShape(line)
        return !(shape.before && shape.after)
    }

    /// 그램 단위 — 천 단위를 공백으로 띄운 수("1 000 g") 뒤에서 본다
    static let gramUnits = #"kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml"#
    /// 무게·부피 단위 (units 표에서 g로 환산) — mg는 영양 정보·첨가제의 단위다 ("240mg sodium"의 240은 그램이 아니다)
    static let massUnits = #"\#(gramUnits)|mg|㎎|cc|cl|dl|l|ℓ|리터|lit(?:er|re)s?|oz|ounces?|lbs?|pounds?"#
    /// 그램이 아닌 단위 — 컵·쿼트·스푼("2T", "5 qt", "1 c. à s.", "cuillères à soupe"), 낱개("2 eggs", "1 sachet", "한 꼬집"),
    /// 빵을 세는 말("12 rolls", "4장"), 열량
    static let measureUnits =
        #"cups?|fl\.?[ \t]?oz|fluid[ \t]+ounces?|pints?|c\.?[ \t]?à[ \t]?[sc]\.?|c\.|컵|qts?|quarts?|tsp|ts|tbsp|tbs|t|teaspoons?|tablespoons?|큰술|작은술|티스푼|스푼|숟가락|숟갈|cuill[èe]res?|개분?|조각|알|쪽|줌|꼬집|봉지?|장|덩어리|덩이|인분|판|배합|loaf|loaves|servings?|large|medium|small|(?:whole[ \t]+)?eggs?|[œo]e?ufs?|jaunes?|yolks?|sachets?|packets?|pincées?|pinch(?:es)?|branches?|gousses?|cloves?|sprigs?|sticks?|cubes?|tranches?|slices?|rolls?|buns?|bagels?|baguettes?|pizzas?|balls?|boules?|pieces?|pains?|pâtons?|pièces?|heads?|kcal|calories?"#
    /// % 를 글자로 쓴 표기 — "40 Percent Rye", "수분율 75퍼센트"
    static let pctWords = #"percent|퍼센트"#

    /// 줄 단위 숫자 토큰 정규식.
    /// 1: 분수("1/2", "3 3/4", "1과 1/2") — 두 자리까지만, "350/370g" 같은 범위·두 배합 표기는 분수가 아니다
    /// 2: 수 — 천 단위 구분은 쉼표·NBSP류 공백, 일반 공백은 무게 단위가 뒤따르고 앞자리가 한 자리일 때만
    ///    ("1 000 g" — "type 65 500 g"·"Farine 100 500 g"의 앞 수는 별개). 쉼표 뒤가 세 자리로 끝나지 않으면
    ///    ("0,0185 kg") 천 단위가 아니라 소수 쉼표다. 한글 이름에 붙여 쓴 한 자리 수("물1 350g")는 번호다 — 공백 뒤가 0으로 시작하면
    ///    ("강력분1 000g") 천 단위다
    /// 3: 단위 — 단어 중간("gâteau")은 단위가 아니다
    /// 4: 한글 조사가 붙은 무게 단위("1kg에", "500g을") — 문장 속의 양이라 단위 없는 수로 치되(bare) 값은 단위대로 환산한다
    static let numberPattern =
        #"(?i)(?:^|[^A-Za-z0-9])(?:((?:[0-9]+(?:[ \t]+|과[ \t]*))?[0-9]{1,2}/[0-9]{1,2}(?![0-9]))|((?:(?<![가-힣])|(?=[1-9][ \u00A0\u202F\u2009]0))[1-9](?:[ \u00A0\u202F\u2009][0-9]{3})+(?=[ \t\u00A0\u202F\u2009]*(?:\#(gramUnits))(?![\p{L}\p{M}\p{N}_]))|[0-9]{1,3}(?:[\u00A0\u202F\u2009][0-9]{3})+|[0-9]+(?:,[0-9]{3})*(?![0-9])(?:[.,][0-9]+)?))(?:[ \t\u00A0\u202F\u2009]*(?:(%|(?:\#(pctWords)|\#(massUnits)|\#(measureUnits))(?![\p{L}\p{M}\p{N}_]))|(\#(massUnits))(?=[가-힣])))?"#

    /// 줄 단위 숫자 토큰.
    /// "T65"처럼 영문자에 붙은 숫자는 양이 아니므로 제외 — 경계 문자를 함께 매칭한다.
    /// 단위: % 는 수분율, kg류·oz·lb 는 g로 환산, 컵·스푼·개수·배합("1배합")은 그램이 아니다.
    /// 리터는 액체 재료 줄에서만 g로 환산한다 (litreIsAmount)
    static func numberTokens(in line: String) -> [NumberToken] {
        guard hasDigit(line) else { return [] }
        return tokenMemo.value(for: line, scanNumbers)
    }

    /// 같은 조각의 숫자 토큰을 다시 뽑지 않게 기억해 둔다 (조각 하나를 여러 판정이 거듭 묻는다) — 웹의 tokenCache. 결과는 글만으로
    /// 정해지므로 글 사이에 비우지 않아도 같다
    static let tokenMemo = Memo<[NumberToken]>(size: 1024)

    private static func scanNumbers(_ line: String) -> [NumberToken] {
        var tokens: [NumberToken] = []
        // "1 lb 2 oz"는 한 수량 — lb 바로 뒤(공백 하나)의 oz는 앞 토큰에 더한다
        var lbEnd = -1
        var litres: Bool?
        for match in line.rxAll(numberPattern) {
            let unit = (match.group(3) ?? match.group(4))?.lowercased()
            var v: Double
            if let fraction = match.group(1) {
                guard let f = fraction.rxFirst(#"^(?:([0-9]+)(?:[ \t]+|과[ \t]*))?([0-9]+)/([0-9]+)$"#),
                    let n = f.group(2).flatMap(Double.init), let d = f.group(3).flatMap(Double.init), d != 0
                else { continue }
                v = (f.group(1).flatMap(Double.init) ?? 0) + n / d
            } else if let number = match.group(2) {
                var raw = String(
                    String.UnicodeScalarView(
                        number.unicodeScalars.filter {
                            $0 != " " && $0 != "\u{00A0}" && $0 != "\u{202F}" && $0 != "\u{2009}"
                        }))
                if hasScalar(raw, ",") {
                    if unit.map({ kgUnits.contains($0) }) == true, raw.rxTest(#"^[0-9]{1,3},[0-9]{3}$"#) {
                        // 프랑스식 소수 쉼표 — "0,700 kg"·"1,000 kg"은 1000배가 아니다.
                        // 단위 없는 "0,700"은 kg 열 표("1,000 / 0,700")와 같은 배율이 되도록 천 단위로 둔다
                        raw = raw.replacingOccurrences(of: ",", with: ".", options: .literal)
                    } else {
                        // 천 단위 쉼표 제거 (쉼표 뒤 3자리), 남은 쉼표는 소수점으로
                        raw = raw.rxReplacingOccurrences(of: #",(?=[0-9]{3}([^0-9]|$))"#, with: "")
                            .replacingOccurrences(of: ",", with: ".", options: .literal)
                    }
                }
                guard let parsed = Double(raw) else { continue }
                v = parsed
            } else {
                continue
            }
            var kind: NumberKind
            let factor: Double
            // 액량 온스("12 fl oz water", "14 fluid ounces")는 리터처럼 액체 재료 줄에서만 양이다 (29.57 ml)
            let fluid = unit.map { $0.unicodeScalars.starts(with: "fl".unicodeScalars) } ?? false
            if let unit {
                if litreUnits.contains(unit) || fluid {
                    if litres == nil { litres = litreIsAmount(line) }
                }
                if litreUnits.contains(unit) || fluid, litres == false {
                    (kind, factor) = (.measure, 1)
                } else if fluid {
                    (kind, factor) = (.mass, fluidOunce)
                } else {
                    (kind, factor) = units[unit] ?? (.measure, 1)
                }
            } else {
                (kind, factor) = (.bare, 1)
            }
            // 조사가 붙은 단위는 값만 환산한다 ("밀가루 1kg에" → 1000) — 리터는 액체 재료 줄이 아니면 양이 아니다
            let particle = !match.has(3) && match.has(4)
            if particle, kind == .mass { kind = .bare }
            v *= factor
            guard v.isFinite else { continue }
            if let unit, ozUnits.contains(unit), match.index == lbEnd,
                match.text.unicodeScalars.first.map(isSpace) == true
            {
                tokens[tokens.count - 1].value += v
                lbEnd = -1
                continue
            }
            tokens.append(
                NumberToken(
                    value: v, kind: kind, imperial: unit.map { imperialUnits.contains($0) || fluid } ?? false,
                    litre: unit.map { litreUnits.contains($0) } ?? false, written: particle && kind == .bare))
            lbEnd = unit.map { lbUnits.contains($0) } == true ? match.end : -1
        }
        return tokens
    }

    /// 짝이 맞는 가장 바깥 괄호의 (여는 자리, 닫는 자리) — UTF-16 자리. 짝 없는 ')'(":)", "1) … 2) …")나 '('는 괄호가 아니다.
    /// 괄호 속 메모 끝의 ":("("Water 350g (I only had 340g :( )")가 닫는 괄호를 가져가지 않게 한다
    static func parenSpans(_ line: String) -> [(Int, Int)] {
        guard hasScalar(line, ")") else { return [] }
        var open: [Int] = []
        var pairs: [(Int, Int)] = []
        let units = Array(line.utf16)
        for (i, unit) in units.enumerated() {
            if unit == 0x28 {
                // 이모티콘의 입(":(", ";-(" — 뒤가 글자·숫자가 아닐 때)은 괄호를 열지 않는다
                if !(isMouth(units, i) && !letterOrNumberAt(units, i + 1)) { open.append(i) }
            } else if unit == 0x29, let a = open.popLast() {
                pairs.append((a, i))
            }
        }
        if pairs.isEmpty { return [] }
        // 여는 자리 순으로 훑어 다른 짝 안에 든 짝을 뺀다
        pairs.sort { $0.0 < $1.0 }
        var spans: [(Int, Int)] = []
        var end = -1
        for pair in pairs {
            if pair.0 < end { continue }
            spans.append(pair)
            end = pair.1
        }
        return spans
    }

    /// i 앞의 두 글자가 이모티콘의 눈(':'·';'·'=', 뒤에 코 '-')으로 끝나는가 — 웹 `/[:;=]-?$/u.test(line.slice(i - 2, i))`
    static func isMouth(_ units: [UInt16], _ i: Int) -> Bool {
        func eye(_ k: Int) -> Bool { k >= 0 && (units[k] == 0x3A || units[k] == 0x3B || units[k] == 0x3D) }
        guard i >= 1 else { return false }
        return eye(i - 1) || (units[i - 1] == 0x2D && i >= 2 && eye(i - 2))
    }

    /// at(UTF-16 자리)에서 시작하는 글자가 글자·숫자인가 — 웹 `/^[\p{L}\p{N}]/u.test(line.slice(at, at + 2))`
    static func letterOrNumberAt(_ units: [UInt16], _ at: Int) -> Bool {
        guard at < units.count else { return false }
        let end = Swift.min(at + 2, units.count)
        return String(decoding: units[at..<end], as: UTF16.self).rxTest(#"^[\p{L}\p{N}]"#)
    }

    /// 괄호 밖의 글 — 짝이 맞는 괄호는 (겹친 괄호까지 통째로) 공백 하나로 바꾼다
    static func outsideParens(_ line: String) -> String {
        let spans = parenSpans(line)
        if spans.isEmpty { return line }
        var out = ""
        var from = 0
        for (a, b) in spans {
            out += line.utf16Slice(from, a)
            out += " "
            from = b + 1
        }
        return out + line.utf16Slice(from)
    }

    /// 짝이 맞는 가장 바깥 괄호마다 rewrite가 돌려준 글로 바꾼다 (nil이면 그대로 둔다) — 괄호 하나씩만 보므로 여는 괄호가
    /// 길게 이어진 줄에서도 글 길이만큼만 걸린다
    static func dropParens(_ line: String, _ rewrite: (String) -> String?) -> String {
        let spans = parenSpans(line)
        if spans.isEmpty { return line }
        var out = ""
        var from = 0
        for (a, b) in spans {
            guard let next = rewrite(line.utf16Slice(a + 1, b)) else { continue }
            out += line.utf16Slice(from, a)
            out += next
            from = b + 1
        }
        return from == 0 ? line : out + line.utf16Slice(from)
    }

    /// 줄의 그램 수량 — 괄호 밖 무게 단위 → 전체 무게 단위 → 괄호 밖 단위 없는 수 → 전체 단위 없는 수 순.
    /// 괄호 안 부연("500g (강력 400 + 통밀 100)")이 그램을 가리지 않고,
    /// "1 1/2 cups (340g)"에서는 컵 수가 아니라 괄호 안 340g을 쓴다.
    /// 같은 그룹에 수가 2개 이상이고 '+'·plus가 있으면 합산("물 100g + 50g", "700g water plus 50g"), 아니면 마지막 값 —
    /// 무게가 괄호 속에만 있으면 첫 값이다: 괄호 속에서는 양을 먼저 적고 메모가 따른다 ("Water (350g; hold back 25g until …)",
    /// "Sugar (50g, 25g per half)", "Yeast (3g instant, or 9g fresh)", "Water (350g) (reserve 25g)"). 무게가 적힌 괄호 사이에 이름이
    /// 또 나오면("Flour: 100% (1000g) – 80% bread flour (800g)") 저마다 제 이름 뒤의 양이라 마지막 값이다
    static func pickGrams(_ line: String) -> Double? {
        guard hasDigit(line) else { return nil }
        let outer = outsideParens(line)
        var allTokens = numberTokens(in: line)
        var outerTokens = same(outer, line) ? allTokens : numberTokens(in: outer)
        // 미터법 무게가 함께 적혀 있으면 oz·lb 환산값 대신 적힌 g을 쓴다
        if allTokens.contains(where: { $0.kind == .mass && !$0.imperial }) {
            outerTokens.removeAll { $0.imperial }
            allTokens.removeAll { $0.imperial }
        }
        let groups: [(tokens: [NumberToken], source: String)] = [
            (outerTokens.filter { $0.kind == .mass }, outer),
            (allTokens.filter { $0.kind == .mass }, line),
            // 조사가 붙은 단위의 양이 맨 수보다 먼저다 — "버터 100g을 4등분"
            (outerTokens.filter { $0.written }, outer),
            (outerTokens.filter { $0.kind == .bare }, outer),
            (allTokens.filter { $0.kind == .bare }, line),
        ]
        for (group, (tokens, source)) in groups.enumerated() where !tokens.isEmpty {
            if tokens.count >= 2, hasScalar(source, "+") || containsWord(source, "plus", hint: hintPlus) {
                return tokens.reduce(0) { $0 + $1.value }
            }
            return tokens[group == 1 && !namedBetweenParens(line) ? 0 : tokens.count - 1].value
        }
        return nil
    }

    /// 무게가 적힌 첫 괄호와 마지막 괄호 사이(다른 괄호의 속은 빼고)에 글자가 있는가 — 뒤의 괄호가 다른 이름의 양이다
    static func namedBetweenParens(_ line: String) -> Bool {
        let spans = parenSpans(line)
        let mass = spans.filter { a, b in numberTokens(in: line.utf16Slice(a + 1, b)).contains { $0.kind == .mass } }
        guard mass.count >= 2, let firstMass = mass.first, let lastMass = mass.last else { return false }
        let (from, to) = (firstMass.1, lastMass.0)
        var at = from + 1
        for (a, b) in spans {
            if a <= from || a > to { continue }
            if hasLetter(line.utf16Slice(at, a)) { return true }
            at = b + 1
        }
        return false
    }

    static func hasAmount(_ tokens: [NumberToken]) -> Bool {
        tokens.contains { $0.kind == .mass || $0.kind == .bare }
    }

    /// 단어 경계 매칭 — \b 대신 웹과 같은 유니코드 lookaround로 (ICU의 \b는 OS 버전마다 다르게 읽힌다).
    /// (예: "lait fermenté"의 ferment는 단어 경계가 아니다)
    /// hint: 그 낱말이 있으려면 꼭 있어야 하는 조각 (소문자) — 없으면 정규식을 돌리지 않는다
    static func containsWord(_ line: String, _ word: String, hint: Keywords) -> Bool {
        quick(mayContain(line, hint), false) { wordTest(line, word) }
    }

    static func containsWord(_ line: Hinted, _ word: String, hint: Keywords) -> Bool {
        quick(line.may(hint), false) { wordTest(line.line, word) }
    }

    private static func wordTest(_ line: String, _ word: String) -> Bool {
        guard let re = RegexCache.word(word) else { return false }
        return line.rxTest(re)
    }

    static let hintPlus = Keywords(["plus"])
    static let hintDiscard = Keywords(["discard"])
    static let hintDur = Keywords(["dur"])
    static let hintEau = Keywords(["eau"])
    static let hintSalt = Keywords(["salt"])
    static let hintSel = Keywords(["sel"])
    static let hintIDY = Keywords(["idy"])
    static let hintSteps = Keywords(["steps"])
    static let hintHowTo = Keywords(["how to"])
    static let hintProcedure = Keywords(["procedure"])

    static let notFlourKeywords = Keywords([
        "코코아", "카카오", "시나몬", "계피", "말차", "녹차", "커피", "치즈가루", "마늘가루", "양파가루", "파슬리가루", "고춧가루",
        "카레가루",
    ])
    static let flourKeywords = Keywords([
        "밀가루", "가루", "강력", "중력", "박력", "호밀", "통밀", "스펠트", "세몰리나", "듀럼",
        "트레디션", "flour", "farine", "rye", "wheat", "spelt", "semolina", "durum",
        "tradition", "grau", "메밀", "옥수수가루", "semola", "manitoba", "caputo", "einkorn", "emmer", "kamut", "카무트",
    ])

    static let flourAbbreviationHints = Keywords(["bf", "ww", "ap"])
    static let bareFlour = #"(?i)wholemeal|whole[ \t-]?grain|strong[ \t]+white|seigle|épeautre"#
    static let bareFlourHints = Keywords(["whole", "strong", "seigle", "épeautre"])
    static let bareFlourName =
        #"(?i)^(?:(?:de|of)[ \t]+|d['’])?(?:wholemeal|whole[ \t-]?grain|strong[ \t]+white|seigle|(?:(?:petit|grand)[ \t]+)?épeautre)$"#

    static let kamutGrain = #"(?:삶은|불린|찐|볶은|익힌)[ \t]*카무트|카무트[ \t]*(?:쌀|플레이크|알곡|통곡|알갱이)"#
    static let tipoFlour = #"(?i)(?<![\p{L}\p{N}])tipo[ \t]?0{1,2}(?![\p{L}\p{N}])"#
    static let tipoHints = Keywords(["tipo"])
    /// 알곡·플레이크로 적은 곡물 — 반죽에 섞는 부재료다 ("Cooked kamut berries 100g", "Rye berries 100g (soaked)", "spelt flakes")
    static let grainKernels =
        #"(?i)(?<![\p{L}\p{N}])(?:kamut|khorasan|spelt|rye|wheat|einkorn|emmer)[ \t]+(?:berries|kernels|flakes|groats)(?![\p{L}\p{N}])"#
    static let grainKernelHints = Keywords(["berries", "kernels", "flakes", "groats"])
    /// 빻아 쓴다는 말 — 그 알곡은 밀가루다 ("500g wheat kernels, milled", "fresh-milled wheat berries", "Rye flakes flour")
    static let grainMilled = #"(?i)(?<![\p{L}\p{N}])(?:milled|ground|flour|moulu(?:e?s)?)(?![\p{L}\p{N}])"#

    static func matchesFlour(_ line: String) -> Bool {
        let lower = lowered(line)
        // "코코아가루"·"시나몬가루"는 가루지만 밀가루가 아니다
        if has(lower, notFlourKeywords) { return false }
        // 익히거나 불린 카무트 알곡·플레이크는 반죽에 섞는 부재료다 ("삶은 카무트 80g", "카무트 플레이크 40g")
        // (영어도 같다 — 빻아 쓴다고 적은 알곡만 밀가루다)
        if quick(includes(line, "카무트"), false, { line.rxTest(kamutGrain) }) { return false }
        if quick(has(lower, grainKernelHints), false, { line.rxTest(grainKernels) }), !line.rxTest(grainMilled) { return false }
        // T45/T65/T110 … — "밀T65"처럼 문자가 붙으면 매칭하지 않는다
        if quick(hasDigit(line), false, { line.rxTest(#"(?i)(?<![\p{L}\p{M}\p{N}_])t[0-9]{2,3}(?![\p{L}\p{M}\p{N}_])"#) }) {
            return true
        }
        // 등급만 적은 밀가루 — "tipo 00", "tipo 0"
        if quick(has(lower, tipoHints), false, { line.rxTest(tipoFlour) }) { return true }
        return has(lower, flourKeywords)
            // 우리밀·백밀·금강밀 (오트밀은 귀리), 약칭 BF·WW·AP
            || quick(includes(line, "밀"), false) { line.rxTest(#"(?<!오트)(?<=[가-힣])밀(?![가-힣])"#) }
            || quick(has(lower, flourAbbreviationHints), false) {
                line.rxTest(#"(?i)(?<![\p{L}\p{M}\p{N}_])(?:BF|WW|AP|APF)(?![\p{L}\p{M}\p{N}_])"#)
            }
            // 'flour'·'farine' 없이 쓴 밀가루 이름 — 그 낱말이 재료 이름의 전부일 때만 ("Wholemeal 75g", "50 g de seigle",
            // "600g strong white"; "whole grain mustard"·"flocons d'épeautre"는 아니다)
            || (test(line, bareFlour, bareFlourHints)
                && ingredientName(from: outsideParens(line)).rxTest(bareFlourName))
    }

    static let poolishWords = ["풀리시", "풀리쉬", "폴리쉬", "폴리시", "poolish"]
    static let poolishKeywords = Keywords(poolishWords)

    static let levainKeywords = Keywords(
        ["르방", "levain", "스타터", "starter", "발효종", "사전반죽", "biga"] + poolishWords + [
            "사워종", "lievito madre", "pasta madre", "masa madre", "preferment", "천연효모", "wild yeast",
        ])

    static let bigaKeywords = Keywords(["biga"])

    /// 비가(biga) — '비가'는 흔한 낱말("비가 와서 …", "비가 3일째 …")이라 줄 머리(번호 "①" 뒤)에서 그 낱말이나 '비가 재료'·'비가
    /// 반죽' 뒤에 꾸밈 기호만 남거나("[비가]", "<비가>") 양(숫자 + 단위 또는 숫자만)·괄호·쌍점·'만들기'가 뒤따를 때만 발효종으로 본다
    /// ('비가종'과, 때를 앞세운 "전날 비가 만들기"도 같다).
    /// 꾸밈 기호의 꼴은 공백의 꼴과 따로 본다 — 둘을 잇대면 긴 공백에서 자리마다 줄 끝까지 다시 훑는다
    static func matchesBiga(_ line: String) -> Bool {
        contains(line, bigaKeywords)
            // 괄호로 묶은 머리글은 뒤에 때를 적어도 머리글이다 — "[비가] 전날 저녁, 16시간", "<비가> 전날 밤"
            || quick(includes(line, "비가"), false) { line.rxTest(#"^[ \t]*[\[<〈]?비가종?(?:[ \t]?(?:재료|반죽))?[\]>〉]"#) }
            || quick(includes(line, "비가"), false) {
                line.rxTest(
                    #"(?i)^[^\p{L}\p{N}]*(?:[①-⑳][^\p{L}\p{N}]*)?(?:(?:전날|하루[ \t]?전|미리)(?:[ \t]?(?:밤|저녁|아침))?[ \t]+)?비가종?(?:[ \t]?(?:재료|반죽))?(?=[^\p{L}\p{N}]*$|[ \t]*(?:[(:]|만들기|[0-9][0-9.,]*[ \t]*(?:%|kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml|oz|ounces?|lbs?|pounds?)?(?![\p{L}\p{N}])))"#
                )
            }
    }

    static let levainWord =
        #"(?i)(?<![\p{L}\p{M}\p{N}_])(?:ferment|leaven|inoculation|(?<!(?:kefir|yogh?urt)[ \t])culture|rye sour|sponge(?![ \t]+(?:cake|flour|fingers?|mix)))(?![\p{L}\p{M}\p{N}_])"#
    static let levainWordHints = Keywords(["ferment", "leaven", "inoculation", "culture", "rye sour", "sponge"])
    static let levainKo =
        #"르뱅(?!\s*쿠키)|사워(?![가-힣]|[ \t]*(?:크림|체리|밀크|소스))|(?:스[펀폰]지|중종)(?:반죽)?(?![가-힣])|사전[ \t]반죽|접종량"#
    static let levainKoHints = Keywords(["르뱅", "사워", "스펀지", "스폰지", "중종", "사전", "접종량"])
    static let sourdoughAmount = #"(?i)[0-9][ \t]*(?:%|kg|g)(?![\p{L}\p{N}])"#
    static let sourdoughHints = Keywords(["sourdough"])

    /// 르방(사전발효종) 줄·이름 — 스펀지·중종(붙여 쓴 '중종반죽'·'스펀지반죽', '사전 반죽' 포함. '중종법'은 아니다). '르뱅쿠키'는 과자 이름,
    /// 'leavening'은 팽창제, "사워 크림"·"사워 체리"·"sponge
    /// cake"는 다른 재료, "kefir culture"는 유제품 종균, 괄호 속의 discard("raisins (soaked, liquid discarded)", "(discard the
    /// liquid)")는 버린다는 말이라 제외. 접종량(inoculation)은 르방의 양을 가리키는 말이다
    public static func matchesLevain(_ line: String) -> Bool {
        levainMemo.value(for: line, readLevain)
    }

    static let levainMemo = Memo<Bool>(size: 1024)

    private static func readLevain(_ line: String) -> Bool {
        let hinted = Hinted(line)
        return has(hinted.lower, levainKeywords)
            || matchesBiga(line)
            || quick(hinted.may(levainWordHints), false) { line.rxTest(levainWord) }
            || quick(hinted.may(hintDiscard), false) { containsWord(outsideParens(line), "discards?", hint: hintDiscard) }
            || quick(has(hinted.lower, levainKoHints), false) { line.rxTest(levainKo) }
            // 무게나 %를 붙여 재료로 적은 'sourdough'(그 낱말이 이름의 전부일 때)는 르방이다 — "Sourdough 20%", "Sourdough 100g"
            || quick(hinted.may(sourdoughHints) && hasDigit(line), false) {
                line.rxTest(sourdoughAmount) && ingredientName(from: outsideParens(line)).rxTest(#"(?i)^sourdough$"#)
            }
    }

    static let liquideKeywords = Keywords(["리퀴드", "liquide", "liquid"])
    static let durKeywords = Keywords(["뒤흐", "뒤르", "듀르", "스티프", "stiff"])

    /// 르방 타입 낱말이 밝힌 수분율 — 리퀴드 100%, 뒤흐 50%
    static func typeHydration(_ line: String) -> Double? {
        if contains(line, liquideKeywords) { return 1.0 }
        if contains(line, durKeywords) || containsWord(line, "dur", hint: hintDur) { return 0.5 }
        return nil
    }

    /// 수분율을 밝히지 않은 풀리시·비가의 관례 수분율 — 풀리시 100%, 비가 50%
    static func prefermentHydration(_ line: String) -> Double? {
        if contains(line, poolishKeywords) { return 1.0 }
        if matchesBiga(line) { return 0.5 }
        return nil
    }

    static let waterKeywords = Keywords(["생수", "온수", "냉수", "water", "h2o"])
    static let notWaterKeywords = Keywords(["물엿", "시럽", "syrup"])
    static let koWater =
        #"(?<!추출|곡|충전|준비|혼합|내용|첨가|건조|해산|농산|수산|축산|부산|결과|완성|산출|폐기|발효|배양|농축|고형|먹|탄수화|해|나|건어|전분|식|동|건|선|드|꿀|설탕|국|생|보|사|유)물(?!기)"#

    /// 물(생수·온수·냉수 포함) — 물엿·시럽은 제외, eau는 단어 단위(gâteau 방지). 한글 '물'은 꾸미는 말에 붙여 써도 물이다
    /// ("찬물", "차가운물", "1차물", "실온물", "탕종물" — 꾸미는 말은 끝이 없다). 물이 아닌 이름씨의 끝 글자(추출물·곡물·충전물·준비물·
    /// 해물·나물·전분물·결과물 …, '드물다')와 물기("물기 제거", "물기 뺀 올리브")만 아니다
    static func matchesWater(_ line: String) -> Bool {
        let lower = lowered(line)
        let named = quick(includes(line, "물"), false, { line.rxTest(koWater) }) || has(lower, waterKeywords)
        return (named && !has(lower, notWaterKeywords)) || containsWord(line, "eau", hint: hintEau)
    }

    static let saltKeywords = Keywords(["소금", "천일염", "소곰"])

    static func matchesSalt(_ line: String) -> Bool {
        let hinted = Hinted(line)
        // "beurre demi-sel"의 sel은 소금이 아니다
        return has(hinted.lower, saltKeywords) || containsWord(hinted, "salt", hint: hintSalt)
            || containsWord(hinted, "(?<!-)sel", hint: hintSel)
    }

    static let bassinageWords = ["바시나주", "바시나쥬", "bassinage", "조절수", "조정수", "후가수"]
    static let bassinageKeywords = Keywords(bassinageWords)
    static let bassinageWord = "(?i)" + bassinageWords.joined(separator: "|")

    /// 액체 재료 키워드 — 파서의 액체 분기와 AI 초안 보정(reconcileAIDraft)이 같은 표를 쓴다
    static let milkWords = ["우유", "milk", "lait"]
    static let eggWords = ["계란", "달걀", "전란", "egg", "oeuf", "œuf"]
    static let milkKeywords = Keywords(milkWords)
    static let eggKeywords = Keywords(eggWords)

    /// 우유 — 분유·밀크 초콜릿은 액체가 아니다 ("milk powder", "nonfat dry milk", "lait en poudre", "우유분말", "milk chocolate chips")
    static func matchesMilk(_ line: String) -> Bool {
        contains(line, milkKeywords) && !line.rxTest(dryMilk)
    }

    static let dryMilk =
        #"(?i)milk[ \t]+(?:powder|chocolate)|(?:dry|dried|powdered)[ \t]+(?:\p{L}+[ \t]+)?milk|lait[ \t]+en[ \t]+poudre|poudre[ \t]+de[ \t]+lait|chocolat[ \t]+au[ \t]+lait|우유[ \t]?(?:분말|가루|파우더)|분유"#

    /// 달걀 — 'eggplant'처럼 다른 낱말의 일부는 아니다
    static func matchesEgg(_ line: String) -> Bool {
        (contains(line, eggKeywords) && !line.rxTest(#"(?i)egg(?=plant|nog)"#))
            || quick(mayContain(line, eggPartHints), false) { line.rxTest(eggPart) }
    }
    /// 달걀의 일부 — 노른자·흰자 ("1 yolk (20g)", "노른자 1개(20g)"; 프랑스어 jaune은 낱개로 센 것만: "1 jaune (20 g)")
    static let eggPart =
        #"(?i)(?<![\p{L}\p{N}])yolks?(?![\p{L}\p{N}])|노른자|흰자|난황|난백|(?<![\p{L}\p{N}.,])[0-9]{1,2}[ \t]+jaunes?(?![\p{L}\p{N}])"#
    static let eggPartHints = Keywords(["yolk", "노른자", "흰자", "난황", "난백", "jaune"])

    /// 이름으로 고른 액체 프리셋(우유·계란) — 해당 없으면 nil. 파서가 그 이름의 줄을 읽는 종류(ingredientKind)를 따른다:
    /// 분유·밀크 초콜릿("milk powder", "우유 분말", "milk chocolate")·"eggplant"는 파서가 기타 재료로 읽으니 프리셋도 없다
    public static func liquidPreset(forName name: String) -> LiquidPreset? {
        switch ingredientKind(name) {
        case .milk?: return .milk
        case .egg?: return .egg
        default: return nil
        }
    }

    // MARK: 전처리

    /// SNS 표기 제거 — @멘션은 재료 이름이 아니고, #해시태그는 잡음이다 ("@75%"처럼 숫자뿐이면 멘션이 아니다).
    /// 키캡 번호("1️⃣ 르방 만들기", 🔟)는 섹션·단계 번호라 수량이 아니다
    static func stripSocialTokens(_ line: String) -> String {
        var s = line
        // 글자·숫자에 붙은 VS16과 바탕 없는 키캡 테두리("소금\u{FE0F}", "20\u{FE0F}g") — 키캡(1️⃣)은 남긴다
        s = quick(includes(s, "\u{FE0F}") || includes(s, "\u{20E3}"), s) {
            s.rxReplacingOccurrences(
                of: #"(?<![\p{Extended_Pictographic}0-9#*]|[0-9#*]\x{FE0F})[\x{FE0F}\x{20E3}]|(?<=[0-9])\x{FE0F}(?!\x{20E3})"#,
                with: "")
        }
        // 걷어낸 자리가 분해 한글 자모 사이였으면 다시 합친다
        s = nfc(s)
        s = quick(includes(s, "\u{20E3}") || includes(s, "\u{1F51F}"), s) {
            s.rxReplacingOccurrences(of: #"(?:[0-9#*]\x{FE0F}?\x{20E3}|\x{1F51F}\x{FE0F}?)[.)]?[ \t]*"#, with: "")
        }
        s = quick(hasScalar(s, "@"), s) {
            s.rxReplacingOccurrences(of: #"@(?=[A-Za-z0-9_.]*[A-Za-z_])[A-Za-z0-9_.]+"#, with: "")
        }
        s = quick(hasScalar(s, "#"), s) { s.rxReplacingOccurrences(of: #"#\S+"#, with: "") }
        return s
    }

    /// 웹 `normalize('NFC')` — Foundation의 precomposed 변환은 완성 음절 + 받침 자모("가" + "ᆨ")를 합치지 않으므로
    /// 먼저 분해한다
    static func nfc(_ s: String) -> String {
        // 정규화해도 그대로인 글자뿐이면 이미 NFC다 — 로마자(U+0000–02FF)·문장부호·한글 음절·한중일 글자·이모지는 분해되지도, 뒤의
        // 글자와 합쳐지지도 않는다. 결합 문자·한글 자모·호환 글자가 있을 때만 변환한다
        var stable = true
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x00...0x2FF, 0x2002...0x206F, 0x3000...0x3029, 0x3030...0x3098, 0x309B...0x9FFF, 0xAC00...0xD7A3,
                0xFE00...0xFE0F, 0x1F000...0x1FAFF:
                continue
            default:
                stable = false
            }
            if !stable { break }
        }
        return quick(!stable, s) {
            var out = s.decomposedStringWithCanonicalMapping.precomposedStringWithCanonicalMapping
            out.makeContiguousUTF8()
            return out
        }
    }

    /// U+FB00–FB06 합자를 풀어 쓴 글자
    static let ligatures = ["ff", "fi", "fl", "ffi", "ffl", "st", "st"]
    static let fractions: [Unicode.Scalar: String] = [
        "¼": "1/4", "½": "1/2", "¾": "3/4", "⅓": "1/3", "⅔": "2/3", "⅛": "1/8",
    ]

    /// NFC 정규화 + 폭 없는 공백(U+200B)·BOM(U+FEFF) 제거 — 두 글자는 웹(trim·\s)과 iOS(CharacterSet.whitespaces)가
    /// 공백으로 보는지가 서로 반대라, 그것만 든 줄(편집기가 빈 문단에 넣는다)을 한쪽만 빈 줄로 본다.
    /// 로마자·숫자 옆이면 띄어쓰기 대신 쓴 것으로 보고 공백으로 바꾼다("10g⟨U+200B⟩salt", "water⟨U+200B⟩300g") —
    /// 수 안("3⟨U+200B⟩50g")과 한글 낱말 안("강⟨U+200B⟩력분")은 그냥 붙인다
    static func normalizeText(_ text: String) -> String {
        var s = halfWidth(nfc(text))
        if includes(s, "\u{200B}") || includes(s, "\u{FEFF}") {
            s = s.rxReplacingOccurrences(of: #"(?<=[0-9])[\u200B\uFEFF]+(?=[0-9])"#, with: "")
                .rxReplacingOccurrences(
                    of:
                        #"(?<=[A-Za-z0-9])[\u200B\uFEFF]+(?=[\p{L}\p{N}])|(?<=[\p{L}\p{N}])[\u200B\uFEFF]+(?=[A-Za-z0-9])"#,
                    with: " "
                )
                .rxReplacingOccurrences(of: #"[\u200B\uFEFF]"#, with: "")
        }
        // 붙여넣기에서 바뀐 공백(NBSP류 — 프랑스어 조판의 "500 g", "30 °C")은 보통 공백이다. 천 단위를 가른 자리("1 000 g")만 그대로 둔다
        s = quick(hasScalar(s, "\u{00A0}") || hasScalar(s, "\u{202F}") || hasScalar(s, "\u{2009}"), s) {
            s.rxReplacingOccurrences(
                of: #"(?<![0-9])[\u00A0\u202F\u2009]|[\u00A0\u202F\u2009](?![0-9]{3}(?![0-9]))"#, with: " ")
        }
        // PDF에서 복사한 합자(ﬁ·ﬂ …)는 풀어 쓴다 — "Bread ﬂour", "ﬁlling"
        if s.unicodeScalars.contains(where: { $0.value >= 0xFB00 && $0.value <= 0xFB06 }) {
            var out = ""
            for scalar in s.unicodeScalars {
                if scalar.value >= 0xFB00, scalar.value <= 0xFB06 {
                    out += ligatures[Int(scalar.value - 0xFB00)]
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
            s = out
        }
        // 분수 글자는 풀어 쓴다 — "½ tsp" → "1/2 tsp", "1½fl oz" → "1 1/2fl oz"
        if s.unicodeScalars.contains(where: { fractions[$0] != nil }) {
            s = s.rxReplacing(#"([0-9]?)([¼½¾⅓⅔⅛])"#) { m in
                let whole = m.group(1) ?? ""
                return (whole.isEmpty ? "" : whole + " ") + (fractions[(m.group(2) ?? "").unicodeScalars.first!] ?? "")
            }
        }
        // 사진 인식이 숫자를 글자로 읽은 것 — 무게 단위 바로 앞의 "5OOg"·"l00g"만 고친다 ("1 l"·"Oil 5g"는 그대로).
        // l·I는 뒤에 진짜 숫자나 대문자 O가 있을 때만 1이다 — 낱말 "log"는 그대로
        // (l·I 바로 뒤가 숫자·O이거나, 숫자 바로 뒤가 O일 때만 맞는다)
        let isDigit: (UInt8) -> Bool = { $0 >= 0x30 && $0 <= 0x39 }
        let isO: (UInt8) -> Bool = { $0 == 0x4F || $0 == 0x6F }
        s = quick(hasPair(s, first: { $0 == 0x6C || $0 == 0x49 }, second: { isDigit($0) || isO($0) }), s) {
            s.rxReplacingOccurrences(
                of: #"(?<![\p{L}\p{N}])[lI](?=[0-9Oo]{1,4}[ \t]?(?:kg|g|ml)(?![\p{L}\p{N}]))(?=[Oo]{0,3}[0-9O])"#,
                with: "1")
        }
        return quick(hasPair(s, first: isDigit, second: isO), s) {
            s.rxReplacingOccurrences(
                of: #"(?<=[0-9][Oo]{0,3})[Oo](?=[0-9Oo]{0,3}[ \t]?(?:kg|g|ml)(?![\p{L}\p{N}]))"#, with: "0")
        }
    }

    /// 전각 로마자 칸(U+FF01–FF5E)의 글자인가 (웹 FULL_WIDTH)
    static func isFullWidth(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 0xFF01 && scalar.value <= 0xFF5E }

    /// 한중일 입력기의 전각 숫자·로마자와 ％ ： （ ）("강력분 ５００ｇ", "소금 ２％", "물（３０도）")는 반각으로 읽는다 — 줄마다. NFKC는
    /// ½·㎏·위 첨자까지 바꾸므로 쓰지 않는다. 앱 배합표의 제목 줄과, 쓴 그대로 앱 배합표 행인 줄은 그대로 둔다 — 앱이 쓴 행의 전각 글자는
    /// 사용자가 지은 이름에만 있다("〔빵：실험，２차〕", "우유（전지）  50.0 g  (10.0%)"). 한 수 안에 두 폭이 섞인 행("１０0%")은 쓴 그대로가
    /// 아니다 — 웹 normalizeText의 같은 단계(halfWidth)
    static func halfWidth(_ s: String) -> String {
        // 전각 글자가 없으면(대부분의 글) 바꿀 것이 없다
        quick(s.unicodeScalars.contains(where: isFullWidth), s) {
            let scalars = s.unicodeScalars
            // 줄과 줄바꿈 (웹 NEWLINES — CRLF는 한 줄바꿈)
            var lines: [String] = []
            var breaks: [String] = []
            var start = scalars.startIndex
            while true {
                var end = start
                while end < scalars.endIndex, !isLineBreak(scalars[end]) { end = scalars.index(after: end) }
                lines.append(String(scalars[start..<end]))
                guard end < scalars.endIndex else { break }
                var next = scalars.index(after: end)
                if scalars[end].value == 0x0D, next < scalars.endIndex, scalars[next].value == 0x0A {
                    next = scalars.index(after: next)
                }
                breaks.append(String(scalars[end..<next]))
                start = next
            }
            // 줄 머리 차례 번호(전각 마침표)의 번호. 앞이나 뒤의 줄(빈 줄은 건넌다)이 이어지는 번호로 시작하면 차례 번호다 — 단위가 붙은
            // 소수로도 읽히는 줄("１．５ｋｇ 강력분")은 차례 번호인 줄에 이어질 때만 그 증거가 된다
            let leads = lines.map(listLead)
            let loose = leads.indices.map { leads[$0] != nil && looseLead(lines[$0]) }
            var listed = [Bool](repeating: false, count: lines.count)
            func link(_ i: Int, _ step: Int) -> Bool {
                var j = i + step
                while j >= 0, j < lines.count, isBlankLine(lines[j]) { j += step }
                guard j >= 0, j < lines.count, let n = leads[i], leads[j] == n + step else { return false }
                return !loose[j] || listed[j]
            }
            for i in lines.indices where leads[i] != nil && link(i, -1) { listed[i] = true }
            for i in lines.indices.reversed() where leads[i] != nil && !listed[i] && link(i, 1) { listed[i] = true }
            // 줄과 줄바꿈을 조각으로 모아 끝에 한 번 잇는다 (긴 글에서 이어 붙일 때마다 다시 복사하지 않게)
            var out: [String] = []
            var prefix: String?
            for (i, line) in lines.enumerated() {
                if let title = appFicheTitle(plainSpaces(line)) {
                    prefix = title.prefix
                    out.append(line)
                } else if let prefix, !hasMixedDigits(line), ficheRow(line, prefix: prefix) != nil {
                    out.append(line)
                } else {
                    out.append(halfWidthLine(line, listed: listed[i]))
                }
                if i < breaks.count { out.append(breaks[i]) }
            }
            return out.joined()
        }
    }

    /// 띄어쓰기 글자(Zs)와 탭만 있는 줄인가 (웹 /^[\p{Zs}\t]*$/)
    static func isBlankLine(_ line: String) -> Bool {
        line.unicodeScalars.allSatisfy { $0.value == 0x09 || $0.properties.generalCategory == .spaceSeparator }
    }

    /// 줄 머리 — 들여쓰기, 글머리 기호(두 자까지), step/étape (웹 LIST_LEAD)
    static let listLeadPattern = #"^[ \t\u3000]*(?:[^\p{L}\p{N} \t\u3000]{1,2}[ \t\u3000]*)?(?:(?:step|[ée]tape)[ \t]*)?"#
    /// 줄 머리의 차례 번호와 전각 마침표 ("１．오토리즈", "- 2．350g 물") (웹 FULL_WIDTH_LIST)
    static let fullWidthList = "(?i)" + listLeadPattern + #"([0-9\x{FF10}-\x{FF19}]{1,2})\x{FF0E}"#
    /// 줄 머리의 차례 번호 뒤 전각 마침표와 글자가 붙은 수 ("2．6개로 분할", "3．5시간 발효", "１．５ｋｇ") (웹 LEAD_WORD)
    static let leadWord = "(?i)" + listLeadPattern + #"[0-9]{1,2}\x{FF0E}[0-9]+\p{L}"#
    /// 차례 번호 뒤 전각 마침표 — 글자 앞이거나 소수로는 어색한 그램("1．500g", "3．10g") 앞 (웹 LIST_MARK)
    static let listMark = "(?i)(" + listLeadPattern
        + #"[0-9]{1,2})\x{FF0E}(?:(?![0-9])[ \t]*|(?=(?:[0-9]{3,}|[0-9]0)[ \t]?g(?![\p{L}\p{N}])))"#
    /// 번호가 이어지는 줄의 차례 번호 뒤 전각 마침표 — 무엇이 따르든 (웹 LISTED_MARK)
    static let listedMark = "(?i)(" + listLeadPattern + #"[0-9]{1,2})\x{FF0E}[ \t]*"#

    /// 줄 머리 차례 번호의 값 (전각 마침표가 따를 때만, 0은 아니다 — 아니면 nil) (웹 listLead)
    static func listLead(_ line: String) -> Int? {
        guard let m = quickMatch(hasScalar(line, "\u{FF0E}"), { line.rxFirst(fullWidthList) }), let digits = m.group(1) else { return nil }
        var value = 0
        for scalar in digits.unicodeScalars {
            value = value * 10 + Int(scalar.value >= 0xFF10 ? scalar.value - 0xFF10 : scalar.value - 0x30)
        }
        return value > 0 ? value : nil
    }

    /// 줄 머리의 번호가 단위가 붙은 한두 자리 소수로도 읽히는가 ("１．５ｋｇ 강력분", "1．8g 소금" — "１．５００ｇ"·"1．350 ml"·"３．１０ｇ"·
    /// "２．６개"는 아니다) (웹 looseLead)
    static func looseLead(_ line: String) -> Bool {
        let mapped = widthMapped(line)
        return mapped.rxTest(looseDecimal) && !mapped.rxTest(listMark)
    }

    /// 전각 숫자·로마자와 ％ ： （ ）를 반각으로 — 전각 숫자를 쓴 줄(전각 입력 모드)의 전각 공백은 띄어쓰기, 수 사이의 물결표는 범위, 글자
    /// 앞의 샵은 해시태그다 ("２５０ｇ　ｘ　２개", "３５０～３７０ｇ", "＃르방１００ｇ") (웹 widthMapped)
    static func widthMapped(_ line: String) -> String {
        var wideDigits = false
        var out = String.UnicodeScalarView()
        for scalar in line.unicodeScalars {
            switch scalar.value {
            case 0xFF10...0xFF19:
                wideDigits = true
                out.append(Unicode.Scalar(scalar.value - 0xFEE0)!)
            case 0xFF21...0xFF3A, 0xFF41...0xFF5A, 0xFF05, 0xFF1A, 0xFF08, 0xFF09:
                out.append(Unicode.Scalar(scalar.value - 0xFEE0)!)
            default:
                out.append(scalar)
            }
        }
        var t = String(out)
        if wideDigits {
            t = quick(hasScalar(t, "\u{3000}"), t) { t.rxReplacingOccurrences(of: #"\u3000"#, with: " ") }
            t = quick(hasScalar(t, "\u{FF5E}"), t) { t.rxReplacingOccurrences(of: #"(?<=[0-9])\x{FF5E}(?=[0-9])"#, with: "~") }
            t = quick(hasScalar(t, "\u{FF03}"), t) { t.rxReplacingOccurrences(of: #"\x{FF03}(?=\p{L})"#, with: "#") }
        }
        return t
    }

    /// 반각 숫자와 전각 숫자가 맞붙은 수가 있는가 (웹 MIXED_DIGITS)
    static func hasMixedDigits(_ line: String) -> Bool {
        var previous: UInt32 = 0
        for scalar in line.unicodeScalars {
            let v = scalar.value
            let ascii = (0x30...0x39).contains(v)
            let wide = (0xFF10...0xFF19).contains(v)
            if (ascii && (0xFF10...0xFF19).contains(previous)) || (wide && (0x30...0x39).contains(previous)) { return true }
            previous = v
        }
        return false
    }

    /// 줄바꿈 글자 (웹 NEWLINES의 글자)
    static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: return true
        default: return false
        }
    }

    /// 수 뒤의 단위(% 포함) (웹 UNIT_AFTER)
    static let unitAfter = #"[ \t\u00A0\u202F\u2009]*(?:%|\#(massUnits))(?![\p{L}\p{M}\p{N}_])"#
    /// 단위가 따르는 수 안의 전각 쉼표 — 한 자리 묶음의 천 단위("１，０００ｇ")와, 한두 자리 수 뒤의 0으로 끝나지 않는 한두 자리 소수
    /// ("1，5kg", "9，5g")만 수 안이다. "350，370g"·"70，350g"·"2，10g"은 두 수다 (웹 FULL_WIDTH_COMMA)
    static let fullWidthComma = #"(?i)(?<![0-9.,])(?:([0-9])\x{FF0C}(?=[0-9]{3}"# + unitAfter
        + #")|([0-9]{1,2})\x{FF0C}(?=[0-9]?[1-9]"# + unitAfter + "))"
    /// 줄 머리의 단위가 붙은 소수 ("１．５ｋｇ 강력분", "0．5g 이스트") (웹 LEAD_DECIMAL)
    static let leadDecimal = "(?i)" + listLeadPattern + #"[0-9]{1,2}\x{FF0E}[0-9]+"# + unitAfter
    /// 줄 머리의 단위가 붙은 한두 자리 소수 (웹 LOOSE_DECIMAL)
    static let looseDecimal = "(?i)" + listLeadPattern + #"[0-9]{1,2}\x{FF0E}[0-9]{1,2}"# + unitAfter
    /// 단위 없는 수의 천 단위 전각 쉼표 — 앞 묶음이 한두 자리일 때만("１，０００ 밀가루", "12，500" — "300，200 물"은 두 수, "T65，380 g"은
    /// 이름과 양) (웹 FULL_WIDTH_THOUSANDS)
    static let fullWidthThousands = #"(?i)(?<![0-9.,])([0-9]{1,2})\x{FF0C}(?=[0-9]{3}(?![0-9]))(?![0-9]{3}"# + unitAfter + ")"
    /// 단위가 따르는 수 앞에 남은 전각 쉼표 — 두 수를 가른다("350，370g", "2，10g". 등급 이름 뒤 "T65，400g"는 아니다)
    /// (웹 UNIT_COMMA_LEFT)
    static let unitCommaLeft = #"(?i)(?<![\p{L}\p{N}.,])[0-9]+\x{FF0C}(?=[0-9]+"# + unitAfter + ")"

    /// 한 줄의 전각 글자를 반각으로 (웹 halfWidthLine) — 옮기지 못한 전각 기호가 남는 줄은 그대로 둔다. listed — 앞이나 뒤 줄이 이어지는
    /// 차례 번호(전각 마침표)로 시작한다
    static func halfWidthLine(_ line: String, listed: Bool) -> String {
        guard line.unicodeScalars.contains(where: isFullWidth) else { return line }
        var t = widthMapped(line)
        // 줄 머리의 차례 번호 뒤 전각 마침표는 목록 기호다 — "１．강력분", 번호가 이어지는 줄("１．오토리즈 / ２．１차 발효"), 소수로는 어색한
        // 그램("１．５００ｇ 강력분", "３．１０ｇ 소금"). 단위가 붙은 수 앞이면 소수점이고("１．５ｋｇ"), 단위가 아닌 글자가 붙은 수 앞
        // ("2．6개로 분할")이면 그 줄은 쓴 그대로 둔다. 수 사이의 전각 마침표는 소수점이다
        if !listed, quick(hasScalar(t, "\u{FF0E}"), false, { t.rxTest(leadWord) && !t.rxTest(listMark) && !t.rxTest(leadDecimal) }) {
            return line
        }
        t = quick(hasScalar(t, "\u{FF0E}"), t) {
            t.rxReplacing(listed ? listedMark : listMark) { ($0.group(1) ?? "") + ". " }
                .rxReplacingOccurrences(of: #"(?<=[0-9])\x{FF0E}(?=[0-9])"#, with: ".")
        }
        // 수 사이의 전각 쉼표는 단위가 따르는 수("１，０００ｇ", "1，5kg"), 한두 자리 묶음의 천 단위("１，０００ 밀가루"), 글자가 따르지 않는
        // 한두 자리 소수("Sel;２，1;21")에서만 소수점·천 단위고, 그 밖에는 두 수를 가른다("3，4등분", "300，200 물") — 단위 앞이면 그 줄은 쓴
        // 그대로 둔다("350，370g"). 전각 쉼표는 제 폭에 띄어쓰기를 품은 쉼표라 글자·수 앞이면 띄어 쓴다("５００ｇ，물 ３５０ｇ")
        if hasScalar(t, "\u{FF0C}") {
            t = t.rxReplacing(fullWidthComma) { ($0.group(1) ?? $0.group(2) ?? "") + "," }
            if t.rxTest(unitCommaLeft) { return line }
        }
        t = quick(hasScalar(t, "\u{FF0C}"), t) {
            t.rxReplacing(fullWidthThousands) { ($0.group(1) ?? "") + "," }
                .rxReplacingOccurrences(
                    of: #"(?<=[0-9])\x{FF0C}(?=[0-9]{1,2}(?![0-9]))(?![0-9]+[ \t\u00A0\u202F\u2009]*\p{L})"#, with: ",")
                .rxReplacingOccurrences(of: #"\x{FF0C}(?=[\p{L}\p{N}(])"#, with: ", ")
                .rxReplacingOccurrences(of: #"\x{FF0C}"#, with: ",")
        }
        return quick(t.unicodeScalars.contains(where: isFullWidth), false, { t.rxTest(halfWidthKept) }) ? line : t
    }

    /// 옮기지 않은 전각 기호가 수에 붙어 있거나(／ ． ～ ＄ …) 재료·수를 잇고 가르는 기호(＝ ＋ ／ ＆ ； ｜)인 줄 — 그 줄은 그대로 둔다. 수만
    /// 반각이 되면 "１／２컵"·"１컵 ＝ ２４０ｍｌ"·"Ｎｏ．２"·"３００ｇ＋５０ｇ"의 수가 재료의 양이 된다 ("＜유기농＞"·"ｅ．ｇ．"은 그대로 두고
    /// 읽는다) (웹 HALF_WIDTH_KEPT)
    static let halfWidthKept = #"[\x{FF1D}\x{FF0B}\x{FF0F}\x{FF06}\x{FF1B}\x{FF5C}]|(?<=[0-9])[\x{FF01}-\x{FF5E}]|[\x{FF01}-\x{FF5E}](?=[0-9])"#

    /// 줄 분리 — 웹 NEWLINES(`\r\n|[\n\r\v\f\u0085\u2028\u2029]`)와 같다. CRLF는 한 줄바꿈
    static func splitLines(_ text: String) -> [String] {
        let scalars = text.unicodeScalars
        var lines: [String] = []
        var start = scalars.startIndex
        var i = start
        while i < scalars.endIndex {
            let next = scalars.index(after: i)
            switch scalars[i].value {
            case 0x0A, 0x0B, 0x0C, 0x85, 0x2028, 0x2029:
                lines.append(String(scalars[start..<i]))
                start = next
            case 0x0D:
                lines.append(String(scalars[start..<i]))
                if next < scalars.endIndex, scalars[next].value == 0x0A {
                    start = scalars.index(after: next)
                    i = start
                    continue
                }
                start = next
            default:
                break
            }
            i = next
        }
        lines.append(String(scalars[start...]))
        return lines
    }

    /// 정규화한 글의 줄들
    static func lines(of text: String) -> [String] {
        splitLines(normalizeText(text))
    }

    /// 파싱 전 전체 텍스트 정리 — AI 경로도 같은 전처리를 쓰도록 공개.
    /// 앱 배합표의 제목 줄과 재료 행은 이름을 그대로 돌려줘야 하므로("캉파뉴 #2") SNS 토큰을 걷지 않는다
    public static func cleanForParsing(_ text: String) -> String {
        var prefix: String?
        return lines(of: text)
            .map { line in
                if let title = appFicheTitle(plainSpaces(line)) {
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
    /// 도 기호 없는 "230C"·"450 F"는 두세 자리 수 + 대문자 C·F일 때 온도다 ("200 c.c."는 부피, "Vitamin C 2g"의 C는 이름)
    static func stripTemperatures(_ line: String) -> String {
        // 그 줄의 양이 온도와 한 괄호에 들어 있는가 (괄호 밖에 양이 없다 — 괄호가 여럿이어도 한 번만 본다)
        var inside: Bool?
        var s = quick(hasScalar(line, ")") && has(line, temperatureMarks), line) {
            dropParens(line) { inner in
                guard has(inner, temperatureMarks), inner.rxTest(#"[°º]|℃|℉|온도|[0-9][ \t]*도"#) else { return nil }
                // 온도가 적힌 괄호는 통째로 걷는다 — 그 줄의 양이 든 괄호면 무게가 적힌 조각은 남긴다 ("Water (350g, 30°C)" → "Water (350g)")
                if !inner.rxTest(parenMass) { return "" }
                if inside == nil { inside = !hasAmount(numberTokens(in: outsideParens(line))) }
                if inside != true { return "" }
                return "(" + inner.rxSplit("[,;]").filter { $0.rxTest(parenMass) }.joined(separator: ",") + ")"
            }
        }
        return quick(hasDigit(s), s) {
            s = quick(has(s, temperatureMarks), s) {
                s.rxReplacing(temperatureNumber) { m in
                    // to·à로 이은 앞 수는 도 표시가 없으면 뒤 수와 비슷할 때만 온도 범위다 ("24 à 25°C" — "eau 350 à 25°C"의 350은 양이다)
                    guard let first = m.group(1), m.has(3), (m.group(2) ?? "").isEmpty, let second = m.group(4) else {
                        return ""
                    }
                    let ratio = jsNumber(second) / jsNumber(first)
                    return ratio >= 0.75 && ratio <= 1.34 ? "" : "\(first) "
                }
            }
            s = quick(mayContain(s, degreeHints), s) { s.rxReplacingOccurrences(of: temperatureDegrees, with: "") }
            s = quick(hasScalar(s, "C") || hasScalar(s, "F"), s) {
                s.rxReplacingOccurrences(of: temperatureLetter, with: "")
            }
            // 한 자리 수는 at·à 뒤에서만 온도다 — "24h at 4C", "Retard at 5 C"
            s = quick(hasScalar(s, "C") || hasScalar(s, "F"), s) {
                s.rxReplacing(#"(?<![\p{L}\p{N}])((?:[Aa]t|à|@)[ \t])[0-9][ \t]?[CF](?![A-Za-z0-9])"#) { $0.group(1) ?? "" }
            }
            return s
        }
    }

    /// 웹 `Number(s.replace(',', '.'))` — 소수 쉼표 하나까지 읽는 수 (정규식이 고른 수에만 쓴다)
    static func jsNumber(_ s: String) -> Double {
        Double(hasScalar(s, ",") ? s.replacingOccurrences(of: ",", with: ".", options: .literal) : s) ?? .nan
    }

    /// 온도 표기에 꼭 있는 글자
    static let temperatureMarks = Keywords(["°", "º", "℃", "℉", "도"])
    static let degreeHints = Keywords(["degree", "degré"])
    static let temperatureNumber = RegexCache.digitFirst(
        #"(?<![0-9])(?:([0-9]+(?:[.,][0-9]+)?)((?:[ \t]*(?:[°º][CcFf]?|℃|℉|도))?)(?:[ \t]*(?:[~〜～]|(to|à))[ \t]*|[–-]))?([0-9]+(?:[.,][0-9]+)?)[ \t]*(?:[°º][CcFf]?|℃|℉|도씨?(?:쯤|정도|에서는|에서|에선|에는|에|로는|로|까지|부터|보다|의|가|는|를|이상|이하|면)*(?![가-힣A-Za-z]))"#
    )
    static let temperatureDegrees = RegexCache.digitFirst(
        #"(?i)(?<![0-9])[0-9]+(?:[.,][0-9]+)?[ \t]*(?:degrees?|degrés?)(?:[ \t]*[CF])?(?![A-Za-z])"#)
    static let temperatureLetter = RegexCache.digitFirst(
        #"(?<![A-Za-z0-9.,])(?:[0-9]{2,3}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{2,3}[ \t]?[CF](?![A-Za-z0-9])"#)

    /// 달 이름 + 날짜 — "Dec 12, 2026", "March 3"
    static let monthDay =
        #"(?i)(?<![\p{L}\p{N}])(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)(?!\p{L})\.?[ \t]+(?:(?:19|20)[0-9]{2}|[0-9]{1,2}(?:st|nd|rd|th)?(?:,?[ \t]+(?:19|20)[0-9]{2})?)(?![0-9:]|[.,][0-9]|[ \t]*(?:%|kg|㎏|g|gr|grams?|ml|oz|lbs?)(?![\p{L}\p{N}]))"#
    /// 날짜 + 달 이름 — "12 Oct", "3rd March 2026". 달 이름을 대문자로 시작했을 때만 ("Butter 30 may be softened"의 may는 아니다)
    static let dayMonth =
        #"(?<![\p{L}\p{N}.,:/])[0-9]{1,2}(?:st|nd|rd|th)?[ \t]+(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|June?|July?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)(?!\p{L})\.?(?:,?[ \t]+(?:19|20)[0-9]{2})?"#
    static let capitalMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// 총 밀가루를 적은 줄
    static let flourBasisLine =
        #"(?i)총[ \t]*밀가루|밀가루[ \t]*(?:총|합계)|total[ \t]+(?:\p{L}+[ \t]+)?flour|flour[ \t]+total|farine[ \t]+totale|total[ \t]+de[ \t]+farine"#
    /// 반죽 무게의 합계 — 총 밀가루가 르방 속 밀가루까지 더한 값인지와는 상관없다
    static let doughTotal = #"(?i)반죽|dough|pâte|weight|무게|중량"#
    static let flourBasisHints = Keywords(["총", "total", "합계"])
    /// 합계를 가리키는 낱말
    static let totalWord = #"(?i)총|합계|total"#
    /// 합계를 가리키는 말 — 앞의 전치사까지 ("165 g au total", "150g in total")
    static let totalPhrase = #"(?i)(?:(?<![\p{L}\p{N}])(?:au|en|in)[ \t]+)?(?:총|합계|total)"#
    /// 합계 괄호 밖의 글이 낱개·스푼으로 센 재료인가 (무게·%가 없다) — 아는 재료(known)는 수가 없어도 되고 달걀은 단위 없이 센 수도
    /// 낱개다 ("Eggs: 3"). 모르는 이름은 컵·스푼·낱개 단위가 붙은 수가 있어야 하고("2 sticks butter (226g total)") 빵·덩이를 센 것이나
    /// 반죽을 가리키는 글이면 아니다 ("2 loaves (1800g total)", "반죽 2개 (총 900g)")
    static func countedOnly(_ outer: String, _ known: Bool) -> Bool {
        let tokens = numberTokens(in: outer)
        if known {
            return tokens.allSatisfy { $0.kind == .measure || ($0.kind == .bare && !$0.written && matchesEgg(outer)) }
        }
        return !tokens.isEmpty && tokens.allSatisfy { $0.kind == .measure } && pieceMatch(outer) == nil
            && !outer.rxTest(doughTotal) && hasLetter(ingredientName(from: outer))
    }
    /// 프랑스어 날짜 — "3 mars 2024", "le 12 décembre", "1er mai"
    static let dayMonthFr =
        #"(?i)(?<![\p{L}\p{N}.,:/])(?:3[01]|[12]?[0-9])(?:er)?[ \t]+(?:janvier|f[ée]vrier|mars|avril|mai|juin|juillet|ao[ûu]t|septembre|octobre|novembre|d[ée]cembre)(?!\p{L})(?:[ \t]+(?:19|20)[0-9]{2})?"#
    static let frenchMonthHints = Keywords([
        "janvier", "février", "fevrier", "mars", "avril", "mai", "juin", "juillet", "août", "aout", "septembre",
        "octobre", "novembre", "décembre", "decembre",
    ])
    /// 괄호 속에 적힌 무게
    static let parenMass = RegexCache.rewritten(
        #"(?i)[0-9][ \t]*+(?:\#(gramUnits))(?![\p{L}\p{N}])"#, from: #"(?i)[0-9][ \t]*(?:\#(gramUnits))(?![\p{L}\p{N}])"#)
    /// 가로×세로 치수 — 뒤에 무게 단위가 오면 치수가 아니다 ("2 x 900 g loaves")
    static let parenDimension = #"(?i)[0-9][ \t]*[x×][ \t]*[0-9]+(?![0-9]*[ \t]*(?:kg|g|ml)(?![\p{L}\p{N}]))"#
    static let parenLength = #"(?i)[0-9](?:[ \t]*(?:cm|mm|센티|인치|inch)|["″”])"#

    /// 그램이 아닌 수 — 치수("30x20 팬", "21.5 x 9.5 x 9.5cm"), 길이("20cm", '13" pan'), 비율("1:5:5"), 날짜("2026.12.12", "12월 12일",
    /// "Dec 12, 2026"), 판·주차("ver.3", "3주차"), 서수("2nd fold", "1re vitesse"), 배수 고르기("1x", "(2X)"), 분할 무게("Ball at 280g"),
    /// 대체 안내의 양("swap 50g of the flour for rye"), 문장 뒤에 이어 쓴 다음번 계획("…촘촘. 다음엔 물 390g으로.").
    /// 합계를 적은 괄호는 통째로 걷고("본반죽 (총 900g)" → "본반죽"), 치수·길이가 든 괄호는 크기 메모라 남길 조각만 남긴다:
    /// 재료 줄이면 그 재료의 무게("Butter (150g, cut into 1cm cubes)" → "Butter (150g)"), 글의 첫 줄(title)·반죽 머리글·가로×세로
    /// 치수의 괄호면 개수만 ("재료 (16cm 원형 틀 / 2개)" → "재료 (2개)", "Brioche (tin 20cm, 600g)"·"포카치아 (30x20 팬)"은 이름만)
    /// 제목 끝에 적은 틀 — "Pain de mie pour un moule de 900 g", "Brioche pour 2 moules à cake", "(pour un moule de 24 cm)", "Sandwich
    /// loaf for a 900g loaf tin", "… for one 2 lb loaf pan", "for a 9x5 loaf pan" (공백 뒤 자리에서는 시작하지 않는다 — 공백이 길게 이어진
    /// 줄에서 자리마다 끝까지 훑지 않게)
    static let titleMould =
        #"(?i)(?<![ \t])[ \t]*(?:[,–—-][ \t]*)?\(?(?<![\p{L}\p{N}])(?:pour[ \t]+(?:une?|deux|trois|[0-9]{1,2})[ \t]+moules?(?:[ \t]+à[ \t]+[\p{L}'’]+)?(?:[ \t]+(?:de[ \t]+)?[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[x×][ \t]*[0-9]+(?:[.,][0-9]+)?)*[ \t]?(?:kg|g|cm))?|for[ \t]+(?:(?:an?|one|two|three|[0-9]{1,2})[ \t]+)?(?:[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[x×][ \t]*[0-9]+(?:[.,][0-9]+)?)*(?:[ \t-]?(?:kg|g|lbs?|pounds?|oz|inch(?:es)?|in|cm|["″]))?[ \t-]+)?(?:(?:loaf|pullman)[ \t]+)?(?:tins?|pans?))\)?[ \t]*$"#
    static let titleMouldHints = Keywords(["moule", "tin", "pan"])
    /// 제목 줄 끝의 틀을 뗀다 — 그 앞에 글자가 있고 양이 없을 때만 (틀뿐인 줄 "Pour un moule de 500 g"는 분량 줄이다)
    static func dropTitleMould(_ line: String) -> String {
        guard let m = quickMatch(mayContain(line, titleMouldHints), { line.rxFirst(titleMould) }) else { return line }
        let head = line.utf16Slice(0, m.index)
        return hasLetter(head) && !hasAmount(numberTokens(in: head)) ? head : line
    }

    static func stripNonAmounts(_ raw: String, title: Bool = false, below: Bool = false) -> String {
        let line = title ? dropTitleMould(raw) : raw
        // 제목·반죽 머리글의 괄호인가 (괄호가 여럿이어도 한 번만 본다)
        var heading: Bool?
        // 괄호 밖이 아는 재료 이름인가, 그리고 수 없이 그 이름뿐인가 — 괄호가 여럿이어도 한 번만 본다
        var kind: Bool?
        func known() -> Bool {
            if let kind { return kind }
            let k = ingredientKind(outsideParens(line)) != nil
            kind = k
            return k
        }
        var named: Bool?
        // 글의 첫 줄이어도 재료 줄이면 제목이 아니다 — 괄호 앞이 아는 재료 이름이거나("Flour (500g, sifted through a 1mm sieve)"), 바로
        // 아래가 양이 적힌 줄(below)이고 괄호 속에서 무게가 길이보다 먼저 나온다 ("Butter (150g, cut into 1cm cubes)" — 틀의 크기를 적은
        // 제목은 크기가 먼저다: "Brioche (tin 20cm, 600g)")
        func titled(_ inner: String) -> Bool {
            title && !(known() || (below && (inner.rxFirst(parenMass)?.index ?? -1) < (inner.rxFirst(parenLength)?.index ?? -1)))
        }
        var s = quick(hasDigit(line), line) {
            dropParens(line) { inner in
                guard hasDigit(inner) else { return nil }
                // 합계를 적은 괄호 — "본반죽 (총 900g)", "Final dough (total 1800 g)", "물 700g (총 수분율 75%)". 아는 재료 이름 뒤에 그 재료의
                // 양 하나만 적은 괄호는 양이다 ("Flour (500g total)", "강력분 (총 500g)") — 괄호 밖의 수가 낱개·스푼으로 센 것뿐이어도 그렇다
                // ("3 eggs + 1 yolk (165g total)", "계란 3개 (총 150g)"; 달걀은 단위 없이 센 수도 낱개다: "Eggs: 3 (about 150g total)")
                if test(inner, totalWord, sumHints) {
                    let masses = numberTokens(in: inner)
                    guard masses.count == 1, masses[0].kind == .mass else { return "" }
                    if named == nil { named = countedOnly(outsideParens(line), known()) }
                    return named == true ? "(" + inner.rxReplacingFirst(of: totalPhrase, with: " ") + ")" : ""
                }
                let sized = inner.rxTest(parenDimension)
                if !sized, !inner.rxTest(parenLength) { return nil }
                if heading == nil {
                    heading = titled(inner) || isGenericDoughHeader(line) || isMainDoughHeader(outsideParens(line))
                }
                let own = heading != true && !sized && inner.rxTest(parenMass)
                let kept = inner.rxSplit(#",|[ \t]/[ \t]"#).filter { piece in
                    own
                        ? piece.rxTest(parenMass)
                        : !piece.rxTest(parenMass) && !piece.rxTest(parenLength) && !piece.rxTest(parenDimension)
                            && pieceMatch(piece) != nil
                }
                return kept.isEmpty ? "" : "(" + kept.joined(separator: ",") + ")"
            }
        }
        if hasDigit(s) {
            s = quick(mayContain(s, timesSignHints), s) { s.rxReplacingOccurrences(of: dimensions, with: "") }
            s = quick(mayContain(s, lengthHints) || hasScalar(s, "″"), s) {
                s.rxReplacingOccurrences(of: lengths, with: "")
            }
            // 수 뒤의 따옴표는 인치다 — 짝이 맞는 따옴표("flour 500, water 350, salt 10")의 닫는 쪽이면 아니다
            s = quick(hasScalar(s, "\"") || hasScalar(s, "”"), s) { inchMarks(s) }
            // 틀·팬의 크기를 무게로 적은 것 — "Bake in 2 lb tins", "a 900g loaf tin", "two 1 lb loaf pans", "500g banneton"
            s = quick(mayContain(s, tinHints), s) { s.rxReplacingOccurrences(of: tinWeight, with: "") }
            // 빵의 크기를 무게로 적은 것 — "Whole Wheat Bread (2 lb loaf)", "… - 1.5 lb loaf", "Makes one 900g loaf". 곱하기 뒤의 무게는
            // 덩이의 무게라 그대로 둔다 ("Makes 2 x 900 g loaves"), 뒤에 글이 이어지면 재료다 ("500g loaf of stale bread")
            // 프랑스어는 틀 낱말 뒤에 크기를 적는다 — "Pour un moule de 500 g", "banneton 750 g", "moule à cake de 1 kg"
            s = quick(mayContain(s, mouldHints), s) { s.rxReplacing(mouldWeight) { $0.group(1) ?? "" } }
            s = quick(mayContain(s, loafHints), s) { s.rxReplacingOccurrences(of: loafWeight, with: "") }
            // 배수 고르기("1x", "2x", "(1X)", "1배 2배 3배" — 뒤에 수가 오면 곱셈이다: "2 x 900 g")와, 나눌 때의 덩이 무게("Ball at 280g")
            s = quick(mayContain(s, multiplierHints), s) { s.rxReplacingOccurrences(of: multiplier, with: "") }
            s = quick(mayContain(s, pieceWeightHints), s) { s.rxReplacingOccurrences(of: pieceWeight, with: "") }
            // 바꿔 넣어도 된다는 안내의 양 — "swap 50g of the flour for rye", "replace up to 100g of the bread flour with whole wheat"
            // (무엇을·무엇으로가 뒤따를 때만 — "Egg substitute 60g"의 substitute는 재료 이름이다)
            s = quick(mayContain(s, swapHints), s) { s.rxReplacing(swapAmount) { $0.group(1) ?? "" } }
            s = quick(hasScalar(s, ":"), s) { s.rxReplacingOccurrences(of: ratios, with: "") }
            s = quick(includes(s, "19") || includes(s, "20"), s) { s.rxReplacingOccurrences(of: numericDates, with: "") }
            // 해를 두 자리로 적은 날짜 — "24.12.19", "24-12-19" (달 1~12, 날 1~31. 뒤에 단위가 오면 양이다)
            s = quick(hasScalar(s, ".") || hasScalar(s, "-"), s) { s.rxReplacingOccurrences(of: shortDates, with: "") }
        }
        // 웹 주소의 숫자는 양이 아니다
        s = quick(mayContain(s, urlHints), s) { s.rxReplacingOccurrences(of: #"(?i)(?:https?://|www\.)[^ \t]+"#, with: " ") }
        if hasDigit(s) {
            s = quick(hasScalar(s, "/"), s) { s.rxReplacingOccurrences(of: slashDates, with: "") }
            s = quick(includes(s, "월") || includes(s, "년"), s) { s.rxReplacingOccurrences(of: koreanDates, with: "") }
            // 달 이름은 낱말 그대로일 때만("Margarine 50g"·"Sel marin 10 g"는 날짜가 아니다), 날짜 수 뒤가 소수·단위면 양이고("May 5 g")
            // 쌍점이면 시각이다 ("13 Oct 8:30"). 날짜를 앞에 쓴 "12 Oct"도 걷는다
            // 날을 앞에 쓴 꼴을 먼저 걷는다 — "3 May 2024"에서 달 + 해만 걷으면 날이 양으로 남는다
            s = quick(capitalMonths.contains { includes(s, $0) }, s) { s.rxReplacingOccurrences(of: dayMonth, with: "") }
            s = quick(mayContain(s, monthHints), s) { s.rxReplacingOccurrences(of: monthDay, with: "") }
            s = quick(mayContain(s, frenchMonthHints), s) { s.rxReplacingOccurrences(of: dayMonthFr, with: "") }
            s = quick(mayContain(s, versionHints), s) {
                s.rxReplacingOccurrences(
                    of: #"(?i)(?<![\p{L}\p{N}])(?:ver(?:sion)?\.?|버전|n[o°º]\.?|page|p\.)[ \t]*[0-9]+(?:\.[0-9]+)*(?![\p{L}\p{N}])"#,
                    with: "")
            }
            s = quick(includes(s, "차"), s) { s.rxReplacingOccurrences(of: weekNumbers, with: "") }
            // 서수는 숫자 바로 뒤가 s·n·r·t·e·è(또는 ICU가 s로 읽는 ſ)일 때만 맞는다 — è·È는 C3 A8·C3 88, ſ는 C5 BF
            s = quick(
                hasPair(
                    s, first: { $0 >= 0x30 && $0 <= 0x39 },
                    second: { byte in
                        switch byte | 0x20 {
                        case 0x73, 0x6E, 0x72, 0x74, 0x65: return true
                        default: return byte == 0xC3 || byte == 0xC5
                        }
                    }), s
            ) { s.rxReplacingOccurrences(of: ordinals, with: "") }
        }
        s = quick(mayContain(s, nextTimeHints), s) { s.rxReplacingOccurrences(of: nextTimeAfter, with: "") }
        if hasDigit(s) {
            // 영양 성분의 기준량은 양이 아니다 — "per 100g", "pour 100 g", "100g당"
            s = quick(includes(s, "100"), s) {
                s.rxReplacingOccurrences(
                    of:
                        #"(?i)(?<![\p{L}\p{N}])(?:per|pour|par)[ \t]+100[ \t]?(?:g|ml)(?![\p{L}\p{N}])|(?<![0-9.,])100[ \t]?(?:g|ml)[ \t]?당"#,
                    with: "")
            }
            // % 범위는 앞 값으로 읽고("Water: 70-75%" → 70%), %가 밀가루 대비라고 밝힌 말은 뗀다 ("Salt 2% of total flour", "물 75% (밀가루 대비)")
            s = quick(hasScalar(s, "%"), s) {
                // (범위의 앞 수는 홀로 선 수다 — 밀가루 등급 "T80 à 70 %", "Type 00 to 65%"의 수는 아니다)
                s.rxReplacing(#"(?i)(?<![A-Za-z0-9.,]|(?:type|tipo)[ \t])([0-9]+(?:[.,][0-9]+)?)(?:[-–~]|[ \t]?%?[ \t]+(?:to|à)[ \t]+)[0-9]+(?:[.,][0-9]+)?(?=[ \t]?%)"#) {
                    $0.group(1) ?? ""
                }
            }
        }
        return quick(hasScalar(s, "%"), s) {
            s.rxReplacingOccurrences(
                of:
                    #"(?i)(?<=%)[ \t]+(?:of|de)[ \t]+(?:(?:the|la)[ \t]+)?(?:total[ \t]+)?(?:flour|farine)(?:[ \t]+(?:weight|totale))?(?![\p{L}\p{N}])"#,
                with: "")
        }
    }

    /// 수 뒤의 따옴표(인치)를 걷는다 — 짝이 맞는 따옴표의 닫는 쪽은 남긴다 (웹은 매치마다 앞의 글을 센다. 같은 답을 한 번 훑어 낸다)
    static func inchMarks(_ s: String) -> String {
        let matches = s.rxAll(#"(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?(["”])"#)
        if matches.isEmpty { return s }
        let units = Array(s.utf16)
        var quotes = 0
        var opened = false
        var scanned = 0
        var keep: [Bool] = []
        for m in matches {
            while scanned < m.index {
                if units[scanned] == 0x22 { quotes += 1 } else if units[scanned] == 0x201C { opened = true }
                scanned += 1
            }
            keep.append(m.group(1) == "\"" ? quotes % 2 == 1 : opened)
        }
        var k = 0
        return s.rxReplacing(#"(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?(["”])"#) { m in
            defer { k += 1 }
            return keep[k] ? m.text : ""
        }
    }

    static let sumHints = Keywords(["총", "합계", "total"])
    static let timesSignHints = Keywords(["x", "×"])
    static let lengthHints = Keywords(["cm", "mm", "센티", "인치", "inch", "-quart", "-qt", "-gallon", "-lit"])
    static let monthHints = Keywords(["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"])
    static let versionHints = Keywords(["ver", "버전", "no", "n°", "nº", "page", "p."])
    static let pieceWeightHints = Keywords(["ball", "scale", "portion"])
    static let swapHints = Keywords(["swap", "replac", "substitut", "remplac"])
    static let urlHints = Keywords(["http", "www."])
    static let nextTimeHints = Keywords(["다음", "next", "prochaine"])
    static let dimensions = RegexCache.digitFirst(
        #"(?i)(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[x×][ \t]*[0-9]+(?:[.,][0-9]+)?)+(?![0-9.,]|[ \t]*(?:kg|㎏|g|gr|grams?|그램|ml|개|장|판|덩이)(?![\p{L}\p{N}]))(?:[ \t]*(?:cm|mm|센티|인치|inch(?:es)?))?"#
    )
    static let lengths = RegexCache.digitFirst(
        #"(?i)(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?(?:[ \t]*(?:cm|mm|센티|인치|inch(?:es)?|-inch|-(?:quart|qt|gallon|lit(?:er|re)))(?![\p{L}\p{N}])|″)"#)
    static let multiplier = RegexCache.digitFirst(
        #"(?i)(?<![\p{L}\p{N}.,])[0-9]{1,2}[ \t]?(?:[x×](?![\p{L}\p{N}]|[ \t]*[0-9])|배(?![\p{L}\p{N}]))"#)
    static let multiplierHints = Keywords(["x", "×", "배"])
    static let tinWeight =
        #"(?i)(?<![\p{L}\p{N}.,])(?:(?:an?|one|two|three|une?|deux)[ \t]+)?[0-9]+(?:[.,][0-9]+)?[ \t-]?(?:kg|g|lbs?|pounds?|oz)[ \t-]+(?:loaf[ \t]+)?(?:tins?|pans?|mou?lds?|moules?|bannetons?)(?![\p{L}\p{N}])(?=[ \t]*(?:$|[^\p{L}\p{N} \t]|(?:and|or|then|lined|greased|buttered|oiled|dusted|with|for|at|on|until|to|et|ou|avec|pour)(?![\p{L}\p{N}])))"#
    static let tinHints = Keywords(["tin", "pan", "mold", "mould", "moule", "banneton"])
    static let loafWeight =
        #"(?i)(?<![\p{L}\p{N}.,]|[x×][ \t]{0,2})(?:(?:an?|one|two|three)[ \t]+)?[0-9]+(?:[.,][0-9]+)?[ \t-]?(?:kg|g|lbs?|pounds?|oz)[ \t-]+(?:loaf|loaves)(?![\p{L}\p{N}])(?=[ \t]*(?:$|[^\p{L}\p{N} \t]))"#
    static let loafHints = Keywords(["loaf", "loaves"])
    static let mouldWeight =
        #"(?i)(?<![\p{L}\p{N}])((?:moules?|bannetons?)(?:[ \t]+à[ \t]+\p{L}+)?[ \t]+(?:de[ \t]+)?)[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)(?![\p{L}\p{N}])"#
    static let mouldHints = Keywords(["moule", "banneton"])
    static let pieceWeight =
        #"(?i)(?<!\p{L})(?:ball(?:ed)?(?:[ \t]+up)?|scaled?|portion(?:ed)?)[ \t]+(?:at|@)[ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]*(?:kg|g|gr|grams?|oz)(?![\p{L}\p{N}])"#
    static let swapAmount =
        #"(?i)(?<!\p{L})((?:swap(?:s|ped|ping)?|replac(?:e[sd]?|ing)|substitut(?:e[sd]?|ing)|remplac(?:er|ez))(?!\p{L})[^0-9.]{0,20}?)[0-9]+(?:[.,][0-9]+)?[ \t]*(?:kg|g|gr|grams?|oz|ml)(?![\p{L}\p{N}])(?=[^,.;]{0,40}?(?<!\p{L})(?:of|with|for|de|par|avec)(?!\p{L}))"#
    static let ratios = RegexCache.digitFirst(#"(?<![0-9.,:])[0-9]+(?::[0-9]+){2,}(?![0-9]|:[0-9])"#)
    static let numericDates = RegexCache.digitFirst(
        #"(?<![0-9])(?:19|20)[0-9]{2}[ \t]?[./-][ \t]?[0-9]{1,2}[ \t]?[./-][ \t]?[0-9]{1,2}\.?(?![0-9])"#)
    static let shortDates = RegexCache.digitFirst(
        #"(?<![0-9.,-])[0-9]{2}([.-])(?:1[0-2]|0?[1-9])\1(?:3[01]|[12][0-9]|0?[1-9])(?![0-9.,-]|[ \t]*(?:%|kg|g|ml)(?![\p{L}\p{N}]))"#
    )
    static let slashDates = RegexCache.digitFirst(
        #"(?<![0-9/])[0-9]{1,2}/[0-9]{1,2}/(?:[0-9]{4}|[0-9]{2})(?![0-9/])"#)
    static let koreanDates = RegexCache.digitFirst(
        #"(?<![0-9])(?:(?:19|20)[0-9]{2}년[ \t]*)?[0-9]{1,2}월[ \t]*[0-9]{1,2}일|(?<![0-9])(?:19|20)[0-9]{2}년"#)
    static let weekNumbers = RegexCache.digitFirst(#"(?<![0-9.,])[0-9]{1,2}[ \t]*(?:주[ \t]?차|일[ \t]?차)"#)
    static let ordinals = RegexCache.digitFirst(
        #"(?i)(?<![\p{L}\p{N}.,])[0-9]{1,2}(?:st|nd|rd|th|er|ère|re|ème|[eè]me|e|nde?)(?![\p{L}\p{N}])"#)

    /// 시각 — "10시", "8시 반", "10 p.m.", "8:00 am", "오후 3시"
    static let clockWordSource =
        #"(?<![0-9.,:])(?:(?<![가-힣])(?:오전|오후)[ \t]*)?[0-9]{1,2}(?::[0-5][0-9])?[ \t]*(?:시(?:[ \t]*반)?(?=[^가-힣]|$|에|부터|까지|쯤|경|께)|[ap]\.?m\.?(?![\p{L}\p{N}]))"#
    static let clockWord = RegexCache.rewritten("(?i)(?=[0-9오])(?:" + clockWordSource + ")", from: "(?i)" + clockWordSource)
    /// 시:분만 적은 시각 — "21:30", "오후 9:30"
    static let clockHMSource =
        #"(?<![0-9.,:])(?:(?<![가-힣])(?:오전|오후)[ \t]*)?(?:[01]?[0-9]|2[0-3]):[0-5][0-9](?![0-9:]|[ \t]*(?:%|kg|㎏|g|ml)(?![\p{L}\p{N}]))"#
    static let clockHM = RegexCache.rewritten("(?=[0-9오])(?:" + clockHMSource + ")", from: clockHMSource)
    /// 두 시각 표기 가운데 먼저 나오는 것 (대소문자 무시)
    static let clockAny = "(?i)" + clockWordSource + "|" + clockHMSource
    static let clockHints = Keywords(["시", "am", "pm", "a.m", "p.m"])

    /// 시각(clockWord → clockHM 순)을 걷어낸 글
    static func stripClocks(_ line: String) -> String {
        var s = line
        // 시각 — "르방 (전날 밤 10시)", "본반죽 (아침 8시 반)", "Levain (10 p.m.)" (머리글의 시각을 재료 양으로 읽지 않게)
        s = quick(hasDigit(s) && mayContain(s, clockHints), s) { s.rxReplacingOccurrences(of: clockWord, with: "") }
        // 시:분만 적은 시각 — "Levain build (21:30)", "14:30 르방 투입", "오후 9:30" (am/pm 꼴을 먼저 걷어 "8:00 am"의 am이
        // 남지 않게). 두 칸 비율("1:10")도 걷히지만 양이 아니다 — "1:5:5"와 뒤에 단위가 붙은 수는 건드리지 않는다
        s = quick(hasDigit(s) && hasScalar(s, ":"), s) { s.rxReplacingOccurrences(of: clockHM, with: "") }
        return s
    }

    /// 시각이 적힌 줄인가 — 시각을 걷어 숫자가 없어진 줄은 일정 줄일 수 있다 (parse의 timed)
    static func hasClock(_ line: String) -> Bool {
        quick(hasDigit(line), false) { !same(stripClocks(line), line) }
    }

    /// 시각으로 시작하는 일정 줄인가 — "21:00 르방 빌드", "오전 8시 르방 밥주기", "금요일 밤 10시 …" (시각 앞은 두 낱말까지, 뒤에 글이 있다).
    /// 머리글 뒤에 붙인 때("[1차 르방] 아침 8시", "르방 (전날 밤 10시)")는 아니다
    static func startsWithClock(_ line: String) -> Bool {
        guard let m = quickMatch(hasDigit(line), { line.rxFirst(clockAny) }) else { return false }
        return letterWords(line.utf16Slice(0, m.index)) <= 2 && hasLetter(line.utf16Slice(m.end))
    }

    /// 시간·차수 표기 제거 — "실온 6시간 발효", "30분 휴지", "Pointage 3h30", "Apprêt 1 h 15", "1차 발효 3~4시간", "3회 폴딩" 같은 줄의 숫자가
    /// 그램으로 합산되지 않도록 한다 (르방 빌드 섹션에서 특히 치명적). 범위("3~4시간", "3-4 hours" — 대시는 붙여 쓴 것만)는 앞 수까지 지운다.
    /// 숫자가 앞서는 재료("50 초코칩", "20 분유", "4분할")는 시간이 아니고,
    /// 차·회·번·단(믹서 "1단")·세트 뒤에 다른 글자가 붙으면("1회분", "번데기", "1단계") 차수가 아니다.
    static func stripDurations(_ line: String) -> String {
        quick(hasDigit(line), line) {
            var s = line
            s = quick(mayContain(s, durationHints), s) { s.rxReplacingOccurrences(of: durations, with: "") }
            s = stripClocks(s)
            s = quick(has(s, stageHints), s) { s.rxReplacingOccurrences(of: stageNumbers, with: "") }
            // 횟수 — "Stretch and fold 3 times", "4 sets of folds", "3 fois" (시각 "14:30 fold"의 분은 횟수가 아니다)
            s = quick(mayContain(s, repetitionHints), s) { s.rxReplacingOccurrences(of: repetitions, with: "") }
            return s
        }
    }

    static let durationHints = Keywords(["시간", "분", "초", "h", "min", "mn", "sec"])
    static let stageHints = Keywords(["차", "회", "번", "단", "세트"])
    static let repetitionHints = Keywords(["time", "set", "fold", "turn", "round", "fois", "rabat", "tour"])
    static let durations = RegexCache.digitFirst(
        #"(?i)(?<![0-9])(?:[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]+(?:[.,][0-9]+)?[ \t]*(?:시간|분(?!유|당|말|할)|초(?!코|콜)|hours?|hrs?|heures?|h(?:[ \t]?[0-5][0-9](?![0-9]))?|minutes?|mins?|mn|seconds?|secs?)(?![A-Za-z])"#
    )
    static let stageNumbers = RegexCache.digitFirst(
        #"(?<![0-9.,])(?:[0-9]{1,2}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{1,2}[ \t]*(?:차|회차?|번째?|단|세트)(?=[^가-힣A-Za-z0-9]|$|에[ \t]|씩|발효|반죽|폴딩|접기|펀칭|성형|휴지|믹싱|오토리즈)"#
    )
    static let repetitions = RegexCache.digitFirst(
        #"(?i)(?<![0-9.,:])(?:[0-9]{1,2}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{1,2}(?:[.,][0-9])?[ \t]*(?:times?|sets?|folds?|turns?|rounds?|fois|rabats?|tours?)(?![\p{L}\p{N}])"#
    )

    /// 앞 조각(head)의 양을 괄호 속에 나눠 적은 조각인가 — 괄호 밖에 양이 없고 괄호 속 무게를 더하면 앞 조각의 양이다
    static func isBreakdown(_ head: String, _ piece: String) -> Bool {
        if !hasScalar(piece, "(") || hasOuterAmount(piece) { return false }
        let inner = numberTokens(in: piece).filter { $0.kind == .mass }
        guard inner.count >= 2, let whole = pickGrams(head) else { return false }
        return abs(inner.reduce(0) { $0 + $1.value } - whole) < 1e-6
    }

    /// 한 줄에 쓴 르방 먹이 (feedLine)
    enum Feed {
        /// 빌드의 조각들
        case build([String])
        /// 내역을 함께 적은 르방 조각 하나
        case levain(String)
    }

    /// 한 줄에 쓴 르방 먹이를 가린다 — 양이 적힌 조각이 르방(종)과 밀가루·물뿐이고 밀가루와 물의 양이 같다 (1:1:1, 1:2:2, 1:5:5 —
    /// 반죽은 물이 밀가루보다 적다): "Feed starter 20g + 40g flour + 40g water", "21:00 starter 20g + flour 40g + water 40g", "The night
    /// before, mix 15g starter with 45g flour and 45g water". 그런 줄이면 빌드의 조각들(build)을 돌려주고, 르방의 양이 나머지의 합
    /// 이상이면 그 양이 르방이고 나머지는 그 내역이라("100g starter fed with 40g flour and 40g water", "Levain 100g = 20g starter + 40g
    /// flour + 40g water") 르방 조각 하나(levain)만 돌려준다. 아니면 nil
    static func feedLine(_ parts: [String]) -> Feed? {
        let items = parts.filter { hasAmount(numberTokens(in: $0)) }
        // 종의 양을 적지 않은 먹이 — 양 없는 르방 조각 뒤에 밀가루와 물만 같은 양으로 적었다 ("Feed the starter with 50g flour and 50g
        // water", "my starter was fed with 50g flour and 50g water")
        if items.count == 2, parts.contains(where: { !hasAmount(numberTokens(in: $0)) && matchesLevain($0) }) {
            let kinds: [IngredientKind?] = items.map { ingredientKind($0) }
            let grams: [Double] = items.map { pickGrams($0) ?? 0 }
            func fedItem(_ i: Int) -> Bool { (kinds[i] == .flour || kinds[i] == .water) && grams[i] > 0 }
            let fed = kinds[0] != kinds[1] && fedItem(0) && fedItem(1)
            return fed && abs(grams[0] - grams[1]) <= grams[0] * 0.005 ? .build(items) : nil
        }
        if items.count < 3 { return nil }
        var levain = 0.0
        var flour = 0.0
        var water = 0.0
        var seed: String?
        var most = 0.0
        for item in items {
            let kind = ingredientKind(item)
            let grams = pickGrams(item) ?? 0
            guard kind == .levain || kind == .flour || kind == .water, grams > 0, !contains(item, bassinageKeywords) else {
                return nil
            }
            switch kind {
            case .levain:
                levain += grams
                if grams > most { (seed, most) = (item, grams) }
            case .flour: flour += grams
            default: water += grams
            }
        }
        guard let seed, flour > 0, abs(flour - water) <= flour * 0.005 else { return nil }
        return most >= levain - most + flour + water ? .levain(seed) : .build(items)
    }

    /// 이름이 붙은 양인가 — "물 15g", "10 grams of salt" ("50g"만 있으면 아니다)
    static func isNamedAmount(_ part: String) -> Bool {
        hasAmount(numberTokens(in: part)) && hasLetter(ingredientName(from: part))
    }

    /// 이름을 이루는 낱말 — 글자가 든 토막 ("T65", "강력분", "d'eau"). "+"·"/" 같은 기호만으로는 이름이 아니다
    static let runWord = #"(?=[^\s]*\p{L})[^\s0-9(][^\s]*"#
    static let runUnit = #"(?:[ \t]?(?:%|(?:\#(massUnits))(?![\p{L}\p{M}\p{N}_])))?"#
    /// 이름이 앞에 오는 꼴은 양 뒤에 조사가 붙기도 한다 — "강력분 300g에 물 210g"
    static let runUnitKo = #"(?:[ \t]?(?:%|(?:\#(massUnits))(?![A-Za-z0-9_])))?(?:에|을|를|과|와|으로|로|이랑|랑|하고)?"#
    static let runNameFirst =
        #"(?i)[ \t]*((?:\#(runWord)[ \t]+)+?[0-9]+(?:[.,][0-9]+)?\#(runUnitKo)(?:[ \t]*\([^()]*\))?)(?=[ \t]|$)"#
    static let runAmountFirst =
        #"(?i)[ \t]*([0-9]+(?:[.,][0-9]+)?\#(runUnit)(?:[ \t]+\#(runWord))+?)(?=[ \t]+[0-9]|[ \t]*$|[ \t]+[^\p{L}\p{N} \t(])"#

    /// 한글 바로 뒤의 수 자리 (splitRun) — 앞보기를 먼저 본다 (뒤보기를 자리마다 돌리지 않게)
    static let hangulDigit = RegexCache.rewritten(#"(?=[0-9])(?<=[가-힣])"#, from: #"(?<=[가-힣])(?=[0-9])"#)
    /// 줄 머리의 홀로 선 기호, 홀로 선 쌍점·줄표, 빈 괄호 (splitRun)
    /// (원래 패턴(from)과 같은 뜻으로 고쳐 쓴 것 — 뒤보기로 시작하는 갈래는 그 갈래의 첫 글자를 앞보기로 먼저 본다. 공백이 길게 이어진 줄에서
    /// 자리마다 뒤보기를 돌리지 않게 한다)
    static let runFurniture = RegexCache.rewritten(
        #"^(?:[ \t]*[^\p{L}\p{N} \t()%/+=]+(?![^ \t]))+|(?=[:：])(?<![^ \t])[:：](?![^ \t])|(?=[–—-])(?<=\p{L}[ \t])[–—-](?![^ \t])|\[[ \t]*\]|\([ \t]*\)"#,
        from:
            #"^(?:[ \t]*[^\p{L}\p{N} \t()%/+=]+(?![^ \t]))+|(?<![^ \t])[:：](?![^ \t])|(?<=\p{L}[ \t])[–—-](?![^ \t])|\[[ \t]*\]|\([ \t]*\)"#)

    /// 공백만으로 이어 쓴 재료 — "강력분 500 물 350 르방 100 소금 10", "강력분 500g    물 350g", "500g flour 350g water 10g salt".
    /// 이름 + 양(또는 양 + 이름)이 줄 끝까지 되풀이될 때만 나눈다. 한 칸 띄움이면 밀가루·물·소금·르방이 둘 이상 있거나
    /// 조각마다 무게 단위가 붙어 있어야 하고, 칸을 벌려 쓴 표(두 칸 이상·탭)는 그대로 나눈다
    /// 칸을 벌려 쓴 줄 — 글자 사이의 두 칸 이상 공백이나 탭
    static let spacedTablePattern = #"\S(?:[ \t]{2,}|\t)\S"#

    /// spacedTable: 지금 나누는 줄의 원문이 칸을 벌려 쓴 줄인가 — parse가 줄마다 정한다 (전처리가 수를 걷어 낸 자리의 겹친 공백과
    /// 가리려고. 웹은 모듈 변수)
    static func splitRun(_ line: String, spacedTable: Bool = true) -> [String] {
        // 양이 둘 이상이어야 나눌 것이 있다 — 양 하나에 %가 이어지는 줄("밀가루 500g에 물 75%", "1kg flour 70% water 2% salt")도 본다
        let tokens = numberTokens(in: line)
        let amounts = tokens.filter({ $0.kind == .mass || $0.kind == .bare }).count
        let rates = amounts == 1 && tokens.contains { $0.kind == .percent }
        if amounts < 2 && !rates { return [line] }
        // 한글 이름에 수를 붙여 쓴 메모("밀가루500 물375 르방100 소금10")는 띄어 쓴 것과 같이 나누고, 줄 머리에 홀로 선 기호("- 강력분
        // 300g 물 210g", "✔ 300g bread flour …")와 홀로 선 쌍점·줄표("나 : 강력분 300g …", "오토리즈 — 강력분 500g과 물 340g"), 시각을 걷고
        // 남은 빈 괄호("[]")는 건너뛴다
        let spaced = line.rxReplacingOccurrences(of: hangulDigit, with: " ")
            .rxReplacingOccurrences(of: runFurniture, with: " ")
        // 양이 앞에 오는 꼴은 줄 머리의 짧은 라벨("Me: 300g bread flour 210g water …") 뒤에서 시작한다
        let label = spaced.rxFirst(#"^[^0-9:]{0,20}:[ \t]*(?=[0-9])"#)?.length ?? 0
        let length = spaced.utf16.count
        for re in [runNameFirst, runAmountFirst] {
            let start = re == runAmountFirst ? label : 0
            let run = spaced.rxStickyRun(re, at: start)
            var groups = run.map { $0.group(1) ?? "" }
            let at = run.last?.end ?? start
            if groups.count < 2 { continue }
            // 양 하나와 %들 — 양이 밀가루의 것이고 나머지가 모두 %만 적은 물·소금·르방이거나 반죽의 수분율일 때만 나눈다
            if rates {
                let rest = groups.filter { !hasAmount(numberTokens(in: $0)) }
                let flour = groups.first { hasAmount(numberTokens(in: $0)) }
                if trim(spaced.utf16Slice(min(at, length))).isEmpty, let flour, coreKind(flour) == .flour,
                    rest.allSatisfy({ (flourPercent($0) != nil && coreKind($0) != nil) || hydrationNote($0) != nil })
                {
                    return groups
                }
                continue
            }
            let core = groups.filter(isCoreIngredient).count
            // 마지막 재료 뒤에 수 없이 붙은 끝말("… 버터 30g 넣고 반죽해주세요", "… 소금10 구웠어요!!")은 그 재료에 딸린 말이다 — 재료
            // 이름이 남았으면("Me: 300g bread flour 210g water 60g starter 6g salt") 양이 앞에 오는 꼴이다
            let tail = trim(spaced.utf16Slice(min(at, length)))
            // 조각마다 무게 단위가 붙어 있는가 — 조사가 붙은 단위("소금 6g과 이스트 3g을")도 단위다
            let weighed = groups.allSatisfy { g in numberTokens(in: g).contains { $0.kind == .mass || $0.written } }
            // 목록 뒤에 기호를 앞세우거나 수분율만 적은 덧말("… 소금6 👉 수분율 75%", "… salt 10g - 75% hydration", "… ✨ 통밀 조금 섞어도
            // 좋아요")은 양이 없으면 따로 떼어 둔다 — 그 수 때문에 목록을 통째로 놓치지 않게
            let remark =
                !tail.isEmpty && !hasAmount(numberTokens(in: tail))
                && (tail.rxTest(#"^[^\p{L}\p{N} \t(]"#) || hydrationNote(tail) != nil)
            if remark, core >= 2 || weighed, groups.count >= 3 { return groups + [tail] }
            if !tail.isEmpty, hasDigit(tail) || (groups.count < 3 && core < 2 && !weighed) || ingredientKind(tail) != nil {
                continue
            }
            if core >= 2 || (spacedTable && line.rxTest(spacedTablePattern)) || weighed {
                if !tail.isEmpty { groups[groups.count - 1] += " " + tail }
                return groups
            }
        }
        return [line]
    }

    /// 둘 중 하나를 고르는 말 — "7g instant yeast or 21g fresh yeast", "10 g de levure fraîche ou 4 g de levure sèche", "이스트 3g 또는 생이스트 9g"
    static let altWord = #"(?:or|ou|또는|혹은|아니면)"#
    static let altLead = #"(?i)^[^\p{L}\p{N}]*\#(altWord)(?![\p{L}\p{N}])"#
    static let altInside = #"(?i)(?<![\p{L}\p{N}])\#(altWord)(?![\p{L}\p{N}])"#
    static let altHints = Keywords(["or", "ou", "또는", "혹은", "아니면"])

    /// 고르는 표기는 앞의 것만 읽는다 (둘을 더하지도, 뒤의 양을 앞 재료의 양으로 읽지도 않게) — 조각마다 본다: 고르는 말의 앞과 뒤에 모두
    /// 양이 있으면 앞만 남기고("Starter 100g or 2g instant yeast" → "Starter 100g"), 양이 적힌 조각 뒤에서 고르는 말로 시작하는 조각은
    /// 버린다("Salt 10g, or 12g kosher salt"). 괄호로 덧붙인 것("생이스트 9g (또는 인스턴트 3g)")은 괄호째 걷는다. 이름을 고르는 말
    /// ("Honey or sugar 20g", "20g honey or maple syrup")은 그대로다
    static func dropAlternative(_ line: String) -> String {
        if !test(line, altInside, altHints) { return line }
        let text = dropParens(line) { inner in inner.rxTest(altLead) ? "" : nil }
        let (pieces, separators) = splitOutside(text, segmentSeparator)
        var out = ""
        // 바로 앞 조각에 양이 있었는가
        var amount = false
        for (i, piece) in pieces.enumerated() {
            if amount, piece.rxTest(altLead) { continue }
            let (parts, words) = splitOutside(piece, altInside)
            var head = parts[0]
            var k = 1
            while k < parts.count {
                // 뒤 조각부터 본다 — 늘어나는 앞 조각의 수를 조각마다 다시 읽지 않게 (고르는 말이 길게 이어진 줄)
                if hasAmount(numberTokens(in: parts[k])), hasAmount(numberTokens(in: head)) {
                    // 버린 쪽에만 적힌 재료 이름은 남긴 쪽에 붙인다 — "7g instant or 21g fresh yeast" → "7g instant yeast"
                    if ingredientKind(head) == nil,
                        let noun = ingredientName(from: parts[k]).rxAll(#"[\p{L}\p{M}'’-]+"#).map(\.text).first(where: {
                            ingredientKind($0) != nil
                        })
                    {
                        head += " " + noun
                    }
                    break
                }
                head += words[k - 1] + parts[k]
                k += 1
            }
            out += (i > 0 ? separators[i - 1] : "") + head
            amount = hasAmount(numberTokens(in: head))
        }
        return out
    }

    /// 한 줄에 이스트를 두 번 적었으면 고르는 표기다 — "7g instant yeast / 21g fresh yeast" (앞의 것만 읽는다)
    static func firstYeast(_ parts: [String]) -> [String] {
        var seen = false
        return parts.filter { part in
            let yeast = ingredientKind(part) == .yeast && hasAmount(numberTokens(in: part))
            let repeated = yeast && seen
            seen = seen || yeast
            return !repeated
        }
    }

    /// 짝이 맞는 괄호 밖의 구분자(separator가 맞는 자리)에서 나눈다 — 괄호 안의 구분자는 부연이다.
    /// found: 나눈 자리의 구분자 (차례로). accept가 false를 돌려준 자리에서는 나누지 않는다
    static func splitOutside(_ line: String, _ separator: String, accept: ((Int) -> Bool)? = nil) -> (
        parts: [String], found: [String]
    ) {
        let spans = parenSpans(line)
        var parts: [String] = []
        var found: [String] = []
        var from = 0
        var k = 0
        for m in line.rxAll(separator) {
            while k < spans.count, spans[k].1 < m.index { k += 1 }
            if k < spans.count, spans[k].0 < m.index { continue }
            if let accept, !accept(m.index) { continue }
            parts.append(line.utf16Slice(from, m.index))
            found.append(m.text)
            from = m.end
        }
        parts.append(line.utf16Slice(from))
        return (parts, found)
    }

    /// 문장이 끝나는 자리 — 낱말 뒤의 마침표·느낌표·물음표와 공백, 그 뒤가 글자다 ("…rest for 30 minutes. Then add …", "…섞어주세요. 30분
    /// 뒤에 …" — 시간을 걷어 낸 자리의 공백은 건너 본다)
    static let sentenceEnd = #"(?<=[\p{L}\p{N})][ \t]{0,2})[.!?]+[ \t]+(?=\p{L})"#
    /// 점을 찍어 쓰는 단위·줄임말과 한 글자 — 그 뒤의 점은 문장의 끝이 아니다 ("500 gr. de farine", "1 tsp. salt", "c. à s.")
    static let dottedWord =
        #"(?i)(?:^|[^\p{L}\p{N}])(?:\p{L}|kg|gr?|ml|cl|dl|oz|lbs?|tsp|tbsp|tbs|pkg|pkt|pk|pcs?|sach|env|approx|ca|min|sec|hrs?|no|vs|etc|ex)$"#

    /// 한 줄에 이어 쓴 문장들 — 문장마다 따로 조각을 낸다 (앞 문장의 재료와 뒤 문장의 재료가 한 조각에 섞이지 않게)
    static func sentences(_ line: String) -> [String] {
        guard hasScalar(line, ".") || hasScalar(line, "!") || hasScalar(line, "?"), line.rxTest(sentenceEnd) else {
            return [line]
        }
        let units = Array(line.utf16)
        return splitOutside(line, sentenceEnd) { at in
            units[at] != 0x2E || !line.utf16Slice(max(0, at - 8), at).rxTest(dottedWord)
        }.parts
    }

    /// '+' 뒤 조각이 이런 말로 시작하면 재료 이름이 아니라 때·쓰임이다 — "+ 50g after autolyse", "+ 25g to dissolve the salt", "+ 나중에 50g"
    static let plusWhen =
        #"(?i)^(?:(?:after|before|later|then|for|if|as|to|when|with|at|in|into|until|held|hold|après|avant|plus[ \t]+tard|pour|avec)(?![\p{L}\p{N}-])|나중|이후|따로)"#
    /// 앞 재료를 더 넣는다는 말 — 그 말뿐이거나 때·쓰임이 이어질 때만 ("+ 20g extra", "+ 50g reserved for later", "+ 추가 25g";
    /// "+ 20g extra virgin olive oil"은 다른 재료다). 1: 뒤에 남은 글
    static let plusMore =
        #"(?i)^(?:(?:extra|more|additional|reserved?|optional|supplémentaires?|en[ \t]+plus)(?![\p{L}\p{N}-])|(?:(?:추가|조절|여분|별도)[가-힣]{0,2}|더)(?![가-힣]))[ \t]*(.*)$"#
    /// '+' 뒤 조각의 양 앞에 놓이는, 재료 이름이 아닌 말 — "an additional 50g", "up to 50g more", "약 50g", "environ 50 g"
    static let plusLead =
        #"(?i)^(?:(?:an?|the|another|other|further|additional|extra|remaining|more|about|around|approx(?:imately)?\.?|roughly|maybe|perhaps|up[ \t]+to|약|대략|environ|encore|autres?)(?![\p{L}\p{N}])[ \t]*)+$"#
    /// 양을 잇는 자리 — '+'와, 양 앞에서 더한다는 말("Water 700g plus 50g later", "…, plus 50g with the salt", "물 700g 그리고 50g 더",
    /// "Water 700g and another 50g", "…, then 50g more after autolyse" — 앞의 쉼표까지. 말 뒤 가까이에 수가 있을 때만)
    static let plusSign =
        #"(?i)\+|(?:,[ \t]*)?(?<![\p{L}\p{N}])(?:plus|and[ \t]+another|then|플러스|추가로|그리고)(?![\p{L}\p{N}])(?=[ \t]+[^0-9,;:+|/·•]{0,24}[0-9])"#
    static let plusSignHints = Keywords(["plus", "another", "then", "플러스", "추가로", "그리고"])
    /// 양으로 끝나는 글 — "Water 350g", "Flour (500g)" (밀가루 등급 "T45"의 수는 아니다)
    static let amountEnd = #"(?i)(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?[ \t]{0,3}(?:\#(gramUnits))?[ \t]{0,3}\)?[ \t]{0,3}$"#
    /// 조건을 단 절 — "if using whole wheat flour", "when the flour is thirsty", "si la farine …" (줄 끝까지)
    static let conditionClause = #"(?i)(?<![\p{L}\p{N}])(?:if|when|unless|si|quand)(?![\p{L}\p{N}]).*$"#
    /// 덧셈 뒤에 적은 합계 — "강력분 300 + 통밀 200 = 500g"
    /// 원래 패턴(from)과 같은 뜻으로 고쳐 쓴 것 — 수와 그 뒤 공백을 되돌려 주지 않는다(되돌려 줘도 뒤의 단위·공백·줄 끝이 수를 받지
    /// 못해 같은 매치다). 수 뒤에 공백이 길게 이어진 줄에서 공백을 나누는 자리마다 다시 훑지 않게 한다 (웹 SUM_TOTAL은 BLANKS로 같은 뜻)
    static let sumTotal = RegexCache.rewritten(
        #"(?i)=[ \t]*[0-9]++(?:[.,][0-9]++)?+[ \t]*+(?:\#(gramUnits))?[ \t]*$"#,
        from: #"(?i)=[ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]*(?:\#(gramUnits))?[ \t]*$"#)

    /// 괄호 밖 양들의 앞뒤 — 첫 양 앞·마지막 양 뒤에 글자가 있는지와, 양만 모은 글
    static func amountShape(_ part: String) -> (before: Bool, after: Bool, amounts: String) {
        let outer = outsideParens(part)
        guard hasDigit(outer) else { return (false, false, "") }
        let found = outer.rxAll(nameAmount)
        guard let first = found.first, let last = found.last else { return (false, false, "") }
        return (
            hasLetter(outer.utf16Slice(0, first.index)), hasLetter(outer.utf16Slice(last.end)),
            found.map { trim($0.text) }.joined(separator: " ")
        )
    }

    /// 괄호 밖에 무게(또는 단위 없는 수)가 적혀 있는가 — "1 egg (50 g)"는 아니다
    static func hasOuterAmount(_ part: String) -> Bool {
        hasAmount(numberTokens(in: outsideParens(part)))
    }

    /// 양에 재료 이름 없이 때·쓰임만 적었는가 — "50g after autolyse", "25g (조절)", "20g extra", "나중에 50g", "반죽용 80g"
    static func isAmountNote(_ piece: String) -> Bool {
        let name = ingredientName(from: outsideParens(piece))
        if !hasLetter(name) || name.rxTest(plusWhen) || name.rxTest(#"^[가-힣]{1,4}용$"#) { return true }
        guard let more = name.rxFirst(plusMore) else { return false }
        let rest = more.group(1) ?? ""
        return rest.isEmpty || rest.rxTest(plusWhen)
    }

    /// '+' 뒤 조각이 새 재료가 아니라 앞 재료에 이어 쓴 양인가 — "Water 700g + 50g after autolyse", "물 325g + 25g (조절)",
    /// "Starter 100g + 20g extra". 바시나주 낱말이 있으면 바시나주, 반죽 밖에 쓴다고 밝혔으면("+ 20g for dusting") 따로 읽고,
    /// 아는 재료 이름이면("Flour 450g + 50g whole wheat") 그 재료다
    static func continuesAmount(_ head: String, _ piece: String, _ sign: String = "+") -> Bool {
        if contains(piece, bassinageKeywords) || hasAsideUse(piece) { return false }
        // 두 조각 모두 괄호 밖에 양이 있어야 더할 것이 있다 ("+ 1 egg (50 g)"는 다른 재료다)
        if !hasOuterAmount(head) || !hasOuterAmount(piece) { return false }
        // 때를 가리키는 말 뒤에 다른 재료의 이름이 오면 그 재료의 양이다 — "Water 350g, then 10 minutes later salt 10g". 조건을 단 절 속의
        // 이름("+ 20g if using whole wheat flour", "plus 25g more if your flour is thirsty")은 그 재료가 아니다
        let kind = ingredientKind(outsideParens(piece))
        let named = kind == nil ? nil : ingredientKind(outsideParens(piece).rxReplacingFirst(of: conditionClause, with: ""))
        if let named, named != ingredientKind(head) { return false }
        if isAmountNote(piece) { return true }
        // 앞 조각은 이름 뒤에 양("Water 700g")인데 이 조각은 재료 이름 없이 양 뒤에 모르는 말("50g second addition")이거나 양 앞이
        // 꾸밈말뿐이면("an additional 50g after autolyse", "약 50g", "another 50g with the salt") 이어 쓴 양이다
        let outer = outsideParens(piece)
        let (a, b) = (amountShape(head), amountShape(piece))
        if kind != nil || !a.before || a.after { return false }
        // 말로 이은 조각("…, then 20g olive oil")의 양 뒤 낱말은 새 재료의 이름이다
        return b.before ? trim(outer.utf16Slice(0, max(0, firstDigit(outer)))).rxTest(plusLead) : b.after && sign == "+"
    }

    /// 괄호 밖의 '+'로 이은 조각 — 이름 붙은 양이 둘 이상일 때만 나누고("소금 10g + 물 15g"), 이름 없이 이어 쓴 양은 앞 재료에
    /// 양만 붙인다 ("Water 700g + 50g after autolyse" → "Water 700g + 50g" — 덧붙인 말이 재료 종류를 바꾸지 않게).
    /// 더한 값과 같은 합계("… = 500g")는 양이 아니다
    static func plusParts(_ text: String) -> [String] {
        var part = text
        func amounts(_ s: String) -> [NumberToken] { numberTokens(in: s).filter { $0.kind == .mass || $0.kind == .bare } }
        func sum(_ tokens: [NumberToken]) -> Double { tokens.reduce(0) { $0 + $1.value } }
        if let total = quickMatch(hasScalar(part, "="), { part.rxFirst(sumTotal) }) {
            let added = amounts(part.utf16Slice(0, total.index))
            if added.count >= 2, let value = numberTokens(in: total.text).first?.value, abs(sum(added) - value) < 1e-6 {
                part = part.utf16Slice(0, total.index)
            }
        } else if hasScalar(part, "="), hasScalar(part, "+") {
            // 양 뒤에 그 내역을 덧셈으로 적었으면("르방 100g = 스타터 20 + 밀 40 + 물 40") 앞의 양만 읽는다
            let pieces = splitOutside(part, "=").parts
            let head = pieces[0]
            let (whole, rest) = (amounts(head), amounts(pieces.dropFirst().joined(separator: " ")))
            if whole.count == 1, rest.count >= 2, abs(sum(rest) - whole[0].value) < 1e-6 { return [head] }
        }
        guard hasScalar(part, "+") || mayContain(part, plusSignHints) else { return [part] }
        let (cut, found) = splitOutside(part, plusSign)
        // 말로 이은 자리(then·그리고 …)는 뒤 조각이 양일 때만 가른다 — 무게 단위가 붙었거나, 양 하나를 적은 아는 재료(첫 조각) 뒤의 단위
        // 없는 수가 아는 재료의 것이거나 때·쓰임만 적은 것이다 ("물 700 그리고 50 더"). 아니면 조리 문장의 이음말이다: 앞이 아는 재료의
        // 양이면 그 뒤는 덧붙인 말이라 떼고("100g starter then wait 30", "Starter 100 then shape and proof 2 more"), 아니면 한 문장으로
        // 둔다 ("bake 20 lid on then 25 lid off", "250 for 20 then 230 for 25")
        var plus = [cut[0]]
        var signs: [String] = []
        func namedOnce(_ x: String) -> Bool {
            let outer = outsideParens(x)
            let name = ingredientName(from: outer)
            let lead = trim(outer)
            let trimmedName = trim(name)
            return amounts(outer).count == 1 && hasLetter(name) && !hasMethodVerb(outer)
                && !quick(hasMethodWordKoHint(outer), false, { outer.rxTest(methodWordKo) })
                && !hasPastMethod(lead)
                && !quick(startsWithLatin(trimmedName), false, { trimmedName.rxTest(functionStart) })
                && !isAmountNote(x)
        }
        let known = cut.count > 1 && ingredientKind(cut[0]) != nil && hasOuterAmount(cut[0])
        let headed = known && amounts(outsideParens(cut[0])).count == 1
        var dropped = false
        for i in cut.indices.dropFirst() {
            let worded = hasLetter(found[i - 1])
            let weighed = numberTokens(in: cut[i]).contains { $0.kind == .mass || $0.written }
            // 양 하나에 이름이 붙은 조각 둘을 더한다는 말로 이었으면 두 재료다 ("우유 200 그리고 버터 30", "Raisins 100 plus walnuts 80") —
            // 조리 낱말이 없을 때만. then은 차례를 잇는 말이기도 해서("covered 20 then uncovered 25"), 뒤 조각이 아는 재료이거나 아는 재료
            // 뒤에서 양이 이름보다 먼저 올 때만이다 ("butter 50 then egg 1", "water 300 then 30 oil"; "water 350 then wait 30"은 아니다)
            let paired =
                worded && !weighed && namedOnce(plus[plus.count - 1]) && namedOnce(cut[i])
                && (!found[i - 1].rxTest("(?i)then") || ingredientKind(cut[i]) != nil
                    || (known && !amountShape(cut[i]).before))
            if worded, !weighed, !paired,
                !(headed && hasOuterAmount(cut[i]) && (ingredientKind(cut[i]) != nil || isAmountNote(cut[i])))
            {
                // (%나 스푼만 적은 조각 "500g of flour plus 75% water"는 떼지 않는다 — 다른 재료다)
                if known, plus.count == 1, hasAmount(numberTokens(in: cut[i])) {
                    dropped = true
                } else {
                    plus[plus.count - 1] += found[i - 1] + cut[i]
                }
            } else {
                plus.append(cut[i])
                signs.append(found[i - 1])
            }
        }
        if plus.filter(isNamedAmount).count < 2 {
            // 이름 붙은 양 뒤에 말로 이어 쓴 이름 없는 양("Water 180g plus 20g", "물 700g, 추가로 50g")은 '+'로 이어 쓴 것과 같이 읽는다
            let more = plus.dropFirst()
            if !more.isEmpty, !hasScalar(part, "+"), isNamedAmount(plus[0]),
                more.allSatisfy({ hasOuterAmount($0) && !isNamedAmount($0) })
            {
                return [trimEnd(plus[0]) + " + " + more.map { amountShape($0).amounts }.joined(separator: " + ")]
            }
            return dropped && more.isEmpty ? [plus[0]] : [part]
        }
        var out: [String] = []
        // 조각마다 이어 쓴 양 — 앞 조각의 글은 그대로 두고 끝에 한 번만 붙인다 (길게 이어 쓴 줄에서도 글 길이만큼만 걸리게)
        var added: [[String]] = []
        // 바로 앞의 이름 붙은 양 (out의 자리)
        var head = -1
        for (i, x) in plus.enumerated() {
            if head >= 0, hasOuterAmount(x), !isNamedAmount(x) || continuesAmount(out[head], x, signs[i - 1]) {
                added[head].append(amountShape(x).amounts)
                continue
            }
            if isNamedAmount(x) { head = out.count }
            out.append(x)
            added.append([])
        }
        return out.enumerated().map { i, x in
            added[i].isEmpty ? x : trimEnd(x) + " + " + added[i].joined(separator: " + ")
        }
    }

    /// 조각 사이의 구분자 — 쉼표(뒤가 이어 쓴 양이면 아니다: ", plus 50g …"), 띄어 쓴 &, 슬래시(분수 "1/2"와 "500g / 17.6 oz"는 아니다), 세로줄(|·⎮)·가운뎃점·쌍반점, 글 뒤에 와서
    /// 양이 적힌 다음 조각을 여는 이모지("…저장해두세요📌 강력분 250g", "강력분 500g ✔️ 물 350g" — 줄 머리의 이모지와 ®·™ 같은
    /// 글자꼴 기호는 아니다), 수 앞의 and·et·with·avec (바로 앞이 수면 아니다 — 앞보기 둘은 공백이 길게 이어진 줄에서 그
    /// 첫머리만 보게 한다. 밀가루 등급의 수는 양이 아니라 괜찮다: "400 g de farine T80 avec 300 g d'eau", "tipo 00 with 300g water")
    /// (원래 패턴(from)과 같은 뜻으로 고쳐 쓴 것 — 뒤보기로 시작하는 갈래마다 그 갈래의 첫 글자를 앞보기로 먼저 보고, and·with 갈래는
    /// 공백 묶음의 한가운데(앞 두 글자가 수 아닌 글자와 공백)에서 바로 넘긴다 — 네 뒤보기는 모두 그 자리에서 맞지 않는다. and·with 앞의
    /// 공백은 되돌려 주지 않는다. 공백이 길게 이어진 줄에서 자리마다 뒤보기 일곱 번을 돌리지 않게 한다)
    static let segmentSeparator = RegexCache.rewritten(
        #"(?i),(?=\s)(?![ \t]*(?:plus|then|플러스|추가로)[ \t]+[^0-9,;:+|/·•]{0,24}[0-9])|(?=/)(?<![0-9]|(?:oz|ounces?|lbs?|pounds?|cups?)[ \t]{0,2})/(?![ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]?(?:oz|ounces?|lbs?|pounds?|cups?|fl\.?[ \t]?oz|fluid[ \t]+ounces?|pints?)(?![\p{L}\p{N}]))|(?=/)(?<!(?:oz|ounces?|lbs?|pounds?|cups?)[ \t]{0,2})/(?![0-9])(?![ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]?(?:oz|ounces?|lbs?|pounds?|cups?|fl\.?[ \t]?oz|fluid[ \t]+ounces?|pints?)(?![\p{L}\p{N}]))|[|⎮·•;]|(?<=[ \t])&(?=[ \t])|(?=[\p{Emoji_Presentation}\p{Extended_Pictographic}])(?<=[\p{L}\p{N}!?.)][ \t]{0,2})(?:\p{Emoji_Presentation}|\p{Extended_Pictographic}\uFE0F)+(?=[ \t]+[\p{L}\p{N}])|(?=[ \t])(?<![^0-9][ \t])(?:(?<![0-9 \t])|(?<=[0-9][ \t])|(?<=\p{L}[0-9]{1,3})|(?<=(?:type|tipo)[ \t][0-9]{2,3}))[ \t]++(?:and|et|with|avec)[ \t]+(?=[0-9])"#,
        from: #"(?i),(?=\s)(?![ \t]*(?:plus|then|플러스|추가로)[ \t]+[^0-9,;:+|/·•]{0,24}[0-9])|(?<![0-9]|(?:oz|ounces?|lbs?|pounds?|cups?)[ \t]{0,2})/(?![ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]?(?:oz|ounces?|lbs?|pounds?|cups?|fl\.?[ \t]?oz|fluid[ \t]+ounces?|pints?)(?![\p{L}\p{N}]))|(?<!(?:oz|ounces?|lbs?|pounds?|cups?)[ \t]{0,2})/(?![0-9])(?![ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]?(?:oz|ounces?|lbs?|pounds?|cups?|fl\.?[ \t]?oz|fluid[ \t]+ounces?|pints?)(?![\p{L}\p{N}]))|[|⎮·•;]|(?<=[ \t])&(?=[ \t])|(?<=[\p{L}\p{N}!?.)][ \t]{0,2})(?:\p{Emoji_Presentation}|\p{Extended_Pictographic}\uFE0F)+(?=[ \t]+[\p{L}\p{N}])|(?:(?<![0-9 \t])|(?<=[0-9][ \t])|(?<=\p{L}[0-9]{1,3})|(?<=(?:type|tipo)[ \t][0-9]{2,3}))[ \t]+(?:and|et|with|avec)[ \t]+(?=[0-9])"#)
    /// 앱 배합표 액체 행의 수분 표기 — "· 수분 88.0%", "· water 90.0%" (가운뎃점 뒤의 조각. 붙여넣기에서 바뀐 공백도 받는다)
    static let waterNote = #"(?i)^[^\p{L}\p{N}]{0,4}(?:수분|water)[^\p{L}\p{N}]{0,4}[0-9]+(?:\.[0-9]+)?[^\p{L}\p{N}]{0,4}%"#
    /// %로 시작하는 조각 — "100% hydration 100g", "12 percent protein"
    static let leadingPercent = #"(?i)^[0-9]+(?:[.,][0-9]+)?[ \t]*(?:%|\#(pctWords))"#

    /// 반죽의 수분율을 가리키는 말 — "수분율", "가수율", "수화율", "hydration", 프랑스어 줄임말 "TH" (대문자로 쓴 것만)
    static let hydrationWord = #"(?i)수분|(?<!후)가수|수화율|hydrat"#
    static let hydrationHints = Keywords(["수분", "가수", "수화율", "hydrat"])
    static let hydrationTH = #"(?<![\p{L}\p{N}])TH(?![\p{L}\p{N}])"#
    static func namesHydration(_ text: String) -> Bool {
        test(text, hydrationWord, hydrationHints) || quick(includes(text, "TH"), false) { text.rxTest(hydrationTH) }
    }
    /// %만 적은 줄의 이름이 재료가 아니라 통계인 것 — 비율·양을 가리키는 이름("손실률", "Extraction 85%", "Ash 0.55%", "Gluten 12%",
    /// "Fermentation 75%")
    static let statName =
        #"(?i)[율률]$|비율$|^(?:extraction|ash|cendres|gluten|protein|protéines|(?:bake[ \t]+)?loss|perte|fermentation|taux(?:[ \t].*)?)$"#
    /// 수분율·사전발효 밀가루 비율과 발효·굽기의 상태를 가리키는 말 — 그 옆의 %는 재료의 양이 아니라 통계다 ("수분율 75%", "PFF 20%",
    /// "Rise 50%", "1차 발효 50%", "습도 85%")
    static let ratioWord = hydrationWord
        + #"|pre-?fermented[ \t]+flour|(?<![\p{L}\p{N}])(?:pff|rise[nsd]?|proof(?:ed|ing)?|volume|humidit[yé]|steam)(?![\p{L}\p{N}])|발효|부피|습도"#

    /// 반죽의 수분율을 밝힌 말의 % (없으면 nil) — "78% hydration", "수분율 75%", "1kg flour at 70% hydration". 르방의 수분율은 아니다
    static func hydrationNote(_ line: String) -> Double? {
        if !namesHydration(line) { return nil }
        var outer = outsideParens(line)
        // 밀가루의 양 뒤에 괄호로 적은 수분율도 반죽의 것이다 — "500g flour (75% hydration)"
        if !namesHydration(outer), coreKind(line) == .flour { outer = line }
        // 가운뎃점 뒤의 수분 표기("요거트 100 g · 수분 90%")는 그 재료의 수분 비율이다
        // 르방까지 넣은 총 수분율("총 수분율 70.1%", "Total hydration 75%", "Final hydration: 77.3%")은 넣는 물의 비율이 아니다
        if !namesHydration(outer) || matchesLevain(outer)
            || outer.rxTest(#"(?i)총|합계|최종|전체|total|final|overall"#)
            || (hasScalar(outer, "·") && outer.rxTest(#"(?i)·[^\p{L}\p{N}]{0,4}(?:수분|water)"#))
        {
            return nil
        }
        let rates = numberTokens(in: outer).filter { $0.kind == .percent }
        return rates.count == 1 ? rates[0].value : nil
    }

    /// 밀가루 대비 %만 적은 재료 줄의 % (아니면 nil) — 괄호 밖에 % 하나뿐이고 양이 없다: "75% water", "소금 2%", "르방 20% (수분율
    /// 100%)", "Olive oil 3%". 통계를 적은 말("100% hydration levain", "수분율 75%", "Prefermented flour: 9%", "Rise 50%")과 밀가루 줄
    /// ("강력분 100%")은 아니다. 재료 줄은 %가 이름의 앞이나 뒤에 온다 — 앞뒤에 모두 글이 있거나("Bulk until 50% rise", "부피 75% 증가할
    /// 때까지 발효") 조리 동사가 앞선 줄("Bulk ferment to 50% rise")은 조리 문장이다
    static func flourPercent(_ piece: String) -> Double? {
        let outer = outsideParens(piece)
        let tokens = numberTokens(in: outer)
        if tokens.count == 2 { return levainRates(piece)?.pct }
        guard tokens.count == 1, tokens[0].kind == .percent, !outer.rxTest(ratioWord),
            !quick(includes(outer, "TH"), false, { outer.rxTest(hydrationTH) })
        else { return nil }
        let shape = amountShape(outer)
        let lead = stripLeadingSymbols(outer)
        let at = max(0, firstDigit(lead))
        if lead.utf16Slice(0, at).rxTest(methodVerbInside) { return nil }
        // % 뒤에 서술어가 붙어도 % 앞이 물·소금·르방 이름이면 재료다 ("소금 2% 넣으시면 돼요")
        if shape.before && shape.after && coreKind(lead.utf16Slice(0, at)) == nil { return nil }
        let name = ingredientName(from: outer)
        // 통계 이름은 끝의 꾸밈(이모지·전각 공백 …)을 떼고 본다 ("손실률 3% 🔥", "Extraction 85% 🌾"). 물·소금·르방 낱말 하나의 비율은 그
        // 재료다 ("르방 비율 20%", "taux de sel 2 %" — "물 흡수율", "르방 팽창률", "taux de perte en eau"는 통계)
        let bare = withoutTrailingNonWord(name)
        return hasLetter(name) && !(bare.rxTest(statName) && !bare.rxTest(coreRatio))
            && ingredientKind(piece) != .flour ? tokens[0].value : nil
    }

    /// 물·소금·르방 낱말 하나의 비율 — "물 비율", "르방비율", "taux de sel", "taux d'eau" ("소금물 비율", "르방 내 물 비율"은 아니다)
    /// (웹 CORE_RATIO)
    static let coreRatio = #"(?i)^(?:(?:물|소금|르방)[ \t]*비율|taux[ \t]+(?:de[ \t]+|d['’][ \t]*)(?:eau|sel|levain))$"#

    /// 끝의 글자·숫자가 아닌 것들을 걷어낸 글 (웹 `replace(TRAILING_NONWORD, '')`) — 로마자·숫자·한글로 끝나면 걷을 것이 없다
    static func withoutTrailingNonWord(_ s: String) -> String {
        let plain: Bool
        switch s.unicodeScalars.last?.value ?? 0x30 {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xAC00...0xD7A3: plain = true
        default: plain = false
        }
        return quick(!plain, s) { s.rxReplacingOccurrences(of: #"(?<![^\p{L}\p{N}])[^\p{L}\p{N}]+$"#, with: "") }
    }

    /// 밀가루 대비 %와 수분율을 괄호 없이 함께 적은 르방 줄 — "20% levain at 100% hydration", "르방 20% 수분율 100%", "Levain 100%
    /// hydration 20%": 수분율 낱말에 붙은 %가 수분율이고 다른 하나가 밀가루 대비 %다. 아니면 nil
    static func levainRates(_ piece: String) -> (pct: Double, hydration: Double)? {
        let outer = outsideParens(piece)
        let tokens = numberTokens(in: outer)
        guard tokens.count == 2, tokens.allSatisfy({ $0.kind == .percent }), matchesLevain(outer) else { return nil }
        let marks = outer.rxAll("%").map(\.index)
        guard let word = quickMatch(mayContain(outer, hydrationHints), { outer.rxFirst(hydrationWord) }), marks.count == 2
        else { return nil }
        // 수분율을 두 번 말한 줄("Starter is 100% hydration, dough is 75% hydration")의 %는 둘 다 수분율이다
        if outer.utf16Slice(word.end).rxTest(hydrationWord) { return nil }
        // 로마자 낱말은 바로 앞에 %가 있으면("100% hydration") 그 %, 아니면 낱말 뒤의 첫 %("수분율 100%", "hydration: 100%")
        let before =
            word.text.rxTest(#"(?i)^h"#) && outer.utf16Slice(0, word.index).rxTest(#"%[ \t]*(?:d['’][ \t]*)?$"#)
        let own = before ? marks.filter { $0 < word.index }.count - 1 : (marks.firstIndex { $0 > word.index } ?? -1)
        return own < 0 ? nil : (tokens[1 - own].value, tokens[own].value)
    }

    /// 한 줄에 여러 재료를 쓰는 표기("강력분 500 / 물 350 / 소금 10") 분할.
    /// 그램 수량을 가진 조각이 2개 이상일 때만 분할을 채택한다 —
    /// "밀가루(강력/T65) 500g" 같은 줄은 그대로 둔다. 분수(1/2)의 /는 구분자가 아니다.
    /// 밀가루 대비 %만 적은 물·소금·르방 조각("500g flour, 75% water, 20% starter, 2% salt")도 수량을 가진 조각으로 센다.
    /// - 짝이 맞는 괄호 안의 구분자는 부연이다("300 g flour (tipo 0, W 320)") — 다만 괄호 밖에 양이 없고 괄호 하나 안에 재료가 둘
    ///   이상이면("오토리즈 (강력분 450g, 통밀 50g, 물 350g)") 그 괄호 안이 재료 목록이다. 괄호 앞 이름이 재료이고 괄호 속에 다른
    ///   종류의 재료가 없으면("Flour (400g bread, 100g whole wheat)", "물 (처음 300g, 나중에 50g)") 괄호 속은 그 재료의 내역이라,
    ///   이름 없는 첫 조각과 때·쓰임만 적은 뒤 조각에 그 이름을 붙인다
    /// - 미터법과 oz·lb를 나란히 적은 "500g / 17.6 oz"의 /는 구분자가 아니다
    /// - 수 앞의 and·et·with·avec("100 grams of starter and 10 grams of salt", "500g flour with 330g water")와 이름 붙은 양 사이의 +("소금 10g + 물 15g")도 나눈다
    static func splitSegments(_ line: String, spacedTable: Bool = true) -> [String] {
        let label = outsideParens(line)
        if !same(label, line), !hasAmount(numberTokens(in: label)) {
            for (a, b) in parenSpans(line) {
                let inner = splitFlat(line.utf16Slice(a + 1, b), spacedTable: spacedTable)
                let kinds = inner.filter(isNamedAmount).map(ingredientKind)
                if kinds.count < 2 { continue }
                // 괄호 앞이 재료 이름이고 괄호 속에 다른 종류의 재료가 없으면 그 재료의 내역이다 — 다른 재료가 섞여 있으면
                // ("Rye bread (300g rye flour, 200g water, 8g caraway seeds)") 앞의 글은 제목·머리글이다
                guard let kind = ingredientKind(label), !kinds.contains(where: { $0 != nil && $0 != kind }) else {
                    return inner
                }
                // 괄호 앞 이름은 첫 조각의 이름이고, 뒤 조각은 이름 없이 때·쓰임만 적었을 때("50g later") 같은 재료다
                var first = true
                return inner.map { x in
                    if !isNamedAmount(x) { return x }
                    let named = ingredientKind(x) == nil && (first || isAmountNote(x))
                    first = false
                    return named ? trim(label) + " " + trim(x) : x
                }
            }
        }
        return splitFlat(line, spacedTable: spacedTable)
    }

    /// 구분자가 있을 수 있는 줄인가 — 쉼표·빗금·세로줄·가운뎃점·쌍반점·&, and·et·with·avec, 이모지(로마자·한글·기본 기호 밖의 글자)
    static func maySeparate(_ line: String) -> Bool {
        for scalar in line.unicodeScalars {
            switch scalar.value {
            case 0x2C, 0x2F, 0x7C, 0x3B, 0x26, 0xB7, 0x2022, 0x23AE: return true
            case 0x00...0x7F, 0xAC00...0xD7A3: continue
            default:
                // 이모지일 수 있는 글자 (그림 글자·딩뱃·기호 영역과 그 밖의 드문 글자는 정규식에 맡긴다)
                if scalar.value >= 0x2000 { return true }
            }
        }
        return mayContain(line, separatorWords)
    }

    static let separatorWords = Keywords(["and", "et", "with", "avec"])

    /// 괄호 속 목록을 풀지 않고 구분자·'+'·공백으로만 나눈다
    static func splitFlat(_ text: String, spacedTable: Bool = true) -> [String] {
        // 괄호 속 목록의 고르는 표기도 앞의 것만 읽는다 — "Yeast (3g instant, or 9g fresh)"
        let line = dropAlternative(text)
        var separators: [String] = []
        var found: [String] = []
        for (i, sentence) in sentences(line).enumerated() {
            if i > 0 { separators.append(".") }
            let may = maySeparate(sentence)
            #if PARSER_CHECKS
            if !may, splitOutside(sentence, segmentSeparator).parts.count > 1 {
                ParserChecks.record("maySeparate: \"\(sentence)\"")
            }
            #endif
            if may {
                let (parts, seps) = splitOutside(sentence, segmentSeparator)
                found += parts
                separators += seps
            } else {
                found.append(sentence)
            }
        }
        // 나눈 자리 가운데 도로 붙이는 곳 (뒤에서부터 본다 — 도로 붙은 조각의 양은 앞 조각에 딸린다) —
        // - and·with 뒤가 %로 시작하는데 재료 이름이 없으면("starter with 100% hydration 100g", "flour with 12% protein 500 g")
        //   앞 재료를 꾸미는 말이다 ("flour with 70% water"의 물은 다른 재료다)
        // - 이모지 뒤 조각에 양이 없으면("르방 100g 🌾 뒤흐", "오늘의 빵 🍞 시골빵") 앞 글에 딸린 말이다
        // 배합의 기준이 되는 재료의 양을 적은 머리말("For", "Pour" + 양) 뒤의 쌍점도 조각을 가른다 — "Pour 1 kg de farine : 70 % d'eau, …",
        // "For 1kg flour: 70% water, …". 재료 줄의 쌍점("Flour 500g: 400g bread flour, 100g whole wheat")은 그 양의 내역·메모를 연다
        if let colonMatch = quickMatch(hasScalar(found[0], ":") || hasScalar(found[0], "："), { found[0].rxFirst(#"[:：][ \t]"#) }),
            colonMatch.index > 0
        {
            let colon = colonMatch.index
            let head = found[0].utf16Slice(0, colon)
            let rest = found[0].utf16Slice(colon + 1)
            func weights(_ text: String) -> [NumberToken] { numberTokens(in: text).filter { $0.kind == .mass || $0.written } }
            if let basis = head.rxFirst(#"(?i)^([^\p{L}\p{N}]*)(?:for|pour)[ \t]+(?=[0-9])"#),
                !weights(head).isEmpty, ingredientKind(head) != nil, hasDigit(found[0].utf16Slice(colon))
            {
                // 기준을 밝히는 머리말은 이름이 아니다
                found[0] = (basis.group(1) ?? "") + head.utf16Slice(basis.end)
                found.insert(rest, at: 1)
                separators.insert(":", at: 0)
            } else {
                // 재료의 양 뒤 쌍점에 그 내역을 적은 줄 — 뒤의 양을 더하면 앞의 양이고 다른 재료가 섞이지 않았다. 밀가루를 밀가루 이름들로 나눴으면
                // 내역을 읽고("Flour 500g: 400g bread flour, 100g whole wheat"), 아니면 앞의 양만 읽는다 ("Water 350g: 325g for autolyse, 25g
                // with the salt", "Levain 100g: 20g starter, 40g flour, 40g water")
                let whole = weights(head)
                let kind = whole.count == 1 ? ingredientKind(head) : nil
                let tail =
                    kind == nil
                    ? [] : ([rest] + found.dropFirst()).flatMap { splitOutside($0, #"\+"#).parts }.filter { !weights($0).isEmpty }
                let shares = tail.map { ingredientKind($0) }
                let restKind = ingredientKind(rest)
                if tail.count >= 2,
                    abs(tail.reduce(0.0) { $0 + weights($1).reduce(0.0) { $0 + $1.value } } - whole[0].value) <= 1,
                    // (물의 내역에 낀 소금은 넣는 때를 적은 말이다 — "물 350g: 오토리즈 325g, 소금 넣을 때 25g")
                    shares.allSatisfy({ k in
                        k == nil || k == kind || (kind == .levain && (k == .flour || k == .water || k == .yeast))
                            || (kind == .water && k == .salt)
                    })
                {
                    if kind != .flour || shares.contains(where: { $0 != .flour }) { return [head] }
                    found[0] = rest
                } else if kind != nil,
                    flourPercent(rest) != nil || (restKind != nil && restKind != kind && hasAmount(numberTokens(in: rest)))
                {
                    // 쌍점 뒤가 다른 재료의 양이나 %면 따로 읽는다 — "Flour 500g: 350g water, 10g salt", "Flour 1kg: 70% water, 2% salt, 1% yeast"
                    found[0] = head
                    found.insert(rest, at: 1)
                    separators.insert(":", at: 0)
                } else if kind != nil, head.rxTest(amountEnd), !weights(rest).isEmpty,
                    restKind == nil || (tail.count == 1 && shares[0] == kind)
                {
                    // 양 바로 뒤의 쌍점 뒤가 다른 재료 없는 메모면 그 속의 양은 앞 양의 일부다 — "Water 350g: hold back 25g for the salt",
                    // "Water 375g: 25g held back", "Flour 500g: I use 100g whole wheat in it". 뒤 조각들에 양이 없으면 메모의 나머지다
                    // ("Water 350g: 300g now, rest later")
                    if found.dropFirst().allSatisfy({ !hasAmount(numberTokens(in: $0)) }) { return [head] }
                    found[0] = head
                }
            }
        }
        var joined = Set<Int>()
        var amount = false
        var i = found.count - 1
        while i > 0 {
            amount = amount || hasAmount(numberTokens(in: found[i]))
            let separator = separators[i - 1]
            // 양 없는 르방 낱말 뒤의 "100% water 100g"도 그 르방의 수분율과 양이다 ("starter with 100% water 100g")
            let qualifier =
                hasLetter(separator)
                ? found[i].rxTest(leadingPercent)
                    && (ingredientKind(found[i]) == nil
                        || (coreKind(found[i]) == .water && hasAmount(numberTokens(in: found[i]))
                            && coreKind(found[i - 1]) == .levain && !hasAmount(numberTokens(in: found[i - 1]))))
                : same(separator, "/")
                    // 이름 없는 양 뒤의 빗금 다음이 컵·온스로 적은 양이면 같은 양을 두 단위로 적은 것이다 — "40ml/1 1/2fl oz olive oil", "10g/1/4oz salt"
                    ? found[i].rxTest(#"^[ \t]*[0-9]"#) && !hasLetter(ingredientName(from: found[i - 1]))
                        && hasAmount(numberTokens(in: found[i - 1]))
                        && numberTokens(in: found[i]).first.map({ $0.kind == .measure || $0.imperial }) == true
                    : separator.rxTest(#"\p{Extended_Pictographic}"#) && !amount
            if qualifier { joined.insert(i) } else { amount = false }
            i -= 1
        }
        var pieces = [found[0]]
        for i in found.indices.dropFirst() {
            if joined.contains(i) {
                pieces[pieces.count - 1] += separators[i - 1] + found[i]
            } else {
                pieces.append(found[i])
            }
        }
        let parts = firstYeast(pieces.flatMap(plusParts).flatMap { splitRun($0, spacedTable: spacedTable) })
        // 조각이 하나면 줄 그대로다 — 이어 쓴 양을 붙인 조각("Water 700g + 50g")만 원문과 다르다
        if parts.count <= 1 { return parts }
        let numeric = parts.filter { hasAmount(numberTokens(in: $0)) }
        if numeric.count >= 2 { return parts }
        // 이름 붙은 양 옆의 %만 적은 물·소금·르방, 또는 그런 조각뿐인 줄("water 75%, starter 20%, salt 2%"). 이름 없는 양("Water 80% |
        // 400g")은 그 %와 같은 재료의 것이고, 제목에 붙인 통계("Country loaf — 75% hydration, 20% levain, 2% salt")는 재료가 아니다.
        // 가운뎃점 뒤의 수분 표기("요거트 100 g (10.0%) · water 90.0%")는 앱 배합표 액체 행의 것이라 %만 적은 물이 아니다
        let notes = found.indices.filter { $0 > 0 && same(separators[$0 - 1], "·") && found[$0].rxTest(waterNote) }.map {
            found[$0]
        }
        let rates = parts.filter { p in !notes.contains(where: { same($0, p) }) && flourPercent(p) != nil }
        let rated = rates.filter { coreKind($0) != nil }.count
        // 양 없이 %뿐인 줄은 조각마다 이름 붙은 % 하나여야 하고, 다른 재료(이스트·오일 …)가 섞였으면 물·소금·르방이 둘 이상이어야 한다
        // ("Water 70%, salt 2%, yeast 1%")
        let whole = rates.count == parts.count && (rated == parts.count || rated >= 2)
        return rated >= 1 && (numeric.count == 1 ? isNamedAmount(numeric[0]) : whole) ? parts : [line]
    }

    static let breakdownHints = Keywords(["flour", "water"])

    /// 앱 배합표의 르방 속 밀가루·물 행("  ↳ 속 밀가루  100.0 g  (PFF 9.1%)", "↳ Flour in levain …") —
    /// 르방 무게에 이미 들어 있다. OCR이 화살표를 놓쳐도 앱 라벨(Localization의 속 밀가루·속 물, 옛 영문
    /// "Flour inside" 포함)로 알아본다
    static func isLevainBreakdownRow(_ line: String) -> Bool {
        let t = trim(line)
        return t.unicodeScalars.first == "↳"
            || quick(includes(t, "속") || mayContain(t, breakdownHints), false) {
                outsideParens(t).rxTest(
                    #"(?i)(?<!\p{L})속\s*(?:밀가루|물)(?!\p{L})|(?<!\p{L})(?:flour|water)\s+in(?:side|\s+levain)(?!\p{L})"#)
            }
    }

    /// 조리 문장 — 무게 단위 없이 맨 숫자만 남은 줄이 조리 동사로 시작하거나("Shape into 2 boules",
    /// "Preheat Dutch oven to 500", "Enfournez 25") 조리 낱말 바로 뒤가 수이거나("오븐 250", "폴딩 3", "Oven 450") 조리 서술어로
    /// 끝나면("오븐 250 예열") 재료가 아니다. 줄 안 어디에나 있는 낱말로는 보지 않는다 —
    /// "Oven-dried tomatoes 50"·"오븐에 구운 호두 80"·"접기용 버터 250"은 재료다
    static let methodVerbs =
        #"bake|preheat|heat|shape|score|stretch|fold|knead|proof|add|mix|combine|rest|let|cover|uncover|place|transfer|remove|turn|reduce|lower|cool|dissolve|autolyse|bulk|refrigerate|retard|steam|slash|use|préchauff(?:er|ez)|enfourn(?:er|ez)|cuire|cuisson|façonn(?:er|ez)|laiss(?:er|ez)|ajout(?:er|ez)|mélang(?:er|ez)|four|vitesse"#
    static let methodLead = #"(?i)^(?:(?:then|and|next|now|finally)[ \t]+)?(?:\#(methodVerbs))(?![\p{L}\p{N}-])"#
    /// 공정을 가리키는 한국어 낱말 — 배합을 적은 문장 뒤의 문장에서 본다 ("…소금 20이에요. 오토리즈 30 후 믹싱")
    static let methodWordKoSource = #"오토리즈|믹싱|폴딩|접기|펀칭|발효|휴지|벤치|성형|예열|굽기|굽고|구워|오븐"#
    static let methodWordKo = methodWordKoSource
    static let methodWordKoHints = Keywords([
        "오토리즈", "믹싱", "폴딩", "접기", "펀칭", "발효", "휴지", "벤치", "성형", "예열", "굽기", "굽고", "구워", "오븐",
    ])
    static func hasMethodWordKoHint(_ s: String) -> Bool { has(s, methodWordKoHints) }
    /// 온도·시간을 적는 자리의 수 — "at 230", "@ 450", "à 240", 공정 낱말 바로 뒤의 수("오토리즈 30 후 믹싱")
    static let timedNumber =
        #"(?i)(?<![\p{L}\p{N}])(?:at|à)[ \t]+[0-9]|@[ \t]*[0-9]|^(?:"# + methodWordKoSource + #")[ \t]*[0-9]"#
    /// 줄 안의 조리 동사 — "salt, rest 30"의 30은 소금 양이 아니다
    static let methodVerbInside = #"(?i)(?<![\p{L}\p{N}-])(?:\#(methodVerbs))(?![\p{L}\p{N}-])"#
    static let methodLeadKo =
        #"^(?:오븐|예열|굽기|스팀)(?:은|는|을|를|이|가|도)?[^\p{L}\p{N}]*[0-9]|^뚜껑[ \t]*(?:덮고|닫고|열고|덮어|열어)[^\p{L}\p{N}]*[0-9]|(?<![가-힣])(?:폴딩|접기|펀칭)(?:은|는|을|를|이|가|도)?[^\p{L}\p{N}]*[0-9]"#
    /// 오븐 낱말 바로 뒤가 수인 줄 — "Oven 450", "Dutch oven 475, lid on 20"
    static let methodNoun = #"(?i)^(?:(?:dutch|the)[ \t]+)?oven[^\p{L}\p{N}]*[0-9]"#
    /// 온도 낱말 — "Dough temp 78", "Water temp 30", "반죽 온도 26", "Température de l'eau : 28" (줄 어디서나 본다).
    /// 온도 줄이 아닌 경우는 isTemperatureLine
    static let tempWord = #"(?i)(?<![\p{L}\p{N}])temp(?:erature|érature)?(?![\p{L}\p{N}])|온도"#
    /// "room temp(erature)" 뒤에 양이 온 재료 줄 — "Water at room temp 330", "Milk, room temperature 200",
    /// "Room temp water 325" (재료 낱말 뒤에 양). "If your room temp is above 26"은 온도 줄
    static let roomTemp = #"(?i)(?<![\p{L}\p{N}])room[ \t\u00A0\u202F\u3000-]+temp(?:erature)?(?![\p{L}\p{N}])"#
    static let temperedIngredient =
        #"(?i)(?<![\p{L}\p{N}])(?:water|milk|butter(?:milk)?|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}]).*?[0-9]"#
    static let temperedWord =
        #"(?i)(?<![\p{L}\p{N}])(?:water|milk|butter(?:milk)?|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}])"#

    /// 재료 낱말 뒤 어딘가에 수가 있는가 (웹 hasTemperedIngredient) — 첫 재료 낱말 뒤에 수가 없으면 그 뒤의 낱말 뒤에도 없으므로 첫
    /// 낱말만 본다 (temperedIngredient 정규식은 낱말마다 줄 끝까지 다시 훑어 재료 낱말이 길게 이어진 줄에서 글 길이의 제곱이 걸린다.
    /// 검증 빌드만 견준다)
    static func hasTemperedIngredient(_ lead: String) -> Bool {
        let fast = lead.rxFirst(temperedWord).map { hasDigit(lead.utf16Slice($0.end)) } ?? false
        #if PARSER_CHECKS
        if fast != lead.rxTest(temperedIngredient) { ParserChecks.record("temperedIngredient: \"\(lead)\"") }
        #endif
        return fast
    }

    static let bakeTail = #"(?:굽기|굽는다|굽습니다|구워요?|굽고|예열(?:하기|한다|해요)?)[^\p{L}\p{N}]*$"#
    /// 원래 패턴(from)과 같은 뜻으로 고쳐 쓴 것 — 공백 뒤 자리에서는 시작하지 않는다(그런 자리의 매치가 있으면 공백 앞 자리에서도
    /// 맞으므로 첫 매치는 같다). 앞에 공백이 길게 이어진 줄에서 자리마다 공백을 다시 훑지 않게 한다 (웹 FOLD_TAIL과 같은 패턴)
    static let foldTail = RegexCache.rewritten(
        #"(?<![ \t])(?:[ \t]*넣고)?[ \t]*(?:접기|폴딩)[^\p{L}\p{N}]*$"#,
        from: #"(?:[ \t]*넣고)?[ \t]*(?:접기|폴딩)[^\p{L}\p{N}]*$"#)
    /// 재료를 목적어로 받는 동사 — 뒤가 재료면 동사만 떼고 읽는다 ("Add walnuts 80", "Fold in 100 cheese", "Ajouter sel 10")
    static let addLead =
        #"(?i)^(?:(?:then|and|next|now|finally)[ \t]+)?(?:add|combine|dissolve|ajout(?:er|ez)|incorpor(?:er|ez)|(?:fold|stir|knead|mix|work)[ \t]+in)(?![\p{L}\p{N}-])[ \t]*:?[ \t]*"#
    /// 조리 동사 뒤에 와도 재료로 읽는 낱말 — 밀가루·물·소금·르방 말고 흔한 부재료 ("Cool butter 50", "Dissolve yeast 3")
    static let methodObjectKeywords = Keywords(
        milkWords + eggWords + [
            "butter", "버터", "beurre", "yeast", "이스트", "levure",
            "sugar", "설탕", "sucre", "oil", "오일", "huile", "honey", "꿀", "miel",
        ])
    /// 동사 바로 뒤가 이런 낱말이면 재료가 아니라 서술이다 ("Add to the bowl 2", "Mix in on low 5")
    static let functionStart =
        #"(?i)^(?:on|at|for|until|in|to|into|with|by|every|the|a|an|all|more|another|each|it|them|this|that|when|if|le|la|les|au|aux|dans|sur)(?![\p{L}\p{N}])"#
    /// 이어 쓰는 서술 — "르방 100g을 넣고 3분 믹싱", "물에 풀어", "소금을 녹여" ("소금 10 추가" 같은 약식 목록은 아니다)
    static let koClause = #"넣[고어은는]|넣는다|섞[고어은는]|풀어|녹[여이]|붓[고는]|부어"#
    /// 조리 낱말로 시작해 쌍점으로 끝나는 라벨 — "Autolyse:", "Bake day:", "Final mix:"
    static let methodLabel = #"^\p{L}+(?:[ \t]+\p{L}+)?[ \t]*:[ \t]*"#
    /// 스팀을 가리키는 낱말로 시작하는 줄
    static let steamLead = #"(?i)^(?:steam(?![\p{L}\p{N}-])|스팀|buée|vapeur)"#
    /// 지난 일로 적은 굽기 단계의 머리 — "baked 20 lid on …", "Preheated to 250, …"
    static let bakedLead = #"(?i)^(?:baked|preheated)(?![\p{L}\p{N}-])"#
    /// 섞었다는 말 바로 뒤에 양을 적은 머리 — "Mixed 500 flour, 350 water, …"
    static let pastMix = #"(?i)^(?:mixed|combined)[ \t]+(?=[0-9])"#
    /// 양 앞에서 그 양이 배합의 기준임을 밝히는 말 — "* based on 500g flour", "pour 500 g de farine", "For 1kg flour: 70% water, …"
    /// (그 양은 목록에 이미 적힌 양을 되풀이한 것이거나, 목록에 없으면 그 재료의 양이다)
    static let basisLead = #"(?i)(?<![\p{L}\p{N}])(?:based[ \t]+on|for|per|pour)[ \t]+(?:(?:every|each|chaque)[ \t]+)?$"#
    /// 양 뒤에서(또는 괄호 속에서) 그 양이 배합의 기준임을 밝히는 말 — "밀가루 1kg 기준", "배합표 (밀가루 1kg 기준)", "Formula (based on
    /// 1000g flour)". BASIS_LEAD와 같이 읽는다: 아래 목록이 같은 양(또는 그 합)을 적었으면 되풀이다
    static let basisMark = RegexCache.rewritten(
        #"(?i)[0-9][ \t]*+(?:kg|g|그램)(?:을|를)?[ \t]*+기준|(?=b)(?<![\p{L}\p{N}])based[ \t]+on[ \t]+[0-9]"#,
        from: #"(?i)[0-9][ \t]*(?:kg|g|그램)(?:을|를)?[ \t]*기준|(?<![\p{L}\p{N}])based[ \t]+on[ \t]+[0-9]"#)
    /// 단계 이름을 라벨로 쓴 줄 — "오토리즈: 강력분 500g + 물 350g", "믹싱 - 르방 100g, 소금 10g"
    static let stageLabelKo = #"^(?:오토리즈|믹싱)[ \t]*[:–—-]"#
    /// 재료의 일부를 남겨 두라는 말로 시작하는 줄 — 그 양은 목록에 적힌 양의 일부다 ("Hold back 25g of the water for the salt.", "Garder 25 g d'eau pour le sel.")
    static let reserveLead =
        #"(?i)^(?:hold[ \t]+back|keep|save|reserve|withhold|set[ \t]+aside|garde[rz]|réserve[rz])(?![\p{L}\p{N}-])"#
    /// 지난 일로 적은 공정 — 조리 동사의 과거형 뒤에 전치사·때를 가리키는 말이나 수가 온다 ("shaped at 10", "Baked at 240", "baked this
    /// morning at 450", "baked 475", "folded , shaped at …"). 재료를 꾸미는 말("Mixed seeds 50", "Toasted walnuts 80")은 아니다
    static let pastMethod =
        #"(?i)^(?:baked|shaped|mixed|folded|proofed|proved|rested|divided|scored|preheated|kneaded|bulked|retarded|fermented|autolysed)(?:[ \t]+(?:at|into|in|for|on|around|about|until|till|then|with|this|the|it|and|overnight|next|after|before)(?![\p{L}\p{N}])|[ \t]*[0-9@,])"#
    /// 굽기 단계 머리 — 이 줄의 물은 스팀용이지 배합이 아니다 ("Preheat oven 250, pour boiling water 200 into tray", "오븐 250 예열, 끓는 물 200 붓기")
    static let bakeLead =
        #"(?i)^(?:(?:then|and|next|now|finally)[ \t]+)?(?:bake|preheat|steam|préchauff(?:er|ez)|enfourn(?:er|ez)|cuire|cuisson|four|(?:(?:dutch|the)[ \t]+)?oven)(?![\p{L}\p{N}-])|^(?:오븐|예열|굽기|스팀)"#

    /// 분량 낱말 — "Serves 8", "Makes 12 rolls", "Yield: 2", "분량: 8개", "생산량 600g × 4개", "Pour 2 pains",
    /// "Ingrédients pour 1 pain d'environ 900 g"
    static let yieldWord =
        #"(?:serves?|servings?|yields?|makes?|portions?|rendement|분량|생산량|수량|개당)(?![\p{L}\p{N}])"#
    static let yieldPour =
        #"(?:(?:ingr[ée]dients[ \t]+)?pour[ \t]+(?:[0-9]+|une?|deux|trois|quatre)[ \t]+(?:(?:gros|grands?|petits?)[ \t]+)?(?:pains?|personnes?|baguettes?|pièces?|parts?|pâtons?|pizzas?|moules?)|for[ \t]+(?:[0-9]{1,2}|an?|one|two|three|four)[ \t]+(?:(?:large|small|medium|big|mini)[ \t]+)?(?:loaf|loaves|rolls?|buns?|bagels?|baguettes?|pizzas?|boules?|people|servings?))(?![\p{L}\p{N}])"#
    /// 프랑스어 분량 줄 — "Pour N" 뒤에 단위 없이 두 낱말까지 ("Pour 2 brioches", "Pour 12 petits roulés"). 1: 개수
    static let pourCount = #"(?i)^pour[ \t]+([0-9]{1,2})[ \t]+\p{L}[\p{L}'’-]*(?:[ \t]+\p{L}[\p{L}'’-]*)?[^\p{L}\p{N}]*$"#
    /// 분량 줄 머리
    static let yieldLead = #"(?i)^(?:\#(yieldWord)|\#(yieldPour))"#
    /// 분량 머리 — 1: 분량 낱말 (yieldLeadLength)
    static let yieldHead = #"(?i)^[^\p{L}\p{N}]*(?:(\#(yieldWord)(?:[ \t]*:)?)|\#(yieldPour))"#

    /// 분량 머리 + 구분 기호의 길이(없으면 nil) — "Makes 2 loaves: …", "Pour 2 pains : …", "Makes 2 loaves – …",
    /// "Makes 2 loaves. 1000g flour, …" (구분 기호 앞에 수가 있을 때만. 줄표는 엔·엠 대시, 붙임표는 앞에 공백이 있을 때 —
    /// "2-3 loaves"는 구분이 아니다. 마침표는 뒤가 공백일 때 — "1.8 kg"는 아니다). 첫 수 뒤의 첫 구분 기호를 차례로 찾는다 —
    /// 수가 길게 이어진 줄에서도 글 길이만큼만 걸린다
    static func yieldLeadLength(_ line: String) -> Int? {
        guard let head = quickMatch(mayContain(line, yieldLeadHints), { line.rxFirst(yieldHead) }) else { return nil }
        var from = head.length
        if head.has(1) {
            // 분량 낱말 뒤에는 구분 기호보다 먼저 수가 와야 한다 ("For one loaf:"·"Pour un pain :"처럼 수를 낱말로 적은 분량 머리는
            // 수가 없어도 머리다)
            guard hasDigit(line), let at = line.rxFirst("[0-9:–—]", from: from), hasDigit(at.text) else { return nil }
            from = at.index + 1
        }
        guard let end = line.rxFirst(#"(?<![ \t])[ \t]*[:–—][ \t]*|(?<![ \t])[ \t]+-[ \t]*|\.[ \t]+"#, from: from) else {
            return nil
        }
        return end.end
    }

    /// 한 줄 메모의 머리 — "Note: use when doubled", "Tip: …", "참고: 물은 여름엔 340g", "꿀팁 - 물은 미지근하게", "Note for next
    /// time: …" (그 줄만 건너뛴다. 섹션은 그대로다). 뒤에 글이 없으면("Notes:", "노트:") 머리글이다
    static let noteLead =
        #"(?i)^[^\p{L}\p{N}]*(?:notes?|tips?|n\.?b\.?|astuces?|remarques?|참고|꿀?팁|노트|메모)(?![\p{L}\p{N}])(?:[ \t]*(?:[–—]|[ \t]-[ \t])|[^:：0-9]{0,20}[:：])[ \t]*(?=[^ \t])"#

    static func noteLeadMatch(_ line: String) -> RxMatch? {
        quickMatch(mayStartNote(line)) { line.rxFirst(noteLead) }
    }

    /// 머리 기호 뒤의 첫 글자가 메모 낱말의 첫 글자일 수 있는가 (n·t·a·r·참·꿀·팁·노·메) — noteLead의 필요조건.
    /// 로마자·숫자·한글 음절 밖의 글자를 먼저 만나면 정규식에 맡긴다
    static func mayStartNote(_ line: String) -> Bool {
        for scalar in line.unicodeScalars {
            switch scalar.value {
            case 0x4E, 0x6E, 0x54, 0x74, 0x41, 0x61, 0x52, 0x72, 0xCC38, 0xAFC0, 0xD301, 0xB178, 0xBA54: return true
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xAC00...0xD7A3: return false
            case 0x00...0x7F: continue
            default: return true
            }
        }
        return false
    }

    /// 양이 적힌 밀가루·물·소금·르방 조각인가 — 조리 줄·분량 줄에 이어 쓴 배합을 알아보는 데 쓴다
    static func isCoreIngredient(_ part: String) -> Bool {
        guard let grams = pickGrams(part), grams > 0 else { return false }
        return matchesFlour(part) || matchesWater(part) || matchesSalt(part) || matchesLevain(part)
    }

    static let yeastKeywords = Keywords(["이스트", "yeast", "levure", "효모"])
    static let chemicalHints = Keywords(["chimique"])

    static func isYeastLine(_ line: String) -> Bool {
        // "levure chimique"는 베이킹파우더다
        (contains(line, yeastKeywords)
            && !quick(mayContain(line, chemicalHints), false) { line.rxTest(#"(?i)levure[ \t]+chimique"#) })
            || containsWord(line, "IDY", hint: hintIDY)
    }

    /// 양 뒤에서 그 재료의 쓰임·때를 여는 말 — 그 뒤의 낱말은 다른 재료를 가리킨다 ("50g water with the salt", "Salt 20g, added after the levain")
    static let governing =
        #"(?i)(?<![\p{L}\p{N}])(?:with|for|to|in|into|after|before|until|when|once|avec|pour|dans|après|avant)(?![\p{L}\p{N}])"#
    static let governingHints = Keywords([
        "with", "for", "to", "in", "after", "before", "until", "when", "once", "avec", "pour", "dans", "après", "avant",
    ])

    /// 쓰임을 낱말 하나로 밝힌 괄호 — "(levain)", "(for the levain)", "(르방용)", "(pour le levain)"
    static let levainTag = #"(?i)^(?:(?:for|pour)[ \t]+(?:(?:the|le)[ \t]+)?)?\p{L}+$"#

    /// 르방에 쓴다고 괄호로 밝힌 밀가루·물 줄이면 그 종류 — "Flour (levain) 100g", "물 (르방용) 100g", "Farine (pour le levain) 100 g"
    static func levainTagged(_ line: String) -> CoreKind? {
        guard hasScalar(line, "(") else { return nil }
        let kind = coreKind(line)
        guard kind == .flour || kind == .water else { return nil }
        return parenSpans(line).contains { a, b in
            let inner = line.utf16Slice(a + 1, b)
            return trim(inner).rxTest(levainTag) && matchesLevain(inner)
        } ? kind : nil
    }

    /// 재료 종류를 가리는 글 — 괄호 밖이 아는 재료면 괄호 속 메모("50g water (reserved, to add with the salt)",
    /// "밀가루 (르방용)")는 빼고 보고, 양 뒤에 쓰임·때를 덧붙였으면 그 앞까지만 본다 ("25g water for the salt"는 물, "Salt 20g -
    /// add after levain"은 소금, "20g baking soda for the water bath"는 모르는 재료다)
    static func classText(_ line: String) -> String {
        classMemo.value(for: line, readClassText)
    }

    static let classMemo = Memo<String>(size: 1024)

    private static func readClassText(_ line: String) -> String {
        let outer = outsideParens(line)
        // 양이 하나뿐인 줄에 재료가 둘 나오면 양은 그 양이 적힌 절의 재료 것이다 — "add levain and 10g salt", "르방 전량, 소금 10g",
        // "10g salt and the levain" (양이 적힌 절에 아는 재료 이름이 있을 때만)
        if numberTokens(in: outer).filter({ $0.kind == .mass || $0.kind == .bare }).count == 1 {
            let clauses = splitOutside(outer, addedSeparator).parts
            let amounted = clauses.count > 1 ? clauses.filter { hasAmount(numberTokens(in: $0)) } : []
            // %로 시작하는 절은 앞 재료를 꾸미는 말이다 ("starter with 100% water 100g")
            if amounted.count == 1, namesIngredient(amounted[0]), !trim(amounted[0]).rxTest(leadingPercent) {
                return amounted[0]
            }
        }
        let first = firstDigit(outer)
        if first >= 0 {
            let after = outer.utf16Slice(first)
            if let note = quickMatch(mayContain(after, governingHints), { after.rxFirst(governing) }) {
                return outer.utf16Slice(0, first + note.index)
            }
        }
        // 괄호가 없으면 어느 쪽이든 같은 글이다
        if same(outer, line) { return line }
        // 괄호 밖이 아는 재료일 때만 — "強力粉 (bread flour) 50g"처럼 괄호 속이 이름 풀이면 줄 전체로 본다. 괄호 밖에 이름이 있고
        // 괄호 속이 풀이가 아니라 메모면("Raisins 100g (soaked, water discarded)", "크랜베리 60g (물에 불림)") 메모의 낱말은 종류를 정하지 않는다
        if namesIngredient(outer) { return outer }
        if !hasLetter(ingredientName(from: outer)) { return line }
        // 수가 적힌 괄호("캉파뉴 배합 (밀가루 1kg 기준)", "비가(수분율 50%) 300g")는 메모가 아니라 그 재료의 양·수분율이다
        // 이름 바로 뒤, 양보다 앞에 놓인 괄호("Atta (Indian whole wheat flour) 500g")는 이름을 푼 것이기 쉽다 — 느슨하게 본다
        let amount = firstDigit(line)
        return parenSpans(line).contains { a, b in
            let inner = line.utf16Slice(a + 1, b)
            return isGloss(inner, named: b < amount) || hasDigit(inner)
        } ? line : outer
    }

    /// 괄호 속이 재료 이름의 풀이인가 — 쉼표로 가른 토막 가운데 세 낱말까지이고 재료 낱말이 든 것이 있다 ("(bread flour)",
    /// "(강력분)", "(water or milk)", "(semola rimacinata)", "(bread flour, sifted)"). 전치사나 -ed 꼴이 낀 토막("soaked in water",
    /// "water discarded")은 메모다. named: 이름 바로 뒤·양 앞의 괄호 — 재료 낱말이 토막의 머리말이면 낱말 수를 세지 않는다
    static func isGloss(_ inner: String, named: Bool = false) -> Bool {
        inner.rxSplit("[,;]").contains { piece in
            let words = piece.rxAll(#"[\p{L}\p{M}\p{N}'’-]+"#).map(\.text)
            if words.isEmpty { return false }
            // 이름 뒤·양 앞의 괄호 — 재료 낱말이 토막의 끝말이거나 바로 뒤에 출처·재료를 잇는 말(from, by, de …)이 따르고, 그 앞에 전치사·
            // 부정·이음말이 없으면 낱말 수와 상관없이 풀이다 ("Indian whole wheat flour", "high-gluten flour from King Arthur", "farine de
            // blé dur et orge"). 메모는 아니다 — "rinsed of salt", "no added sugar or salt", "salt-packed", "plus water to cover", "rye
            // flour + boiling water", "소금 없는 것"
            // (그런 말은 첫 것의 자리만 본다 — 그 뒤의 재료 낱말은 모두 메모 속이다)
            if named, !hasScalar(piece, "+"), !hasScalar(piece, "/") {
                let bar = words.firstIndex { $0.rxTest(glossBar) } ?? -1
                if words.indices.contains(where: { i in
                    let w = words[i]
                    guard bar < 0 || i <= bar else { return false }
                    guard i == words.count - 1 || words[i + 1].rxTest(glossSource) else { return false }
                    guard !w.rxTest(#"(?i)ed$"#), namesIngredient(w) else { return false }
                    guard let dash = w.utf16.lastIndex(of: 0x2D) else { return true }
                    return namesIngredient(w.utf16Slice(w.utf16.distance(from: w.utf16.startIndex, to: dash) + 1))
                }) {
                    return true
                }
            }
            // 한글 토막은 재료 낱말로 끝나야 한다 — "(물에 불림)"의 물은 조사가 붙은 말이다
            return words.count <= 3
                && namesIngredient(piece.rxTest("[가-힣]") ? words[words.count - 1] : piece)
                && !words.contains { $0.rxTest(glossGovernor) }
        }
    }
    /// 풀이 속 재료 낱말 바로 뒤에 올 수 있는 말 — 출처·재료·상태를 잇는다 ("flour from …", "farine de …", "water at room temperature")
    static let glossSource = #"(?i)^(?:from|by|at|de|du|des|à|d['’]\p{L}+)$"#
    /// 재료 낱말 앞에 있으면 풀이가 아니라 메모인 말 — 전치사·부정·이음말
    static let glossBar =
        #"(?i)^(?:in|into|with|for|to|from|under|of|on|dans|avec|pour|à|en|sous|sur|no|not|without|or|nor|plus|and|sans|ni|ou|et|which|that)$"#
    /// 괄호 속 토막을 메모로 만드는 낱말 — 전치사와 -ed 꼴
    static let glossGovernor = #"(?i)^(?:in|with|for|to|from|dans|avec|pour|à|en)$|ed$"#

    /// 줄 머리의 라벨 — 수 없는 짧은 글과 쌍점·줄표 ("Sponge: ", "중종 - ")
    static let levainLabel = #"^[^0-9:：–—-]{1,40}(?:[:：]|[ \t][–—-](?=[ \t]))[ \t]*"#

    /// 아는 재료 이름(르방·소금·이스트·우유·달걀·물·밀가루)이 나오는가
    static func namesIngredient(_ text: String) -> Bool {
        matchesLevain(text) || matchesSalt(text) || isYeastLine(text) || matchesMilk(text) || matchesEgg(text)
            || matchesWater(text) || matchesFlour(text)
    }

    enum CoreKind: Sendable { case flour, water, salt, levain }

    /// 이름으로 알 수 있는 재료 종류 — 밀가루·물·소금·르방과 이스트·우유·계란
    enum IngredientKind: Sendable, Equatable { case flour, water, salt, levain, yeast, milk, egg }

    /// 줄이 밀가루·물·소금·르방 중 무엇으로 읽히는가 (parse의 분류 순서와 같다) — 바시나주·액체·이스트는 nil
    static func coreKind(_ line: String) -> CoreKind? {
        switch ingredientKind(line) {
        case .flour: return .flour
        case .water: return .water
        case .salt: return .salt
        case .levain: return .levain
        default: return nil
        }
    }

    /// 이름으로 알 수 있는 재료 종류 — 밀가루·물·소금·르방과 이스트·우유·계란, 모르는 재료는 nil.
    /// 웹의 coreKind(바시나주·수분 표기는 null) 뒤에 이스트·우유·계란을 본다
    static func ingredientKind(_ line: String) -> IngredientKind? {
        kindMemo.value(for: line, readKind).kind
    }

    struct KindBox: Sendable { var kind: IngredientKind? }
    static let kindMemo = Memo<KindBox>(size: 1024)

    private static func readKind(_ line: String) -> KindBox {
        // 웹 coreKind
        let core: IngredientKind? = {
            if contains(line, bassinageKeywords) { return nil }
            if waterRatioNote(line) != nil { return nil }
            let cls = classText(line)
            if matchesLevain(cls) { return .levain }
            if matchesSalt(cls) { return .salt }
            if isYeastLine(cls) { return nil }
            if matchesMilk(cls) || matchesEgg(cls) { return nil }
            if matchesWater(cls) { return .water }
            return matchesFlour(cls) ? .flour : nil
        }()
        if let core { return KindBox(kind: core) }
        let cls = classText(line)
        if isYeastLine(cls) { return KindBox(kind: .yeast) }
        if matchesMilk(cls) { return KindBox(kind: .milk) }
        return KindBox(kind: matchesEgg(cls) ? .egg : nil)
    }

    /// 분량 머리 뒤에 배합을 이어 쓴 줄("Makes 2 loaves: 1000g flour, 700g water, …", "Makes 12 rolls: 500g flour, 300g milk, …")은
    /// 머리만 뗀다 — 줄을 통째로 분량 줄로 거르면 첫 재료가 빠진다. 구분 뒤에 밀가루·물·소금·르방이 하나 이상, 양이 적힌
    /// 재료가 둘 이상 있어야 배합이다. 아니면 요약이라("Yield: 2", "Makes 1 loaf – 500 g flour, 70% hydration") 그대로.
    /// 메모 머리 뒤에 배합을 적은 줄("메모: 강력분 500g, 물 350g, 소금 10g")도 같다
    static func stripYieldLead(_ line: String) -> String {
        guard let lead = yieldLeadLength(line) ?? noteLeadMatch(line)?.length else { return line }
        let rest = line.utf16Slice(lead)
        let segs = splitSegments(rest)
        return segs.contains(where: isCoreIngredient) && segs.filter({ (pickGrams($0) ?? 0) > 0 }).count >= 2
            ? rest : line
    }

    /// 온도 줄인가 (괄호를 뺀 줄에서 본다) — 온도 낱말 뒤의 수는 온도다 ("Dough temp 78", "Température de l'eau : 28").
    /// 양이 온도 낱말보다 앞에 있으면 온도를 덧붙인 재료 줄이다 ("물 680 - 온도 32도", "Tangzhong 120, cooled to room temp",
    /// "100 starter at room temp")
    static func isTemperatureLine(_ lead: String) -> Bool {
        guard let m = quickMatch(mayContain(lead, tempHints), { lead.rxFirst(tempWord) }),
            !hasAmount(numberTokens(in: lead.utf16Slice(0, m.index)))
        else { return false }
        return !(lead.rxTest(roomTemp) && hasTemperedIngredient(lead))
    }

    // 조리 정규식을 돌리기 전에 보는 필요조건 — 줄 머리(^)의 로마자 낱말은 로마자로 시작해야 하고, 한글 낱말은 그 글자가 있어야 한다
    static func startsWithMethodVerb(_ s: String) -> Bool {
        quick(startsWithLatin(s), false) { s.rxTest(methodLead) }
    }

    static func hasPastMethod(_ s: String) -> Bool {
        quick(startsWithLatin(s), false) { s.rxTest(pastMethod) }
    }

    static func hasMethodLeadKo(_ s: String) -> Bool {
        quick(hasDigit(s) && has(s, methodKoHints), false) { s.rxTest(methodLeadKo) }
    }

    static func hasMethodNoun(_ s: String) -> Bool {
        quick(startsWithLatin(s) && hasDigit(s), false) { s.rxTest(methodNoun) }
    }

    static func hasBakeLead(_ s: String) -> Bool {
        quick(startsWithLatin(s) || has(s, bakeKoHints), false) { s.rxTest(bakeLead) }
    }

    static func hasBakeTail(_ s: String) -> Bool {
        quick(has(s, bakeTailHints), false) { s.rxTest(bakeTail) }
    }

    static func hasFoldTail(_ s: String) -> Bool {
        quick(has(s, foldHints), false) { s.rxTest(foldTail) }
    }

    static func hasMethodVerb(_ s: String) -> Bool {
        quick(hasLatinLetter(s), false) { s.rxTest(methodVerbInside) }
    }

    /// 로마자(또는 ICU가 로마자로 읽는 ſ·K)가 있는가 — 로마자 낱말 정규식의 필요조건
    static func hasLatinLetter(_ s: String) -> Bool {
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x212A: return true
            default: continue
            }
        }
        return false
    }

    static let methodKoHints = Keywords(["오븐", "예열", "굽기", "스팀", "뚜껑", "폴딩", "접기", "펀칭"])
    static let bakeKoHints = Keywords(["오븐", "예열", "굽기", "스팀"])
    static let bakeTailHints = Keywords(["굽", "구워", "예열"])
    static let foldHints = Keywords(["접기", "폴딩"])
    static let tempHints = Keywords(["temp", "온도"])
    static let koClauseHints = Keywords(["넣", "섞", "풀어", "녹", "붓", "부어"])

    /// 조리 동사·낱말로 시작하거나 조리 서술어로 끝나는가 — 온도 줄 포함 (머리 기호·괄호를 뺀 줄에서 본다)
    static func looksLikeMethod(_ line: String) -> Bool {
        let t = trim(line)
        let lead = stripLeadingSymbols(outsideParens(t))
        return startsWithMethodVerb(lead)
            || hasPastMethod(lead)
            || hasMethodLeadKo(lead)
            || hasMethodNoun(lead)
            || isTemperatureLine(lead)
            // 괄호 속 메모("호두 80 (10분 굽기)")의 서술어는 재료 줄을 지우지 않는다 — 괄호 밖에 글자가 없으면
            // ("230 (20분 굽기)") 괄호 속 서술어로 본다
            || hasBakeTail(lead)
            || hasFoldTail(lead)
            || (!hasLetter(lead) && (hasBakeTail(t) || hasFoldTail(t)))
    }

    /// 조리 동사·서술어를 뗀 나머지가 양이 붙은 재료 한 토막이면 그 나머지, 아니면 nil —
    /// "Add levain 100" → "levain 100", "Autolyse: flour 500" → "flour 500", "소금 10 넣고 폴딩" → "소금 10".
    /// 밀가루·물·소금·르방이거나, 재료를 받는 동사(add·fold in …) 뒤의 다른 재료("Add walnuts 80")일 때만.
    /// 굽기 단계("Bake 250 with water 50 for steam", "끓는 물 200 붓고 굽기")와 온도 줄은 늘 nil — 그 줄의 물은 배합이 아니다
    static func methodIngredient(_ line: String) -> String? {
        let t = trim(line)
        let lead = stripLeadingSymbols(outsideParens(t))
        // 조리 낱말로 시작하는 라벨("Bake day: flour 500", "Autolyse: flour 500")은 라벨만 뗀다
        let label = startsWithMethodVerb(lead) ? lead.rxFirst(methodLabel) : nil
        if label == nil, hasBakeLead(lead) || hasBakeTail(lead) || isTemperatureLine(lead) { return nil }
        let add = label == nil ? quickMatch(startsWithLatin(lead), { lead.rxFirst(addLead) }) : nil
        let stripped: String
        if let head = label ?? add {
            stripped = lead.utf16Slice(head.length)
        } else {
            // 지난 일로 적은 "Mixed 500 flour, …"의 동사도 뗀다 (바로 뒤가 양일 때)
            let unverbed = quick(startsWithLatin(lead), lead) { lead.rxReplacingFirst(of: methodLead, with: "") }
            stripped = quick(startsWithLatin(unverbed), unverbed) { unverbed.rxReplacingFirst(of: pastMix, with: "") }
        }
        let rest = trim(
            quick(has(stripped, foldHints), stripped) { stripped.rxReplacingFirst(of: foldTail, with: "") })
        if same(rest, trim(lead)) { return nil }
        if !hasLetter(rest) || !hasAmount(numberTokens(in: rest)) || letterWords(rest) > 4 {
            return nil
        }
        // "Cool the milk to 30", "Add 20 more", "Heat water to 35", "Add salt, rest 30" — 관사·전치사로 시작하거나, 양이 to·at 뒤의
        // 목표값이거나, 다른 조리 동사가 이어지면 서술이다
        let afterAmount = rest.rxReplacingFirst(of: #"^[0-9]+(?:[.,][0-9]+)?[ \t]*"#, with: "")
        if quick(startsWithLatin(afterAmount), false, { afterAmount.rxTest(functionStart) })
            || rest.rxTest(#"(?i)(?<![\p{L}\p{N}])(?:to|until|at|à)[ \t]+[0-9]"#)
            || hasMethodVerb(rest)
        {
            return nil
        }
        return add != nil || isCoreIngredient(rest) || contains(rest, methodObjectKeywords) ? rest : nil
    }

    /// 무게 단위 없이 맨 숫자만 남은 조리 문장인가 (온도·시간·횟수는 이미 걷힌 줄) — 조리 낱말을 뗀 나머지가 재료면
    /// ("Add salt 10") 재료 줄이다
    static func isMethodSentence(_ line: String) -> Bool {
        let tokens = numberTokens(in: trim(line))
        if tokens.contains(where: { $0.kind == .mass }) || !tokens.contains(where: { $0.kind == .bare }) {
            return false
        }
        return looksLikeMethod(line) && methodIngredient(line) == nil
    }

    /// 무게 단위가 붙은 수 — 단위 뒤에 조사가 붙어도 된다 ("10g을", "500g에", "10g입니다")
    static let writtenMass = RegexCache.rewritten(
        #"(?i)[0-9][ \t]*+(?:\#(gramUnits))(?![A-Za-z0-9_])"#, from: #"(?i)[0-9][ \t]*(?:\#(gramUnits))(?![A-Za-z0-9_])"#)
    /// 단위에 조사가 붙은 양 — 문장 속의 양이다 ("르방 100g을 물에 풀어", "물 360g까지")
    static let particleMass = #"(?i)[0-9][ \t]*(?:\#(gramUnits))[가-힣]"#

    static func hasWrittenMass(_ s: String) -> Bool {
        quick(hasDigit(s), false) { s.rxTest(writtenMass) }
    }

    /// 문장으로 쓴 배합 조각인가 — 밀가루·물·소금·르방 가운데 하나만 이름이 나오고 무게가 붙어 있다 ("소금 10g(2%)입니다",
    /// "호밀가루 50g을 넣어 섞습니다"). 재료가 둘이면("물 340g에 르방을 풀어주세요") 어느 쪽의 양인지 가릴 수 없는 조리 문장이다.
    /// 목록에 이미 있는 재료면 본 루프가 다시 더하지 않는다
    static func isWrittenAmount(_ piece: String) -> Bool {
        hasWrittenMass(piece) && coreNames(piece) == 1
    }

    /// 문장으로 쓴 재료 줄의 이름 — 짧은 이름(세 낱말까지, 조리 동사 없이) 뒤에 양 하나와 서술어·메모가 오는 줄("강력분 300g
    /// 넣어주세요", "우유 200g을 데워요", "※ 밀가루 1kg 기준으로 계산하세요", "설탕 30 넣었어요")의 양 앞 이름, 아니면 nil.
    /// 밀가루·물·소금·르방이 둘 나오면 단계다 ("물 340g에 르방을 풀어주세요"). 양 앞이 라벨이거나("Recipe: 500g KA bread flour") 양 뒤가
    /// 재료 이름이면 이름은 양 뒤에 있다
    static func sentenceRowName(_ line: String) -> String? {
        let lead = stripLeadingSymbols(outsideParens(line))
        if numberTokens(in: lead).filter({ $0.kind == .mass || $0.kind == .bare }).count != 1 { return nil }
        let at = lead.rxFirst(nameAmount)?.index ?? 0
        let before = lead.utf16Slice(0, at)
        if before.rxTest(#"[:：][ \t]*$"#) || (ingredientKind(lead.utf16Slice(at)) != nil && ingredientKind(before) == nil) {
            return nil
        }
        let name = trimCharacters(before, nameTrim)
        let words = letterWords(name)
        return words >= 1 && words <= 3 && !hasMethodVerb(name) && coreNames(line) <= 1 ? name : nil
    }

    /// 문장으로 쓴 재료 줄의 꼴인가 — 이름 뒤의 양에 무게 단위가 붙어 있다 (sentenceRowName)
    static func isSentenceRow(_ line: String) -> Bool {
        hasWrittenMass(stripLeadingSymbols(outsideParens(line))) && sentenceRowName(line) != nil
    }

    /// 조각에 이름이 나오는 밀가루·물·소금·르방의 가짓수
    static func coreNames(_ piece: String) -> Int {
        (matchesFlour(piece) ? 1 : 0) + (matchesWater(piece) ? 1 : 0) + (matchesSalt(piece) ? 1 : 0)
            + (matchesLevain(piece) ? 1 : 0)
    }

    /// 반죽의 무게·분할을 적은 줄의 낱말
    static let dividingLine =
        #"(?i)전체\s*반죽|반죽\s*(?:무게|중량)|분할|등분|둥글리기|(?<!\p{L})(?:divide|division|diviser|divisez|pesage|pâtons?|panielli)(?!\p{L})|dough[ \t]+(?:balls?|weight)|ball[ \t]+weight|number[ \t]+of"#

    /// 나눈다는 말 앞의 글(before)이 재료와 그 양인가 — 무게 단위가 붙은 양이 있고 반죽을 가리키지 않거나("250g butter, cut into …",
    /// "물 350g (2분할 투입)"), 단위 없는 양이라도 아는 재료 이름에 양 하나를 붙인 꼴이다 ("물 350 (2분할 투입)"). 반죽의 무게 뒤면 나누는 공정이다
    static func notesIngredient(_ before: String, direct: Bool = false) -> Bool {
        // 나눈다는 말 바로 앞(direct)에 재료 이름 없이 적힌 무게는 나눈 덩이의 무게다 — "450g 분할", "1차 발효 후 450g 분할", "450g divide".
        // 이름 없이 무게 × 개수만 적은 것도 그렇다 ("280g x 4 로 분할, 둥글리기 후 …", "4 x 250g로 분할")
        if direct, ingredientKind(before) == nil {
            if before.rxTest(pieceWeightTail) { return false }
            if let times = weightTimesMatch(before),
                !hasLetter(
                    ingredientName(from: before.utf16Slice(0, times.index) + " " + before.utf16Slice(times.end))
                        .rxReplacingFirst(of: #"^(?:으로|로|씩)$"#, with: ""))
            {
                return false
            }
        }
        return (numberTokens(in: before).contains { $0.kind == .mass } && !before.rxTest(#"(?i)반죽|도우|dough|pâte"#))
            || isBareRow(before)
    }
    static let pieceWeightTail = #"(?i)[0-9][ \t]*(?:\#(gramUnits))(?:으로|로|씩)?[ \t]*$"#
    /// 모양을 잡거나 나누는 동사로 시작하는 줄 — "Shape into balls of 250g each", "Preshape into 250g balls", "Ball up at 250g each"
    static let shapeVerb = #"(?:(?:pre-?)?shape|ball|round|scale|portion|form|façonn(?:er|ez)|boul(?:er|ez))"#
    /// 그 동사 뒤에 덩이로 만든다는 말이 따른다 — 전치사가 바로 따르거나("Shape into …", "Ball up at 250g"), 가까이에 빵을 세는 낱말에
    /// 붙은 무게가 있다 ("Scale 280g pieces and round", "Form 250g balls", "Round the dough, 430g per loaf", "Ball up 4 pieces at 210g").
    /// 재료 이름이 따르는 줄("Ball mozzarella 125g", "Round of brie 250g", "Form 250g cold butter into a slab")은 아니다
    static let shapeLead =
        #"(?i)^\#(shapeVerb)(?:(?:[ \t]+(?:up|out|each|(?:the[ \t]+)?(?:dough|loaves|pieces)|la[ \t]+pâte|les[ \t]+pâtons))?[ \t]+(?:(?:into|at|to|en|@)(?![\p{L}\p{N}])|of[ \t]+[0-9])|(?![\p{L}\p{N}-])[^0-9]{0,24}(?:[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)[ \t]+(?:(?:per|each|a|par)[ \t]+)?(?:\#(breadNouns))(?![\p{L}\p{N}])|[0-9]{1,2}[ \t]+(?:\#(breadNouns))[ \t]+(?:at|of|@|de)[ \t]+[0-9]))"#
    /// 센 덩이에 붙인 무게 — 개수나 '하나씩'을 가리키는 말 + 빵을 세는 낱말 + 무게 ("6 buns at 120g", "Each loaf about 860g", "4 dough
    /// balls, 430g each", "한 덩이 430g", "4 pizzas de 250 g")
    static let pieceWeightLine =
        #"(?i)(?<![\p{L}\p{N}])(?:[0-9]{1,2}|each|per|every|한)[ \t]+\#(breadSize)(?:loaf|loaves|buns?|bagels?|baguettes?|pizzas?|rolls?|boules?|pâtons?|dough[ \t]+balls?|덩이|덩어리)[ \t,:]*(?:(?:at|of|about|around|roughly|approximately|environ|de|each|weighing|@)[ \t]+){0,2}[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)(?![\p{L}\p{N}])"#
    /// 덩이마다라는 말 — 그 말뿐인 이름("…, 430g each")은 덩이의 무게다
    static let eachWord = #"(?i)(?<![\p{L}\p{N}])(?:each|apiece|chacune?|pièce)(?![\p{L}\p{N}])"#
    /// 덩이 무게 뒤에 이어 쓴 단계의 첫머리 — 구두점이나 이음말
    static let pieceStepTail = #"(?i)^(?:[^\p{L}\p{N}]|(?:and|then|before|after|when|et|puis|avant|après)(?![\p{L}\p{N}]))"#
    /// 센 덩이에 붙인 무게를 적은 줄인가 — 그 무게 뒤에 (덩이마다라는 말 말고) 글이 없거나 단계가 이어진다 ("6 buns at 120g", "Shape 4
    /// baguettes at 350g each", "Bread dough - 2 loaves, 900g each", "6 buns at 120g, proof 1 hour"). 무게 뒤에 이름이 따르거나("1 bun 50g butter", "per pizza 100g mozzarella") '한 덩이'
    /// 앞에 이름이 있으면("버터 한 덩이 100g") 그 재료의 양이다
    static func isPieceWeightLine(_ outer: String) -> Bool {
        guard let m = outer.rxFirst(pieceWeightLine) else { return false }
        // 무게 뒤에 이름이 따르거나, '한 덩이' 앞에 이름이 있으면 그 재료의 양이다. 무게 뒤에 구두점이나 이음말로 이어 쓴 단계("…, seam
        // side up", "…, proof 1 hour", "… before baking")는 무게가 더 없으면 이름이 아니다
        let rest = trim(outer.utf16Slice(m.end).rxReplacingOccurrences(of: eachWord, with: " "))
        if hasLetter(rest), !(rest.rxTest(pieceStepTail) && !numberTokens(in: rest).contains { $0.kind == .mass }) {
            return false
        }
        return !(m.text.unicodeScalars.first == "한" && hasLetter(outer.utf16Slice(0, m.index)))
    }
    /// 이름 없이 무게 × 개수만 적은 줄 — "120g x 14개", "4 x 250g"
    static func isWeightTimes(_ outer: String) -> Bool {
        guard let m = weightTimesMatch(outer) else { return false }
        return !hasLetter(ingredientName(from: outer.utf16Slice(0, m.index) + outer.utf16Slice(m.end)))
    }

    static let sumMarkHints = Keywords(["총", "합", "계"])
    static let doughWeightHints = Keywords([
        "전체", "반죽", "분할", "등분", "둥글리기", "divide", "division", "diviser", "divisez", "pesage", "pâton", "panielli", "dough", "ball",
        "number",
    ])
    static let bakersHints = Keywords(["baker", "베이커"])
    static let cardMetaHints = Keywords([
        "review", "rating", "vote", "kcal", "리뷰", "평점", "별점", "calorie", "칼로리", "열량", "조회", "댓글", "좋아요", "스크랩",
        "comment", "view", "like", "saved",
    ])
    static let politeHints = Keywords(["세요", "니다"])
    static let totalKeywords = Keywords(["total", "재 료"])
    static let temperatureKeywords = Keywords(["온도"])
    static let statKeywords = Keywords(["수분율", "hydration", "hydratation", "pff"])
    static let prepWholeHints = Keywords(["all", "above", "전량", "전부", "모두", "위의", "위에서"])
    static let prepComponentHints = Keywords(["탕종", "탕중", "유다네", "tangzhong", "yudane", "scald", "soaker", "roux"])

    /// 재료가 아닌 줄 (헤더·합계 등).
    /// 수분율/hydration/온도는 무게 단위가 붙은 양이 함께 있으면 재료 줄이므로 거르지 않는다
    /// (단위 없는 수만 있는 온도 줄은 isMethodSentence가 거른다).
    static func shouldSkip(_ line: String, listItem: Bool = false) -> Bool {
        let t = trim(line)
        if t.isEmpty { return true }
        if isLevainBreakdownRow(t) { return true }
        // 합계 표기는 괄호 밖·머리 기호("- ", "• ") 뒤에서 본다 — "물 700g (총 수분율 75%)"는 재료 줄.
        // 괄호 밖에 양이 없으면("재료 (총 960g)"·"(합계 960g)") 괄호 안까지 본다
        var outer = outsideParens(t)
        if !hasLetter(outer) || !hasAmount(numberTokens(in: outer)) {
            outer = quick(hasScalar(t, "(") || hasScalar(t, ")"), t) { t.rxReplacingOccurrences(of: #"[()]"#, with: " ") }
        }
        outer = quick(!startsWithLetterOrDigit(outer), outer) {
            outer.rxReplacingOccurrences(of: #"^[^\p{L}\p{N}]+"#, with: "")
        }
        let hinted = Hinted(outer)
        if quick(has(outer, sumMarkHints), false, {
            outer.rxTest(#"(?<![가-힣A-Za-z0-9])총|총\s*(?:계|량|중량|무게)|합\s*계|^계(?![가-힣A-Za-z0-9])"#)
        }) {
            return true
        }
        // 반죽을 나누는 줄 — 재료의 양 뒤에 붙은 말("물 350g, 3번에 분할해서 넣기", "버터 100g 깍둑썰기 후 4분할")은 그 재료의 메모다
        if let dividing = quickMatch(hinted.may(doughWeightHints), { outer.rxFirst(dividingLine) }),
            !matchesLevain(outer), !notesIngredient(outer.utf16Slice(0, dividing.index), direct: true)
        {
            return true
        }
        // 덩이의 무게를 적은 줄 — 아는 재료 이름이 없을 때만 ("6 buns at 120g", "Shape into balls of 250g each", "120g x 14개")
        if quick(hasDigit(outer), false, { outer.rxTest(parenMass) }), ingredientKind(outer) == nil,
            quick(startsWithLatin(outer), false, { outer.rxTest(shapeLead) })
                || isPieceWeightLine(outer) || isWeightTimes(outer)
                || (outer.rxTest(eachWord) && ingredientName(from: outer).rxTest(#"(?i)^(?:each|apiece|chacune?|pièce)$"#))
        {
            return true
        }
        // 양 없는 줄의 베이커스 % 표기는 괄호 밖에 글이 있으면 괄호 밖에서 본다 — 제목의 괄호 메모("바게트 (베이커스 퍼센트)")는 표
        // 머리글이 아니다
        if has(hinted.lower, totalKeywords)
            || quick(hinted.may(bakersHints), false, {
                let unbracketed = outsideParens(t)
                return (!hasAmount(numberTokens(in: t)) && hasLetter(unbracketed) ? unbracketed : outer).rxTest(bakersPercent)
            })
            || quick(hinted.may(cardMetaHints), false, { outer.rxTest(cardMeta) })
            || isNutrient(t)
        {
            return true
        }
        if quick(hasScalar(outer, "="), false, { outer.rxTest(conversionNote) })
            || quick(hinted.may(nextTimeHints), false, { outer.rxTest(nextTime) })
        {
            return true
        }
        // 앞에서 만든 탕종·유다네·소커를 통째로 넣는다는 줄("탕종 전량(약 170g)", "All of the tangzhong") — 그 재료는 이미 읽었다
        if quick(hinted.may(prepWholeHints) && hinted.may(prepComponentHints), false, {
            outer.rxTest(prepWhole) && outer.rxTest(prepComponent)
        }), !matchesLevain(outer) {
            return true
        }
        // "수분율 75%" 같은 통계·표기 줄 — 통계 낱말 말고 다른 글자가 남으면("75% Hydration Sourdough") 제목일 수 있다.
        // 온도 줄("반죽 온도 24℃")은 글자가 남아도 통계 줄이다. 밀가루 대비 %를 적은 르방 줄("르방 20% (수분율 100%)")은 재료 줄이다
        if !hasAmount(numberTokens(in: t)),
            contains(t, temperatureKeywords)
                || (contains(t, statKeywords)
                    && t.rxReplacingOccurrences(
                        of: #"(?i)수분율|hydration|hydratation|levain|르방|르뱅|리퀴드|liquide|뒤흐|dur|스타터|starter|발효종|사전반죽|풀리시|풀리쉬|폴리쉬|폴리시|poolish|biga|비가|pff|반죽|dough|재료|ingredients?|[^\p{L}]"#,
                        with: ""
                    ).isEmpty),
            flourPercent(t) == nil
        {
            return true
        }
        // "물 340g에 르방을 풀어주세요" 같은 서술문 — 합계 판정처럼 괄호 밖에서 본다.
        // "물 350g (나눠 넣습니다)"의 괄호 속 메모는 재료 줄을 지우지 않는다. 문장으로 쓴 배합 조각과 한 줄 목록의 끝 조각은 남긴다
        if !listItem, quick(has(outer, politeHints), false, { outer.rxTest(#"(하세요|해주세요|주세요|해 주세요|니다)"#) }),
            !isWrittenAmount(outer)
        {
            return true
        }
        // "양 (g)" / "g" 같은 표 헤더
        if quick(!hasDigit(t), false, { t.rxTest(#"(?i)^(재\s*료|양|무게|amount|quantity|ingr)[^0-9]*$"#) }) { return true }
        // 분량 줄("Serves 8", "Makes 100 g levain")과 무게 단위가 없는 조리 문장("Shape into 2 boules", "오븐 250 예열")
        if (quick(hinted.may(yieldLeadHints), false, { outer.rxTest(yieldLead) }) && !isYieldVerb(outer))
            || noteLeadMatch(outer) != nil
        {
            return true
        }
        // "Pour 2 brioches", "Pour 10 naans" — 수 뒤가 무엇이든 단위 없이 센 것이면 분량이다 (아는 재료 이름은 아니다)
        if quick(startsWithLatin(outer), false, { outer.rxTest(pourCount) }), ingredientKind(outer) == nil { return true }
        if isMethodSentence(t) { return true }
        if isAsideUse(outer) { return true }
        // 무게 단위 없는 서술문("…정리해볼게요", "…훨씬 좋다!")의 수는 양이 아니다 — 밀가루·물·소금·르방 줄과, 한 줄 목록의
        // 끝 조각(listItem — "…, 버터 30 넣고 반죽해요")은 남긴다
        return !listItem
            && !numberTokens(in: t).contains(where: { $0.kind == .mass })
            && coreKind(outer) == nil
            && isChatty(withoutTrailingSymbols(outer))
    }

    /// 머리글의 알맹이 — 괄호 속 메모·머리 기호·대괄호·끝의 쌍점과 꾸밈을 떼고 낱말 사이를 한 칸으로 맞춘 글
    /// ("[모카 토핑]" → "모카 토핑", "✔️ 토핑 ~" → "토핑", "For boiling:" → "For boiling", "Filling / 필링" → "Filling 필링", "만 들 기" → "만들기")
    static func headerCore(_ line: String) -> String {
        coreMemo.value(for: line, readHeaderCore)
    }

    static let coreMemo = Memo<String>(size: 512)

    private static func readHeaderCore(_ line: String) -> String {
        let outer = outsideParens(line)
        // 줄이 통째로 괄호거나("(만드는 법)") 괄호 밖이 묶음을 세는 글자 하나뿐이면("B (모카 토핑)") 괄호 속이 머리글이다
        let source =
            hasLetter(outer) && !outer.rxTest(#"^[^\p{L}\p{N}]*[A-Za-z][^\p{L}\p{N}]*$"#)
            ? outer : line.rxReplacingFirst(of: #"^[^\p{L}\p{N}]*[A-Za-z][ \t]*(?=\()"#, with: "")
        let core = trim(source.rxReplacingOccurrences(of: #"[^\p{L}\p{M}\p{N}'’&]+"#, with: " "))
        // 책 사진의 글자마다 띄어 쓴 머리글("만 들 기", "토 핑")은 붙여서 본다
        return core.rxTest(#"^[가-힣](?: [가-힣])+$"#)
            ? String(String.UnicodeScalarView(core.unicodeScalars.filter { $0 != " " })) : core
    }

    /// 머리글 꼴 (headerCore에 맞춰 본다) — 섹션 머리글은 그 낱말로 끝나는 짧은 줄이다: 낱말뿐("Toppings", "토핑", "Notes:"), 꾸미는 말
    /// 뒤("Crumb topping", "모카 토핑", "Baker's notes"), "For the …"·"Pour la …" 뒤("For the topping", "Pour la dorure"),
    /// "재료"·"용"·"만들기" 앞("토핑 재료", "토핑용", "시럽 만들기") — 또는 이름씨(leading)로 시작해 전치사구가 따르는 줄("Glaze for
    /// the top", "Glaçage au chocolat", "Notes on timing", "Nutrition per serving"). 낱말 뒤에 다른 말이 이어지거나("Boiled Bagels", "시럽 식빵", "덧가루 약간",
    /// "Sirop d'érable", "Boil for a minute", "Note: use when doubled") 앞에 전치사가 끼면("Olive oil for topping",
    /// "Rolls with icing", "Brioche à la dorure") 제목·재료 줄·조리 문장·한 줄 메모다
    static func headerShape(_ words: String, _ leading: String) -> String {
        #"(?i)^(?:(?:(?:for|pour|to) (?:(?:the|la|le|les) )?)?(?:(?!(?:for|pour|with|avec|à|au|aux|in) )[\p{L}\p{M}\p{N}'’&]+ ){0,4}(?:"#
            + words
            + #")(?: ?(?:용 ?)?(?:재료|만들기)|용)?|(?:"#
            + leading
            + #") (?:for|on|about|per|pour|sur|à|au|aux) [^ ]+(?: [^ ]+){0,4})$"#
    }

    /// 반죽 밖의 구성요소를 가리키는 머리글 — "데치는 물", "Water bath", "Egg wash", "Toppings", "필링", "Frosting", "To finish",
    /// "For the cross", "속재료", "호떡 소" (그 아래 재료는 배합이 아니라 노트로 옮긴다. 반죽에 섞는 충전물·Add-ins·Garniture는 기타
    /// 재료로 읽는다). 한글 낱말은 앞말에 붙여 쓰기도 한다("모카토핑", "메이플시럽") — '소'는 홀로 쓴 것만
    static let asideShape = headerShape(
        #"(?:water|lye|soda|alkaline) (?:bath|solution)|(?:boil|poach)(?:ing)?(?: (?:water|liquid|bath))?|kettl(?:e|ing)|egg ?wash|glazes?|frostings?|icings?|toppings?|fillings?|cross(?:es)?(?: paste)?|syrups?|dusting|coating|finish(?:ing)?|streusel|crumble|craquelin|custard|pastry cream|cookie dough|(?:piping|tiger) paste|sauce|garnish|decoration|brine|salamoia|saumure|dorure|glaçage|pochage|sirop|finition|dessus|crème (?:pâtissière|d'amande)|fourrage|nappage|décor|[가-힣]*(?:토핑|필링|글레이즈|프로스팅|아이싱|시럽|계란물|달걀물)|데치기|데치는 ?물|데칠 ?물|케틀링(?: ?물)?|덧가루|마무리|속 ?재료|소|소보로|소다 ?물|속 ?버터|쿠키 ?반죽|커스터드(?: ?크림)?|크럼블|스트로이젤|소스|장식|소금 ?물"#,
        #"glazes?|frostings?|icings?|toppings?|fillings?|dorure|glaçage"#
    )
    static let asideShapeHints = Keywords([
        "bath", "solution", "boil", "poach", "kettl", "wash", "glaze", "frosting", "icing", "topping", "filling", "cross",
        "syrup", "dusting", "coating", "finish", "streusel", "crumble", "craquelin", "custard", "pastry", "cookie", "paste",
        "sauce", "garnish", "decoration", "brine", "salamoia", "saumure", "dorure", "glaçage", "pochage", "sirop", "finition", "dessus", "crème",
        "fourrage", "nappage", "décor", "토핑", "필링", "글레이즈", "프로스팅", "아이싱", "시럽", "계란물", "달걀물", "데치", "데칠",
        "케틀링", "덧가루", "마무리", "속", "소", "쿠키", "커스터드", "크럼블", "스트로이젤", "장식",
    ])
    /// 소금물 — 위에 붓는 것(포카치아)일 수도, 반죽의 소금을 남겨 둔 물에 녹인 것일 수도 있다. 반죽에 소금이 따로 있을 때만 반죽 밖이다
    static let brine = #"(?i)(?<![\p{L}\p{N}])(?:brine|salamoia|saumure)(?![\p{L}\p{N}])|소금[ \t]?물"#
    static let brineHints = Keywords(["brine", "salamoia", "saumure", "소금"])
    static func hasBrine(_ s: String) -> Bool { quick(mayContain(s, brineHints), false) { s.rxTest(brine) } }
    /// 그 자체가 재료 하나인 반죽 밖 낱말 — 재료 목록 한가운데에 홀로 적혀 있으면 섹션 머리글이 아니라 그 줄만의 메모다 ("… / egg wash / 250g milk")
    static let asideItem =
        #"(?i)^(?:[\p{L}\p{M}'’]+ )?(?:egg ?wash|syrups?|sirop|dorure|boiling water)$|^[가-힣]*(?:시럽|계란물|달걀물)$|^덧가루$"#
    /// 반죽에 넣지 않는다고 밝힌 재료 줄 — "rice flour for dusting", "덧가루용 쌀가루 30g", "충전용 가염버터 8g", "sesame seeds, to coat",
    /// "속버터 80g"
    static let asideUse =
        #"(?i)(?<![\p{L}\p{N}])(?:for[ \t]+(?:dusting|sprinkling|greasing|brushing|topping|boiling|coating|rolling|finishing|serving|garnish(?:ing)?|steam(?:ing)?|the[ \t]+(?:\p{L}+[ \t]+)?(?:pan|tin|bowl|banneton|bath|top|tray))|to[ \t]+(?:coat|finish|serve|garnish|sprinkle|dust|decorate|top(?![ \t]+up)))(?![\p{L}\p{N}])|덧가루|토핑용|장식용|충전용|스팀용|분무용|데치기용|속[ \t]?버터|pour[ \t]+(?:le[ \t]+)?(?:pochage|fleurage)|pour[ \t]+l[ae][ \t]+(?:finition|dessus|buée|vapeur)|fleurage"#
    static let asideUseHints = Keywords([
        "for", "to", "덧가루", "토핑용", "장식용", "충전용", "스팀용", "분무용", "데치기용", "속", "pour", "fleurage",
    ])

    static func asideUseMatch(_ line: String) -> RxMatch? {
        quickMatch(mayContain(line, asideUseHints)) { line.rxFirst(asideUse) }
    }

    /// 웹 `ASIDE_USE.test(line)`
    static func hasAsideUse(_ line: String) -> Bool {
        asideUseMatch(line) != nil
    }

    /// 반죽 밖에 쓴다고 밝힌 줄인가 — 앞에 plus·extra·여분이 있으면 반죽의 양에 덧붙인 말이다 ("500g flour + a little for dusting")
    static func isAsideUse(_ line: String) -> Bool {
        guard let use = asideUseMatch(line) else { return false }
        return !line.utf16Slice(0, use.index).rxTest(
            #"(?i)(?<![\p{L}\p{N}])(?:plus|extra|more)(?![\p{L}\p{N}])|\+|여분|추가"#)
    }

    /// 반죽 위에 얹거나 곁들이라는 단계 — "Top with 30g of oats and 20g of seeds before baking.", "I also dust the banneton with 20g
    /// rice flour", "Serve with 50g butter", "Topped with 30g oats", "Before baking, dust the loaf with 20g rice flour", "The loaves are
    /// topped with 40g oats". with 바로 뒤가 그 줄의 첫 양일 때만이다 (첫 양보다 앞의 글에 맞춰 본다) — 제목·재료 이름에 붙은 꾸밈("Focaccia
    /// topped with rosemary: …", "Raisins, dusted with flour, 100g")이나 다른 문장이 이어진 줄("Brush a large bowl with oil. Combine
    /// 500g …")은 아니다. "Top up with 20g water"는 양을 채운다는 말이다
    static let asideVerb =
        #"(?i)(?<![\p{L}\p{N}-])(?:top|dust|sprinkle|serve|brush|garnish|coat|decorate)(?:s|ed|ped|ing)?(?![ \t]+up(?![\p{L}\p{N}]))(?:[ \t]+[\p{L}'’]+){0,3}?[ \t]+with[ \t]+(?:(?:about|around|approx\.?|roughly|an?|another|some)[ \t]+){0,2}$"#
    static let asideVerbHints = Keywords(["with"])
    /// 쓰임만 적은 줄도 머리글이다 — "For dusting", "For the pan:", "Pour le fleurage"
    static let asideUseLead = #"(?i)^(?:for|pour|to)(?![\p{L}\p{N}])"#

    /// 반죽 밖 구성요소의 머리글 꼴인가
    static func isAsideHeader(_ line: String) -> Bool {
        asideMemo.value(for: line, readAsideHeader)
    }

    static let asideMemo = Memo<Bool>(size: 512)

    private static func readAsideHeader(_ line: String) -> Bool {
        let core = headerCore(line)
        if matchesLevain(core) { return false }
        // 재료 이름 뒤에 쓰임을 덧붙인 줄("Flaky salt, to finish", "Olive oil to finish", "Sesame seeds to garnish")은 그 줄만의 메모다 —
        // 쓰임 앞의 글이 그대로 반죽 밖 머리글이면("Syrup for brushing") 머리글이다
        let outer = outsideParens(line)
        if let use = asideUseMatch(outer) {
            let before = outer.utf16Slice(0, use.index)
            if hasLetter(before) {
                let head = headerCore(before)
                if !quick(mayContain(head, asideShapeHints), false, { head.rxTest(asideShape) }) { return false }
            }
        }
        return quick(mayContain(core, asideShapeHints), false) { core.rxTest(asideShape) }
            || (core.rxTest(asideUseLead) && asideUseMatch(core)?.index == 0)
    }

    /// 반죽에 넣는 구성요소의 머리글 — 준비 단계(탕종·Soaker …)와 부재료 ("Add-ins", "Inclusions", "충전물", "Garniture")
    static func isComponentHeader(_ line: String) -> Bool {
        let core = headerCore(line)
        return (core.rxTest(prepComponent) && core.rxCount(#"[\p{L}\p{N}]+"#) <= 3)
            || core.rxTest(#"(?i)^(?:add ?ins?|inclusions?|mix ?ins?|충전물|부재료|garnitures?)$"#)
    }

    /// 절을 가르는 자리 — 쉼표·쌍반점·&, and·et
    static let clauseSeparator = #"(?i)[,;&]|(?<![\p{L}\p{N}])(?:and|et)(?![\p{L}\p{N}])"#

    /// 양은 앞 절에만 있고 마지막 절이 덧붙인 말이면 앞 절만 남긴다 —
    /// - 반죽 밖 쓰임이 따로 무엇을 가리키는 절("약간", "a bit", "some"): "강력분 500g, 덧가루 약간", "500g bread flour, and a bit for
    ///   dusting", "Olive oil 20g and a little for the pan". for·pour·to로 시작하는 절("30g sesame seeds, for topping")은 줄 전체의
    ///   쓰임이라 그대로 둔다
    /// - 조건·다음번 메모로 시작하는 절(줄 머리의 remarkLead와 같은 말): "Honey 20, if you like it sweeter!", "Eau 350 g, si la farine
    ///   est forte"
    static func dropRemarkClause(_ line: String) -> String {
        quick(hasAsideUse(line) || mayContain(line, remarkHints), line) {
            guard let (head, tail) = lastClause(line, clauseSeparator) else { return line }
            if hasAmount(numberTokens(in: tail)) || !hasAmount(numberTokens(in: head)) { return line }
            if stripLeadingSymbols(tail).rxTest(remarkLead) { return head }
            if !hasAsideUse(line) || !hasAsideUse(outsideParens(tail)) || trim(tail).rxTest(asideUseLead) { return line }
            return hasAsideUse(outsideParens(head)) ? line : head
        }
    }

    /// remarkLead가 맞으려면 꼭 있어야 하는 낱말 조각
    static let remarkHints = Keywords([
        "다음", "next", "prochaine", "지난", "저번", "last", "dernière", "if", "when", "si", "quand",
    ])

    /// 줄의 마지막 절(separator로 가른다)과 그 앞의 글 — 마지막 절 앞의 빈 절("…, and some …"의 쉼표와 and 사이)까지 뗀다. 절이 하나면 nil
    static func lastClause(_ line: String, _ separator: String) -> (head: String, tail: String)? {
        let (clauses, separators) = splitOutside(line, separator)
        if clauses.count < 2 { return nil }
        var keep = clauses.count - 1
        while keep > 1, trim(clauses[keep - 1]).isEmpty { keep -= 1 }
        var end = 0
        for i in 0..<keep { end += clauses[i].utf16.count + (i > 0 ? separators[i - 1].utf16.count : 0) }
        return (line.utf16Slice(0, end), clauses[clauses.count - 1])
    }

    /// 덧붙인 말을 가르는 자리 — 절을 가르는 자리와 '+', with·avec·plus
    static let addedSeparator = #"(?i)[,;&+]|(?<![\p{L}\p{N}])(?:and|et|with|avec|plus)(?![\p{L}\p{N}])"#

    /// 양이 적힌 재료 뒤에 덧붙인, 앞에서 만든 르방을 가리키는 말은 뗀다 — "40g salt + all the poolish", "소금 10g + 르방 전량",
    /// "10g salt and all of the levain" (그 줄의 양은 앞 재료의 것이다). 가리키는 말에 양이 있으면 르방 줄이다 ("… + all of the levain 250g")
    static func dropLevainReference(_ line: String) -> String {
        if !hasWholeOf(line) { return line }
        guard let (head, tail) = lastClause(line, addedSeparator) else { return line }
        return isLevainReference(tail) && !hasAmount(numberTokens(in: tail)) && hasAmount(numberTokens(in: head))
            ? head : line
    }

    /// 책 배합표의 총배합 머리글 — 최종 반죽 표가 따로 있으면 그쪽만 읽는다
    static let overallHeader = #"(?i)overall|total[ \t]+(?:formula|dough)|formule[ \t]+totale|전체[ \t]*배합|총[ \t]*배합"#
    static let overallHeaderHints = Keywords(["overall", "total", "formule", "배합"])

    /// 베이커스 퍼센트 표기 줄 — "Baker's %", "베이커스 퍼센트" ("baker's flour"는 밀가루다)
    static let bakersPercent = #"(?i)bakers?['’]?s?[ \t]*(?:%|percent|math)|베이커스?[ \t]*(?:%|퍼센트)"#
    /// 레시피 카드의 곁다리 줄 — "4.8 from 212 reviews", "Calories: 152kcal", "★★★★★ 4.8 (리뷰 127개)", "조회수 1,234", "12 comments".
    /// 열량·조회 낱말은 수 옆에 있을 때만이다 ("50g zero-calorie sweetener"·"제로 칼로리 감미료 30g"는 재료다)
    static let cardMeta =
        #"(?i)(?<![\p{L}\p{N}])(?:reviews?|ratings?|votes?|kcal|리뷰|평점|별점)(?![\p{L}\p{N}])|[0-9][ \t]*kcal|(?<![\p{L}\p{N}-])(?:calories?|칼로리|열량|조회수?|댓글|좋아요|스크랩)[ \t]*[:：]?[ \t]*[0-9]|[0-9][ \t]*(?:calories?|칼로리|comments?|views?|likes?)(?![\p{L}\p{N}])|(?<![\p{L}\p{N}])saved[ \t]+[0-9]"#
    /// 도구 목록의 머리 — 도구 낱말(앞에 두 낱말까지)과 쌍점: "Matériel :", "Mon matériel :", "Equipment:", "사용한 도구:"
    static let equipmentLead =
        #"(?i)^[^\p{L}\p{N}]*(?:[\p{L}'’]+[ \t]+){0,2}(?:mat[ée]riel|ustensiles?|[ée]quipements?|equipment|gear|tools|도구)[ \t]*[:：]"#
    static let equipmentHints = Keywords(["matériel", "materiel", "ustensile", "équipement", "equipement", "equipment", "gear", "tools", "도구"])
    /// 영양 성분의 이름 — 그 낱말뿐인 이름("Fat 1g", "탄수화물 48g", "240mg sodium")은 재료가 아니다 ("protein powder 20g"는 재료다)
    static let nutrientName =
        #"(?i)^(?:(?:total|of[ \t]+which|dont)[ \t]+)?(?:fat|saturate[ds]?(?:[ \t]+fat)?|trans[ \t]+fat|carb(?:ohydrate)?s?|sugars|(?:dietary[ \t]+)?fib(?:re|er)|protein|sodium|cholesterol|energy|énergie|glucides|lipides|protéines|fibres(?:[ \t]+alimentaires)?|sucres|acides[ \t]+gras[ \t]+saturés|탄수화물|단백질|지방|포화지방|트랜스지방|나트륨|당류|콜레스테롤|식이섬유|에너지|식염)$"#

    static func isNutrient(_ piece: String) -> Bool {
        ingredientName(from: outsideParens(piece)).rxTest(nutrientName)
    }

    /// 영양 정보·평점 줄인가 — 열량·평점 낱말이 있거나 영양 성분 조각이 둘 이상이면 줄 전체가 재료가 아니다
    /// ("Per slice: 118kcal, fat 0.7g, …, salt 0.5g"의 소금도)
    static func isCardLine(_ line: String, _ pieces: [String]) -> Bool {
        if quick(mayContain(line, cardMetaHints), false, { line.rxTest(cardMeta) }) || pieces.filter(isNutrient).count >= 2 {
            return true
        }
        // 세로줄·쉼표로 가른 칸이 수 없는 낱말(시간을 걷은 "Prep", "Cook")이거나 분량뿐인 줄 — "Prep 20 min | Cook 45 min | Serves 12"
        if !(hasScalar(line, "|") || hasScalar(line, "·") || hasScalar(line, ",")) { return false }
        let fields = line.rxSplit("[|·,]")
        func served(_ f: String) -> Bool { hasYieldLead(stripLeadingSymbols(f)) }
        return fields.contains { hasDigit($0) && served($0) } && fields.allSatisfy { served($0) || numberTokens(in: $0).isEmpty }
    }

    /// 계량 환산 메모 — "계량컵 1컵 = 240ml", "1 cup = 240 ml", "1큰술 = 15ml" (컵·스푼과 양뿐일 때만. 낱개나 재료 이름이 끼면 그 재료의
    /// 양이다: "2 eggs = 100g", "1 stick butter = 113g", "2 tsp = 10g salt")
    /// (원래 패턴(from)과 같은 뜻으로 고쳐 쓴 것 — 끝의 수·공백을 되돌려 주지 않아 공백이 길게 이어진 줄에서도 글 길이만큼만 걸린다.
    /// 웹 CONVERSION_NOTE는 BLANKS로 같은 뜻)
    static let conversionNote = RegexCache.rewritten(
        #"(?i)^(?:계량[가-힣]*[ \t]*)?[0-9]+(?:[./][0-9]+)?[ \t]*(?:cups?|컵|tsp|tbsp|tbs|ts|t|teaspoons?|tablespoons?|큰술|작은술|티스푼|스푼|숟가락|숟갈)[ \t]*=[ \t]*[0-9]++(?:[.,][0-9]++)?+[ \t]*+(?:ml|cc|g|그램)?[^\p{L}\p{N}]*$"#,
        from:
            #"(?i)^(?:계량[가-힣]*[ \t]*)?[0-9]+(?:[./][0-9]+)?[ \t]*(?:cups?|컵|tsp|tbsp|tbs|ts|t|teaspoons?|tablespoons?|큰술|작은술|티스푼|스푼|숟가락|숟갈)[ \t]*=[ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]*(?:ml|cc|g|그램)?[^\p{L}\p{N}]*$"#)
    /// 다음에 해 볼 것을 적은 줄 — "다음엔 물 390g으로", "Next time: 380g water"
    static let nextTimeWords =
        #"(?:다음[ \t]?(?:엔|에는|번엔|번에는|번에|부터는?)|next[ \t]+(?:time|bake)|la[ \t]+prochaine[ \t]+fois)(?![\p{L}\p{N}])"#
    /// 배합이 아닌 메모로 시작하는 줄 — 다음에 해 볼 것, 지난번에 한 것, 조건을 단 변형 ("Next bake: try 12g salt and 110g starter",
    /// "Last time I used 400g water", "If using whole wheat, increase water by 25g", "Si vous utilisez de la T80, ajoutez 25 g d'eau").
    /// 그 줄의 양은 쉼표로 나뉜 조각까지 모두 재료가 아니다
    static let remarkLead =
        #"(?i)^(?:\#(nextTimeWords)|(?:(?:지난|저)번(?:엔|에는|에)?|last[ \t]+time|la[ \t]+dernière[ \t]+fois|if|when|si|quand)(?![\p{L}\p{N}]))"#
    static let nextTime = #"(?i)^\#(nextTimeWords)"#
    /// 문장 뒤에 이어 쓴 다음번 계획 — "…크럼 약간 촘촘. 다음엔 물 390g으로." (그 문장 끝까지)
    static let nextTimeAfter = #"(?i)(?<=[.!?][ \t]{1,3})\#(nextTimeWords)(?:[^.!?]|\.(?=[0-9]))*"#
    /// 준비해 둔 것을 통째로 가리키는 말 — "All of the tangzhong", "탕종 전량(약 170g)", "Poolish (see above)", "르방 (위에서 만든 것
    /// 전부)". 밀가루 이름의 all("all-purpose", "all rye")은 아니다
    static let wholeWords =
        #"(?<![\p{L}\p{N}])(?:all(?![\p{L}\p{N}-]|[ \t]+(?:purpose|rye|wheat|white|spelt))|above(?![\p{L}\p{N}]))|전량|전부|모두|위의|위에서"#
    static let prepWhole = "(?i)" + wholeWords
    /// 준비해 둔 르방을 통째로 가리키는 말 — 위의 말과 "the whole levain", "the entire levain", "toute la poolish".
    /// 재료를 꾸미는 whole은 아니다 ("Whole wheat levain", "Sponge (whole milk)")
    static let wholeOf =
        "(?i)" + wholeWords
        + #"|(?<![\p{L}\p{N}])(?:the[ \t]+whole(?![ \t-]*(?:wheat|grain|meal|rye|spelt))|whole[ \t]+(?:of|thing|amount|batch|lot)|entire|toute?[ \t]+l[ae']|tous[ \t]+les)(?![\p{L}\p{N}])"#
    static let wholeOfHints = Keywords(["all", "above", "전량", "전부", "모두", "위의", "위에서", "whole", "entire", "tout", "tous"])

    static func hasWholeOf(_ line: String) -> Bool {
        quick(mayContain(line, wholeOfHints), false) { line.rxTest(wholeOf) }
    }

    static let nameTrim: Set<Unicode.Scalar> = [" ", "\t", "\u{00A0}", "\u{202F}", "\u{2009}", ":", "·", ".", "-", "—", "|"]

    /// 이름에서 걷어낼 수와 단위
    static let nameAmount = RegexCache.digitFirst(
        #"(?i)(?<![A-Za-z0-9])(?:[0-9]+[ \t]+)?[0-9]+(?:/[0-9]+|(?:[ \u00A0\u202F\u2009][0-9]{3})*(?:[.,][0-9]+)?)[ \t\u00A0\u202F\u2009]*(?:%|(?:\#(pctWords)|\#(massUnits)|\#(measureUnits))(?![\p{L}\p{M}\p{N}_])|(?:\#(massUnits))(?:에|을|를|과|와|으로|로|이랑|랑|하고|은|는|이|가|도)(?![가-힣]))?"#)

    /// 낱개로 센 달걀 — 1: 달걀 낱말
    static let eggCount =
        #"(?i)(?<![A-Za-z0-9])[0-9]+[ \t]+((?:(?:whole[ \t]+)?eggs?|[œo]e?ufs?|jaunes?|yolks?)(?![\p{L}\p{M}\p{N}_]))"#
    static let eggCountHints = Keywords(["egg", "œuf", "oeuf", "œf", "oef", "uf", "jaune", "yolk"])

    static func hasEggCount(_ s: String) -> Bool {
        quick(hasDigit(s) && mayContain(s, eggCountHints), false) { s.rxTest(eggCount) }
    }

    /// 숫자·단위를 걷어낸 재료 이름
    static func ingredientName(from line: String) -> String {
        nameMemo.value(for: line, readIngredientName)
    }

    static let nameMemo = Memo<String>(size: 1024)

    private static func readIngredientName(_ line: String) -> String {
        var s: String
        if hasEggCount(line) {
            // 낱개를 세는 달걀 낱말은 단위이면서 이름이다 — 괄호 밖에서는 수만 걷는다 ("1 egg (50g)" → "egg")
            let (around, counted) = splitOutside(line, eggCount)
            s = ""
            for (i, x) in around.enumerated() {
                if i > 0 { s += counted[i - 1].rxReplacing(eggCount) { $0.group(1) ?? "" } }
                s += hasDigit(x) ? x.rxReplacingOccurrences(of: nameAmount, with: "") : x
            }
        } else {
            s = hasDigit(line) ? line.rxReplacingOccurrences(of: nameAmount, with: "") : line
        }
        // 빈 괄호와, 이어 쓴 양("Flour 400g + 100g")이 남긴 끝의 '+'
        if hasScalar(s, "(") { s = s.rxReplacingOccurrences(of: #"\([ \t]*\)"#, with: "") }
        if hasScalar(s, "+") { s = s.rxReplacingOccurrences(of: #"(?<![ \t])[ \t]*\+[ \t]*$"#, with: "") }
        s = stripLeadingSymbols(s)
        return trimCharacters(s, nameTrim)
    }

    /// 재료 이름 — 앱 배합표 행은 두 칸 띄운 그램 앞까지라("Tipo 00  400.0 g  (40.0%)") 이름 속 단독 숫자를 양으로
    /// 걷어내지 않는다. 두 칸 구분이 없으면(OCR·손으로 고친 줄) 일반 규칙
    static func rowName(_ line: String, fiche: Bool) -> String {
        guard fiche, let m = line.rxFirst(#"^.*?[^ \t](?=[ \t]{2,}[0-9])"#) else { return ingredientName(from: line) }
        return trimCharacters(stripLeadingSymbols(m.text), nameTrim)
    }

    static let listMarker = #"^[A-Za-z0-9]{1,3}(?:\.(?![0-9])|\))[ \t]*"#
    /// 대화 내보내기의 줄 머리 — "[이름] [오후 3:12] "
    static let chatLead =
        #"^\[[^\]\[]{1,20}\][ \t]*\[(?:(?:오전|오후|[AaPp][Mm])[ \t]*)?[0-9]{1,2}:[0-5][0-9](?:[ \t]*[AaPp][Mm])?\][ \t]*"#
    /// 번호를 붙인 줄 — "1) …", "2. …"
    static let numberedStep = #"^[ \t]*[0-9]{1,2}(?:\.(?![0-9])|\))"#
    /// 줄 머리의 단계·날 표시 — "Step 2", "Day 1", "2단계", "1일차", 굽는 날을 기준으로 센 날("D-1", "D-day", "D+1", "J-1", 시각 앞의
    /// "J")과 지난 시간("T+5:00"). 밀가루 등급 "T-65"는 아니다
    static let stepLead =
        #"(?i)^(?:(?:step|étape|etape|day|jour|part|partie|phase|stage|batch)[ \t]*[0-9]{1,2}(?![0-9%]|[.,:][0-9]|[ \t]?(?:kg|g|ml)(?![\p{L}\p{N}])|[ \t]+\#(breadSize)(?:\#(breadNouns))(?![\p{L}\p{N}]))|[0-9]{1,2}[ \t]*(?:단계|일[ \t]?차|일째)|[DJ][ \t]?[-+][ \t]?(?:[0-9]{1,2}|day)(?![\p{L}\p{N}])|D[ \t]?day(?![\p{L}\p{N}])|J(?=[ \t]+[0-9])|T[ \t]?\+[ \t]?[0-9]{1,2}(?::[0-5][0-9])?(?![\p{L}\p{N}:]))[ \t]*[:.)–—-]?[ \t]*"#

    /// 줄 머리의 "G." "1)" 꼴 기호를 뗀 글 (웹 `replace(LIST_MARKER, '')`) — 로마자·숫자 1~3자 뒤가 마침표나 닫는 괄호일 때만 맞는다
    static func withoutListMarker(_ s: String) -> String {
        var letters = 0
        var may = false
        for byte in s.utf8 {
            if (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) {
                letters += 1
                if letters > 3 { break }
            } else {
                may = letters >= 1 && (byte == 0x2E || byte == 0x29)
                break
            }
        }
        return quick(may, s) { s.rxReplacingOccurrences(of: listMarker, with: "") }
    }

    /// 단계·날 표시로 시작할 수 있는가 — stepLead의 첫 글자(수, s·é·e·d·j·t와 ICU가 s로 읽는 ſ)
    static func mayStartStep(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first else { return false }
        switch first.value {
        case 0x30...0x39, 0x53, 0x73, 0x017F, 0xC9, 0xE9, 0x45, 0x65, 0x44, 0x64, 0x4A, 0x6A, 0x54, 0x74, 0x50, 0x70, 0x42, 0x62:
            return true
        default: return false
        }
    }

    /// 단계·날 번호로 시작하는 줄인가 ("2단계: 반죽 만들기", "Step 2 – Dough", "Day 1 – evening: build the levain", "D-1 22:00 르방: …")
    static func hasStepLead(_ line: String) -> Bool {
        let s = withoutListMarker(trim(line))
        return quick(mayStartStep(s), false) { s.rxTest(stepLead) }
    }

    /// 제목 후보에서 "G." "1)" 같은 머리 기호와 앱 배합표 제목 줄의 꾸밈("〔캉파뉴〕 fiche technique") 제거.
    /// 마침표 바로 뒤에 숫자가 오면 머리 기호가 아니라 소수다 — "7.5g salt"의 "7."을 떼면 소금 5g이 된다
    static func cleanTitle(_ line: String) -> String {
        var s = trim(line)
        // 대화 내보내기의 머리("[엄마] [오후 3:12] 강력분 500g에 …")는 줄의 글이 아니다
        s = quick(s.utf16.first == 0x5B, s) { s.rxReplacingFirst(of: chatLead, with: "") }
        s = withoutListMarker(s)
        // 단계 표기("Step 2: add water", "Étape 1 —", "2단계.", "D-1")의 번호는 양이 아니다
        s = quick(mayStartStep(s), s) { s.rxReplacingFirst(of: stepLead, with: "") }
        s = quick(s.unicodeScalars.contains { $0.value >= 0x300C && $0.value <= 0x3015 }, s) {
            s.rxReplacingOccurrences(of: #"[〔〕【】「」]"#, with: "")
        }
        s = quick(mayContain(s, ficheKeywords), s) {
            // "Baguette — fiche technique", "Fiche technique : Pain au levain" (구분 기호까지 뗀다)
            s.rxReplacingFirst(of: #"(?i)(?<![ \t])[ \t]*(?:[—–:-][ \t]*)?fiche[ \t]+technique[ \t]*$"#, with: "")
                .rxReplacingFirst(of: #"(?i)^fiche[ \t]+technique[ \t]*[—–:-][ \t]*(?=\S)"#, with: "")
        }
        return trim(s)
    }

    /// 줄 끝의 꾸밈(글자·숫자가 아닌 것들) 가운데 marks의 글자가 있는가 — 뒤에서부터 한 번만 훑는다 ("…la veille. 🙂"의 마침표)
    static func endsWithMark(_ line: String, _ marks: Set<Unicode.Scalar>) -> Bool {
        for scalar in line.unicodeScalars.reversed() {
            if marks.contains(scalar) { return true }
            if String(scalar).rxTest(#"[\p{L}\p{N}]"#) { return false }
        }
        return false
    }

    /// 줄 끝의 이모지·문장부호 (!·?는 남긴다) — 뒤보기는 기호가 길게 이어진 줄에서 처음 한 번만 훑게 한다
    static let trailingSymbols = #"(?<![^\p{L}\p{N}!?])[^\p{L}\p{N}!?]+$"#

    /// 줄 끝의 이모지·문장부호를 걷어낸 글 (웹 `replace(TRAILING_SYMBOLS, '')`) — 글자·숫자·!·?로 끝나면 걷을 것이 없다
    static func withoutTrailingSymbols(_ s: String) -> String {
        quick(!endsWithWordCharacter(s), s) { s.rxReplacingOccurrences(of: trailingSymbols, with: "") }
    }

    /// 로마자·숫자·한글·!·?로 끝나는가
    static func endsWithWordCharacter(_ s: String) -> Bool {
        guard let last = s.unicodeScalars.last else { return false }
        switch last.value {
        case 0x21, 0x3F, 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xAC00...0xD7A3: return true
        default: return false
        }
    }

    /// 로마자·숫자·한글로 시작하는가
    static func startsWithLetterOrDigit(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first else { return false }
        switch first.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xAC00...0xD7A3: return true
        default: return false
        }
    }

    /// 제목 끝의 꾸밈 기호 — 닫는 괄호·%·!·?는 이름의 일부다. 끝의 이모지는 판정하는 동안 남겨 두고 돌려줄 이름에서만 걷는다(finishTitle)
    /// (앞보기는 기호가 길게 이어진 줄에서 그 첫머리만 보게 한다)
    static let titleTrailing = #"(?<![ \t*=~_#:|·•,–—-])[ \t*=~_#:|·•,–—-]+$"#
    /// 짝이 맞지 않을 때만 걷는 닫는 기호와 그 짝
    static let titleClosers: [Unicode.Scalar: Unicode.Scalar] = [
        "]": "[", ">": "<", "》": "《", "≫": "≪", "»": "«", "\"": "\"", "”": "“", "'": "'", "’": "‘",
    ]

    /// 제목 끝의 꾸밈을 걷는다 — "[주말 캉파뉴]"(머리 기호는 이미 걷혔다) → "주말 캉파뉴", "**Recipe**" → "Recipe",
    /// "my usual loaf:" → "my usual loaf". 짝이 맞는 따옴표·괄호('Baguette "Tradition"', "빵 [2호]")는 남긴다
    static func trimTitleEnd(_ title: String) -> String {
        var t = title
        while true {
            t = t.rxReplacingOccurrences(of: titleTrailing, with: "")
            guard let last = t.unicodeScalars.last, let opener = titleClosers[last] else { return t }
            let body = String(t.unicodeScalars.dropLast())
            // 여는 짝이 남아 있으면 이름의 일부다 (같은 글자로 여닫는 따옴표는 앞에 하나 더 있을 때)
            let bodyScalars = body.unicodeScalars
            if opener == last ? bodyScalars.filter({ $0 == last }).count % 2 == 1 : bodyScalars.contains(opener) {
                return t
            }
            t = body
        }
    }

    /// 유니코드 17이 그림 글자(Extended_Pictographic)에서 뺀 기호 689자(★ ♪ ☐ 같은 글꼴 기호·마작패·트럼프 …) — iOS 17·18의 유니코드
    /// 자료는 아직 그림 글자로 본다. OS마다 이름이 달라지지 않게 늘 그림 글자가 아닌 것으로 본다 (웹 UNICODE17_NON_PICTOGRAPHS와 같은 범위)
    static let unicode17NonPictographs: [ClosedRange<UInt32>] = [
        0x2388...0x2388, 0x2605...0x2605, 0x2607...0x260D, 0x260F...0x2610, 0x2612...0x2612, 0x2616...0x2617,
        0x2619...0x261C, 0x261E...0x261F, 0x2621...0x2621, 0x2624...0x2625, 0x2627...0x2629, 0x262B...0x262D,
        0x2630...0x2637, 0x263B...0x263F, 0x2641...0x2641, 0x2643...0x2647, 0x2654...0x265E, 0x2661...0x2662,
        0x2664...0x2664, 0x2667...0x2667, 0x2669...0x267A, 0x267C...0x267D, 0x2680...0x2685, 0x2690...0x2691,
        0x2698...0x2698, 0x269A...0x269A, 0x269D...0x269F, 0x26A2...0x26A6, 0x26A8...0x26A9, 0x26AC...0x26AF,
        0x26B2...0x26BC, 0x26BF...0x26C3, 0x26C6...0x26C7, 0x26C9...0x26CD, 0x26D0...0x26D0, 0x26D2...0x26D2,
        0x26D5...0x26E8, 0x26EB...0x26EF, 0x26F6...0x26F6, 0x26FB...0x26FC, 0x26FE...0x2701, 0x2703...0x2704,
        0x270E...0x270E, 0x2710...0x2711, 0x2765...0x2767, 0x1F000...0x1F003, 0x1F005...0x1F02B,
        0x1F030...0x1F093, 0x1F0A0...0x1F0AE, 0x1F0B1...0x1F0BF, 0x1F0C1...0x1F0CE, 0x1F0D1...0x1F0F5,
        0x1F10D...0x1F10F, 0x1F12F...0x1F12F, 0x1F16C...0x1F16F, 0x1F1AD...0x1F1AD, 0x1F260...0x1F265,
        0x1F322...0x1F323, 0x1F394...0x1F395, 0x1F398...0x1F398, 0x1F39C...0x1F39D, 0x1F3F1...0x1F3F2,
        0x1F3F6...0x1F3F6, 0x1F4FE...0x1F4FE, 0x1F546...0x1F548, 0x1F54F...0x1F54F, 0x1F568...0x1F56E,
        0x1F571...0x1F572, 0x1F57B...0x1F586, 0x1F588...0x1F589, 0x1F58E...0x1F58F, 0x1F591...0x1F594,
        0x1F597...0x1F5A3, 0x1F5A6...0x1F5A7, 0x1F5A9...0x1F5B0, 0x1F5B3...0x1F5BB, 0x1F5BD...0x1F5C1,
        0x1F5C5...0x1F5D0, 0x1F5D4...0x1F5DB, 0x1F5DF...0x1F5E0, 0x1F5E2...0x1F5E2, 0x1F5E4...0x1F5E7,
        0x1F5E9...0x1F5EE, 0x1F5F0...0x1F5F2, 0x1F5F4...0x1F5F9, 0x1F6C6...0x1F6CA, 0x1F6D3...0x1F6D4,
        0x1F6E6...0x1F6E8, 0x1F6EA...0x1F6EA, 0x1F6F1...0x1F6F2, 0x1F774...0x1F77F, 0x1F7D5...0x1F7D9,
        0x1F8B0...0x1F8BB, 0x1F8C0...0x1F8C1, 0x1F8D0...0x1F8D8, 0x1FA00...0x1FA57, 0x1FA60...0x1FA6D,
    ]

    /// 이름 끝의 그림 글자 — 이모지(그림 글자·국기·피부색·태그 글자)와 이체 선택자·잇기(ZWJ)·키캡 테두리. 상표 기호 ©·®·™는 이름의
    /// 일부다 ("KAMUT®"). 유니코드 17이 그림 글자에서 뺀 기호도 이름의 일부다 ("식빵 ★") (웹 NAME_PICTOGRAPH)
    static func isNamePictograph(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1F1E6...0x1F1FF, 0x1F3FB...0x1F3FF, 0xE0020...0xE007F, 0xFE0E, 0xFE0F, 0x200D, 0x20E3: return true
        case 0xA9, 0xAE, 0x2122: return false
        default:
            // 로마자·한글 음절에는 그림 글자가 없다 (©·®는 U+00A9·U+00AE)
            let plain = scalar.value <= 0xA8 || (0xAC00...0xD7A3).contains(scalar.value)
            if !plain, unicode17NonPictographs.contains(where: { $0.contains(scalar.value) }) { return false }
            return quick(!plain, false) { String(scalar).rxTest(#"^\p{Extended_Pictographic}$"#) }
        }
    }

    /// 공백 — 탭과 띄어쓰기 글자 모두(U+3000·NBSP …, 웹 `[\p{Zs}\t]`)
    static func isNameSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\t" || scalar.properties.generalCategory == .spaceSeparator
    }

    /// 돌려줄 이름 — 끝의 그림 글자·공백(과 chars의 글자)을 걷고 앞의 공백을 걷은 뒤, 겹친 공백은 한 칸으로 줄인다 ("올리브유  ❤️" →
    /// "올리브유", "강력분　" → "강력분"). 이름의 일부인 ')'·'%'·숫자는 남긴다. 판정에는 쓰지 않는다 — 내보내는 이름만 고친다 (웹 finishName).
    /// 재료 이름(line — 그 재료 줄)의 그림 글자는 남는 이름이 아는 재료면 모두("500g bread flour 🌾", "강력분 🌾 500g"), 아니면 줄 끝에서
    /// 양 뒤에 붙인 꾸밈만큼만 걷는다 — 이름 자리의 그림 글자가 이름일 수 있다("무염 🧈 30g"). 제목은 모두 걷는다
    static func finishName(_ name: String, _ chars: Set<Unicode.Scalar>, line: String? = nil) -> String {
        let scalars = Array(name.unicodeScalars)
        var end = scalars.count
        var pictures: Int? = line == nil ? Int.max : nil
        while end > 0 {
            let c = scalars[end - 1]
            if isNameSpace(c) || chars.contains(c) {
                end -= 1
                continue
            }
            guard isNamePictograph(c) else { break }
            if pictures == nil { pictures = pictureBudget(scalars, end, chars, line!) }
            guard let left = pictures, left > 0 else { break }
            pictures = left - 1
            end -= 1
        }
        var start = 0
        while start < end, isNameSpace(scalars[start]) { start += 1 }
        var out = String.UnicodeScalarView()
        var spaced = false
        for scalar in scalars[start..<end] {
            if isNameSpace(scalar) {
                spaced = true
                continue
            }
            if spaced {
                out.append(" ")
                spaced = false
            }
            out.append(scalar)
        }
        return String(out)
    }

    /// 제목 끝에서 걷는 꾸밈 기호 (titleTrailing의 글자)
    static let titleTrim: Set<Unicode.Scalar> = [" ", "\t", "*", "=", "~", "_", "#", ":", "|", "·", "•", ",", "–", "—", "-"]

    /// 재료 이름 끝에서 걷을 그림 글자의 수 — 끝의 그림 글자·공백을 뗀 이름이 아는 재료면 모두, 아니면 줄 끝의 꾸밈만큼 (웹 pictureBudget)
    static func pictureBudget(_ scalars: [Unicode.Scalar], _ end: Int, _ chars: Set<Unicode.Scalar>, _ line: String) -> Int {
        var k = end
        while k > 0, isNameSpace(scalars[k - 1]) || chars.contains(scalars[k - 1]) || isNamePictograph(scalars[k - 1]) { k -= 1 }
        return ingredientKind(String(String.UnicodeScalarView(scalars[0..<k]))) != nil ? Int.max : amountDecoration(line)
    }

    /// 줄 끝에서 양 뒤에 붙인 꾸밈 그림 글자의 수 — "올리브유 20g ❤️"는 2(❤ + 이체 선택자), "올리브유 3% 🫒"는 1. 이름 자리의 그림
    /// 글자("무염 🧈 30g", 양이 앞선 "500g Raisins 🇫🇷")는 이름의 일부라 세지 않는다 (웹 amountDecoration)
    static func amountDecoration(_ line: String) -> Int {
        let scalars = Array(line.unicodeScalars)
        var end = scalars.count
        var pictures = 0
        while end > 0, isNameSpace(scalars[end - 1]) || isNamePictograph(scalars[end - 1]) {
            if !isNameSpace(scalars[end - 1]) { pictures += 1 }
            end -= 1
        }
        guard pictures > 0 else { return 0 }
        let shape = amountShape(String(String.UnicodeScalarView(scalars[0..<end])))
        return shape.before && !shape.after ? pictures : 0
    }

    /// 돌려줄 레시피 이름 — 재료 이름과 같이 끝의 그림 글자를 걷는다 ("Country loaf 🍞" → "Country loaf"). 걷고 한 자소만 남으면("빵 🍞")
    /// 걷지 않는다
    static func finishTitle(_ title: String) -> String {
        let t = finishName(trimTitleEnd(finishName(title, titleTrim)), titleTrim)
        return t.count < 2 ? title : t
    }

    /// 줄 머리의 이모지·글머리표("🍞 ", "▪️", "• ", "✔️ ") — 여는 괄호는 남긴다
    static func stripLeadingSymbols(_ s: String) -> String {
        // 글자·숫자·여는 괄호로 시작하면(대부분의 줄) 뗄 것이 없다
        quick(!(startsWithLetterOrDigit(s) || s.utf8.first == 0x28), s) {
            s.rxReplacingOccurrences(of: #"^[^\p{L}\p{N}(]+"#, with: "")
        }
    }

    /// 날짜(월/일, 날이 두 자리면 월.일)로 시작하는 제목인가 — "12/3 굽기 기록", "12/14 깜빠뉴 기록", "12.19 캄파뉴". 그 줄의 수가 그 분수 하나뿐이고 단위가 없으며
    /// ("1/2 cup …"), 부엌에서 쓰는 분수(분모 2·3·4·8의 진분수 — "1/2 lemon")가 아닐 때다
    static func isDatedTitle(_ line: String) -> Bool {
        // 날짜를 이름 뒤에 적은 제목도 같다 — "깜빠뉴 12/14", "Sourdough 3/7"
        guard
            let m = quickMatch(startsWithLetterOrDigit(line), {
                line.rxFirst(#"^(1[0-2]|[1-9])(?:/([12][0-9]|3[01]|[1-9])|\.([12][0-9]|3[01]))[ \t]+\p{L}"#)
                    ?? line.rxFirst(#"^\p{L}[^0-9]*[ \t](1[0-2]|[1-9])/([12][0-9]|3[01]|[1-9])$"#)
            }),
            let month = m.group(1).flatMap(Double.init), let day = (m.group(2) ?? m.group(3)).flatMap(Double.init)
        else { return false }
        let tokens = numberTokens(in: line)
        return tokens.count == 1 && tokens[0].kind == .bare && !(month < day && [2, 3, 4, 8].contains(day))
    }

    /// 줄 머리의 대괄호 머리글 — 1: 괄호 속의 글
    static let bracketHead = #"^[ \t]*[\[【<〈]([^\]】>〉]{1,20})[\]】>〉]"#

    /// 제목 후보에서 걷어낼 분량 괄호에 든 낱말 — "무화과 호두 캄파뉴 (2개 분량)", "캄파뉴 (2개)"
    static let countWord = #"(?i)분량|인분|개|판|덩어리|덩이|loaf|loaves|servings?"#

    /// 재료보다 앞선, 그램 없는 줄이 레시피 이름이면 그 이름, 아니면 nil.
    /// % 표기만 있는 줄("캉파뉴 75%")도 이름이 된다
    static func titleCandidate(_ line: String) -> String? {
        // 분량 괄호는 하나만 걷는다 (짝이 맞는 괄호를 하나씩 본다 — 여는 괄호가 길게 이어진 줄에서도 글 길이만큼만 걸린다)
        let count = parenSpans(line).first { a, b in line.utf16Slice(a + 1, b).rxTest(countWord) }
        let s =
            count.map {
                (line.utf16Slice(0, $0.0) + " " + line.utf16Slice($0.1 + 1)).rxReplacingOccurrences(
                    of: #"[ \t]{2,}"#, with: " ")
            } ?? line
        let tokens = numberTokens(in: s)
        guard tokens.allSatisfy({ $0.kind == .percent }) else { return nil }
        // 앞뒤 꾸밈("[주말 캉파뉴]", "**Recipe**", "my usual loaf:")과 이름 라벨("레시피 이름: …", "Recipe: …"), 수를 걷어 비어 버린
        // 괄호("Pain de campagne (version 2)" → "Pain de campagne ()")는 이름이 아니다
        let t = trimTitleEnd(
            stripLeadingSymbols(cleanTitle(s))
                .rxReplacingFirst(
                    of:
                        #"(?i)^(?:레시피[ \t]*(?:이름|명)|제목|이름|recipe(?:[ \t]+name)?|title|name|recette|nom|titre)[ \t]*[:：][ \t]*(?=[^ \t])"#,
                    with: ""
                )
                .rxReplacingOccurrences(of: #"(?<![ \t])[ \t]*\([ \t]*\)"#, with: ""))
        guard t.count >= 2 else { return nil }
        // 베이커스 % 표의 재료 한 줄("강력분 100%", "르방 20%")은 이름이 아니다
        if !tokens.isEmpty {
            let rest = trim(
                ingredientName(from: t)
                    .rxReplacingOccurrences(of: #"(?i)(?<!\p{L})(?:liquide|dur|리퀴드|뒤흐)(?!\p{L})"#, with: ""))
            // 글자 없이 %만 남은 줄("75%", "(75%)")은 이름이 아니다
            if !hasLetter(rest) { return nil }
            if !rest.unicodeScalars.contains(where: isSpace),
                matchesFlour(rest) || matchesLevain(rest) || matchesWater(rest) || matchesSalt(rest)
            {
                return nil
            }
        }
        // "…레시피 공유해요 🙌" 같은 서술문은 이름이 아니다 — 끝의 이모지·문장부호를 걷어내고 본다
        let end = withoutTrailingSymbols(t)
        if isChatty(end) { return nil }
        // 주소가 든 줄(앱 공유 텍스트의 끝줄 "— Doughmetry · narudoc.github.io/…", 블로그 링크)은 이름이 아니다
        if t.rxTest(webAddress) { return nil }
        return t
    }

    /// 서술문 끝 — 요·죠·!·?는 늘, 다·네는 앞 글자가 '니'이거나 받침이 ㄴ·ㅄ·ㅆ일 때만
    /// (한다·섞는다·없다·구웠다·맛있네·입니다). '파네토네'·'할라피뇨 체다' 같은 빵 이름은 남긴다.
    /// 양만 적은 재료 한 줄에 붙은 느낌표·물음표("50g whole wheat flour !", "T80 100g !")는 꾸밈이다
    static func isChatty(_ end: String) -> Bool {
        let scalars = end.unicodeScalars
        guard let last = scalars.last else { return false }
        if last == "요" || last == "죠" { return true }
        if last == "!" || last == "?" {
            return !isBareRow(end.rxReplacingOccurrences(of: #"(?<![ \t!?])[ \t!?]+$"#, with: ""))
        }
        guard last == "다" || last == "네" else { return false }
        let beforeLast = scalars.index(before: scalars.endIndex)
        guard beforeLast > scalars.startIndex else { return false }
        let prev = scalars[scalars.index(before: beforeLast)]
        if prev == "니" { return true }
        let c = Int(prev.value) - 0xAC00
        return c >= 0 && c < 11172 && [4, 18, 20].contains(c % 28)
    }

    /// 양만 적은 재료 한 줄인가 — 양이 하나이고 줄의 처음이나 끝에 있다 ("소금 10g", "50g whole wheat flour"; "소금 10g 넣기"는 단계다).
    /// 무게 단위가 있거나 아는 재료일 때만 ("Loaf number 12"는 아니다)
    static func isBareRow(_ line: String, anyName: Bool = false) -> Bool {
        let lead = stripLeadingSymbols(outsideParens(line))
        let amounts = numberTokens(in: lead).filter { $0.kind == .mass || $0.kind == .bare }
        guard amounts.count == 1 else { return false }
        let shape = amountShape(lead)
        return shape.before != shape.after && (anyName || amounts[0].kind == .mass || ingredientKind(lead) != nil)
    }

    static let webAddress =
        #"(?i)https?://|www\.|(?<![\p{L}\p{N}])[a-z0-9-]+\.(?:com|net|org|io|kr|co|me|app|ly)(?![\p{L}\p{N}])"#

    /// 물 줄에 붙은 바시나주 부연 — "물 340g (+ 바시나주 25g)", "물 340g + 바시나주 25g",
    /// "물 365g (바시나주 25g 포함)". 키워드 앞이 물 줄이고 앞뒤에 각자 양이 있을 때만 나눈다
    /// ('포함'이면 앞의 양에서 뺀다). 아니면 nil — 줄 전체가 바시나주다
    static func bassinageClause(_ line: String) -> (water: Double, bassinage: Double)? {
        // 원문에서 찾는다 — 소문자로 바꾼 글의 자리는 원문과 어긋날 수 있다 ("İ")
        guard let keyword = line.rxFirst(bassinageWord) else { return nil }
        // 물의 양 뒤 괄호에 그 내역을 적었으면("물 380g (오토리즈 350g + 바시나주 30g)", "Water 380g (350g for autolyse + 30g bassinage)" —
        // 괄호 속 양의 합이 괄호 밖의 양이다) 바시나주라고 적은 몫만 바시나주고 나머지가 물이다
        if let span = parenSpans(line).first(where: { $0.0 < keyword.index && keyword.index < $0.1 }) {
            let outer = outsideParens(line)
            let whole = matchesWater(outer) ? pickGrams(outer) : nil
            let inner = line.utf16Slice(span.0 + 1, span.1)
            let part = pickGrams(inner.rxSplit("[+,]").first(where: { $0.rxTest(bassinageWord) }) ?? "")
            let sum = numberTokens(in: inner).reduce(0.0) { $0 + ($1.kind == .mass || $1.kind == .bare ? $1.value : 0) }
            if let whole, let part, part > 0, whole > part, abs(sum - whole) < 1e-6 { return (whole - part, part) }
        }
        let head = line.utf16Slice(0, keyword.index)
        let tail = line.utf16Slice(keyword.end)
        let water = pickGrams(head)
        let extra = pickGrams(tail)
        guard matchesWater(head), let water, water > 0 else { return nil }
        guard let extra, extra > 0 else { return nil }
        if includes(tail, "포함") { return water > extra ? (water - extra, extra) : nil }
        return (water, extra)
    }

    static let ficheKeywords = Keywords(["fiche"])

    /// 배합표 제목 줄 — "〔캉파뉴〕 fiche technique" (손으로 쓴 "Baguette — fiche technique" 포함)
    static let ficheTitle = #"(?i)fiche[ \t]+technique[ \t]*$"#

    static func isFicheTitle(_ line: String) -> Bool {
        quick(mayContain(line, ficheKeywords), false) { line.rxTest(ficheTitle) }
    }

    /// 붙여넣기에서 바뀐 공백(NBSP류)을 보통 공백으로
    static func plainSpaces(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0 == "\u{00A0}" || $0 == "\u{202F}" || $0 == "\u{2009}" }) else {
            return s
        }
        return String(
            String.UnicodeScalarView(
                s.unicodeScalars.map { $0 == "\u{00A0}" || $0 == "\u{202F}" || $0 == "\u{2009}" ? " " : $0 }))
    }

    /// 앱이 쓴 배합표 제목 줄 — 이름을 〔 〕로 감싼다. 1: 줄 머리의 인용·글머리 기호("> ", "- ")나 대화 머리
    /// ("[지혜] [오후 3:15] "), 2: 레시피 이름. 뒤에 붙은 꾸밈("✅", "(12/12 버전)")은 버린다.
    /// 이 제목은 이름으로만 읽고(이름에 숫자·재료 낱말·섹션 낱말이 있어도 — "캉파뉴 2", "호밀 100", "르방 캉파뉴 만들기"),
    /// 그 뒤의 재료 행은 자리로 읽는다(ficheRow). 손으로 쓴 배합표는 예전처럼 낱말로 읽는다
    static let appFicheTitlePattern = #"(?i)^([^〔]*)〔(.*)〕[ \t]*fiche[ \t]+technique(?![\p{L}\p{N}]).*$"#

    static func appFicheTitle(_ line: String) -> (prefix: String, name: String)? {
        guard hasScalar(line, "〔"), let m = line.rxFirst(appFicheTitlePattern) else { return nil }
        return (m.group(1) ?? "", m.group(2) ?? "")
    }

    /// 앱 배합표의 재료 행 — "이름␠␠900.0 g␠␠(90.0%)". 이름과 그램 사이가 두 칸이고 단위는 늘 g다.
    /// 1: 이름, 2: 그램, 3: % 괄호 안(밀가루·소금·르방·액체·이스트·기타 행 — 물·바시나주·합계 행에는 없다).
    /// 액체 행은 끝에 "· 수분 88.0%"가 붙는다
    static let ficheRowPattern =
        #"(?i)^[ \t]*(.*?[^ \t])[ \t]{2,}([0-9]+(?:\.[0-9]+)?)[ \t]*g(?:[ \t]+\(([^()]*%)\))?(?:[ \t]*·[ \t]*(?:수분|water)[ \t]*[0-9]+(?:\.[0-9]+)?[ \t]*%)?[ \t]*$"#
    /// 공백이 한 칸으로 줄었거나(웹 게시판·사진 인식) 이름 뒤에 쌍점을 붙인 행 — % 괄호로 끝나는 행만 받는다.
    /// % 괄호가 없는 행(물·합계·"분할 2개 — 개당 950.0 g")은 일반 규칙으로 읽는다
    static let ficheRowLoosePattern =
        #"(?i)^[ \t]*(.*?[^ \t:：])[ \t]*[:：]?[ \t]+([0-9]+(?:\.[0-9]+)?)[ \t]*g[ \t]+\(([^()]*%)\)(?:[ \t]*·[ \t]*(?:수분|water)[ \t]*[0-9]+(?:\.[0-9]+)?[ \t]*%)?[ \t]*$"#

    struct FicheRow: Sendable {
        /// 제목 줄과 같은 머리 기호를 떼고 공백을 맞춘 줄
        var text: String
        var name: String
        var grams: Double
        /// % 괄호가 있는 행인가
        var pct: Bool
    }

    /// 앱 배합표 제목 뒤의 줄이 재료 행이면 그 값. 제목 줄과 같은 머리 기호(prefix — 메일 인용 "> ")나 행에만 붙은
    /// 글머리표("- ", "• " — 메모 앱이 목록으로 바꾼 행)는 떼고, 붙여넣기에서 바뀐 공백(NBSP류·탭)은 두 칸 구분으로 맞춘다
    static func ficheRow(_ rawLine: String, prefix: String) -> FicheRow? {
        // 행은 늘 "숫자 g"가 있다
        guard hasDigit(rawLine) else { return nil }
        let line = plainSpaces(rawLine)
        let body: String
        if !prefix.isEmpty, line.utf8.starts(with: prefix.utf8) {
            body = line.utf16Slice(prefix.utf16.count)
        } else {
            // 글자·숫자로 시작하는 행에는 글머리표가 없다
            body = quick(!startsWithLetterOrDigit(line), line) {
                line.rxReplacingFirst(of: #"^[ \t]*[-*•▪◦·–—][ \t]+(?=\S)"#, with: "")
            }
        }
        let text = hasScalar(body, "\t") ? body.replacingOccurrences(of: "\t", with: "  ", options: .literal) : body
        // 느슨한 꼴은 % 괄호가 있는 줄에서만 맞춰 본다 (공백이 길게 이어진 줄을 거듭 훑지 않게)
        guard
            let m = text.rxFirst(ficheRowPattern)
                ?? (includes(text, "%)") ? text.rxFirst(ficheRowLoosePattern) : nil),
            let grams = m.group(2).flatMap(Double.init)
        else { return nil }
        return FicheRow(text: text, name: m.group(1) ?? "", grams: grams, pct: m.has(3))
    }

    /// 배합표의 이스트 행 이름 — 웹 "이스트 (생이스트)"·iOS "인스턴트 이스트"·영어 "Fresh yeast"처럼 이스트 낱말뿐인 이름
    static func isFicheYeastLabel(_ label: String) -> Bool {
        label.rxTest(#"(?i)이스트|yeast"#)
            && label.rxReplacingOccurrences(
                of: #"(?i)생이스트|이스트|인스턴트|드라이|yeast|fresh|instant|dry|[^\p{L}]"#, with: ""
            ).isEmpty
    }

    /// 배합표 르방 행 이름에 적힌 수분율(0~) — "르방 (리퀴드 liquide 100%)", "Stiff levain 50%". 르방 행이 아니면 nil
    static func ficheLevainHydration(_ label: String) -> Double? {
        guard matchesLevain(label), let m = label.rxFirst(#"([0-9]+(?:\.[0-9]+)?)[ \t]*%"#),
            let pct = m.group(1).flatMap(Double.init)
        else { return nil }
        return pct / 100
    }

    /// 배합표의 소금 행 이름 (앱 라벨 그대로)
    static let ficheSaltLabel = #"(?i)^(?:소금|salt)$"#

    /// 앱 배합표 액체 행의 수분 표기 — "요거트  100.0 g  (10.0%) · 수분 90.0%"(영어 "· water 90.0%").
    /// 표기를 뗀 줄과 수분 비율(0~1), 없으면 nil
    static func waterRatioNote(_ line: String) -> (rest: String, ratio: Double)? {
        // 배합표가 늘 앞에 쓰는 퍼센트 괄호에 묶는다 — "강력분 500g · 수분 70%"는 밀가루다
        guard hasScalar(line, "·"),
            let m = line.rxFirst(#"(?i)\)[ \t]*·[ \t]*(?:수분|water)[ \t]*([0-9]+(?:\.[0-9]+)?)[ \t]*%[ \t]*$"#),
            let v = m.group(1).flatMap(Double.init), v <= 100
        else { return nil }
        return (line.utf16Slice(0, m.index + 1), v / 100)
    }

    /// 르방 줄에 적힌 수분율 (없으면 nil) — 양보다 앞선 30~150%("르방 (리퀴드 liquide 80%)  200.0 g",
    /// "levain liquide à 80% 150g"), 타입 낱말(리퀴드 100%·뒤흐 50%), 그 밖의 30~150%.
    /// 앞선 %가 타입 낱말과 어긋나면("Levain liquide 40% 400g") 베이커스 퍼센트다 — 뒤흐도 정확히 75%는 받는다
    /// (0.745~0.75 미만은 뒤흐로 분류되지만 %는 반올림해 75로 찍힌다). 30~150% 밖의 %("르방 100g (20%)")도 베이커스 퍼센트
    static func statedLevainHydration(_ line: String, leadPct: Double?, percent: Double?) -> Double? {
        let typeH = typeHydration(line)
        if let leadPct, leadPct >= 30, leadPct <= 150, typeH.map({ $0 >= 0.75 ? leadPct >= 75 : leadPct <= 75 }) ?? true {
            return leadPct / 100
        }
        if let typeH { return typeH }
        if let percent, percent >= 30, percent <= 150 { return percent / 100 }
        return nil
    }

    /// 분량 표기 — "빵 2개 분량", "2 loaves", 앱 배합표의 "분할 2개 — 개당"·"Divide by 2 — each",
    /// 공정의 "Divide into 6 pieces"·"Shape into 8 bagels"·"Diviser en 4 pâtons"·"6등분"
    static let servingsPattern =
        #"(?i)(?:빵\s*)?(?<![0-9])([0-9]{1,2})\s*(?:개|덩이|덩어리)\s*분량|(?<![\p{L}\p{N}])([0-9]{1,2})\s+(?:(?:large|small|medium|big|mini)\s+)?loaves?(?!\p{L})|(?:분할\s*([0-9]{1,2})\s*개|(?<!\p{L})divide\s+by\s+([0-9]{1,2}))\s*[—–-]\s*(?:개당|each)|(?<!\p{L})(?:divide[ds]?|shape[ds]?|split|cut|diviser|divisez)(?!\p{L})[^0-9.]{0,30}?(?<!\p{L})(?:into|en)[ \t]+([0-9]{1,2})(?![0-9]|[.,/][0-9]|[ \t]*(?:%|kg|㎏|g|gr|grams?|그램|ml)(?![\p{L}\p{N}]))|(?<![0-9.,])([0-9]{1,2})[ \t]*(?:등분|분할)"#
    /// 빵을 세는 낱말 — "12 rolls", "4 baguettes", "2 large loaves", "3 pâtons" (분량 줄·제목에서만 본다)
    static let breadNouns = #"loaf|loaves|rolls?|buns?|bagels?|baguettes?|pizzas?|balls?|boules?|pieces?|pains?|pâtons?|pièces?"#
    static let breadSize = #"(?:(?:large|small|medium|big|mini|gros|grands?|petits?)[ \t]+)?"#
    /// 분량 낱말 뒤의 첫 수 — "Makes 8", "Makes about 12 rolls", "Yield: 2 large loaves", "분량: 8개", "(makes 12)",
    /// "— makes 4 baguettes". 무게("Makes 100 g levain")·사람 수("Serves 8")는 개수가 아니다. 시키는 말 make는 수가 바로 뒤에 오고
    /// 그 수로 끝나거나 빵을 세는 낱말이 따를 때만 ("(make 12)", "Make 8 bagels" — "make 12-16 hours ahead"·"Make the levain 12
    /// hours ahead"는 때를 적은 말이다)
    static let yieldCount =
        #"(?i)(?:^|[(,–—-]|[.!?][ \t])[ \t]*(?:(?:makes|yields?|batch[ \t]+of|rendement|분량|생산량|수량)(?![\p{L}\p{N}])[^0-9]{0,20}?([0-9]{1,2})(?![0-9]|[.,/:][0-9]|[ \t]*(?:%|kg|㎏|g|gr|grams?|그램|ml|oz|lbs?|인분|명|servings?|people|personnes?)(?![\p{L}\p{N}]))|make[ \t]+(?:about[ \t]+)?([0-9]{1,2})(?=[ \t]*(?:[)]|$|\#(breadSize)(?:\#(breadNouns))(?![\p{L}\p{N}]))))"#
    /// 빵을 세는 낱말이 붙은 수
    static let breadCount =
        #"(?i)(?<![0-9.,/])([0-9]{1,2})[ \t]*\#(breadSize)(?:\#(breadNouns))(?![\p{L}\p{N}])"#
    /// 제목의 괄호에 적은 분량 — 수와 빵 낱말 사이에 꾸미는 말이 두 낱말까지 낀다 ("(2 braided loaves)", "(12 soft dinner rolls)"; 단위가 붙은 수는 아니다)
    static let titleBreadCount =
        #"(?i)^[ \t]*(?:(?:makes?|yields?|about|approx\.?|around)[ \t]+)*([0-9]{1,2})(?:[ \t]+(?!(?:\#(massUnits)|\#(measureUnits))(?![\p{L}\p{N}]))[\p{L}\p{M}'’-]+){0,2}[ \t]+(?:\#(breadNouns))[ \t]*$"#
    /// 한국어 개수 — "8개", "4장", "2덩이"
    static let koCount = #"(?<![0-9.,/])([0-9]{1,2})[ \t]*(?:개|장|판|덩이|덩어리)(?:분|로|씩)?(?![\p{L}\p{N}])"#
    /// 무게 × 개수 — "분할 (약 970g x 2)", "Divide: 4 x 250g" (나누는 줄에서만 본다)
    static let weightTimes =
        #"(?i)[0-9][ \t]*(?:kg|g)[ \t]*[x×][ \t]*([0-9]{1,2})(?![0-9.,]|[ \t]*(?:%|\#(gramUnits))(?![\p{L}\p{N}]))|(?<![0-9.,])([0-9]{1,2})[ \t]*[x×][ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]*(?:kg|g)(?![\p{L}\p{N}])"#

    static let breadHints = Keywords([
        "loaf", "loaves", "roll", "bun", "bagel", "baguette", "pizza", "ball", "boule", "piece", "pain", "pâton", "pièce",
    ])
    static let koCountHints = Keywords(["개", "장", "판", "덩이", "덩어리"])
    static let servingsHints = Keywords(["분량", "loave", "분할", "divide", "shape", "split", "cut", "divise", "등분"])
    static let yieldCountHints = Keywords(["make", "yield", "batch", "rendement", "분량", "생산량", "수량"])
    static let yieldLeadHints = Keywords([
        "serve", "serving", "yield", "make", "portion", "rendement", "분량", "생산량", "수량", "개당", "pour", "for",
    ])
    static let divisionHints = Keywords(["분할", "yield", "divide", "division", "pesage"])

    /// 분량 낱말 바로 뒤(쌍점·어림말 건너)가 수인 꼴 — "Makes 100 g levain", "Yield: about 12", "분량 8개"
    static let yieldDirect =
        #"(?i)^\#(yieldWord)[^\p{L}\p{N}]*(?:(?:about|approx(?:imately)?|around|roughly|environ|약|대략)[^\p{L}\p{N}]+)*\p{Nd}"#
    /// 분량 낱말이 시키는 말로 쓰인 조각인가 — 바로 뒤가 수가 아니고 아는 재료의 양이 적혀 있다 ("Make dough: 500g bread flour",
    /// "Portion out 500g flour"). 그런 조각은 분량 줄이 아니라 재료다
    static func isYieldVerb(_ piece: String) -> Bool {
        // 로마자 낱말만이다 — "분량"·"수량"은 동사로 쓰지 않는다
        guard let first = piece.unicodeScalars.first, (0x41...0x5A).contains(first.value) || (0x61...0x7A).contains(first.value)
        else { return false }
        return !piece.rxTest(yieldDirect) && hasAmount(numberTokens(in: piece)) && ingredientKind(piece) != nil
    }

    /// 분량 줄 머리인가 (yieldLead)
    static func hasYieldLead(_ line: String) -> Bool {
        quick(mayContain(line, yieldLeadHints), false) { line.rxTest(yieldLead) }
    }

    static func breadCountMatch(_ text: String) -> RxMatch? {
        quickMatch(hasDigit(text) && mayContain(text, breadHints)) { text.rxFirst(breadCount) }
    }

    static func koCountMatch(_ text: String) -> RxMatch? {
        quickMatch(hasDigit(text) && has(text, koCountHints)) { text.rxFirst(koCount) }
    }

    static func yieldCountMatch(_ text: String) -> RxMatch? {
        quickMatch(hasDigit(text) && mayContain(text, yieldCountHints)) { text.rxFirst(yieldCount) }
    }

    static func weightTimesMatch(_ text: String) -> RxMatch? {
        quickMatch(hasDigit(text) && mayContain(text, timesSignHints)) { text.rxFirst(weightTimes) }
    }

    static func pieceMatch(_ text: String) -> RxMatch? {
        breadCountMatch(text) ?? koCountMatch(text)
    }

    static func pieceCount(_ m: RxMatch?) -> Double? {
        guard let m else { return nil }
        for i in 1..<m.result.numberOfRanges {
            guard let g = m.group(i), let n = Double(g) else { continue }
            if n >= 1, n <= 99 { return n }
        }
        return nil
    }

    /// 줄에서 읽은 분할 개수. stated: 분량을 밝힌 표기("2개 분량", "Makes 12", "분할 2개 — 개당")인가 — 나누는 공정("Divide into 6
    /// pieces", "6등분")에서 읽은 수보다 앞선다. 재료의 양 뒤에 붙은 메모("250g butter, cut into 16 pieces", "물 350g (2분할 투입)" —
    /// 반죽의 무게 뒤면 나누는 공정이다: "반죽 900g을 2등분")와 줄 머리의 단계 번호("3 분할 : 500g")는 개수가 아니다
    static func servings(in line: String) -> (count: Double, stated: Bool)? {
        // 개수는 늘 숫자로 적는다
        guard hasDigit(line) else { return nil }
        let lead = stripLeadingSymbols(line)
        var m = quickMatch(mayContain(line, servingsHints)) { line.rxFirst(servingsPattern) }
        let dividing = m.map { $0.has(5) || $0.has(6) } ?? false
        if let found = m, dividing {
            if notesIngredient(line.utf16Slice(0, found.index)) || lead.rxTest(#"^[0-9]{1,2}[ \t]+(?:등분|분할)"#) {
                m = nil
            }
        }
        // 시각의 분("T+5:00 분할")처럼 개수가 될 수 없는 수는 다음 표기로 넘어간다
        let divided = pieceCount(m)
        let count =
            divided
            ?? pieceCount(
                yieldCountMatch(lead)
                    ?? (hasYieldLead(lead)
                        || quick(mayContain(lead, divisionHints), false) {
                            lead.rxTest(#"(?i)분할|yield|(?<!\p{L})(?:divide|division|pesage)(?!\p{L})"#)
                        }
                        ? (pieceMatch(lead) ?? weightTimesMatch(lead)) : nil))
            // "Pour 2 brioches" — 빵 이름이 무엇이든 분량이다 (사람 수 "Pour 4 personnes"·시간 "Pour 12 heures"는 개수가 아니다)
            ?? (quick(startsWithLatin(lead), false, { lead.rxTest(pourCount) }) && ingredientKind(lead) == nil
                && !lead.rxTest(
                    #"(?i)(?<![\p{L}\p{N}])(?:personnes?|parts?|portions?|convives?|gens|heures?|h|minutes?|min|mn|jours?|nuits?|semaines?|mois)(?![\p{L}\p{N}])"#)
                ? pieceCount(lead.rxFirst(pourCount)) : nil)
        guard let count else { return nil }
        return (count, !(dividing && divided != nil))
    }

    /// 줄 끝에 붙은 분량(tail)과 그 앞의 제목 — 꼬리를 먼저 찾고 제목은 그 앞을 잘라 낸다 (앞에서부터 맞추면 긴 줄에서 글자 수의
    /// 제곱만큼 걸린다). 꼬리 앞에 글자가 없으면 제목이 아니다
    static func splitTail(_ line: String, _ tail: RxMatch?) -> (title: String, note: String)? {
        guard let m = tail else { return nil }
        let units = Array(line.utf16.prefix(m.index))
        var end = m.index
        while end > 0, units[end - 1] == 0x20 || units[end - 1] == 0x09 { end -= 1 }
        let title = line.utf16Slice(0, end)
        return hasLetter(title) ? (title, m.text) : nil
    }

    /// 줄 끝에 붙은 분량 — "Pizza au levain – 3 pâtons", "French baguettes — makes 4 baguettes", "Dinner rolls, makes 12".
    /// 글자·수에 붙은 수("T65 baguettes", "W300 pizzas", "v2 loaves")와 0으로 시작하는 수("Tipo 00 pizza")는 개수가 아니다
    static let titleYieldTail =
        #"(?i)(?:[,–—-][ \t]*)?(?:(?:makes?|yields?|batch[ \t]+of)[ \t]+(?:about[ \t]+)?[0-9]{1,2}(?:[ \t]+\p{L}+){0,2}|(?<![\p{L}\p{N}.,])[1-9][0-9]?[ \t]*(?:loaf|loaves|rolls?|buns?|bagels?|baguettes?|pizzas?|boules?|pains?|pâtons?))[ \t]*$"#
    static let titleYieldHints = Keywords([
        "make", "yield", "batch", "loaf", "loaves", "roll", "bun", "bagel", "baguette", "pizza", "boule", "pain", "pâton",
    ])
    /// 제목 끝의 한국어 개수 — "모닝빵 12개", "피자 도우 4장", "버터롤 12개분". 글의 첫 줄에서, 제목이라는 증거가 있을 때만 본다
    /// (parse의 counted): 바로 아래가 빈 줄이거나 빵을 가리키는 낱말이 있거나 '개분'이다 — 재료 목록에 붙여 쓴 "바나나 3개"·"버터
    /// 2덩이"는 낱개로 센 첫 재료다
    static let titleCountTail = #"[0-9]{1,2}[ \t]*(?:개|장|판|덩이|덩어리)분?[ \t]*$"#
    static let koBread =
        #"빵|번|롤|베이글|바게트|[깜캄캉][빠파]뉴|치아바타|포카치아|브리오슈|크루아상|스콘|머핀|쿠키|도넛|도너츠|피자|프레첼|도우|반죽|개분[ \t]*$"#

    /// 제목 끝에 곱하기로 적은 개수 — "Baguettes x 4", "Bagels ×8"
    static let titleTimesTail = #"(?i)(?<![\p{L}\p{N}])[x×][ \t]?([1-9][0-9]?)[ \t]*$"#
    /// 개수와 빵을 세는 낱말뿐인 줄
    static let breadCountOnly = #"(?i)^[^\p{L}\p{N}]*[1-9][0-9]?[ \t]+\#(breadSize)(?:\#(breadNouns))[^\p{L}\p{N}]*$"#
    /// 수뿐인 괄호의 개수 — "(3)"
    static let bareCount = #"^\([ \t]*([0-9]{1,2})[ \t]*$"#

    /// 괄호 속 양이 그 재료를 반죽에 쓰는 몫이라고 밝힌 말 — "(500 g for the dough)", "(본반죽용 450g)", "(500 g pour la pâte)"
    static let doughShare =
        #"(?i)반죽[ \t]*(?:용|에)|(?<!\p{L})(?:for|in|into)[ \t]+(?:the[ \t]+)?(?:(?:main|final)[ \t]+)?dough(?!\p{L})|(?<!\p{L})(?:pour|dans)[ \t]+la[ \t]+pâte"#

    /// 섹션 머리글 꼴인가 — 반죽·재료 머리글, 반죽 밖 구성요소의 머리글, 빌드 낱말이 든 르방 머리글 (괄호를 뗀 글에서 본다)
    static func isSectionHeading(_ outer: String) -> Bool {
        isMainDoughHeader(outer) || isGenericDoughHeader(outer) || isAsideHeader(outer) || isLevainBuildHeader(outer)
    }

    /// 분량·반죽 무게·틀을 적은 괄호 — "(makes 12)", "(4 baguettes)", "(약 1kg 반죽)", "(one 1 kg mold)".
    /// 한국어 개수("(2개)", "(270g x 4장)", "(1덩이, 약 950g)")와 무게 × 개수("(250g x 4)")는 글의 첫 줄(제목)이나 반죽·재료 머리글에서만 —
    /// 재료 줄의 "바나나 (1개)"는 분량이 아니다. 분량은 제목과 머리글에서 읽는다: 이름 뒤의 무게가 든 괄호는 섹션 머리글이 아닌 한, 재료
    /// 줄이면(owns — parse가 가린다) 그 재료의 양이다 ("Salt (10g, added after the dough has rested)", "Butter (30g each loaf)").
    /// 반죽에 쓰는 몫이라고 밝힌 괄호("Butter (50 g for the dough)")도 그렇다
    static func yieldParen(_ line: String, first: Bool, owns: (String) -> Bool) -> RxMatch? {
        guard let m = quickMatch(hasScalar(line, "("), { line.rxFirst(#"\(([^()]*)\)"#) }) else { return nil }
        let inner = m.group(1) ?? ""
        // 아래는 모두 괄호 안에 수가 있어야 맞는다
        guard hasDigit(inner) else { return nil }
        // 글의 첫 줄(제목)에 붙은 수뿐인 괄호는 개수다 — "Baguettes (3)"
        if first, "(\(inner)".rxTest(bareCount) || inner.rxTest(titleBreadCount) { return m }
        let outer = line.utf16Slice(0, m.index) + " " + line.utf16Slice(m.end)
        // 재료 줄은 이름과 괄호뿐이다 — 괄호 밖에 수가 있으면("Shaped into 8 bagels (~130g each), …") 나눈 덩이의 무게다
        if inner.rxTest(parenMass), numberTokens(in: outer).isEmpty, !isSectionHeading(outer), owns(outer) { return nil }
        if yieldCountMatch("(\(inner)") != nil
            || breadCountMatch(inner) != nil
            || (inner.rxTest(#"(?i)분량|개당|반죽|틀|each|dough|pâte|mou?ld|moule|(?<!\p{L})pour[ \t]+[0-9]"#)
                && !inner.rxTest(doughShare))
        {
            return m
        }
        return (koCountMatch(inner) != nil || weightTimesMatch(inner) != nil) && !matchesEgg(inner)
            && (first || isMainDoughHeader(outer) || isGenericDoughHeader(outer))
            ? m : nil
    }

    /// 제목·머리글에 붙은 분량을 뗀 글과 개수(없으면 nil) — "Sourdough Dinner Rolls (makes 12)", "피자 도우 (270g x 4장)",
    /// "재료 (1덩이, 약 950g)", "포카치아 (약 1kg 반죽)", "Pizza au levain – 3 pâtons", "모닝빵 12개"(글의 첫 줄에서만).
    /// 분량을 뗀 글에 양이 남으면 재료 줄이라 nil
    static func titleYield(_ line: String, first: Bool, owns: (String) -> Bool, counted: Bool? = nil) -> (
        title: String, count: Double?
    )? {
        let counted = counted ?? first
        // 분량은 늘 숫자로 적는다
        guard hasDigit(line) else { return nil }
        // 글의 첫 줄이 개수와 빵 낱말뿐이면 분량 줄이다 — "4 baguettes", "12 small rolls"
        if first, line.rxTest(breadCountOnly) { return (line, pieceCount(breadCountMatch(line))) }
        var title = line
        var note = ""
        let paren = yieldParen(line, first: first, owns: owns)
        if let paren {
            title = trimEnd(line.utf16Slice(0, paren.index) + " " + line.utf16Slice(paren.end))
            note = "(" + (paren.group(1) ?? "")
        }
        // 괄호를 뗀 뒤에도 줄 끝의 분량을 본다 — "Country loaf for 2 loaves (900g each)". 곱하기로 적은 개수("Baguettes x 4")는 첫 줄에서만
        let tail =
            splitTail(title, quickMatch(mayContain(title, titleYieldHints)) { title.rxFirst(titleYieldTail) })
            ?? (first ? splitTail(title, quickMatch(mayContain(title, timesSignHints)) { title.rxFirst(titleTimesTail) }) : nil)
            ?? (counted && paren == nil
                ? splitTail(title, quickMatch(has(title, koCountHints)) { title.rxFirst(titleCountTail) }) : nil)
        var tailNote = ""
        if let tail {
            // 분량 앞의 이음말은 이름이 아니다 — "Sourdough for 2 loaves" → "Sourdough"
            title = tail.title.rxReplacingFirst(of: #"(?i)(?:^|(?<![ \t])[ \t]+)(?:for|pour|x|×)[ \t]*$"#, with: "")
            tailNote = tail.note
        } else if paren == nil {
            return nil
        }
        if hasAmount(numberTokens(in: title)) { return nil }
        if matchesEgg(title) || isYeastLine(title) || title.rxTest(#"노른자|흰자|난황|난백"#) { return nil }
        func read(_ text: String) -> Double? {
            pieceCount(
                yieldCountMatch(text) ?? pieceMatch(text) ?? text.rxFirst(bareCount) ?? weightTimesMatch(text)
                    ?? text.utf16Slice(1).rxFirst(titleBreadCount) ?? text.rxFirst(titleTimesTail))
        }
        let count = (note.isEmpty ? nil : read(note)) ?? (tailNote.isEmpty ? nil : read(tailNote))
        // 분량뿐인 줄("For 2 loaves", "Pour 2 pains", "Recette pour 4 baguettes")은 이름이 없다 — 줄은 그대로 두어 분량 줄로 걸러지게 한다
        if tail != nil, paren == nil,
            !hasLetter(title)
                || title.rxTest(#"(?i)^[ \t]*(?:recipe|recette|ingr[eé]dients?|yield|rendement|batch|[가-힣]*[틀팬])[ \t]*$"#)
        {
            return (line, count)
        }
        if !hasLetter(title) { return nil }
        return (trim(title.rxReplacingOccurrences(of: #"[ \t]{2,}"#, with: " ")), count)
    }

    /// 공정 서술부를 노트로 — SNS 토큰만 걷어내고 시간·온도("1시간", "230도")는 남긴다.
    /// 앞뒤 빈 줄은 버리고 이어진 빈 줄은 하나로
    static func methodText<S: Sequence>(_ lines: S) -> String? where S.Element == String {
        var out: [String] = []
        for raw in lines {
            let l = trim(stripSocialTokens(raw))
            if l.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(l)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

    /// 표 머리글의 무게 열 — 단위를 괄호에 적은 칸("중량(g)", "Weight (kg)", "Quantity (g)", "분량(g)"), 단위뿐인 칸("g", "grams",
    /// "무게 g"), 무게 낱말뿐인 칸("중량", "Weight")
    static let weightColumn =
        #"(?i)^(?:[^0-9()]*\((?:kg|g|gr|grams?|grammes?|그램)\)|(?:(?:중량|무게|양|weight|poids|masse|amount|quantité|qty)[ \t]*)?(?:kg|g|gr|grams?|grammes?|그램)|중량|무게|양|수량|weight|poids|masse|amount|quantity|quantité|qty)$"#
    /// 표 머리글의 % 열 — "%", "비율(%)", "percent", "Baker's %"
    static let percentColumn = #"(?i)%|비율|퍼센트|percent|pct"#

    /// 표의 열 구분 — 세로줄, 탭·두 칸 이상 공백, 띄어 쓴 빗금("재료 / 비율(%) / 무게(g)"), 쌍반점("Ingrédient ; Poids ; %"), 쉼표
    static let columnSeparators = [#"\|"#, #"\t+| {2,}"#, #"(?<![ \t])[ \t]+/[ \t]+"#, ";", ","]
    /// 표 머리글의 총배합 열 — "전체", "총배합", "Total", "Overall"
    static let totalColumn = #"(?i)^(?:전체|총|합계|total|overall)"#
    /// 구성요소를 열로 나눈 표의 열 구분 — 세로줄, 탭 하나(빈 칸이 자리를 지킨다), 두 칸 이상 공백
    static let partSeparators = [#"\|"#, #"\t"#, #" {2,}"#]

    /// 탭으로 들여 쓴 줄인가 — 웹 `/^[ ]*\t/u`
    static func indentedByTab(_ raw: String) -> Bool {
        for unit in raw.utf16 {
            if unit == 0x09 { return true }
            if unit != 0x20 { return false }
        }
        return false
    }

    /// 비었거나 마크다운 표의 구분 줄("|---|---|")인가 — 웹 `/^[|:\-\s]*$/u`
    static func isRuleOrBlank(_ raw: String) -> Bool {
        raw.unicodeScalars.allSatisfy { $0 == "|" || $0 == ":" || $0 == "-" || isSpace($0) }
    }

    /// 칸으로 나눈 줄 — 칸마다 앞뒤 공백을 떼고, 마크다운 표의 양 끝 세로줄이 남긴 빈 칸은 뺀다
    static func cellsOf(_ line: String, _ sep: String) -> [String] {
        var cells: [String]
        switch sep {
        case #"\|"#: cells = split(line, by: "|")
        case ";": cells = split(line, by: ";")
        case ",": cells = split(line, by: ",")
        case #"\t"#: cells = split(line, by: "\t")
        default: cells = line.rxSplit(sep)
        }
        cells = cells.map(trim)
        if let first = cells.first, first.isEmpty { cells.removeFirst() }
        if let last = cells.last, last.isEmpty { cells.removeLast() }
        return cells
    }

    /// 표의 머리글 줄이 열의 뜻을 밝히면 그 뜻대로 읽는다 (스프레드시트·노션·책 표 붙여넣기). 표는 빈 줄에서 끝난다.
    /// - 무게 열과 % 열이 따로 있는 표("재료 | 중량(g) | 비율(%)", "Ingredient⇥kg⇥%", "ingredient,grams,percent")는 단위 없이 적힌 칸에
    ///   단위를 붙인다 ("강력분⇥800⇥80" → "강력분  800 g  80%")
    /// - 총배합·르방·본반죽을 열로 나눈 표("재료 | 전체 | 르방 | 본반죽")는 르방 열과 본반죽 열을 머리글이 붙은 두 묶음으로 풀어 쓴다
    ///   ("르방 / 강력분  100 / … / (빈 줄) / 본반죽 / 강력분  900 / …" — 그 열에 양이 없는 칸은 그 묶음의 재료가 아니다). 총배합 열은 읽지 않는다
    /// - 그 밖의 머리글 줄(탭·세로줄로 가른 칸이 셋 이상이고 수가 없으며 바로 아래가 같은 꼴의 수가 든 행)도 표의 것이다 —
    ///   레시피 이름도 섹션 머리글도 아니다 (칸에 '르방'·'본반죽'이 있어도)
    /// origin: 나온 줄마다 원문의 줄 자리 (풀어 쓴 표 사이에 넣은 빈 줄은 -1) — iOS가 반죽 밖 줄을 원문에서 가리는 데 쓴다
    static func labelColumns(_ lines: [String]) -> (lines: [String], origin: [Int]) {
        var out: [String] = []
        var origin: [Int] = []
        out.reserveCapacity(lines.count)
        origin.reserveCapacity(lines.count)
        // count: 머리글의 칸 수, staged: 첫 칸이 구분(섹션) 열인가 — 첫 칸을 비운 행이 있는 표
        var table: (sep: String, weight: Int, percent: Int, unit: String, count: Int, staged: Bool)?
        // 구성요소 표 — 르방 열(없으면 -1)·본반죽 열의 자리와 머리글, 풀어 쓸 두 묶음의 행
        struct Parts {
            var sep: String
            var levain: Int
            var dough: Int
            var heads: [String]
            var headAt: Int
            var build: [(String, Int)] = []
            var main: [(String, Int)] = []
        }
        var parts: Parts?
        func flush() {
            guard let p = parts else { return }
            if !p.build.isEmpty {
                out.append(p.heads[p.levain])
                origin.append(p.headAt)
                for (row, at) in p.build {
                    out.append(row)
                    origin.append(at)
                }
                out.append("")
                origin.append(-1)
            }
            out.append(p.heads[p.dough])
            origin.append(p.headAt)
            for (row, at) in p.main {
                out.append(row)
                origin.append(at)
            }
            parts = nil
        }
        let trimmed = lines.map(trim)
        // 나란히 놓인 두 묶음으로 풀어 쓴 줄의 끝 (그 앞의 줄은 이미 옮겼다)
        var sideEnd = -1
        for (index, raw) in lines.enumerated() {
            if index < sideEnd { continue }
            let line = trimmed[index]
            if table == nil, parts == nil, !line.isEmpty, !hasDigit(line), includes(line, "  ") || hasScalar(line, "\t"),
                let side = sideBySide(lines, index)
            {
                out += side.lines
                origin += side.origin
                sideEnd = side.end
                continue
            }
            // 마크다운 표의 구분 줄("| --- | --- |")
            if table != nil || parts != nil, !line.isEmpty, line.rxTest(#"^[|:\-\s]+$"#) { continue }
            if line.isEmpty { table = nil }
            if let (sep, levain, dough) = parts.map({ ($0.sep, $0.levain, $0.dough) }) {
                let cells = line.isEmpty ? [] : cellsOf(line, sep)
                if cells.count >= 2, hasDigit(line) {
                    // 행은 제자리에 더한다 (묶음을 꺼내 고쳐 다시 넣으면 행마다 묶음 전체를 베낀다)
                    if levain >= 0, levain < cells.count, hasDigit(cells[levain]) {
                        parts!.build.append((cells[0] + "  " + cells[levain], index))
                    }
                    if dough < cells.count, hasDigit(cells[dough]) {
                        parts!.main.append((cells[0] + "  " + cells[dough], index))
                    }
                    continue
                }
                // 빈 줄이나 표의 행이 아닌 줄에서 표가 끝난다
                flush()
            }
            if let t = table {
                var cells = cellsOf(line, t.sep)
                // 첫 칸을 비워 둔 행("⇥호밀⇥10⇥100" — 구분 열은 묶음의 첫 행에만 적는다)은 빈 칸을 채워 열을 맞춘다
                let indented = indentedByTab(raw) && cells.count < t.count
                if indented { cells.insert(contentsOf: [String](repeating: "", count: t.count - cells.count), at: 0) }
                // 무게 칸 — 단위 없는 수. 천 단위를 띄어 쓴 수("1 000")는 붙여 쓴다
                let weighed =
                    t.weight < cells.count
                    && cells[t.weight].rxTest(#"^(?:[0-9]+|[0-9]{1,3}(?:[ \u00A0\u202F\u2009][0-9]{3})+)(?:[.,][0-9]+)?$"#)
                // % 칸은 무게 칸이 어떻게 적혔든("450g", "~10") %다 — 그 행만 % 열을 그램으로 읽지 않게
                let rated = t.percent < cells.count && cells[t.percent].rxTest(#"^[0-9]+(?:[.,][0-9]+)?$"#)
                if weighed {
                    cells[t.weight] =
                        cells[t.weight].rxReplacingOccurrences(of: #"[ \u00A0\u202F\u2009]"#, with: "") + " " + t.unit
                }
                if rated { cells[t.percent] += "%" }
                if weighed || rated {
                    // 구분 열에 적힌 말은 그 묶음의 머리글이다 ("본반죽⇥강력분⇥90⇥900" → "본반죽" / "강력분  90%  900 g")
                    if t.staged, !indented, !cells[0].isEmpty {
                        out.append("")
                        origin.append(-1)
                        out.append(cells[0])
                        origin.append(index)
                    }
                    out.append(trim((t.staged ? Array(cells.dropFirst()) : cells).joined(separator: "  ")))
                    origin.append(index)
                    continue
                }
            } else if !line.isEmpty, !hasDigit(line) {
                // 머리글 줄의 칸 — 왼쪽 위 칸(재료 이름 열의 머리)을 비워 둔 표("⇥Levain⇥Dough⇥Total")는 바로 아래 행보다 한 칸 적다
                // 빈 줄과 마크다운 표의 구분 줄("|---|---|")은 건너 본다
                var under = index + 1
                while under < lines.count, isRuleOrBlank(lines[under]) { under += 1 }
                let row = under < lines.count ? trimmed[under] : ""
                func headsOf(_ sep: String) -> [String] {
                    let cells = cellsOf(line, sep)
                    return cells.count >= 2 && cellsOf(row, sep).count == cells.count + 1 ? [""] + cells : cells
                }
                for sep in columnSeparators {
                    let cells = headsOf(sep)
                    let weight = cells.firstIndex { $0.rxTest(weightColumn) } ?? -1
                    let percent = cells.indices.first { $0 != weight && cells[$0].rxTest(percentColumn) } ?? -1
                    if cells.count >= 3, weight > 0, percent > 0 {
                        var staged = false
                        var k = under
                        while k < lines.count, !trimmed[k].isEmpty, !staged {
                            staged = indentedByTab(lines[k]) && cellsOf(trimmed[k], sep).count < cells.count
                            k += 1
                        }
                        table = (
                            sep, weight, percent, cells[weight].rxTest(#"(?i)kg"#) ? "kg" : "g", cells.count,
                            staged && weight > 1 && percent > 1
                        )
                        break
                    }
                }
                if table == nil {
                    for sep in partSeparators {
                        let heads = headsOf(sep)
                        let dough =
                            heads.indices.first { $0 > 0 && (isMainDoughHeader(heads[$0]) || isGenericDoughHeader(heads[$0])) }
                            ?? -1
                        let levain = heads.indices.first { $0 > 0 && $0 != dough && matchesLevain(heads[$0]) } ?? -1
                        if heads.count >= 3, dough > 0,
                            levain > 0 || heads.indices.contains(where: { $0 > 0 && $0 != dough && heads[$0].rxTest(totalColumn) })
                        {
                            parts = Parts(sep: sep, levain: levain, dough: dough, heads: heads, headAt: index)
                            break
                        }
                    }
                }
                // 머리글 줄은 표의 것이다 — 레시피 이름도, 섹션 머리글 바로 뒤의 줄도 아니다
                if table != nil || parts != nil { continue }
                let below = row
                if hasDigit(below), !line.rxTest(ficheTitle),
                    [#"\|"#, #"\t+"#].contains(where: { sep in
                        let cells = cellsOf(line, sep)
                        if cells.count >= 3 { return cellsOf(below, sep).count >= 3 }
                        // 두 칸짜리 머리글은 무게 열이 있을 때만 ("Weight | Ingredient", "재료 | 중량") — 르방·반죽 머리글에 단위를 붙인 줄
                        // ("Levain build⇥g", "Final dough⇥g")은 섹션 머리글이다
                        return cells.count == 2
                            && cells.contains(where: { $0.rxTest(weightColumn) })
                            && !cells.contains(where: { matchesLevain($0) || namesDough($0) })
                            && cellsOf(below, sep).count == 2
                    })
                {
                    continue
                }
            }
            out.append(raw)
            origin.append(index)
        }
        flush()
        return (out, origin)
    }

    /// 이름 뒤에 번호를 띄어 쓰고 양을 적은 줄 — 1: 이름(머리 기호 포함), 2: 번호 ("Water 1 375 g", "Eau 2 25 g")
    static let indexedName = #"^([^\p{L}\p{N}]{0,8}\p{L}[\p{L}'’]*(?:[ \t]\p{L}[\p{L}'’]*){0,3})[ \t]{1,3}([1-9])(?=[ \t]{1,3}[0-9])"#
    /// 줄 머리의 대괄호 라벨과 뒤따르는 글 — 1: 라벨(괄호째), 2: 괄호 속의 글 (수가 든 "[1일차]"·"[오후 3:15]"는 아니다)
    static let bracketLabel = #"^([ \t]*[\[【<〈]([^\]】>〉0-9]{1,20})[\]】>〉])[ \t]*(?=[^ \t])"#
    /// 대괄호로 묶은 반죽·르방·준비 단계의 머리글 뒤에 무게가 적힌 재료를 이어 쓴 줄("[비가] 강력분 200g, 물 100g, 이스트 1g",
    /// "<본반죽> 강력분 300g", "[Dough] 300g flour, …")은 머리글 줄과 재료 줄로 나눈다 — 머리글을 따로 적은 글과 같이 읽힌다. 다른 말을
    /// 묶은 괄호("[지혜] 강력분 500g", "[토핑] 치즈 50g")와 무게 없는 덧말("[비가] 전날 저녁, 16시간")은 그대로 둔다.
    /// heads: 떼어 낸 머리글 줄의 자리 — 섹션 머리글이지 레시피 이름이 아니다
    static func splitBracketHeads(_ lines: [String], origin: [[Int]]) -> (lines: [String], origin: [[Int]], heads: Set<Int>) {
        var out: [String] = []
        var outOrigin: [[Int]] = []
        var heads = Set<Int>()
        out.reserveCapacity(lines.count)
        for (i, line) in lines.enumerated() {
            let m =
                hasScalar(line, "]") || hasScalar(line, "】") || hasScalar(line, ">") || hasScalar(line, "〉")
                ? line.rxFirst(bracketLabel) : nil
            if let m {
                let label = trim(m.group(2) ?? "")
                let after = line.utf16Slice(m.end)
                // 이름 없이 양만 따르는 줄("[비가] 300g")은 그 머리글의 양이다 — 양 뒤에 재료 이름이 아닌 덧말이 붙어도 같다 ("[르방] 100g
                // (리퀴드)", "[Starter] 100g ripe", "[Levain] 100g, [Flour] 500g, …"). 첫 조각이 아는 재료의 이름을 적었거나, 이름 뒤에 양을
                // 적었을 때만 나눈다 ("[반죽] 설탕 30g, …") — 르방 머리글 뒤의 모르는 이름은 양이 적힌 조각이 둘 이상일 때만 재료다 ("[비가]
                // 세몰리나 200g, 물 100g"; "[르방] 리퀴드 100g"은 그 르방의 양이다)
                let rest = quick(hasDigit(after), false, { after.rxTest(parenMass) }) ? splitSegments(after) : []
                let first = outsideParens(rest.first(where: { hasLetterOrDigit($0) }) ?? "")
                if !rest.isEmpty,
                    namesIngredient(first)
                        || (hasLetter(first.utf16Slice(0, max(0, firstDigit(first))))
                            && (!matchesLevain(label) || rest.filter({ hasAmount(numberTokens(in: $0)) }).count >= 2)),
                    isMainDoughHeader(label) || isGenericDoughHeader(label) || isBareLevainHeader(label)
                        || isLevainBuildHeader(label) || isComponentHeader(label)
                {
                    heads.insert(out.count)
                    out.append(m.group(1) ?? "")
                    outOrigin.append(origin[i])
                    out.append(after)
                    outOrigin.append(origin[i])
                    continue
                }
            }
            out.append(line)
            outOrigin.append(origin[i])
        }
        return (out, outOrigin, heads)
    }

    /// 나란히 놓인 두 묶음의 칸 구분 — 탭이나 두 칸 이상 공백
    static let sideSeparator = #"\t+| {2,}"#
    /// 르방 묶음과 반죽 묶음을 나란히 적은 글(사진 인식·PDF 복사가 두 단을 한 줄씩 이어 붙였다)을 두 묶음으로 풀어 쓴다 —
    /// "르방               본반죽 / 스타터 20g          강력분 400g / 강력분 60g          통밀 100g / …". 머리글 줄이 르방 머리글과 반죽
    /// 머리글 두 칸뿐이고, 그 아래 줄들(빈 줄 전까지, 둘 이상)이 양이 적힌 칸 하나나 둘이며 두 칸짜리 줄이 둘 이상일 때만이다. 한 칸뿐인
    /// 줄은 들여 쓴 자리로 가린다 (오른쪽 머리글의 자리쯤이거나 탭으로 시작하면 오른쪽 묶음). 아니면 nil.
    /// origin: 나온 줄마다 원문의 줄 자리 (두 묶음 사이에 넣은 빈 줄은 -1)
    static func sideBySide(_ lines: [String], _ index: Int) -> (lines: [String], origin: [Int], end: Int)? {
        let raw = lines[index]
        let heads = trim(raw).rxSplit(sideSeparator)
        if heads.count != 2 { return nil }
        func levain(_ c: String) -> Bool { isBareLevainHeader(c) || isLevainBuildHeader(c) }
        if !((levain(heads[0]) && namesDough(heads[1])) || (namesDough(heads[0]) && levain(heads[1]))) { return nil }
        // 오른쪽 머리글의 자리 (웹 lastIndexOf — UTF-16)
        let right = utf16LastIndex(of: heads[1], in: raw)
        var (a, b): ([(String, Int)], [(String, Int)]) = ([], [])
        var paired = 0
        var k = index + 1
        while k < lines.count, !trim(lines[k]).isEmpty {
            let cells = trim(lines[k]).rxSplit(sideSeparator)
            if cells.count > 2 || cells.contains(where: { !hasDigit($0) || !hasLetter($0) }) { return nil }
            if cells.count == 2 {
                a.append((cells[0], k))
                b.append((cells[1], k))
                paired += 1
            } else {
                var indent = 0
                var tab = false
                for unit in lines[k].utf16 {
                    if unit == 0x09 {
                        tab = true
                    } else if unit != 0x20 {
                        break
                    }
                    indent += 1
                }
                if tab || indent >= max(4, right - 4) { b.append((cells[0], k)) } else { a.append((cells[0], k)) }
            }
            k += 1
        }
        guard paired >= 2 else { return nil }
        let out = [heads[0]] + a.map(\.0) + [""] + [heads[1]] + b.map(\.0)
        let at = [index] + a.map(\.1) + [-1] + [index] + b.map(\.1)
        return (out, at, k)
    }

    /// 웹 `string.lastIndexOf(needle)` — UTF-16 자리, 없으면 -1
    static func utf16LastIndex(of needle: String, in haystack: String) -> Int {
        let h = Array(haystack.utf16)
        let n = Array(needle.utf16)
        if n.isEmpty { return h.count }
        if n.count > h.count { return -1 }
        var i = h.count - n.count
        while i >= 0 {
            if Array(h[i..<(i + n.count)]) == n { return i }
            i -= 1
        }
        return -1
    }

    /// 라벨 뒤에 재료를 이어 쓴 줄 — 1: 라벨, 2: 쌍점 뒤의 글, 3: 괄호 속의 글 (parse의 labelled)
    static let labelledLine =
        #"^([^:0-9()]{1,40}?)[ \t]*(?:(?:\([^()]*\)[ \t]*)?:[ \t]*(.+)|\(([^()]+)\)[ \t]*(?:[,;.][^0-9]*)?)$"#
    /// 줄표로 가른 라벨 — 1: 라벨, 2: 뒤의 글. 붙임표는 앞뒤를 띄운 것만
    static let dashLabelledLine = #"^([^:0-9()–—-]{1,40}?)[ \t]*(?:\([^()]*\)[ \t]*)?(?:[–—]|(?<=[ \t])-(?=[ \t]))[ \t]*(.+)$"#

    /// 하루 안의 때 — "아침", "전날 밤", "Morning", "Le soir"
    static let dayPart =
        #"(?:(?:(?:전날|당일|다음[ \t]?날)[ \t]*)?(?:아침|저녁|밤|낮|새벽|점심)|전날|당일|(?:(?:the|this|next)[ \t]+)?(?:morning|afternoon|evening|night)|tonight|(?:(?:le|la|ce)[ \t]+)?(?:matin|midi|après-midi|soir|nuit|veille|lendemain))(?![\p{L}\p{N}])"#
    /// 라벨 머리의 요일·날·때 — "금", "금요일", "Fri", "Saturday", "Ven.", "J1", "Sat morning", "토요일 저녁", "아침", "Le matin" (시각은
    /// stripDurations가, "Day 1"·"D-1"·"1일차"는 STEP_LEAD가 먼저 걷는다)
    static let scheduleLabel =
        #"(?i)^(?:(?:[월화수목금토일](?:요일)?|mon(?:day)?|tue(?:s(?:day)?)?|wed(?:nesday)?|thu(?:r(?:s(?:day)?)?)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?|lun(?:di)?|mar(?:di)?|mer(?:credi)?|jeu(?:di)?|ven(?:dredi)?|sam(?:edi)?|dim(?:anche)?|[DJ][ \t]?[0-9]{1,2})(?![\p{L}\p{N}])\.?(?:(?:[ \t]*,[ \t]*|[ \t]+)\#(dayPart))?|\#(dayPart))[ \t]*(?:[,:：–—-][ \t]*)?"#
    /// 요일·날·때 낱말로 시작할 수 있는가 — scheduleLabel의 첫 글자 (로마자는 대소문자 무시, ICU가 s로 읽는 ſ도)
    static func mayStartSchedule(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first else { return false }
        switch first.value {
        case 0x41...0x5A, 0x61...0x7A:
            return "acdefjlmnstvw".unicodeScalars.contains(Unicode.Scalar(first.value | 0x20)!)
        case 0x017F: return true
        default: return "월화수목금토일전당다아저밤낮새점".unicodeScalars.contains(first)
        }
    }

    /// 일정 머리(요일·날·때)를 뗀 라벨 줄 — 뒤에 세 낱말까지의 반죽·르방 라벨이 이어질 때만 ("금  반죽: …"(시각을 걷은 "금 20:00 반죽:
    /// …"), "Sat morning dough: …", "Morning: dough: …", "J1  pâte : …"; "Sunday bread: …"·"Dim sum dough: …"·"Morning: 600g flour"와,
    /// 머리를 떼야 짧은 르방 라벨이 되는 제목 "Mon pain au levain du dimanche: …"는 그대로)
    static func unscheduledLine(_ line: String) -> String {
        let lead = stripLeadingSymbols(line)
        guard let m = quickMatch(mayStartSchedule(lead), { lead.rxFirst(scheduleLabel) }) else { return line }
        let rest = lead.utf16Slice(m.end)
        let head = trim((rest.rxFirst(labelledLine) ?? rest.rxFirst(dashLabelledLine))?.group(1) ?? "")
        return head.rxCount(#"[\p{L}\p{N}]+"#) <= 3
            && (isMainDoughHeader(head) || isGenericDoughHeader(head) || isBareLevainHeader(head)
                || isLevainBuildHeader(head))
            ? rest : line
    }

    /// 양만 적힌 줄 — "500g", "450 grams", "- 350"
    /// (원래 패턴(from)과 같은 뜻으로 고쳐 쓴 것 — 머리 기호·수·공백을 되돌려 주지 않는다. 되돌려 줘도 뒤의 단위·꼬리 기호가 그 글자를
    /// 받지 못해 같은 답이다. 수 뒤에 공백이 길게 이어진 줄에서 공백을 나누는 자리마다 다시 훑지 않게 한다 — 웹 AMOUNT_ONLY는 BLANKS로
    /// 같은 뜻)
    static let amountOnly = RegexCache.rewritten(
        #"(?i)^[^\p{L}\p{N}]*+[0-9]++(?:[.,][0-9]++)?+[ \t]*+(?:\#(massUnits))?[^\p{L}\p{N}]*$"#,
        from: #"(?i)^[^\p{L}\p{N}]*[0-9]+(?:[.,][0-9]+)?[ \t]*(?:\#(massUnits))?[^\p{L}\p{N}]*$"#)

    /// 양만 적힌 줄인가 (amountOnly) — 수와 단위(로마자·한글 일곱 자까지)뿐인 줄이라 글자가 많으면 볼 것도 없다
    static func isAmountOnly(_ t: String) -> Bool {
        var letters = 0
        for scalar in t.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xAC00...0xD7A3:
                letters += 1
                if letters > 7 { break }
            default: continue
            }
        }
        return quick(hasDigit(t) && letters <= 7, false) { t.rxTest(amountOnly) }
    }

    /// %뿐인 줄 — "70%", "(2 %)"
    static let percentOnly = #"^[^\p{L}\p{N}]*[0-9]+(?:[.,][0-9]+)?[ \t]*%[^\p{L}\p{N}]*$"#
    /// 양 뒤에 덧붙인 % — "(100%)", "70 %"
    static let percentNote = #"\(?(?<![0-9.,])[0-9]+(?:[.,][0-9]+)?[ \t]*%[ \t]*\)?"#

    static func isPercentOnly(_ t: String) -> Bool {
        quick(hasScalar(t, "%"), false) { t.rxTest(percentOnly) }
    }

    /// 이름과 양이 줄마다 갈린 표(칸마다 줄이 나뉜 붙여넣기·사진 인식)를 한 줄씩 잇는다 — 이름 줄과 양 줄이 번갈아 세 쌍
    /// 이상이거나("강력분 / 500g / 물 / 350g / …"), 이름 n줄과 양 n줄이 묶음으로 갈렸을 때만(n ≥ 3, 열 단위로 읽힌 표).
    /// 재료 목록에서만 잇는다 — 양이 두 줄 넘게 나온 뒤의 만드는 법 머리글부터는 그대로 둔다 (번호와 단계가 줄마다 갈린
    /// "만드는 법 / 1 / 재료 섞기 / 2 / 휴지"는 표가 아니다).
    /// origin: 줄마다 원문의 줄 자리들 (이은 줄은 두 줄의 자리)
    static func pairLines(_ lines: [String], origin: [[Int]]) -> (lines: [String], origin: [[Int]]) {
        let trimmed = lines.map(trim)
        // 짝을 지으려면 양만 적힌 줄이 적어도 셋은 있어야 한다 — 없으면(대부분의 글) 줄을 가릴 것도 없다
        var amountLines = [Bool](repeating: false, count: lines.count)
        var percentLines = [Bool](repeating: false, count: lines.count)
        var amountCount = 0
        // %뿐인 줄("70%")은 아래에서 가린다 (P — 양만 적힌 줄이 될 수도 있다). 양 뒤에 %를 덧붙인 줄("500g (100%)")도 양만 적힌 줄이다
        for (i, t) in trimmed.enumerated() {
            if isPercentOnly(t) {
                percentLines[i] = true
                amountCount += 1
            } else if isAmountOnly(t)
                || quick(hasScalar(t, "%"), false, { isAmountOnly(t.rxReplacingOccurrences(of: percentNote, with: " ")) })
            {
                amountLines[i] = true
                amountCount += 1
            }
        }
        if amountCount < 3 { return (lines, origin) }
        // A: 양만 적힌 줄, N: 이름 줄, n: 양은 없지만 길거나 수가 섞인 글, x: 그 밖(양이 적힌 재료 줄·머리글), _: 빈 줄·꾸밈 줄,
        // P: %뿐인 줄 — 바로 곁(빈 줄은 건너)에 양만 적힌 줄이 있으면 칸마다 줄이 나뉜 표의 % 열이라 꾸밈 줄처럼 건너 보고("Flour / 100% /
        // 500g"), 없으면 그 %가 이름의 양이다 ("Water / 75% / Salt / 2%")
        func kind(_ i: Int) -> UInt8 {
            let t = trimmed[i]
            if !hasLetterOrDigit(t) { return UInt8(ascii: "_") }
            if percentLines[i] { return UInt8(ascii: "P") }
            if amountLines[i] { return UInt8(ascii: "A") }
            // 재료·반죽 머리글("Ingredients", "재료", "Final dough")은 양의 이름이 아니다 ("본반죽 물"·"물 (본반죽)"은 이름이다)
            if isGenericDoughHeader(cleanTitle(t)) { return UInt8(ascii: "x") }
            // 괄호 속 메모·온도·%("Bread flour (12.7% protein)", "Water (90°F)", "Whole wheat 20%")와 밀가루 등급 "00"은 양이 아니다
            // 이름 줄 앞의 번호("1. Flour")는 양이 아니다
            let outer = outsideParens(stripTemperatures(withoutListMarker(t)))
            let tokens = numberTokens(in: outer)
            if !hasLetter(outer) || tokens.contains(where: { $0.kind == .mass || $0.kind == .measure }) {
                return UInt8(ascii: "x")
            }
            // 이름 줄 — 양이 없고("T45"의 숫자는 이름이다) 괄호 밖 낱말이 다섯 개까지
            return tokens.allSatisfy({ $0.kind == .percent || $0.value == 0 }) && letterWords(outer) <= 5
                ? UInt8(ascii: "N") : UInt8(ascii: "n")
        }
        // 빈 줄을 뺀 줄 번호와 종류 — 재료 목록의 끝(양이 두 줄 넘게 나온 뒤의 만드는 법 머리글)까지만
        var at: [Int] = []
        var kindBytes: [UInt8] = []
        var amounts = 0
        var all = lines.indices.map(kind)
        // 빈 줄·꾸밈 줄을 건너 바로 앞의 줄 종류 — 앞에서부터 한 번만 훑는다
        var prior = [UInt8](repeating: UInt8(ascii: "_"), count: all.count)
        var seenKind = UInt8(ascii: "_")
        for (i, k) in all.enumerated() {
            prior[i] = seenKind
            if k != UInt8(ascii: "_") { seenKind = k }
        }
        var afterKind = UInt8(ascii: "_")
        for i in stride(from: all.count - 1, through: 0, by: -1) {
            let k = all[i]
            if k == UInt8(ascii: "P") {
                all[i] = prior[i] == UInt8(ascii: "A") || afterKind == UInt8(ascii: "A") ? UInt8(ascii: "_") : UInt8(ascii: "A")
            }
            if k != UInt8(ascii: "_") { afterKind = k }
        }
        for i in lines.indices {
            let k = all[i]
            if k == UInt8(ascii: "_") { continue }
            if k == UInt8(ascii: "N"), amounts >= 2, isMethodHeader(cleanTitle(lines[i])), !isPrepHeader(lines[i]) { break }
            if k == UInt8(ascii: "A") || hasAmount(numberTokens(in: lines[i])) { amounts += 1 }
            at.append(i)
            kindBytes.append(k)
        }
        let kinds = String(decoding: kindBytes, as: UTF8.self)
        var merged: [Int: String] = [:]
        var mergedFrom: [Int: [Int]] = [:]
        var dropped = Set<Int>()
        func join(_ nameAt: Int, _ amountAt: Int, _ first: Int) {
            merged[first] = trim(lines[nameAt]) + " " + trim(lines[amountAt])
            mergedFrom[first] = (origin[nameAt] + origin[amountAt]).sorted()
            dropped.insert(first == nameAt ? amountAt : nameAt)
        }
        // 번갈아 나오는 구간 (같은 종류가 이어지는 곳에서 끊는다 — 앞의 이름 줄은 제목·머리글)
        var stretches: [(base: Int, part: [UInt8])] = []
        // 이름과 양의 수가 같은 구간이 그 글의 순서를 정한다 — 이름이 앞('N', "강력분 / 500g")인지 양이 앞('A', "500 g / bread flour")인지
        var votesN = 0
        var votesA = 0
        let n8 = UInt8(ascii: "N")
        let a8 = UInt8(ascii: "A")
        for m in kinds.rxAll(#"[NA]{6,}"#) {
            let run = m.text
            let start = m.index
            if let columns = run.rxFirst(#"^(N*)(A{3,})(N*)$"#) {
                let n = columns.result.range(at: 1).length
                let a = columns.result.range(at: 2).length
                let after = columns.result.range(at: 3).length
                if after == 0, n >= a {
                    // 이름 n줄 + 양 n줄 — 양 줄 수만큼 바로 앞의 이름 줄과 짝짓는다 (그 앞의 줄은 제목·머리글)
                    for k in 0..<a { join(at[start + n - a + k], at[start + n + k], at[start + n - a + k]) }
                } else if after == a, n < 3 {
                    // 양 n줄 + 이름 n줄(사진 인식이 양 칸을 먼저 읽었다) — 줄 수가 같을 때만. 앞의 한두 줄은 제목·머리글
                    for k in 0..<a { join(at[start + n + a + k], at[start + n + k], at[start + n + k]) }
                }
                continue
            }
            for stretch in run.rxAll(#"N?(?:AN)+A?"#) {
                let part = Array(stretch.text.utf8)
                if part.count % 2 == 0 {
                    if part[0] == n8 { votesN += 1 } else { votesA += 1 }
                }
                if part.count >= 6 { stretches.append((start + stretch.index, part)) }
            }
        }
        let settled: UInt8? = votesN > votesA ? n8 : votesA > votesN ? a8 : nil
        for (startBase, startPart) in stretches {
            var base = startBase
            var part = startPart
            // 짝의 첫 줄 — 이름과 양의 수가 다른 구간은 한 줄이 짝 없이 남으므로 어느 쪽이 앞인지 정해야 한다
            var lead = part[0]
            if part.count % 2 == 1, part[0] == n8 {
                // 이름으로 시작해 이름으로 끝난다 — 한 줄이 짝 없이 남는다. 두 가지로 이어 보아 소금이 밀가루의 5%를 넘지 않는 쪽이 하나뿐이면
                // 그쪽이다 ("소금빵 / 300g / 강력분 / 200g / 물 / 5g / 소금 / 4g / 이스트"는 양이 앞이고 첫 줄이 제목이다). 가릴 수 없으면: 첫
                // 줄이 빈 줄로 떨어져 있거나("제목 / (빈 줄) / 300 g / rye flour / …") 목록이 재료 이름으로 끝나면("Rye bread / 500g / rye
                // flour / … / 100g / starter" — 재료 목록은 양 없는 재료 이름으로 끝나지 않는다) 첫 줄이 제목이다
                func sound(_ first: UInt8) -> Bool? {
                    var flour = 0.0
                    var salt = 0.0
                    var k = first == n8 ? 0 : 1
                    while k + 1 < part.count {
                        let (name, amount) =
                            first == n8 ? (at[base + k], at[base + k + 1]) : (at[base + k + 1], at[base + k])
                        let kind = ingredientKind(lines[name])
                        let grams = pickGrams(lines[amount]) ?? 0
                        if kind == .flour { flour += grams } else if kind == .salt { salt += grams }
                        k += 2
                    }
                    return salt == 0 ? nil : flour > 0 && salt <= flour * 0.05
                }
                let (named, amounted) = (sound(n8), sound(a8))
                let titled = at[base + 1] - at[base] > 1 || ingredientKind(lines[at[base + part.count - 1]]) != nil
                lead =
                    settled
                    ?? (named != amounted && (named == true || amounted == true)
                        ? (named == true ? n8 : a8) : titled ? a8 : n8)
            } else if part.count % 2 == 1 {
                // 양으로 시작해 양으로 끝난다 — 이름 없는 양이 어느 쪽 끝인지는 바로 옆의 양 없는 글("Type 55 flour", 긴 이름)이 알려 준다:
                // 앞에만 있으면 그 줄이 첫 양의 이름이고, 뒤에만 있으면 마지막 양의 이름이다
                let n = UInt8(ascii: "n")
                let before = base > 0 && kindBytes[base - 1] == n
                let after = base + part.count < kindBytes.count && kindBytes[base + part.count] == n
                if before != after, settled != (before ? a8 : n8) {
                    lead = before ? n8 : a8
                    part = before ? [n8] + part : part + [n8]
                    if before { base -= 1 }
                } else if let settled {
                    lead = settled
                } else if base > 0 {
                    // 알 수 없으면 잇지 않는다 — 글의 첫 줄부터 양이면 양이 앞이다
                    continue
                }
            }
            var k = part[0] == lead ? 0 : 1
            while k + 1 < part.count {
                let (x, y) = (at[base + k], at[base + k + 1])
                if lead == n8 { join(x, y, x) } else { join(y, x, x) }
                k += 2
            }
        }
        if merged.isEmpty { return (lines, origin) }
        var out: [String] = []
        var outOrigin: [[Int]] = []
        out.reserveCapacity(lines.count)
        for (i, l) in lines.enumerated() where !dropped.contains(i) {
            out.append(merged[i] ?? l)
            outOrigin.append(mergedFrom[i] ?? origin[i])
        }
        return (out, outOrigin)
    }

    // MARK: 섹션 헤더

    /// 르방을 먹이는 단계를 가리키는 낱말 — 머리글("스타터 리프레시", "Rafraîchi du levain")과 빌드의 다음 단계("2차 피딩")
    static let buildWords = #"(?i)빌드|build|리프레[시쉬]|refresh|rafra[iî]ch|키우기|밥[ \t]?주기|먹이[ \t]?주기|피딩"#
    static let buildWordHints = Keywords(["빌드", "build", "리프레", "refresh", "rafra", "키우기", "주기", "피딩"])
    /// 먹이를 준다는 동사 — 조리 문장에도 흔해서("Feed your starter the night before.") 낱말만으로는 머리글이 아니다. 짧은 줄 바로 아래에
    /// 빌드의 재료가 따를 때만 르방 머리글처럼 읽는다 ("Feed starter / 20g starter / 50g flour / 50g water", "Starter feed")
    static let feedVerb = #"(?i)(?<![\p{L}\p{N}])feed(?:ing)?(?![\p{L}\p{N}])"#
    /// 르방을 먹인다는 말 — "Feed the starter with …", "my starter was fed with …", "Nourrir le levain avec …"
    static let feedWord =
        #"(?i)(?<![\p{L}\p{N}])(?:feed(?:s|ing)?|fed|refresh(?:e[sd]|ing)?|nourri\p{L}*|rafra[iî]ch\p{L}*)(?![\p{L}\p{N}])|먹이|밥[ \t]?주"#
    static let feedHints = Keywords(["feed"])

    /// 르방을 먹이는 단계의 낱말이 있는가 (buildWords)
    static func hasBuildWord(_ s: String) -> Bool {
        quick(mayContain(s, buildWordHints), false) { s.rxTest(buildWords) }
    }

    static func hasFeedVerb(_ s: String) -> Bool {
        quick(mayContain(s, feedHints), false) { s.rxTest(feedVerb) }
    }

    /// 르방 낱말 없이 종을 가리키는 말 — 한 줄 빌드의 조각 "10 g de chef"
    static let seedWord = #"(?i)(?<![\p{L}\p{N}])chef(?![\p{L}\p{N}'’])"#
    static let seedHints = Keywords(["chef"])

    /// 르방 머리글에 덧붙인, 그 빌드로 만드는 양 — "- makes 120g", "(makes 120g)", "120g 만들기" (공백 뒤 자리에서는 시작하지 않는다 — FOLD_TAIL과
    /// 같다. 수의 한가운데에서도 시작하지 않는다 — 가장 왼쪽 맞춤은 그대로이고, 수가 길게 이어진 줄을 자리마다 다시 훑지 않는다)
    /// (원래 패턴(from — 웹 BUILD_YIELD)과 같은 뜻으로 고쳐 쓴 것 — 수를 되돌려 주지 않는다: 수 뒤에는 단위·공백·소수점만 올 수 있어
    /// 되돌려 줘도 맞지 않는다)
    static let buildYield = RegexCache.rewritten(
        #"(?i)(?<![ \t])[ \t]*(?:[-–—:,][ \t]*)?\(?(?:makes?|yields?|gives|to[ \t]+make|pour[ \t]+obtenir|donne)[ \t]+(?:(?:about|approx\.?|around|environ)[ \t]+)?[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)\)?(?![\p{L}\p{N}])|(?<![0-9])[0-9]++(?:[.,][0-9]++)?+[ \t]?(?:kg|g)[ \t]*(?=만들기)"#,
        from:
            #"(?i)(?<![ \t])[ \t]*(?:[-–—:,][ \t]*)?\(?(?:makes?|yields?|gives|to[ \t]+make|pour[ \t]+obtenir|donne)[ \t]+(?:(?:about|approx\.?|around|environ)[ \t]+)?[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)\)?(?![\p{L}\p{N}])|(?<![0-9])[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)[ \t]*(?=만들기)"#)
    /// 머리글 끝의 차례 번호 — "Levain build 1", "Build 2:"
    static let headingOrdinal = #"(?<=\p{L})[ \t]+[1-9][ \t]*(?:[:：][ \t]*)?$"#
    /// 르방 머리글에 붙은, 재료의 양이 아닌 수를 뗀다 — 그 빌드로 만드는 양("Levain (100% hydration) - makes 120g", "르방 120g
    /// 만들기")과 차례 번호("Levain build 1", "Build 2"; 빌드 낱말이 없는 "Levain 1"은 묶음의 머리(heads — 앞이 빈 줄이고 바로 아래가
    /// 무게가 적힌 줄)에서 1~3일 때만: 목록 속의 "Starter 5"는 양이다). 떼고도 양이 남으면 재료 줄이라 그대로 둔다
    static func buildHeading(_ line: String, heads: Bool, built: () -> Bool) -> String {
        // (르방·빌드 낱말을 먼저 본다 — 정규식 둘은 긴 줄에서 비싸다. 셋 다 글만 보는 판정이라 차례가 결과를 바꾸지 않는다)
        guard hasDigit(line),
            matchesLevain(line) || hasBuildWord(line),
            line.rxTest(buildYield) || line.rxTest(headingOrdinal)
        else { return line }
        // 만드는 양은 머리글 뒤에 덧붙인 것만 뗀다 ("Makes 100 g levain"은 분량 줄이다) — 아래에 빌드의 재료가 따를 때만이다(built):
        // 재료가 따르지 않으면 그 양이 반죽에 넣는 르방의 양이다 ("르방 150g 만들기 / (빈 줄) / 본반죽 / …")
        let made = built() ? line.rxFirst(buildYield) : nil
        var head = line
        if let made, hasLetter(line.utf16Slice(0, made.index)) {
            head = line.utf16Slice(0, made.index) + line.utf16Slice(made.end)
        }
        if letterWords(head) <= 4, hasBuildWord(head) || (heads && head.rxTest(#"[1-3][^0-9]*$"#)) {
            head = head.rxReplacingOccurrences(of: headingOrdinal, with: "")
        }
        return !same(head, line) && !hasAmount(numberTokens(in: head)) ? head : line
    }

    /// 낱말 뒤에 띄어 쓴 한 자리 번호 — "levain 1", "르방 2 전량" (단위·소수·다른 수가 붙지 않은 것)
    static let referenceOrdinal = #"(?<=\p{L})[ \t]+[1-9](?=[ \t)]|$)"#

    /// 르방 빌드 섹션 헤더 — "르방 만들기", "스타터 리프레시" 등 (숫자 없는 줄)
    static func isLevainBuildHeader(_ line: String) -> Bool {
        // "르방으로 만드는 깜빠뉴"는 빵 이름이다
        matchesLevain(line)
            && (quick(includes(line, "만들기") || includes(line, "만드는"), false) {
                line.rxTest(#"만들기|(?<!로[ \t]?)만드는"#)
            } || hasBuildWord(line))
    }

    static let mainDoughKeywords = Keywords(["본반죽", "본 반죽", "최종반죽", "최종 반죽", "main dough", "final dough"])

    /// 본반죽 섹션 헤더
    static func isMainDoughHeader(_ line: String) -> Bool {
        contains(line, mainDoughKeywords)
    }

    /// 양 없이 르방을 가리키는 줄 — "All of the levain", "르방 전량", "toute la poolish" (머리글이 아니다)
    static func isLevainReference(_ line: String) -> Bool {
        matchesLevain(line) && hasWholeOf(line)
    }

    /// 르방 머리글 — "Levain", "르방", "[스타터]", "For the levain", "르방 (전날 밤)", "Overnight levain", "Stiff sweet levain",
    /// "Levain de seigle": 르방 낱말이 든 짧은 줄(괄호 밖 다섯 낱말까지). 레시피 제목("Pain au levain")이나 베이커스 % 줄
    /// ("Levain 20%")일 수도 있어, 숫자가 없고 바로 뒤가 재료 줄이며 반죽 머리글이 따로 있을 때만 빌드 섹션으로 본다
    /// (parse의 isPlainHeader·doughHeaderExists). 르방을 가리키는 줄·조리 문장은 아니다
    static func isBareLevainHeader(_ line: String) -> Bool {
        let outer = stripLeadingSymbols(outsideParens(line))
        return matchesLevain(outer)
            && outer.rxCount(#"[\p{L}\p{N}]+"#) <= 5
            // 가리키는 말은 괄호 속에도 온다 — "Levain (all of it)", "르방 (전량)"
            && !isLevainReference(line)
            && !startsWithMethodVerb(outer)
            && !isChatty(withoutTrailingSymbols(outer))
    }

    /// 반죽·재료 낱말뿐인 머리글 — "Dough", "For the dough:", "Dough Mix", "반죽", "반죽 만들기", "[반죽 재료]", "재료",
    /// "Pour la pâte". 빌드 섹션을 끝낼 때만 쓴다 (섹션 밖에서는 제목이나 표 머리글이다)
    static func isGenericDoughHeader(_ line: String) -> Bool {
        genericMemo.value(for: line, readGenericDoughHeader)
    }

    static let genericMemo = Memo<Bool>(size: 512)

    private static func readGenericDoughHeader(_ line: String) -> Bool {
        // 때·차례를 적은 짧은 라벨 뒤의 반죽 낱말도 반죽 머리글이다 — "Morning: dough", "STEP TWO: DOUGH", "아침: 반죽", "Le matin : la pâte"
        if hasScalar(line, ":") || hasScalar(line, "："), let labelled = line.rxFirst(doughLabel),
            namesDough(line.utf16Slice(labelled.end)), noteLeadMatch(line) == nil, !namesIngredient(labelled.text)
        {
            return true
        }
        let t = lowered(outsideParens(line))
        // 한·영 병기("[반죽 Dough]", "재료 / Ingredients")는 한글 쪽과 로마자 쪽을 따로 본다
        let halves = [
            trim(t.rxReplacingOccurrences(of: #"[^가-힣]+"#, with: " ")),
            trim(t.rxReplacingOccurrences(of: #"[^\p{L}\p{N}]+|[가-힣]+"#, with: " ")),
        ].filter { !$0.isEmpty }
        return !halves.isEmpty
            && halves.allSatisfy { h in
                h.rxReplacingOccurrences(of: #" +"#, with: " ").rxTest(
                    #"^(?:(?:for )?(?:the )?(?:main |final |bread )?dough(?: (?:ingredients|mix))?|(?:final |main |dough )?mix|autolyse|for the bread|(?:main )?ingredients|(?:la )?recette|(?:pour )?(?:la )?pâte(?: finale)?|pétri(?:n|ssage)(?: final)?|(?:메인 ?|본 ?|최종 ?|빵 )?반죽(?: ?(?:재료|만들기|하기|배합))?|(?:메인 ?)?도우|(?:본 ?|나머지 ?)?재료)$"#
                )
            }
    }

    /// 머리글 앞의 짧은 라벨 — 수 없는 세 낱말까지와 쌍점 ("Morning: ", "Deuxième étape : ")
    static let doughLabel = #"^[^\p{L}\p{N}]*\p{L}[\p{L}'’]*(?:[ \t]+\p{L}[\p{L}'’]*){0,2}[ \t]*[:：][ \t]*(?=\p{L})"#
    /// 반죽에 들어가는 준비물 — 밀가루·물을 미리 익히거나 불린 것
    static let prepComponent = #"(?i)탕종|탕중|유다네|tangzhong|yudane|scald|soaker|roux"#
    /// 르방 빌드가 아닌 준비 단계 — 탕종·Soaker와 오토리즈
    static let prepStage = #"(?i)탕종|탕중|유다네|tangzhong|yudane|scald|soaker|roux|오토리즈|autoly"#
    /// 반죽·믹싱 낱말 — "Morning mix", "반죽"
    static let doughWord = #"(?i)믹싱|반죽|mix|dough|pâte|pétri"#
    /// 반죽 낱말이 때·차례를 가리키는 말과 함께 있다 — "반죽 전날 밤", "Night before mixing", "Feed before mixing the dough",
    /// "믹싱 직전 한 번 더" (반죽이 아니라 반죽을 기준으로 한 때다) — 이나 전치사·이음말로 끝나 아래 재료로 이어지는 단계의 말이다
    /// ("Mix in", "Mix with:", "Mix together with:")
    static let doughTiming =
        #"(?i)(?<![\p{L}\p{N}])(?:before|after|prior|avant|après)(?![\p{L}\p{N}])|(?<![\p{L}\p{N}])(?:in|into|with|avec|and|et|to)[^\p{L}\p{N}]*$|전날|직전|전에|후에|(?<![가-힣])[전후](?![가-힣])"#

    /// 반죽을 가리키는 머리글인가 — "Final dough", "본반죽", "Dough", "Final mix", "반죽" (재료 목록의 머리글 "Ingredients"·"재료"는 아니다)
    static func namesDough(_ line: String) -> Bool {
        isMainDoughHeader(line) || (isGenericDoughHeader(line) && line.rxTest(doughWord))
    }

    /// 르방 빌드가 아닌 준비 단계·반죽 머리글 — 탕종·오토리즈·Soaker, 반죽·믹싱 낱말("Morning mix", "반죽").
    /// 괄호 밖에서 본다 — "2차 리프레시 (반죽 4시간 전)"의 반죽은 때를 가리킨다
    static func isPrepHeader(_ line: String) -> Bool {
        let outer = outsideParens(line)
        return outer.rxTest(prepStage) || outer.rxTest(doughWord)
    }

    /// 재료 목록 뒤의 덧붙임 머리글 — "Notes", "Baker's notes", "Tips:", "La recette :", "Nutrition Facts", "꿀팁", "참고사항", "노트:" (머리글 꼴일 때만)
    static let notesShape = headerShape(
        #"notes?|tips?(?: (?:and|&) tricks)?|recette|réalisation|astuces?|nutrition(?:al)?(?: (?:facts|info|information|values))?|(?:valeurs|informations) nutritionnelles|[가-힣]*팁|참고(?: ?사항)?|노트|메모|영양 ?(?:성분|정보)"#,
        #"notes?|tips?|astuces?|nutrition(?:al)?(?: (?:facts|info|information|values))?"#
    )
    static let notesShapeHints = Keywords([
        "note", "tip", "recette", "réalisation", "astuce", "nutrition", "팁", "참고", "노트", "메모", "영양",
    ])

    static func isNotesHeader(_ line: String) -> Bool {
        let core = headerCore(line)
        return quick(mayContain(core, notesShapeHints), false) { core.rxTest(notesShape) }
    }

    static let methodHeaderKeywords = Keywords([
        "만드는 법", "만드는법", "방법", "만들기", "순서", "공정", "과정",
        "method", "instruction", "direction", "préparation", "étapes",
    ])

    /// 공정(만드는 법) 섹션 헤더 — 이후 줄은 서술부로 보고 파싱을 멈춘다. 괄호 밖에서 본다 ("olive oil, for the bowl (see note)",
    /// "Add-ins (see method)"는 재료 줄이다)
    static func isMethodHeader(_ line: String) -> Bool {
        methodMemo.value(for: line, readMethodHeader)
    }

    static let methodMemo = Memo<Bool>(size: 512)

    private static func readMethodHeader(_ line: String) -> Bool {
        let core = headerCore(line)
        return !matchesLevain(core)
            && (hasProcedureWord(core)
                || quick(mayContain(core, notesShapeHints), false) { core.rxTest(notesShape) })
    }

    /// 만드는 법을 가리키는 낱말 (isMethodHeader의 앞쪽 낱말들)
    static func hasProcedureWord(_ line: String) -> Bool {
        contains(line, methodHeaderKeywords)
            || containsWord(line, "steps", hint: hintSteps)
            || containsWord(line, "how to", hint: hintHowTo)
            || containsWord(line, "procedures?", hint: hintProcedure)
    }

    /// 만드는 법 머리글 — 덧붙임 낱말(Notes·Tips·팁)은 빼고 본다. 사진의 두 단 카드에서 공정 단을 알아볼 때(OCRLayout) 쓴다 —
    /// "Ingredient | Grams | Notes" 표의 Notes는 비고 칸이지 공정 단이 아니다 (iOS 전용)
    static func isProcedureHeader(_ line: String) -> Bool {
        !matchesLevain(line) && hasProcedureWord(line)
    }

    // MARK: 파싱

    static let pctWordKeywords = Keywords(["percent", "퍼센트"])
    static let sentenceEndHints = Keywords([".", "!", "?"])
    static let instantYeastKeywords = Keywords(["인스턴트", "드라이", "instant", "dry", "sèche"])
    static let ficheInstantYeastKeywords = Keywords(["인스턴트", "드라이", "instant", "dry"])
    static let toldHints = Keywords(["스타터", "starter"])

    /// 파싱의 한 조각 — 원문 한 줄(또는 그 줄을 나눈 조각)
    struct Segment {
        var text: String
        /// 앞뒤 공백을 뗀 글 (웹의 `text.trim()`)
        var line: String
        var hadDuration: Bool
        var lineIndex: Int
        var fiche: Bool
        /// 단계 번호("2단계: …")나 시각("금요일 밤 10시 …", "21:30 …")을 걷어낸 줄 — 일정표·단계 제목일 수 있어, 바로 뒤가 재료일
        /// 때만 섹션 머리글이고 만드는 법 머리글로는 보지 않는다 (예전에는 그 수가 남아 머리글이 아니었다)
        var timed: Bool
        /// 줄 머리에 날·단계 표시나 시각이 붙은 일정의 한 줄 ("21:00 르방 빌드", "D-1 22:00 …", "Day 2 – …")
        var scheduled: Bool
        /// 조리 문장 — 첫 양보다 앞에 조리 동사가 있거나("Mix leaven into 700g of the water", "After the autolyse, add 100g levain",
        /// "Autolyse: flour 500, water 350") 서술문이다("…넣고 섞는다"). 재료 목록의 줄이 아니라 단계라, 목록에 이미 적힌
        /// 밀가루·물·소금·르방을 되풀이한 것이면 다시 더하지 않는다 (일정의 한 줄 scheduled, 번호 붙은 단계 step도 같다)
        var sentence: Bool
        /// 서술문(…요/…다로 끝나거나, 이어 쓰는 서술이거나, 여러 문장을 이은 문단) — 단위 없는 수는 양이 아니다
        var prose: Bool
        /// 번호를 붙인 줄("1) 밀가루 + 물 380g 오토리즈", "2. 르방 넣기") — 번호 없는 재료 목록 뒤에서는 만드는 법의 단계다
        var step: Bool
        /// 라벨 뒤에 재료를 이어 쓴 줄의 조각 ("Bake day: flour 500, …", "Next day add: 400g bread flour, …")
        var labelled: Bool
        /// 끝말이 붙은 단위 없는 한 줄 목록의 조각("강력분 300, 우유 200, 설탕 30, 소금 5, 이스트 3, 버터 30 넣고 반죽해요") —
        /// 재료 목록이 아직 없으면 그 줄이 목록이라, 서술문이어도 조각마다 양으로 읽는다
        var list: Bool
        /// 앱 배합표의 재료 행 — 이름·그램을 자리로 읽은 값 (전처리·구분자 분할을 거치지 않는다)
        var row: FicheRow?
        /// 한 줄에 쓴 르방 빌드의 머리글("Levain: 20g starter + 40g water + 40g flour")이면 뒤따르는 재료 조각 수
        var inlineBuild: Int?
        /// 한 줄을 여러 조각으로 나눈 것 가운데 하나 — 조리 동사로 시작하는 양 없는 조각("Mix with 100g flour and 100g water"의 "Mix")은 머리글이 아니다
        var fragment: Bool
        /// 라벨 없이 쓴 먹이 줄(feedLine)에 끼워 넣은 머리 조각 — 원문에 없는 줄이라 섹션 머리글로 세지 않는다
        var unlabelled: Bool
        /// 같은 줄에서 밀가루·물·소금·르방의 양을 적은 문장보다 뒤의 문장에 든 조각 ("…, 20 salt. oh and bake at 250 for 20 lid on")
        var later = false

        init(
            _ text: String, hadDuration: Bool, lineIndex: Int, fiche: Bool, timed: Bool, scheduled: Bool = false,
            sentence: Bool, prose: Bool, step: Bool = false, labelled: Bool = false, list: Bool = false,
            row: FicheRow? = nil, inlineBuild: Int? = nil, fragment: Bool = false, unlabelled: Bool = false
        ) {
            self.text = text
            self.line = RecipeTextParser.trim(text)
            self.hadDuration = hadDuration
            self.lineIndex = lineIndex
            self.fiche = fiche
            self.timed = timed
            self.scheduled = scheduled
            self.sentence = sentence
            self.prose = prose
            self.step = step
            self.labelled = labelled
            self.list = list
            self.row = row
            self.inlineBuild = inlineBuild
            self.fragment = fragment
            self.unlabelled = unlabelled
        }
    }

    /// 웹 `line.indexOf(needle, from)` — UTF-16 자리, 없으면 -1
    static func utf16IndexOf(_ needle: [UInt16], in hay: [UInt16], from: Int) -> Int {
        let start = Swift.max(0, Swift.min(from, hay.count))
        if needle.isEmpty { return start }
        if needle.count > hay.count { return -1 }
        var i = start
        let last = hay.count - needle.count
        while i <= last {
            if hay[i] == needle[0] {
                var j = 1
                while j < needle.count, hay[i + j] == needle[j] { j += 1 }
                if j == needle.count { return i }
            }
            i += 1
        }
        return -1
    }

    /// 목록에 적힌 재료의 종류 — 밀가루·물·소금·르방과 바시나주
    enum ListedKind: Hashable { case flour, water, salt, levain, bassinage }

    static func listedKind(_ kind: CoreKind) -> ListedKind {
        switch kind {
        case .flour: return .flour
        case .water: return .water
        case .salt: return .salt
        case .levain: return .levain
        }
    }

    /// 같은 물·소금·르방을 같은 %로 다시 적은 줄을 가리는 열쇠
    struct RatedKey: Hashable {
        var kind: CoreKind?
        var pct: Double
    }

    public static func parse(_ text: String) -> ParsedRecipeText {
        var name: String?
        // 앱 배합표 제목 줄에서 읽은 이름과, 그 밖의 이름을 읽은 줄 — 앱이 쓴 이름은 고치지 않고 돌려준다
        var appName: String?
        var titleLine = -1
        var flours: [Flour] = []
        var water = 0.0
        var bassinage = 0.0
        var salt = 0.0
        var levainGrams = 0.0
        var levainHydration = 1.0
        var levainHydrationExplicit = false
        var levainName: String?
        var levainLine = ""
        var liquids: [Liquid] = []
        var yeast = Yeast()
        var extras: [Extra] = []
        var matched = 0
        // 분할 개수 — 분량을 밝힌 표기에서 읽은 것이 나누는 공정에서 읽은 것보다 앞선다
        var statedPieces: Double?
        var dividedPieces: Double?
        var methodStart: Int?

        // 섹션 상태 — 르방 빌드 섹션 재료는 본반죽에 합산하지 않는다
        // aside: 반죽 밖의 구성요소(데치는 물·토핑·필링)나 총배합 표 — 다음 머리글까지 건너뛴다
        enum Section { case main, levainBuild, aside, stopped }
        var section = Section.main
        var inlineEnd = -1
        var inlineResume = Section.main
        var inlineUntil = Int.max
        // 머리글로 연 빌드 섹션이 머리글 없이 끝나는 자리 (buildEnd — Int.max는 웹의 Infinity)
        var buildUntil = Int.max
        // 반죽 밖 구성요소의 원문 줄 번호 — 노트 앞에 옮겨 적는다 (총배합 표는 옮기지 않는다)
        var asideLines = Set<Int>()
        // 그 가운데 반죽 밖 구성요소가 아닌 줄 — 섹션 사이의 메모 묶음("Notes"). iOS 전용: asideLineIndexes에서 뺀다
        var notedLines = Set<Int>()
        // 도구를 늘어놓은 줄("Matériel : cocotte 24 cm, banneton 750 g") — 웹처럼 배합에도 노트에도 넣지 않는다. iOS 전용: 틀·바구니의
        // 크기를 모델이 재료로 읽지 않게 asideLineIndexes에 넣는다
        var equipmentLines = Set<Int>()
        var asideNoted = false
        var asideIsNotes = false
        var buildFlour = 0.0
        var buildWater = 0.0
        var buildTotal = 0.0
        // 빌드 섹션에서 컵·스푼으로 적은 르방·밀가루·물 줄을 읽었는가
        var buildMeasured = false
        // 조리 문장이라 거른 마지막 조각의 자리 (단위 없는 조각)
        var methodSkipped = -1
        // 조리 문장이 아닌 줄(재료 목록)에 적힌 밀가루·물·소금·르방·바시나주와 그 양 — 본반죽과 빌드 섹션을 따로 센다
        var listedMain: [ListedKind: [Double]] = [:]
        var listedBuild: [ListedKind: [Double]] = [:]
        // 번호 없이 적은 재료 줄이 있었는가 (섹션별) — 그 뒤의 번호 붙은 줄은 만드는 법의 단계다
        var unnumberedMain = false
        var unnumberedBuild = false
        func record(_ build: Bool, _ kind: ListedKind, _ grams: Double, _ numbered: Bool) {
            if build {
                listedBuild[kind, default: []].append(grams)
                if !numbered { unnumberedBuild = true }
            } else {
                listedMain[kind, default: []].append(grams)
                if !numbered { unnumberedMain = true }
            }
        }
        // 단계에 적힌 밀가루·물·소금·르방 가운데 그때까지의 목록이 주지 않은 것 — 글을 다 읽은 뒤에 더할지 가린다
        var pending:
            [(index: Int, grams: Double, leadPct: Double?, percent: Double?, kind: ListedKind, at: Int)] = []
        // 반죽의 수분율을 적은 말("78% hydration", "수분율 75%")의 % — %만 적은 배합에 물이 따로 없으면 물의 %다
        var statedHydration: Double?
        // 밀가루 대비 %만 적은 재료 줄 — 밀가루 합이 정해진 뒤 그램으로 바꾼다
        var rated: [(segment: Segment, pct: Double)] = []
        // 총 밀가루를 적은 줄("Total flour: 1000g", "총 밀가루 1000g")의 양 — 밀가루 줄이 따로 없는 %만 적은 배합의 기준이다
        var flourBasis: (name: String, grams: Double)?
        // 합계를 적은 줄의 수 — 총 물·총 반죽 무게까지 적은 합계 묶음의 총 밀가루는 르방 속 밀가루까지 더한 값이다
        var totalLines = 0
        // 컵·스푼·낱개로 적은 물·우유·달걀이 있었는가
        var liquidMeasured = false
        // 빌드 안의 다음 단계 머리글("2차 리프레시", "아침") 바로 뒤 — 앞 단계에 종이 있었으면 그 단계의 첫 르방 줄은
        // 앞 단계에서 넘겨받은 양이다 ("Stir together, then add: / 20g starter"처럼 종을 뒤에 쓴 한 단계 빌드는 아니다)
        var buildStageStart = false
        var buildSeedSeen = false
        var buildLevainHydration: Double?
        // 풀리시·비가의 관례 수분율 — 빌드 섹션의 물/밀가루 비가 있으면 그쪽이 먼저다
        var prefermentDefault: Double?
        // 앱 배합표 제목 줄 다음의 첫 재료들은 이름과 무관하게("Manitoba", "Tipo 00") 밀가루 행이다 — 배합표는 밀가루 행
        // 다음에 늘 본반죽 물 행(0 g이어도)을 쓰므로, 물 줄이나 밀가루가 아닌 첫 재료에서 이 구간이 끝난다
        var ficheFlours = true
        var ficheFlourSeen = false
        // 소금·르방 행 다음의 % 괄호 행은 이름과 무관하게 액체(수분 표기)·이스트·기타 재료다
        var ficheTail = false
        // 앱이 쓰는 순서(밀가루 → 물 → 소금 → 르방 → 액체·이스트·기타)일 때만 자리로 읽는다 — 밀가루 행보다 먼저 소금·르방
        // 행이 나오면 손으로 순서를 바꾼 글이라 그 뒤는 낱말 규칙으로 읽는다
        var ficheByPosition = true

        // 전처리 + 구분자 분할
        let columns = labelColumns(lines(of: text))
        let paired = pairLines(columns.lines, origin: columns.origin.map { $0 < 0 ? [] : [$0] })
        let bracketed = splitBracketHeads(paired.lines, origin: paired.origin)
        let rawLines = bracketed.lines
        let rawOrigin = bracketed.origin
        let bracketHeads = bracketed.heads
        var segments: [Segment] = []
        var ficheTitleSeen = false
        // 앱 배합표 제목 줄 앞의 인용·글머리 기호 — nil이면 앱 배합표가 아니다
        var appFichePrefix: String?
        let firstLine = rawLines.firstIndex { !trim($0).isEmpty } ?? -1
        // 무게가 적힌 줄이 이미 나왔는가 — 그 뒤의 줄은 제목이 아니라 재료 목록의 줄이다
        var amountSeen = false
        // 재료 종류별로 양이 적힌 마지막 줄 — 필요할 때 한 번만 훑는다
        var lastOfKind: [IngredientKind: Int]?
        /// 괄호 속 무게가 그 줄 재료의 양인가 (괄호 밖의 글 outer로 가린다) — 재료 목록이 시작된 뒤의 줄이거나, 아는 재료 이름인데 그
        /// 종류의 재료가 아래에 따로 없을 때다 ("Bread flour (1kg for 2 loaves) / Water 700g / …"). 아래에 따로 있으면 재료 낱말이 든
        /// 제목이다 ("소금빵 (개당 60g) / 강력분 500g / … / 소금 10g")
        func ownsParen(_ lineIndex: Int, _ outer: String) -> Bool {
            let kind = ingredientKind(outer)
            // 빈 줄 뒤에 온 모르는 이름의 줄은 다른 구성요소의 제목·머리글이다 ("… / (빈 줄) / 파네토네 (500g 틀 2개) / (빈 줄) / [1차 반죽] …",
            // "(빈 줄) / Valeurs nutritionnelles (pour 100 g) / Énergie …") — 재료 줄은 앞 재료 줄에 붙어 있다
            if amountSeen { return kind != nil || (lineIndex > 0 && !trim(rawLines[lineIndex - 1]).isEmpty) }
            guard let kind else { return false }
            if lastOfKind == nil {
                var map: [IngredientKind: Int] = [:]
                for (i, l) in rawLines.enumerated() {
                    if let k = ingredientKind(l), hasAmount(numberTokens(in: l)) { map[k] = i }
                }
                lastOfKind = map
            }
            return (lastOfKind?[kind] ?? -1) <= lineIndex
        }
        /// 원문 줄이 비었는가 (글 밖은 빈 줄이다 — 웹 `(rawLines[i] ?? '').trim() === ''`)
        func blankAt(_ i: Int) -> Bool { i < 0 || i >= rawLines.count || trim(rawLines[i]).isEmpty }
        // 양이 적힌 밀가루 줄들 — 필요할 때 한 번만 훑는다
        var flourRows: Set<Int>?
        func flourLines() -> Set<Int> {
            if let flourRows { return flourRows }
            var at = Set<Int>()
            for (i, l) in rawLines.enumerated() where matchesFlour(l) && hasAmount(numberTokens(in: l)) { at.insert(i) }
            flourRows = at
            return at
        }
        /// 그 줄 밖에 양이 적힌 밀가루 줄이 있는가
        func flourElsewhere(_ lineIndex: Int) -> Bool {
            let rows = flourLines()
            return rows.count > (rows.contains(lineIndex) ? 1 : 0)
        }
        /// 머리글 바로 아래(빈 줄은 건너)의 묶음이 빌드의 재료인가 — 첫 줄에 양이 적혀 있고, 양이 적힌 줄이 이어지는 동안(빈 줄이나 양 없는
        /// 줄 — 다음 머리글 — 까지, 스무 줄까지 본다) 소금이 없다. 르방 빌드에는 소금이 없다: 소금이 든 묶음은 반죽이다
        func buildBelow(_ lineIndex: Int) -> Bool {
            var k = lineIndex + 1
            while k < rawLines.count, trim(rawLines[k]).isEmpty { k += 1 }
            if k >= rawLines.count || !hasAmount(numberTokens(in: rawLines[k])) { return false }
            let end = k + 20
            while k < rawLines.count, k < end, hasAmount(numberTokens(in: rawLines[k])) {
                if matchesSalt(rawLines[k]) { return false }
                k += 1
            }
            return true
        }
        // 양이 적힌 밀가루 줄들의 밀가루 양 (줄을 조각으로 나눠 밀가루 조각만 센다) — 필요할 때 한 번만 훑는다
        var flourSum: Double?
        func flourGrams() -> Double {
            if let flourSum { return flourSum }
            var sum = 0.0
            for i in flourLines().sorted() {
                for piece in splitSegments(rawLines[i]) where ingredientKind(piece) == .flour { sum += pickGrams(piece) ?? 0 }
            }
            flourSum = sum
            return sum
        }
        // 소금의 양을 적은 줄 — 소금 조각에 붙은 무게와 스푼·꼬집·%("2 tsp fine salt", "소금 1작은술", "Salt 2%"), 이름이 세 낱말까지인
        // 조각의 맨 수("소금 10")가 양이다 (문장 속의 수 "Add salt after 30 minutes"는 아니다). 필요할 때 한 번만 훑는다.
        // before: 그 줄보다 앞의 줄만 본다
        var saltRows: [Int]?
        func saltElsewhere(_ lineIndex: Int, before: Bool = false) -> Bool {
            if saltRows == nil {
                var rows: [Int] = []
                for (i, l) in rawLines.enumerated() where matchesSalt(l) {
                    func given(_ p: String) -> Bool {
                        ingredientKind(p) == .salt
                            && numberTokens(in: p).contains { $0.kind != .bare || letterWords(ingredientName(from: outsideParens(p))) <= 3 }
                    }
                    if splitSegments(l).contains(where: given) { rows.append(i) }
                }
                saltRows = rows
            }
            return saltRows!.contains { $0 != lineIndex && (!before || $0 < lineIndex) }
        }
        // 같은 이름에 번호를 붙여 나눠 적은 줄들("Water 1 375 g" / "Water 2 25 g")의 번호는 양이 아니다 — 이웃 번호의 줄이 있을 때만
        // 번호를 뗀다 ("Farine T65 1 000 g"의 1은 천 단위의 앞자리다). 필요할 때 한 번만 훑는다
        var indexedNames: Set<String>?
        func indexed(_ m: RxMatch) -> Bool {
            if indexedNames == nil {
                var names = Set<String>()
                for l in rawLines where hasDigit(l) {
                    if let other = l.rxFirst(indexedName) {
                        names.insert(lowered(trim(other.group(1) ?? "")) + " " + (other.group(2) ?? ""))
                    }
                }
                indexedNames = names
            }
            // 1번부터 이어진 번호일 때만이다
            let name = lowered(trim(m.group(1) ?? ""))
            let n = Int(m.group(2) ?? "") ?? 0
            for k in 1...max(n, 2) where !indexedNames!.contains(name + " " + String(k)) { return false }
            return true
        }
        for (lineIndex, rawLine) in rawLines.enumerated() {
            if let appTitle = appFicheTitle(plainSpaces(rawLine)) {
                // 배합표를 두 개 붙여넣었으면(원본 + 변환본, 메일의 인용본) 첫 번째만 읽는다
                if appFichePrefix != nil { break }
                // 앱 배합표 제목은 이름으로만 읽는다. 그 앞의 줄(메모 제목, 메일·대화 머리)은 배합이 아니다
                let title = trim(appTitle.name)
                name = title.isEmpty ? nil : title
                appName = name
                segments.removeAll()
                statedPieces = nil
                dividedPieces = nil
                appFichePrefix = appTitle.prefix
                ficheTitleSeen = true
                continue
            }
            let fiche = ficheTitleSeen
            if isFicheTitle(rawLine) { ficheTitleSeen = true }
            if let prefix = appFichePrefix, let row = ficheRow(rawLine, prefix: prefix) {
                segments.append(
                    Segment(
                        row.text, hadDuration: false, lineIndex: lineIndex, fiche: fiche, timed: false,
                        sentence: false, prose: false, row: row))
                continue
            }
            // "G." "1)" 같은 머리 기호를 먼저 떼야 헤더("1. 재료")를 제대로 거른다
            let numbered = hasDigit(rawLine) ? rawLine.rxFirst(indexedName) : nil
            let source =
                numbered.map { indexed($0) ? rawLine.utf16Slice(0, ($0.group(1) ?? "").utf16.count) + rawLine.utf16Slice($0.end) : rawLine }
                ?? rawLine
            let massBelow =
                lineIndex + 1 < rawLines.count && numberTokens(in: rawLines[lineIndex + 1]).contains { $0.kind == .mass }
            let pre = buildHeading(
                stripNonAmounts(
                    stripTemperatures(stripSocialTokens(cleanTitle(source))), title: lineIndex == firstLine, below: massBelow),
                heads: (lineIndex == 0 || trim(rawLines[lineIndex - 1]).isEmpty) && massBelow, built: { buildBelow(lineIndex) })
            if let served = servings(in: pre) {
                if served.stated {
                    if statedPieces == nil { statedPieces = served.count }
                } else if dividedPieces == nil {
                    dividedPieces = served.count
                }
            }
            let body = stripYieldLead(pre)
            var line = stripDurations(body)
            // 시간·차수만 남았던 공정 줄("벌크 발효 4시간", "1차 발효")은 제목 후보가 아니다
            let hadDuration = !same(line, body)
            // 줄 머리의 시각을 걷고 남은 쌍점은 시각에 딸린 것이다 — "오후 9시 : 르방 밥주기 (…)", "21h : rafraîchi du levain (…)"
            if hadDuration { line = line.rxReplacingFirst(of: #"^[ \t]*[:：][ \t]*"#, with: "") }
            // 글자·숫자가 없는 꾸밈 줄("━━━━", "---", ".")은 빈 줄이다
            if !hasLetterOrDigit(line) { line = "" }
            // 재료 줄 바로 아래에 통째로 괄호에 넣어 적은 줄은 그 재료에 붙인 메모다 — "Liquid levain 305 g / (all less 27 g)"
            if line.utf16.first == 0x28, parenSpans(line).first?.1 == line.utf16.count - 1, ingredientKind(line) == nil,
                lineIndex > 0, hasAmount(numberTokens(in: rawLines[lineIndex - 1]))
            {
                line = ""
            }
            // 제목·머리글에 붙은 분량("… (makes 12)", "재료 (1덩이, 약 950g)")의 수는 재료가 아니다
            if let noted = titleYield(
                line, first: lineIndex == firstLine, owns: { ownsParen(lineIndex, $0) },
                // 줄마다 빈 줄을 둔 목록의 첫 재료("바나나 2개 / (빈 줄) / 강력분 300g / (빈 줄) / …")는 제목이 아니다
                counted: lineIndex == firstLine
                    && ((blankAt(lineIndex + 1)
                        && !(!blankAt(lineIndex + 2) && blankAt(lineIndex + 3) && !blankAt(lineIndex + 4)))
                        || line.rxTest(koBread)))
            {
                line = noted.title
                if statedPieces == nil { statedPieces = noted.count }
            }
            amountSeen = amountSeen || numberTokens(in: line).contains { $0.kind == .mass }
            // 번호를 붙인 빌드를 가리키는 줄의 번호는 양이 아니다 — "all of levain 1", "르방 1 전량" (수가 그 한 자리뿐일 때)
            // (정규식은 마지막에 본다 — 긴 줄에서 비싸다. 넷 다 글만 보는 판정이라 차례가 결과를 바꾸지 않는다)
            if hasDigit(line), isLevainReference(line), numberTokens(in: line).count == 1, line.rxTest(referenceOrdinal) {
                line = line.rxReplacingFirst(of: referenceOrdinal, with: "")
            }
            // 앞 재료 줄 대신 쓸 수 있다고 따로 적은 줄("or all-purpose flour 500g", "또는 중력분 500g")은 재료가 아니다
            line =
                amountSeen && test(line, altLead, altHints)
                ? "" : dropAlternative(dropLevainReference(dropRemarkClause(line)))
            // 수·시간을 걷어 낸 자리에 남은 겹친 공백은 칸을 벌려 쓴 표가 아니다 — 원문에 겹친 공백이 있을 때만 표로 본다 ("rest 30 then 3
            // folds every 45"에서 "3 folds"를 걷은 자리)
            var pieces = splitSegments(line, spacedTable: rawLine.rxTest(spacedTablePattern))
            // 영양 정보·평점 줄과 다음번·지난번·조건 메모는 통째로 재료가 아니다 — 쉼표로 나뉜 조각을 하나씩 읽지 않는다
            // 도구를 늘어놓은 줄("Matériel : cocotte 24 cm, banneton 750 g", "도구: 반느통 1kg용, 무쇠냄비 24cm")의 크기도 양이 아니다
            let equipment = quick(mayContain(line, equipmentHints), false, { line.rxTest(equipmentLead) })
            if equipment { equipmentLines.insert(lineIndex) }
            if isCardLine(line, pieces) || equipment || (amountSeen && stripLeadingSymbols(line).rxTest(remarkLead)) {
                line = ""
                pieces = [""]
            }
            // 반죽 위에 얹거나 곁들이라는 단계의 양은 배합이 아니다 — 줄째 노트로 옮긴다. 그 줄의 소금이 그 글의 하나뿐인 소금이면 반죽에
            // 넣는 것이다 ("Sprinkle with 10g salt and 15g water, then squeeze through"; 반죽의 소금이 따로 있으면 위에 뿌리는 소금이다)
            if quick(mayContain(line, asideVerbHints), false, { line.utf16Slice(0, max(0, firstDigit(line))).rxTest(asideVerb) }),
                !(pieces.contains(where: { hasAmount(numberTokens(in: $0)) && ingredientKind($0) == .salt })
                    && !saltElsewhere(lineIndex))
            {
                asideLines.insert(lineIndex)
                line = ""
                pieces = [""]
            }
            let stepLed = hasStepLead(rawLine)
            let timed = stepLed || hasClock(body)
            let scheduled = stepLed || startsWithClock(body)
            let step = quick(hasDigit(rawLine), false) { rawLine.rxTest(numberedStep) }
            // 통째로 괄호에 넣은 줄("(All percentages are based on 500g of flour.)")은 괄호 속을 본다
            let lineOuter = outsideParens(line)
            let sentenceLead = stripLeadingSymbols(
                hasLetter(lineOuter) ? lineOuter : line.rxReplacingOccurrences(of: "[()]", with: " "))
            let prose =
                isChatty(withoutTrailingSymbols(sentenceLead))
                || quick(has(sentenceLead, koClauseHints), false) { sentenceLead.rxTest(koClause) }
                || (quick(has(sentenceLead, sentenceEndHints), false) { sentenceLead.rxTest(#"[.!?][ \t]+\p{Lu}"#) }
                    && letterWords(sentenceLead) >= 10)
            let beforeAmount = sentenceLead.utf16Slice(0, max(0, firstDigit(sentenceLead)))
            // 양보다 앞의 글이 낱말 둘 이상이고 with·and·avec·et으로 끝나도 문장이다 — "Feed the starter with 50g flour and 50g water"
            // (밀가루·물 같은 재료 이름 뒤의 "Bread flour with 12% protein 500g"는 아니다)
            let sentence =
                prose || quick(includes(sentenceLead, "오토리즈") || includes(sentenceLead, "믹싱"), false) {
                    sentenceLead.rxTest(stageLabelKo)
                }
                || quick(startsWithLatin(sentenceLead), false) { sentenceLead.rxTest(reserveLead) }
                || hasMethodVerb(beforeAmount)
                || beforeAmount.rxTest(basisLead)
                || quick(hasDigit(line), false, { line.rxTest(basisMark) })
                || (beforeAmount.rxTest(#"(?i)\p{L}[ \t]+[\p{L}'’]+[ \t]+(?:with|and|avec|et)[ \t]+$"#)
                    && [nil, IngredientKind.levain].contains(ingredientKind(beforeAmount)))
            // 라벨 뒤에 재료를 이어 쓴 줄 — "Levain: 50g starter + 50g flour + 50g water", "르방 밥주기 (스타터 10g + 밀가루 50g + 물 50g)",
            // "Final dough: 900 g flour, 780 g water, …", "데치는 물: 물 2L + 꿀 2큰술". 라벨과 쌍점 사이에는 괄호 메모가 끼기도 하고
            // ("Levain (night before): …", "Levain (1:5:5): …"), 괄호 뒤에 수 없는 말이 붙기도 한다 ("Levain fed (15 g starter, …), peaked")
            // 일정의 요일·때는 라벨이 아니다 — 그 뒤의 반죽·르방 라벨이 라벨이다
            let trimmedLine = unscheduledLine(trim(line))
            var labelled = quickMatch(hasScalar(trimmedLine, ":") || hasScalar(trimmedLine, "(")) {
                trimmedLine.rxFirst(labelledLine)
            }
            // 때를 적은 라벨 뒤에 르방 빌드의 라벨이 이어지면 그쪽이 라벨이다 — "Night before: levain build (10g starter + …)", "전날 밤: 르방 빌드 (…)"
            if let after = labelled?.group(2),
                let inner = quickMatch(hasScalar(after, ":") || hasScalar(after, "("), { after.rxFirst(labelledLine) }),
                isLevainBuildHeader(inner.group(1) ?? "")
            {
                labelled = inner
            }
            // 르방 빌드는 쌍점 대신 줄표로도 쓴다 — "Levain build - 10g starter, 50g flour, 50g water", "르방 빌드 — 스타터 25g, …"
            let dashed =
                labelled != nil
                ? nil
                : quickMatch(hasScalar(trimmedLine, "–") || hasScalar(trimmedLine, "—") || hasScalar(trimmedLine, "-")) {
                    trimmedLine.rxFirst(dashLabelledLine)
                }
            // 르방 빌드를 한 문장으로 쓴 글 — "르방은 전날 밤에 스타터 20g에 밀가루 50g, 물 50g 섞어서 실온에 뒀어요"
            // (르방 낱말로 시작하고 종·밀가루·물이 모두 있을 때만)
            let told =
                prose && line.rxTest(#"(?i)^[^\p{L}\p{N}]*(?:르방|르뱅|levain)"#)
                && test(line, #"(?i)스타터|starter"#, toldHints)
            if labelled != nil || dashed != nil || told {
                // 만들라는 말은 라벨이 아니다 — "Make the levain: …", "Make dough: …"
                let label =
                    (labelled ?? dashed).map {
                        trim(stripLeadingSymbols($0.group(1) ?? "")).rxReplacingFirst(
                            of: #"(?i)^(?:make|prepare)[ \t]+(?=\p{L})"#, with: "")
                    } ?? "르방"
                let source =
                    labelled.map { $0.group(2) ?? $0.group(3) ?? "" } ?? dashed.map { $0.group(2) ?? "" } ?? line
                let items = splitSegments(source).filter { hasAmount(numberTokens(in: $0)) }
                // 반죽 밖의 구성요소는 배합이 아니다 — 라벨 뒤가 이름 없는 양 하나면("Boiling water: 80g", "Barley malt syrup: 15g",
                // "Icing sugar (20g)") 라벨이 그 재료의 이름인 보통 재료 행이고, 수가 없는 괄호("Topping (optional)")는 머리글에 붙인 메모다
                let ownRow = items.count == 1 && !hasLetter(ingredientName(from: items[0]))
                let remark = labelled?.group(3).map { numberTokens(in: $0).isEmpty } ?? false
                // 소금물 라벨 뒤의 소금이 그 글의 하나뿐인 소금이면 반죽의 소금이다 ("소금물: 소금 10g, 물 25g")
                let brined =
                    hasBrine(label) && items.contains(where: { ingredientKind($0) == .salt }) && !saltElsewhere(lineIndex)
                if labelled != nil, isAsideHeader(label), !ownRow, !remark, !brined {
                    asideLines.insert(lineIndex)
                    continue
                }
                // 한 줄 빌드의 조각은 르방·밀가루·물뿐이다 — 풀리시·비가·스펀지에는 이스트도 든다 (이스트로 센다). 라벨을 붙여 쓴 빌드는
                // 머리글 아래에 줄마다 적은 빌드처럼 우유·달걀·설탕도 품는다 ("중종: 강력분 350g, 우유 230g, 이스트 4g") — 밀가루가 있고
                // 소금이 없을 때다 (르방 빌드에는 소금이 없다)
                func fed(_ p: String) -> Bool { !matchesLevain(p) && !isYeastLine(p) }
                let levainLabelled =
                    isBareLevainHeader(label) || isLevainBuildHeader(label) || (hasFeedVerb(label) && matchesLevain(label))
                let build: Bool
                if !levainLabelled {
                    build = false
                } else if items.allSatisfy({ p in
                    matchesLevain(p) || matchesFlour(p) || matchesWater(p) || isYeastLine(p)
                        || quick(mayContain(p, seedHints), false) { p.rxTest(seedWord) }
                }) {
                    build =
                        labelled != nil || dashed != nil
                        ? items.contains(where: fed)
                        : items.contains { fed($0) && matchesFlour($0) } && items.contains { fed($0) && matchesWater($0) }
                } else {
                    let kinds = items.map { ingredientKind($0) }
                    build =
                        (labelled != nil || dashed != nil) && kinds.contains(.flour) && !kinds.contains(.salt)
                        && !items.contains { contains($0, bassinageKeywords) }
                }
                let doughLabel = isMainDoughHeader(label) || isGenericDoughHeader(label)
                if items.count >= 2, build || ((labelled != nil || dashed != nil) && doughLabel) {
                    // 머리글 줄 + 재료 줄들로 읽는다 — 르방 빌드는 그 줄에서 끝난다
                    segments.append(
                        Segment(
                            label, hadDuration: hadDuration, lineIndex: lineIndex, fiche: fiche, timed: timed,
                            scheduled: scheduled, sentence: false, prose: false, inlineBuild: build ? items.count : nil))
                    // 조리 낱말 라벨("Autolyse: …", "Mix: …") 뒤의 재료는 단계에 적은 양이다
                    let stage = startsWithMethodVerb(label)
                    for part in items {
                        segments.append(
                            Segment(
                                part, hadDuration: hadDuration, lineIndex: lineIndex, fiche: fiche, timed: timed,
                                scheduled: scheduled, sentence: stage, prose: false, step: step, labelled: true))
                    }
                    continue
                }
                // 배합을 한 줄에 다 적은 글의 머리 라벨은 제목이다 — "호두 무화과 깜빠뉴: 강력분 400g, 물 370g, …", "Country loaf: 500g bread
                // flour, …" (두 낱말 이상이고 재료·섹션·조리 낱말이 아니며, 그 줄에 밀가루가 있고 아래에 무게가 적힌 줄이 없다)
                if let rest = labelled != nil ? labelled!.group(2) : dashed?.group(2),
                    lineIndex == firstLine, name == nil, !scheduled, items.count >= 2, letterWords(label) >= 2,
                    !label.rxTest("[/|,;·]"), ingredientKind(label) == nil, !isSectionHeading(label),
                    !isComponentHeader(label), !hasMethodVerb(label),
                    items.contains(where: { ingredientKind($0) == .flour }),
                    !rawLines.indices.contains(where: { i in
                        i > lineIndex && numberTokens(in: rawLines[i]).contains { $0.kind == .mass }
                    })
                {
                    name = titleCandidate(label)
                    titleLine = lineIndex
                    if name != nil {
                        line = rest
                        pieces = splitSegments(line)
                    }
                }
            }
            // 르방 라벨 뒤에 여러 재료를 이어 썼는데 한 줄 빌드로 읽히지 않은 줄("Sponge: 200g flour, 200g water, 5g yeast, 8g salt")의 첫
            // 조각은 라벨 뒤의 재료다. 조각이 하나뿐인 줄("Levain: 150g whole wheat", "르방: 통밀 100g")은 라벨이 그 재료의 이름이다
            if pieces.count > 1, pieces.dropFirst().contains(where: { hasAmount(numberTokens(in: $0)) }),
                let head = pieces[0].rxFirst(levainLabel), matchesLevain(head.text)
            {
                let after = pieces[0].utf16Slice(head.end)
                if hasAmount(numberTokens(in: after)), namesIngredient(after), !matchesLevain(after) {
                    pieces = [after] + pieces.dropFirst()
                }
            }
            // 앞 조각의 양을 괄호에 풀어 쓴 조각("780g water, divided (730g + 50g)")은 재료가 아니다
            var parts = pieces.indices.filter { $0 == 0 || !isBreakdown(pieces[$0 - 1], pieces[$0]) }.map { pieces[$0] }
            // 무게 단위 없는 줄 — 조리 동사를 뗀 나머지가 재료면 그 나머지를 읽는다 ("Add levain 100" → "levain 100",
            // "Mix flour 500, water 350, add salt 10"). 굽기 단계로 시작하는 줄은 통째로 조리 문장이다 — 뒤 조각의 물은 스팀용이라
            // ("Preheat oven 250, pour boiling water 200 into tray") 조각으로 나누지 않는다
            if !numberTokens(in: line).contains(where: { $0.kind == .mass }) {
                let head = stripLeadingSymbols(outsideParens(parts[0]))
                // (지난 일로 적은 굽기도 같다 — "baked 20 lid on / 22 lid off at 450". 뒤 조각이 아는 재료의 양이면 굽기 줄이 아니라 그날의
                // 기록이다: "Baked this morning, 500 flour, 350 water, 10 salt, 100 starter")
                let baked =
                    quick(startsWithLatin(head), false, { head.rxTest(bakedLead) }) && hasPastMethod(head)
                    && !parts.dropFirst().contains(where: { ingredientKind($0) != nil && hasOuterAmount($0) })
                parts =
                    parts.count > 1 && (hasBakeLead(head) || baked) && methodIngredient(parts[0]) == nil
                    ? [line] : parts.map { methodIngredient($0) ?? $0 }
            }
            // 라벨 없이 한 줄에 쓴 르방 먹이는 그 줄만의 빌드다 — 르방의 양이 내역의 합 이상이면 그 르방 조각만 읽는다
            var feed = feedLine(parts)
            // 그 글의 밀가루가 이 줄뿐이면 먹이가 아니라 반죽이다 — 수분율 100%의 반죽도 밀가루와 물의 양이 같다 ("500g rye flour, 500g
            // water, 100g starter / Salt 12g")
            if case .build? = feed, !flourElsewhere(lineIndex) { feed = nil }
            // 종의 양을 적지 않은 먹이는 증거가 더 있어야 한다 — 먹인다는 말이 있거나, 앞 단계의 르방을 통째로 가리키거나("1차 르방 전량,
            // 밀가루 50g, 물 50g"), 그 글의 다른 밀가루가 먹이의 두 배 이상이다. 아니면 반죽을 섞는 문장이다 ("Mélanger le levain avec 300g
            // d'eau et 300g de farine / 200g farine")
            if case .build(let build)? = feed, build.count == 2, !line.rxTest(feedWord), !hasWholeOf(line) {
                let fed = pickGrams(build.first(where: { ingredientKind($0) == .flour }) ?? "") ?? 0
                if flourGrams() - fed < fed * 2 { feed = nil }
            }
            switch feed {
            case .build(let build)?:
                segments.append(
                    Segment(
                        "르방", hadDuration: hadDuration, lineIndex: lineIndex, fiche: fiche, timed: timed,
                        scheduled: scheduled, sentence: false, prose: false, inlineBuild: build.count, unlabelled: true))
                for part in build {
                    segments.append(
                        Segment(
                            part, hadDuration: hadDuration, lineIndex: lineIndex, fiche: fiche, timed: timed,
                            scheduled: scheduled, sentence: false, prose: false))
                }
                continue
            case .levain(let levain)?:
                parts = [levain]
            case nil:
                break
            }
            // 이름에 양 하나를 붙인 짧은 조각 가운데 아는 재료가 둘 이상이면 목록으로 읽힌다 ("강력분 300, 우유 200, …, 버터 30 넣고
            // 반죽해요", "강력분 300g 우유 200g … 버터 30g 넣고 반죽해주세요") — 번호를 매긴 단계는 아니고, 무게 단위가 섞인 줄에서는 단위가
            // 붙은 조각만 목록의 조각이다 ("…, 3 coil folds, uncovered 20"의 단위 없는 수는 양이 아니다)
            let weighed = numberTokens(in: line).contains { $0.kind == .mass } || hasWrittenMass(line)
            let listed =
                prose
                && parts.filter { q in
                    !trim(q).rxTest(listMarker)
                        && numberTokens(in: q).filter { $0.kind == .bare || $0.kind == .mass }.count == 1
                        && letterWords(ingredientName(from: q)) <= 3
                        && ingredientKind(q) != nil
                }.count >= 2
            // 배합을 적은 문장이 끝난 자리 — 그 뒤 문장의 조각은 later다 (조각은 줄에 적힌 차례대로라 앞에서부터 찾는다)
            var listEnd = -1
            let lineUnits = parts.count > 1 ? Array(line.utf16) : []
            if parts.count > 1 {
                var at = 0
                let told = sentences(line)
                for (i, sentence) in told.enumerated() {
                    at = utf16IndexOf(Array(sentence.utf16), in: lineUnits, from: at) + sentence.utf16.count
                    if i < told.count - 1, hasAmount(numberTokens(in: sentence)), coreNames(sentence) >= 1 {
                        listEnd = at
                        break
                    }
                }
            }
            var from = 0
            for part in parts {
                let list = listed && (!weighed || hasWrittenMass(part))
                // 고쳐 쓴 조각("Water 700g + 50g")은 줄에서 찾지 못한다 — 그 뒤로는 찾지 않는다 (긴 줄을 조각마다 끝까지 훑지 않게)
                let piece = Array(trim(part).utf16)
                let at = listEnd < 0 ? -1 : utf16IndexOf(piece, in: lineUnits, from: from)
                if at >= 0 { from = at + piece.count } else { listEnd = -1 }
                var segment = Segment(
                    part, hadDuration: hadDuration, lineIndex: lineIndex, fiche: fiche, timed: timed,
                    scheduled: scheduled, sentence: sentence, prose: prose, step: step,
                    labelled: labelled != nil || dashed != nil, list: list, fragment: parts.count > 1)
                segment.later = at >= listEnd && listEnd >= 0 && at >= 0
                segments.append(segment)
            }
        }

        func addYeast(_ line: String, _ grams: Double) {
            yeast.grams += grams
            if contains(line, instantYeastKeywords) || containsWord(line, "IDY", hint: hintIDY) { yeast.type = .instant }
        }

        /// 본반죽의 재료 한 줄을 종류에 맞춰 더한다 — leadPct·percent는 르방 줄에 적힌 % (statedLevainHydration)
        func addToDough(_ segment: Segment, _ grams: Double, _ leadPct: Double?, _ percent: Double?) {
            let line = segment.line
            let cls = classText(line)
            let note = waterRatioNote(line)
            let flourCount = flours.count
            // 서술문으로 쓴 재료 줄의 이름은 양 앞까지다 — 양 뒤의 서술어·메모("넣어주세요", "기준으로 계산하세요")는 이름이 아니다
            let named = segment.prose ? sentenceRowName(line) : nil
            let label = finishName(named ?? rowName(line, fiche: segment.fiche), nameTrim, line: line)
            if contains(line, bassinageKeywords) {
                if let clause = bassinageClause(line) {
                    water += clause.water
                    bassinage += clause.bassinage
                } else {
                    bassinage += grams
                }
            } else if matchesLevain(cls) {
                levainGrams += grams
                levainName = named ?? ingredientName(from: line)
                levainLine = line
                if let stated = statedLevainHydration(line, leadPct: leadPct, percent: percent) {
                    levainHydration = stated
                    levainHydrationExplicit = true
                } else if let h = prefermentHydration(line) {
                    prefermentDefault = h
                }
            } else if let note {
                // 수분 표기가 이름의 키워드보다 먼저다 — "Yeast water", "코코넛 워터", 수분율을 고친 우유
                liquids.append(
                    Liquid(
                        name: finishName(rowName(note.rest, fiche: segment.fiche), nameTrim, line: line), grams: grams,
                        waterRatio: note.ratio))
            } else if matchesSalt(cls) {
                salt += grams
            } else if isYeastLine(cls) {
                addYeast(line, grams)
            } else if matchesMilk(cls) {
                liquids.append(Liquid(name: label, grams: grams, waterRatio: LiquidPreset.milk.waterRatio))
            } else if matchesEgg(cls) {
                liquids.append(Liquid(name: label, grams: grams, waterRatio: LiquidPreset.egg.waterRatio))
            } else if matchesWater(cls) {
                water += grams
            } else if matchesFlour(cls) || (segment.fiche && ficheFlours) {
                flours.append(Flour(name: label, grams: grams))
                // % 열을 지운 배합표의 밀가루 행도 밀가루 구간을 연 것이다
                if segment.row != nil { ficheFlourSeen = true }
            } else {
                extras.append(Extra(name: label, grams: grams))
            }
            if flours.count == flourCount { ficheFlours = false }
        }

        // ── 섹션 머리글 판정 (미리 보기와 본 루프가 같은 기준을 쓴다)
        // 줄의 판정은 한 번만 한다 — 섹션 미리 보기가 같은 줄을 되풀이해 물어도 글 길이의 제곱이 걸리지 않게
        let count = segments.count
        var skipMemo = [Bool?](repeating: nil, count: count)
        var gramsMemo = [Double??](repeating: nil, count: count)
        var plainHeaderMemo = [Bool?](repeating: nil, count: count)
        var ingredientLineMemo = [Bool?](repeating: nil, count: count)
        var measureLineMemo = [Bool?](repeating: nil, count: count)
        /// 조각(앞뒤 공백을 뗀 글)이 shouldSkip에 걸리는가
        func skips(_ index: Int) -> Bool {
            if let known = skipMemo[index] { return known }
            let value = shouldSkip(segments[index].line)
            skipMemo[index] = value
            return value
        }
        /// 조각(앞뒤 공백을 뗀 글)의 pickGrams
        func gramsOf(_ index: Int) -> Double? {
            if let known = gramsMemo[index] { return known }
            let value = pickGrams(segments[index].line)
            gramsMemo[index] = .some(value)
            return value
        }
        /// 숫자 없는 머리글 줄인가 — 양이 없고 괄호 밖에 수·단위가 없다 ("Levain 20%"·"계란 2개"는 아니다).
        /// 본반죽 머리글은 분량 표기가 붙어도 머리글이다 ("Final dough - 2 loaves")
        func isPlainHeader(at index: Int) -> Bool {
            if let known = plainHeaderMemo[index] { return known }
            let seg = segments[index]
            let value: Bool = {
                if seg.row != nil || (seg.fragment && startsWithMethodVerb(stripLeadingSymbols(seg.text))) { return false }
                let line = seg.line
                if line.isEmpty { return false }
                if let grams = gramsOf(index), grams > 0 { return false }
                let outer = numberTokens(in: outsideParens(line))
                return outer.isEmpty || (isMainDoughHeader(line) && outer.allSatisfy { $0.kind == .measure })
            }()
            plainHeaderMemo[index] = value
            return value
        }
        /// 양이 적힌 재료 줄인가 — 서술문("…넣어 섞는다", "Mix 500g flour …")은 아니다
        func isIngredientLine(at index: Int) -> Bool {
            if let known = ingredientLineMemo[index] { return known }
            let seg = segments[index]
            let value: Bool = {
                if let row = seg.row { return row.grams > 0 }
                let line = seg.line
                if skips(index) { return false }
                guard let grams = gramsOf(index), grams > 0 else { return false }
                if isChatty(withoutTrailingSymbols(line)) { return false }
                return !startsWithMethodVerb(stripLeadingSymbols(line))
            }()
            ingredientLineMemo[index] = value
            return value
        }
        /// 양이 컵·스푼·낱개로만 적힌 재료 줄인가 ("1 tablespoon mature starter", "2 eggs")
        func isMeasureLine(at index: Int) -> Bool {
            if let known = measureLineMemo[index] { return known }
            let seg = segments[index]
            let line = seg.line
            let value =
                seg.row == nil
                && hasLetter(line)
                && numberTokens(in: outsideParens(line)).contains { $0.kind == .measure }
                && !skips(index)
                && !startsWithMethodVerb(stripLeadingSymbols(line))
            measureLineMemo[index] = value
            return value
        }
        /// 머리글 바로 다음(빈 줄 건너)이 재료 줄인가 — 공정의 단계 제목("1. 반죽")·서술 속 낱말은 섹션 머리글이 아니다.
        /// 양 없이 르방을 가리키는 줄("Final dough / All of the levain / 500 g flour")은 건너 그다음 줄을 본다 — 반죽 머리글 바로
        /// 아래의 르방 낱말뿐인 줄("Final mix / Levain / 800g flour")도 그렇다 (재료 머리글 아래의 "Ingredients / Levain / …"은 르방
        /// 빌드의 머리글일 수 있어 건너지 않는다). 건너뛴 줄들도 답이 같으므로 함께 기억한다
        var startsKnown = [Bool?](repeating: nil, count: count)
        func startsIngredients(_ index: Int) -> Bool {
            let dough = namesDough(segments[index].line)
            var k = index + 1
            while k < count, startsKnown[k - 1] == nil,
                segments[k].line.isEmpty
                    || (isPlainHeader(at: k)
                        && (isLevainReference(segments[k].line)
                            || (dough && k == index + 1 && isBareLevainHeader(segments[k].line))))
            {
                k += 1
            }
            // 한 줄에 쓴 먹이("Levain / Mix 40g starter with 80g flour and 80g water")에 끼워 넣은 머리 조각 뒤는 늘 재료다
            let starts =
                startsKnown[k - 1]
                ?? (k < count && (segments[k].unlabelled || isIngredientLine(at: k) || isMeasureLine(at: k)))
            for j in index..<k { startsKnown[j] = starts }
            return starts
        }
        /// 바로 앞 줄이 재료 줄인가 — 재료 목록 한가운데의 양 없는 줄("르방 (스타터)")은 섹션 머리글이 아니다
        func followsIngredient(_ index: Int) -> Bool {
            index > 0 && !segments[index - 1].line.isEmpty && isIngredientLine(at: index - 1)
        }
        // 자리별로 "그 자리부터 첫 반죽 머리글의 자리"와 "그 자리부터 뒤에 르방이 아닌 밀가루 줄이 있는가" — 빌드 안의 머리글마다 글 끝까지
        // 다시 훑지 않게 필요할 때 한 번만 뒤에서부터 채운다
        var ahead: (dough: [Int], flour: [Bool])?
        func lookAhead() -> (dough: [Int], flour: [Bool]) {
            if let ahead { return ahead }
            var doughAt = [Int](repeating: -1, count: count)
            var flourAt = [Bool](repeating: false, count: count)
            var dough = -1
            var flour = false
            for k in stride(from: count - 1, through: 0, by: -1) {
                let t = segments[k].line
                if isPlainHeader(at: k), isMainDoughHeader(t) || isGenericDoughHeader(t) { dough = k }
                flour = flour || (isIngredientLine(at: k) && matchesFlour(t) && !matchesLevain(t))
                doughAt[k] = dough
                flourAt[k] = flour
            }
            ahead = (doughAt, flourAt)
            return (doughAt, flourAt)
        }
        /// from부터 첫 반죽 머리글("Final dough", "본반죽", "Dough")의 자리 (없으면 -1)
        func laterDoughHeader(_ from: Int) -> Int {
            from < count ? lookAhead().dough[from] : -1
        }
        /// 머리글 아래 묶음(다음 빈 줄까지)의 재료 무게 합 (머리글마다 한 번만 센다)
        var blockSums: [Int: Double] = [:]
        func blockGramsAfter(_ header: Int) -> Double {
            if let sum = blockSums[header] { return sum }
            var j = header + 1
            while j < count, segments[j].line.isEmpty { j += 1 }
            var sum = 0.0
            while j < count, !segments[j].line.isEmpty {
                if isIngredientLine(at: j) { sum += pickGrams(segments[j].text) ?? 0 }
                j += 1
            }
            blockSums[header] = sum
            return sum
        }
        /// 빌드 섹션 안의 다른 머리글(르방 낱말이 없고 바로 뒤가 재료인 줄)에서 빌드가 끝나는가 — 아니면 빌드의 다음 단계다.
        /// - 다른 준비 단계·반죽 머리글(탕종·오토리즈·Soaker·"Morning mix"·"Dough day")이면 끝난다. 반죽 낱말이 때를 가리키면
        ///   ("2차 리프레시 (반죽 4시간 전)", "반죽 전날 밤", "Night before mixing", "Mix in") 아래 묶음으로 가린다
        /// - 그 아래 묶음(다음 빈 줄이나 다음 머리글까지)에 밀가루·물·르방 말고 다른 재료가 있으면 끝난다 — 먹이 낱말 머리글
        ///   ("2차 리프레시", "Second build", "2차 피딩") 아래에서는 소금이 있을 때만
        /// - 밀가루·물뿐인 묶음은 머리글이 무엇이든("12시간 후", "Before bed", "다음날 아침") 다음 먹이다. 다만 뒤에 반죽 머리글이
        ///   있는데 묶음 뒤로 밀가루가 더 없으면 그 묶음이 반죽의 밀가루이고("Levain … / Morning / 400 g flour / 300 g water /
        ///   Dough / 100 g levain / 8 g salt"), 앞 빌드의 다섯 배를 넘으면서 뒤 반죽 묶음보다 가볍지도 않으면 본반죽이다
        func endsBuild(_ index: Int) -> Bool {
            let header = segments[index].line
            let outer = outsideParens(header)
            if outer.rxTest(prepStage)
                || (outer.rxTest(doughWord) && (isGenericDoughHeader(header) || !outer.rxTest(doughTiming)))
            {
                return true
            }
            let feedHeader = hasBuildWord(header) || header.rxTest(#"(?i)먹이|feed|급여"#)
            var any = false
            var levainFirst = false
            var blockGrams = 0.0
            var k = index + 1
            while k < count, !segments[k].line.isEmpty {
                if !isIngredientLine(at: k) {
                    // 빈 줄 없이 이어 쓴 글의 다음 머리글에서 묶음이 끝난다
                    if any, isPlainHeader(at: k), startsIngredients(k) { break }
                    k += 1
                    continue
                }
                let l = segments[k].text
                if matchesLevain(l) {
                    if !any { levainFirst = true }
                } else if !matchesWater(l), !matchesFlour(l), !feedHeader || matchesSalt(l) {
                    return true
                }
                blockGrams += pickGrams(l) ?? 0
                any = true
                k += 1
            }
            if !any { return true }
            let dough = laterDoughHeader(k)
            if levainFirst || feedHeader { return false }
            if dough >= 0, !(k < count && lookAhead().flour[k]) { return true }
            return !(dough >= 0 && blockGrams < blockGramsAfter(dough))
        }
        /// 머리글 다음 첫 재료가 스타터가 아닌 르방 줄인가 — 앞 단계에서 넘겨받은 르방("1차 르방 50g", "50 g levain from the first build")
        func carriesLevain(_ index: Int) -> Bool {
            var k = index + 1
            while k < count {
                let t = segments[k].text
                if segments[k].line.isEmpty {
                    k += 1
                    continue
                }
                return isIngredientLine(at: k) && t.rxTest(#"(?i)르방|르뱅|levain|leaven"#)
                    && !t.rxTest(#"(?i)스타터|starter"#)
            }
            return false
        }
        func isDoughHeaderAt(_ index: Int) -> Bool {
            guard isPlainHeader(at: index), startsIngredients(index) else { return false }
            let line = segments[index].line
            return isMainDoughHeader(line) || (isGenericDoughHeader(line) && listsBelow(index))
        }
        /// 만드는 법 머리글이기도 한 재료 머리글("La recette :")은 바로 아래가 양만 적은 재료 줄일 때만 재료 머리글이다 — 양이 든 조리
        /// 문장("Dans un saladier, mélangez la farine et 325 g d'eau.")이 따르면 만드는 법이다
        func listsBelow(_ index: Int) -> Bool {
            if !isNotesHeader(segments[index].line) { return true }
            var k = index + 1
            while k < count, segments[k].line.isEmpty { k += 1 }
            return k < count && isBareRow(segments[k].text, anyName: true)
        }
        /// 묶음 사이의 빈 줄 바로 뒤인가 — 줄마다 빈 줄을 둔 글("30g olive oil / (빈 줄) / a few sprigs of rosemary / (빈 줄) / …")의
        /// 빈 줄은 묶음의 경계가 아니다: 빈 줄 앞의 두 줄이 붙어 있을 때만 본다
        func afterBreak(_ index: Int) -> Bool {
            index >= 3 && segments[index - 1].line.isEmpty && !segments[index - 2].line.isEmpty
                && !segments[index - 3].line.isEmpty
        }
        /// 그 줄만 건너뛰는 양 없는 줄 — 쓰임을 밝힌 재료("Rice flour for dusting")와 한 줄 메모("Tip: …")는 섹션 머리글이 아니다
        func isRemark(_ index: Int) -> Bool {
            let line = segments[index].line
            return noteLeadMatch(line) != nil || (isAsideUse(outsideParens(line)) && !isAsideHeader(line))
        }
        // 재료가 딸린 섹션 머리글 — 마지막 자리와, 그 가운데 마지막 반죽 머리글의 자리
        let sectionHeads = (0..<count).map { k in
            !segments[k].unlabelled && isPlainHeader(at: k) && !isRemark(k) && startsIngredients(k)
        }
        let lastSection = sectionHeads.lastIndex(of: true) ?? -1
        var lastDoughHeader = lastSection
        while lastDoughHeader >= 0, !isDoughHeaderAt(lastDoughHeader) { lastDoughHeader -= 1 }
        /// 머리글 아래 묶음(다음 섹션 머리글까지)이 본반죽에 아직 없는 밀가루·르방·이스트를 가져오는가 (withSalt면 소금도) — 그렇다면
        /// 그 줄은 반죽 밖 섹션의 머리글이 아니라 제목이나 목록 속의 한 줄이다. 뒤에 반죽 머리글이 따로 있으면 그쪽이 반죽이다
        /// ("Crumb topping / 50g flour … / Dough / 500g flour …")
        // 자리별로 "그 자리부터 다음 섹션 머리글 전까지 나오는 재료 줄의 종류"와 그 머리글의 자리 — 머리글 꼴의 줄마다 글 끝까지 다시
        // 훑지 않게 필요할 때 뒤에서부터 한 번만 채운다 (종류는 비트: 밀가루 1, 르방 2, 이스트 4, 소금 8)
        var blocks: (kinds: [Int], end: [Int])?
        func holdsDough(_ index: Int, _ withSalt: Bool) -> Bool {
            if blocks == nil {
                var kindsAt = [Int](repeating: 0, count: count)
                var endAt = [Int](repeating: count, count: count)
                var (kinds, end) = (0, count)
                for k in stride(from: count - 1, through: 0, by: -1) {
                    if sectionHeads[k] {
                        (kinds, end) = (0, k)
                    } else if isIngredientLine(at: k) {
                        switch ingredientKind(segments[k].text) {
                        case .flour?: kinds |= 1
                        case .levain?: kinds |= 2
                        case .yeast?: kinds |= 4
                        case .salt?: kinds |= 8
                        default: break
                        }
                    }
                    kindsAt[k] = kinds
                    endAt[k] = end
                }
                blocks = (kindsAt, endAt)
            }
            let kinds = index + 1 < count ? blocks!.kinds[index + 1] : 0
            let unleavened = levainGrams == 0 && buildTotal == 0
            let found =
                (kinds & 1 != 0 && flours.isEmpty)
                || (kinds & 2 != 0 && unleavened)
                || (kinds & 4 != 0 && unleavened && yeast.grams == 0)
                || (kinds & 8 != 0 && withSalt && salt == 0)
            return found && lastDoughHeader < (index + 1 < count ? blocks!.end[index + 1] : count)
        }
        let firstContent = segments.firstIndex { !$0.line.isEmpty } ?? -1
        /// 반죽 밖 머리글 꼴의 줄이 섹션을 여는가 — 글의 첫 줄은 뒤에 다른 섹션이 있을 때만 머리글이고(아니면 그 글의 제목이다:
        /// "Lemon glaze / 100g icing sugar …"), 그 아래 묶음이 반죽의 밀가루·르방·소금이면 재료 목록 속의 한 줄이다
        /// ("… / Egg wash / Salt 10g / Starter 100g" — 소금은 바로 앞이 재료 줄일 때만 본다: "2 tsp salt / (빈 줄) / Topping /
        /// 5g flaky salt"의 소금은 토핑이다)
        func opensAside(_ index: Int) -> Bool {
            (index != firstContent || lastSection > index)
                && !holdsDough(
                    index,
                    followsIngredient(index)
                        || (hasBrine(segments[index].text) && !saltElsewhere(segments[index].lineIndex, before: true)))
        }
        /// 재료 꼴의 반죽 밖 낱말("시럽", "Egg wash") 아래 묶음이 제 물·우유·달걀을 따로 가졌는가 — 반죽에 이미 액체가 있는데 그 아래
        /// 묶음(다음 빈 줄까지)에 적은 양의 액체가 또 나오고 반죽에 아직 없는 밀가루·르방·이스트·소금은 없으면, 그 줄은 목록 속의 한 줄이
        /// 아니라 그 묶음의 머리글이다 ("… / 우유 300g / 소금 10g / 이스트 5g / 시럽 / 설탕 50g / 물 50g")
        func ownsLiquid(_ index: Int) -> Bool {
            if !(water > 0 || !liquids.isEmpty || liquidMeasured) || holdsDough(index, true) { return false }
            // 덧바르는 것의 액체는 적다 — 밀가루의 4분의 1을 넘으면 반죽의 액체다 ("… / egg wash / 250g milk / 60g butter")
            var (own, grams) = (false, 0.0)
            var k = index + 1
            while k < count, !segments[k].line.isEmpty, !sectionHeads[k] {
                let kind = isIngredientLine(at: k) || isMeasureLine(at: k) ? ingredientKind(segments[k].text) : nil
                if kind == .water || kind == .milk || kind == .egg {
                    own = true
                    grams += pickGrams(segments[k].text) ?? 0
                }
                k += 1
            }
            return own && grams <= flours.reduce(0) { $0 + $1.grams } / 4
        }
        /// 바로 윗줄(같은 줄의 앞 조각은 건너 본다)이 르방 머리글인가 — 빈 줄을 건너지는 않는다
        func underLevain(_ index: Int) -> Bool {
            var k = index - 1
            while k >= 0, segments[k].lineIndex == segments[index].lineIndex { k -= 1 }
            if k < 0 || segments[k].line.isEmpty { return false }
            // 르방 재료 줄 아래의 수분율은 반죽의 것이다 — 이 수분율은 물을 적지 않은 글에서만 쓰이고, 그런 글에서는 물의 양을 알 길이
            // 이것뿐이다 ("Flour 1000g / Starter 200g / Hydration 58% / Salt 20g")
            var j = k
            while j >= 0, segments[j].lineIndex == segments[k].lineIndex {
                if isPlainHeader(at: j), matchesLevain(segments[j].text) { return true }
                j -= 1
            }
            return false
        }
        /// 반죽 머리글 바로 아래의 줄인가 — 그 아래의 양 없는 르방 줄은 그 반죽에 넣는 르방이다 ("Final dough / Levain / 800g flour / …")
        func underDough(_ index: Int) -> Bool {
            index > 0 && isPlainHeader(at: index - 1) && namesDough(segments[index - 1].line)
        }
        // 자리별로 "그 자리부터 뒤에 밀가루 줄이 있는가"와 "그 자리부터 뒤의 다른 재료(물·소금·르방·이스트가 아닌 것) 가운데 가장 무거운
        // 양", 그리고 첫 밀가루 줄의 자리 — 필요할 때 한 번만 훑는다
        var rest: (flour: [Bool], other: [Double], first: Int)?
        func doughRows() -> (flour: [Bool], other: [Double], first: Int) {
            if let rest { return rest }
            var flourAt = [Bool](repeating: false, count: count)
            var otherAt = [Double](repeating: 0, count: count)
            var first = count
            var flour = false
            var other = 0.0
            for k in stride(from: count - 1, through: 0, by: -1) {
                if isIngredientLine(at: k) {
                    let kind = ingredientKind(segments[k].text)
                    if kind == .flour {
                        flour = true
                        first = k
                    } else if kind == nil || kind == .milk || kind == .egg {
                        other = max(other, pickGrams(segments[k].text) ?? 0)
                    }
                }
                flourAt[k] = flour
                otherAt[k] = other
            }
            rest = (flourAt, otherAt, first)
            return (flourAt, otherAt, first)
        }
        // 한 줄에 하나씩 적은 재료 목록의 양을 한 줄에 다시 늘어놓은 줄 — 양이 적힌 조각이 모두 밀가루·물·소금·르방이고 저마다 목록의 그
        // 재료 양(또는 그 합)과 같으면 목록을 말로 옮긴 것이다 ("This recipe uses 500g of flour and 350g of water, so …" + 목록)
        var restatedLines = Set<Int>()
        var perLineOrder: [Int] = []
        var perLine: [Int: [Int]] = [:]
        for (k, g) in segments.enumerated() {
            if perLine[g.lineIndex] == nil {
                perLineOrder.append(g.lineIndex)
                perLine[g.lineIndex] = [k]
            } else {
                perLine[g.lineIndex]!.append(k)
            }
        }
        if perLine.values.contains(where: { $0.count >= 2 }) {
            var rows: [CoreKind: [Double]] = [:]
            for lineIndex in perLineOrder {
                let group = perLine[lineIndex]!
                guard group.count == 1 else { continue }
                let k = group[0]
                let g = segments[k]
                guard g.row == nil, !g.sentence, !g.scheduled, isIngredientLine(at: k), let kind = coreKind(g.text) else {
                    continue
                }
                rows[kind, default: []].append(pickGrams(g.text) ?? .nan)
            }
            if !rows.isEmpty {
                for lineIndex in perLineOrder {
                    let group = perLine[lineIndex]!
                    let items = group.filter { segments[$0].row == nil && (pickGrams(segments[$0].text) ?? 0) > 0 }
                    if items.count < 2 || group.contains(where: { segments[$0].inlineBuild != nil }) { continue }
                    let echoes = items.allSatisfy { k in
                        let text = segments[k].text
                        let kind = coreKind(text)
                        let grams = pickGrams(text) ?? .nan
                        func equal(_ a: Double) -> Bool { abs(a - grams) < 1e-6 }
                        guard kind != nil, let known = rows[kind ?? .flour] else { return false }
                        return known.contains(where: equal) || equal(known.reduce(0, +))
                    }
                    if echoes { restatedLines.insert(lineIndex) }
                }
            }
        }
        /// 빌드 머리글이 연 섹션이 머리글 없이 끝나는 자리 (없으면 Int.max — 웹의 Infinity) — 빌드 머리글이 아니면 nil.
        /// - 일정의 한 줄인 머리글("21:00 르방 빌드", "Step 1: Build the levain")로 연 빌드는 다음 일정 줄("07:00 오토리즈 — 강력분
        ///   400g, …")에서 끝난다. 바로 다음이 그런 줄이면("오전 8시 르방 밥주기" 다음 "오후 1시 밀가루 600g …") 재료가 딸리지 않은 줄이다
        /// - 르방 빌드에는 소금이 없다. 다음 섹션 머리글 전에 소금 줄이 나올 때: 그 앞에 묶음 사이의 빈 줄이 있으면 거기서 빌드가
        ///   끝나고("Levain build / … / (빈 줄) / 1000g flour / … / 20g salt"), 같은 묶음이면 머리글이 아니라 제목이거나("르방 바게트 /
        ///   T65 500g / … / 소금 10g") 일정의 한 줄이거나("1. 르방 먹이주기 / 2. 밀가루 500g, 물 350g 섞기 / 3. 르방 100g, 소금 10g 넣기")
        ///   그 반죽에 넣는 르방이다 ("Final mix / Levain / 800g flour / 600g water / 20g salt")
        /// - 빌드 낱말이 없는 르방 머리글(bare — "Levain", "Poolish", 제목일 수도 있다: "Pain au levain")은 증거가 더 있어야 한다.
        ///   빌드는 그 글의 하나뿐인 밀가루를 품지 않는다: 그 묶음 밖에 밀가루가 없으면 제목 아래의 본반죽이다 ("Levain country loaf /
        ///   1000g flour / 750g water / 200g levain / (빈 줄) / Final mix / 20g salt / 50g water" — 뒤 섹션에 묶음의 밀가루만큼 무거운
        ///   모르는 재료가 있으면 이름을 못 알아본 밀가루로 본다). 반죽 머리글이 없는 글(open)에서는
        ///   밀가루와 물이 든 르방·밀가루·물·이스트뿐인 묶음 뒤에, 빈 줄을 두고 제 밀가루와 소금이 든 묶음이 올 때만 빌드다
        ///   ("Levain / 20g starter / 100g flour / 100g water / (빈 줄) / 900g flour / 650g water / 20g salt")
        /// 빌드 머리글과 재료 사이에 낀 이끄는 문장의 자리 (없으면 -1) — 머리글 바로 아래의, 수가 없고 쌍점으로 끝나거나 서술문·조리
        /// 문장인 한 줄이고 그 바로 아래가 재료 줄이다 ("Step 1: Build your levain / Before bed, mix together in a clean jar: / - 20g
        /// of your starter …", "STEP 1. 르방 만들기 / 전날 밤에 아래 재료를 섞어 둡니다. / 스타터 20g …"). 머리글 꼴의 줄은 아니다
        var leadIns: [Int: Int] = [:]
        func leadIn(_ index: Int) -> Int {
            if let at = leadIns[index] { return at }
            var at = -1
            var k = index + 1
            while k < count, segments[k].line.isEmpty { k += 1 }
            if k + 1 < count {
                let seg = segments[k]
                let next = segments[k + 1]
                if seg.row == nil, seg.lineIndex != segments[index].lineIndex, next.lineIndex != seg.lineIndex {
                    let t = seg.line
                    let sentence = endsWithMark(t, [":", "："]) || seg.prose || hasMethodVerb(t)
                    let heading =
                        isMainDoughHeader(t) || isGenericDoughHeader(t) || isAsideHeader(t) || isComponentHeader(t)
                        || isMethodHeader(t) || isLevainBuildHeader(t) || isBareLevainHeader(t)
                    if sentence, !heading, numberTokens(in: t).isEmpty, isIngredientLine(at: k + 1) { at = k }
                }
            }
            leadIns[index] = at
            return at
        }
        func buildEnd(_ index: Int, _ bare: Bool, _ open: Bool, _ strict: Bool = false) -> Int? {
            let header = segments[index]
            var fed = false
            var broke = -1
            // 머리글과 재료 사이의 이끄는 문장 한 줄은 건너 본다 (leadIn)
            let lead = leadIn(index)
            // 빌드 낱말 머리글 아래, 재료가 나오기 전의 머리글("르방 만들기 / 재료 / …")을 건넜는가 — 0: 아니다, 1: 붙어 있다, 2: 빈 줄 뒤다
            var through = 0
            // 문장 속에 무게를 적은 르방·밀가루·물이 있었는가 ("르방 만들기 / 스타터 20g에 밀가루 50g, 물 50g을 섞어 둡니다")
            var told = false
            // 다음 머리글까지의 재료가 모두 르방·밀가루·물·이스트인가와 그 종류 (빈 줄을 건너서도 센다)
            var plain = true
            var fedFlour = false
            var fedWater = false
            // 빈 줄 전의 묶음에 든 재료 종류 — 르방·밀가루·물·이스트뿐인가(pure)와 밀가루·물이 있는가 — 와 묶음의 밀가루 양
            var pure = true
            var seenFlour = false
            var seenWater = false
            var blockFlour = 0.0
            var k = index + 1
            while k < count {
                let seg = segments[k]
                if seg.line.isEmpty || k == lead {
                    k += 1
                    continue
                }
                // 다음 섹션 머리글이나 다음 빌드 머리글부터는 그 머리글이 가린다. 빌드 낱말 머리글 아래, 재료가 나오기 전의 머리글("르방 만들기 /
                // 재료 / 스타터 20g …", "르방 만들기 / 전전날 밤 / 스타터 10g …")은 그 빌드에 딸린 머리글이라(본 루프도 그렇게 읽는다) 그 아래
                // 묶음까지 본다 — 본반죽·반죽 밖 구성요소의 머리글은 아니다
                if sectionHeads[k] || (isPlainHeader(at: k) && isLevainBuildHeader(seg.text)) {
                    if bare || strict || fed || through > 0 || !sectionHeads[k] || isLevainBuildHeader(seg.text)
                        || isMainDoughHeader(seg.text) || isAsideHeader(seg.line)
                    {
                        break
                    }
                    through = segments[k - 1].line.isEmpty ? 2 : 1
                    k += 1
                    continue
                }
                if header.scheduled, seg.scheduled, seg.lineIndex != header.lineIndex { return fed ? k : nil }
                if fed, broke < 0, afterBreak(k) { broke = k }
                if restatedLines.contains(seg.lineIndex) {
                    k += 1
                    continue
                }
                // 빌드의 재료 — 양이 적힌 재료 줄과, 컵·스푼으로 적은 르방·밀가루·물 ("1 tbsp starter"; 소금도 본다). 낱개·분량만 적은 줄
                // ("8 bagels", "2개 분량", "계란 2개")은 빌드의 재료가 아니다
                let row = isIngredientLine(at: k)
                if !row, !isMeasureLine(at: k) {
                    if !told, hasWrittenMass(seg.text) {
                        let kind = coreKind(seg.text)
                        told = kind == .levain || kind == .flour || kind == .water
                    }
                    k += 1
                    continue
                }
                let kind = ingredientKind(seg.text)
                if !row, kind != .levain, kind != .flour, kind != .water, kind != .salt {
                    k += 1
                    continue
                }
                if kind == .salt {
                    if broke < 0 { return nil }
                    // 글의 첫 줄에 놓인 빌드 낱말 머리글도 반죽 머리글이 없는 글에서는 제목일 수 있다 ("르방 캉파뉴 만들기 / 강력분 500g / 물
                    // 350g / (빈 줄) / 르방 100g / 소금 10g") — 같은 증거가 있어야 빌드다
                    let titled = !bare && index == firstContent && lastDoughHeader < 0
                    return !(open || titled) || (pure && seenFlour && seenWater && doughRows().flour[broke]) ? broke : nil
                }
                let plainKind = kind == .levain || kind == .flour || kind == .water || kind == .yeast
                if broke < 0 {
                    if kind == .flour { seenFlour = true }
                    if kind == .water { seenWater = true }
                    pure = pure && plainKind
                }
                if kind == .flour { blockFlour += pickGrams(seg.text) ?? 0 }
                if kind == .flour { fedFlour = true }
                if kind == .water { fedWater = true }
                plain = plain && plainKind
                fed = true
                k += 1
            }
            if open { return nil }
            // 재료가 하나도 딸리지 않은 머리글은 빌드를 열지 않는다 — 제목이거나("Levain Bagels / 8 bagels / (빈 줄) / Dough / …") 지나가는
            // 말이다 ("J1 : rafraîchir le levain / J2 : pétrir / …")
            if !fed, !told { return nil }
            // 문장 꼴의 빌드 낱말 줄("Refresh your starter first.")은 그 아래 첫 묶음이 밀가루와 물이 든 르방·밀가루·물·이스트뿐일 때만
            // 빌드다. 빈 줄 뒤의 머리글을 건넌 줄("Rafraîchir le levain la veille / (빈 줄) / Ingrédients / …")은 다음 머리글까지의 재료가
            // 그렇거나, 그 재료 뒤에 반죽 머리글이 따로 올 때만이다 ("스펀지 만들기 / (빈 줄) / 재료 / 강력분 … 우유 … / (빈 줄) / 본반죽 / …")
            // (르방·밀가루·물 말고 다른 재료가 든 묶음은 그 뒤에 반죽 머리글이나, 반죽을 가리키며 재료 목록을 여는 머리글("Step 2: Mix the
            // dough.")이 따로 있어야 한다 — "Build the levain! / 15g starter / 45g flour / 45g water / 8g honey / (빈 줄) / Final dough / …")
            if strict,
                !(seenFlour
                    && (pure
                        ? seenWater
                        : lastDoughHeader >= k
                            || (k < count && sectionHeads[k] && startsIngredients(k) && isPrepHeader(segments[k].text))))
            {
                return nil
            }
            if through == 2, !(plain && fedFlour && fedWater), !(k < count && isDoughHeaderAt(k)) { return nil }
            // 묶음에 알아본 밀가루가 없으면 따질 것이 없다
            if !bare || k >= count || blockFlour == 0 { return Int.max }
            let rows = doughRows()
            return rows.first < index || rows.flour[k] || rows.other[k] >= blockFlour ? Int.max : nil
        }
        /// 바로 옆(d: −1 앞, +1 뒤)의 글이 있는 줄의 자리, 묶음의 끝이면 −1 — 줄마다 빈 줄을 둔 목록의 빈 줄 하나는 건너 본다
        func beside(_ index: Int, _ d: Int) -> Int {
            func blank(_ k: Int) -> Bool { k < 0 || k >= count || segments[k].line.isEmpty }
            let k = index + d
            if !blank(k) { return k }
            return k >= 0 && k < count && !blank(k + d) && blank(k + 2 * d) ? k + d : -1
        }
        /// 이름 뒤에 양 하나와 서술어·메모가 붙은 줄인가 — 이름은 세 낱말까지, 조리 동사 없이 ("통밀 50g 넣었어요", "Rye flour 50g - dark rye works too!")
        var remarkedMemo = [Bool?](repeating: nil, count: count)
        func remarked(_ k: Int) -> Bool {
            if let known = remarkedMemo[k] { return known }
            let seg = segments[k]
            let value: Bool = {
                if seg.row != nil || seg.scheduled || perLine[seg.lineIndex]!.count != 1 { return false }
                let lead = stripLeadingSymbols(outsideParens(seg.text))
                if numberTokens(in: lead).filter({ $0.kind == .mass || $0.kind == .bare }).count != 1
                    || isBareRow(lead, anyName: true)
                {
                    return false
                }
                let name = lead.utf16Slice(0, max(0, lead.rxFirst(nameAmount)?.index ?? -1))
                let words = letterWords(name)
                return words >= 1 && words <= 3 && !hasMethodVerb(name)
            }()
            remarkedMemo[k] = value
            return value
        }
        // 그런 줄이 이어진 곳을 건너 처음 만나는 줄의 자리(묶음의 끝이면 −1) — 건넌 줄들도 답이 같으므로 함께 기억한다
        var pastBack: [Int: Int] = [:]
        var pastAhead: [Int: Int] = [:]
        func past(_ index: Int, _ d: Int) -> Int {
            var walked: [Int] = []
            var k = index
            var end: Int?
            while end == nil {
                walked.append(k)
                k = beside(k, d)
                end = k >= 0 && remarked(k) ? (d < 0 ? pastBack[k] : pastAhead[k]) : k
            }
            for w in walked {
                if d < 0 { pastBack[w] = end } else { pastAhead[w] = end }
            }
            return end!
        }
        // 그 자리부터 묶음 끝까지의 줄에 이름이 나오는 밀가루·물·소금·르방 — 뒤에서부터 한 번만 채운다
        var kindsAfter: [Int: Set<CoreKind>] = [:]
        func kindsFrom(_ index: Int) -> Set<CoreKind> {
            var walked: [Int] = []
            var k = index
            while k >= 0, kindsAfter[k] == nil {
                walked.append(k)
                k = beside(k, 1)
            }
            var kinds = k >= 0 ? kindsAfter[k]! : Set<CoreKind>()
            for w in walked.reversed() {
                if let kind = coreKind(segments[w].text) { kinds.insert(kind) }
                kindsAfter[w] = kinds
            }
            return kinds
        }
        /// 서술어·느낌표가 붙었어도 재료 목록의 한 줄인가 ("T80 100g 섞어 사용", "통밀 50g 넣었어요", "Cool water 250g", "100g whole
        /// wheat flour - freshly milled is best!") — 그 줄에 양이 하나뿐이고 양만 적은 재료 줄 둘 사이에 끼어 있다. 사이에 같은 꼴의 줄
        /// (remarked)이 더 끼어 있어도 되는데, 그때는 목록에 이미 적힌 양(known)이나 그 합을 되풀이하지 않아야 한다 ("통밀 100g 넣었어요 /
        /// 호밀 50g도 넣었어요"). 양만 적은 줄 뒤의 목록 끝 줄(그 사이의 같은 꼴 줄이 목록에 아직 없는 밀가루·물·소금·르방을 적었으면 그 줄들
        /// 앞의 줄)도 그렇다 — 문장의 꼴이 아니고(단위에 조사가 붙은 "르방 100g을 물에 풀어", 조리 동사 뒤에 양이 묻힌 "Mix leaven into
        /// 300g of the water") 되풀이가 아닐 때다. 단위 없는 끝 줄은 목록이 단위 없이 적혔거나("이스트 3 / 버터 30 넣었어요") 양 뒤가
        /// 느낌표·물음표뿐일 때만이고("Walnuts 80!"), 그런 줄은 목록의 첫 줄이어도 된다 ("버터 50! / 강력분 500 / …")
        func isRemarkRow(_ index: Int, _ grams: Double, _ known: [Double]) -> Bool {
            let seg = segments[index]
            let lead = stripLeadingSymbols(outsideParens(seg.text))
            let amounts = numberTokens(in: lead).filter { $0.kind == .mass || $0.kind == .bare }
            if amounts.count != 1 { return false }
            // 양만 적은 재료 줄 ("소금 10g 넣기"는 단계다)
            func row(_ k: Int) -> Bool {
                guard k >= 0, k < count else { return false }
                let other = segments[k]
                return other.lineIndex != seg.lineIndex && !other.sentence && !other.scheduled
                    && isIngredientLine(at: k) && isBareRow(other.text, anyName: true)
            }
            let (before, after) = (beside(index, -1), beside(index, 1))
            // 섹션 머리글 바로 아래의 줄도 뒤가 재료 줄이면 그 섹션의 첫 재료다 ("Dough / 1. 300g flour / 2. 100g water")
            if before >= 0, sectionHeads[before], row(after) { return true }
            // 양 뒤가 느낌표·물음표뿐인가
            let decorated =
                lead.rxTest(#"[!?][ \t!?]*$"#)
                && isBareRow(lead.rxReplacingOccurrences(of: #"(?<![ \t!?])[ \t!?]+$"#, with: ""), anyName: true)
            let (first, last) = (past(index, -1), past(index, 1))
            // 목록의 첫 줄 — 단위 없이 적은 목록에서만 ("Stage 2 ! / Bread flour 40g"의 첫 줄은 머리글이다)
            if !row(first) {
                return before < 0 && decorated && row(last)
                    && !numberTokens(in: segments[last].text).contains(where: { $0.kind == .mass })
            }
            func equal(_ a: Double) -> Bool { abs(a - grams) < 1e-6 }
            let repeats = known.contains(where: equal) || (known.count > 1 && equal(known.reduce(0, +)))
            // 단위 없는 줄은 곁의 줄이 아는 재료의 줄이어야 한다 ("오토리즈 30 / 르방 넣고 5"의 수는 양이 아니다)
            let unitless = amounts[0].kind != .mass
            func named(_ k: Int) -> Bool { isBareRow(segments[k].text) }
            if row(last) {
                return (!unitless || named(first) || named(last)) && ((first == before && last == after) || !repeats)
            }
            if last >= 0 || (unitless && !named(first)) { return false }
            // 목록의 끝 — 뒤에 같은 꼴의 줄이 이어졌으면 그 줄들이 목록에 아직 없는 재료를 적었어야 한다 (아니면 목록 뒤의 단계들이다)
            if after >= 0 {
                let listed = section == .levainBuild ? listedBuild : listedMain
                let own = coreKind(seg.text)
                if !kindsFrom(after).contains(where: { $0 != own && listed[listedKind($0)] == nil }) { return false }
            }
            // 단위 없는 끝 줄 — 조리 동사로 시작한 줄("Add levain 100")은 단계다
            if unitless,
                (!decorated && numberTokens(in: segments[first].text).contains(where: { $0.kind == .mass }))
                    || startsWithMethodVerb(stripLeadingSymbols(cleanTitle(rawLines[seg.lineIndex])))
            {
                return false
            }
            if lead.rxTest(particleMass)
                || quick(startsWithLatin(lead), false, { lead.rxTest(reserveLead) })
                || lead.utf16Slice(0, max(0, firstDigit(lead))).rxTest(basisLead)
                || (startsWithMethodVerb(lead)
                    && (quick(startsWithLatin(lead), false) { lead.rxTest(addLead) } || amountShape(lead).after))
            {
                return false
            }
            return !repeats
        }
        // 줄마다 한 번만 보는 것 — 그 줄의 조각들에 양과 함께 이름이 나오는 밀가루·물·소금·르방
        var kindsOnLine: [Int: [CoreKind]] = [:]
        func lineKinds(_ lineIndex: Int) -> [CoreKind] {
            if let kinds = kindsOnLine[lineIndex] { return kinds }
            var kinds: [CoreKind] = []
            for k in perLine[lineIndex]! {
                let g = segments[k]
                let kind = g.row != nil || (pickGrams(g.text) ?? 0) <= 0 ? nil : coreKind(g.text)
                if let kind, !kinds.contains(kind) { kinds.append(kind) }
            }
            kindsOnLine[lineIndex] = kinds
            return kinds
        }
        /// 그 줄에 밀가루의 그램이 적혀 있는가
        func weighsFlour(_ lineIndex: Int) -> Bool { lineKinds(lineIndex).contains(.flour) }
        // 물을 그램으로 적은 글에서 리터로 적은 물은 반죽의 물이 아닐 수 있다 — 데치는 물·스팀·손에 묻힐 물이다 ("300 g d'eau … / 1 l d'eau +
        // 30 g de bicarbonate", "물 280g … / 물 2L (데치기용)"). 그램으로 적은 물과 더하면 그 글의 밀가루보다 많아질 때만 그렇다 — 르방·탕종의
        // 물만 그램으로 적고 반죽의 물을 리터로 적은 글("Levain: 100g flour, 100g water … / Dough: 1.5kg flour, 1 litre water")은 반죽의
        // 물이다. 밀가루·소금·르방이 함께 적힌 줄은 옮기지 않는다. 그 줄은 함께 적힌 재료까지 통째로 노트로 옮긴다
        var bathLines = Set<Int>()
        if quick(hasDigit(text), false, { text.rxTest(litreHint) }) {
            var litres: [(Segment, Double)] = []
            var (grams, flour) = (0.0, 0.0)
            for g in segments {
                let kind = g.row != nil ? nil : coreKind(g.text)
                if kind == .flour { flour += pickGrams(g.text) ?? 0 }
                if kind != .water { continue }
                let tokens = numberTokens(in: g.text)
                let litre =
                    quick(hasDigit(g.text), false, { g.text.rxTest(litreHint) }) ? tokens.first(where: { $0.litre }) : nil
                if let litre { litres.append((g, litre.kind == .mass ? litre.value : litre.value * 1000)) }
                grams += tokens.filter { $0.kind == .mass && !$0.litre }.reduce(0) { $0 + $1.value }
            }
            for (g, amount) in grams > 0 ? litres : [] {
                if grams + amount > flour,
                    !lineKinds(g.lineIndex).contains(where: { $0 == .flour || $0 == .salt || $0 == .levain })
                {
                    bathLines.insert(g.lineIndex)
                }
            }
        }
        // 밀가루와 물을 모두 르방용이라고 괄호로 밝힌 글("Flour (dough) 900g / Flour (levain) 100g / Water (levain) 100g / Starter 20g")에서는
        // 그 줄들이 르방의 것이다 — 밀가루 하나에만 붙은 꼬리표("T65 (르방용) 900g")는 밀가루 이름일 수 있다
        var taggedFlour = false
        var taggedWater = false
        for g in segments where g.row == nil {
            switch levainTagged(g.text) {
            case .flour?: taggedFlour = true
            case .water?: taggedWater = true
            default: break
            }
        }
        let builtInline = taggedFlour && taggedWater
        // 줄마다 한 번만 보는 것 — 스팀을 가리키는 낱말로 시작하는 줄인가, 양뿐인 줄인가, 바로 윗줄이 양 없는 짧은 재료 이름 줄인가
        var steamLines: [Int: Bool] = [:]
        func startsWithSteam(_ lineIndex: Int) -> Bool {
            if let steam = steamLines[lineIndex] { return steam }
            let steam = stripLeadingSymbols(cleanTitle(rawLines[lineIndex])).rxTest(steamLead)
            steamLines[lineIndex] = steam
            return steam
        }
        var amountLines: [Int: Bool] = [:]
        func amountOnly(_ lineIndex: Int) -> Bool {
            if let bare = amountLines[lineIndex] { return bare }
            // 낱개를 세는 달걀 낱말("1 egg (50g)")은 단위이면서 이름이고, 앱 배합표 행의 꼴("00  500.0 g  (100.0%)")은 이름이 수뿐이어도 재료 행이다
            let raw = rawLines[lineIndex]
            // 첫 수보다 앞에 글자가 있으면 그 글자는 남는다 — 수와 단위를 걷는 정규식은 수에서 시작한다 (줄마다 큰 정규식을 돌리지 않게)
            let lettered = hasLetter(raw.utf16Slice(0, max(0, firstDigit(raw))))
            let bare = quick(!lettered, false) {
                let counted = hasEggCount(raw) ? raw.rxReplacing(eggCount) { $0.group(1) ?? "" } : raw
                let named = hasDigit(counted) ? counted.rxReplacingOccurrences(of: nameAmount, with: "") : counted
                return !hasLetter(named) && !raw.rxTest(ficheRowPattern)
            }
            amountLines[lineIndex] = bare
            return bare
        }
        var namedLines: [Int: Bool] = [:]
        func underName(_ lineIndex: Int) -> Bool {
            if let named = namedLines[lineIndex] { return named }
            let above = lineIndex > 0 ? rawLines[lineIndex - 1] : ""
            let named =
                ingredientKind(above) != nil && numberTokens(in: above).isEmpty && letterWords(above) <= 2
                && isAmountOnly(rawLines[lineIndex])
            namedLines[lineIndex] = named
            return named
        }
        /// 양만 적은 재료 줄인가 (조리 문장·일정의 줄은 아니다)
        func listRow(_ k: Int) -> Bool {
            let g = segments[k]
            return !g.sentence && !g.scheduled && isIngredientLine(at: k) && isBareRow(g.text)
        }
        /// 문장으로 쓴 재료 목록의 첫 자리 (없으면 -1) — 양만 적은 재료 줄이 글에 하나도 없을 때, 양이 적힌 조각이 모두 문장으로 쓴 재료
        /// 줄(isSentenceRow)이고 그런 줄이 셋 이상인 첫 묶음이다 ("강력분 300g 넣어주세요 / 우유 200g 넣어주세요 / …", "우유 200g을 데워요 /
        /// 설탕 30g을 넣어요 / …"). 그 뒤의 같은 꼴 묶음은 목록을 따라가는 단계다. 한 번만 센다
        var sentenceList: Int?
        func sentenceListStart() -> Int {
            if let sentenceList { return sentenceList }
            var found = -1
            defer { sentenceList = found }
            if (0..<count).contains(where: listRow) { return found }
            var (from, rows, rowsOnly) = (0, 0, true)
            // 글 전체에 무게가 적힌 조각이 그런 줄뿐이면 줄 수가 적어도 그 첫 묶음이 목록이다 ("우유 200g을 데워요 / 버터 30g을 녹여요")
            var (first, all) = (-1, true)
            for k in 0...count {
                if k == count || segments[k].line.isEmpty {
                    if rowsOnly, rows >= 3 {
                        found = from
                        return found
                    }
                    if rowsOnly, rows >= 1, first < 0 { first = from }
                    (from, rows, rowsOnly) = (k + 1, 0, true)
                } else if hasWrittenMass(segments[k].text), hasAmount(numberTokens(in: segments[k].text)) {
                    // 단위 없는 수만 적힌 줄("꿀 20, 달게 먹고 싶으면!")은 목록인지를 가리지 않는다
                    let g = segments[k]
                    if g.prose, !g.scheduled, isSentenceRow(g.text) {
                        rows += 1
                    } else {
                        rowsOnly = false
                        all = false
                    }
                }
            }
            found = all ? first : -1
            return found
        }
        /// 그 줄이 든 묶음(빈 줄 사이)이 재료 목록인가 — 양만 적은 재료 줄이 있거나 문장으로 쓴 재료 목록이다. 묶음의 첫 자리마다 한 번만
        /// 센다
        var listBlocks: [Int: Bool] = [:]
        var blockStarts: [Int]?
        func inListBlock(_ index: Int) -> Bool {
            if blockStarts == nil {
                var starts: [Int] = []
                starts.reserveCapacity(count)
                var from = 0
                for k in 0..<count {
                    starts.append(from)
                    if segments[k].line.isEmpty { from = k + 1 }
                }
                blockStarts = starts
            }
            let start = blockStarts![index]
            if let listed = listBlocks[start] { return listed }
            var listed = false
            var k = start
            while k < count, !segments[k].line.isEmpty, !listed {
                listed = listRow(k)
                k += 1
            }
            listed = listed || start == sentenceListStart()
            listBlocks[start] = listed
            return listed
        }
        // 르방이 아닌 줄에서 %가 양보다 앞에 두 번 이상 나오면 그 글의 % 는 베이커스 % 열이다
        var pctFirstCount = 0
        for g in segments where g.row == nil {
            // % 토큰이 있을 수 있는 줄만 본다
            guard hasScalar(g.text, "%") || contains(g.text, pctWordKeywords) else { continue }
            if matchesLevain(g.text) { continue }
            let tokens = numberTokens(in: g.text)
            guard let qty = tokens.firstIndex(where: { $0.kind == .mass || $0.kind == .bare }), qty > 0 else { continue }
            if tokens[..<qty].contains(where: { $0.kind == .percent }) { pctFirstCount += 1 }
        }
        let pctColumnFirst = pctFirstCount >= 2
        // 반죽 머리글이 하나라도 있는가 — 르방 낱말뿐인 머리글("Levain")을 빌드 섹션으로 읽을 조건
        let doughHeaderExists = lastDoughHeader >= 0
        /// 만드는 법 머리글의 꼴인가 — 공정 낱말의 머리글이고 일정의 줄이 아니다. 바로 뒤가 재료인 준비 단계·반죽 머리글("탕종 만들기",
        /// "반죽 만들기")은 만드는 법이 아니라 섹션 머리글이다
        func methodHeaderAt(_ index: Int) -> Bool {
            let line = segments[index].line
            return !segments[index].timed && isMethodHeader(line)
                && !((isPrepHeader(line) || isGenericDoughHeader(line)) && startsIngredients(index) && listsBelow(index))
        }
        /// 본반죽 섹션의 만드는 법 머리글인가 — 재료를 둘 이상 읽은 뒤의 공정 머리글이다 (%만 적은 재료 줄도 읽은 재료다: "Flour 500g /
        /// Water 70% / Salt 2% / (빈 줄) / Method"). 그 전의 공정 낱말 줄은 제목일 수 있다
        func continuesList(_ text: String) -> Bool {
            if let kind = coreKind(text) { return listedMain[listedKind(kind)] == nil }
            return letterWords(ingredientName(from: outsideParens(text))) <= 3
        }
        func startsMethod(_ index: Int) -> Bool {
            matched + rated.count >= 2 && methodHeaderAt(index)
                // 양만 적은 재료 줄 둘 사이에 붙어 있는 줄("물 350g / 만드는 법은 아래에 / 소금 10g")은 머리글이 아니다
                // (앞뒤 줄이 단위를 쓰는 꼴도 같아야 한다 — 단위를 쓴 목록 뒤의 "1 Mix flour and water"는 번호 붙은 단계다)
                // 아래 줄은 목록을 잇는 줄이어야 한다 — 밀가루·물·소금·르방이면 목록에 아직 없는 것이고, 다른 재료면 이름이 세 낱말까지다.
                // 이미 적힌 재료를 다시 말하거나 말이 긴 줄("Method / 100g starter dissolved in the water", "Notes / 20g honey makes it
                // softer")은 만드는 법·메모의 첫 줄이다
                && !(followsIngredient(index) && index + 1 < count && isIngredientLine(at: index + 1)
                    && isBareRow(segments[index + 1].text, anyName: true)
                    && hasWrittenMass(segments[index + 1].text) == hasWrittenMass(segments[index - 1].text)
                    && continuesList(segments[index + 1].text))
        }
        /// 만드는 법 머리글 다음의 섹션 — 거기서 멈춘다. 섹션 사이의 메모 묶음은 멈추지 않고 다음 섹션 머리글까지 노트로 옮긴다: 뒤에 반죽
        /// 머리글이 있는 Notes 머리글("Levain … / Notes / … / Dough …")과, 재료를 둘 이상 읽기 전에 반죽 밖 섹션에서 만난 만드는 법
        /// ("Topping / … / Method / … / Dough / …" — 반죽이 아직 뒤에 있을 수 있다)
        func methodSection(_ index: Int) -> Section {
            let segment = segments[index]
            if matched + rated.count < 2 || (isNotesHeader(segment.line) && lastDoughHeader > index) {
                asideNoted = true
                asideIsNotes = true
                asideLines.insert(segment.lineIndex)
                notedLines.insert(segment.lineIndex)
                return .aside
            }
            methodStart = segment.lineIndex
            return .stopped
        }

        for (index, segment) in segments.enumerated() {
            let line = segment.line
            if section == .stopped { continue }
            // 한 줄에 쓴 르방 빌드 — 그 줄의 재료만 빌드이고, 끝나면 앞의 섹션으로 돌아간다
            if inlineEnd >= 0, index > inlineEnd {
                section = inlineResume
                buildUntil = inlineUntil
                inlineEnd = -1
            }
            if let inlineBuild = segment.inlineBuild {
                if inlineEnd < 0 {
                    inlineResume = section
                    inlineUntil = buildUntil
                }
                inlineEnd = index + inlineBuild
                section = .levainBuild
                buildUntil = Int.max
                continue
            }
            // 재료가 하나라도 읽힌 빌드 섹션 안인가
            // 재료가 하나라도 읽힌 빌드 섹션 안인가 — 컵·스푼으로만 적은 빌드의 재료도 읽힌 것이다 ("Levain / 1 tbsp starter / 1/2 cup
            // flour / 1/4 cup water / (빈 줄) / Dough / …")
            let inBuild = section == .levainBuild && (buildTotal > 0 || buildMeasured)
            if let row = segment.row, ficheByPosition {
                // 앱 배합표 행은 자리로 읽는다 — 이름에 다른 종류의 낱말이 있어도("아몬드가루", "토핑 소금", "Baker's flour")
                // 밀가루 구간에서는 밀가루, 소금·르방 행 뒤에서는 기타 재료다. 수분 표기 행은 어디서나 액체, 이스트 라벨은 이스트
                let label = row.name
                let rowGrams = row.grams
                let pct = row.pct
                if isLevainBreakdownRow(line) { continue }
                let ratio = pct ? waterRatioNote(line) : nil
                let rowHydration = pct ? ficheLevainHydration(label) : nil
                let saltRow = pct && label.rxTest(ficheSaltLabel)
                if ratio != nil || (pct && isFicheYeastLabel(label)) {
                    if rowGrams > 0 {
                        if let ratio {
                            liquids.append(Liquid(name: label, grams: rowGrams, waterRatio: ratio.ratio))
                        } else {
                            yeast.grams += rowGrams
                            if contains(label, ficheInstantYeastKeywords) { yeast.type = .instant }
                        }
                        matched += 1
                    }
                    continue
                }
                if rowHydration != nil || saltRow, !ficheFlourSeen {
                    ficheByPosition = false
                } else if let rowHydration {
                    // 르방 행 — 수분율은 행 이름에 적힌 그대로다 (30~150% 밖이어도, 타입 낱말과 어긋나도)
                    ficheFlours = false
                    ficheTail = true
                    levainHydration = rowHydration
                    levainHydrationExplicit = true
                    if rowGrams > 0 {
                        levainGrams += rowGrams
                        record(false, .levain, rowGrams, false)
                        matched += 1
                    }
                    continue
                } else if saltRow {
                    // 소금 행은 아래 일반 규칙으로 읽고, 그 뒤는 꼬리 구간이다
                    ficheFlours = false
                    ficheTail = true
                } else if pct, ficheFlours || ficheTail {
                    if ficheFlours { ficheFlourSeen = true }
                    if rowGrams > 0 {
                        if ficheFlours {
                            flours.append(Flour(name: label, grams: rowGrams))
                            record(false, .flour, rowGrams, false)
                        } else {
                            extras.append(Extra(name: label, grams: rowGrams))
                        }
                        matched += 1
                    }
                    continue
                }
            }
            // 빌드 섹션을 끝내는 재료 머리글("재료", "Ingredients")은 표 머리글 거르기보다 먼저 본다 —
            // 빌드 재료가 나오기 전의 "르방 만들기 / 재료"는 빌드의 머리글이다
            if inBuild, isDoughHeaderAt(index) {
                section = .main
                continue
            }
            if isPlainHeader(at: index) {
                // 반죽 밖의 구성요소("Water bath", "토핑")와, 최종 반죽 표가 따로 있는 총배합 표("Overall formula")는 건너뛴다.
                // 최종 반죽 표는 재료 줄이 딸린 반죽 머리글이다 (총배합 표의 앞에 있든 뒤에 있든) — 공정의 단계 제목("Autolyse", "3. Mix",
                // "1. 반죽")뿐이면 총배합 표가 그 글의 배합이다 (표 머리글은 레시피 이름이 아니다)
                // 재료 줄 바로 아래에 꾸밈 없이 적힌 재료 꼴의 낱말("… / 50g sugar / egg wash / 250g milk")은 그 줄만 건너뛴다 — 쌍점·괄호
                // 꾸밈이나 빈 줄이 있어야 섹션 머리글이다
                let asideHeader = isAsideHeader(line)
                let item =
                    asideHeader && followsIngredient(index) && headerCore(line).rxTest(asideItem)
                    && !rawLines[segment.lineIndex].rxTest(#"[:：\[\]<>【】]"#)
                if item, section == .main, !ownsLiquid(index) {
                    asideLines.insert(segment.lineIndex)
                    continue
                }
                let aside = asideHeader && opensAside(index)
                let outer = outsideParens(line)
                let overall =
                    quick(mayContain(outer, overallHeaderHints), false) { outer.rxTest(overallHeader) }
                    && startsIngredients(index)
                if aside || (overall && doughHeaderExists && lastDoughHeader != index) {
                    section = .aside
                    asideNoted = aside
                    asideIsNotes = false
                    if aside { asideLines.insert(segment.lineIndex) }
                    continue
                }
                if overall, section == .main { continue }
                // 다음 섹션 머리글에서 끝난다 — 섹션 안의 양 없는 재료 줄("로즈마리 약간", "a few sprigs of rosemary", "soft butter")은
                // 머리글이 아니다: 묶음 사이의 빈 줄 뒤에 오거나, 반죽 머리글이거나, 그 아래가 본반죽에 아직 없는 밀가루·르방일 때만 끝난다
                if section == .aside, sectionHeads[index],
                    afterBreak(index) || isDoughHeaderAt(index) || isComponentHeader(line) || holdsDough(index, false)
                {
                    section = .main
                } else if section == .aside, !asideHeader, !skips(index), !isMainDoughHeader(line), methodHeaderAt(index) {
                    // 만드는 법 머리글에서도 끝난다 — 그 아래는 재료가 아니라 섹션 머리글이 못 되지만("토핑 / … / (빈 줄) / 만드는 법 / 1. …"),
                    // 본반죽 섹션처럼 거기서 멈춘다 (노트에는 섹션과 만드는 법 사이의 빈 줄이 남는다). 본반죽 섹션이 먼저 거르는 줄(서술문)과 반죽
                    // 머리글은 만드는 법 머리글이 아니다. 섹션 밖의 공정 낱말 줄과 달리 제목일 수 없어 재료를 읽기 전이어도 끝나고, 그때는 메모
                    // 묶음이다 (methodSection)
                    section = methodSection(index)
                    continue
                }
            }
            if section == .aside {
                if asideNoted, !line.isEmpty {
                    asideLines.insert(segment.lineIndex)
                    if asideIsNotes { notedLines.insert(segment.lineIndex) }
                }
                continue
            }
            if section == .levainBuild, index == buildUntil { section = .main }
            // 르방 머리글 바로 아래에 적은 수분율("Starter / Hydration: 100%")은 르방의 것이다
            if section == .main, statedHydration == nil, !segment.fiche, let stated = hydrationNote(line), !underLevain(index) {
                statedHydration = stated
            }
            if section == .main, bathLines.contains(segment.lineIndex), !isPlainHeader(at: index) {
                asideLines.insert(segment.lineIndex)
                continue
            }
            if section == .main, restatedLines.contains(segment.lineIndex) { continue }
            // 르방 빌드 머리글은 통계 줄 거르기보다 먼저 본다 — "Levain (100% hydration)".
            // 수분율을 괄호 없이 적은 머리글도 머리글이다 ("Levain build - 100% hydration", "스타터 리프레시 100%", "Levain – 100% hydration",
            // "르방 100%" — 바로 뒤가 재료일 때). 빌드 낱말이 없는 르방 머리글·빌드 낱말뿐인 머리글("1차 빌드", "Refresh")은 재료 목록
            // 한가운데나 반죽 머리글 바로 아래가 아닐 때만 보고, 빌드인지는 buildEnd가 가린다
            let worded = isLevainBuildHeader(line)
            let plain = isPlainHeader(at: index)
            let pctOnly =
                !plain && segment.row == nil && gramsOf(index) == nil
                && numberTokens(in: line).allSatisfy { $0.kind == .percent }
            let bare =
                !worded && (plain || pctOnly)
                && (isBareLevainHeader(line)
                    || (plain && (hasBuildWord(line) || hasFeedVerb(line)) && letterWords(line) <= 3))
                && !followsIngredient(index) && !underDough(index)
            // 빌드 낱말이 든 줄이 머리글 꼴인가 — 문장으로 끝나거나("Rafraîchir le levain la veille.", "르방은 미리 리프레시 해주세요") 통째로
            // 괄호에 든 줄("(levain build not included)")은 지나가는 말이다: 바로 아래가 빌드의 재료뿐일 때만 머리글로 읽는다 (buildEnd의 strict)
            let outerLine = outsideParens(line)
            let shaped =
                worded && hasLetter(outerLine) && !endsWithMark(line, [".", "!", "?", "。"])
                && !isChatty(withoutTrailingSymbols(line))
            // 빌드 낱말이 괄호 속에만 있는 줄("Levain (night-before build)", "Gaufres au levain (sans rafraîchi)")은 빌드 낱말이 없는 르방
            // 머리글처럼 증거를 더 본다
            let loose = bare || (shaped && !isLevainBuildHeader(outerLine))
            let buildHeader =
                (plain && shaped && !loose && !segment.timed)
                || ((plain || pctOnly) && (worded || bare) && (startsIngredients(index) || leadIn(index) >= 0))
            let buildStop = buildHeader ? buildEnd(index, loose, loose && !doughHeaderExists, worded && !shaped) : nil
            let startsBuild = buildStop != nil
            // 서술어가 붙었어도 목록의 한 줄인 것 — 재료 목록보다 앞에 온 한 줄 목록이거나, 양만 적은 재료 줄 둘 사이에 끼었거나("우유 200 /
            // 설탕 30 넣었어요 / 소금 5"), 무게 단위에 조사를 붙여 쓴 줄이 양만 적은 재료 줄과 한 묶음에 있다 ("이스트 4g / 우유 200g은 데워서
            // 준비해요 / 버터 30g은 실온에 꺼내 둬요")
            let listItem =
                (segment.list && listedMain.isEmpty)
                || (segment.prose && coreNames(line) <= 1
                    && (isRemarkRow(index, 0, []) || (hasWrittenMass(line) && inListBlock(index))))
            if !startsBuild, listItem ? shouldSkip(line, listItem: true) : skips(index) {
                let basisLine = quick(mayContain(line, flourBasisHints), false, { line.rxTest(flourBasisLine) })
                if test(line, totalWord, sumHints), hasDigit(line), !(line.rxTest(doughTotal) && !basisLine) { totalLines += 1 }
                if section == .main, !segment.fiche, flourBasis == nil, basisLine,
                    numberTokens(in: line).filter({ $0.kind == .mass }).count == 1, let basisGrams = pickGrams(line),
                    basisGrams > 0
                {
                    flourBasis = (
                        finishName(
                            ingredientName(from: outsideParens(line).rxReplacingFirst(of: #"(?i)총|합계|totale?"#, with: " ")),
                            nameTrim, line: line),
                        basisGrams
                    )
                }
                // 합계가 붙은 본반죽 머리글("Final dough – 1000 g total")은 합계 줄로 걸러지지만 섹션은 바꾼다
                if inBuild, isMainDoughHeader(line), startsIngredients(index) { section = .main }
                // 반죽 밖에 쓴다고 밝힌 줄("Rice flour for dusting", "덧가루 약간")은 노트로 옮긴다 — 한 줄의 조각이면 그 줄의 다른 재료는 배합이다
                if isAsideUse(outsideParens(line)),
                    index == 0 || segments[index - 1].lineIndex != segment.lineIndex,
                    index + 1 >= count || segments[index + 1].lineIndex != segment.lineIndex
                {
                    asideLines.insert(segment.lineIndex)
                }
                continue
            }
            if segment.fiche, matchesWater(line) { ficheFlours = false }

            let grams = gramsOf(index)
            // %는 괄호 안("(수분율 100%)")에도 오므로 전체에서 찾되,
            // "(총 수분율 75%)"처럼 반죽 전체를 가리키는 괄호는 이 재료의 %가 아니다
            let pctTokens = numberTokens(in: dropParens(line) { inner in inner.rxTest(#"(?i)총|반죽|total"#) ? " " : nil })
            let percent = pctTokens.first(where: { $0.kind == .percent })?.value
            let firstQty = pctTokens.firstIndex(where: { $0.kind == .mass || $0.kind == .bare }) ?? pctTokens.endIndex
            // 양보다 앞선 % — 르방 줄에서는 수분율이지만, 표의 베이커스 % 열이 양보다 앞에 있는 글("Farine T80 100 % 2 000 g")에서는 아니다
            let leadPct = pctColumnFirst ? nil : pctTokens[..<firstQty].first(where: { $0.kind == .percent })?.value
            let cls = classText(line)

            guard let grams, grams > 0 else {
                // 괄호 밖에 컵·스푼·개수만 있는 줄은 그램을 모르는 재료 줄 — 섹션 헤더·제목 후보가 아니다
                // ("본반죽 (빵 2개 분량)"은 머리글)
                let outer = outsideParens(line)
                if numberTokens(in: outer).contains(where: { $0.kind == .measure }), !isMainDoughHeader(line) {
                    if section == .main, [IngredientKind.water, .milk, .egg].contains(ingredientKind(line)) {
                        liquidMeasured = true
                    }
                    if section == .levainBuild, [IngredientKind.levain, .flour, .water].contains(ingredientKind(line)) {
                        buildMeasured = true
                    }
                    continue
                }
                // 밀가루 대비 %만 적은 본반죽의 재료 줄인가 ("물 70%", "20% starter") — 서술문 속의 %는 아니다
                // 밀가루의 그램을 적은 문장에 이어 쓴 %("밀가루 500g에 물 75%, 르방 20%, 소금 2% 넣으시면 돼요")는 서술문이어도 배합이다
                let formula = section == .main && (!segment.prose || weighsFlour(segment.lineIndex))
                let pct = formula ? flourPercent(line) : nil
                // '+'로 이은 % — "Water 75% + 5% bassinage", "물 70% + 후가수 5%"
                let added: [(segment: Segment, pct: Double?)] =
                    formula && pct == nil && hasScalar(line, "+")
                    ? splitOutside(line, #"\+"#).parts.map { piece in
                        var copy = segment
                        copy.text = piece
                        copy.line = trim(piece)
                        return (copy, flourPercent(piece))
                    } : []
                // 숫자 없는 줄: 섹션 헤더 또는 제목 후보
                if let buildStop {
                    // 빌드 중에 르방 머리글이 또 오고("2차 르방", "Second levain build") 그 첫 재료가 앞 단계의 르방이면 넘겨받은 양이다
                    if inBuild, carriesLevain(index) { buildStageStart = true }
                    section = .levainBuild
                    buildUntil = buildStop
                } else if isMainDoughHeader(line) {
                    section = .main
                } else if let pct,
                    // 재료보다 앞선 줄은 이름일 수 있다 ("Sourdough starter bread 75%") — 이름이 못 되는 줄만 재료다
                    matched > 0 || name != nil || titleCandidate(line) == nil
                {
                    rated.append((segment, pct))
                } else if added.count >= 2, added.allSatisfy({ $0.pct != nil }) {
                    rated += added.map { ($0.segment, $0.pct!) }
                } else if inBuild, !matchesLevain(line), !isMethodHeader(line) || isPrepHeader(line),
                    isPlainHeader(at: index), startsIngredients(index), endsBuild(index)
                {
                    // 빌드 섹션은 다른 섹션 머리글("Soaker", "토핑", "탕종 만들기")에서도 끝난다 — 그 재료가 르방 무게에 들어가지 않게
                    section = .main
                } else if inBuild, isPlainHeader(at: index), !isMethodHeader(line) {
                    buildStageStart = true
                } else if startsMethod(index) {
                    section = methodSection(index)
                } else if name == nil, matched == 0, section == .main, !segment.hadDuration,
                    // 일정의 한 줄("오전 8시 르방 밥주기"), 빌드 섹션을 열지 못한 빌드 머리글("Levain build"), 앞에서 만든 것을 가리키는 줄
                    // ("biga (all)")은 이름이 아니다
                    !segment.scheduled,
                    // 조리 동사로 시작하는 조각 앞의 조각("Dans un saladier, mélanger 400 g de farine …"의 "Dans un saladier")도 아니다
                    !(segment.fragment && index + 1 < count && segments[index + 1].lineIndex == segment.lineIndex
                        && startsWithMethodVerb(stripLeadingSymbols(segments[index + 1].text))),
                    !worded || index == firstContent, !isLevainReference(line),
                    // 반죽 머리글 바로 아래의 줄("Final dough / Levain / 800g flour")은 그 반죽의 재료다
                    !(index > 0 && isDoughHeaderAt(index - 1)),
                    // "Dough", "[재료]", "Mix" 같은 섹션 머리글은 레시피 이름이 아니다 (배합표 제목 줄 "Dough fiche technique"는 이름)
                    !((isMainDoughHeader(line) || isGenericDoughHeader(line)) && !isFicheTitle(rawLines[segment.lineIndex])),
                    // 대괄호로 묶은 재료 머리글 뒤에 메모를 덧붙인 줄도 머리글이다 — "[재료] 종이컵 계량 아님! 저울 필수"
                    !isGenericDoughHeader(rawLines[segment.lineIndex].rxFirst(bracketHead)?.group(1) ?? ""),
                    // 재료를 이어 쓴 줄에서 떼어 낸 대괄호 머리글("[르방] 스타터 20g, …"의 "[르방]")도 이름이 아니다
                    !bracketHeads.contains(segment.lineIndex)
                {
                    // 이름은 재료보다 앞선 줄에서만 — 재료 뒤의 맺음말("Enjoy", "PFF 20%")·"계란 (2개)"는 이름이 아니다
                    name = titleCandidate(line)
                    titleLine = segment.lineIndex
                }
                continue
            }

            // 스팀으로 시작하는 줄의 물은 스팀용이다 — "Steam: 250ml boiling water", "스팀: 끓는 물 200g" (노트로 옮긴다)
            if section == .main, coreKind(line) == .water, startsWithSteam(segment.lineIndex) {
                asideLines.insert(segment.lineIndex)
                continue
            }
            // 글자 없이 수만 남은 조각("…, 230 20분")이나 양뿐인 줄(날짜 "24.12.19", 별점 "★★★★☆ 4.5", 쪽 번호, "= 960g")은 재료가
            // 아니다. 칸마다 줄이 나뉜 표에서 pairLines가 잇지 못한 양은, 양 없는 짧은 재료 이름 줄 바로 아래에 있을 때만 이름 없는 양으로
            // 남긴다 ("강력분 500g / 물 / 360"). 글자가 있는 줄의 단위 붙은 조각("…, 30 g" 뒤 줄로 넘어간 이름, "Lev. 25 g")은 그대로 읽는다.
            // 배합표 제목 아래 밀가루 자리의 행은 이름이 수뿐이어도("00  500.0 g") 밀가루다
            if segment.row == nil, !(segment.fiche && ficheFlours),
                amountOnly(segment.lineIndex) ? !underName(segment.lineIndex) : !hasLetter(line)
            {
                continue
            }
            let unitless = segment.row == nil && !numberTokens(in: line).contains(where: { $0.kind == .mass }) && !listItem
            let named = ingredientKind(line) != nil
            // 서술문 속의 단위 없는 수("…folds at 30, 60 and 90 minutes", "3번에 나눠 넣으며")는 양이 아니다
            if segment.prose, unitless, coreKind(line) == nil { continue }
            // 모르는 이름의 단위 없는 조각이 조리 문장이면 재료가 아니다 — 조리 동사와 수 둘 이상이 함께 있거나("oh and bake at 250 for 20
            // lid on then 25 lid off"), 배합을 적은 문장 뒤의 문장에서 그 둘 가운데 하나라도 있다 ("…, 20 salt. and then 45 in the oven at
            // 230", "…, salt 10. I bake at 230"). 동사를 뗀 나머지가 재료면("…, fold in 100 cheese") 재료다
            if unitless, !named, !segment.list {
                let lead = stripLeadingSymbols(outsideParens(line))
                let verb =
                    hasMethodVerb(lead)
                    || (segment.later && quick(hasMethodWordKoHint(lead), false, { lead.rxTest(methodWordKo) }))
                let several = numberTokens(in: lead).filter { $0.kind == .bare }.count >= 2
                // 같은 줄의 바로 앞 조각이 조리 문장이면 그 뒤에 이어 쓴 것이다 ("…, baked 20 lid on / 22 lid off at 450")
                let trailing =
                    segment.later
                    || (index > 0 && segments[index - 1].lineIndex == segment.lineIndex
                        && isMethodSentence(segments[index - 1].text))
                // 그런 자리에서도 수 하나에 이름이 붙은 조각은 나중에 넣는 부재료일 수 있다 — 온도·시간 자리의 수("at 230")가 있어야 조리 문장이다
                // ("…. olives 80 at the second fold", "…. 발효버터 30", "…. 성형할 때 치즈 80"은 재료다)
                // 바로 앞 조각이 그렇게 걸러졌으면 이어 쓴 조리 문장이다 ("…. I bake at 230, 20 with steam")
                let chained =
                    trailing && methodSkipped == index - 1 && segments[index - 1].lineIndex == segment.lineIndex
                let method =
                    trailing
                    ? (verb && several) || ((verb || several) && (chained || lead.rxTest(timedNumber)))
                    : verb && several
                if method, methodIngredient(line) == nil {
                    methodSkipped = index
                    continue
                }
            }
            // 글의 첫 줄이 빈 줄로 떨어져 있고 재료 낱말도 무게 단위도 없으면 제목이다 — "12/14 깜빠뉴 기록", "2026 겨울학기 … 클래스".
            // 날짜(월/일)로 시작하는 첫 줄은 빈 줄이 없어도 제목이다 ("12/3 굽기 기록" — 분수 12/3이 아니다)
            if index == firstContent, matched == 0, section == .main, unitless, !named,
                isDatedTitle(line)
                    || (index + 1 < count && segments[index + 1].line.isEmpty
                        // 줄마다 빈 줄을 둔 목록("버터 100 / (빈 줄) / 강력분 500 / (빈 줄) / …")의 첫 재료는 제목이 아니다 — 이름 뒤에 두 자리 넘는
                        // 수가 오고, 다음 재료 뒤에도 빈 줄이 있다
                        && !(line.rxTest(#"^[^0-9]*[0-9]{2,}(?:[.,][0-9]+)?$"#) && line.rxTest(#"^[^0-9]*\p{L}"#)
                            && index + 2 < count && hasAmount(numberTokens(in: segments[index + 2].text))
                            && index + 3 < count && segments[index + 3].line.isEmpty))
            {
                if name == nil {
                    name = titleCandidate(ingredientName(from: line))
                    titleLine = segment.lineIndex
                }
                continue
            }

            // 단계(조리 문장, 일정의 한 줄, 번호 없는 목록 뒤의 번호 붙은 줄 "1) 밀가루 + 물 380g 오토리즈")에 적힌 밀가루·물·소금·르방은
            // 재료 목록이 이미 준 양이나 그 일부면("Add remaining 50g water") 되풀이라 더하지 않는다. 목록에 아직 없으면 글을 다 읽은
            // 뒤에 가린다(pending). 서술어·느낌표가 붙었어도 목록의 한 줄이면(isRemarkRow) 재료다
            let inBuildSection = section == .levainBuild
            let kind: ListedKind? = contains(line, bassinageKeywords) ? .bassinage : coreKind(line).map(listedKind)
            if let kind {
                let known = inBuildSection ? listedBuild[kind] : listedMain[kind]
                let stepLike =
                    segment.sentence || segment.scheduled
                    || (segment.step && (inBuildSection ? unnumberedBuild : unnumberedMain))
                if !stepLike || (known != nil && isRemarkRow(index, grams, known!)) {
                    record(inBuildSection, kind, grams, segment.step)
                } else if inBuildSection {
                    if known != nil { continue }
                } else {
                    // 목록에 있는 재료면 되풀이다 — 다만 일정·라벨 줄에서 재료 하나만 이름이 나온 조각("Bake day: flour 500, …", "Next day
                    // add: 400g bread flour, …")의 양이 목록의 합보다 크면 목록이 주지 않은 양이다: 앞의 "목록"이 다른 것(먹이 "Friday night:
                    // starter 20, flour 60, water 50", 유다네 "Yudane: 100g bread flour + 100g boiling water")이었다. 재료가 둘이면("Mix leaven
                    // into 300g of the water") 누구의 양인지 가릴 수 없고, 라벨 없는 조리 문장("Add salt and remaining 50g")은 남긴 양을 말한다
                    let staged = !segment.prose && (segment.scheduled || segment.labelled)
                    if let known, !staged || coreNames(line) != 1 || grams <= known.reduce(0, +) + 1e-6 { continue }
                    pending.append((index, grams, leadPct, percent, kind, flours.count))
                    matched += 1
                    continue
                }
            }

            matched += 1

            // 르방 빌드 섹션: 밀가루/물 비율로 수분율을 추정하고 총량만 기억한다
            if section == .levainBuild {
                // 다음 단계가 앞 단계 르방의 일부로 시작하면("아침 / 르방 40g / 강력분 100g / 물 100g") 앞 단계는 그 양만 남는다 —
                // 넘겨받은 르방을 종으로 다시 더하지 않게 (밀가루·물도 같은 비율로 줄인다)
                let carried = buildStageStart && buildSeedSeen && matchesLevain(cls) && grams <= buildTotal
                buildStageStart = false
                if carried {
                    let k = grams / buildTotal
                    buildFlour *= k
                    buildWater *= k
                    buildTotal = grams
                    continue
                }
                // 풀리시·스펀지에 넣는 이스트는 르방 무게가 아니라 이스트다
                if !matchesLevain(cls), isYeastLine(cls) {
                    addYeast(line, grams)
                    continue
                }
                buildTotal += grams
                if matchesLevain(cls) {
                    // 종(chef) — 총량에만 반영. 타입·수분율이 적혀 있으면 기억해 둔다 (밀가루·물 없이 르방 한 줄뿐인 묶음에 쓴다)
                    buildSeedSeen = true
                    buildLevainHydration =
                        statedLevainHydration(line, leadPct: leadPct, percent: percent) ?? buildLevainHydration
                } else if matchesMilk(cls) {
                    // 우유·계란으로 갠 스펀지 — 그 속 수분만큼이 르방의 물이다
                    buildWater += grams * LiquidPreset.milk.waterRatio
                } else if matchesEgg(cls) {
                    buildWater += grams * LiquidPreset.egg.waterRatio
                } else if matchesWater(cls) {
                    buildWater += grams
                } else if matchesFlour(cls) {
                    buildFlour += grams
                } else {
                    // 르방 낱말이 아닌 종("chef", "종", "lievito madre")도 종이다
                    buildSeedSeen = true
                }
                continue
            }

            if builtInline, levainTagged(line) != nil {
                levainGrams += grams
                continue
            }
            addToDough(segment, grams, leadPct, percent)
        }

        // 단계에 적힌 양의 정산 — 뒤에 나온 재료 목록이 같은 양(또는 그 재료의 합)을 적었으면 목록을 미리 말한 것이고("밀가루 500g 기준
        // 레시피입니다 … / 강력분 500g"), 앞선 단계의 양을 서술문이 그대로 되풀이했으면("Autolyse: flour 500, water 350 … Mix the
        // flour 500 …") 되풀이다. 그 밖에는 단계에서 더 넣은 양이다 ("08:00 … 물 350g / 09:30 소금 10g, 물 25g" — 일정·라벨 줄끼리는
        // 같은 양이어도 따로 넣은 것이다)
        var stepped: [ListedKind: [Double]] = [:]
        // 뒤늦게 더하는 밀가루는 글에 적힌 차례의 자리에 넣는다
        var inserted = 0
        for p in pending {
            let segment = segments[p.index]
            func equal(_ a: Double) -> Bool { abs(a - p.grams) < 1e-6 }
            let known = listedMain[p.kind] ?? []
            let staged = segment.scheduled || !segment.prose
            let earlier = stepped[p.kind]
            if known.contains(where: equal) || (known.count > 1 && equal(known.reduce(0, +)))
                || (!staged && (earlier?.contains(where: equal) ?? false))
            {
                matched -= 1
                continue
            }
            stepped[p.kind, default: []].append(p.grams)
            let before = flours.count
            addToDough(segment, p.grams, p.leadPct, p.percent)
            if flours.count > before {
                let flour = flours.removeLast()
                flours.insert(flour, at: min(p.at + inserted, flours.count))
                inserted += 1
            }
        }

        // %만 적은 배합 — 밀가루가 그램으로 적혀 있고 물·소금·르방 가운데 둘 이상이 %로만 적혀 있으면(그램이 따로 없으면) %만 적은
        // 재료를 밀가루 합에 대한 비율로 읽는다 ("500g flour, 75% water, 20% starter, 2% salt", "밀가루 1000g 기준 / 물 70% / 르방 20% /
        // 소금 2%"). 그램이 적힌 재료를 %로 다시 적은 줄(통계)은 더하지 않는다. 르방 줄의 괄호 속 %는 수분율이다
        // 밀가루 줄이 따로 없으면 총 밀가루를 적은 줄이 기준이다 — "Total flour: 1000g / Water: 72% / Salt: 2% / Levain: 20%"
        // 재료를 그램으로 적은 글도 같다 — "Total flour: 500g / Water: 350g / Salt: 10g" (합계 줄이 그 줄 하나뿐일 때)
        if flours.isEmpty, let basis = flourBasis,
            Set(rated.compactMap { coreKind($0.segment.text) }).count >= 2 || (totalLines == 1 && matched > 0)
        {
            flours.append(Flour(name: basis.name, grams: basis.grams))
            matched += 1
        }
        let flourTotal = flours.reduce(0) { $0 + $1.grams }
        let weighedWater = water > 0
        func weighed(_ kind: IngredientKind?) -> Bool {
            switch kind {
            case .water?: return weighedWater
            case .salt?: return salt > 0
            case .levain?: return levainGrams > 0
            case .yeast?: return yeast.grams > 0
            default: return false
            }
        }
        let open = rated.filter { !weighed(ingredientKind($0.segment.text)) }
        let openKinds = Set(open.compactMap { coreKind($0.segment.text) })
        // 물을 그램으로도 %로도 적지 않고 반죽의 수분율만 밝힌 배합("500g flour, 78% hydration, 2% salt, 20% levain")은 그 수분율이 물의 %다
        // 우유·달걀이나 컵으로 적은 물, 그 물만큼 무거운 다른 재료(맥주·요거트 …)가 있으면 수분율은 그 액체들의 통계다. 물이 어디에도
        // 없으면 다른 재료가 그램으로 적혀 있어도 읽는다 ("500g flour at 75% hydration, 100g starter, 10g salt")
        let stated = (statedHydration ?? 0) * flourTotal / 100
        let hydrated =
            stated > 0 && !weighedWater && bassinage == 0 && !openKinds.contains(.water) && liquids.isEmpty
            && !liquidMeasured && !extras.contains { $0.grams >= stated / 2 }
        // iOS 전용 — %로 정한 양이 결과에 있는가 (amountsFromPercent)
        var fromPercent = false
        if hydrated {
            water += stated
            matched += 1
            fromPercent = true
        }
        if flourTotal > 0, openKinds.count + (hydrated ? 1 : 0) >= 2 {
            // 같은 물·소금·르방을 같은 %로 다시 적은 줄(배합 아래의 요약)은 한 번만 읽는다
            var seen = Set<RatedKey>()
            for (segment, pct) in open {
                let line = segment.text
                let core = coreKind(line)
                let key = RatedKey(kind: core, pct: pct)
                if core != nil, seen.contains(key) { continue }
                seen.insert(key)
                let inner = parenSpans(line).map { line.utf16Slice($0.0 + 1, $0.1) }.joined(separator: " ")
                let hydration =
                    levainRates(line)?.hydration ?? numberTokens(in: inner).first(where: { $0.kind == .percent })?.value
                addToDough(segment, pct * flourTotal / 100, nil, hydration)
                matched += 1
                if pct > 0 { fromPercent = true }
            }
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
            } else if !levainHydrationExplicit, buildFlour == 0, buildWater == 0, let stated = buildLevainHydration {
                // "르방 / 르방 뒤흐 150g"처럼 르방 머리글 아래가 르방 한 줄뿐이면 그 줄에 적힌 타입·수분율 그대로
                levainHydration = stated
                levainHydrationExplicit = true
            }
        }
        if !levainHydrationExplicit, !usedBuildRatio, let d = prefermentDefault {
            levainHydration = d
            levainHydrationExplicit = true
        }

        // "르방 리퀴드" 자체는 표시용 이름으로 의미 없음
        let flourName = levainName.map { finishName($0, nameTrim, line: levainLine) }.flatMap { $0.isEmpty || matchesLevain($0) ? nil : $0 }

        // 노트 — 반죽 밖 구성요소(토핑·데치는 물 …)의 원문 줄 + 공정 머리글부터 끝까지
        let asideEnd = methodStart ?? rawLines.count
        let asideNote = methodText(asideLines.sorted().filter { $0 < asideEnd }.map { rawLines[$0] })
        let methodNote = methodStart.flatMap { methodText(rawLines[$0...]) }
        let notes = [asideNote, methodNote].compactMap { $0 }
        // 반죽 밖 구성요소로 뺀 줄의 원문 자리 (iOS 전용 — 섹션 사이의 메모 묶음과 만드는 법은 빼지 않는다. 도구 줄은 뺀다)
        let asideSource = Set(
            asideLines.subtracting(notedLines).union(equipmentLines).filter { $0 < asideEnd }.flatMap { rawOrigin[$0] })

        // 앱이 쓴 이름 — 앱 배합표의 제목 줄, 〔 〕를 지운 배합표 제목("캉파뉴 🍞 fiche technique"), 바로 아래(빈 줄은 건너)가 앱 배합표
        // 행인 줄("캉파뉴 🍞 / (빈 줄) / 강력분  800 g  (72.7%)")은 그 이름 그대로다
        func written(_ i: Int) -> Bool {
            if isFicheTitle(rawLines[i]) { return true }
            var k = i + 1
            while k < rawLines.count, trim(rawLines[k]).isEmpty { k += 1 }
            return k < rawLines.count && ficheRow(rawLines[k], prefix: "")?.pct == true
        }
        if let title = name, appName == nil || !same(title, appName!), !(titleLine >= 0 && written(titleLine)) {
            name = finishTitle(title)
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
                flourName: flourName),
            liquids: liquids,
            yeast: yeast,
            extras: extras)
        return ParsedRecipeText(
            name: name, input: input, matchedLineCount: matched,
            levainHydrationExplicit: levainHydrationExplicit,
            methodNote: notes.isEmpty ? nil : notes.joined(separator: "\n\n"),
            pieces: statedPieces ?? dividedPieces,
            isAppFiche: ficheByPosition && segments.contains { $0.row != nil },
            asideLineIndexes: asideSource.sorted(),
            amountsFromPercent: fromPercent)
    }

    /// Apple Intelligence에 줄 글 — 정리한 글(cleanForParsing의 결과)에서 규칙 파서가 반죽 밖 구성요소로 뺀 줄(asideLineIndexes:
    /// 토핑·필링·글레이즈·데치는 물 섹션의 머리글과 그 줄, "Rice flour for dusting" 같은 그 줄만의 쓰임)을 뺀 글. 만드는 법과 그 밖의
    /// 줄은 그대로 둔다 — 모델이 반죽 밖 재료를 세어 규칙 결과와 어긋나지 않게 (ImportReconcile). 뺄 줄이 없으면 글 그대로
    public static func modelInput(_ cleanedText: String, excluding parsed: ParsedRecipeText) -> String {
        if parsed.asideLineIndexes.isEmpty { return cleanedText }
        let textLines = splitLines(cleanedText)
        // 파서가 읽은 줄과 자리가 맞지 않으면(정리하지 않은 글) 건드리지 않는다
        guard textLines.count == lines(of: cleanedText).count else { return cleanedText }
        let drop = Set(parsed.asideLineIndexes)
        return textLines.enumerated().filter { !drop.contains($0.offset) }.map(\.element).joined(separator: "\n")
    }
}
