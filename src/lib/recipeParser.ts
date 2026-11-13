import type { Extra, Flour, Liquid, Yeast } from '../types';
import type { DoughInput } from './dough';
import { LIQUID_PRESETS, levainTypeFor } from './dough';
import { newId } from './id';

/**
 * 레시피 텍스트 → 배합 규칙 기반 파서.
 * iOS(DoughmetryCore/RecipeTextParser.swift)의 이식본 — 규칙이 바뀌면 두 곳을 함께 고칠 것.
 * 키워드는 한국어·영어·프랑스어 제빵 용어를 커버한다.
 *
 * 처리 순서: 머리 기호 제거 → SNS 토큰·키캡 번호 제거 → 온도·시간·차수 표기 제거 → 구분자 분할
 * → 섹션 인식(르방 빌드/본반죽/공정) → 재료 분류.
 */

export interface ParsedRecipeText {
  name: string | null;
  input: DoughInput;
  /** 재료로 인식된 줄 수 — 0이면 인식 실패로 판단 */
  matchedLineCount: number;
  /** 르방 수분율을 텍스트가 직접 밝혔는지(30~150%, 리퀴드/뒤흐 키워드, 풀리시·비가) — 기본값·빌드 섹션 추정은 false */
  levainHydrationExplicit: boolean;
  /** 공정(만드는 법) 머리글부터 끝까지의 원문 — 레시피 노트로 저장한다. 없으면 null */
  methodNote: string | null;
  /** 분량 표기("2개 분량", "2 loaves", 배합표의 "분할 2개 — 개당")에서 읽은 분할 개수. 없으면 null */
  pieces: number | null;
}

/** pct: %, mass: 무게 단위(g로 환산), measure: 컵·스푼·개수(그램이 아님), bare: 단위 없음 */
type NumberKind = 'pct' | 'mass' | 'measure' | 'bare';

interface NumberToken {
  value: number;
  kind: NumberKind;
}

/** 단위별 분류·g 환산 계수 — 표에 없는 단위(컵·스푼·개수)는 measure */
const UNITS: Record<string, [NumberKind, number]> = {
  '%': ['pct', 1],
  kg: ['mass', 1000],
  '㎏': ['mass', 1000],
  키로: ['mass', 1000],
  킬로: ['mass', 1000],
  g: ['mass', 1],
  gr: ['mass', 1],
  gram: ['mass', 1],
  grams: ['mass', 1],
  gramme: ['mass', 1],
  grammes: ['mass', 1],
  그램: ['mass', 1],
  ml: ['mass', 1],
  oz: ['mass', 28.349523125],
  ounce: ['mass', 28.349523125],
  ounces: ['mass', 28.349523125],
  lb: ['mass', 453.59237],
  lbs: ['mass', 453.59237],
  pound: ['mass', 453.59237],
  pounds: ['mass', 453.59237],
};

const KG_UNITS = new Set(['kg', '㎏', '키로', '킬로']);
const LB_UNITS = new Set(['lb', 'lbs', 'pound', 'pounds']);
const OZ_UNITS = new Set(['oz', 'ounce', 'ounces']);

/**
 * 1: 분수("1/2", "3 3/4") — 두 자리까지만, "350/370g" 같은 범위·두 배합 표기는 분수가 아니다
 * 2: 수 — 천 단위 구분은 쉼표·NBSP류 공백, 일반 공백은 무게 단위가 뒤따르고 앞자리가 한 자리일 때만
 *    ("1 000 g" — "type 65 500 g"·"Farine 100 500 g"의 앞 수는 별개)
 * 3: 단위 — 단어 중간("500g을", "gâteau")은 단위가 아니다
 */
const NUMBER_PATTERN =
  /(?:^|[^A-Za-z0-9])(?:((?:[0-9]+[ \t]+)?[0-9]{1,2}\/[0-9]{1,2}(?![0-9]))|([1-9](?:[ \u00A0\u202F\u2009][0-9]{3})+(?=[ \t\u00A0\u202F\u2009]*(?:kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml)(?![\p{L}\p{M}\p{N}_]))|[0-9]{1,3}(?:[\u00A0\u202F\u2009][0-9]{3})+|[0-9]+(?:,[0-9]{3})*(?:[.,][0-9]+)?))(?:[ \t\u00A0\u202F\u2009]*(%|(?:kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml|oz|ounces?|lbs?|pounds?|cups?|컵|tsp|tbsp|teaspoons?|tablespoons?|큰술|작은술|티스푼|개|덩어리|덩이|인분|판|배합|loaf|loaves|servings?|large|medium|small)(?![\p{L}\p{M}\p{N}_])))?/giu;

/**
 * 줄 단위 숫자 토큰.
 * "T65"처럼 영문자에 붙은 숫자는 양이 아니므로 제외 — 경계 문자를 함께 매칭한다.
 * 단위: % 는 수분율, kg류·oz·lb 는 g로 환산, 컵·스푼·개수·배합("1배합")은 그램이 아니다.
 */
function numberTokens(line: string): NumberToken[] {
  const tokens: NumberToken[] = [];
  // "1 lb 2 oz"는 한 수량 — lb 바로 뒤(공백 하나)의 oz는 앞 토큰에 더한다
  let lbEnd = -1;
  for (const match of line.matchAll(NUMBER_PATTERN)) {
    const unit = match[3]?.toLowerCase();
    let v: number;
    if (match[1] !== undefined) {
      const f = /^(?:([0-9]+)[ \t]+)?([0-9]+)\/([0-9]+)$/u.exec(match[1]);
      if (!f || Number(f[3]) === 0) continue;
      v = Number(f[1] ?? 0) + Number(f[2]) / Number(f[3]);
    } else {
      let raw = match[2].replace(/[ \u00A0\u202F\u2009]/gu, '');
      const isKg = unit !== undefined && KG_UNITS.has(unit);
      if (isKg && /^[0-9]{1,3},[0-9]{3}$/u.test(raw)) {
        // 프랑스식 소수 쉼표 — "0,700 kg"·"1,000 kg"은 1000배가 아니다.
        // 단위 없는 "0,700"은 kg 열 표("1,000 / 0,700")와 같은 배율이 되도록 천 단위로 둔다
        raw = raw.replace(/,/gu, '.');
      } else {
        // 천 단위 쉼표 제거 (쉼표 뒤 3자리), 남은 쉼표는 소수점으로
        raw = raw.replace(/,(?=[0-9]{3}(\D|$))/gu, '').replace(/,/gu, '.');
      }
      v = Number(raw);
    }
    const [kind, factor]: [NumberKind, number] =
      unit === undefined ? ['bare', 1] : (UNITS[unit] ?? ['measure', 1]);
    v *= factor;
    if (!Number.isFinite(v)) continue;
    if (unit !== undefined && OZ_UNITS.has(unit) && match.index === lbEnd && /^\s/u.test(match[0])) {
      tokens[tokens.length - 1].value += v;
      lbEnd = -1;
      continue;
    }
    tokens.push({ value: v, kind });
    lbEnd = unit !== undefined && LB_UNITS.has(unit) ? match.index + match[0].length : -1;
  }
  return tokens;
}

/**
 * 줄의 그램 수량 — 괄호 밖 무게 단위 → 전체 무게 단위 → 괄호 밖 단위 없는 수 → 전체 단위 없는 수 순.
 * 괄호 안 부연("500g (강력 400 + 통밀 100)")이 그램을 가리지 않고,
 * "1 1/2 cups (340g)"에서는 컵 수가 아니라 괄호 안 340g을 쓴다.
 * 같은 그룹에 수가 2개 이상이고 '+'가 있으면 합산("물 100g + 50g"), 아니면 마지막 값.
 */
function pickGrams(line: string): number | undefined {
  const outer = line.replace(/\([^)]*\)/gu, ' ');
  const outerTokens = numberTokens(outer);
  const allTokens = numberTokens(line);
  const groups: [NumberToken[], string][] = [
    [outerTokens.filter((t) => t.kind === 'mass'), outer],
    [allTokens.filter((t) => t.kind === 'mass'), line],
    [outerTokens.filter((t) => t.kind === 'bare'), outer],
    [allTokens.filter((t) => t.kind === 'bare'), line],
  ];
  for (const [tokens, source] of groups) {
    if (tokens.length === 0) continue;
    if (tokens.length >= 2 && source.includes('+')) {
      return tokens.reduce((a, t) => a + t.value, 0);
    }
    return tokens[tokens.length - 1].value;
  }
  return undefined;
}

function hasAmount(tokens: NumberToken[]): boolean {
  return tokens.some((t) => t.kind === 'mass' || t.kind === 'bare');
}

function contains(line: string, keywords: string[]): boolean {
  const lower = line.toLowerCase();
  return keywords.some((k) => lower.includes(k.toLowerCase()));
}

/**
 * 단어 경계 매칭 — Swift(ICU)의 \b는 한글·악센트 문자도 단어 문자로 취급하므로
 * JS의 ASCII \b 대신 유니코드 lookaround로 같은 의미를 구현한다.
 * (예: "lait fermenté"의 ferment는 단어 경계가 아니다)
 */
function containsWord(line: string, word: string): boolean {
  return new RegExp(`(?<![\\p{L}\\p{M}\\p{N}_])${word}(?![\\p{L}\\p{M}\\p{N}_])`, 'iu').test(line);
}

function matchesFlour(line: string): boolean {
  // "코코아가루"·"시나몬가루"는 가루지만 밀가루가 아니다
  if (contains(line, ['코코아', '카카오', '시나몬', '계피', '말차', '녹차', '커피'])) return false;
  // T45/T65/T110 … — "밀T65"처럼 문자가 붙으면 매칭하지 않는다 (ICU \b 의미)
  if (/(?<![\p{L}\p{M}\p{N}_])t[0-9]{2,3}(?![\p{L}\p{M}\p{N}_])/iu.test(line)) return true;
  return contains(line, [
    '밀가루', '가루', '강력', '중력', '박력', '호밀', '통밀', '스펠트', '세몰리나', '듀럼',
    '트레디션', 'flour', 'farine', 'rye', 'wheat', 'spelt', 'semolina', 'durum',
    'tradition', 'grau', '메밀', '옥수수가루',
  ]);
}

