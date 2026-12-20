import Foundation

/// 컴파일한 정규식 캐시 — 패턴마다 한 번만 컴파일한다 (레시피 한 줄에 수십 번 부른다. Foundation의
/// `range(of:options: .regularExpression)`·`replacingOccurrences`는 부를 때마다 패턴을 다시 읽어 시간의 대부분을 거기서 쓴다).
///
/// 엔진은 늘 ICU(NSRegularExpression)다 — 웹 파서의 `/u` 정규식과 같은 코드포인트 단위로 매칭하고, 매치 자리도
/// 웹(JS 문자열)과 같은 UTF-16 단위로 나온다. `String.range(of:options: .regularExpression)`는 패턴에 뒤보기가 없고
/// 문자열이 네이티브(UTF-8)이면 Swift Regex(자소 단위)로, 아니면 ICU로 돌아 같은 글도 결합 문자·ZWJ 옆에서 결과가
/// 갈리고, Swift Regex가 읽는 패턴이 OS마다 달라 쓰지 않는다.
///
/// 웹 정규식을 옮길 때:
/// - `i` 플래그는 패턴 머리의 `(?i)`로 쓴다. ICU는 리터럴을 완전 대소문자 접기로 견줘 'ß'·합자(ﬁ·ﬂ)가 "ss"·"fi"·"fl"에
///   맞는다(웹은 한 글자씩만 접는다) — 그런 글자가 든 글은 먼저 `foldingSafe`로 바꿔 웹과 같게 한다
/// - `\d`·`\D`·`\b`는 쓰지 않는다 (ICU의 `\d`는 모든 문자 체계의 숫자, `\b`는 OS마다 다르다) — `[0-9]`와 lookaround로
/// - `\u{FE0F}`는 `\x{FE0F}`로, 뒤보기는 길이에 상한이 있어야 한다
/// - `y`(sticky)는 `rxSticky`(lastIndex를 이어 가며 되풀이하면 `rxStickyRun`), `matchAll`은 `rxAll`, 콜백·`'$1'`을 쓰는
///   `replace`는 `rxReplacing`, lastIndex를 정해 둔 전역 정규식의 `exec`는 `rxFirst(_:from:)`.
///   같은 긴 줄에 정규식을 되풀이해 돌리는 곳은 한 번에 훑는 도우미를 쓴다 (부를 때마다 글을 다시 준비하면 글 길이의 제곱이 걸린다)
enum RegexCache {
    struct Key: Hashable {
        let pattern: String

        /// 패턴 문자열 전체를 해시하면(유니코드 정규화) 매칭보다 비싸다 — 길이와 몇 바이트만 섞고 나머지는 ==가 가린다
        func hash(into hasher: inout Hasher) {
            let bytes = pattern.utf8
            let count = bytes.count
            hasher.combine(count)
            if count > 0 {
                hasher.combine(bytes[bytes.index(bytes.startIndex, offsetBy: count / 2)])
                hasher.combine(bytes[bytes.index(bytes.startIndex, offsetBy: count - 1)])
            }
        }
    }

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var compiled: [Key: NSRegularExpression?] = [:]
        var words: [Key: NSRegularExpression?] = [:]
    }

    private static let storage = Storage()

    /// 패턴의 ICU 정규식 — 읽지 못하는 패턴이면 nil (매치 없음으로 다룬다)
    static func regex(_ pattern: String) -> NSRegularExpression? {
        let key = Key(pattern: pattern)
        storage.lock.lock()
        let cached = storage.compiled[key]
        storage.lock.unlock()
        if let cached { return cached }

        let made = try? NSRegularExpression(pattern: pattern, options: [])
        storage.lock.lock()
        storage.compiled[key] = .some(made)
        storage.lock.unlock()
        return made
    }

    /// 낱말 경계로 감싼 낱말(대소문자 무시)의 정규식 — `containsWord`가 부를 때마다 패턴 문자열을 만들지 않게 낱말로 찾는다
    static func word(_ word: String) -> NSRegularExpression? {
        let key = Key(pattern: word)
        storage.lock.lock()
        let cached = storage.words[key]
        storage.lock.unlock()
        if let cached { return cached }

        let made = try? NSRegularExpression(
            pattern: "(?i)(?<![\\p{L}\\p{M}\\p{N}_])\(word)(?![\\p{L}\\p{M}\\p{N}_])", options: [])
        storage.lock.lock()
        storage.words[key] = .some(made)
        storage.lock.unlock()
        return made
    }

    /// 수로 시작하는 매치만 있는 패턴 앞에 붙이는 앞보기 — ICU는 자리마다 패턴 머리의 뒤보기·선택 묶음부터 돌려 느리다.
    /// 첫 글자가 숫자가 아닌 자리를 바로 넘기게 할 뿐 맞는 곳은 그대로다 (원래 패턴은 웹과 같다)
    static func digitFirst(_ pattern: String) -> String {
        rewritten("(?=[0-9])(?:" + pattern + ")", from: pattern)
    }

    /// 뜻이 같게 고쳐 쓴 패턴 — 검증 빌드(PARSER_CHECKS)는 두 패턴의 매치를 견준다
    static func rewritten(_ fast: String, from original: String) -> String {
        #if PARSER_CHECKS
        ParserChecks.register(fast: fast, original: original)
        #endif
        return fast
    }
}

