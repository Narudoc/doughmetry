import XCTest

extension XCUIElement {
    /// 칸을 눌러 비우고 `text`를 친다 (UI 테스트 공용). 지우기 키를 남은 글자 수 + 1번 치고, 칸이 빌 때까지
    /// 되풀이한다 — 글자 수만큼으로는 모자랄 수 있다:
    /// - 한글 두벌식 키보드는 지우기 한 번에 자모 하나만 지우기도 한다 (iOS 27에서 '캉파뉴'를 네 번 지우면 '캉'이 남았다)
    /// - 숫자 칸은 포커스를 얻으면 값 전체가 선택되지만(SelectAllOnFocus) 선택이 늦게 걸리면 한 글자씩 지워진다
    ///
    /// 빈 칸의 value는 placeholder다
    @MainActor
    func replaceText(with text: String, file: StaticString = #filePath, line: UInt = #line) {
        tap()
        var remaining = value as? String ?? ""
        for _ in 0..<10 {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: remaining.count + 1))
            remaining = value as? String ?? ""
            if remaining.isEmpty || remaining == placeholderValue { break }
        }
        XCTAssertTrue(
            remaining.isEmpty || remaining == placeholderValue, "칸을 비우지 못했다: '\(remaining)'",
            file: file, line: line)
        typeText(text)
    }
}