const POOLISH_KEYWORDS = ['풀리시', '풀리쉬', '폴리쉬', '폴리시', 'poolish'];

const LEVAIN_KEYWORDS = [
  '르방', 'levain', '스타터', 'starter', '발효종', '사전반죽', 'biga', ...POOLISH_KEYWORDS,
];

/**
 * 비가(biga) — '비가'는 흔한 낱말("비가 와서 …", "비가 3일째 …")이라 줄 머리에서 양(숫자 + 단위 또는
 * 숫자만)·괄호·쌍점·'만들기'가 뒤따르거나 그 낱말만 있을 때만 발효종으로 본다
 */
function matchesBiga(line: string): boolean {
  return (
    contains(line, ['biga']) ||
    /^[^\p{L}\p{N}]*비가(?=[ \t]*(?:[(:]|만들기|$|[0-9][0-9.,]*[ \t]*(?:%|kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml|oz|ounces?|lbs?|pounds?)?(?![\p{L}\p{N}])))/iu.test(
      line,
    )
  );
}

/** 르방(사전발효종) 줄·이름 — '르뱅쿠키'는 과자 이름, 'leavening'은 팽창제라 제외 */
function matchesLevain(line: string): boolean {
  return (
    contains(line, LEVAIN_KEYWORDS) ||
    matchesBiga(line) ||
    containsWord(line, 'ferment') ||
    containsWord(line, 'leaven') ||
    /르뱅(?!\s*쿠키)/u.test(line)
  );
}

/** 르방 타입 낱말이 밝힌 수분율 — 리퀴드 100%, 뒤흐 50% */
function typeHydration(line: string): number | undefined {
  if (contains(line, ['리퀴드', 'liquide', 'liquid'])) return 1.0;
  if (contains(line, ['뒤흐', '뒤르', '듀르', '스티프', 'stiff']) || containsWord(line, 'dur')) return 0.5;
  return undefined;
}

/** 수분율을 밝히지 않은 풀리시·비가의 관례 수분율 — 풀리시 100%, 비가 50% */
function prefermentHydration(line: string): number | undefined {
  if (contains(line, POOLISH_KEYWORDS)) return 1.0;
  if (matchesBiga(line)) return 0.5;
  return undefined;
}

/** 물 — 물엿·시럽과 '물'이 들어간 다른 단어(곡물·식물성 …)는 제외, eau는 단어 단위(gâteau 방지) */
function matchesWater(line: string): boolean {
  return (
    (contains(line, ['물', 'water']) &&
      !contains(line, ['물엿', '시럽', 'syrup', '곡물', '식물성', '동물성', '해산물'])) ||
    containsWord(line, 'eau')
  );
}

function matchesSalt(line: string): boolean {
  return contains(line, ['소금', '천일염', '소곰']) || containsWord(line, 'salt') || containsWord(line, 'sel');
}

const BASSINAGE_KEYWORDS = ['바시나주', '바시나쥬', 'bassinage', '조절수', '조정수'];
const MILK_KEYWORDS = ['우유', 'milk', 'lait'];
const EGG_KEYWORDS = ['계란', '달걀', '전란', 'egg', 'oeuf', 'œuf'];

// ── 전처리 ──────────────────────────────────────────────────────────

/**
 * SNS 표기 제거 — @멘션은 재료 이름이 아니고, #해시태그는 잡음이다 ("@75%"처럼 숫자뿐이면 멘션이 아니다).
 * 키캡 번호("1️⃣ 르방 만들기", 🔟)는 섹션·단계 번호라 수량이 아니다
 */
function stripSocialTokens(line: string): string {
  return line
    // 글자·숫자에 붙은 VS16과 바탕 없는 키캡 테두리("소금\u{FE0F}", "20\u{FE0F}g") — iOS는 앞 글자와 한 자소로 묶어
    // 키워드·숫자를 놓친다. 키캡(1️⃣)은 남긴다
    .replace(/(?<![\p{Extended_Pictographic}0-9#*]|[0-9#*]\u{FE0F})[\u{FE0F}\u{20E3}]|(?<=[0-9])\u{FE0F}(?!\u{20E3})/gu, '')
    // 걷어낸 자리가 분해 한글 자모 사이였으면 다시 합친다 (iOS는 정준 동등 비교라 이미 맞춘다)
    .normalize('NFC')
    .replace(/(?:[0-9#*]\u{FE0F}?\u{20E3}|\u{1F51F}\u{FE0F}?)[.)]?[ \t]*/gu, '')
    .replace(/@(?=[A-Za-z0-9_.]*[A-Za-z_])[A-Za-z0-9_.]+/gu, '')
    .replace(/#\S+/gu, '');
}

/** Swift CharacterSet.newlines와 동일한 줄 분리 (U+2028/2029, NEL, 단독 \r 포함) */
const NEWLINES = /\r\n|[\n\r\v\f\u0085\u2028\u2029]/;

/**
 * NFC 정규화 + 폭 없는 공백(U+200B)·BOM(U+FEFF) 제거 — 두 글자는 웹(trim·\s)과 iOS(CharacterSet.whitespaces)가
 * 공백으로 보는지가 서로 반대라, 그것만 든 줄(편집기가 빈 문단에 넣는다)을 한쪽만 빈 줄로 본다.
 * 로마자·숫자 옆이면 띄어쓰기 대신 쓴 것으로 보고 공백으로 바꾼다("10g⟨U+200B⟩salt", "water⟨U+200B⟩300g") —
 * 수 안("3⟨U+200B⟩50g")과 한글 낱말 안("강⟨U+200B⟩력분")은 그냥 붙인다
 */
function normalizeText(text: string): string {
  return text
    .normalize('NFC')
    .replace(/(?<=[0-9])[\u200B\uFEFF]+(?=[0-9])/gu, '')
    .replace(/(?<=[A-Za-z0-9])[\u200B\uFEFF]+(?=[\p{L}\p{N}])|(?<=[\p{L}\p{N}])[\u200B\uFEFF]+(?=[A-Za-z0-9])/gu, ' ')
    .replace(/[\u200B\uFEFF]/gu, '');
}

/**
 * 파싱 전 전체 텍스트 정리 (NFC 정규화 — iOS localizedCaseInsensitiveContains의 정준 동등성 대응).
 * 앱 배합표의 제목 줄과 재료 행은 이름을 그대로 돌려줘야 하므로("캉파뉴 #2") SNS 토큰을 걷지 않는다
 */
export function cleanForParsing(text: string): string {
  let prefix: string | null = null;
  return normalizeText(text)
    .split(NEWLINES)
    .map((l) => {
      const title = APP_FICHE_TITLE.exec(l);
      if (title) {
        prefix = title[1];
        return l;
      }
      return prefix !== null && ficheRow(l, prefix) ? l : stripSocialTokens(l);
    })
    .join('\n');
}

/**
 * 온도 표기 제거 — "물 350g (30°C)"·"물 350g 30도" 같은 줄이 오염되지 않도록
 * 괄호 안 온도와 "30°C"/"30℃"/"30도"/"450 degrees" 토큰을 걷어낸다
 * ("도" 뒤에 글자가 이어지면(포도·도우 등) 매칭하지 않는다 — 조사 "230도에서"·"250도로"·"24도쯤에서"·"30도가"는 온도다).
 * 범위("24-25도씨", "24~25℃")는 앞 수까지 지운다 — 대시는 붙여 쓴 것만 (시간 범위와 같은 규칙).
 * 도 기호 없는 "230C"·"450 F"는 두세 자리 수 + 대문자이고, at·to 뒤이거나 줄 끝·구두점·for/until 앞일 때만 온도로 본다 —
 * "12 C bread flour"의 C는 컵, "200 c.c."는 부피다
 */
function stripTemperatures(line: string): string {
  return line
    .replace(/\([^)]*(?:°|℃|온도|[0-9][ \t]*도)[^)]*\)/g, '')
    .replace(
      /(?:[0-9]+(?:[.,][0-9]+)?(?:[ \t]*(?:°[CcFf]?|℃|도))?(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]+(?:[.,][0-9]+)?[ \t]*(?:°[CcFf]?|℃|도씨?(?:쯤|정도|에서는|에서|에선|에는|에|로는|로|까지|부터|보다|의|가|는|를|이상|이하|면)*(?![가-힣A-Za-z]))/g,
      '',
    )
    .replace(/[0-9]+(?:[.,][0-9]+)?[ \t]*(?:degrees?|degrés?)(?:[ \t]*[CF])?(?![A-Za-z])/gi, '')
    .replace(
      /(?<![A-Za-z0-9.,])(?:[0-9]{2,3}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{2,3}[ \t]?[CF](?![A-Za-z0-9])(?:(?<=(?:[Aa][Tt]|[Tt][Oo]|@)[ \t][0-9~〜～–\- \t]{2,10}[CF])|(?=[ \t]*(?:$|[,.;:)]|(?:for|until|and|with|then|fan|convection)(?![A-Za-z]))))/g,
      '',
    );
}

/**
 * 시간·차수 표기 제거 — "실온 6시간 발효", "30분 휴지", "Pointage 3h30", "Apprêt 1 h 15", "1차 발효 3~4시간", "3회 폴딩" 같은 줄의 숫자가
 * 그램으로 합산되지 않도록 한다 (르방 빌드 섹션에서 특히 치명적). 범위("3~4시간", "3-4 hours" — 대시는 붙여 쓴 것만)는 앞 수까지 지운다.
 * 숫자가 앞서는 재료("50 초코칩", "20 분유", "4분할")는 시간이 아니고,
 * 차·회·번·단(믹서 "1단")·세트 뒤에 다른 글자가 붙으면("1회분", "번데기", "1단계") 차수가 아니다.
 */
function stripDurations(line: string): string {
  return line
    .replace(
      /(?:[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]+(?:[.,][0-9]+)?[ \t]*(?:시간|분(?!유|당|말|할)|초(?!코|콜)|hours?|hrs?|heures?|h(?:[ \t]?[0-5][0-9](?![0-9]))?|minutes?|mins?|mn|seconds?|secs?)(?![A-Za-z])/giu,
      '',
    )
    // 시각 — "르방 (전날 밤 10시)", "본반죽 (아침 8시 반)", "Levain (10 p.m.)" (머리글의 시각을 재료 양으로 읽지 않게)
    .replace(
      /(?<![0-9.,:])[0-9]{1,2}(?::[0-5][0-9])?[ \t]*(?:시(?:[ \t]*반)?(?=[^가-힣]|$|에|부터|까지|쯤|경|께)|[ap]\.?m\.?(?![\p{L}\p{N}]))/giu,
      '',
    )
    .replace(
      /(?<![0-9.,])(?:[0-9]{1,2}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{1,2}[ \t]*(?:차|회차?|번째?|단|세트)(?=[^가-힣A-Za-z0-9]|$|발효|반죽|폴딩|접기|펀칭|성형|휴지|믹싱|오토리즈)/gu,
      '',
    )
    // 횟수 — "Stretch and fold 3 times", "4 sets of folds", "3 fois" (시각 "14:30 fold"의 분은 횟수가 아니다)
    .replace(
      /(?<![0-9.,:])(?:[0-9]{1,2}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{1,2}(?:[.,][0-9])?[ \t]*(?:times?|sets?|folds?|turns?|rounds?|fois|rabats?|tours?)(?![\p{L}\p{N}])/giu,
      '',
    );
}

/**
 * 한 줄에 여러 재료를 쓰는 표기("강력분 500 / 물 350 / 소금 10") 분할.
 * 그램 수량을 가진 조각이 2개 이상일 때만 분할을 채택한다 —
 * "밀가루(강력/T65) 500g" 같은 줄은 그대로 둔다. 분수(1/2)의 /는 구분자가 아니다.
 */
function splitSegments(line: string): string[] {
  let work = line.replace(/,(?=\s)/g, '⎮');
  work = work.replace(/(?<![0-9])\/|\/(?![0-9])/g, '⎮');
  for (const sep of ['|', '·', '•', ';']) {
    work = work.split(sep).join('⎮');
  }
  const parts = work.split('⎮');
  if (parts.length <= 1) return [line];
  const numeric = parts.filter((p) => hasAmount(numberTokens(p)));
  return numeric.length >= 2 ? parts : [line];
}

/**
 * 앱 배합표의 르방 속 밀가루·물 행("  ↳ 속 밀가루  100.0 g  (PFF 9.1%)", "↳ Flour in levain …") —
 * 르방 무게에 이미 들어 있다. OCR이 화살표를 놓쳐도 앱 라벨(Localization의 속 밀가루·속 물, 옛 영문
 * "Flour inside" 포함)로 알아본다
 */
function isLevainBreakdownRow(line: string): boolean {
  const t = line.trim();
  return (
    t.startsWith('↳') ||
    /(?<!\p{L})속\s*(?:밀가루|물)(?!\p{L})|(?<!\p{L})(?:flour|water)\s+in(?:side|\s+levain)(?!\p{L})/iu.test(
      t.replace(/\([^)]*\)/gu, ' '),
    )
  );
}

/**
 * 조리 문장 — 무게 단위 없이 맨 숫자만 남은 줄이 조리 동사로 시작하거나("Shape into 2 boules",
 * "Preheat Dutch oven to 500", "Enfournez 25") 조리 낱말 바로 뒤가 수이거나("오븐 250", "폴딩 3", "Oven 450") 조리 서술어로
 * 끝나면("오븐 250 예열") 재료가 아니다. 줄 안 어디에나 있는 낱말로는 보지 않는다 —
 * "Oven-dried tomatoes 50"·"오븐에 구운 호두 80"·"접기용 버터 250"은 재료다
 */
const METHOD_LEAD =
  /^(?:(?:then|and|next|now|finally)[ \t]+)?(?:bake|preheat|heat|shape|score|stretch|fold|knead|proof|add|mix|combine|rest|let|cover|uncover|place|transfer|remove|turn|reduce|lower|cool(?!,?(?:[ \t\u00A0\u202F\u3000]+(?!(?:of|for|the|your|a|an|down|to|in|at|with)(?![\p{L}\p{N}]))\p{L}+){0,2}?[ \t\u00A0\u202F\u3000]+(?:water|milk|butter)(?![\p{L}\p{N}]))|dissolve|autolyse|bulk|refrigerate|retard|steam|slash|use|préchauff(?:er|ez)|enfourn(?:er|ez)|cuire|cuisson|façonn(?:er|ez)|laiss(?:er|ez)|ajout(?:er|ez)|mélang(?:er|ez)|four|vitesse)(?![\p{L}\p{N}-])/iu;
const METHOD_LEAD_KO = /^(?:오븐|예열|굽기|폴딩|접기|스팀)(?:은|는|을|를|이|가|도)?[^\p{L}\p{N}]*[0-9]/u;
/** 오븐 낱말 바로 뒤가 수인 줄 — "Oven 450", "Dutch oven 475, lid on 20" */
const METHOD_NOUN = /^(?:(?:dutch|the)[ \t]+)?oven[^\p{L}\p{N}]*[0-9]/iu;
/**
 * temp/temperature가 든 줄 — "Dough temp 78", "Water temp 30", "Keeps 3 days at room temperature" (줄 어디서나 본다).
 * 뒤에 재료 낱말이 오면("Room temp water 325", "Room temp. whole milk 320", "Room temperature unsalted butter 50")
 * 재료를 꾸미는 말이다
 */
const METHOD_TEMP =
  /(?<![\p{L}\p{N}])temp(?:erature)?(?![\p{L}\p{N}])(?!\.?(?:[ \t\u00A0\u202F\u3000]+(?!(?:of|for|the|your|a|an|down|to|in|at|with)(?![\p{L}\p{N}]))\p{L}+){0,2}?[ \t\u00A0\u202F\u3000]+(?:water|butter(?:milk)?|milk|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}]))/iu;
/**
 * "room temp(erature)" — 재료 낱말 뒤에 양이 오거나("Water at room temp 330", "Milk, room temperature 200") 양이 줄 맨 앞에서
 * 재료 낱말을 꾸미면("330 water, room temp", "2 eggs, room temperature") 재료 줄이다.
 * "Keep the levain at room temp (24-26)"처럼 재료 낱말과 (괄호 밖) 양이 이어지지 않으면 온도 줄
 */
const ROOM_TEMP = /(?<![\p{L}\p{N}])room[ \t\u00A0\u202F\u3000-]+temp(?:erature)?(?![\p{L}\p{N}])/iu;
const TEMPERED_INGREDIENT =
  /(?<![\p{L}\p{N}])(?:water|milk|butter(?:milk)?|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}]).*?[0-9]|^[0-9][^\p{L}]*(?:\p{L}+[ \t]+){0,2}?(?:water|milk|butter(?:milk)?|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}])/iu;
const METHOD_TAIL = /(?:굽기|굽는다|굽습니다|구워요?|굽고|예열(?:하기|한다|해요)?|접기|폴딩)[^\p{L}\p{N}]*$/u;
/** 굽기 단계 머리 — 이 줄의 물은 스팀용이지 배합이 아니다 ("Preheat oven 250, pour boiling water 200 into tray", "오븐 250 예열, 끓는 물 200 붓기") */
const BAKE_LEAD =
  /^(?:(?:then|and|next|now|finally)[ \t]+)?(?:bake|preheat|steam|préchauff(?:er|ez)|enfourn(?:er|ez)|cuire|cuisson|four|(?:(?:dutch|the)[ \t]+)?oven)(?![\p{L}\p{N}-])|^(?:오븐|예열|굽기|스팀)/iu;

/** 분량 줄 머리 — "Serves 8", "Makes 12 rolls", "Yield: 2", "Makes 100 g levain", "Pour 2 pains" */
const YIELD_LEAD =
  /^(?:serves?|servings?|yields?|makes?|portions?)(?![\p{L}\p{N}])|^pour[ \t]+[0-9]+[ \t]+(?:pains?|personnes?|baguettes?|pièces?|parts?)(?![\p{L}\p{N}])/iu;

/**
 * 분량 머리 + 쌍점 — "Makes 2 loaves: …", "Pour 2 pains : …", "Yield: 2 loaves: …", "Makes 2 loaves — 900 g each: …"
 * (쌍점 앞에 수가 있을 때만)
 */
const YIELD_COLON =
  /^[^\p{L}\p{N}]*(?:(?:serves?|servings?|yields?|makes?|portions?)(?![\p{L}\p{N}])(?:[ \t]*:)?[^:]*[0-9][^:]*|pour[ \t]+[0-9]+[ \t]+(?:pains?|personnes?|baguettes?|pièces?|parts?)(?![\p{L}\p{N}])[^:]*):[ \t]*/iu;
/**
 * 분량 머리 + 줄표 — "Makes 2 loaves – …", "Serves 8 - …" (쌍점이 없을 때. 줄표는 엔·엠 대시, 붙임표는 앞에 공백이
 * 있을 때 — "2-3 loaves"는 구분이 아니다)
 */
const YIELD_DASH =
  /^[^\p{L}\p{N}]*(?:(?:serves?|servings?|yields?|makes?|portions?)(?![\p{L}\p{N}])(?:[ \t]*:)?[^:–—]*?[0-9][^:–—]*?|pour[ \t]+[0-9]+[ \t]+(?:pains?|personnes?|baguettes?|pièces?|parts?)(?![\p{L}\p{N}])[^:–—]*?)(?:[ \t]*[:–—]|[ \t]+-)[ \t]*/iu;

/** 양이 적힌 밀가루·물·소금·르방 조각인가 — 조리 줄·분량 줄에 이어 쓴 배합을 알아보는 데 쓴다 */
function isCoreIngredient(part: string): boolean {
  const grams = pickGrams(part);
  return (
    grams !== undefined &&
    grams > 0 &&
    (matchesFlour(part) || matchesWater(part) || matchesSalt(part) || matchesLevain(part))
  );
}

/** 분량 줄에서 개당·반죽 전체 무게를 가리키는 낱말 — "900 g each", "1800 g dough", "1.8 kg total" */
const YIELD_WEIGHT_WORD = /(?<![\p{L}\p{N}])(?:each|dough|total|chacun|pâte)(?![\p{L}\p{N}])/iu;

/**
 * 분량 머리 뒤에 배합을 이어 쓴 줄("Makes 2 loaves: 1000g flour, 700g water, …", "Makes 12 rolls: 500g flour, 300g milk, …")은
 * 머리만 뗀다 — 줄을 통째로 분량 줄로 거르면 첫 재료가 빠진다. 구분 뒤에 밀가루·물·소금·르방이 하나 이상, 무게가 적힌
 * 재료가 둘 이상 있어야 배합이다. 아니면 요약이라("Yield: 2", "Makes 2: 900 g each",
 * "Makes 1 loaf – 500 g flour, 70% hydration") 그대로
 */
function stripYieldLead(line: string): string {
  for (const re of [YIELD_COLON, YIELD_DASH]) {
    const m = re.exec(line);
    if (!m) continue;
    const rest = line.slice(m[0].length);
    const segs = splitSegments(rest);
    const weighed = segs.filter(
      (p) => isCoreIngredient(p) || ((pickGrams(p) ?? 0) > 0 && !YIELD_WEIGHT_WORD.test(p)),
    );
    if (segs.some(isCoreIngredient) && weighed.length >= 2) return rest;
  }
  return line;
}

/** 무게 단위 없이 맨 숫자만 남은 조리 문장인가 (온도·시간·횟수는 이미 걷힌 줄) */
function isMethodSentence(line: string): boolean {
  const t = line.trim();
  const tokens = numberTokens(t);
  if (tokens.some((k) => k.kind === 'mass') || !tokens.some((k) => k.kind === 'bare')) return false;
  const lead = stripLeadingSymbols(t.replace(/\([^)]*\)/gu, ' '));
  return (
    METHOD_LEAD.test(lead) ||
    METHOD_LEAD_KO.test(lead) ||
    METHOD_NOUN.test(lead) ||
    (METHOD_TEMP.test(lead) && !(ROOM_TEMP.test(lead) && TEMPERED_INGREDIENT.test(lead))) ||
    // 괄호 속 메모("호두 80 (10분 굽기)")의 서술어는 재료 줄을 지우지 않는다 — 괄호 밖에 글자가 없으면
    // ("230 (20분 굽기)") 괄호 속 서술어로 본다
    METHOD_TAIL.test(lead) ||
    (!/\p{L}/u.test(lead) && METHOD_TAIL.test(t)) ||
    t.includes('온도')
  );
}

/**
 * 재료가 아닌 줄 (헤더·합계 등).
 * 수분율/hydration/온도는 무게 단위가 붙은 양이 함께 있으면 재료 줄이므로 거르지 않는다
 * (단위 없는 수만 있는 온도 줄은 isMethodSentence가 거른다).
 */
function shouldSkip(line: string): boolean {
  const t = line.trim();
  if (t === '') return true;
  if (isLevainBreakdownRow(t)) return true;
  // 합계 표기는 괄호 밖·머리 기호("- ", "• ") 뒤에서 본다 — "물 700g (총 수분율 75%)"는 재료 줄.
  // 괄호 밖에 양이 없으면("재료 (총 960g)"·"(합계 960g)") 괄호 안까지 본다
  let outer = t.replace(/\([^)]*\)/gu, ' ');
  if (!/\p{L}/u.test(outer) || !hasAmount(numberTokens(outer))) outer = t.replace(/[()]/gu, ' ');
  outer = outer.replace(/^[^\p{L}\p{N}]+/u, '');
  if (/(?<![가-힣A-Za-z0-9])총|총\s*(?:계|량|중량|무게)|합\s*계|^계(?![가-힣A-Za-z0-9])/u.test(outer)) {
    return true;
  }
  if (
    !matchesLevain(outer) &&
    /전체\s*반죽|반죽\s*(?:무게|중량)|분할|(?<!\p{L})divide(?!\p{L})/iu.test(outer)
  ) {
    return true;
  }
  if (contains(outer, ['total', '재 료', '베이커', 'baker'])) return true;
  // "수분율 75%" 같은 통계·표기 줄 — 통계 낱말 말고 다른 글자가 남으면("75% Hydration Sourdough") 제목일 수 있다.
  // 온도 줄("반죽 온도 24℃")은 글자가 남아도 통계 줄이다
  if (
    !hasAmount(numberTokens(t)) &&
    (contains(t, ['온도']) ||
      (contains(t, ['수분율', 'hydration', 'hydratation', 'PFF']) &&
        t.replace(
          /수분율|hydration|hydratation|levain|르방|르뱅|리퀴드|liquide|뒤흐|dur|스타터|starter|발효종|사전반죽|풀리시|풀리쉬|폴리쉬|폴리시|poolish|biga|비가|pff|반죽|dough|재료|ingredients?|[^\p{L}]/giu,
          '',
        ) === ''))
  ) {
    return true;
  }
  // "물 340g에 르방을 풀어주세요" 같은 서술문 — 합계 판정처럼 괄호 밖에서 본다.
  // "물 350g (나눠 넣습니다)"의 괄호 속 메모는 재료 줄을 지우지 않는다
  if (/(하세요|해주세요|주세요|해 주세요|니다)/u.test(outer)) return true;
  // "양 (g)" / "g" 같은 표 헤더
  if (/^(재\s*료|양|무게|amount|quantity|ingr)[^0-9]*$/i.test(t)) return true;
  // 분량 줄("Serves 8", "Makes 100 g levain")과 무게 단위가 없는 조리 문장("Shape into 2 boules", "오븐 250 예열")
  if (YIELD_LEAD.test(outer)) return true;
  if (isMethodSentence(t)) return true;
  return false;
}

const NAME_TRIM = ' \t\u00A0\u202F\u2009:·.-—|';

/** 숫자·단위를 걷어낸 재료 이름 */
function ingredientName(line: string): string {
  let s = line.replace(
    /(?<![A-Za-z0-9])(?:[0-9]+[ \t]+)?[0-9]+(?:\/[0-9]+|(?:[ \u00A0\u202F\u2009][0-9]{3})*(?:[.,][0-9]+)?)[ \t\u00A0\u202F\u2009]*(?:%|(?:kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml|oz|ounces?|lbs?|pounds?|cups?|컵|tsp|tbsp|teaspoons?|tablespoons?|큰술|작은술|티스푼|개|덩어리|덩이|인분|판|배합|loaf|loaves|servings?|large|medium|small)(?![\p{L}\p{M}\p{N}_]))?/giu,
    '',
  );
  s = s.replace(/\([ \t]*\)/g, '');
  s = stripLeadingSymbols(s);
  return trimCharacters(s, NAME_TRIM);
}

/**
 * 재료 이름 — 앱 배합표 행은 두 칸 띄운 그램 앞까지라("Tipo 00  400.0 g  (40.0%)") 이름 속 단독 숫자를 양으로
 * 걷어내지 않는다. 두 칸 구분이 없으면(OCR·손으로 고친 줄) 일반 규칙
 */
function rowName(line: string, fiche: boolean): string {
  const m = fiche ? /^.*?[^ \t](?=[ \t]{2,}[0-9])/u.exec(line) : null;
  return m ? trimCharacters(stripLeadingSymbols(m[0]), NAME_TRIM) : ingredientName(line);
}

function trimCharacters(s: string, chars: string): string {
  const set = new Set(chars);
  let start = 0;
  let end = s.length;
  while (start < end && set.has(s[start])) start++;
  while (end > start && set.has(s[end - 1])) end--;
  return s.slice(start, end);
}

/**
 * 제목 후보에서 "G." "1)" 같은 머리 기호와 앱 배합표 제목 줄의 꾸밈("〔캉파뉴〕 fiche technique") 제거.
 * 마침표 바로 뒤에 숫자가 오면 머리 기호가 아니라 소수다 — "7.5g salt"의 "7."을 떼면 소금 5g이 된다
 */
function cleanTitle(line: string): string {
  return line
    .trim()
    .replace(/^[A-Za-z0-9]{1,3}(?:\.(?![0-9])|\))[ \t]*/, '')
    // 단계 표기("Step 2: add water", "Étape 1 —", "2단계.")의 번호는 양이 아니다
    .replace(/^(?:(?:step|étape|etape)[ \t]*[0-9]{1,2}|[0-9]{1,2}[ \t]*단계)[ \t]*[:.)–—-]?[ \t]*/iu, '')
    .replace(/[〔〕【】「」]/gu, '')
    .replace(/[ \t]*fiche[ \t]+technique[ \t]*$/iu, '')
    .trim();
}