#if PARSER_CHECKS
/// 검증 빌드 전용 — 빠른 길(고쳐 쓴 패턴·정규식을 건너뛰는 필요조건)이 원래 계산과 어긋난 곳을 모은다.
/// `swift build -Xswiftc -DPARSER_CHECKS`로 켜고 말뭉치를 돌린 뒤 violations가 비었는지 본다
public enum ParserChecks {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var originals: [String: String] = [:]
        var violations: [String] = []
        var hintChecks = 0
        var patternChecks = 0
    }

    private static let storage = Storage()

    static func register(fast: String, original: String) {
        storage.lock.lock()
        storage.originals[fast] = original
        storage.lock.unlock()
    }

    static func original(of fast: String) -> String? {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        storage.patternChecks += 1
        return storage.originals[fast]
    }

    static func record(_ message: String) {
        storage.lock.lock()
        if storage.violations.count < 200 { storage.violations.append(message) }
        storage.lock.unlock()
    }

    static func countHint() {
        storage.lock.lock()
        storage.hintChecks += 1
        storage.lock.unlock()
    }

    public static var violations: [String] {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.violations
    }

    public static var summary: String {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return
            "hint checks \(storage.hintChecks), pattern lookups \(storage.patternChecks), rewritten patterns \(storage.originals.count), violations \(storage.violations.count)"
    }
}
#endif

/// 정규식 매치 하나 — 자리는 웹(JS 문자열)과 같은 UTF-16 단위
struct RxMatch {
    let source: String
    let result: NSTextCheckingResult

    /// 매치가 시작하는 자리 (JS `match.index`)
    var index: Int { result.range.location }
    /// 매치가 끝나는 자리 (JS `match.index + match[0].length`)
    var end: Int { result.range.location + result.range.length }
    /// 매치 길이 (JS `match[0].length`)
    var length: Int { result.range.length }
    /// 매치 전체 (JS `match[0]`)
    var text: String { source.utf16Slice(result.range.location, end) }

    /// i번째 묶음 — 매치에 참여하지 않았으면 nil (JS의 undefined)
    func group(_ i: Int) -> String? {
        let r = result.range(at: i)
        return r.location == NSNotFound ? nil : source.utf16Slice(r.location, r.location + r.length)
    }

    func has(_ i: Int) -> Bool { result.range(at: i).location != NSNotFound }
}

extension String {
    /// JS `slice(from, to)` — UTF-16 자리 (음수는 받지 않는다). 결과는 네이티브 문자열
    func utf16Slice(_ from: Int, _ to: Int? = nil) -> String {
        let units = utf16
        let count = units.count
        let lower = Swift.min(Swift.max(from, 0), count)
        let upper = Swift.min(Swift.max(to ?? count, lower), count)
        if lower == 0, upper == count { return self }
        let a = units.index(units.startIndex, offsetBy: lower)
        let b = units.index(a, offsetBy: upper - lower)
        return String(self[a..<b])
    }

