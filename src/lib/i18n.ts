import { en, enOne } from './i18n.en';

/**
 * 인앱 언어 — 한국어(원문) / 영어. iOS Localization.swift와 같은 방식이다:
 * UI 문자열은 한국어 원문을 키로 쓰고, 영어일 때만 사전(i18n.en.ts)에서 바꾼다.
 * 주 라벨은 UI 언어의 제빵 용어로 쓰고(영어: liquid/stiff levain), 프랑스어 원어는 언어와 무관하게 <Fr> 병기로만 붙인다.
 *
 * 사용자에게 보이는 문자열은 전부 L()/LF()/LN()/LR()로 쓰고 i18n.en.ts에 넣을 것 — i18n.test.ts가
 * 빠진 영어 항목과 감싸지 않은 한글 문자열을 잡는다.
 * L()은 부르는 순간의 언어를 읽으므로 모듈 최상위 상수에 담지 말 것 (언어를 바꿔도 그대로 남는다).
 */
export type Lang = 'ko' | 'en';

/** 언어 선택지 — 이름은 번역하지 않고 그 언어로 적는다 */
export const LANGUAGES: ReadonlyArray<{ id: Lang; label: string }> = [
  { id: 'ko', label: '한국어' }, // l10n-raw: 언어 이름
  { id: 'en', label: 'English' },
];

// 원문 언어가 기본값이다 — 앱은 App이 그릴 때마다 설정값으로 맞추고(setCurrentLang), 테스트는 한국어로 돈다
let current: Lang = 'ko';

export function currentLang(): Lang {
  return current;
}

export function setCurrentLang(lang: Lang): void {
  current = lang;
}

/** "ko-KR", "en_GB" 같은 언어 태그 → 앱 언어 (한·영 외는 null) */
export function langFromTag(tag: string): Lang | null {
  const primary = tag.split(/[-_]/)[0].toLowerCase();
  return primary === 'ko' || primary === 'en' ? primary : null;
}

/**
 * 고른 적이 없을 때의 언어 — 브라우저 선호 언어 목록에서 처음 나오는 한국어·영어, 둘 다 없으면 영어.
 * iOS가 첫 실행에 번들 현지화(ko·en) 중 고르는 것과 같다
 */
export function detectLang(preferred?: readonly string[]): Lang {
  const nav = typeof navigator === 'undefined' ? undefined : navigator;
  const tags = preferred ?? nav?.languages ?? (nav?.language ? [nav.language] : []);
  for (const tag of tags) {
    const lang = langFromTag(tag);
    if (lang) return lang;
  }
  return 'en';
}

/** UI 문자열 — 한국어 원문이 키. 렌더·이벤트 처리 안에서 부를 것 */
export function L(ko: string): string {
  return current === 'en' ? (en[ko] ?? ko) : ko;
}

// iOS String(format:)의 부분집합: %@(문자열)·%d(정수) 순서대로, %1$@처럼 자리 번호, %%는 글자 %
const PLACEHOLDER = /%(?:(\d+)\$)?[@d]|%%/g;

/** 템플릿을 글자 조각과 인자 번호로 나눈다 — LF(문자열)와 LR(React 요소)이 함께 쓴다 */
export function templateParts(template: string): Array<string | { arg: number }> {
  const parts: Array<string | { arg: number }> = [];
  let last = 0;
  let next = 0;
  for (const m of template.matchAll(PLACEHOLDER)) {
    const at = m.index ?? 0;
    if (at > last) parts.push(template.slice(last, at));
    if (m[0] === '%%') parts.push('%');
    else parts.push({ arg: m[1] ? Number(m[1]) - 1 : next++ });
    last = at + m[0].length;
  }
  if (last < template.length) parts.push(template.slice(last));
  return parts;
}

function format(template: string, args: ReadonlyArray<string | number>): string {
  return templateParts(template)
    .map((p) => (typeof p === 'string' ? p : String(args[p.arg] ?? '')))
    .join('');
}

/** 포맷 템플릿 버전 (%@, %d) — 인자에 든 %는 다시 해석하지 않는다 */
export function LF(ko: string, ...args: Array<string | number>): string {
  return format(L(ko), args);
}

/** 개수 템플릿 (%d 하나) — 영어는 1일 때 단수형(enOne)을 쓴다. 한국어는 단·복수 형태가 같다 */
export function LN(ko: string, count: number): string {
  const one = current === 'en' && count === 1 ? enOne[ko] : undefined;
  return one !== undefined ? format(one, [count]) : LF(ko, count);
}

/**
 * 밀가루 이름 칸에 보이는 값 — 목표 역산이 붙이는 이름 "밀가루"(저장본·JSON 포함)는 현재 언어로 보인다.
 * 저장값은 사용자가 고칠 때만 바뀐다 (iOS IngredientFormView.flourNameBinding)
 */
export function flourNameValue(name: string): string {
  return name === '밀가루' ? L('밀가루') : name; // l10n-raw: 데이터 값과의 비교
}

/** 밀가루 행 이름 — 빈 이름은 '밀가루 N'. 목표 역산의 "밀가루"는 현재 언어로 (iOS flourLabel) */
export function flourLabel(flour: { name: string }, index: number): string {
  return flourNameValue(flour.name) || LF('밀가루 %d', index + 1);
}

/** 라벨을 되풀이하는 프랑스어 원어는 뺀다 — 영어 "Bassinage" + bassinage, "Levain" + levain (iOS BilingualLabel과 같다) */
export function frGloss(label: string, fr: string): string | null {
  return fr.trim().toLowerCase() === label.trim().toLowerCase() ? null : fr;
}