/** 줄 머리의 이모지·글머리표("🍞 ", "▪️", "• ", "✔️ ") — 여는 괄호는 남긴다 */
function stripLeadingSymbols(s: string): string {
  return s.replace(/^[^\p{L}\p{N}(]+/u, '');
}

/** 제목 후보에서 걷어낼 분량 괄호 하나 — "무화과 호두 캄파뉴 (2개 분량)", "캄파뉴 (2개)" */
const COUNT_PARENTHETICAL = /\([^)]*(?:분량|인분|개|판|덩어리|덩이|loaf|loaves|servings?)[^)]*\)/iu;

/**
 * 재료보다 앞선, 그램 없는 줄이 레시피 이름이면 그 이름, 아니면 null.
 * % 표기만 있는 줄("캉파뉴 75%")도 이름이 된다
 */
function titleCandidate(line: string): string | null {
  const s = COUNT_PARENTHETICAL.test(line)
    ? line.replace(COUNT_PARENTHETICAL, ' ').replace(/[ \t]{2,}/g, ' ')
    : line;
  const tokens = numberTokens(s);
  if (!tokens.every((t) => t.kind === 'pct')) return null;
  const t = stripLeadingSymbols(cleanTitle(s));
  if (graphemeCount(t) < 2) return null;
  // 베이커스 % 표의 재료 한 줄("강력분 100%", "르방 20%")은 이름이 아니다
  if (tokens.length > 0) {
    const rest = ingredientName(t)
      .replace(/(?<!\p{L})(?:liquide|dur|리퀴드|뒤흐)(?!\p{L})/giu, '')
      .trim();
    // 글자 없이 %만 남은 줄("75%", "(75%)")은 이름이 아니다
    if (!/\p{L}/u.test(rest)) return null;
    if (
      !/\s/u.test(rest) &&
      (matchesFlour(rest) || matchesLevain(rest) || matchesWater(rest) || matchesSalt(rest))
    ) {
      return null;
    }
  }
  // "…레시피 공유해요 🙌" 같은 서술문은 이름이 아니다 — 끝의 이모지·문장부호를 걷어내고 본다
  const end = t.replace(/[^\p{L}\p{N}!?]+$/u, '');
  if (isChatty(end)) return null;
  // 주소가 든 줄(앱 공유 텍스트의 끝줄 "— Doughmetry · narudoc.github.io/…", 블로그 링크)은 이름이 아니다
  if (WEB_ADDRESS.test(t)) return null;
  return t;
}