    /// ICU가 리터럴을 완전 대소문자 접기로 견줘 웹과 갈리는 글자('ß'·'ẞ'·합자 ﬀ…ﬆ — "ss"·"ff"·"fi"·"fl"·"st"에 맞는다)를
    /// 그런 접기가 없는 글자(같은 UTF-16 길이, 같은 \p{L}·\p{Lu} 여부)로 바꾼 글 — 그런 글자가 없으면 그대로.
    /// 자리가 같아 매치 범위를 원문에 그대로 쓴다
    fileprivate var foldingSafe: String {
        var needs = false
        var previous: UInt8 = 0
        var beforePrevious: UInt8 = 0
        for byte in utf8 where byte >= 0x80 {
            // ß = C3 9F, ẞ = E1 BA 9E, ﬀ…ﬆ = EF AC 80…86
            if (previous == 0xC3 && byte == 0x9F) || (beforePrevious == 0xE1 && previous == 0xBA && byte == 0x9E)
                || (beforePrevious == 0xEF && previous == 0xAC && byte >= 0x80 && byte <= 0x86)
            {
                needs = true
                break
            }
            beforePrevious = previous
            previous = byte
        }
        guard needs else { return self }
        var out = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            switch scalar.value {
            case 0xDF, 0xFB00...0xFB06: out.append("\u{01BB}")  // ƻ — 대소문자 짝이 없는 로마자(Lo)
            case 0x1E9E: out.append("\u{01A2}")  // Ƣ — 대문자(Lu), 패턴에 없는 글자
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    // MARK: 매칭 (모든 도우미가 이 셋을 거친다)

    private func firstRange(_ re: NSRegularExpression) -> NSRange {
        let subject = foldingSafe
        let range = re.rangeOfFirstMatch(
            in: subject, options: [], range: NSRange(location: 0, length: subject.utf16.count))
        #if PARSER_CHECKS
        checkRewritten(re) { original in
            let other = original.rangeOfFirstMatch(
                in: subject, options: [], range: NSRange(location: 0, length: subject.utf16.count))
            return other == range ? nil : "first \(range) vs \(other)"
        }
        #endif
        return range
    }

    private func firstMatch(_ re: NSRegularExpression) -> NSTextCheckingResult? {
        let subject = foldingSafe
        let match = re.firstMatch(in: subject, options: [], range: NSRange(location: 0, length: subject.utf16.count))
        #if PARSER_CHECKS
        checkRewritten(re) { original in
            let other = original.firstMatch(
                in: subject, options: [], range: NSRange(location: 0, length: subject.utf16.count))
            return Self.sameGroups(match, other) ? nil : "match \(String(describing: match?.range)) vs \(String(describing: other?.range))"
        }
        #endif
        return match
    }

    private func allMatches(_ re: NSRegularExpression) -> [NSTextCheckingResult] {
        let subject = foldingSafe
        let matches = re.matches(in: subject, options: [], range: NSRange(location: 0, length: subject.utf16.count))
        #if PARSER_CHECKS
        checkRewritten(re) { original in
            let others = original.matches(
                in: subject, options: [], range: NSRange(location: 0, length: subject.utf16.count))
            return matches.count == others.count && zip(matches, others).allSatisfy { Self.sameGroups($0, $1) }
                ? nil : "all \(matches.map(\.range)) vs \(others.map(\.range))"
        }
        #endif
        return matches
    }

    #if PARSER_CHECKS
    private static func sameGroups(_ a: NSTextCheckingResult?, _ b: NSTextCheckingResult?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.numberOfRanges == b.numberOfRanges
            && (0..<a.numberOfRanges).allSatisfy { a.range(at: $0) == b.range(at: $0) }
    }

    private func checkRewritten(_ re: NSRegularExpression, _ compare: (NSRegularExpression) -> String?) {
        guard let original = ParserChecks.original(of: re.pattern), let other = RegexCache.regex(original) else {
            return
        }
        if let difference = compare(other) {
            ParserChecks.record("pattern \(re.pattern.prefix(60))… on \"\(self)\": \(difference)")
        }
    }
    #endif

    // MARK: 웹 정규식 메서드

    /// JS `regex.test(string)`
    func rxTest(_ pattern: String) -> Bool {
        guard let re = RegexCache.regex(pattern) else { return false }
        return firstRange(re).location != NSNotFound
    }

    func rxTest(_ re: NSRegularExpression) -> Bool {
        firstRange(re).location != NSNotFound
    }

    /// JS `regex.exec(string)` (g·y 플래그 없는 정규식) — 첫 매치
    func rxFirst(_ pattern: String) -> RxMatch? {
        guard let re = RegexCache.regex(pattern), let m = firstMatch(re) else { return nil }
        return RxMatch(source: self, result: m)
    }

    /// JS sticky(`y`) 정규식의 `exec` — at(UTF-16 자리)에서 시작하는 매치만. 앞뒤보기와 `$`는 줄 전체를 본다
    func rxSticky(_ pattern: String, at: Int) -> RxMatch? {
        guard let re = RegexCache.regex(pattern) else { return nil }
        let subject = foldingSafe
        let length = subject.utf16.count
        guard at <= length,
            let m = re.firstMatch(
                in: subject, options: [.anchored, .withTransparentBounds, .withoutAnchoringBounds],
                range: NSRange(location: at, length: length - at))
        else { return nil }
        return RxMatch(source: self, result: m)
    }

    /// JS sticky(`y`) 정규식을 lastIndex를 이어 가며 되풀이한 exec — at에서 시작해 맞는 동안 이어지는 매치들.
    /// 긴 줄에서 매치마다 글을 다시 준비하지 않게 한 번에 훑는다 (빈 매치에서 멈춘다)
    func rxStickyRun(_ pattern: String, at start: Int) -> [RxMatch] {
        guard let re = RegexCache.regex(pattern) else { return [] }
        let subject = foldingSafe
        let length = subject.utf16.count
        var at = start
        var out: [RxMatch] = []
        while at <= length,
            let m = re.firstMatch(
                in: subject, options: [.anchored, .withTransparentBounds, .withoutAnchoringBounds],
                range: NSRange(location: at, length: length - at))
        {
            out.append(RxMatch(source: self, result: m))
            if m.range.length == 0 { break }
            at = m.range.location + m.range.length
        }
        return out
    }

    /// JS 전역(`g`) 정규식의 `lastIndex = from; exec(string)` — from(UTF-16 자리)부터 찾은 첫 매치. 앞뒤보기는 줄 전체를 본다
    func rxFirst(_ pattern: String, from: Int) -> RxMatch? {
        if from == 0 { return rxFirst(pattern) }
        guard let re = RegexCache.regex(pattern) else { return nil }
        let subject = foldingSafe
        let length = subject.utf16.count
        guard from <= length,
            let m = re.firstMatch(
                in: subject, options: [.withTransparentBounds, .withoutAnchoringBounds],
                range: NSRange(location: from, length: length - from))
        else { return nil }
        return RxMatch(source: self, result: m)
    }

    /// JS `string.matchAll(regex)` — 겹치지 않는 모든 매치
    func rxAll(_ pattern: String) -> [RxMatch] {
        guard let re = RegexCache.regex(pattern) else { return [] }
        return allMatches(re).map { RxMatch(source: self, result: $0) }
    }

    /// JS `string.replace(/…/g, (match, …groups) => …)` — 매치마다 transform이 돌려준 글로 바꾼다 (`'$1'` 같은 참조도
    /// 이것으로 쓴다: `{ $0.group(1) ?? "" }`). 매치가 없으면 같은 문자열을 그대로 돌려준다
    func rxReplacing(_ pattern: String, _ transform: (RxMatch) -> String) -> String {
        guard let re = RegexCache.regex(pattern) else { return self }
        let matches = allMatches(re)
        if matches.isEmpty { return self }
        return replacing(matches.map(\.range), with: matches.map { transform(RxMatch(source: self, result: $0)) })
    }

    /// JS `(string.match(/…/g) ?? []).length`
    func rxCount(_ pattern: String) -> Int {
        guard let re = RegexCache.regex(pattern) else { return 0 }
        let subject = foldingSafe
        return re.numberOfMatches(in: subject, options: [], range: NSRange(location: 0, length: subject.utf16.count))
    }

    /// JS `string.replace(/…/g, replacement)` — replacement는 글자 그대로 넣는다 ($1 같은 참조는 쓰지 않는다).
    /// 매치가 없으면 같은 문자열을 그대로 돌려준다
    func rxReplacingOccurrences(of pattern: String, with replacement: String) -> String {
        guard let re = RegexCache.regex(pattern) else { return self }
        let matches = allMatches(re)
        return matches.isEmpty ? self : replacing(matches.map(\.range), with: replacement)
    }

    /// JS `string.replace(/…/, replacement)` (g 플래그 없는 정규식) — 첫 매치만 바꾼다
    func rxReplacingFirst(of pattern: String, with replacement: String) -> String {
        guard let re = RegexCache.regex(pattern) else { return self }
        let range = firstRange(re)
        return range.location == NSNotFound ? self : replacing([range], with: replacement)
    }

    /// JS `string.split(/…/)` (묶음 없는 정규식) — 매치 사이의 조각
    func rxSplit(_ pattern: String) -> [String] {
        guard let re = RegexCache.regex(pattern) else { return [self] }
        let matches = allMatches(re)
        if matches.isEmpty { return [self] }
        var parts: [String] = []
        var last = 0
        for m in matches {
            parts.append(utf16Slice(last, m.range.location))
            last = m.range.location + m.range.length
        }
        parts.append(utf16Slice(last))
        return parts
    }

    /// UTF-16 범위들(앞에서부터, 겹치지 않음)을 replacement로 바꾼 글
    private func replacing(_ ranges: [NSRange], with replacement: String) -> String {
        replacing(ranges, with: [String](repeating: replacement, count: ranges.count))
    }

    /// UTF-16 범위들(앞에서부터, 겹치지 않음)을 차례로 replacements의 글로 바꾼 글
    private func replacing(_ ranges: [NSRange], with replacements: [String]) -> String {
        let units = utf16
        var out = ""
        var cursor = units.startIndex
        var offset = 0
        for (range, replacement) in zip(ranges, replacements) {
            let start = units.index(cursor, offsetBy: range.location - offset)
            let end = units.index(start, offsetBy: range.length)
            out += self[cursor..<start]
            out += replacement
            cursor = end
            offset = range.location + range.length
        }
        out += self[cursor...]
        return out
    }
}