/**
 * 서술문 끝 — 요·죠·!·?는 늘, 다·네는 앞 글자가 '니'이거나 받침이 ㄴ·ㅄ·ㅆ일 때만
 * (한다·섞는다·없다·구웠다·맛있네·입니다). '파네토네'·'할라피뇨 체다' 같은 빵 이름은 남긴다
 */
function isChatty(end: string): boolean {
  if (/[요죠!?]$/u.test(end)) return true;
  if (!/[다네]$/u.test(end)) return false;
  const cs = [...end];
  const prev = cs[cs.length - 2];
  if (!prev) return false;
  if (prev === '니') return true;
  const c = prev.codePointAt(0)! - 0xac00;
  return c >= 0 && c < 11172 && [4, 18, 20].includes(c % 28);
}

const WEB_ADDRESS =
  /https?:\/\/|www\.|(?<![\p{L}\p{N}])[a-z0-9-]+\.(?:com|net|org|io|kr|co|me|app|ly)(?![\p{L}\p{N}])/iu;

/**
 * 물 줄에 붙은 바시나주 부연 — "물 340g (+ 바시나주 25g)", "물 340g + 바시나주 25g",
 * "물 365g (바시나주 25g 포함)". 키워드 앞이 물 줄이고 앞뒤에 각자 양이 있을 때만 나눈다
 * ('포함'이면 앞의 양에서 뺀다). 아니면 null — 줄 전체가 바시나주다
 */
function bassinageClause(line: string): { water: number; bassinage: number } | null {
  const lower = line.toLowerCase();
  let at = -1;
  let len = 0;
  for (const k of BASSINAGE_KEYWORDS) {
    const i = lower.indexOf(k.toLowerCase());
    if (i >= 0 && (at < 0 || i < at)) {
      at = i;
      len = k.length;
    }
  }
  if (at < 0) return null;
  const head = line.slice(0, at);
  const tail = line.slice(at + len);
  const water = pickGrams(head);
  const extra = pickGrams(tail);
  if (!matchesWater(head) || water === undefined || water <= 0) return null;
  if (extra === undefined || extra <= 0) return null;
  if (tail.includes('포함')) return water > extra ? { water: water - extra, bassinage: extra } : null;
  return { water, bassinage: extra };
}

/** 배합표 제목 줄 — "〔캉파뉴〕 fiche technique" (손으로 쓴 "Baguette — fiche technique" 포함) */
const FICHE_TITLE = /fiche[ \t]+technique[ \t]*$/iu;

/**
 * 앱이 쓴 배합표 제목 줄 — 이름을 〔 〕로 감싼다. 1: 줄 머리의 인용·글머리 기호("> ", "- "), 2: 레시피 이름.
 * 이 제목은 이름으로만 읽고(이름에 숫자·재료 낱말·섹션 낱말이 있어도 — "캉파뉴 2", "호밀 100", "르방 캉파뉴 만들기"),
 * 그 뒤의 재료 행은 자리로 읽는다(ficheRow). 손으로 쓴 배합표는 예전처럼 낱말로 읽는다
 */
const APP_FICHE_TITLE = /^([^\p{L}\p{N}〔]*)〔(.*)〕[ \t]*fiche[ \t]+technique[ \t]*$/iu;

/**
 * 앱 배합표의 재료 행 — "이름␠␠900.0 g␠␠(90.0%)". 이름과 그램 사이가 두 칸이고 단위는 늘 g다.
 * 1: 이름, 2: 그램, 3: % 괄호 안(밀가루·소금·르방·액체·이스트·기타 행 — 물·바시나주·합계 행에는 없다).
 * 액체 행은 끝에 "· 수분 88.0%"가 붙는다. OCR·손으로 고친 줄(한 칸 띄움)은 해당하지 않아 일반 규칙으로 읽는다
 */
const FICHE_ROW =
  /^[ \t]*(.*?[^ \t])[ \t]{2,}([0-9]+(?:\.[0-9]+)?)[ \t]*g(?:[ \t]+\(([^()]*%)\))?(?:[ \t]*·[ \t]*(?:수분|water)[ \t]*[0-9]+(?:\.[0-9]+)?[ \t]*%)?[ \t]*$/iu;

interface FicheRow {
  /** 제목 줄과 같은 머리 기호를 떼고 공백을 맞춘 줄 */
  text: string;
  name: string;
  grams: number;
  /** % 괄호가 있는 행인가 */
  pct: boolean;
}

/**
 * 앱 배합표 제목 뒤의 줄이 재료 행이면 그 값. 제목 줄과 같은 머리 기호(prefix — 메일 인용 "> ")는 떼고,
 * 붙여넣기에서 바뀐 공백(NBSP류·탭)은 두 칸 구분으로 맞춘다
 */
function ficheRow(rawLine: string, prefix: string): FicheRow | null {
  const body = prefix !== '' && rawLine.startsWith(prefix) ? rawLine.slice(prefix.length) : rawLine;
  const text = body.replace(/[\u00A0\u202F\u2009]/gu, ' ').replace(/\t/gu, '  ');
  const m = FICHE_ROW.exec(text);
  return m ? { text, name: m[1], grams: Number(m[2]), pct: m[3] !== undefined } : null;
}

/** 배합표의 이스트 행 이름 — 웹 "이스트 (생이스트)"·iOS "인스턴트 이스트"·영어 "Fresh yeast"처럼 이스트 낱말뿐인 이름 */
function isFicheYeastLabel(label: string): boolean {
  return (
    /이스트|yeast|levure/iu.test(label) &&
    label.replace(/생이스트|이스트|인스턴트|드라이|yeast|fresh|instant|dry|levure|sèche|fraîche|[^\p{L}]/giu, '') === ''
  );
}

/** 배합표 르방 행 이름에 적힌 수분율(0~) — "르방 (리퀴드 liquide 100%)", "Stiff levain 50%". 르방 행이 아니면 null */
function ficheLevainHydration(label: string): number | null {
  if (!matchesLevain(label)) return null;
  const m = /([0-9]+(?:\.[0-9]+)?)[ \t]*%/u.exec(label);
  return m ? Number(m[1]) / 100 : null;
}

/** 배합표에서 이름과 무관하게 밀가루가 아닌 행 — 수분 표기가 붙은 액체 행, 이스트 낱말뿐인 행 (자리가 밀가루 구간이어도) */
function isFicheTailRow(line: string, label: string): boolean {
  return waterRatioNote(line) !== null || isFicheYeastLabel(label);
}

/**
 * 배합표의 고정 행 이름 — 소금·물 행과 수분율이 적힌 르방 행은 밀가루 구간에 있어도(물 행을 지우거나 물 행에 %를
 * 붙인 텍스트) 밀가루가 아니다
 */
function isFicheFixedLabel(label: string): boolean {
  return (
    /^(?:소금|salt|sel|물|물 \(본반죽\)|본반죽 물|mixing water|water|eau)$/iu.test(label) ||
    ficheLevainHydration(label) !== null
  );
}

/**
 * 앱 배합표 액체 행의 수분 표기 — "요거트  100.0 g  (10.0%) · 수분 90.0%"(영어 "· water 90.0%").
 * 표기를 뗀 줄과 수분 비율(0~1), 없으면 null
 */
function waterRatioNote(line: string): { rest: string; ratio: number } | null {
  // 배합표가 늘 앞에 쓰는 퍼센트 괄호에 묶는다 — "강력분 500g · 수분 70%"는 밀가루다
  const m = /\)[ \t]*·[ \t]*(?:수분|water)[ \t]*([0-9]+(?:\.[0-9]+)?)[ \t]*%[ \t]*$/iu.exec(line);
  if (!m) return null;
  const v = Number(m[1]);
  return v <= 100 ? { rest: line.slice(0, m.index + 1), ratio: v / 100 } : null;
}

/** 분량 표기 — "빵 2개 분량", "2 loaves", 앱 배합표의 "분할 2개 — 개당"·"Divide by 2 — each" */
const SERVINGS =
  /(?:빵\s*)?(?<![0-9])([0-9]{1,2})\s*(?:개|덩이|덩어리)\s*분량|(?<![\p{L}\p{N}])([0-9]{1,2})\s+loaves?(?!\p{L})|(?:분할\s*([0-9]{1,2})\s*개|(?<!\p{L})divide\s+by\s+([0-9]{1,2}))\s*[—–-]\s*(?:개당|each)/iu;

function servings(line: string): number | null {
  const m = SERVINGS.exec(line);
  if (!m) return null;
  for (const g of m.slice(1)) {
    if (g === undefined) continue;
    const n = Number(g);
    if (n >= 1 && n <= 99) return n;
  }
  return null;
}

/**
 * 공정 서술부를 노트로 — SNS 토큰만 걷어내고 시간·온도("1시간", "230도")는 남긴다.
 * 앞뒤 빈 줄은 버리고 이어진 빈 줄은 하나로
 */
function methodText(lines: string[]): string | null {
  const out: string[] = [];
  for (const raw of lines) {
    const l = stripSocialTokens(raw).trim();
    if (l === '' && (out.length === 0 || out[out.length - 1] === '')) continue;
    out.push(l);
  }
  while (out.length > 0 && out[out.length - 1] === '') out.pop();
  return out.length > 0 ? out.join('\n') : null;
}

/** Swift String.count(자소 클러스터 수)와 동일한 길이 — 이모지 하나는 1 */
const graphemeSegmenter =
  typeof Intl !== 'undefined' && 'Segmenter' in Intl ? new Intl.Segmenter() : null;

function graphemeCount(s: string): number {
  if (graphemeSegmenter) return [...graphemeSegmenter.segment(s)].length;
  return [...s].length; // 폴백: 코드포인트 수
}

// ── 섹션 헤더 ───────────────────────────────────────────────────────

/** 르방 빌드 섹션 헤더 — "르방 만들기", "스타터 리프레시" 등 (숫자 없는 줄) */
function isLevainBuildHeader(line: string): boolean {
  return (
    matchesLevain(line) &&
    contains(line, ['만들기', '만드는', '빌드', 'build', '리프레시', 'refresh', '키우기', '밥주기', '먹이주기'])
  );
}

/** 본반죽 섹션 헤더 */
function isMainDoughHeader(line: string): boolean {
  return contains(line, ['본반죽', '본 반죽', '최종반죽', '최종 반죽', 'main dough', 'final dough']);
}

/**
 * 르방 낱말뿐인 머리글 — "Levain", "르방", "[스타터]", "Levain:", "For the levain", "르방 (전날 밤)", "Leaven".
 * 레시피 제목("Levain")이나 베이커스 % 줄("Levain 20%")일 수도 있어, 숫자가 없고 바로 뒤가 재료 줄이며
 * 반죽 머리글이 따로 있을 때만 빌드 섹션으로 본다 (parseRecipeText의 isPlainHeader·doughHeaderExists)
 */
function isBareLevainHeader(line: string): boolean {
  return (
    matchesLevain(line) &&
    line
      .replace(/\([^)]*\)/gu, ' ')
      .replace(
        /르방|르뱅|levain|leaven|스타터|starter|발효종|사전반죽|풀리시|풀리쉬|폴리쉬|폴리시|poolish|biga|비가|sourdough|ferment|리퀴드|뒤흐|liquide|liquid|stiff|ingredients?|재료|준비|pour|for|the|dur|pre|종|le|la|du|[^\p{L}]/giu,
        '',
      ) === ''
  );
}

/**
 * 반죽·재료 낱말뿐인 머리글 — "Dough", "For the dough:", "Dough Mix", "반죽", "반죽 만들기", "[반죽 재료]", "재료",
 * "Pour la pâte". 빌드 섹션을 끝낼 때만 쓴다 (섹션 밖에서는 제목이나 표 머리글이다)
 */
function isGenericDoughHeader(line: string): boolean {
  const t = line
    .replace(/\([^)]*\)/gu, ' ')
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim()
    .toLowerCase();
  return /^(?:(?:for )?(?:the )?(?:main |final |bread )?dough(?: (?:ingredients|mix))?|(?:final |main |dough )?mix|autolyse|for the bread|(?:main )?ingredients|(?:pour )?(?:la )?pâte(?: finale)?|pétrissage(?: final)?|(?:메인 ?|본 ?|최종 ?|빵 )?반죽(?: ?(?:재료|만들기|하기|배합))?|(?:메인 ?)?도우|(?:본 ?|나머지 ?)?재료)$/u.test(
    t,
  );
}

/** 공정(만드는 법) 섹션 헤더 — 이후 줄은 서술부로 보고 파싱을 멈춘다 */
function isMethodHeader(line: string): boolean {
  return (
    !matchesLevain(line) &&
    (contains(line, [
      '만드는 법', '만드는법', '방법', '만들기', '순서', '공정', '과정',
      'method', 'instruction', 'direction', 'préparation', 'étapes',
    ]) ||
      containsWord(line, 'steps') ||
      containsWord(line, 'how to') ||
      containsWord(line, 'procedures?'))
  );
}

// ── 파싱 ────────────────────────────────────────────────────────────

export function parseRecipeText(text: string): ParsedRecipeText {
  let name: string | null = null;
  const flours: Flour[] = [];
  let water = 0;
  let bassinage = 0;
  let salt = 0;
  let levainGrams = 0;
  let levainHydration = 1.0;
  let levainHydrationExplicit = false;
  let levainName: string | null = null;
  const liquids: Liquid[] = [];
  const yeast: Yeast = { type: 'fresh', grams: 0 };
  const extras: Extra[] = [];
  let matched = 0;
  let pieces: number | null = null;
  let methodStart: number | null = null;

  // 섹션 상태 — 르방 빌드 섹션 재료는 본반죽에 합산하지 않는다
  type Section = 'main' | 'levainBuild' | 'stopped';
  let section: Section = 'main';
  let buildFlour = 0;
  let buildWater = 0;
  let buildTotal = 0;
  // 빌드 안의 다음 단계 머리글("2차 리프레시", "아침") 바로 뒤 — 앞 단계에 종이 있었으면 그 단계의 첫 르방 줄은
  // 앞 단계에서 넘겨받은 양이다 ("Stir together, then add: / 20g starter"처럼 종을 뒤에 쓴 한 단계 빌드는 아니다)
  let buildStageStart = false;
  let buildSeedSeen = false;
  // 풀리시·비가의 관례 수분율 — 빌드 섹션의 물/밀가루 비가 있으면 그쪽이 먼저다
  let prefermentDefault: number | undefined;
  // 앱 배합표 제목 줄 다음의 첫 재료들은 이름과 무관하게("Manitoba", "Tipo 00") 밀가루 행이다 — 배합표는 밀가루 행
  // 다음에 늘 본반죽 물 행(0 g이어도)을 쓰므로, 물 줄이나 밀가루가 아닌 첫 재료에서 이 구간이 끝난다
  let ficheFlours = true;
  // 르방 행(또는 르방 속 밀가루 행) 다음의 % 괄호 행은 이름과 무관하게 액체(수분 표기)·이스트·기타 재료다 —
  // % 괄호가 없는 합계 행에서 끝난다
  let ficheTail = false;
  // 밀가루·소금 행을 읽기 전에 온 르방 행(손으로 순서를 바꾼 배합표)은 구간을 바로 바꾸지 않는다 — 뒤의 밀가루 행이
  // 기타 재료가 되지 않게. 대신 밀가루 구간이 닫힌 뒤의 첫 % 행(소금·물·르방 라벨 말고)에서 꼬리 구간을 연다
  let ficheFlourSeen = false;
  let ficheSaltSeen = false;
  let ficheTailPending = false;

  // 전처리 + 구분자 분할
  const rawLines = normalizeText(text).split(NEWLINES);
  interface Segment {
    text: string;
    hadDuration: boolean;
    lineIndex: number;
    fiche: boolean;
    /** 앱 배합표의 재료 행 — 이름·그램을 자리로 읽은 값 (전처리·구분자 분할을 거치지 않는다) */
    row?: FicheRow;
  }
  const segments: Segment[] = [];
  let ficheTitleSeen = false;
  // 앱 배합표 제목 줄 앞의 인용·글머리 기호 — null이면 앱 배합표가 아니다
  let appFichePrefix: string | null = null;
  for (const [lineIndex, rawLine] of rawLines.entries()) {
    const appTitle = APP_FICHE_TITLE.exec(rawLine);
    if (appTitle) {
      // 앱 배합표 제목은 이름으로만 읽는다 — 첫 제목이 이름이다
      if (appFichePrefix === null) name = appTitle[2].trim() || null;
      appFichePrefix = appTitle[1];
      ficheTitleSeen = true;
      continue;
    }
    const fiche = ficheTitleSeen;
    if (FICHE_TITLE.test(rawLine)) ficheTitleSeen = true;
    const row = appFichePrefix !== null ? ficheRow(rawLine, appFichePrefix) : null;
    if (row) {
      segments.push({ text: row.text, hadDuration: false, lineIndex, fiche, row });
      continue;
    }
    // "G." "1)" 같은 머리 기호를 먼저 떼야 헤더("1. 재료")를 제대로 거른다
    const pre = stripTemperatures(stripSocialTokens(cleanTitle(rawLine)));
    if (pieces === null) pieces = servings(pre);
    const body = stripYieldLead(pre);
    const line = stripDurations(body);
    // 시간·차수만 남았던 공정 줄("벌크 발효 4시간", "1차 발효")은 제목 후보가 아니다
    const hadDuration = line !== body;
    const parts = splitSegments(line);
    // 쉼표·슬래시로 이어 쓴 조리 줄("오븐 250 예열, 230 20분, 210 20분")은 통째로 조리 문장이다 —
    // 첫 조각만 걸러지고 나머지 수가 이름 없는 재료로 남지 않게.
    // 뒤 조각에 배합이 있으면("Mix flour 500, water 350, …") 머리 동사만 떼고 조각별로 읽는다 — 굽기 단계 줄의 물은
    // 스팀용이라("Preheat oven 250, pour boiling water 200 into tray") 그대로 거른다
    if (
      parts.length > 1 &&
      !numberTokens(line).some((t) => t.kind === 'mass') &&
      isMethodSentence(parts[0])
    ) {
      const stripLead = (p: string) => stripLeadingSymbols(p).replace(METHOD_LEAD, '').replace(/^[ \t]*:/u, '');
      const isBake = (p: string) => BAKE_LEAD.test(stripLeadingSymbols(p));
      if (
        !parts.slice(1).some(isCoreIngredient) ||
        (isBake(parts[0]) && !isCoreIngredient(stripLead(parts[0])))
      ) {
        continue;
      }
      parts[0] = stripLead(parts[0]);
      // 머리 조각이 배합이면("Bake day: flour 500, …") 뒤 조각의 조리 동사도 뗀다("…, add salt 10") —
      // "Rest 30, add salt 10"과 굽기 조각("…, bake at 230 with water 50 for steam")은 그대로 거른다
      if (isCoreIngredient(parts[0])) {
        for (let i = 1; i < parts.length; i++) {
          if (isMethodSentence(parts[i]) && isCoreIngredient(parts[i]) && !isBake(parts[i])) parts[i] = stripLead(parts[i]);
        }
      }
    }
    for (const part of parts) {
      segments.push({ text: part, hadDuration, lineIndex, fiche });
    }
  }

  // ── 섹션 머리글 판정 (미리 보기와 본 루프가 같은 기준을 쓴다)
  /**
   * 숫자 없는 머리글 줄인가 — 양이 없고 괄호 밖에 수·단위가 없다 ("Levain 20%"·"계란 2개"는 아니다).
   * 본반죽 머리글은 분량 표기가 붙어도 머리글이다 ("Final dough - 2 loaves")
   */
  const isPlainHeader = (seg: Segment): boolean => {
    if (seg.row) return false;
    const line = seg.text.trim();
    if (line === '') return false;
    const grams = pickGrams(line);
    if (grams !== undefined && grams > 0) return false;
    const outer = numberTokens(line.replace(/\([^)]*\)/gu, ' '));
    return outer.length === 0 || (isMainDoughHeader(line) && outer.every((t) => t.kind === 'measure'));
  };
  /** 양이 적힌 재료 줄인가 — 서술문("…넣어 섞는다", "Mix 500g flour …")은 아니다 */
  const isIngredientLine = (seg: Segment): boolean => {
    if (seg.row) return seg.row.grams > 0;
    const line = seg.text.trim();
    if (shouldSkip(line)) return false;
    const grams = pickGrams(line);
    if (grams === undefined || grams <= 0) return false;
    if (isChatty(line.replace(/[^\p{L}\p{N}!?]+$/u, ''))) return false;
    return !METHOD_LEAD.test(stripLeadingSymbols(line));
  };
  /** 머리글 바로 다음(빈 줄 건너)이 재료 줄인가 — 공정의 단계 제목("1. 반죽")·서술 속 낱말은 섹션 머리글이 아니다 */
  const startsIngredients = (index: number): boolean => {
    for (let k = index + 1; k < segments.length; k++) {
      if (segments[k].text.trim() !== '') return isIngredientLine(segments[k]);
    }
    return false;
  };
  /** 바로 앞 줄이 재료 줄인가 — 재료 목록 한가운데의 양 없는 줄("르방 (스타터)")은 섹션 머리글이 아니다 */
  const followsIngredient = (index: number): boolean =>
    index > 0 && segments[index - 1].text.trim() !== '' && isIngredientLine(segments[index - 1]);
  /**
   * from 뒤 첫 반죽 머리글("Final dough", "본반죽") 아래 묶음의 재료 무게 합 (없으면 0) — 때 낱말 묶음이 그보다 작으면
   * 본반죽 오토리즈가 아니라 빌드의 다음 단계다 ("다음날 아침 / 강력분 100g / 물 100g" 뒤 "본반죽 / 강력분 900g …")
   */
  const laterDoughGrams = (from: number): number => {
    for (let k = from; k < segments.length; k++) {
      const t = segments[k].text.trim();
      if (!isPlainHeader(segments[k]) || !(isMainDoughHeader(t) || isGenericDoughHeader(t))) continue;
      let j = k + 1;
      while (j < segments.length && segments[j].text.trim() === '') j++;
      let sum = 0;
      for (; j < segments.length && segments[j].text.trim() !== ''; j++) {
        if (isIngredientLine(segments[j])) sum += pickGrams(segments[j].text) ?? 0;
      }
      return sum;
    }
    return 0;
  };
  /**
   * 빌드 섹션 안의 머리글이 빌드의 다음 단계인가 — 그 아래 묶음(다음 빈 줄까지)이
   * - 먹이 낱말 머리글("2차 리프레시", "Second build", "2차 피딩") 아래에서는 소금이 없을 때,
   * - 그 밖에는 밀가루·물·르방뿐이면서 첫 재료가 넘겨받은 르방이거나, 머리글이 "Stage 2"이거나,
   *   머리글이 때 낱말("다음날", "Evening", "Le soir")이고 묶음이 먹이 크기일 때 — 앞 빌드의 다섯 배 이하이거나 뒤 본반죽
   *   묶음보다 가벼울 때(본반죽 오토리즈가 아니게). 때를 가리키는 반죽 낱말 머리글("Dough day")의 르방 첫 묶음도 먹이 크기여야 한다.
   * 다른 준비 단계(탕종·오토리즈·Soaker)나 반죽·믹싱 머리글은 때 낱말이 붙어도("Morning autolyse", "탕종 (전날 밤)")
   * 빌드가 아니다 — 반죽 낱말이 때를 가리키면("2차 리프레시 (반죽 4시간 전)", "Dough day morning") 그대로 단계다
   */
  const continuesBuild = (index: number): boolean => {
    const header = segments[index].text.trim();
    if (
      /탕종|탕중|유다네|오토리즈|tangzhong|yudane|scald|soaker|autoly|(?<!(?:before|avant)[ \t]{1,3}(?:(?:the|la|le)[ \t]{1,3})?)(?:믹싱|반죽|mix|dough|pâte|pétri)(?!\p{L}*[ \t]*(?:전|당일|하는[ \t]*날|day))/iu.test(
        header,
      )
    ) {
      return false;
    }
    const feedHeader = /빌드|build|리프레[시쉬]|refresh|rafra[iî]ch|먹이|밥 ?주기|키우기|피딩|feed|급여/iu.test(header);
    let any = false;
    let levainFirst = false;
    let blockGrams = 0;
    let k = index + 1;
    for (; k < segments.length && segments[k].text.trim() !== ''; k++) {
      if (!isIngredientLine(segments[k])) continue;
      const l = segments[k].text;
      if (matchesLevain(l)) {
        if (!any) levainFirst = true;
      } else if (!matchesWater(l) && !matchesFlour(l) && (!feedHeader || matchesSalt(l))) {
        return false;
      }
      blockGrams += pickGrams(l) ?? 0;
      any = true;
    }
    if (!any) return false;
    const feedSized = (): boolean => blockGrams <= 5 * buildTotal || blockGrams < laterDoughGrams(k);
    return (
      (levainFirst && (!/믹싱|반죽|mix|dough|pâte|pétri/iu.test(header) || feedSized())) ||
      feedHeader ||
      /stage/iu.test(header) ||
      (/아침|저녁|밤|오전|오후|새벽|다음 ?날|당일|morning|afternoon|noon|evening|night|next day|matin|soir|lendemain|veille|nuit/iu.test(
        header,
      ) &&
        feedSized())
    );
  };
  const isDoughHeaderAt = (index: number): boolean => {
    const seg = segments[index];
    if (!isPlainHeader(seg) || !startsIngredients(index)) return false;
    const line = seg.text.trim();
    return isMainDoughHeader(line) || isGenericDoughHeader(line);
  };
  // 반죽 머리글이 (공정 머리글 앞에) 하나라도 있는가 — 르방 낱말뿐인 머리글("Levain")을 빌드 섹션으로 읽을 조건
  let doughHeaderExists = false;
  for (let k = 0, amounts = 0; k < segments.length && !doughHeaderExists; k++) {
    const seg = segments[k];
    if (isDoughHeaderAt(k)) doughHeaderExists = true;
    else if (amounts >= 2 && isPlainHeader(seg) && isMethodHeader(seg.text.trim())) break;
    else if (isIngredientLine(seg)) amounts += 1;
  }

  for (const [index, segment] of segments.entries()) {
    const line = segment.text.trim();
    if (section === 'stopped') continue;
    if (segment.row) {
      // 앱 배합표 행은 자리로 읽는다 — 이름에 다른 종류의 낱말이 있어도("아몬드가루", "토핑 소금", "Baker's flour")
      // 밀가루 구간에서는 밀가루, 르방 행 뒤에서는 액체·이스트·기타 재료다
      const { name: label, grams: rowGrams, pct } = segment.row;
      const beforeFlours = !ficheFlourSeen && !ficheSaltSeen;
      if (isLevainBreakdownRow(line)) {
        if (beforeFlours) {
          ficheTailPending = true;
        } else {
          ficheFlours = false;
          ficheTail = true;
        }
        continue;
      }
      if (
        ficheTailPending &&
        pct &&
        (!ficheFlours || (ficheSaltSeen && flours.length > 0 && !matchesFlour(label))) &&
        !isFicheFixedLabel(label)
      ) {
        ficheFlours = false;
        ficheTail = true;
        ficheTailPending = false;
      }
      if (pct && ficheFlours && !isFicheFixedLabel(label) && !isFicheTailRow(line, label)) {
        ficheFlourSeen = true;
        if (rowGrams > 0) {
          flours.push({ id: newId(), name: label, grams: rowGrams });
          matched += 1;
        }
        continue;
      }
      if (pct && ficheTail) {
        if (rowGrams > 0) {
          const ratio = waterRatioNote(line);
          if (ratio) {
            liquids.push({ id: newId(), name: label, grams: rowGrams, waterRatio: ratio.ratio });
          } else if (isFicheYeastLabel(label)) {
            yeast.grams += rowGrams;
            if (contains(label, ['인스턴트', '드라이', 'instant', 'dry', 'sèche'])) yeast.type = 'instant';
          } else {
            extras.push({ id: newId(), name: label, grams: rowGrams });
          }
          matched += 1;
        }
        continue;
      }
      const rowHydration = pct ? ficheLevainHydration(label) : null;
      if (rowHydration !== null) {
        // 르방 행 — 수분율은 행 이름에 적힌 그대로다 (30~150% 밖이어도, 타입 낱말과 어긋나도)
        if (beforeFlours) {
          ficheTailPending = true;
        } else {
          ficheFlours = false;
          ficheTail = true;
        }
        levainHydration = rowHydration;
        levainHydrationExplicit = true;
        if (rowGrams > 0) {
          levainGrams += rowGrams;
          matched += 1;
        }
        continue;
      }
      // % 괄호가 없는 행(합계)에서 꼬리 구간이 끝난다 — 물·바시나주·소금 행은 아래 일반 규칙으로
      if (!pct) ficheTail = false;
      if (pct && matchesSalt(label)) ficheSaltSeen = true;
    }
    // 빌드 섹션을 끝내는 재료 머리글("재료", "Ingredients")은 표 머리글 거르기보다 먼저 본다 —
    // 빌드 재료가 나오기 전의 "르방 만들기 / 재료"는 빌드의 머리글이다
    if (section === 'levainBuild' && buildTotal > 0 && isDoughHeaderAt(index)) {
      section = 'main';
      continue;
    }
    if (shouldSkip(line)) continue;
    // 밀가루 행보다 먼저 온 물 행과 액체·이스트 행은 밀가루 구간을 닫지 않는다 (섞는 순서로 고친 배합표)
    const holdFlourZone =
      segment.row !== undefined && (!ficheFlourSeen || isFicheTailRow(line, segment.row.name));
    if (segment.fiche && matchesWater(line) && !holdFlourZone) ficheFlours = false;

    const grams = pickGrams(line);
    // %는 괄호 안("(수분율 100%)")에도 오므로 전체에서 찾되,
    // "(총 수분율 75%)"처럼 반죽 전체를 가리키는 괄호는 이 재료의 %가 아니다
    const pctTokens = numberTokens(line.replace(/\([^)]*(?:총|반죽|total)[^)]*\)/giu, ' '));
    const percent = pctTokens.find((t) => t.kind === 'pct')?.value;
    const firstQty = pctTokens.findIndex((t) => t.kind === 'mass' || t.kind === 'bare');
    const leadPct = pctTokens
      .slice(0, firstQty < 0 ? undefined : firstQty)
      .find((t) => t.kind === 'pct')?.value;

    if (grams === undefined || grams <= 0) {
      // 괄호 밖에 컵·스푼·개수만 있는 줄은 그램을 모르는 재료 줄 — 섹션 헤더·제목 후보가 아니다
      // ("본반죽 (빵 2개 분량)"은 머리글)
      const outer = line.replace(/\([^)]*\)/gu, ' ');
      if (numberTokens(outer).some((t) => t.kind === 'measure') && !isMainDoughHeader(line)) continue;
      // 숫자 없는 줄: 섹션 헤더 또는 제목 후보
      if (
        isLevainBuildHeader(line) ||
        (doughHeaderExists &&
          isBareLevainHeader(line) &&
          isPlainHeader(segment) &&
          !followsIngredient(index) &&
          startsIngredients(index))
      ) {
        section = 'levainBuild';
      } else if (isMainDoughHeader(line)) {
        section = 'main';
      } else if (
        section === 'levainBuild' &&
        buildTotal > 0 &&
        !matchesLevain(line) &&
        !isMethodHeader(line) &&
        isPlainHeader(segment) &&
        segment.lineIndex > 0 &&
        rawLines[segment.lineIndex - 1].trim() === '' &&
        line.split(/\s+/u).length <= 4 &&
        startsIngredients(index) &&
        !continuesBuild(index)
      ) {
        // 빌드 섹션은 빈 줄 뒤의 다른 섹션 머리글("Soaker", "토핑")에서도 끝난다 — 그 재료가 르방 무게에 들어가지 않게
        section = 'main';
      } else if (section === 'levainBuild' && buildTotal > 0 && isPlainHeader(segment) && !isMethodHeader(line)) {
        buildStageStart = true;
      } else if (matched >= 2 && isMethodHeader(line)) {
        section = 'stopped';
        methodStart = segment.lineIndex;
      } else if (name === null && matched === 0 && section === 'main' && !segment.hadDuration) {
        // 이름은 재료보다 앞선 줄에서만 — 재료 뒤의 맺음말("Enjoy", "PFF 20%")·"계란 (2개)"는 이름이 아니다
        name = titleCandidate(line);
      }
      continue;
    }

    // 글자 없이 수만 있는 조각("…, 230 20분")은 재료가 아니다
    if (!segment.row && !/\p{L}/u.test(line)) continue;

    matched += 1;

    // 르방 빌드 섹션: 밀가루/물 비율로 수분율을 추정하고 총량만 기억한다
    if (section === 'levainBuild') {
      // 다음 단계가 앞 단계 르방의 일부로 시작하면("아침 / 르방 40g / 강력분 100g / 물 100g") 앞 단계는 그 양만 남는다 —
      // 넘겨받은 르방을 종으로 다시 더하지 않게 (밀가루·물도 같은 비율로 줄인다)
      const carried = buildStageStart && buildSeedSeen && matchesLevain(line) && grams <= buildTotal;
      buildStageStart = false;
      if (carried) {
        const k = grams / buildTotal;
        buildFlour *= k;
        buildWater *= k;
        buildTotal = grams;
        continue;
      }
      buildTotal += grams;
      if (matchesLevain(line)) {
        // 종(chef) — 총량에만 반영
        buildSeedSeen = true;
      } else if (matchesWater(line)) {
        buildWater += grams;
      } else if (matchesFlour(line)) {
        buildFlour += grams;
      } else {
        // 르방 낱말이 아닌 종("chef", "종", "lievito madre")도 종이다
        buildSeedSeen = true;
      }
      continue;
    }

    const note = waterRatioNote(line);
    const flourCount = flours.length;
    if (contains(line, BASSINAGE_KEYWORDS)) {
      const clause = bassinageClause(line);
      if (clause) {
        water += clause.water;
        bassinage += clause.bassinage;
      } else {
        bassinage += grams;
      }
    } else if (matchesLevain(line)) {
      levainGrams += grams;
      levainName = ingredientName(line);
      const typeH = typeHydration(line);
      if (
        leadPct !== undefined &&
        leadPct >= 30 &&
        leadPct <= 150 &&
        (typeH === undefined || (typeH >= 0.75 ? leadPct >= 75 : leadPct <= 75))
      ) {
        // 양보다 앞선 30~150%는 이 르방의 수분율 — "르방 (리퀴드 liquide 80%)  200.0 g", "levain liquide à 80% 150g".
        // 타입 낱말과 어긋나면("Levain liquide 40% 400g") 베이커스 퍼센트다. 뒤흐도 정확히 75%는 받는다 —
        // 0.745~0.75 미만은 뒤흐로 분류되지만 %는 반올림해 75로 찍힌다
        levainHydration = leadPct / 100;
        levainHydrationExplicit = true;
      } else if (typeH !== undefined) {
        levainHydration = typeH;
        levainHydrationExplicit = true;
      } else if (percent !== undefined && percent >= 30 && percent <= 150) {
        // 30~150% 밖의 %는 수분율이 아니라 베이커스 퍼센트 표기일 가능성이 높다
        // (예: "르방 100g (20%)") — 무시하고 기본 수분율을 유지한다
        levainHydration = percent / 100;
        levainHydrationExplicit = true;
      } else {
        const h = prefermentHydration(line);
        if (h !== undefined) prefermentDefault = h;
      }
    } else if (note) {
      // 수분 표기가 이름의 키워드보다 먼저다 — "Yeast water", "코코넛 워터", 수분율을 고친 우유
      liquids.push({
        id: newId(),
        name: rowName(note.rest, segment.fiche),
        grams,
        waterRatio: note.ratio,
      });
    } else if (matchesSalt(line)) {
      salt += grams;
    } else if (contains(line, ['이스트', 'yeast', 'levure', '효모']) || containsWord(line, 'IDY')) {
      yeast.grams += grams;
      if (contains(line, ['인스턴트', '드라이', 'instant', 'dry', 'sèche']) || containsWord(line, 'IDY')) {
        yeast.type = 'instant';
      }
    } else if (contains(line, MILK_KEYWORDS)) {
      liquids.push({
        id: newId(),
        name: rowName(line, segment.fiche),
        grams,
        waterRatio: LIQUID_PRESETS.milk.waterRatio,
      });
    } else if (contains(line, EGG_KEYWORDS)) {
      liquids.push({
        id: newId(),
        name: rowName(line, segment.fiche),
        grams,
        waterRatio: LIQUID_PRESETS.egg.waterRatio,
      });
    } else if (matchesWater(line)) {
      water += grams;
    } else if (matchesFlour(line) || (segment.fiche && ficheFlours)) {
      flours.push({ id: newId(), name: rowName(line, segment.fiche), grams });
    } else {
      extras.push({ id: newId(), name: rowName(line, segment.fiche), grams });
    }
    if (flours.length === flourCount && !holdFlourZone) ficheFlours = false;
  }

  // 르방 빌드 섹션 정산:
  // 본반죽에 르방 g가 명시돼 있으면 빌드 재료는 그 내역이므로 버리고,
  // 없으면 빌드 총량이 곧 르방이다. 수분율은 빌드의 물/밀가루 비로 추정.
  let usedBuildRatio = false;
  if (buildTotal > 0) {
    if (levainGrams === 0) levainGrams = buildTotal;
    if (!levainHydrationExplicit && buildFlour > 0) {
      const h = buildWater / buildFlour;
      if (h >= 0.3 && h <= 1.5) {
        levainHydration = h;
        usedBuildRatio = true;
      }
    }
  }
  if (!levainHydrationExplicit && !usedBuildRatio && prefermentDefault !== undefined) {
    levainHydration = prefermentDefault;
    levainHydrationExplicit = true;
  }

  // "르방 리퀴드" 자체는 표시용 이름으로 의미 없음
  const flourName = levainName && !matchesLevain(levainName) ? levainName : undefined;

  const input: DoughInput = {
    flours,
    water,
    bassinage,
    salt,
    levain: {
      type: levainTypeFor(levainHydration),
      hydration: levainHydration,
      grams: levainGrams,
      flourName: flourName || undefined,
    },
    liquids,
    yeast,
    extras,
  };
  return {
    name,
    input,
    matchedLineCount: matched,
    levainHydrationExplicit,
    methodNote: methodStart === null ? null : methodText(rawLines.slice(methodStart)),
    pieces,
  };
}
