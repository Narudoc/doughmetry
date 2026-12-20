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
  /**
   * 레시피 노트로 저장할 원문 — 반죽 밖 구성요소(토핑·필링·데치는 물)의 줄과, 공정(만드는 법) 머리글부터 끝까지.
   * 없으면 null
   */
  methodNote: string | null;
  /** 분량 표기("2개 분량", "2 loaves", 배합표의 "분할 2개 — 개당")에서 읽은 분할 개수. 없으면 null */
  pieces: number | null;
  /**
   * 앱이 쓴 배합표(〔이름〕 fiche technique + 재료 행)를 자리로 읽었는가 — 이런 글은 규칙 결과가 곧 원본이라
   * iOS는 Apple Intelligence 초안을 거치지 않는다
   */
  isAppFiche: boolean;
}

/** pct: %, mass: 무게 단위(g로 환산), measure: 컵·스푼·개수(그램이 아님), bare: 단위 없음 */
type NumberKind = 'pct' | 'mass' | 'measure' | 'bare';

interface NumberToken {
  value: number;
  kind: NumberKind;
  /** oz·lb로 적힌 무게 */
  imperial: boolean;
  /** 리터로 적힌 양 (그램으로 읽었든 아니든) */
  litre: boolean;
  /** 조사가 붙은 무게 단위로 적힌 양 ("100g을") — 단위 없는 수(bare)로 치지만 같은 줄의 맨 수보다 먼저다 */
  written?: boolean;
}

/** 단위별 분류·g 환산 계수 — 표에 없는 단위(컵·스푼·개수)는 measure */
const UNITS: Record<string, [NumberKind, number]> = {
  '%': ['pct', 1],
  percent: ['pct', 1],
  퍼센트: ['pct', 1],
  kg: ['mass', 1000],
  '㎏': ['mass', 1000],
  키로: ['mass', 1000],
  킬로: ['mass', 1000],
  mg: ['mass', 0.001],
  '㎎': ['mass', 0.001],
  g: ['mass', 1],
  gr: ['mass', 1],
  gram: ['mass', 1],
  grams: ['mass', 1],
  gramme: ['mass', 1],
  grammes: ['mass', 1],
  그램: ['mass', 1],
  ml: ['mass', 1],
  cc: ['mass', 1],
  cl: ['mass', 10],
  dl: ['mass', 100],
  l: ['mass', 1000],
  'ℓ': ['mass', 1000],
  리터: ['mass', 1000],
  liter: ['mass', 1000],
  liters: ['mass', 1000],
  litre: ['mass', 1000],
  litres: ['mass', 1000],
  oz: ['mass', 28.349523125],
  ounce: ['mass', 28.349523125],
  ounces: ['mass', 28.349523125],
  lb: ['mass', 453.59237],
  lbs: ['mass', 453.59237],
  pound: ['mass', 453.59237],
  pounds: ['mass', 453.59237],
};

const KG_UNITS = new Set(['kg', '㎏', '키로', '킬로']);
/** 미터법 무게가 함께 적혀 있으면 버리는 단위 — "500g / 17.6 oz", "1 lb 2 oz (510g)" */
const IMPERIAL_UNITS = new Set(['oz', 'ounce', 'ounces', 'lb', 'lbs', 'pound', 'pounds']);
const LB_UNITS = new Set(['lb', 'lbs', 'pound', 'pounds']);
const OZ_UNITS = new Set(['oz', 'ounce', 'ounces']);
const LITRE_UNITS = new Set(['l', 'ℓ', '리터', 'liter', 'liters', 'litre', 'litres']);
/** 액량 온스(US)의 ml */
const FLUID_OUNCE = 29.5735;
/** 리터 단위가 있을 수 있는 글인가 (싸게 먼저 걸러 본다) */
const LITRE_HINT = /[0-9][ \t]*(?:l|ℓ|리터)/iu;
/** 물·우유 말고 리터로 적는 액체 */
const LITRE_LIQUID =
  /(?<![\p{L}\p{N}])(?:beer|bière|cream|crème|juice|jus|oil|huile|cider|cidre|whey|kefir|wine|vin)(?![\p{L}\p{N}])|맥주|크림|주스|오일|기름|유청/iu;

/**
 * 리터가 양인 줄인가 — 물·우유 같은 액체 재료 줄에서만 그램으로 읽는다. 용기·오븐의 크기("5 qt (4.7 L) Dutch oven",
 * "2L 용기에 넣어", "20L 오븐")와 굽기 단계의 스팀 물("스팀: 끓는 물 1L")은 양이 아니다. 재료 줄은 양이 이름의 앞이나 뒤에
 * 온다 — 양의 앞뒤에 모두 글이 있으면("Pour 1 l of boiling water into the tray", "Soak the cloth in 1 l water", "손에 묻힐 물
 * 1L 준비") 문장이다
 */
function litreIsAmount(line: string): boolean {
  if (!(matchesWater(line) || matchesMilk(line) || LITRE_LIQUID.test(line))) return false;
  if (BAKE_LEAD.test(stripLeadingSymbols(line))) return false;
  const shape = amountShape(line);
  return !(shape.before && shape.after);
}

/** 빵의 크기를 꾸미는 말 (빵을 세는 낱말 앞) */
const BREAD_SIZE_WORDS = String.raw`(?:(?:large|small|medium|big|mini|gros|grands?|petits?)[ \t]+)?`;
/** 빵을 세는 낱말 — "12 rolls", "4 baguettes", "2 large loaves", "3 pâtons" (분량 줄·제목에서만 본다) */
const BREAD_NOUNS = String.raw`loaf|loaves|rolls?|buns?|bagels?|baguettes?|pizzas?|balls?|boules?|pieces?|pains?|pâtons?|pièces?`;
/** 그램 단위 — 천 단위를 공백으로 띄운 수("1 000 g") 뒤에서 본다 */
const GRAM_UNITS = String.raw`kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml`;
/** 무게·부피 단위 (UNITS 표에서 g로 환산) — mg는 영양 정보·첨가제의 단위다 ("240mg sodium"의 240은 그램이 아니다) */
const MASS_UNITS = String.raw`${GRAM_UNITS}|mg|㎎|cc|cl|dl|l|ℓ|리터|lit(?:er|re)s?|oz|ounces?|lbs?|pounds?`;
/**
 * 수 뒤의 공백 — 되돌려 주지 않는다(앞보기가 잡은 공백을 그대로 먹는다. Swift는 `[ \t]*+`). 뒤의 단위는 공백으로 시작하지 않고 그 뒤의
 * 공백·꼬리 기호가 되돌려 준 공백을 받으므로 맞는 자리와 매치는 같다 — 공백이 길게 이어진 줄에서 공백을 나누는 자리마다 다시 훑지 않게
 * (AMOUNT_ONLY·CONVERSION_NOTE·SUM_TOTAL. 한 패턴에 한 번만 쓴다)
 */
const BLANKS = String.raw`(?=(?<blanks>[ \t]*))\k<blanks>`;
/**
 * 그램이 아닌 단위 — 컵·쿼트·스푼("2T", "5 qt", "1 c. à s.", "cuillères à soupe"), 낱개("2 eggs", "1 sachet", "한 꼬집"),
 * 빵을 세는 말("12 rolls", "4장"), 열량
 */
const MEASURE_UNITS = String.raw`cups?|fl\.?[ \t]?oz|fluid[ \t]+ounces?|pints?|c\.?[ \t]?à[ \t]?[sc]\.?|c\.|컵|qts?|quarts?|tsp|ts|tbsp|tbs|t|teaspoons?|tablespoons?|큰술|작은술|티스푼|스푼|숟가락|숟갈|cuill[èe]res?|개분?|조각|알|쪽|줌|꼬집|봉지?|장|덩어리|덩이|인분|판|배합|loaf|loaves|servings?|large|medium|small|(?:whole[ \t]+)?eggs?|[œo]e?ufs?|jaunes?|yolks?|sachets?|packets?|pincées?|pinch(?:es)?|branches?|gousses?|cloves?|sprigs?|sticks?|cubes?|tranches?|slices?|rolls?|buns?|bagels?|baguettes?|pizzas?|balls?|boules?|pieces?|pains?|pâtons?|pièces?|heads?|kcal|calories?`;
/** % 를 글자로 쓴 표기 — "40 Percent Rye", "수분율 75퍼센트" */
const PCT_WORDS = String.raw`percent|퍼센트`;

/**
 * 1: 분수("1/2", "3 3/4", "1과 1/2") — 두 자리까지만, "350/370g" 같은 범위·두 배합 표기는 분수가 아니다
 * 2: 수 — 천 단위 구분은 쉼표·NBSP류 공백, 일반 공백은 무게 단위가 뒤따르고 앞자리가 한 자리일 때만
 *    ("1 000 g" — "type 65 500 g"·"Farine 100 500 g"의 앞 수는 별개). 쉼표 뒤가 세 자리로 끝나지 않으면
 *    ("0,0185 kg") 천 단위가 아니라 소수 쉼표다. 한글 이름에 붙여 쓴 한 자리 수("물1 350g")는 번호다 — 공백 뒤가 0으로 시작하면
 *    ("강력분1 000g") 천 단위다
 * 3: 단위 — 단어 중간("gâteau")은 단위가 아니다
 * 4: 한글 조사가 붙은 무게 단위("1kg에", "500g을") — 문장 속의 양이라 단위 없는 수로 치되(bare) 값은 단위대로 환산한다
 */
const NUMBER_PATTERN = new RegExp(
  String.raw`(?:^|[^A-Za-z0-9])(?:((?:[0-9]+(?:[ \t]+|과[ \t]*))?[0-9]{1,2}\/[0-9]{1,2}(?![0-9]))|((?:(?<![가-힣])|(?=[1-9][ \u00A0\u202F\u2009]0))[1-9](?:[ \u00A0\u202F\u2009][0-9]{3})+(?=[ \t\u00A0\u202F\u2009]*(?:${GRAM_UNITS})(?![\p{L}\p{M}\p{N}_]))|[0-9]{1,3}(?:[\u00A0\u202F\u2009][0-9]{3})+|[0-9]+(?:,[0-9]{3})*(?![0-9])(?:[.,][0-9]+)?))(?:[ \t\u00A0\u202F\u2009]*(?:(%|(?:${PCT_WORDS}|${MASS_UNITS}|${MEASURE_UNITS})(?![\p{L}\p{M}\p{N}_]))|(${MASS_UNITS})(?=[가-힣])))?`,
  'giu',
);

/**
 * 줄 단위 숫자 토큰.
 * "T65"처럼 영문자에 붙은 숫자는 양이 아니므로 제외 — 경계 문자를 함께 매칭한다.
 * 단위: % 는 수분율, kg류·oz·lb 는 g로 환산, 컵·스푼·개수·배합("1배합")은 그램이 아니다.
 * 리터는 액체 재료 줄에서만 g로 환산한다 (litreIsAmount).
 */
function numberTokens(line: string): NumberToken[] {
  let tokens = tokenCache.get(line);
  if (tokens === undefined) tokenCache.set(line, (tokens = scanNumbers(line)));
  return tokens;
}
/**
 * 글 하나를 읽는 동안 같은 조각의 숫자 토큰을 다시 뽑지 않게 기억해 둔다 (조각 하나를 여러 판정이 거듭 묻는다) — 결과는 같고 시간만
 * 줄인다. parseRecipeText가 시작과 끝에서 비운다. 돌려준 배열은 고치지 않는다
 */
const tokenCache = new Map<string, NumberToken[]>();
function scanNumbers(line: string): NumberToken[] {
  const tokens: NumberToken[] = [];
  // "1 lb 2 oz"는 한 수량 — lb 바로 뒤(공백 하나)의 oz는 앞 토큰에 더한다
  let lbEnd = -1;
  let litres: boolean | undefined;
  for (const match of line.matchAll(NUMBER_PATTERN)) {
    const unit = (match[3] ?? match[4])?.toLowerCase();
    let v: number;
    if (match[1] !== undefined) {
      const f = /^(?:([0-9]+)(?:[ \t]+|과[ \t]*))?([0-9]+)\/([0-9]+)$/u.exec(match[1]);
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
    // 액량 온스("12 fl oz water", "14 fluid ounces")는 리터처럼 액체 재료 줄에서만 양이다 (29.57 ml)
    const fluid = unit !== undefined && /^fl/u.test(unit);
    let [kind, factor]: [NumberKind, number] =
      unit === undefined
        ? ['bare', 1]
        : (LITRE_UNITS.has(unit) || fluid) && !(litres ??= litreIsAmount(line))
          ? ['measure', 1]
          : fluid
            ? ['mass', FLUID_OUNCE]
            : (UNITS[unit] ?? ['measure', 1]);
    // 조사가 붙은 단위는 값만 환산한다 ("밀가루 1kg에" → 1000) — 리터는 액체 재료 줄이 아니면 양이 아니다
    if (match[3] === undefined && match[4] !== undefined && kind === 'mass') kind = 'bare';
    v *= factor;
    if (!Number.isFinite(v)) continue;
    if (unit !== undefined && OZ_UNITS.has(unit) && match.index === lbEnd && /^\s/u.test(match[0])) {
      tokens[tokens.length - 1].value += v;
      lbEnd = -1;
      continue;
    }
    tokens.push({
      value: v,
      kind,
      imperial: unit !== undefined && (IMPERIAL_UNITS.has(unit) || fluid),
      litre: unit !== undefined && LITRE_UNITS.has(unit),
      written: match[3] === undefined && match[4] !== undefined && kind === 'bare',
    });
    lbEnd = unit !== undefined && LB_UNITS.has(unit) ? match.index + match[0].length : -1;
  }
  return tokens;
}

/**
 * 짝이 맞는 가장 바깥 괄호의 [여는 자리, 닫는 자리] — 짝 없는 ')'(":)", "1) … 2) …")나 '('는 괄호가 아니다.
 * 괄호 속 메모 끝의 ":("("Water 350g (I only had 340g :( )")가 닫는 괄호를 가져가지 않게 한다
 */
function parenSpans(line: string): [number, number][] {
  if (!line.includes(')')) return [];
  const open: number[] = [];
  const pairs: [number, number][] = [];
  for (let i = 0; i < line.length; i++) {
    // 이모티콘의 입(":(", ";-(" — 뒤가 글자·숫자가 아닐 때)은 괄호를 열지 않는다
    if (line[i] === '(') {
      if (!(/[:;=]-?$/u.test(line.slice(Math.max(0, i - 2), i)) && !/^[\p{L}\p{N}]/u.test(line.slice(i + 1, i + 3)))) open.push(i);
    } else if (line[i] === ')' && open.length > 0) pairs.push([open.pop()!, i]);
  }
  // 여는 자리 순으로 훑어 다른 짝 안에 든 짝을 뺀다
  pairs.sort((a, b) => a[0] - b[0]);
  const spans: [number, number][] = [];
  let end = -1;
  for (const pair of pairs) {
    if (pair[0] < end) continue;
    spans.push(pair);
    end = pair[1];
  }
  return spans;
}

/** 괄호 밖의 글 — 짝이 맞는 괄호는 (겹친 괄호까지 통째로) 공백 하나로 바꾼다 */
function outsideParens(line: string): string {
  let out = '';
  let from = 0;
  for (const [a, b] of parenSpans(line)) {
    out += `${line.slice(from, a)} `;
    from = b + 1;
  }
  return out + line.slice(from);
}

/**
 * 줄의 그램 수량 — 괄호 밖 무게 단위 → 전체 무게 단위 → 괄호 밖 단위 없는 수 → 전체 단위 없는 수 순.
 * 괄호 안 부연("500g (강력 400 + 통밀 100)")이 그램을 가리지 않고,
 * "1 1/2 cups (340g)"에서는 컵 수가 아니라 괄호 안 340g을 쓴다.
 * 같은 그룹에 수가 2개 이상이고 '+'·plus가 있으면 합산("물 100g + 50g", "700g water plus 50g"), 아니면 마지막 값 —
 * 무게가 괄호 속에만 있으면 첫 값이다: 괄호 속에서는 양을 먼저 적고 메모가 따른다 ("Water (350g; hold back 25g until …)",
 * "Sugar (50g, 25g per half)", "Yeast (3g instant, or 9g fresh)", "Water (350g) (reserve 25g)"). 무게가 적힌 괄호 사이에 이름이
 * 또 나오면("Flour: 100% (1000g) – 80% bread flour (800g)") 저마다 제 이름 뒤의 양이라 마지막 값이다
 */
function pickGrams(line: string): number | undefined {
  const outer = outsideParens(line);
  let outerTokens = numberTokens(outer);
  let allTokens = numberTokens(line);
  // 미터법 무게가 함께 적혀 있으면 oz·lb 환산값 대신 적힌 g을 쓴다
  if (allTokens.some((t) => t.kind === 'mass' && !t.imperial)) {
    outerTokens = outerTokens.filter((t) => !t.imperial);
    allTokens = allTokens.filter((t) => !t.imperial);
  }
  const groups: [NumberToken[], string][] = [
    [outerTokens.filter((t) => t.kind === 'mass'), outer],
    [allTokens.filter((t) => t.kind === 'mass'), line],
    // 조사가 붙은 단위의 양이 맨 수보다 먼저다 — "버터 100g을 4등분"
    [outerTokens.filter((t) => t.written === true), outer],
    [outerTokens.filter((t) => t.kind === 'bare'), outer],
    [allTokens.filter((t) => t.kind === 'bare'), line],
  ];
  for (const [group, [tokens, source]] of groups.entries()) {
    if (tokens.length === 0) continue;
    if (tokens.length >= 2 && (source.includes('+') || containsWord(source, 'plus'))) {
      return tokens.reduce((a, t) => a + t.value, 0);
    }
    return tokens[group === 1 && !namedBetweenParens(line) ? 0 : tokens.length - 1].value;
  }
  return undefined;
}

/** 무게가 적힌 첫 괄호와 마지막 괄호 사이(다른 괄호의 속은 빼고)에 글자가 있는가 — 뒤의 괄호가 다른 이름의 양이다 */
function namedBetweenParens(line: string): boolean {
  const spans = parenSpans(line);
  const mass = spans.filter(([a, b]) => numberTokens(line.slice(a + 1, b)).some((t) => t.kind === 'mass'));
  if (mass.length < 2) return false;
  const [from, to] = [mass[0][1], mass[mass.length - 1][0]];
  let at = from + 1;
  for (const [a, b] of spans) {
    if (a <= from || a > to) continue;
    if (/\p{L}/u.test(line.slice(at, a))) return true;
    at = b + 1;
  }
  return false;
}

function hasAmount(tokens: NumberToken[]): boolean {
  return tokens.some((t) => t.kind === 'mass' || t.kind === 'bare');
}

/** 낱말 목록 가운데 하나라도 들어 있는가 (대소문자 무시) — 목록의 낱말은 소문자로 적는다 */
function contains(line: string, keywords: string[]): boolean {
  const lower = line.toLowerCase();
  return keywords.some((k) => lower.includes(k));
}

/**
 * 단어 경계 매칭 — Swift(ICU)의 \b는 한글·악센트 문자도 단어 문자로 취급하므로
 * JS의 ASCII \b 대신 유니코드 lookaround로 같은 의미를 구현한다.
 * (예: "lait fermenté"의 ferment는 단어 경계가 아니다)
 */
function containsWord(line: string, word: string): boolean {
  let pattern = wordPatterns.get(word);
  if (!pattern) wordPatterns.set(word, (pattern = new RegExp(`(?<![\\p{L}\\p{M}\\p{N}_])${word}(?![\\p{L}\\p{M}\\p{N}_])`, 'iu')));
  return pattern.test(line);
}
const wordPatterns = new Map<string, RegExp>();

/** 알곡·플레이크로 적은 곡물 — 반죽에 섞는 부재료다 ("Cooked kamut berries 100g", "Rye berries 100g (soaked)", "spelt flakes") */
const GRAIN_KERNELS = /(?<![\p{L}\p{N}])(?:kamut|khorasan|spelt|rye|wheat|einkorn|emmer)[ \t]+(?:berries|kernels|flakes|groats)(?![\p{L}\p{N}])/iu;
/** 빻아 쓴다는 말 — 그 알곡은 밀가루다 ("500g wheat kernels, milled", "fresh-milled wheat berries", "Rye flakes flour") */
const GRAIN_MILLED = /(?<![\p{L}\p{N}])(?:milled|ground|flour|moulu(?:e?s)?)(?![\p{L}\p{N}])/iu;
function matchesFlour(line: string): boolean {
  // "코코아가루"·"시나몬가루"는 가루지만 밀가루가 아니다
  if (contains(line, ['코코아', '카카오', '시나몬', '계피', '말차', '녹차', '커피', '치즈가루', '마늘가루', '양파가루', '파슬리가루', '고춧가루', '카레가루'])) return false;
  // 익히거나 불린 카무트 알곡·플레이크는 반죽에 섞는 부재료다 ("삶은 카무트 80g", "카무트 플레이크 40g")
  // (영어도 같다 — 빻아 쓴다고 적은 알곡만 밀가루다)
  if (/(?:삶은|불린|찐|볶은|익힌)[ \t]*카무트|카무트[ \t]*(?:쌀|플레이크|알곡|통곡|알갱이)/u.test(line)) return false;
  if (GRAIN_KERNELS.test(line) && !GRAIN_MILLED.test(line)) return false;
  // T45/T65/T110 … — "밀T65"처럼 문자가 붙으면 매칭하지 않는다 (ICU \b 의미)
  if (/(?<![\p{L}\p{M}\p{N}_])t[0-9]{2,3}(?![\p{L}\p{M}\p{N}_])/iu.test(line)) return true;
  // 등급만 적은 밀가루 — "tipo 00", "tipo 0"
  if (/(?<![\p{L}\p{N}])tipo[ \t]?0{1,2}(?![\p{L}\p{N}])/iu.test(line)) return true;
  return (
    contains(line, [
      '밀가루', '가루', '강력', '중력', '박력', '호밀', '통밀', '스펠트', '세몰리나', '듀럼',
      '트레디션', 'flour', 'farine', 'rye', 'wheat', 'spelt', 'semolina', 'durum',
      'tradition', 'grau', '메밀', '옥수수가루', 'semola', 'manitoba', 'caputo', 'einkorn', 'emmer', 'kamut', '카무트',
    ]) ||
    // 우리밀·백밀·금강밀 (오트밀은 귀리), 약칭 BF·WW·AP
    /(?<!오트)(?<=[가-힣])밀(?![가-힣])/u.test(line) ||
    /(?<![\p{L}\p{M}\p{N}_])(?:BF|WW|AP|APF)(?![\p{L}\p{M}\p{N}_])/iu.test(line) ||
    // 'flour'·'farine' 없이 쓴 밀가루 이름 — 그 낱말이 재료 이름의 전부일 때만 ("Wholemeal 75g", "50 g de seigle",
    // "600g strong white"; "whole grain mustard"·"flocons d'épeautre"는 아니다)
    (BARE_FLOUR.test(line) && BARE_FLOUR_NAME.test(ingredientName(outsideParens(line))))
  );
}
const BARE_FLOUR = /wholemeal|whole[ \t-]?grain|strong[ \t]+white|seigle|épeautre/iu;
const BARE_FLOUR_NAME =
  /^(?:(?:de|of)[ \t]+|d['’])?(?:wholemeal|whole[ \t-]?grain|strong[ \t]+white|seigle|(?:(?:petit|grand)[ \t]+)?épeautre)$/iu;

const POOLISH_KEYWORDS = ['풀리시', '풀리쉬', '폴리쉬', '폴리시', 'poolish'];

const LEVAIN_KEYWORDS = [
  '르방', 'levain', '스타터', 'starter', '발효종', '사전반죽', 'biga', ...POOLISH_KEYWORDS,
  '사워종', 'lievito madre', 'pasta madre', 'masa madre', 'preferment', '천연효모', 'wild yeast',
];

/**
 * 비가(biga) — '비가'는 흔한 낱말("비가 와서 …", "비가 3일째 …")이라 줄 머리(번호 "①" 뒤)에서 그 낱말이나 '비가 재료'·'비가
 * 반죽' 뒤에 꾸밈 기호만 남거나("[비가]", "<비가>") 양(숫자 + 단위 또는 숫자만)·괄호·쌍점·'만들기'가 뒤따를 때만 발효종으로 본다
 * ('비가종'과, 때를 앞세운 "전날 비가 만들기"도 같다).
 * 꾸밈 기호의 꼴은 공백의 꼴과 따로 본다 — 둘을 잇대면 긴 공백에서 자리마다 줄 끝까지 다시 훑는다
 */
function matchesBiga(line: string): boolean {
  return (
    contains(line, ['biga']) ||
    // 괄호로 묶은 머리글은 뒤에 때를 적어도 머리글이다 — "[비가] 전날 저녁, 16시간", "<비가> 전날 밤"
    /^[ \t]*[[<〈]?비가종?(?:[ \t]?(?:재료|반죽))?[\]>〉]/u.test(line) ||
    /^[^\p{L}\p{N}]*(?:[①-⑳][^\p{L}\p{N}]*)?(?:(?:전날|하루[ \t]?전|미리)(?:[ \t]?(?:밤|저녁|아침))?[ \t]+)?비가종?(?:[ \t]?(?:재료|반죽))?(?=[^\p{L}\p{N}]*$|[ \t]*(?:[(:]|만들기|[0-9][0-9.,]*[ \t]*(?:%|kg|㎏|키로|킬로|g|gr|gram(?:me)?s?|그램|ml|oz|ounces?|lbs?|pounds?)?(?![\p{L}\p{N}])))/iu.test(
      line,
    )
  );
}

/**
 * 르방(사전발효종) 줄·이름 — 스펀지·중종(붙여 쓴 '중종반죽'·'스펀지반죽', '사전 반죽' 포함. '중종법'은 아니다). '르뱅쿠키'는 과자 이름,
 * 'leavening'은 팽창제, "사워 크림"·"사워 체리"·"sponge
 * cake"는 다른 재료, "kefir culture"는 유제품 종균, 괄호 속의 discard("raisins (soaked, liquid discarded)", "(discard the
 * liquid)")는 버린다는 말이라 제외. 접종량(inoculation)은 르방의 양을 가리키는 말이다
 */
function matchesLevain(line: string): boolean {
  return (
    contains(line, LEVAIN_KEYWORDS) ||
    matchesBiga(line) ||
    LEVAIN_WORD.test(line) ||
    containsWord(outsideParens(line), 'discards?') ||
    /르뱅(?!\s*쿠키)|사워(?![가-힣]|[ \t]*(?:크림|체리|밀크|소스))|(?:스[펀폰]지|중종)(?:반죽)?(?![가-힣])|사전[ \t]반죽|접종량/u.test(line) ||
    // 무게나 %를 붙여 재료로 적은 'sourdough'(그 낱말이 이름의 전부일 때)는 르방이다 — "Sourdough 20%", "Sourdough 100g"
    (/[0-9][ \t]*(?:%|kg|g)(?![\p{L}\p{N}])/iu.test(line) && /^sourdough$/iu.test(ingredientName(outsideParens(line))))
  );
}
const LEVAIN_WORD =
  /(?<![\p{L}\p{M}\p{N}_])(?:ferment|leaven|inoculation|(?<!(?:kefir|yogh?urt)[ \t])culture|rye sour|sponge(?![ \t]+(?:cake|flour|fingers?|mix)))(?![\p{L}\p{M}\p{N}_])/iu;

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

/**
 * 물(생수·온수·냉수 포함) — 물엿·시럽은 제외, eau는 단어 단위(gâteau 방지). 한글 '물'은 꾸미는 말에 붙여 써도 물이다
 * ("찬물", "차가운물", "1차물", "실온물", "탕종물" — 꾸미는 말은 끝이 없다). 물이 아닌 이름씨의 끝 글자(추출물·곡물·충전물·준비물·
 * 해물·나물·전분물·결과물 …, '드물다')와 물기("물기 제거", "물기 뺀 올리브")만 아니다
 */
function matchesWater(line: string): boolean {
  return ((KO_WATER.test(line) || contains(line, ['생수', '온수', '냉수', 'water', 'h2o'])) && !contains(line, ['물엿', '시럽', 'syrup'])) || containsWord(line, 'eau');
}
const KO_WATER = /(?<!추출|곡|충전|준비|혼합|내용|첨가|건조|해산|농산|수산|축산|부산|결과|완성|산출|폐기|발효|배양|농축|고형|먹|탄수화|해|나|건어|전분|식|동|건|선|드|꿀|설탕|국|생|보|사|유)물(?!기)/u;

function matchesSalt(line: string): boolean {
  // "beurre demi-sel"의 sel은 소금이 아니다
  return contains(line, ['소금', '천일염', '소곰']) || containsWord(line, 'salt') || containsWord(line, '(?<!-)sel');
}

const BASSINAGE_KEYWORDS = ['바시나주', '바시나쥬', 'bassinage', '조절수', '조정수', '후가수'];
const BASSINAGE_WORD = new RegExp(BASSINAGE_KEYWORDS.join('|'), 'iu');
const MILK_KEYWORDS = ['우유', 'milk', 'lait'];
const EGG_KEYWORDS = ['계란', '달걀', '전란', 'egg', 'oeuf', 'œuf'];
/** 우유 — 분유·밀크 초콜릿은 액체가 아니다 ("milk powder", "nonfat dry milk", "lait en poudre", "우유분말", "milk chocolate chips") */
function matchesMilk(line: string): boolean {
  return contains(line, MILK_KEYWORDS) && !DRY_MILK.test(line);
}
const DRY_MILK =
  /milk[ \t]+(?:powder|chocolate)|(?:dry|dried|powdered)[ \t]+(?:\p{L}+[ \t]+)?milk|lait[ \t]+en[ \t]+poudre|poudre[ \t]+de[ \t]+lait|chocolat[ \t]+au[ \t]+lait|우유[ \t]?(?:분말|가루|파우더)|분유/iu;
/** 달걀 — 'eggplant'처럼 다른 낱말의 일부는 아니다 */
function matchesEgg(line: string): boolean {
  return (contains(line, EGG_KEYWORDS) && !/egg(?=plant|nog)/iu.test(line)) || EGG_PART.test(line);
}
/** 달걀의 일부 — 노른자·흰자 ("1 yolk (20g)", "노른자 1개(20g)"; 프랑스어 jaune은 낱개로 센 것만: "1 jaune (20 g)") */
const EGG_PART = /(?<![\p{L}\p{N}])yolks?(?![\p{L}\p{N}])|노른자|흰자|난황|난백|(?<![\p{L}\p{N}.,])[0-9]{1,2}[ \t]+jaunes?(?![\p{L}\p{N}])/iu;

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
const NEWLINES = /\r\n|[\n\r\v\f\u0085\u2028\u2029]/u;

/**
 * NFC 정규화 + 폭 없는 공백(U+200B)·BOM(U+FEFF) 제거 — 두 글자는 웹(trim·\s)과 iOS(CharacterSet.whitespaces)가
 * 공백으로 보는지가 서로 반대라, 그것만 든 줄(편집기가 빈 문단에 넣는다)을 한쪽만 빈 줄로 본다.
 * 로마자·숫자 옆이면 띄어쓰기 대신 쓴 것으로 보고 공백으로 바꾼다("10g⟨U+200B⟩salt", "water⟨U+200B⟩300g") —
 * 수 안("3⟨U+200B⟩50g")과 한글 낱말 안("강⟨U+200B⟩력분")은 그냥 붙인다
 */
function normalizeText(text: string): string {
  return halfWidth(text.normalize('NFC'))
    .replace(/(?<=[0-9])[\u200B\uFEFF]+(?=[0-9])/gu, '')
    .replace(/(?<=[A-Za-z0-9])[\u200B\uFEFF]+(?=[\p{L}\p{N}])|(?<=[\p{L}\p{N}])[\u200B\uFEFF]+(?=[A-Za-z0-9])/gu, ' ')
    .replace(/[\u200B\uFEFF]/gu, '')
    // 붙여넣기에서 바뀐 공백(NBSP류 — 프랑스어 조판의 "500 g", "30 °C")은 보통 공백이다. 천 단위를 가른 자리("1 000 g")만 그대로 둔다
    .replace(/(?<![0-9])[\u00A0\u202F\u2009]|[\u00A0\u202F\u2009](?![0-9]{3}(?![0-9]))/gu, ' ')
    // PDF에서 복사한 합자(ﬁ·ﬂ …)는 풀어 쓴다 — "Bread ﬂour", "ﬁlling" (iOS는 대소문자 무시 비교가 이미 풀어 읽는다)
    .replace(/[\uFB00-\uFB06]/gu, (c) => LIGATURES[c.charCodeAt(0) - 0xfb00])
    // 분수 글자는 풀어 쓴다 — "½ tsp" → "1/2 tsp", "1½fl oz" → "1 1/2fl oz"
    .replace(/([0-9]?)([¼½¾⅓⅔⅛])/gu, (_, whole: string, f: string) => `${whole === '' ? '' : `${whole} `}${FRACTIONS[f]}`)
    // 사진 인식이 숫자를 글자로 읽은 것 — 무게 단위 바로 앞의 "5OOg"·"l00g"만 고친다 ("1 l"·"Oil 5g"는 그대로).
    // l·I는 뒤에 진짜 숫자나 대문자 O가 있을 때만 1이다 — 낱말 "log"는 그대로
    .replace(/(?<![\p{L}\p{N}])[lI](?=[0-9Oo]{1,4}[ \t]?(?:kg|g|ml)(?![\p{L}\p{N}]))(?=[Oo]{0,3}[0-9O])/gu, '1')
    .replace(/(?<=[0-9][Oo]{0,3})[Oo](?=[0-9Oo]{0,3}[ \t]?(?:kg|g|ml)(?![\p{L}\p{N}]))/gu, '0');
}

/** 전각 로마자 칸(U+FF01–FF5E)의 글자 */
const FULL_WIDTH = /[\uFF01-\uFF5E]/u;
const LINE_PARTS = /(\r\n|[\n\r\v\f\u0085\u2028\u2029])/u;

/**
 * 한중일 입력기의 전각 숫자·로마자와 ％ ： （ ）("강력분 ５００ｇ", "소금 ２％", "물（３０도）")는 반각으로 읽는다 — 줄마다. NFKC는
 * ½·㎏·위 첨자까지 바꾸므로 쓰지 않는다. 앱 배합표의 제목 줄과, 쓴 그대로 앱 배합표 행인 줄은 그대로 둔다 — 앱이 쓴 행의 전각 글자는
 * 사용자가 지은 이름에만 있다("〔빵：실험，２차〕", "우유（전지）  50.0 g  (10.0%)"). 한 수 안에 두 폭이 섞인 행("１０0%")은 쓴 그대로가 아니다
 */
function halfWidth(text: string): string {
  if (!FULL_WIDTH.test(text)) return text;
  const parts = text.split(LINE_PARTS);
  // 줄 머리 차례 번호(전각 마침표)의 번호. 앞이나 뒤의 줄(빈 줄은 건넌다)이 이어지는 번호로 시작하면 차례 번호다 — 단위가 붙은 소수로도
  // 읽히는 줄("１．５ｋｇ 강력분")은 차례 번호인 줄에 이어질 때만 그 증거가 된다
  const leads = parts.map((p, i) => (i % 2 === 0 ? listLead(p) : null));
  const loose = leads.map((n, i) => n !== null && looseLead(parts[i]));
  const listed = leads.map(() => false);
  const link = (i: number, step: number) => {
    let j = i + step;
    while (j >= 0 && j < parts.length && /^[\p{Zs}\t]*$/u.test(parts[j])) j += step;
    return j >= 0 && j < parts.length && leads[j] === leads[i]! + Math.sign(step) && (!loose[j] || listed[j]);
  };
  for (let i = 0; i < parts.length; i += 2) if (leads[i] !== null && link(i, -2)) listed[i] = true;
  for (let i = parts.length - 1; i >= 0; i -= 2) if (leads[i] !== null && !listed[i] && link(i, 2)) listed[i] = true;
  let prefix: string | null = null;
  for (let i = 0; i < parts.length; i += 2) {
    const title = APP_FICHE_TITLE.exec(plainSpaces(parts[i]));
    if (title) prefix = title[1];
    else if (FULL_WIDTH.test(parts[i]) && !(prefix !== null && !MIXED_DIGITS.test(parts[i]) && ficheRow(parts[i], prefix))) parts[i] = halfWidthLine(parts[i], listed[i]);
  }
  return parts.join('');
}

/** 반각 숫자와 전각 숫자가 맞붙은 수 */
const MIXED_DIGITS = /[0-9][\uFF10-\uFF19]|[\uFF10-\uFF19][0-9]/u;

/** 줄 머리 — 들여쓰기, 글머리 기호(두 자까지), step/étape */
const LIST_LEAD = String.raw`^[ \t\u3000]*(?:[^\p{L}\p{N} \t\u3000]{1,2}[ \t\u3000]*)?(?:(?:step|[ée]tape)[ \t]*)?`;
/** 줄 머리의 차례 번호와 전각 마침표 ("１．오토리즈", "- 2．350g 물") */
const FULL_WIDTH_LIST = new RegExp(String.raw`${LIST_LEAD}([0-9\uFF10-\uFF19]{1,2})\uFF0E`, 'iu');
/** 줄 머리의 차례 번호 뒤 전각 마침표와 글자가 붙은 수 ("2．6개로 분할", "3．5시간 발효", "１．５ｋｇ") */
const LEAD_WORD = new RegExp(String.raw`${LIST_LEAD}[0-9]{1,2}\uFF0E[0-9]+\p{L}`, 'iu');

/** 차례 번호 뒤 전각 마침표 — 글자 앞이거나 소수로는 어색한 그램("1．500g", "3．10g") 앞 */
const LIST_MARK = new RegExp(String.raw`(${LIST_LEAD}[0-9]{1,2})\uFF0E(?:(?![0-9])[ \t]*|(?=(?:[0-9]{3,}|[0-9]0)[ \t]?g(?![\p{L}\p{N}])))`, 'iu');
/** 번호가 이어지는 줄의 차례 번호 뒤 전각 마침표 — 무엇이 따르든 */
const LISTED_MARK = new RegExp(String.raw`(${LIST_LEAD}[0-9]{1,2})\uFF0E[ \t]*`, 'iu');

/** 줄 머리 차례 번호의 값 (전각 마침표가 따를 때만, 0은 아니다 — 아니면 null) */
function listLead(line: string): number | null {
  if (!line.includes('\uFF0E')) return null;
  const m = FULL_WIDTH_LIST.exec(line);
  const n = m ? Number(m[1].replace(/[\uFF10-\uFF19]/gu, (c) => String.fromCharCode(c.charCodeAt(0) - 0xfee0))) : 0;
  return n > 0 ? n : null;
}

/**
 * 줄 머리의 번호가 단위가 붙은 한두 자리 소수로도 읽히는가 ("１．５ｋｇ 강력분", "1．8g 소금" — "１．５００ｇ"·"1．350 ml"·"３．１０ｇ"·
 * "２．６개"는 아니다)
 */
function looseLead(line: string): boolean {
  const mapped = widthMapped(line);
  return LOOSE_DECIMAL.test(mapped) && !LIST_MARK.test(mapped);
}

/**
 * 전각 숫자·로마자와 ％ ： （ ）를 반각으로 — 전각 숫자를 쓴 줄(전각 입력 모드)의 전각 공백은 띄어쓰기, 수 사이의 물결표는 범위, 글자 앞의
 * 샵은 해시태그다 ("２５０ｇ　ｘ　２개", "３５０～３７０ｇ", "＃르방１００ｇ")
 */
function widthMapped(line: string): string {
  const mapped = line.replace(/[\uFF10-\uFF19\uFF21-\uFF3A\uFF41-\uFF5A\uFF05\uFF1A\uFF08\uFF09]/gu, (c) => String.fromCharCode(c.charCodeAt(0) - 0xfee0));
  return /[\uFF10-\uFF19]/u.test(line)
    ? mapped.replace(/\u3000/gu, ' ').replace(/(?<=[0-9])\uFF5E(?=[0-9])/gu, '~').replace(/\uFF03(?=\p{L})/gu, '#')
    : mapped;
}

/** 수 뒤의 단위(% 포함) */
const UNIT_AFTER = String.raw`[ \t\u00A0\u202F\u2009]*(?:%|${MASS_UNITS})(?![\p{L}\p{M}\p{N}_])`;
/** 줄 머리의 단위가 붙은 소수 ("１．５ｋｇ 강력분", "0．5g 이스트") */
const LEAD_DECIMAL = new RegExp(String.raw`${LIST_LEAD}[0-9]{1,2}\uFF0E[0-9]+${UNIT_AFTER}`, 'iu');
/** 줄 머리의 단위가 붙은 한두 자리 소수 */
const LOOSE_DECIMAL = new RegExp(String.raw`${LIST_LEAD}[0-9]{1,2}\uFF0E[0-9]{1,2}${UNIT_AFTER}`, 'iu');
/**
 * 단위가 따르는 수 안의 전각 쉼표 — 한 자리 묶음의 천 단위("１，０００ｇ")와, 한두 자리 수 뒤의 0으로 끝나지 않는 한두 자리 소수("1，5kg",
 * "9，5g")만 수 안이다. "350，370g"·"70，350g"·"2，10g"은 두 수다
 */
const FULL_WIDTH_COMMA = new RegExp(String.raw`(?<![0-9.,])(?:([0-9])\uFF0C(?=[0-9]{3}${UNIT_AFTER})|([0-9]{1,2})\uFF0C(?=[0-9]?[1-9]${UNIT_AFTER}))`, 'giu');
/** 단위가 따르는 수 앞에 남은 전각 쉼표 — 두 수를 가른다("350，370g", "2，10g". 등급 이름 뒤 "T65，400g"는 아니다) */
const UNIT_COMMA_LEFT = new RegExp(String.raw`(?<![\p{L}\p{N}.,])[0-9]+\uFF0C(?=[0-9]+${UNIT_AFTER})`, 'iu');
/** 단위 없는 수의 천 단위 전각 쉼표 — 앞 묶음이 한두 자리일 때만("１，０００ 밀가루", "12，500" — "300，200 물"은 두 수, "T65，380 g"은 이름과 양) */
const FULL_WIDTH_THOUSANDS = new RegExp(String.raw`(?<![0-9.,])([0-9]{1,2})\uFF0C(?=[0-9]{3}(?![0-9]))(?![0-9]{3}${UNIT_AFTER})`, 'giu');
/** 글자가 따르지 않는 한두 자리 소수의 전각 쉼표 — 표 칸의 소수("Sel;２，1;21", "4，6/5". 날짜 "March ３，２０２４"는 아니다) */
const FULL_WIDTH_DECIMAL = /(?<=[0-9])\uFF0C(?=[0-9]{1,2}(?![0-9]))(?![0-9]+[ \t\u00A0\u202F\u2009]*\p{L})/gu;

/** 한 줄의 전각 글자를 반각으로. listed — 앞이나 뒤 줄이 이어지는 차례 번호(전각 마침표)로 시작한다 */
function halfWidthLine(line: string, listed: boolean): string {
  const mapped = widthMapped(line);
  // 줄 머리의 차례 번호 뒤 전각 마침표는 목록 기호다 — "１．강력분", 번호가 이어지는 줄("１．오토리즈 / ２．１차 발효"), 소수로는 어색한
  // 그램("１．５００ｇ 강력분", "３．１０ｇ 소금"). 단위가 붙은 수 앞이면 소수점이고("１．５ｋｇ"), 단위가 아닌 글자가 붙은 수 앞("2．6개로
  // 분할")이면 그 줄은 쓴 그대로 둔다
  if (!listed && LEAD_WORD.test(mapped) && !LIST_MARK.test(mapped) && !LEAD_DECIMAL.test(mapped)) return line;
  const t = mapped
    .replace(listed ? LISTED_MARK : LIST_MARK, '$1. ')
    // 수 사이의 전각 마침표는 소수점이다. 수 사이의 쉼표는 단위가 따르는 수("１，０００ｇ", "1，5kg"), 한두 자리 묶음의 천 단위("１，０００
    // 밀가루"), 글자가 따르지 않는 한두 자리 소수("Sel;２，1;21")에서만 소수점·천 단위고, 그 밖에는 두 수를 가른다("3，4등분", "300，200
    // 물") — 단위 앞이면 그 줄은 쓴 그대로 둔다("350，370g"). 전각 쉼표는 제 폭에 띄어쓰기를 품은 쉼표라 글자·수 앞이면 띄어 쓴다
    // ("５００ｇ，물 ３５０ｇ")
    .replace(/(?<=[0-9])\uFF0E(?=[0-9])/gu, '.')
    .replace(FULL_WIDTH_COMMA, '$1$2,');
  if (UNIT_COMMA_LEFT.test(t)) return line;
  const s = t
    .replace(FULL_WIDTH_THOUSANDS, '$1,')
    .replace(FULL_WIDTH_DECIMAL, ',')
    .replace(/\uFF0C(?=[\p{L}\p{N}(])/gu, ', ')
    .replace(/\uFF0C/gu, ',');
  return HALF_WIDTH_KEPT.test(s) ? line : s;
}

/**
 * 옮기지 않은 전각 기호가 수에 붙어 있거나(／ ． ～ ＄ …) 재료·수를 잇고 가르는 기호(＝ ＋ ／ ＆ ； ｜)인 줄 — 그 줄은 그대로 둔다. 수만
 * 반각이 되면 "１／２컵"·"１컵 ＝ ２４０ｍｌ"·"Ｎｏ．２"·"３００ｇ＋５０ｇ"의 수가 재료의 양이 된다 ("＜유기농＞"·"ｅ．ｇ．"은 그대로 두고 읽는다)
 */
const HALF_WIDTH_KEPT = /[\uFF1D\uFF0B\uFF0F\uFF06\uFF1B\uFF5C]|(?<=[0-9])[\uFF01-\uFF5E]|[\uFF01-\uFF5E](?=[0-9])/u;

const FRACTIONS: Record<string, string> = { '¼': '1/4', '½': '1/2', '¾': '3/4', '⅓': '1/3', '⅔': '2/3', '⅛': '1/8' };
/** U+FB00–FB06 합자를 풀어 쓴 글자 */
const LIGATURES = ['ff', 'fi', 'fl', 'ffi', 'ffl', 'st', 'st'];

/**
 * 파싱 전 전체 텍스트 정리 (NFC 정규화 — iOS localizedCaseInsensitiveContains의 정준 동등성 대응).
 * 앱 배합표의 제목 줄과 재료 행은 이름을 그대로 돌려줘야 하므로("캉파뉴 #2") SNS 토큰을 걷지 않는다
 */
export function cleanForParsing(text: string): string {
  let prefix: string | null = null;
  return normalizeText(text)
    .split(NEWLINES)
    .map((l) => {
      const title = APP_FICHE_TITLE.exec(plainSpaces(l));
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
 * 도 기호 없는 "230C"·"450 F"는 두세 자리 수 + 대문자 C·F일 때 온도다 ("200 c.c."는 부피, "Vitamin C 2g"의 C는 이름)
 */
function stripTemperatures(line: string): string {
  // 그 줄의 양이 온도와 한 괄호에 들어 있는가 (괄호 밖에 양이 없다 — 괄호가 여럿이어도 한 번만 본다)
  let inside: boolean | undefined;
  return dropParens(line, (inner) => {
    if (!/[°º]|℃|℉|온도|[0-9][ \t]*도/u.test(inner)) return false;
    // 온도가 적힌 괄호는 통째로 걷는다 — 그 줄의 양이 든 괄호면 무게가 적힌 조각은 남긴다 ("Water (350g, 30°C)" → "Water (350g)")
    if (!PAREN_MASS.test(inner) || !(inside ??= !hasAmount(numberTokens(outsideParens(line))))) return '';
    return `(${inner.split(/[,;]/u).filter((piece) => PAREN_MASS.test(piece)).join(',')})`;
  })
    .replace(
      /(?<![0-9])(?:([0-9]+(?:[.,][0-9]+)?)((?:[ \t]*(?:[°º][CcFf]?|℃|℉|도))?)(?:[ \t]*(?:[~〜～]|(to|à))[ \t]*|[–-]))?([0-9]+(?:[.,][0-9]+)?)[ \t]*(?:[°º][CcFf]?|℃|℉|도씨?(?:쯤|정도|에서는|에서|에선|에는|에|로는|로|까지|부터|보다|의|가|는|를|이상|이하|면)*(?![가-힣A-Za-z]))/gu,
      (_, first: string | undefined, mark: string | undefined, word: string | undefined, second: string) => {
        // to·à로 이은 앞 수는 도 표시가 없으면 뒤 수와 비슷할 때만 온도 범위다 ("24 à 25°C" — "eau 350 à 25°C"의 350은 양이다)
        if (first === undefined || word === undefined || mark !== '') return '';
        const ratio = Number(second.replace(',', '.')) / Number(first.replace(',', '.'));
        return ratio >= 0.75 && ratio <= 1.34 ? '' : `${first} `;
      },
    )
    .replace(/(?<![0-9])[0-9]+(?:[.,][0-9]+)?[ \t]*(?:degrees?|degrés?)(?:[ \t]*[CF])?(?![A-Za-z])/giu, '')
    .replace(
      /(?<![A-Za-z0-9.,])(?:[0-9]{2,3}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{2,3}[ \t]?[CF](?![A-Za-z0-9])/gu,
      '',
    )
    // 한 자리 수는 at·à 뒤에서만 온도다 — "24h at 4C", "Retard at 5 C"
    .replace(/(?<![\p{L}\p{N}])((?:[Aa]t|à|@)[ \t])[0-9][ \t]?[CF](?![A-Za-z0-9])/gu, '$1');
}

/**
 * 짝이 맞는 가장 바깥 괄호마다 rewrite가 돌려준 글로 바꾼다 (false면 그대로 둔다) — 괄호 하나씩만 보므로 여는 괄호가
 * 길게 이어진 줄에서도 글 길이만큼만 걸린다
 */
function dropParens(line: string, rewrite: (inner: string) => string | false): string {
  let out = '';
  let from = 0;
  for (const [a, b] of parenSpans(line)) {
    const next = rewrite(line.slice(a + 1, b));
    if (next === false) continue;
    out += line.slice(from, a) + next;
    from = b + 1;
  }
  return from === 0 ? line : out + line.slice(from);
}

/** 달 이름 + 날짜나 해 — "Dec 12, 2026", "March 3", "March 2024" */
const MONTH_DAY =
  /(?<![\p{L}\p{N}])(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)(?!\p{L})\.?[ \t]+(?:(?:19|20)[0-9]{2}|[0-9]{1,2}(?:st|nd|rd|th)?(?:,?[ \t]+(?:19|20)[0-9]{2})?)(?![0-9:]|[.,][0-9]|[ \t]*(?:%|kg|㎏|g|gr|grams?|ml|oz|lbs?)(?![\p{L}\p{N}]))/giu;
/** 날짜 + 달 이름 — "12 Oct", "3rd March 2026". 달 이름을 대문자로 시작했을 때만 ("Butter 30 may be softened"의 may는 아니다) */
const DAY_MONTH =
  /(?<![\p{L}\p{N}.,:/])[0-9]{1,2}(?:st|nd|rd|th)?[ \t]+(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|June?|July?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)(?!\p{L})\.?(?:,?[ \t]+(?:19|20)[0-9]{2})?/gu;

/** 총 밀가루를 적은 줄 */
const FLOUR_BASIS = /총[ \t]*밀가루|밀가루[ \t]*(?:총|합계)|total[ \t]+(?:\p{L}+[ \t]+)?flour|flour[ \t]+total|farine[ \t]+totale|total[ \t]+de[ \t]+farine/iu;
/** 반죽 무게의 합계 — 총 밀가루가 르방 속 밀가루까지 더한 값인지와는 상관없다 */
const DOUGH_TOTAL = /반죽|dough|pâte|weight|무게|중량/iu;
/** 합계를 가리키는 낱말 */
const TOTAL_WORD = /총|합계|total/iu;
/** 합계를 가리키는 말 — 앞의 전치사까지 ("165 g au total", "150g in total") */
const TOTAL_PHRASE = /(?:(?<![\p{L}\p{N}])(?:au|en|in)[ \t]+)?(?:총|합계|total)/iu;
/**
 * 합계 괄호 밖의 글이 낱개·스푼으로 센 재료인가 (무게·%가 없다) — 아는 재료(known)는 수가 없어도 되고 달걀은 단위 없이 센 수도
 * 낱개다 ("Eggs: 3"). 모르는 이름은 컵·스푼·낱개 단위가 붙은 수가 있어야 하고("2 sticks butter (226g total)") 빵·덩이를 센 것이나
 * 반죽을 가리키는 글이면 아니다 ("2 loaves (1800g total)", "반죽 2개 (총 900g)")
 */
function countedOnly(outer: string, known: boolean): boolean {
  const tokens = numberTokens(outer);
  if (known) return tokens.every((t) => t.kind === 'measure' || (t.kind === 'bare' && t.written !== true && matchesEgg(outer)));
  return tokens.length > 0 && tokens.every((t) => t.kind === 'measure') && pieceMatch(outer) === null && !DOUGH_TOTAL.test(outer) && /\p{L}/u.test(ingredientName(outer));
}
/** 프랑스어 날짜 — "3 mars 2024", "le 12 décembre", "1er mai" */
const DAY_MONTH_FR =
  /(?<![\p{L}\p{N}.,:/])(?:3[01]|[12]?[0-9])(?:er)?[ \t]+(?:janvier|f[ée]vrier|mars|avril|mai|juin|juillet|ao[ûu]t|septembre|octobre|novembre|d[ée]cembre)(?!\p{L})(?:[ \t]+(?:19|20)[0-9]{2})?/giu;
/** 괄호 속에 적힌 무게 */
const PAREN_MASS = new RegExp(String.raw`[0-9][ \t]*(?:${GRAM_UNITS})(?![\p{L}\p{N}])`, 'iu');
/** 가로×세로 치수 — 뒤에 무게 단위가 오면 치수가 아니다 ("2 x 900 g loaves") */
const PAREN_DIMENSION = /[0-9][ \t]*[x×][ \t]*[0-9]+(?![0-9]*[ \t]*(?:kg|g|ml)(?![\p{L}\p{N}]))/iu;
const PAREN_LENGTH = /[0-9](?:[ \t]*(?:cm|mm|센티|인치|inch)|["″”])/iu;

/**
 * 제목 끝에 적은 틀 — "Pain de mie pour un moule de 900 g", "Brioche pour 2 moules à cake", "(pour un moule de 24 cm)", "Sandwich
 * loaf for a 900g loaf tin", "… for one 2 lb loaf pan", "for a 9x5 loaf pan" (공백 뒤 자리에서는 시작하지 않는다 — 공백이 길게 이어진
 * 줄에서 자리마다 끝까지 훑지 않게)
 */
const TITLE_MOULD = new RegExp(
  String.raw`(?<![ \t])[ \t]*(?:[,–—-][ \t]*)?\(?(?<![\p{L}\p{N}])(?:pour[ \t]+(?:une?|deux|trois|[0-9]{1,2})[ \t]+moules?(?:[ \t]+à[ \t]+[\p{L}'’]+)?(?:[ \t]+(?:de[ \t]+)?[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[x×][ \t]*[0-9]+(?:[.,][0-9]+)?)*[ \t]?(?:kg|g|cm))?|for[ \t]+(?:(?:an?|one|two|three|[0-9]{1,2})[ \t]+)?(?:[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[x×][ \t]*[0-9]+(?:[.,][0-9]+)?)*(?:[ \t-]?(?:kg|g|lbs?|pounds?|oz|inch(?:es)?|in|cm|["″]))?[ \t-]+)?(?:(?:loaf|pullman)[ \t]+)?(?:tins?|pans?))\)?[ \t]*$`,
  'iu',
);
/** 제목 줄 끝의 틀을 뗀다 — 그 앞에 글자가 있고 양이 없을 때만 (틀뿐인 줄 "Pour un moule de 500 g"는 분량 줄이다) */
function dropTitleMould(line: string): string {
  const m = TITLE_MOULD.exec(line);
  const head = m ? line.slice(0, m.index) : '';
  return m && /\p{L}/u.test(head) && !hasAmount(numberTokens(head)) ? head : line;
}

/**
 * 그램이 아닌 수 — 치수("30x20 팬", "21.5 x 9.5 x 9.5cm"), 길이("20cm", '13" pan'), 비율("1:5:5"), 날짜("2026.12.12", "12월 12일",
 * "Dec 12, 2026"), 판·주차("ver.3", "3주차"), 서수("2nd fold", "1re vitesse"), 배수 고르기("1x", "(2X)"), 분할 무게("Ball at 280g"),
 * 대체 안내의 양("swap 50g of the flour for rye"), 문장 뒤에 이어 쓴 다음번 계획("…촘촘. 다음엔 물 390g으로.").
 * 합계를 적은 괄호는 통째로 걷고("본반죽 (총 900g)" → "본반죽"), 치수·길이가 든 괄호는 크기 메모라 남길 조각만 남긴다:
 * 재료 줄이면 그 재료의 무게("Butter (150g, cut into 1cm cubes)" → "Butter (150g)"), 글의 첫 줄(title)·반죽 머리글·가로×세로
 * 치수의 괄호면 개수만 ("재료 (16cm 원형 틀 / 2개)" → "재료 (2개)", "Brioche (tin 20cm, 600g)"·"포카치아 (30x20 팬)"은 이름만)
 */
function stripNonAmounts(line: string, title = false, below = false): string {
  if (title) line = dropTitleMould(line);
  // 제목·반죽 머리글의 괄호인가 (괄호가 여럿이어도 한 번만 본다)
  let heading: boolean | undefined;
  // 글의 첫 줄이어도 재료 줄이면 제목이 아니다 — 괄호 앞이 아는 재료 이름이거나("Flour (500g, sifted through a 1mm sieve)"), 바로
  // 아래가 양이 적힌 줄(below)이고 괄호 속에서 무게가 길이보다 먼저 나온다 ("Butter (150g, cut into 1cm cubes)" — 틀의 크기를 적은
  // 제목은 크기가 먼저다: "Brioche (tin 20cm, 600g)")
  const titled = (inner: string): boolean => title && !(known() || (below && inner.search(PAREN_MASS) < inner.search(PAREN_LENGTH)));
  // 괄호 밖이 아는 재료 이름인가, 그리고 수 없이 그 이름뿐인가 — 괄호가 여럿이어도 한 번만 본다
  let kind: boolean | undefined;
  const known = (): boolean => (kind ??= ingredientKind(outsideParens(line)) !== null);
  let named: boolean | undefined;
  // 따옴표가 짝이 맞는지는 앞에서부터 한 번만 센다 (수 뒤의 따옴표마다 줄 머리부터 다시 훑지 않게)
  let [scanned, straight, curly] = [0, 0, false];
  return dropParens(line, (inner) => {
    // 합계를 적은 괄호 — "본반죽 (총 900g)", "Final dough (total 1800 g)", "물 700g (총 수분율 75%)". 아는 재료 이름 뒤에 그 재료의
    // 양 하나만 적은 괄호는 양이다 ("Flour (500g total)", "강력분 (총 500g)") — 괄호 밖의 수가 낱개·스푼으로 센 것뿐이어도 그렇다
    // ("3 eggs + 1 yolk (165g total)", "계란 3개 (총 150g)"; 달걀은 단위 없이 센 수도 낱개다: "Eggs: 3 (about 150g total)")
    if (/[0-9]/u.test(inner) && TOTAL_WORD.test(inner)) {
      const masses = numberTokens(inner);
      return masses.length === 1 && masses[0].kind === 'mass' && (named ??= countedOnly(outsideParens(line), known()))
        ? `(${inner.replace(TOTAL_PHRASE, ' ')})`
        : '';
    }
    const sized = PAREN_DIMENSION.test(inner);
    if (!sized && !PAREN_LENGTH.test(inner)) return false;
    heading ??= titled(inner) || isGenericDoughHeader(line) || isMainDoughHeader(outsideParens(line));
    const own = !heading && !sized && PAREN_MASS.test(inner);
    const kept = inner
      .split(/,|[ \t]\/[ \t]/u)
      .filter((piece) =>
        own
          ? PAREN_MASS.test(piece)
          : !PAREN_MASS.test(piece) && !PAREN_LENGTH.test(piece) && !PAREN_DIMENSION.test(piece) && pieceMatch(piece) !== null,
      );
    return kept.length > 0 ? `(${kept.join(',')})` : '';
  })
    .replace(
      /(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[x×][ \t]*[0-9]+(?:[.,][0-9]+)?)+(?![0-9.,]|[ \t]*(?:kg|㎏|g|gr|grams?|그램|ml|개|장|판|덩이)(?![\p{L}\p{N}]))(?:[ \t]*(?:cm|mm|센티|인치|inch(?:es)?))?/giu,
      '',
    )
    // (붙임표로 붙인 용량도 크기다 — "A 5-quart Dutch oven", "4-litre pot")
    .replace(/(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?(?:[ \t]*(?:cm|mm|센티|인치|inch(?:es)?|-inch|-(?:quart|qt|gallon|lit(?:er|re)))(?![\p{L}\p{N}])|″)/giu, '')
    // 수 뒤의 따옴표는 인치다 — 짝이 맞는 따옴표("flour 500, water 350, salt 10")의 닫는 쪽이면 아니다
    .replace(/(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?(["”])/gu, (m, quote: string, at: number, whole: string) => {
      for (; scanned < at; scanned++) {
        if (whole[scanned] === '"') straight += 1;
        else if (whole[scanned] === '“') curly = true;
      }
      return (quote === '"' ? straight % 2 === 1 : curly) ? m : '';
    })
    // 틀·팬의 크기를 무게로 적은 것 — "Bake in 2 lb tins", "a 900g loaf tin", "two 1 lb loaf pans", "500g banneton". 뒤에 재료
    // 이름이 이어지면 통조림에 든 재료의 양이다 ("397g tin condensed milk", "200g tin sweetcorn, drained")
    .replace(
      /(?<![\p{L}\p{N}.,])(?:(?:an?|one|two|three|une?|deux)[ \t]+)?[0-9]+(?:[.,][0-9]+)?[ \t-]?(?:kg|g|lbs?|pounds?|oz)[ \t-]+(?:loaf[ \t]+)?(?:tins?|pans?|mou?lds?|moules?|bannetons?)(?![\p{L}\p{N}])(?=[ \t]*(?:$|[^\p{L}\p{N} \t]|(?:and|or|then|lined|greased|buttered|oiled|dusted|with|for|at|on|until|to|et|ou|avec|pour)(?![\p{L}\p{N}])))/giu,
      '',
    )
    // 프랑스어는 틀 낱말 뒤에 크기를 적는다 — "Pour un moule de 500 g", "banneton 750 g", "moule à cake de 1 kg"
    .replace(/(?<![\p{L}\p{N}])((?:moules?|bannetons?)(?:[ \t]+à[ \t]+\p{L}+)?[ \t]+(?:de[ \t]+)?)[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)(?![\p{L}\p{N}])/giu, '$1')
    // 빵의 크기를 무게로 적은 것 — "Whole Wheat Bread (2 lb loaf)", "… - 1.5 lb loaf", "Makes one 900g loaf". 곱하기 뒤의 무게는
    // 덩이의 무게라 그대로 둔다 ("Makes 2 x 900 g loaves"), 뒤에 글이 이어지면 재료다 ("500g loaf of stale bread")
    .replace(
      /(?<![\p{L}\p{N}.,]|[x×][ \t]{0,2})(?:(?:an?|one|two|three)[ \t]+)?[0-9]+(?:[.,][0-9]+)?[ \t-]?(?:kg|g|lbs?|pounds?|oz)[ \t-]+(?:loaf|loaves)(?![\p{L}\p{N}])(?=[ \t]*(?:$|[^\p{L}\p{N} \t]))/giu,
      '',
    )
    // 배수 고르기("1x", "2x", "(1X)", "1배 2배 3배" — 뒤에 수가 오면 곱셈이다: "2 x 900 g")와, 나눌 때의 덩이 무게("Ball at 280g")
    .replace(/(?<![\p{L}\p{N}.,])[0-9]{1,2}[ \t]?(?:[x×](?![\p{L}\p{N}]|[ \t]*[0-9])|배(?![\p{L}\p{N}]))/giu, '')
    .replace(
      /(?<!\p{L})(?:ball(?:ed)?(?:[ \t]+up)?|scaled?|portion(?:ed)?)[ \t]+(?:at|@)[ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]*(?:kg|g|gr|grams?|oz)(?![\p{L}\p{N}])/giu,
      '',
    )
    // 바꿔 넣어도 된다는 안내의 양 — "swap 50g of the flour for rye", "replace up to 100g of the bread flour with whole wheat"
    // (무엇을·무엇으로가 뒤따를 때만 — "Egg substitute 60g"의 substitute는 재료 이름이다)
    .replace(
      /(?<!\p{L})((?:swap(?:s|ped|ping)?|replac(?:e[sd]?|ing)|substitut(?:e[sd]?|ing)|remplac(?:er|ez))(?!\p{L})[^0-9.]{0,20}?)[0-9]+(?:[.,][0-9]+)?[ \t]*(?:kg|g|gr|grams?|oz|ml)(?![\p{L}\p{N}])(?=[^,.;]{0,40}?(?<!\p{L})(?:of|with|for|de|par|avec)(?!\p{L}))/giu,
      '$1',
    )
    .replace(/(?<![0-9.,:])[0-9]+(?::[0-9]+){2,}(?![0-9]|:[0-9])/gu, '')
    .replace(/(?<![0-9])(?:19|20)[0-9]{2}[ \t]?[./-][ \t]?[0-9]{1,2}[ \t]?[./-][ \t]?[0-9]{1,2}\.?(?![0-9])/gu, '')
    // 해를 두 자리로 적은 날짜 — "24.12.19", "24-12-19" (달 1~12, 날 1~31. 뒤에 단위가 오면 양이다)
    .replace(/(?<![0-9.,-])[0-9]{2}([.-])(?:1[0-2]|0?[1-9])\1(?:3[01]|[12][0-9]|0?[1-9])(?![0-9.,-]|[ \t]*(?:%|kg|g|ml)(?![\p{L}\p{N}]))/gu, '')
    // 웹 주소의 숫자는 양이 아니다
    .replace(/(?:https?:\/\/|www\.)[^ \t]+/giu, ' ')
    .replace(/(?<![0-9/])[0-9]{1,2}\/[0-9]{1,2}\/(?:[0-9]{4}|[0-9]{2})(?![0-9/])/gu, '')
    .replace(/(?<![0-9])(?:(?:19|20)[0-9]{2}년[ \t]*)?[0-9]{1,2}월[ \t]*[0-9]{1,2}일|(?<![0-9])(?:19|20)[0-9]{2}년/gu, '')
    // 달 이름은 낱말 그대로일 때만("Margarine 50g"·"Sel marin 10 g"는 날짜가 아니다), 날짜 수 뒤가 소수·단위면 양이고("May 5 g")
    // 쌍점이면 시각이다 ("13 Oct 8:30"). 날짜를 앞에 쓴 "12 Oct"도 걷는다
    // 날을 앞에 쓴 꼴을 먼저 걷는다 — "3 May 2024"에서 달 + 해만 걷으면 날이 양으로 남는다
    .replace(DAY_MONTH, '')
    .replace(MONTH_DAY, '')
    .replace(DAY_MONTH_FR, '')
    .replace(/(?<![\p{L}\p{N}])(?:ver(?:sion)?\.?|버전|n[o°º]\.?|page|p\.)[ \t]*[0-9]+(?:\.[0-9]+)*(?![\p{L}\p{N}])/giu, '')
    .replace(/(?<![0-9.,])[0-9]{1,2}[ \t]*(?:주[ \t]?차|일[ \t]?차)/gu, '')
    .replace(/(?<![\p{L}\p{N}.,])[0-9]{1,2}(?:st|nd|rd|th|er|ère|re|ème|[eè]me|e|nde?)(?![\p{L}\p{N}])/giu, '')
    .replace(NEXT_TIME_AFTER, '')
    // 영양 성분의 기준량은 양이 아니다 — "per 100g", "pour 100 g", "100g당"
    .replace(/(?<![\p{L}\p{N}])(?:per|pour|par)[ \t]+100[ \t]?(?:g|ml)(?![\p{L}\p{N}])|(?<![0-9.,])100[ \t]?(?:g|ml)[ \t]?당/giu, '')
    // % 범위는 앞 값으로 읽고("Water: 70-75%" → 70%), %가 밀가루 대비라고 밝힌 말은 뗀다 ("Salt 2% of total flour", "물 75% (밀가루 대비)")
    // (범위의 앞 수는 홀로 선 수다 — 밀가루 등급 "T80 à 70 %", "Type 00 to 65%"의 수는 아니다)
    .replace(/(?<![A-Za-z0-9.,]|(?:type|tipo)[ \t])([0-9]+(?:[.,][0-9]+)?)(?:[-–~]|[ \t]?%?[ \t]+(?:to|à)[ \t]+)[0-9]+(?:[.,][0-9]+)?(?=[ \t]?%)/giu, '$1')
    .replace(/(?<=%)[ \t]+(?:of|de)[ \t]+(?:(?:the|la)[ \t]+)?(?:total[ \t]+)?(?:flour|farine)(?:[ \t]+(?:weight|totale))?(?![\p{L}\p{N}])/giu, '');
}

/**
 * 시간·차수 표기 제거 — "실온 6시간 발효", "30분 휴지", "Pointage 3h30", "Apprêt 1 h 15", "1차 발효 3~4시간", "3회 폴딩" 같은 줄의 숫자가
 * 그램으로 합산되지 않도록 한다 (르방 빌드 섹션에서 특히 치명적). 범위("3~4시간", "3-4 hours" — 대시는 붙여 쓴 것만)는 앞 수까지 지운다.
 * 숫자가 앞서는 재료("50 초코칩", "20 분유", "4분할")는 시간이 아니고,
 * 차·회·번·단(믹서 "1단")·세트 뒤에 다른 글자가 붙으면("1회분", "번데기", "1단계") 차수가 아니다.
 */
const CLOCK_WORD =
  /(?<![0-9.,:])(?:(?<![가-힣])(?:오전|오후)[ \t]*)?[0-9]{1,2}(?::[0-5][0-9])?[ \t]*(?:시(?:[ \t]*반)?(?=[^가-힣]|$|에|부터|까지|쯤|경|께)|[ap]\.?m\.?(?![\p{L}\p{N}]))/giu;
const CLOCK_HM =
  /(?<![0-9.,:])(?:(?<![가-힣])(?:오전|오후)[ \t]*)?(?:[01]?[0-9]|2[0-3]):[0-5][0-9](?![0-9:]|[ \t]*(?:%|kg|㎏|g|ml)(?![\p{L}\p{N}]))/gu;
/** 시각이 적힌 줄인가 — 시각을 걷어 숫자가 없어진 줄은 일정 줄일 수 있다 (parseRecipeText의 timed) */
function hasClock(line: string): boolean {
  return line.replace(CLOCK_WORD, '').replace(CLOCK_HM, '') !== line;
}
const CLOCK_ANY = new RegExp(`${CLOCK_WORD.source}|${CLOCK_HM.source}`, 'iu');
/**
 * 시각으로 시작하는 일정 줄인가 — "21:00 르방 빌드", "오전 8시 르방 밥주기", "금요일 밤 10시 …" (시각 앞은 두 낱말까지, 뒤에 글이 있다).
 * 머리글 뒤에 붙인 때("[1차 르방] 아침 8시", "르방 (전날 밤 10시)")는 아니다
 */
function startsWithClock(line: string): boolean {
  const m = CLOCK_ANY.exec(line);
  return m !== null && (line.slice(0, m.index).match(/\p{L}+/gu) ?? []).length <= 2 && /\p{L}/u.test(line.slice(m.index + m[0].length));
}

function stripDurations(line: string): string {
  return line
    .replace(
      /(?<![0-9])(?:[0-9]+(?:[.,][0-9]+)?(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]+(?:[.,][0-9]+)?[ \t]*(?:시간|분(?!유|당|말|할)|초(?!코|콜)|hours?|hrs?|heures?|h(?:[ \t]?[0-5][0-9](?![0-9]))?|minutes?|mins?|mn|seconds?|secs?)(?![A-Za-z])/giu,
      '',
    )
    // 시각 — "르방 (전날 밤 10시)", "본반죽 (아침 8시 반)", "Levain (10 p.m.)" (머리글의 시각을 재료 양으로 읽지 않게)
    .replace(CLOCK_WORD, '')
    // 시:분만 적은 시각 — "Levain build (21:30)", "14:30 르방 투입", "오후 9:30" (am/pm 꼴을 먼저 걷어 "8:00 am"의 am이
    // 남지 않게). 두 칸 비율("1:10")도 걷히지만 양이 아니다 — "1:5:5"와 뒤에 단위가 붙은 수는 건드리지 않는다
    .replace(CLOCK_HM, '')
    .replace(
      /(?<![0-9.,])(?:[0-9]{1,2}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{1,2}[ \t]*(?:차|회차?|번째?|단|세트)(?=[^가-힣A-Za-z0-9]|$|에[ \t]|씩|발효|반죽|폴딩|접기|펀칭|성형|휴지|믹싱|오토리즈)/gu,
      '',
    )
    // 횟수 — "Stretch and fold 3 times", "4 sets of folds", "3 fois" (시각 "14:30 fold"의 분은 횟수가 아니다)
    .replace(
      /(?<![0-9.,:])(?:[0-9]{1,2}(?:[ \t]*[~〜～][ \t]*|[–-]))?[0-9]{1,2}(?:[.,][0-9])?[ \t]*(?:times?|sets?|folds?|turns?|rounds?|fois|rabats?|tours?)(?![\p{L}\p{N}])/giu,
      '',
    );
}

/** 앞 조각(head)의 양을 괄호 속에 나눠 적은 조각인가 — 괄호 밖에 양이 없고 괄호 속 무게를 더하면 앞 조각의 양이다 */
function isBreakdown(head: string, piece: string): boolean {
  if (!piece.includes('(') || hasOuterAmount(piece)) return false;
  const inner = numberTokens(piece).filter((t) => t.kind === 'mass');
  return inner.length >= 2 && Math.abs(inner.reduce((a, t) => a + t.value, 0) - (pickGrams(head) ?? NaN)) < 1e-6;
}

/**
 * 한 줄에 쓴 르방 먹이를 가린다 — 양이 적힌 조각이 르방(종)과 밀가루·물뿐이고 밀가루와 물의 양이 같다 (1:1:1, 1:2:2, 1:5:5 —
 * 반죽은 물이 밀가루보다 적다): "Feed starter 20g + 40g flour + 40g water", "21:00 starter 20g + flour 40g + water 40g", "The night
 * before, mix 15g starter with 45g flour and 45g water". 그런 줄이면 빌드의 조각들(build)을 돌려주고, 르방의 양이 나머지의 합
 * 이상이면 그 양이 르방이고 나머지는 그 내역이라("100g starter fed with 40g flour and 40g water", "Levain 100g = 20g starter + 40g
 * flour + 40g water") 르방 조각 하나(levain)만 돌려준다. 아니면 null
 */
function feedLine(parts: string[]): { build: string[] } | { levain: string } | null {
  const items = parts.filter((p) => hasAmount(numberTokens(p)));
  // 종의 양을 적지 않은 먹이 — 양 없는 르방 조각 뒤에 밀가루와 물만 같은 양으로 적었다 ("Feed the starter with 50g flour and 50g
  // water", "my starter was fed with 50g flour and 50g water")
  if (items.length === 2 && parts.some((p) => !hasAmount(numberTokens(p)) && matchesLevain(p))) {
    const [a, b] = items.map((item) => ({ kind: ingredientKind(item), grams: pickGrams(item) ?? 0 }));
    const fed = a.kind !== b.kind && [a, b].every((x) => (x.kind === 'flour' || x.kind === 'water') && x.grams > 0);
    return fed && Math.abs(a.grams - b.grams) <= a.grams * 0.005 ? { build: items } : null;
  }
  if (items.length < 3) return null;
  const sums = { levain: 0, flour: 0, water: 0 };
  let seed: string | null = null;
  let most = 0;
  for (const item of items) {
    const kind = ingredientKind(item);
    const grams = pickGrams(item) ?? 0;
    if ((kind !== 'levain' && kind !== 'flour' && kind !== 'water') || grams <= 0 || contains(item, BASSINAGE_KEYWORDS)) return null;
    sums[kind] += grams;
    if (kind === 'levain' && grams > most) [seed, most] = [item, grams];
  }
  if (seed === null || sums.flour <= 0 || Math.abs(sums.flour - sums.water) > sums.flour * 0.005) return null;
  return most >= sums.levain - most + sums.flour + sums.water ? { levain: seed } : { build: items };
}

/** 이름이 붙은 양인가 — "물 15g", "10 grams of salt" ("50g"만 있으면 아니다) */
function isNamedAmount(part: string): boolean {
  return hasAmount(numberTokens(part)) && /\p{L}/u.test(ingredientName(part));
}

/**
 * 공백만으로 이어 쓴 재료 — "강력분 500 물 350 르방 100 소금 10", "강력분 500g    물 350g", "500g flour 350g water 10g salt".
 * 이름 + 양(또는 양 + 이름)이 줄 끝까지 되풀이될 때만 나눈다. 한 칸 띄움이면 밀가루·물·소금·르방이 둘 이상 있거나
 * 조각마다 무게 단위가 붙어 있어야 하고, 칸을 벌려 쓴 표(두 칸 이상·탭)는 그대로 나눈다
 */
/** 이름을 이루는 낱말 — 글자가 든 토막 ("T65", "강력분", "d'eau"). "+"·"/" 같은 기호만으로는 이름이 아니다 */
const RUN_WORD = String.raw`(?=[^\s]*\p{L})[^\s0-9(][^\s]*`;
const RUN_UNIT = String.raw`(?:[ \t]?(?:%|(?:${MASS_UNITS})(?![\p{L}\p{M}\p{N}_])))?`;
/** 이름이 앞에 오는 꼴은 양 뒤에 조사가 붙기도 한다 — "강력분 300g에 물 210g" */
const RUN_UNIT_KO = String.raw`(?:[ \t]?(?:%|(?:${MASS_UNITS})(?![A-Za-z0-9_])))?(?:에|을|를|과|와|으로|로|이랑|랑|하고)?`;
const RUN_NAME_FIRST = new RegExp(
  String.raw`[ \t]*((?:${RUN_WORD}[ \t]+)+?[0-9]+(?:[.,][0-9]+)?${RUN_UNIT_KO}(?:[ \t]*\([^()]*\))?)(?=[ \t]|$)`,
  'yiu',
);
const RUN_AMOUNT_FIRST = new RegExp(
  String.raw`[ \t]*([0-9]+(?:[.,][0-9]+)?${RUN_UNIT}(?:[ \t]+${RUN_WORD})+?)(?=[ \t]+[0-9]|[ \t]*$|[ \t]+[^\p{L}\p{N} \t(])`,
  'yiu',
);
/** 칸을 벌려 쓴 줄 — 글자 사이의 두 칸 이상 공백이나 탭 */
const SPACED_TABLE = /\S(?:[ \t]{2,}|\t)\S/u;
/** spacedTable: 지금 나누는 줄의 원문이 칸을 벌려 쓴 줄인가 — parseText가 줄마다 정한다 (전처리가 수를 걷어 낸 자리의 겹친 공백과 가리려고) */
function splitRun(line: string, spacedTable = true): string[] {
  // 양이 둘 이상이어야 나눌 것이 있다 — 양 하나에 %가 이어지는 줄("밀가루 500g에 물 75%", "1kg flour 70% water 2% salt")도 본다
  const amounts = numberTokens(line).filter((t) => t.kind === 'mass' || t.kind === 'bare').length;
  const rates = amounts === 1 && numberTokens(line).some((t) => t.kind === 'pct');
  if (amounts < 2 && !rates) return [line];
  // 한글 이름에 수를 붙여 쓴 메모("밀가루500 물375 르방100 소금10")는 띄어 쓴 것과 같이 나누고, 줄 머리에 홀로 선 기호("- 강력분
  // 300g 물 210g", "✔ 300g bread flour …")와 홀로 선 쌍점·줄표("나 : 강력분 300g …", "오토리즈 — 강력분 500g과 물 340g"), 시각을 걷고 남은 빈 괄호("[]")는 건너뛴다
  const spaced = line
    .replace(/(?<=[가-힣])(?=[0-9])/gu, ' ')
    .replace(/^(?:[ \t]*[^\p{L}\p{N} \t()%/+=]+(?![^ \t]))+|(?<![^ \t])[:：](?![^ \t])|(?<=\p{L}[ \t])[–—-](?![^ \t])|\[[ \t]*\]|\([ \t]*\)/gu, ' ');
  // 양이 앞에 오는 꼴은 줄 머리의 짧은 라벨("Me: 300g bread flour 210g water …") 뒤에서 시작한다
  const label = /^[^0-9:]{0,20}:[ \t]*(?=[0-9])/u.exec(spaced)?.[0].length ?? 0;
  for (const re of [RUN_NAME_FIRST, RUN_AMOUNT_FIRST]) {
    const groups: string[] = [];
    let at = re === RUN_AMOUNT_FIRST ? label : 0;
    for (;;) {
      re.lastIndex = at;
      const m = re.exec(spaced);
      if (!m) break;
      groups.push(m[1]);
      at = re.lastIndex;
    }
    if (groups.length < 2) continue;
    // 양 하나와 %들 — 양이 밀가루의 것이고 나머지가 모두 %만 적은 물·소금·르방이거나 반죽의 수분율일 때만 나눈다
    if (rates) {
      const rest = groups.filter((g) => !hasAmount(numberTokens(g)));
      const flour = groups.find((g) => hasAmount(numberTokens(g)));
      if (spaced.slice(at).trim() === '' && flour !== undefined && coreKind(flour) === 'flour' && rest.every((g) => (flourPercent(g) !== null && coreKind(g) !== null) || hydrationNote(g) !== undefined)) return groups;
      continue;
    }
    const core = groups.filter(isCoreIngredient).length;
    // 마지막 재료 뒤에 수 없이 붙은 끝말("… 버터 30g 넣고 반죽해주세요", "… 소금10 구웠어요!!")은 그 재료에 딸린 말이다 — 재료
    // 이름이 남았으면("Me: 300g bread flour 210g water 60g starter 6g salt") 양이 앞에 오는 꼴이다
    const tail = spaced.slice(at).trim();
    // 조각마다 무게 단위가 붙어 있는가 — 조사가 붙은 단위("소금 6g과 이스트 3g을")도 단위다
    const weighed = groups.every((g) => numberTokens(g).some((t) => t.kind === 'mass' || t.written === true));
    // 목록 뒤에 기호를 앞세우거나 수분율만 적은 덧말("… 소금6 👉 수분율 75%", "… salt 10g - 75% hydration", "… ✨ 통밀 조금 섞어도
    // 좋아요")은 양이 없으면 따로 떼어 둔다 — 그 수 때문에 목록을 통째로 놓치지 않게
    const remark = tail !== '' && !hasAmount(numberTokens(tail)) && (/^[^\p{L}\p{N} \t(]/u.test(tail) || hydrationNote(tail) !== undefined);
    if (remark && (core >= 2 || weighed) && groups.length >= 3) return [...groups, tail];
    if (tail !== '' && (/[0-9]/u.test(tail) || (groups.length < 3 && core < 2 && !weighed) || ingredientKind(tail) !== null)) continue;
    if (core >= 2 || (spacedTable && SPACED_TABLE.test(line)) || weighed) {
      if (tail !== '') groups[groups.length - 1] += ` ${tail}`;
      return groups;
    }
  }
  return [line];
}

/** 둘 중 하나를 고르는 말 — "7g instant yeast or 21g fresh yeast", "10 g de levure fraîche ou 4 g de levure sèche", "이스트 3g 또는 생이스트 9g" */
const ALT_WORD = String.raw`(?:or|ou|또는|혹은|아니면)`;
const ALT_LEAD = new RegExp(String.raw`^[^\p{L}\p{N}]*${ALT_WORD}(?![\p{L}\p{N}])`, 'iu');
const ALT_INSIDE = new RegExp(String.raw`(?<![\p{L}\p{N}])${ALT_WORD}(?![\p{L}\p{N}])`, 'giu');

/**
 * 고르는 표기는 앞의 것만 읽는다 (둘을 더하지도, 뒤의 양을 앞 재료의 양으로 읽지도 않게) — 조각마다 본다: 고르는 말의 앞과 뒤에 모두
 * 양이 있으면 앞만 남기고("Starter 100g or 2g instant yeast" → "Starter 100g"), 양이 적힌 조각 뒤에서 고르는 말로 시작하는 조각은
 * 버린다("Salt 10g, or 12g kosher salt"). 괄호로 덧붙인 것("생이스트 9g (또는 인스턴트 3g)")은 괄호째 걷는다. 이름을 고르는 말
 * ("Honey or sugar 20g", "20g honey or maple syrup")은 그대로다
 */
function dropAlternative(line: string): string {
  if (line.search(ALT_INSIDE) < 0) return line;
  const text = dropParens(line, (inner) => ALT_LEAD.test(inner) && '');
  const separators: string[] = [];
  const pieces = splitOutside(text, SEGMENT_SEPARATOR, separators);
  let out = '';
  // 바로 앞 조각에 양이 있었는가
  let amount = false;
  for (const [i, piece] of pieces.entries()) {
    if (amount && ALT_LEAD.test(piece)) continue;
    const words: string[] = [];
    const parts = splitOutside(piece, ALT_INSIDE, words);
    let head = parts[0];
    for (let k = 1; k < parts.length; k++) {
      // 뒤 조각부터 본다 — 늘어나는 앞 조각의 수를 조각마다 다시 읽지 않게 (고르는 말이 길게 이어진 줄)
      if (hasAmount(numberTokens(parts[k])) && hasAmount(numberTokens(head))) {
        // 버린 쪽에만 적힌 재료 이름은 남긴 쪽에 붙인다 — "7g instant or 21g fresh yeast" → "7g instant yeast"
        const noun = ingredientKind(head) === null ? (ingredientName(parts[k]).match(/[\p{L}\p{M}'’-]+/gu) ?? []).find((w) => ingredientKind(w) !== null) : undefined;
        if (noun !== undefined) head += ` ${noun}`;
        break;
      }
      head += words[k - 1] + parts[k];
    }
    out += (i > 0 ? separators[i - 1] : '') + head;
    amount = hasAmount(numberTokens(head));
  }
  return out;
}

/** 한 줄에 이스트를 두 번 적었으면 고르는 표기다 — "7g instant yeast / 21g fresh yeast" (앞의 것만 읽는다) */
function firstYeast(parts: string[]): string[] {
  let seen = false;
  return parts.filter((part) => {
    const yeast = ingredientKind(part) === 'yeast' && hasAmount(numberTokens(part));
    const repeated = yeast && seen;
    seen ||= yeast;
    return !repeated;
  });
}

/**
 * 짝이 맞는 괄호 밖의 구분자(separator가 맞는 자리)에서 나눈다 — 괄호 안의 구분자는 부연이다.
 * found를 주면 나눈 자리의 구분자를 차례로 담는다
 */
function splitOutside(line: string, separator: RegExp, found?: string[], accept?: (at: number) => boolean): string[] {
  const spans = parenSpans(line);
  const parts: string[] = [];
  let from = 0;
  let k = 0;
  for (const m of line.matchAll(separator)) {
    while (k < spans.length && spans[k][1] < m.index) k++;
    if (k < spans.length && spans[k][0] < m.index) continue;
    if (accept && !accept(m.index)) continue;
    parts.push(line.slice(from, m.index));
    found?.push(m[0]);
    from = m.index + m[0].length;
  }
  parts.push(line.slice(from));
  return parts;
}

/**
 * 문장이 끝나는 자리 — 낱말 뒤의 마침표·느낌표·물음표와 공백, 그 뒤가 글자다 ("…rest for 30 minutes. Then add …", "…섞어주세요. 30분
 * 뒤에 …" — 시간을 걷어 낸 자리의 공백은 건너 본다)
 */
const SENTENCE_END = /(?<=[\p{L}\p{N})][ \t]{0,2})[.!?]+[ \t]+(?=\p{L})/gu;
/** 점을 찍어 쓰는 단위·줄임말과 한 글자 — 그 뒤의 점은 문장의 끝이 아니다 ("500 gr. de farine", "1 tsp. salt", "c. à s.") */
const DOTTED_WORD = /(?:^|[^\p{L}\p{N}])(?:\p{L}|kg|gr?|ml|cl|dl|oz|lbs?|tsp|tbsp|tbs|pkg|pkt|pk|pcs?|sach|env|approx|ca|min|sec|hrs?|no|vs|etc|ex)$/iu;
/** 한 줄에 이어 쓴 문장들 — 문장마다 따로 조각을 낸다 (앞 문장의 재료와 뒤 문장의 재료가 한 조각에 섞이지 않게) */
function sentences(line: string): string[] {
  if (line.search(SENTENCE_END) < 0) return [line];
  return splitOutside(line, SENTENCE_END, undefined, (at) => line[at] !== '.' || !DOTTED_WORD.test(line.slice(Math.max(0, at - 8), at)));
}

/** '+' 뒤 조각이 이런 말로 시작하면 재료 이름이 아니라 때·쓰임이다 — "+ 50g after autolyse", "+ 25g to dissolve the salt", "+ 나중에 50g" */
const PLUS_WHEN =
  /^(?:(?:after|before|later|then|for|if|as|to|when|with|at|in|into|until|held|hold|après|avant|plus[ \t]+tard|pour|avec)(?![\p{L}\p{N}-])|나중|이후|따로)/iu;
/**
 * 앞 재료를 더 넣는다는 말 — 그 말뿐이거나 때·쓰임이 이어질 때만 ("+ 20g extra", "+ 50g reserved for later", "+ 추가 25g";
 * "+ 20g extra virgin olive oil"은 다른 재료다). 1: 뒤에 남은 글
 */
const PLUS_MORE =
  /^(?:(?:extra|more|additional|reserved?|optional|supplémentaires?|en[ \t]+plus)(?![\p{L}\p{N}-])|(?:(?:추가|조절|여분|별도)[가-힣]{0,2}|더)(?![가-힣]))[ \t]*(.*)$/iu;
/** '+' 뒤 조각의 양 앞에 놓이는, 재료 이름이 아닌 말 — "an additional 50g", "up to 50g more", "약 50g", "environ 50 g" */
const PLUS_LEAD =
  /^(?:(?:an?|the|another|other|further|additional|extra|remaining|more|about|around|approx(?:imately)?\.?|roughly|maybe|perhaps|up[ \t]+to|약|대략|environ|encore|autres?)(?![\p{L}\p{N}])[ \t]*)+$/iu;
/**
 * 양을 잇는 자리 — '+'와, 양 앞에서 더한다는 말("Water 700g plus 50g later", "…, plus 50g with the salt", "물 700g 그리고 50g 더",
 * "Water 700g and another 50g", "…, then 50g more after autolyse" — 앞의 쉼표까지. 말 뒤 가까이에 수가 있을 때만)
 */
const PLUS_SIGN =
  /\+|(?:,[ \t]*)?(?<![\p{L}\p{N}])(?:plus|and[ \t]+another|then|플러스|추가로|그리고)(?![\p{L}\p{N}])(?=[ \t]+[^0-9,;:+|/·•]{0,24}[0-9])/giu;
/** 양으로 끝나는 글 — "Water 350g", "Flour (500g)" (밀가루 등급 "T45"의 수는 아니다) */
const AMOUNT_END = new RegExp(String.raw`(?<![\p{L}\p{N}.,])[0-9]+(?:[.,][0-9]+)?[ \t]{0,3}(?:${GRAM_UNITS})?[ \t]{0,3}\)?[ \t]{0,3}$`, 'iu');
/** 덧셈 뒤에 적은 합계 — "강력분 300 + 통밀 200 = 500g" */
const SUM_TOTAL = new RegExp(String.raw`=[ \t]*[0-9]+(?:[.,][0-9]+)?${BLANKS}(?:${GRAM_UNITS})?[ \t]*$`, 'iu');

/** 괄호 밖 양들의 앞뒤 — 첫 양 앞·마지막 양 뒤에 글자가 있는지와, 양만 모은 글 */
function amountShape(part: string): { before: boolean; after: boolean; amounts: string } {
  const outer = outsideParens(part);
  const found = [...outer.matchAll(NAME_AMOUNT)];
  if (found.length === 0) return { before: false, after: false, amounts: '' };
  const last = found[found.length - 1];
  return {
    before: /\p{L}/u.test(outer.slice(0, found[0].index)),
    after: /\p{L}/u.test(outer.slice(last.index + last[0].length)),
    amounts: found.map((m) => m[0].trim()).join(' '),
  };
}

/** 괄호 밖에 무게(또는 단위 없는 수)가 적혀 있는가 — "1 egg (50 g)"는 아니다 */
function hasOuterAmount(part: string): boolean {
  return hasAmount(numberTokens(outsideParens(part)));
}

/** 양에 재료 이름 없이 때·쓰임만 적었는가 — "50g after autolyse", "25g (조절)", "20g extra", "나중에 50g", "반죽용 80g" */
function isAmountNote(piece: string): boolean {
  const name = ingredientName(outsideParens(piece));
  if (!/\p{L}/u.test(name) || PLUS_WHEN.test(name) || /^[가-힣]{1,4}용$/u.test(name)) return true;
  const more = PLUS_MORE.exec(name);
  return more !== null && (more[1] === '' || PLUS_WHEN.test(more[1]));
}

/** 조건을 단 절 — "if using whole wheat flour", "when the flour is thirsty", "si la farine …" (줄 끝까지) */
const CONDITION_CLAUSE = /(?<![\p{L}\p{N}])(?:if|when|unless|si|quand)(?![\p{L}\p{N}]).*$/iu;
/**
 * '+' 뒤 조각이 새 재료가 아니라 앞 재료에 이어 쓴 양인가 — "Water 700g + 50g after autolyse", "물 325g + 25g (조절)",
 * "Starter 100g + 20g extra". 바시나주 낱말이 있으면 바시나주, 반죽 밖에 쓴다고 밝혔으면("+ 20g for dusting") 따로 읽고,
 * 아는 재료 이름이면("Flour 450g + 50g whole wheat") 그 재료다
 */
function continuesAmount(head: string, piece: string, sign = '+'): boolean {
  if (contains(piece, BASSINAGE_KEYWORDS) || ASIDE_USE.test(piece)) return false;
  // 두 조각 모두 괄호 밖에 양이 있어야 더할 것이 있다 ("+ 1 egg (50 g)"는 다른 재료다)
  if (!hasOuterAmount(head) || !hasOuterAmount(piece)) return false;
  // 때를 가리키는 말 뒤에 다른 재료의 이름이 오면 그 재료의 양이다 — "Water 350g, then 10 minutes later salt 10g". 조건을 단 절 속의
  // 이름("+ 20g if using whole wheat flour", "plus 25g more if your flour is thirsty")은 그 재료가 아니다
  const kind = ingredientKind(outsideParens(piece));
  const named = kind === null ? null : ingredientKind(outsideParens(piece).replace(CONDITION_CLAUSE, ''));
  if (named !== null && named !== ingredientKind(head)) return false;
  if (isAmountNote(piece)) return true;
  // 앞 조각은 이름 뒤에 양("Water 700g")인데 이 조각은 재료 이름 없이 양 뒤에 모르는 말("50g second addition")이거나 양 앞이
  // 꾸밈말뿐이면("an additional 50g after autolyse", "약 50g", "another 50g with the salt") 이어 쓴 양이다
  const outer = outsideParens(piece);
  const [a, b] = [amountShape(head), amountShape(piece)];
  if (kind !== null || !a.before || a.after) return false;
  // 말로 이은 조각("…, then 20g olive oil")의 양 뒤 낱말은 새 재료의 이름이다
  return b.before ? PLUS_LEAD.test(outer.slice(0, Math.max(0, outer.search(/[0-9]/u))).trim()) : b.after && sign === '+';
}

/**
 * 괄호 밖의 '+'로 이은 조각 — 이름 붙은 양이 둘 이상일 때만 나누고("소금 10g + 물 15g"), 이름 없이 이어 쓴 양은 앞 재료에
 * 양만 붙인다 ("Water 700g + 50g after autolyse" → "Water 700g + 50g" — 덧붙인 말이 재료 종류를 바꾸지 않게).
 * 더한 값과 같은 합계("… = 500g")는 양이 아니다
 */
function plusParts(part: string): string[] {
  const amounts = (text: string): NumberToken[] => numberTokens(text).filter((t) => t.kind === 'mass' || t.kind === 'bare');
  const sum = (tokens: NumberToken[]): number => tokens.reduce((a, t) => a + t.value, 0);
  const total = SUM_TOTAL.exec(part);
  if (total) {
    const added = amounts(part.slice(0, total.index));
    if (added.length >= 2 && Math.abs(sum(added) - (numberTokens(total[0])[0]?.value ?? NaN)) < 1e-6) part = part.slice(0, total.index);
  } else if (part.includes('=') && part.includes('+')) {
    // 양 뒤에 그 내역을 덧셈으로 적었으면("르방 100g = 스타터 20 + 밀 40 + 물 40") 앞의 양만 읽는다
    const [head, ...rest] = splitOutside(part, /=/gu);
    const [whole, pieces] = [amounts(head), amounts(rest.join(' '))];
    if (whole.length === 1 && pieces.length >= 2 && Math.abs(sum(pieces) - whole[0].value) < 1e-6) return [head];
  }
  const found: string[] = [];
  const cut = splitOutside(part, PLUS_SIGN, found);
  // 말로 이은 자리(then·그리고 …)는 뒤 조각이 양일 때만 가른다 — 무게 단위가 붙었거나, 양 하나를 적은 아는 재료(첫 조각) 뒤의 단위
  // 없는 수가 아는 재료의 것이거나 때·쓰임만 적은 것이다 ("물 700 그리고 50 더"). 아니면 조리 문장의 이음말이다: 앞이 아는 재료의
  // 양이면 그 뒤는 덧붙인 말이라 떼고("100g starter then wait 30", "Starter 100 then shape and proof 2 more"), 아니면 한 문장으로
  // 둔다 ("bake 20 lid on then 25 lid off", "250 for 20 then 230 for 25")
  const plus = [cut[0]];
  const signs: string[] = [];
  const namedOnce = (x: string): boolean => {
    const outer = outsideParens(x);
    const name = ingredientName(outer);
    return (
      amounts(outer).length === 1 &&
      /\p{L}/u.test(name) &&
      !METHOD_VERB_INSIDE.test(outer) &&
      !METHOD_WORD_KO.test(outer) &&
      !PAST_METHOD.test(outer.trim()) &&
      !FUNCTION_START.test(name.trim()) &&
      !isAmountNote(x)
    );
  };
  const known = cut.length > 1 && ingredientKind(cut[0]) !== null && hasOuterAmount(cut[0]);
  const headed = known && amounts(outsideParens(cut[0])).length === 1;
  let dropped = false;
  for (let i = 1; i < cut.length; i++) {
    const worded = /\p{L}/u.test(found[i - 1]);
    const weighed = numberTokens(cut[i]).some((t) => t.kind === 'mass' || t.written === true);
    // 양 하나에 이름이 붙은 조각 둘을 더한다는 말로 이었으면 두 재료다 ("우유 200 그리고 버터 30", "Raisins 100 plus walnuts 80") —
    // 조리 낱말이 없을 때만. then은 차례를 잇는 말이기도 해서("covered 20 then uncovered 25"), 뒤 조각이 아는 재료이거나 아는 재료
    // 뒤에서 양이 이름보다 먼저 올 때만이다 ("butter 50 then egg 1", "water 300 then 30 oil"; "water 350 then wait 30"은 아니다)
    const paired =
      worded &&
      !weighed &&
      namedOnce(plus[plus.length - 1]) &&
      namedOnce(cut[i]) &&
      (!/then/iu.test(found[i - 1]) || ingredientKind(cut[i]) !== null || (known && !amountShape(cut[i]).before));
    if (worded && !weighed && !paired && !(headed && hasOuterAmount(cut[i]) && (ingredientKind(cut[i]) !== null || isAmountNote(cut[i])))) {
      // (%나 스푼만 적은 조각 "500g of flour plus 75% water"는 떼지 않는다 — 다른 재료다)
      if (known && plus.length === 1 && hasAmount(numberTokens(cut[i]))) dropped = true;
      else plus[plus.length - 1] += found[i - 1] + cut[i];
    } else {
      plus.push(cut[i]);
      signs.push(found[i - 1]);
    }
  }
  if (plus.filter(isNamedAmount).length < 2) {
    // 이름 붙은 양 뒤에 말로 이어 쓴 이름 없는 양("Water 180g plus 20g", "물 700g, 추가로 50g")은 '+'로 이어 쓴 것과 같이 읽는다
    const more = plus.slice(1);
    return more.length > 0 && !part.includes('+') && isNamedAmount(plus[0]) && more.every((x) => hasOuterAmount(x) && !isNamedAmount(x))
      ? [`${plus[0].trimEnd()} + ${more.map((x) => amountShape(x).amounts).join(' + ')}`]
      : dropped && more.length === 0
        ? [plus[0]]
        : [part];
  }
  const out: string[] = [];
  // 조각마다 이어 쓴 양 — 앞 조각의 글은 그대로 두고 끝에 한 번만 붙인다 (길게 이어 쓴 줄에서도 글 길이만큼만 걸리게)
  const added: string[][] = [];
  // 바로 앞의 이름 붙은 양 (out의 자리)
  let head = -1;
  for (const [i, x] of plus.entries()) {
    if (head >= 0 && hasOuterAmount(x) && (!isNamedAmount(x) || continuesAmount(out[head], x, signs[i - 1]))) {
      added[head].push(amountShape(x).amounts);
      continue;
    }
    if (isNamedAmount(x)) head = out.length;
    out.push(x);
    added.push([]);
  }
  return out.map((x, i) => (added[i].length > 0 ? `${x.trimEnd()} + ${added[i].join(' + ')}` : x));
}

/**
 * 조각 사이의 구분자 — 쉼표(뒤가 이어 쓴 양이면 아니다: ", plus 50g …"), 띄어 쓴 &, 슬래시(분수 "1/2"와 "500g / 17.6 oz"는 아니다), 세로줄(|·⎮)·가운뎃점·쌍반점, 글 뒤에 와서
 * 양이 적힌 다음 조각을 여는 이모지("…저장해두세요📌 강력분 250g", "강력분 500g ✔️ 물 350g" — 줄 머리의 이모지와 ®·™ 같은
 * 글자꼴 기호는 아니다), 수 앞의 and·et·with·avec (바로 앞이 수면 아니다 — 앞보기 둘은 공백이 길게 이어진 줄에서 그
 * 첫머리만 보게 한다. 밀가루 등급의 수는 양이 아니라 괜찮다: "400 g de farine T80 avec 300 g d'eau", "tipo 00 with 300g water")
 */
const SEGMENT_SEPARATOR =
  /,(?=\s)(?![ \t]*(?:plus|then|플러스|추가로)[ \t]+[^0-9,;:+|/·•]{0,24}[0-9])|(?<![0-9]|(?:oz|ounces?|lbs?|pounds?|cups?)[ \t]{0,2})\/(?![ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]?(?:oz|ounces?|lbs?|pounds?|cups?|fl\.?[ \t]?oz|fluid[ \t]+ounces?|pints?)(?![\p{L}\p{N}]))|(?<!(?:oz|ounces?|lbs?|pounds?|cups?)[ \t]{0,2})\/(?![0-9])(?![ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]?(?:oz|ounces?|lbs?|pounds?|cups?|fl\.?[ \t]?oz|fluid[ \t]+ounces?|pints?)(?![\p{L}\p{N}]))|[|⎮·•;]|(?<=[ \t])&(?=[ \t])|(?<=[\p{L}\p{N}!?.)][ \t]{0,2})(?:\p{Emoji_Presentation}|\p{Extended_Pictographic}\uFE0F)+(?=[ \t]+[\p{L}\p{N}])|(?:(?<![0-9 \t])|(?<=[0-9][ \t])|(?<=\p{L}[0-9]{1,3})|(?<=(?:type|tipo)[ \t][0-9]{2,3}))[ \t]+(?:and|et|with|avec)[ \t]+(?=[0-9])/giu;
/** 앱 배합표 액체 행의 수분 표기 — "· 수분 88.0%", "· water 90.0%" (가운뎃점 뒤의 조각. 붙여넣기에서 바뀐 공백도 받는다) */
const WATER_NOTE = /^[^\p{L}\p{N}]{0,4}(?:수분|water)[^\p{L}\p{N}]{0,4}[0-9]+(?:\.[0-9]+)?[^\p{L}\p{N}]{0,4}%/iu;
/** %로 시작하는 조각 — "100% hydration 100g", "12 percent protein" */
const LEADING_PERCENT = new RegExp(String.raw`^[0-9]+(?:[.,][0-9]+)?[ \t]*(?:%|${PCT_WORDS})`, 'iu');

/** 반죽의 수분율을 가리키는 말 — "수분율", "가수율", "수화율", "hydration", 프랑스어 줄임말 "TH" (대문자로 쓴 것만) */
const HYDRATION_WORD = /수분|(?<!후)가수|수화율|hydrat/iu;
const HYDRATION_TH = /(?<![\p{L}\p{N}])TH(?![\p{L}\p{N}])/u;
function namesHydration(text: string): boolean {
  return HYDRATION_WORD.test(text) || HYDRATION_TH.test(text);
}
/**
 * %만 적은 줄의 이름이 재료가 아니라 통계인 것 — 비율·양을 가리키는 이름("손실률", "Extraction 85%", "Ash 0.55%", "Gluten 12%",
 * "Fermentation 75%")
 */
const STAT_NAME = /[율률]$|비율$|^(?:extraction|ash|cendres|gluten|protein|protéines|(?:bake[ \t]+)?loss|perte|fermentation|taux(?:[ \t].*)?)$/iu;
/**
 * 수분율·사전발효 밀가루 비율과 발효·굽기의 상태를 가리키는 말 — 그 옆의 %는 재료의 양이 아니라 통계다 ("수분율 75%", "PFF 20%",
 * "Rise 50%", "1차 발효 50%", "습도 85%")
 */
const RATIO_WORD = new RegExp(
  String.raw`${HYDRATION_WORD.source}|pre-?fermented[ \t]+flour|(?<![\p{L}\p{N}])(?:pff|rise[nsd]?|proof(?:ed|ing)?|volume|humidit[yé]|steam)(?![\p{L}\p{N}])|발효|부피|습도`,
  'iu',
);

/** 반죽의 수분율을 밝힌 말의 % (없으면 undefined) — "78% hydration", "수분율 75%", "1kg flour at 70% hydration". 르방의 수분율은 아니다 */
function hydrationNote(line: string): number | undefined {
  if (!namesHydration(line)) return undefined;
  let outer = outsideParens(line);
  // 밀가루의 양 뒤에 괄호로 적은 수분율도 반죽의 것이다 — "500g flour (75% hydration)"
  if (!namesHydration(outer) && coreKind(line) === 'flour') outer = line;
  // 가운뎃점 뒤의 수분 표기("요거트 100 g · 수분 90%")는 그 재료의 수분 비율이다
  // 르방까지 넣은 총 수분율("총 수분율 70.1%", "Total hydration 75%", "Final hydration: 77.3%")은 넣는 물의 비율이 아니다
  if (!namesHydration(outer) || matchesLevain(outer) || /총|합계|최종|전체|total|final|overall/iu.test(outer) || /·[^\p{L}\p{N}]{0,4}(?:수분|water)/iu.test(outer)) return undefined;
  const rates = numberTokens(outer).filter((t) => t.kind === 'pct');
  return rates.length === 1 ? rates[0].value : undefined;
}

/**
 * 밀가루 대비 %만 적은 재료 줄의 % (아니면 null) — 괄호 밖에 % 하나뿐이고 양이 없다: "75% water", "소금 2%", "르방 20% (수분율
 * 100%)", "Olive oil 3%". 통계를 적은 말("100% hydration levain", "수분율 75%", "Prefermented flour: 9%", "Rise 50%")과 밀가루 줄
 * ("강력분 100%")은 아니다. 재료 줄은 %가 이름의 앞이나 뒤에 온다 — 앞뒤에 모두 글이 있거나("Bulk until 50% rise", "부피 75% 증가할
 * 때까지 발효") 조리 동사가 앞선 줄("Bulk ferment to 50% rise")은 조리 문장이다
 */
function flourPercent(piece: string): number | null {
  const outer = outsideParens(piece);
  const tokens = numberTokens(outer);
  if (tokens.length === 2) return levainRates(piece)?.pct ?? null;
  if (tokens.length !== 1 || tokens[0].kind !== 'pct' || RATIO_WORD.test(outer) || HYDRATION_TH.test(outer)) return null;
  const shape = amountShape(outer);
  const lead = stripLeadingSymbols(outer);
  const at = Math.max(0, lead.search(/[0-9]/u));
  if (METHOD_VERB_INSIDE.test(lead.slice(0, at))) return null;
  // % 뒤에 서술어가 붙어도 % 앞이 물·소금·르방 이름이면 재료다 ("소금 2% 넣으시면 돼요")
  if (shape.before && shape.after && coreKind(lead.slice(0, at)) === null) return null;
  const name = ingredientName(outer);
  // 통계 이름은 끝의 꾸밈(이모지·전각 공백 …)을 떼고 본다 ("손실률 3% 🔥", "Extraction 85% 🌾"). 물·소금·르방 낱말 하나의 비율은 그
  // 재료다 ("르방 비율 20%", "taux de sel 2 %" — "물 흡수율", "르방 팽창률", "taux de perte en eau"는 통계)
  const bare = name.replace(TRAILING_NONWORD, '');
  return /\p{L}/u.test(name) && !(STAT_NAME.test(bare) && !CORE_RATIO.test(bare)) && ingredientKind(piece) !== 'flour' ? tokens[0].value : null;
}

/** 물·소금·르방 낱말 하나의 비율 — "물 비율", "르방비율", "taux de sel", "taux d'eau" ("소금물 비율", "르방 내 물 비율"은 아니다) */
const CORE_RATIO = /^(?:(?:물|소금|르방)[ \t]*비율|taux[ \t]+(?:de[ \t]+|d['’][ \t]*)(?:eau|sel|levain))$/iu;

/** 끝의 글자·숫자가 아닌 것들 (뒤보기는 그런 글자가 길게 이어진 줄에서 그 첫머리만 보게 한다) */
const TRAILING_NONWORD = /(?<![^\p{L}\p{N}])[^\p{L}\p{N}]+$/u;

/**
 * 밀가루 대비 %와 수분율을 괄호 없이 함께 적은 르방 줄 — "20% levain at 100% hydration", "르방 20% 수분율 100%", "Levain 100%
 * hydration 20%": 수분율 낱말에 붙은 %가 수분율이고 다른 하나가 밀가루 대비 %다. 아니면 null
 */
function levainRates(piece: string): { pct: number; hydration: number } | null {
  const outer = outsideParens(piece);
  const tokens = numberTokens(outer);
  if (tokens.length !== 2 || tokens.some((t) => t.kind !== 'pct') || !matchesLevain(outer)) return null;
  const word = HYDRATION_WORD.exec(outer);
  const marks = [...outer.matchAll(/%/gu)].map((m) => m.index);
  if (!word || marks.length !== 2) return null;
  // 수분율을 두 번 말한 줄("Starter is 100% hydration, dough is 75% hydration")의 %는 둘 다 수분율이다
  if (HYDRATION_WORD.test(outer.slice(word.index + word[0].length))) return null;
  // 로마자 낱말은 바로 앞에 %가 있으면("100% hydration") 그 %, 아니면 낱말 뒤의 첫 %("수분율 100%", "hydration: 100%")
  const before = /^h/iu.test(word[0]) && /%[ \t]*(?:d['’][ \t]*)?$/u.test(outer.slice(0, word.index));
  const own = before ? marks.filter((at) => at < word.index).length - 1 : marks.findIndex((at) => at > word.index);
  return own < 0 ? null : { pct: tokens[1 - own].value, hydration: tokens[own].value };
}

/**
 * 한 줄에 여러 재료를 쓰는 표기("강력분 500 / 물 350 / 소금 10") 분할.
 * 그램 수량을 가진 조각이 2개 이상일 때만 분할을 채택한다 —
 * "밀가루(강력/T65) 500g" 같은 줄은 그대로 둔다. 분수(1/2)의 /는 구분자가 아니다.
 * 밀가루 대비 %만 적은 물·소금·르방 조각("500g flour, 75% water, 20% starter, 2% salt")도 수량을 가진 조각으로 센다.
 * - 짝이 맞는 괄호 안의 구분자는 부연이다("300 g flour (tipo 0, W 320)") — 다만 괄호 밖에 양이 없고 괄호 하나 안에 재료가 둘
 *   이상이면("오토리즈 (강력분 450g, 통밀 50g, 물 350g)") 그 괄호 안이 재료 목록이다. 괄호 앞 이름이 재료이고 괄호 속에 다른
 *   종류의 재료가 없으면("Flour (400g bread, 100g whole wheat)", "물 (처음 300g, 나중에 50g)") 괄호 속은 그 재료의 내역이라,
 *   이름 없는 첫 조각과 때·쓰임만 적은 뒤 조각에 그 이름을 붙인다
 * - 미터법과 oz·lb를 나란히 적은 "500g / 17.6 oz"의 /는 구분자가 아니다
 * - 수 앞의 and·et·with·avec("100 grams of starter and 10 grams of salt", "500g flour with 330g water")와 이름 붙은 양 사이의 +("소금 10g + 물 15g")도 나눈다
 */
function splitSegments(line: string, spacedTable = true): string[] {
  const label = outsideParens(line);
  if (label !== line && !hasAmount(numberTokens(label))) {
    for (const [a, b] of parenSpans(line)) {
      const inner = splitFlat(line.slice(a + 1, b), spacedTable);
      const kinds = inner.filter(isNamedAmount).map(ingredientKind);
      if (kinds.length < 2) continue;
      // 괄호 앞이 재료 이름이고 괄호 속에 다른 종류의 재료가 없으면 그 재료의 내역이다 — 다른 재료가 섞여 있으면
      // ("Rye bread (300g rye flour, 200g water, 8g caraway seeds)") 앞의 글은 제목·머리글이다
      const kind = ingredientKind(label);
      if (kind === null || kinds.some((k) => k !== null && k !== kind)) return inner;
      // 괄호 앞 이름은 첫 조각의 이름이고, 뒤 조각은 이름 없이 때·쓰임만 적었을 때("50g later") 같은 재료다
      let first = true;
      return inner.map((x) => {
        if (!isNamedAmount(x)) return x;
        const named = ingredientKind(x) === null && (first || isAmountNote(x));
        first = false;
        return named ? `${label.trim()} ${x.trim()}` : x;
      });
    }
  }
  return splitFlat(line, spacedTable);
}

/** 괄호 속 목록을 풀지 않고 구분자·'+'·공백으로만 나눈다 */
function splitFlat(text: string, spacedTable = true): string[] {
  // 괄호 속 목록의 고르는 표기도 앞의 것만 읽는다 — "Yeast (3g instant, or 9g fresh)"
  const line = dropAlternative(text);
  const separators: string[] = [];
  const found: string[] = [];
  for (const [i, sentence] of sentences(line).entries()) {
    if (i > 0) separators.push('.');
    found.push(...splitOutside(sentence, SEGMENT_SEPARATOR, separators));
  }
  // 나눈 자리 가운데 도로 붙이는 곳 (뒤에서부터 본다 — 도로 붙은 조각의 양은 앞 조각에 딸린다) —
  // - and·with 뒤가 %로 시작하는데 재료 이름이 없으면("starter with 100% hydration 100g", "flour with 12% protein 500 g")
  //   앞 재료를 꾸미는 말이다 ("flour with 70% water"의 물은 다른 재료다)
  // - 이모지 뒤 조각에 양이 없으면("르방 100g 🌾 뒤흐", "오늘의 빵 🍞 시골빵") 앞 글에 딸린 말이다
  // 배합의 기준이 되는 재료의 양을 적은 머리말("For", "Pour" + 양) 뒤의 쌍점도 조각을 가른다 — "Pour 1 kg de farine : 70 % d'eau, …",
  // "For 1kg flour: 70% water, …". 재료 줄의 쌍점("Flour 500g: 400g bread flour, 100g whole wheat")은 그 양의 내역·메모를 연다
  const colon = found[0].search(/[:：][ \t]/u);
  const basis = colon > 0 ? /^([^\p{L}\p{N}]*)(?:for|pour)[ \t]+(?=[0-9])/iu.exec(found[0].slice(0, colon)) : null;
  if (basis && numberTokens(found[0].slice(0, colon)).some((t) => t.kind === 'mass' || t.written === true) && ingredientKind(found[0].slice(0, colon)) !== null && /[0-9]/u.test(found[0].slice(colon))) {
    // 기준을 밝히는 머리말은 이름이 아니다
    found.splice(0, 1, basis[1] + found[0].slice(basis[0].length, colon), found[0].slice(colon + 1));
    separators.unshift(':');
  } else if (colon > 0) {
    // 재료의 양 뒤 쌍점에 그 내역을 적은 줄 — 뒤의 양을 더하면 앞의 양이고 다른 재료가 섞이지 않았다. 밀가루를 밀가루 이름들로 나눴으면
    // 내역을 읽고("Flour 500g: 400g bread flour, 100g whole wheat"), 아니면 앞의 양만 읽는다 ("Water 350g: 325g for autolyse, 25g
    // with the salt", "Levain 100g: 20g starter, 40g flour, 40g water")
    const weights = (text: string): NumberToken[] => numberTokens(text).filter((t) => t.kind === 'mass' || t.written === true);
    const head = found[0].slice(0, colon);
    const whole = weights(head);
    const kind = whole.length === 1 ? ingredientKind(head) : null;
    const tail = kind === null ? [] : [found[0].slice(colon + 1), ...found.slice(1)].flatMap((x) => splitOutside(x, /\+/gu)).filter((x) => weights(x).length > 0);
    const shares = tail.map((x) => ingredientKind(x));
    if (
      tail.length >= 2 &&
      Math.abs(tail.reduce((a, x) => a + weights(x).reduce((b, t) => b + t.value, 0), 0) - whole[0].value) <= 1 &&
      // (물의 내역에 낀 소금은 넣는 때를 적은 말이다 — "물 350g: 오토리즈 325g, 소금 넣을 때 25g")
      shares.every((k) => k === null || k === kind || (kind === 'levain' && (k === 'flour' || k === 'water' || k === 'yeast')) || (kind === 'water' && k === 'salt'))
    ) {
      if (kind !== 'flour' || shares.some((k) => k !== 'flour')) return [head];
      found[0] = found[0].slice(colon + 1);
    } else if (
      kind !== null &&
      (flourPercent(found[0].slice(colon + 1)) !== null || (![null, kind].includes(ingredientKind(found[0].slice(colon + 1))) && hasAmount(numberTokens(found[0].slice(colon + 1)))))
    ) {
      // 쌍점 뒤가 다른 재료의 양이나 %면 따로 읽는다 — "Flour 500g: 350g water, 10g salt", "Flour 1kg: 70% water, 2% salt, 1% yeast"
      found.splice(0, 1, head, found[0].slice(colon + 1));
      separators.unshift(':');
    } else if (
      kind !== null &&
      AMOUNT_END.test(head) &&
      weights(found[0].slice(colon + 1)).length > 0 &&
      (ingredientKind(found[0].slice(colon + 1)) === null || (tail.length === 1 && shares[0] === kind))
    ) {
      // 양 바로 뒤의 쌍점 뒤가 다른 재료 없는 메모면 그 속의 양은 앞 양의 일부다 — "Water 350g: hold back 25g for the salt",
      // "Water 375g: 25g held back", "Flour 500g: I use 100g whole wheat in it". 뒤 조각들에 양이 없으면 메모의 나머지다
      // ("Water 350g: 300g now, rest later")
      if (found.slice(1).every((x) => !hasAmount(numberTokens(x)))) return [head];
      found[0] = head;
    }
  }
  const joined = new Set<number>();
  let amount = false;
  for (let i = found.length - 1; i > 0; i--) {
    amount ||= hasAmount(numberTokens(found[i]));
    const separator = separators[i - 1];
    // 양 없는 르방 낱말 뒤의 "100% water 100g"도 그 르방의 수분율과 양이다 ("starter with 100% water 100g")
    const qualifier = /\p{L}/u.test(separator)
      ? LEADING_PERCENT.test(found[i]) &&
        (ingredientKind(found[i]) === null ||
          (coreKind(found[i]) === 'water' && hasAmount(numberTokens(found[i])) && coreKind(found[i - 1]) === 'levain' && !hasAmount(numberTokens(found[i - 1]))))
      : separator === '/'
        ? // 이름 없는 양 뒤의 빗금 다음이 컵·온스로 적은 양이면 같은 양을 두 단위로 적은 것이다 — "40ml/1 1/2fl oz olive oil", "10g/1/4oz salt"
          /^[ \t]*[0-9]/u.test(found[i]) &&
          !/\p{L}/u.test(ingredientName(found[i - 1])) &&
          hasAmount(numberTokens(found[i - 1])) &&
          [numberTokens(found[i])[0]].some((t) => t !== undefined && (t.kind === 'measure' || t.imperial))
        : /\p{Extended_Pictographic}/u.test(separator) && !amount;
    if (qualifier) joined.add(i);
    else amount = false;
  }
  const pieces = [found[0]];
  for (let i = 1; i < found.length; i++) {
    if (joined.has(i)) pieces[pieces.length - 1] += separators[i - 1] + found[i];
    else pieces.push(found[i]);
  }
  const parts = firstYeast(pieces.flatMap(plusParts).flatMap((piece) => splitRun(piece, spacedTable)));
  // 조각이 하나면 줄 그대로다 — 이어 쓴 양을 붙인 조각("Water 700g + 50g")만 원문과 다르다
  if (parts.length <= 1) return parts;
  const numeric = parts.filter((p) => hasAmount(numberTokens(p)));
  if (numeric.length >= 2) return parts;
  // 이름 붙은 양 옆의 %만 적은 물·소금·르방, 또는 그런 조각뿐인 줄("water 75%, starter 20%, salt 2%"). 이름 없는 양("Water 80% |
  // 400g")은 그 %와 같은 재료의 것이고, 제목에 붙인 통계("Country loaf — 75% hydration, 20% levain, 2% salt")는 재료가 아니다.
  // 가운뎃점 뒤의 수분 표기("요거트 100 g (10.0%) · water 90.0%")는 앱 배합표 액체 행의 것이라 %만 적은 물이 아니다
  const notes = found.filter((piece, i) => i > 0 && separators[i - 1] === '·' && WATER_NOTE.test(piece));
  const rates = parts.filter((p) => !notes.includes(p) && flourPercent(p) !== null);
  const rated = rates.filter((p) => coreKind(p) !== null).length;
  // 양 없이 %뿐인 줄은 조각마다 이름 붙은 % 하나여야 하고, 다른 재료(이스트·오일 …)가 섞였으면 물·소금·르방이 둘 이상이어야 한다
  // ("Water 70%, salt 2%, yeast 1%")
  const whole = rates.length === parts.length && (rated === parts.length || rated >= 2);
  return rated >= 1 && (numeric.length === 1 ? isNamedAmount(numeric[0]) : whole) ? parts : [line];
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
      outsideParens(t),
    )
  );
}

/**
 * 조리 문장 — 무게 단위 없이 맨 숫자만 남은 줄이 조리 동사로 시작하거나("Shape into 2 boules",
 * "Preheat Dutch oven to 500", "Enfournez 25") 조리 낱말 바로 뒤가 수이거나("오븐 250", "폴딩 3", "Oven 450") 조리 서술어로
 * 끝나면("오븐 250 예열") 재료가 아니다. 줄 안 어디에나 있는 낱말로는 보지 않는다 —
 * "Oven-dried tomatoes 50"·"오븐에 구운 호두 80"·"접기용 버터 250"은 재료다
 */
const METHOD_VERBS =
  'bake|preheat|heat|shape|score|stretch|fold|knead|proof|add|mix|combine|rest|let|cover|uncover|place|transfer|remove|turn|reduce|lower|cool|dissolve|autolyse|bulk|refrigerate|retard|steam|slash|use|préchauff(?:er|ez)|enfourn(?:er|ez)|cuire|cuisson|façonn(?:er|ez)|laiss(?:er|ez)|ajout(?:er|ez)|mélang(?:er|ez)|four|vitesse';
const METHOD_LEAD = new RegExp(`^(?:(?:then|and|next|now|finally)[ \\t]+)?(?:${METHOD_VERBS})(?![\\p{L}\\p{N}-])`, 'iu');
/** 공정을 가리키는 한국어 낱말 — 배합을 적은 문장 뒤의 문장에서 본다 ("…소금 20이에요. 오토리즈 30 후 믹싱") */
const METHOD_WORD_KO = /오토리즈|믹싱|폴딩|접기|펀칭|발효|휴지|벤치|성형|예열|굽기|굽고|구워|오븐/u;
/** 온도·시간을 적는 자리의 수 — "at 230", "@ 450", "à 240", 공정 낱말 바로 뒤의 수("오토리즈 30 후 믹싱") */
const TIMED_NUMBER = new RegExp(`(?<![\\p{L}\\p{N}])(?:at|à)[ \\t]+[0-9]|@[ \\t]*[0-9]|^(?:${METHOD_WORD_KO.source})[ \\t]*[0-9]`, 'iu');
/** 줄 안의 조리 동사 — "salt, rest 30"의 30은 소금 양이 아니다 */
const METHOD_VERB_INSIDE = new RegExp(`(?<![\\p{L}\\p{N}-])(?:${METHOD_VERBS})(?![\\p{L}\\p{N}-])`, 'iu');
const METHOD_LEAD_KO =
  /^(?:오븐|예열|굽기|스팀)(?:은|는|을|를|이|가|도)?[^\p{L}\p{N}]*[0-9]|^뚜껑[ \t]*(?:덮고|닫고|열고|덮어|열어)[^\p{L}\p{N}]*[0-9]|(?<![가-힣])(?:폴딩|접기|펀칭)(?:은|는|을|를|이|가|도)?[^\p{L}\p{N}]*[0-9]/u;
/** 오븐 낱말 바로 뒤가 수인 줄 — "Oven 450", "Dutch oven 475, lid on 20" */
const METHOD_NOUN = /^(?:(?:dutch|the)[ \t]+)?oven[^\p{L}\p{N}]*[0-9]/iu;
/**
 * 온도 낱말 — "Dough temp 78", "Water temp 30", "반죽 온도 26", "Température de l'eau : 28" (줄 어디서나 본다).
 * 온도 줄이 아닌 경우는 isTemperatureLine
 */
const TEMP_WORD = /(?<![\p{L}\p{N}])temp(?:erature|érature)?(?![\p{L}\p{N}])|온도/iu;
/**
 * "room temp(erature)" 뒤에 양이 온 재료 줄 — "Water at room temp 330", "Milk, room temperature 200",
 * "Room temp water 325" (재료 낱말 뒤에 양). "If your room temp is above 26"은 온도 줄
 */
const ROOM_TEMP = /(?<![\p{L}\p{N}])room[ \t\u00A0\u202F\u3000-]+temp(?:erature)?(?![\p{L}\p{N}])/iu;
const TEMPERED_WORD = /(?<![\p{L}\p{N}])(?:water|milk|butter(?:milk)?|eggs?|cream|yogh?urt|starter|levain)(?![\p{L}\p{N}])/iu;
/**
 * 재료 낱말 뒤 어딘가에 수가 있는가 — 첫 재료 낱말 뒤에 수가 없으면 그 뒤의 낱말 뒤에도 없으므로 첫 낱말만 본다 (낱말마다 줄 끝까지
 * 다시 훑지 않게. 줄에는 줄바꿈 글자가 없다)
 */
function hasTemperedIngredient(lead: string): boolean {
  const word = TEMPERED_WORD.exec(lead);
  return word !== null && /[0-9]/u.test(lead.slice(word.index + word[0].length));
}
const BAKE_TAIL = /(?:굽기|굽는다|굽습니다|구워요?|굽고|예열(?:하기|한다|해요)?)[^\p{L}\p{N}]*$/u;
/**
 * 공백 뒤 자리에서는 시작하지 않는다 — 그런 자리의 매치가 있으면 공백 앞 자리에서도 맞으므로 첫 매치는 같다 (공백이 길게 이어진 줄에서
 * 자리마다 공백을 다시 훑지 않게)
 */
const FOLD_TAIL = /(?<![ \t])(?:[ \t]*넣고)?[ \t]*(?:접기|폴딩)[^\p{L}\p{N}]*$/u;
/** 재료를 목적어로 받는 동사 — 뒤가 재료면 동사만 떼고 읽는다 ("Add walnuts 80", "Fold in 100 cheese", "Ajouter sel 10") */
const ADD_LEAD =
  /^(?:(?:then|and|next|now|finally)[ \t]+)?(?:add|combine|dissolve|ajout(?:er|ez)|incorpor(?:er|ez)|(?:fold|stir|knead|mix|work)[ \t]+in)(?![\p{L}\p{N}-])[ \t]*:?[ \t]*/iu;
/** 조리 동사 뒤에 와도 재료로 읽는 낱말 — 밀가루·물·소금·르방 말고 흔한 부재료 ("Cool butter 50", "Dissolve yeast 3") */
const METHOD_OBJECT_KEYWORDS = [
  ...MILK_KEYWORDS, ...EGG_KEYWORDS, 'butter', '버터', 'beurre', 'yeast', '이스트', 'levure',
  'sugar', '설탕', 'sucre', 'oil', '오일', 'huile', 'honey', '꿀', 'miel',
];
/** 동사 바로 뒤가 이런 낱말이면 재료가 아니라 서술이다 ("Add to the bowl 2", "Mix in on low 5") */
const FUNCTION_START =
  /^(?:on|at|for|until|in|to|into|with|by|every|the|a|an|all|more|another|each|it|them|this|that|when|if|le|la|les|au|aux|dans|sur)(?![\p{L}\p{N}])/iu;
/** 이어 쓰는 서술 — "르방 100g을 넣고 3분 믹싱", "물에 풀어", "소금을 녹여" ("소금 10 추가" 같은 약식 목록은 아니다) */
const KO_CLAUSE = /넣[고어은는]|넣는다|섞[고어은는]|풀어|녹[여이]|붓[고는]|부어/u;
/** 조리 낱말로 시작해 쌍점으로 끝나는 라벨 — "Autolyse:", "Bake day:", "Final mix:" */
const METHOD_LABEL = /^\p{L}+(?:[ \t]+\p{L}+)?[ \t]*:[ \t]*/u;
/** 스팀을 가리키는 낱말로 시작하는 줄 */
const STEAM_LEAD = /^(?:steam(?![\p{L}\p{N}-])|스팀|buée|vapeur)/iu;
/** 재료의 일부를 남겨 두라는 말로 시작하는 줄 — 그 양은 목록에 적힌 양의 일부다 ("Hold back 25g of the water for the salt.", "Garder 25 g d'eau pour le sel.") */
const RESERVE_LEAD = /^(?:hold[ \t]+back|keep|save|reserve|withhold|set[ \t]+aside|garde[rz]|réserve[rz])(?![\p{L}\p{N}-])/iu;
/**
 * 지난 일로 적은 공정 — 조리 동사의 과거형 뒤에 전치사·때를 가리키는 말이나 수가 온다 ("shaped at 10", "Baked at 240", "baked this
 * morning at 450", "baked 475", "folded , shaped at …"). 재료를 꾸미는 말("Mixed seeds 50", "Toasted walnuts 80")은 아니다
 */
const PAST_METHOD =
  /^(?:baked|shaped|mixed|folded|proofed|proved|rested|divided|scored|preheated|kneaded|bulked|retarded|fermented|autolysed)(?:[ \t]+(?:at|into|in|for|on|around|about|until|till|then|with|this|the|it|and|overnight|next|after|before)(?![\p{L}\p{N}])|[ \t]*[0-9@,])/iu;
/** 지난 일로 적은 굽기 단계의 머리 — "baked 20 lid on …", "Preheated to 250, …" */
const BAKED_LEAD = /^(?:baked|preheated)(?![\p{L}\p{N}-])/iu;
/** 섞었다는 말 바로 뒤에 양을 적은 머리 — "Mixed 500 flour, 350 water, …" */
const PAST_MIX = /^(?:mixed|combined)[ \t]+(?=[0-9])/iu;
/**
 * 양 앞에서 그 양이 배합의 기준임을 밝히는 말 — "* based on 500g flour", "pour 500 g de farine", "For 1kg flour: 70% water, …"
 * (그 양은 목록에 이미 적힌 양을 되풀이한 것이거나, 목록에 없으면 그 재료의 양이다)
 */
const BASIS_LEAD = /(?<![\p{L}\p{N}])(?:based[ \t]+on|for|per|pour)[ \t]+(?:(?:every|each|chaque)[ \t]+)?$/iu;
/**
 * 양 뒤에서(또는 괄호 속에서) 그 양이 배합의 기준임을 밝히는 말 — "밀가루 1kg 기준", "배합표 (밀가루 1kg 기준)", "Formula (based on
 * 1000g flour)". BASIS_LEAD와 같이 읽는다: 아래 목록이 같은 양(또는 그 합)을 적었으면 되풀이다
 */
const BASIS_MARK = /[0-9][ \t]*(?:kg|g|그램)(?:을|를)?[ \t]*기준|(?<![\p{L}\p{N}])based[ \t]+on[ \t]+[0-9]/iu;
/** 단계 이름을 라벨로 쓴 줄 — "오토리즈: 강력분 500g + 물 350g", "믹싱 - 르방 100g, 소금 10g" */
const STAGE_LABEL_KO = /^(?:오토리즈|믹싱)[ \t]*[:–—-]/u;
/** 굽기 단계 머리 — 이 줄의 물은 스팀용이지 배합이 아니다 ("Preheat oven 250, pour boiling water 200 into tray", "오븐 250 예열, 끓는 물 200 붓기") */
const BAKE_LEAD =
  /^(?:(?:then|and|next|now|finally)[ \t]+)?(?:bake|preheat|steam|préchauff(?:er|ez)|enfourn(?:er|ez)|cuire|cuisson|four|(?:(?:dutch|the)[ \t]+)?oven)(?![\p{L}\p{N}-])|^(?:오븐|예열|굽기|스팀)/iu;

/**
 * 분량 낱말 — "Serves 8", "Makes 12 rolls", "Yield: 2", "분량: 8개", "생산량 600g × 4개", "Pour 2 pains",
 * "Ingrédients pour 1 pain d'environ 900 g"
 */
const YIELD_WORD = String.raw`(?:serves?|servings?|yields?|makes?|portions?|rendement|분량|생산량|수량|개당)(?![\p{L}\p{N}])`;
const YIELD_POUR = String.raw`(?:(?:ingr[ée]dients[ \t]+)?pour[ \t]+(?:[0-9]+|une?|deux|trois|quatre)[ \t]+(?:(?:gros|grands?|petits?)[ \t]+)?(?:pains?|personnes?|baguettes?|pièces?|parts?|pâtons?|pizzas?|moules?)|for[ \t]+(?:[0-9]{1,2}|an?|one|two|three|four)[ \t]+(?:(?:large|small|medium|big|mini)[ \t]+)?(?:loaf|loaves|rolls?|buns?|bagels?|baguettes?|pizzas?|boules?|people|servings?))(?![\p{L}\p{N}])`;
/** 프랑스어 분량 줄 — "Pour N" 뒤에 단위 없이 두 낱말까지 ("Pour 2 brioches", "Pour 12 petits roulés"). 1: 개수 */
const POUR_COUNT = /^pour[ \t]+([0-9]{1,2})[ \t]+\p{L}[\p{L}'’-]*(?:[ \t]+\p{L}[\p{L}'’-]*)?[^\p{L}\p{N}]*$/iu;
/** 분량 줄 머리 */
const YIELD_LEAD = new RegExp(`^(?:${YIELD_WORD}|${YIELD_POUR})`, 'iu');
/**
 * 분량 머리 + 구분 기호의 길이(없으면 null) — "Makes 2 loaves: …", "Pour 2 pains : …", "Makes 2 loaves – …",
 * "Makes 2 loaves. 1000g flour, …" (구분 기호 앞에 수가 있을 때만. 줄표는 엔·엠 대시, 붙임표는 앞에 공백이 있을 때 —
 * "2-3 loaves"는 구분이 아니다. 마침표는 뒤가 공백일 때 — "1.8 kg"는 아니다). 첫 수 뒤의 첫 구분 기호를 차례로 찾는다 —
 * 수가 길게 이어진 줄에서도 글 길이만큼만 걸린다
 */
const YIELD_HEAD = new RegExp(`^[^\\p{L}\\p{N}]*(?:(${YIELD_WORD}(?:[ \\t]*:)?)|${YIELD_POUR})`, 'iu');
function yieldLeadLength(line: string): number | null {
  const head = YIELD_HEAD.exec(line);
  if (!head) return null;
  let from = head[0].length;
  if (head[1] !== undefined) {
    // 분량 낱말 뒤에는 구분 기호보다 먼저 수가 와야 한다
    const first = /[0-9:–—]/gu;
    first.lastIndex = from;
    const at = first.exec(line);
    if (!at || !/[0-9]/u.test(at[0])) return null;
    from = at.index + 1;
  }
  const separator = /(?<![ \t])[ \t]*[:–—][ \t]*|(?<![ \t])[ \t]+-[ \t]*|\.[ \t]+/gu;
  separator.lastIndex = from;
  const end = separator.exec(line);
  return end ? end.index + end[0].length : null;
}

/** 분량 낱말 바로 뒤(쌍점·어림말 건너)가 수인 꼴 — "Makes 100 g levain", "Yield: about 12", "분량 8개" */
const YIELD_DIRECT = new RegExp(
  String.raw`^${YIELD_WORD}[^\p{L}\p{N}]*(?:(?:about|approx(?:imately)?|around|roughly|environ|약|대략)[^\p{L}\p{N}]+)*\p{Nd}`,
  'iu',
);
/**
 * 분량 낱말이 시키는 말로 쓰인 조각인가 — 바로 뒤가 수가 아니고 아는 재료의 양이 적혀 있다 ("Make dough: 500g bread flour",
 * "Portion out 500g flour"). 그런 조각은 분량 줄이 아니라 재료다
 */
function isYieldVerb(piece: string): boolean {
  // 로마자 낱말만이다 — "분량"·"수량"은 동사로 쓰지 않는다
  return /^[A-Za-z]/u.test(piece) && !YIELD_DIRECT.test(piece) && hasAmount(numberTokens(piece)) && ingredientKind(piece) !== null;
}

/**
 * 한 줄 메모의 머리 — "Note: use when doubled", "Tip: …", "참고: 물은 여름엔 340g", "꿀팁 - 물은 미지근하게", "Note for next
 * time: …" (그 줄만 건너뛴다. 섹션은 그대로다). 뒤에 글이 없으면("Notes:", "노트:") 머리글이다
 */
const NOTE_LEAD =
  /^[^\p{L}\p{N}]*(?:notes?|tips?|n\.?b\.?|astuces?|remarques?|참고|꿀?팁|노트|메모)(?![\p{L}\p{N}])(?:[ \t]*(?:[–—]|[ \t]-[ \t])|[^:：0-9]{0,20}[:：])[ \t]*(?=[^ \t])/iu;

/** 양이 적힌 밀가루·물·소금·르방 조각인가 — 조리 줄·분량 줄에 이어 쓴 배합을 알아보는 데 쓴다 */
function isCoreIngredient(part: string): boolean {
  const grams = pickGrams(part);
  return (
    grams !== undefined &&
    grams > 0 &&
    (matchesFlour(part) || matchesWater(part) || matchesSalt(part) || matchesLevain(part))
  );
}

function isYeastLine(line: string): boolean {
  // "levure chimique"는 베이킹파우더다
  return (contains(line, ['이스트', 'yeast', 'levure', '효모']) && !/levure[ \t]+chimique/iu.test(line)) || containsWord(line, 'IDY');
}

/** 양 뒤에서 그 재료의 쓰임·때를 여는 말 — 그 뒤의 낱말은 다른 재료를 가리킨다 ("50g water with the salt", "Salt 20g, added after the levain") */
const GOVERNING = /(?<![\p{L}\p{N}])(?:with|for|to|in|into|after|before|until|when|once|avec|pour|dans|après|avant)(?![\p{L}\p{N}])/iu;

/** 쓰임을 낱말 하나로 밝힌 괄호 — "(levain)", "(for the levain)", "(르방용)", "(pour le levain)" */
const LEVAIN_TAG = /^(?:(?:for|pour)[ \t]+(?:(?:the|le)[ \t]+)?)?\p{L}+$/iu;
/** 르방에 쓴다고 괄호로 밝힌 밀가루·물 줄이면 그 종류 — "Flour (levain) 100g", "물 (르방용) 100g", "Farine (pour le levain) 100 g" */
function levainTagged(line: string): 'flour' | 'water' | null {
  if (!line.includes('(')) return null;
  const kind = coreKind(line);
  if (kind !== 'flour' && kind !== 'water') return null;
  return parenSpans(line).some(([a, b]) => LEVAIN_TAG.test(line.slice(a + 1, b).trim()) && matchesLevain(line.slice(a + 1, b))) ? kind : null;
}

/**
 * 재료 종류를 가리는 글 — 괄호 밖이 아는 재료면 괄호 속 메모("50g water (reserved, to add with the salt)",
 * "밀가루 (르방용)")는 빼고 보고, 양 뒤에 쓰임·때를 덧붙였으면 그 앞까지만 본다 ("25g water for the salt"는 물, "Salt 20g -
 * add after levain"은 소금, "20g baking soda for the water bath"는 모르는 재료다)
 */
function classText(line: string): string {
  let cls = classCache.get(line);
  if (cls === undefined) classCache.set(line, (cls = classOf(line)));
  return cls;
}
/** 같은 조각의 판정을 다시 하지 않게 기억해 둔다 (tokenCache와 같이 parseRecipeText가 비운다) */
const classCache = new Map<string, string>();
function classOf(line: string): string {
  const outer = outsideParens(line);
  // 양이 하나뿐인 줄에 재료가 둘 나오면 양은 그 양이 적힌 절의 재료 것이다 — "add levain and 10g salt", "르방 전량, 소금 10g",
  // "10g salt and the levain" (양이 적힌 절에 아는 재료 이름이 있을 때만)
  if (numberTokens(outer).filter((t) => t.kind === 'mass' || t.kind === 'bare').length === 1) {
    const clauses = splitOutside(outer, ADDED_SEPARATOR);
    const amounted = clauses.length > 1 ? clauses.filter((c) => hasAmount(numberTokens(c))) : [];
    // %로 시작하는 절은 앞 재료를 꾸미는 말이다 ("starter with 100% water 100g")
    if (amounted.length === 1 && namesIngredient(amounted[0]) && !LEADING_PERCENT.test(amounted[0].trim())) return amounted[0];
  }
  const first = outer.search(/[0-9]/u);
  const note = first < 0 ? -1 : outer.slice(first).search(GOVERNING);
  if (note >= 0) return outer.slice(0, first + note);
  // 괄호 밖이 아는 재료일 때만 — "強力粉 (bread flour) 50g"처럼 괄호 속이 이름 풀이면 줄 전체로 본다. 괄호 밖에 이름이 있고
  // 괄호 속이 풀이가 아니라 메모면("Raisins 100g (soaked, water discarded)", "크랜베리 60g (물에 불림)") 메모의 낱말은 종류를 정하지 않는다
  if (namesIngredient(outer) || !/\p{L}/u.test(ingredientName(outer))) return namesIngredient(outer) ? outer : line;
  // 수가 적힌 괄호("캉파뉴 배합 (밀가루 1kg 기준)", "비가(수분율 50%) 300g")는 메모가 아니라 그 재료의 양·수분율이다
  // 이름 바로 뒤, 양보다 앞에 놓인 괄호("Atta (Indian whole wheat flour) 500g")는 이름을 푼 것이기 쉽다 — 느슨하게 본다
  const amount = line.search(/[0-9]/u);
  return parenSpans(line).some(([a, b]) => isGloss(line.slice(a + 1, b), b < amount) || /[0-9]/u.test(line.slice(a + 1, b))) ? line : outer;
}

/**
 * 괄호 속이 재료 이름의 풀이인가 — 쉼표로 가른 토막 가운데 세 낱말까지이고 재료 낱말이 든 것이 있다 ("(bread flour)",
 * "(강력분)", "(water or milk)", "(semola rimacinata)", "(bread flour, sifted)"). 전치사나 -ed 꼴이 낀 토막("soaked in water",
 * "water discarded")은 메모다. named: 이름 바로 뒤·양 앞의 괄호 — 재료 낱말이 토막의 머리말이면 낱말 수를 세지 않는다
 */
function isGloss(inner: string, named = false): boolean {
  return inner.split(/[,;]/u).some((piece) => {
    const words = piece.match(/[\p{L}\p{M}\p{N}'’-]+/gu) ?? [];
    if (words.length < 1) return false;
    // 이름 뒤·양 앞의 괄호 — 재료 낱말이 토막의 끝말이거나 바로 뒤에 출처·재료를 잇는 말(from, by, de …)이 따르고, 그 앞에 전치사·
    // 부정·이음말이 없으면 낱말 수와 상관없이 풀이다 ("Indian whole wheat flour", "high-gluten flour from King Arthur", "farine de
    // blé dur et orge"). 메모는 아니다 — "rinsed of salt", "no added sugar or salt", "salt-packed", "plus water to cover", "rye
    // flour + boiling water", "소금 없는 것"
    // (그런 말은 첫 것의 자리만 본다 — 그 뒤의 재료 낱말은 모두 메모 속이다)
    const bar = named && !/[+/]/u.test(piece) ? words.findIndex((x) => GLOSS_BAR.test(x)) : 0;
    if (
      named &&
      !/[+/]/u.test(piece) &&
      words.some(
        (w, i) =>
          (bar < 0 || i <= bar) &&
          (i === words.length - 1 || GLOSS_SOURCE.test(words[i + 1])) &&
          !/ed$/iu.test(w) &&
          namesIngredient(w) &&
          (!w.includes('-') || namesIngredient(w.slice(w.lastIndexOf('-') + 1))),
      )
    ) {
      return true;
    }
    // 한글 토막은 재료 낱말로 끝나야 한다 — "(물에 불림)"의 물은 조사가 붙은 말이다
    return (
      words.length <= 3 &&
      namesIngredient(/[가-힣]/u.test(piece) ? words[words.length - 1] : piece) &&
      !words.some((w) => GLOSS_GOVERNOR.test(w))
    );
  });
}
/** 풀이 속 재료 낱말 바로 뒤에 올 수 있는 말 — 출처·재료·상태를 잇는다 ("flour from …", "farine de …", "water at room temperature") */
const GLOSS_SOURCE = /^(?:from|by|at|de|du|des|à|d['’]\p{L}+)$/iu;
/** 재료 낱말 앞에 있으면 풀이가 아니라 메모인 말 — 전치사·부정·이음말 */
const GLOSS_BAR = /^(?:in|into|with|for|to|from|under|of|on|dans|avec|pour|à|en|sous|sur|no|not|without|or|nor|plus|and|sans|ni|ou|et|which|that)$/iu;
/** 괄호 속 토막을 메모로 만드는 낱말 — 전치사와 -ed 꼴 */
const GLOSS_GOVERNOR = /^(?:in|with|for|to|from|dans|avec|pour|à|en)$|ed$/iu;

/** 아는 재료 이름(르방·소금·이스트·우유·달걀·물·밀가루)이 나오는가 */
function namesIngredient(text: string): boolean {
  return (
    matchesLevain(text) || matchesSalt(text) || isYeastLine(text) || matchesMilk(text) || matchesEgg(text) || matchesWater(text) || matchesFlour(text)
  );
}

/** 줄 머리의 라벨 — 수 없는 짧은 글과 쌍점·줄표 ("Sponge: ", "중종 - ") */
const LEVAIN_LABEL = /^[^0-9:：–—-]{1,40}(?:[:：]|[ \t][–—-](?=[ \t]))[ \t]*/u;

type CoreKind = 'flour' | 'water' | 'salt' | 'levain';

/** 줄이 밀가루·물·소금·르방 중 무엇으로 읽히는가 (parseRecipeText의 분류 순서와 같다) — 바시나주·액체·이스트는 null */
function coreKind(line: string): CoreKind | null {
  if (contains(line, BASSINAGE_KEYWORDS)) return null;
  if (waterRatioNote(line)) return null;
  const cls = classText(line);
  if (matchesLevain(cls)) return 'levain';
  if (matchesSalt(cls)) return 'salt';
  if (isYeastLine(cls)) return null;
  if (matchesMilk(cls) || matchesEgg(cls)) return null;
  if (matchesWater(cls)) return 'water';
  return matchesFlour(cls) ? 'flour' : null;
}

/** 이름으로 알 수 있는 재료 종류 — 밀가루·물·소금·르방과 이스트·우유·계란, 모르는 재료는 null */
function ingredientKind(line: string): CoreKind | 'yeast' | 'milk' | 'egg' | null {
  const core = coreKind(line);
  if (core !== null) return core;
  const cls = classText(line);
  if (isYeastLine(cls)) return 'yeast';
  if (matchesMilk(cls)) return 'milk';
  return matchesEgg(cls) ? 'egg' : null;
}

/**
 * 분량 머리 뒤에 배합을 이어 쓴 줄("Makes 2 loaves: 1000g flour, 700g water, …", "Makes 12 rolls: 500g flour, 300g milk, …")은
 * 머리만 뗀다 — 줄을 통째로 분량 줄로 거르면 첫 재료가 빠진다. 구분 뒤에 밀가루·물·소금·르방이 하나 이상, 양이 적힌
 * 재료가 둘 이상 있어야 배합이다. 아니면 요약이라("Yield: 2", "Makes 1 loaf – 500 g flour, 70% hydration") 그대로.
 * 메모 머리 뒤에 배합을 적은 줄("메모: 강력분 500g, 물 350g, 소금 10g")도 같다
 */
function stripYieldLead(line: string): string {
  const lead = yieldLeadLength(line) ?? NOTE_LEAD.exec(line)?.[0].length;
  if (lead === undefined) return line;
  const rest = line.slice(lead);
  const segs = splitSegments(rest);
  return segs.some(isCoreIngredient) && segs.filter((p) => (pickGrams(p) ?? 0) > 0).length >= 2 ? rest : line;
}

/**
 * 온도 줄인가 (괄호를 뺀 줄에서 본다) — 온도 낱말 뒤의 수는 온도다 ("Dough temp 78", "Température de l'eau : 28").
 * 양이 온도 낱말보다 앞에 있으면 온도를 덧붙인 재료 줄이다 ("물 680 - 온도 32도", "Tangzhong 120, cooled to room temp",
 * "100 starter at room temp")
 */
function isTemperatureLine(lead: string): boolean {
  const m = TEMP_WORD.exec(lead);
  if (!m || hasAmount(numberTokens(lead.slice(0, m.index)))) return false;
  return !(ROOM_TEMP.test(lead) && hasTemperedIngredient(lead));
}

/** 조리 동사·낱말로 시작하거나 조리 서술어로 끝나는가 — 온도 줄 포함 (머리 기호·괄호를 뺀 줄에서 본다) */
function looksLikeMethod(line: string): boolean {
  const t = line.trim();
  const lead = stripLeadingSymbols(outsideParens(t));
  return (
    METHOD_LEAD.test(lead) ||
    PAST_METHOD.test(lead) ||
    METHOD_LEAD_KO.test(lead) ||
    METHOD_NOUN.test(lead) ||
    isTemperatureLine(lead) ||
    // 괄호 속 메모("호두 80 (10분 굽기)")의 서술어는 재료 줄을 지우지 않는다 — 괄호 밖에 글자가 없으면
    // ("230 (20분 굽기)") 괄호 속 서술어로 본다
    BAKE_TAIL.test(lead) ||
    FOLD_TAIL.test(lead) ||
    (!/\p{L}/u.test(lead) && (BAKE_TAIL.test(t) || FOLD_TAIL.test(t)))
  );
}

/**
 * 조리 동사·서술어를 뗀 나머지가 양이 붙은 재료 한 토막이면 그 나머지, 아니면 null —
 * "Add levain 100" → "levain 100", "Autolyse: flour 500" → "flour 500", "소금 10 넣고 폴딩" → "소금 10".
 * 밀가루·물·소금·르방이거나, 재료를 받는 동사(add·fold in …) 뒤의 다른 재료("Add walnuts 80")일 때만.
 * 굽기 단계("Bake 250 with water 50 for steam", "끓는 물 200 붓고 굽기")와 온도 줄은 늘 null — 그 줄의 물은 배합이 아니다
 */
function methodIngredient(line: string): string | null {
  const t = line.trim();
  const lead = stripLeadingSymbols(outsideParens(t));
  // 조리 낱말로 시작하는 라벨("Bake day: flour 500", "Autolyse: flour 500")은 라벨만 뗀다
  const label = METHOD_LEAD.test(lead) ? METHOD_LABEL.exec(lead) : null;
  if (!label && (BAKE_LEAD.test(lead) || BAKE_TAIL.test(lead) || isTemperatureLine(lead))) return null;
  const add = label ? null : ADD_LEAD.exec(lead);
  // 지난 일로 적은 "Mixed 500 flour, …"의 동사도 뗀다 (바로 뒤가 양일 때)
  const rest = (label ?? add ? lead.slice((label ?? add)![0].length) : lead.replace(METHOD_LEAD, '').replace(PAST_MIX, ''))
    .replace(FOLD_TAIL, '')
    .trim();
  if (rest === lead.trim()) return null;
  if (!/\p{L}/u.test(rest) || !hasAmount(numberTokens(rest)) || (rest.match(/\p{L}+/gu) ?? []).length > 4) return null;
  // "Cool the milk to 30", "Add 20 more", "Heat water to 35", "Add salt, rest 30" — 관사·전치사로 시작하거나, 양이 to·at 뒤의
  // 목표값이거나, 다른 조리 동사가 이어지면 서술이다
  if (
    FUNCTION_START.test(rest.replace(/^[0-9]+(?:[.,][0-9]+)?[ \t]*/u, '')) ||
    /(?<![\p{L}\p{N}])(?:to|until|at|à)[ \t]+[0-9]/iu.test(rest) ||
    METHOD_VERB_INSIDE.test(rest)
  ) {
    return null;
  }
  return add || isCoreIngredient(rest) || contains(rest, METHOD_OBJECT_KEYWORDS) ? rest : null;
}

/**
 * 무게 단위 없이 맨 숫자만 남은 조리 문장인가 (온도·시간·횟수는 이미 걷힌 줄) — 조리 낱말을 뗀 나머지가 재료면
 * ("Add salt 10") 재료 줄이다
 */
function isMethodSentence(line: string): boolean {
  const tokens = numberTokens(line.trim());
  if (tokens.some((k) => k.kind === 'mass') || !tokens.some((k) => k.kind === 'bare')) return false;
  return looksLikeMethod(line) && methodIngredient(line) === null;
}

/** 무게 단위가 붙은 수 — 단위 뒤에 조사가 붙어도 된다 ("10g을", "500g에", "10g입니다") */
const WRITTEN_MASS = new RegExp(String.raw`[0-9][ \t]*(?:${GRAM_UNITS})(?![A-Za-z0-9_])`, 'iu');
/** 단위에 조사가 붙은 양 — 문장 속의 양이다 ("르방 100g을 물에 풀어", "물 360g까지") */
const PARTICLE_MASS = new RegExp(String.raw`[0-9][ \t]*(?:${GRAM_UNITS})[가-힣]`, 'iu');

/**
 * 문장으로 쓴 배합 조각인가 — 밀가루·물·소금·르방 가운데 하나만 이름이 나오고 무게가 붙어 있다 ("소금 10g(2%)입니다",
 * "호밀가루 50g을 넣어 섞습니다"). 재료가 둘이면("물 340g에 르방을 풀어주세요") 어느 쪽의 양인지 가릴 수 없는 조리 문장이다.
 * 목록에 이미 있는 재료면 본 루프가 다시 더하지 않는다
 */
function isWrittenAmount(piece: string): boolean {
  return WRITTEN_MASS.test(piece) && coreNames(piece) === 1;
}

/**
 * 문장으로 쓴 재료 줄의 이름 — 짧은 이름(세 낱말까지, 조리 동사 없이) 뒤에 양 하나와 서술어·메모가 오는 줄("강력분 300g
 * 넣어주세요", "우유 200g을 데워요", "※ 밀가루 1kg 기준으로 계산하세요", "설탕 30 넣었어요")의 양 앞 이름, 아니면 null.
 * 밀가루·물·소금·르방이 둘 나오면 단계다 ("물 340g에 르방을 풀어주세요"). 양 앞이 라벨이거나("Recipe: 500g KA bread flour") 양 뒤가
 * 재료 이름이면 이름은 양 뒤에 있다
 */
function sentenceRowName(line: string): string | null {
  const lead = stripLeadingSymbols(outsideParens(line));
  if (numberTokens(lead).filter((t) => t.kind === 'mass' || t.kind === 'bare').length !== 1) return null;
  const at = Math.max(0, lead.search(NAME_AMOUNT));
  const before = lead.slice(0, at);
  if (/[:：][ \t]*$/u.test(before) || (ingredientKind(lead.slice(at)) !== null && ingredientKind(before) === null)) return null;
  const name = trimCharacters(before, NAME_TRIM);
  const words = (name.match(/\p{L}+/gu) ?? []).length;
  return words >= 1 && words <= 3 && !METHOD_VERB_INSIDE.test(name) && coreNames(line) <= 1 ? name : null;
}

/** 문장으로 쓴 재료 줄의 꼴인가 — 이름 뒤의 양에 무게 단위가 붙어 있다 (sentenceRowName) */
function isSentenceRow(line: string): boolean {
  return WRITTEN_MASS.test(stripLeadingSymbols(outsideParens(line))) && sentenceRowName(line) !== null;
}

/** 조각에 이름이 나오는 밀가루·물·소금·르방의 가짓수 */
function coreNames(piece: string): number {
  return [matchesFlour, matchesWater, matchesSalt, matchesLevain].filter((is) => is(piece)).length;
}

/** 반죽의 무게·분할을 적은 줄의 낱말 */
const DIVIDING_LINE =
  /전체\s*반죽|반죽\s*(?:무게|중량)|분할|등분|둥글리기|(?<!\p{L})(?:divide|division|diviser|divisez|pesage|pâtons?|panielli)(?!\p{L})|dough[ \t]+(?:balls?|weight)|ball[ \t]+weight|number[ \t]+of/iu;
/**
 * 나눈다는 말 앞의 글(before)이 재료와 그 양인가 — 무게 단위가 붙은 양이 있고 반죽을 가리키지 않거나("250g butter, cut into …",
 * "물 350g (2분할 투입)"), 단위 없는 양이라도 아는 재료 이름에 양 하나를 붙인 꼴이다 ("물 350 (2분할 투입)"). 반죽의 무게 뒤면 나누는 공정이다
 */
function notesIngredient(before: string, direct = false): boolean {
  // 나눈다는 말 바로 앞(direct)에 재료 이름 없이 적힌 무게는 나눈 덩이의 무게다 — "450g 분할", "1차 발효 후 450g 분할", "450g divide".
  // 이름 없이 무게 × 개수만 적은 것도 그렇다 ("280g x 4 로 분할, 둥글리기 후 …", "4 x 250g로 분할")
  if (direct && ingredientKind(before) === null && (PIECE_WEIGHT.test(before) || (WEIGHT_TIMES.test(before) && !/\p{L}/u.test(ingredientName(before.replace(WEIGHT_TIMES, ' ')).replace(/^(?:으로|로|씩)$/u, ''))))) return false;
  return (numberTokens(before).some((t) => t.kind === 'mass') && !/반죽|도우|dough|pâte/iu.test(before)) || isBareRow(before);
}
/** 모양을 잡거나 나누는 동사로 시작하는 줄 — "Shape into balls of 250g each", "Preshape into 250g balls", "Ball up at 250g each" */
const SHAPE_VERB = String.raw`(?:(?:pre-?)?shape|ball|round|scale|portion|form|façonn(?:er|ez)|boul(?:er|ez))`;
/**
 * 그 동사 뒤에 덩이로 만든다는 말이 따른다 — 전치사가 바로 따르거나("Shape into …", "Ball up at 250g"), 가까이에 빵을 세는 낱말에
 * 붙은 무게가 있다 ("Scale 280g pieces and round", "Form 250g balls", "Round the dough, 430g per loaf", "Ball up 4 pieces at 210g").
 * 재료 이름이 따르는 줄("Ball mozzarella 125g", "Round of brie 250g", "Form 250g cold butter into a slab")은 아니다
 */
const SHAPE_LEAD = new RegExp(
  String.raw`^${SHAPE_VERB}(?:(?:[ \t]+(?:up|out|each|(?:the[ \t]+)?(?:dough|loaves|pieces)|la[ \t]+pâte|les[ \t]+pâtons))?[ \t]+(?:(?:into|at|to|en|@)(?![\p{L}\p{N}])|of[ \t]+[0-9])|(?![\p{L}\p{N}-])[^0-9]{0,24}(?:[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)[ \t]+(?:(?:per|each|a|par)[ \t]+)?(?:${BREAD_NOUNS})(?![\p{L}\p{N}])|[0-9]{1,2}[ \t]+(?:${BREAD_NOUNS})[ \t]+(?:at|of|@|de)[ \t]+[0-9]))`,
  'iu',
);

/**
 * 센 덩이에 붙인 무게 — 개수나 '하나씩'을 가리키는 말 + 빵을 세는 낱말 + 무게 ("6 buns at 120g", "Each loaf about 860g", "4 dough
 * balls, 430g each", "한 덩이 430g", "4 pizzas de 250 g")
 */
const PIECE_WEIGHT_LINE = new RegExp(
  String.raw`(?<![\p{L}\p{N}])(?:[0-9]{1,2}|each|per|every|한)[ \t]+${BREAD_SIZE_WORDS}(?:loaf|loaves|buns?|bagels?|baguettes?|pizzas?|rolls?|boules?|pâtons?|dough[ \t]+balls?|덩이|덩어리)[ \t,:]*(?:(?:at|of|about|around|roughly|approximately|environ|de|each|weighing|@)[ \t]+){0,2}[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)(?![\p{L}\p{N}])`,
  'iu',
);
/** 덩이마다라는 말 — 그 말뿐인 이름("…, 430g each")은 덩이의 무게다 */
const EACH_WORD = /(?<![\p{L}\p{N}])(?:each|apiece|chacune?|pièce)(?![\p{L}\p{N}])/iu;
const EACH_WORDS = new RegExp(EACH_WORD.source, 'giu');
/** 덩이 무게 뒤에 이어 쓴 단계의 첫머리 — 구두점이나 이음말 */
const PIECE_STEP_TAIL = /^(?:[^\p{L}\p{N}]|(?:and|then|before|after|when|et|puis|avant|après)(?![\p{L}\p{N}]))/iu;
/**
 * 센 덩이에 붙인 무게를 적은 줄인가 — 그 무게 뒤에 (덩이마다라는 말 말고) 글이 없거나 단계가 이어진다 ("6 buns at 120g", "Shape 4
 * baguettes at 350g each", "Bread dough - 2 loaves, 900g each", "6 buns at 120g, proof 1 hour"). 무게 뒤에 이름이 따르거나("1 bun 50g butter", "per pizza 100g mozzarella") '한 덩이'
 * 앞에 이름이 있으면("버터 한 덩이 100g") 그 재료의 양이다
 */
function isPieceWeightLine(outer: string): boolean {
  const m = PIECE_WEIGHT_LINE.exec(outer);
  if (!m) return false;
  // 무게 뒤에 이름이 따르거나, '한 덩이' 앞에 이름이 있으면 그 재료의 양이다. 무게 뒤에 구두점이나 이음말로 이어 쓴 단계("…, seam
  // side up", "…, proof 1 hour", "… before baking")는 무게가 더 없으면 이름이 아니다
  const rest = outer.slice(m.index + m[0].length).replace(EACH_WORDS, ' ').trim();
  if (/\p{L}/u.test(rest) && !(PIECE_STEP_TAIL.test(rest) && !numberTokens(rest).some((t) => t.kind === 'mass'))) return false;
  return !(/^한/u.test(m[0]) && /\p{L}/u.test(outer.slice(0, m.index)));
}
/** 이름 없이 무게 × 개수만 적은 줄 — "120g x 14개", "4 x 250g" */
function isWeightTimes(outer: string): boolean {
  const m = WEIGHT_TIMES.exec(outer);
  return m !== null && !/\p{L}/u.test(ingredientName(outer.slice(0, m.index) + outer.slice(m.index + m[0].length)));
}
const PIECE_WEIGHT = new RegExp(String.raw`[0-9][ \t]*(?:${GRAM_UNITS})(?:으로|로|씩)?[ \t]*$`, 'iu');

/**
 * 재료가 아닌 줄 (헤더·합계 등).
 * 수분율/hydration/온도는 무게 단위가 붙은 양이 함께 있으면 재료 줄이므로 거르지 않는다
 * (단위 없는 수만 있는 온도 줄은 isMethodSentence가 거른다).
 */
function shouldSkip(line: string, listItem = false): boolean {
  const t = line.trim();
  if (t === '') return true;
  if (isLevainBreakdownRow(t)) return true;
  // 합계 표기는 괄호 밖·머리 기호("- ", "• ") 뒤에서 본다 — "물 700g (총 수분율 75%)"는 재료 줄.
  // 괄호 밖에 양이 없으면("재료 (총 960g)"·"(합계 960g)") 괄호 안까지 본다
  let outer = outsideParens(t);
  if (!/\p{L}/u.test(outer) || !hasAmount(numberTokens(outer))) outer = t.replace(/[()]/gu, ' ');
  outer = outer.replace(/^[^\p{L}\p{N}]+/u, '');
  if (/(?<![가-힣A-Za-z0-9])총|총\s*(?:계|량|중량|무게)|합\s*계|^계(?![가-힣A-Za-z0-9])/u.test(outer)) {
    return true;
  }
  // 반죽을 나누는 줄 — 재료의 양 뒤에 붙은 말("물 350g, 3번에 분할해서 넣기", "버터 100g 깍둑썰기 후 4분할")은 그 재료의 메모다
  const dividing = matchesLevain(outer) ? null : DIVIDING_LINE.exec(outer);
  if (dividing && !notesIngredient(outer.slice(0, dividing.index), true)) return true;
  // 덩이의 무게를 적은 줄 — 아는 재료 이름이 없을 때만 ("6 buns at 120g", "Shape into balls of 250g each", "120g x 14개")
  if (
    PAREN_MASS.test(outer) &&
    ingredientKind(outer) === null &&
    (SHAPE_LEAD.test(outer) || isPieceWeightLine(outer) || isWeightTimes(outer) || (EACH_WORD.test(outer) && /^(?:each|apiece|chacune?|pièce)$/iu.test(ingredientName(outer))))
  ) {
    return true;
  }
  // 양 없는 줄의 베이커스 % 표기는 괄호 밖에 글이 있으면 괄호 밖에서 본다 — 제목의 괄호 메모("바게트 (베이커스 퍼센트)")는 표
  // 머리글이 아니다
  const unbracketed = outsideParens(t);
  const bakers = BAKERS_PERCENT.test(!hasAmount(numberTokens(t)) && /\p{L}/u.test(unbracketed) ? unbracketed : outer);
  if (contains(outer, ['total', '재 료']) || bakers || CARD_META.test(outer) || isNutrient(t)) return true;
  if (CONVERSION_NOTE.test(outer) || NEXT_TIME.test(outer)) return true;
  // 앞에서 만든 탕종·유다네·소커를 통째로 넣는다는 줄("탕종 전량(약 170g)", "All of the tangzhong") — 그 재료는 이미 읽었다
  if (PREP_WHOLE.test(outer) && PREP_COMPONENT.test(outer) && !matchesLevain(outer)) return true;
  // "수분율 75%" 같은 통계·표기 줄 — 통계 낱말 말고 다른 글자가 남으면("75% Hydration Sourdough") 제목일 수 있다.
  // 온도 줄("반죽 온도 24℃")은 글자가 남아도 통계 줄이다. 밀가루 대비 %를 적은 르방 줄("르방 20% (수분율 100%)")은 재료 줄이다
  if (
    !hasAmount(numberTokens(t)) &&
    flourPercent(t) === null &&
    (contains(t, ['온도']) ||
      (contains(t, ['수분율', 'hydration', 'hydratation', 'pff']) &&
        t.replace(
          /수분율|hydration|hydratation|levain|르방|르뱅|리퀴드|liquide|뒤흐|dur|스타터|starter|발효종|사전반죽|풀리시|풀리쉬|폴리쉬|폴리시|poolish|biga|비가|pff|반죽|dough|재료|ingredients?|[^\p{L}]/giu,
          '',
        ) === ''))
  ) {
    return true;
  }
  // "물 340g에 르방을 풀어주세요" 같은 서술문 — 합계 판정처럼 괄호 밖에서 본다.
  // "물 350g (나눠 넣습니다)"의 괄호 속 메모는 재료 줄을 지우지 않는다. 문장으로 쓴 배합 조각과 한 줄 목록의 끝 조각은 남긴다
  if (/(하세요|해주세요|주세요|해 주세요|니다)/u.test(outer) && !listItem && !isWrittenAmount(outer)) return true;
  // "양 (g)" / "g" 같은 표 헤더
  if (/^(재\s*료|양|무게|amount|quantity|ingr)[^0-9]*$/iu.test(t)) return true;
  // 분량 줄("Serves 8", "Makes 100 g levain")과 무게 단위가 없는 조리 문장("Shape into 2 boules", "오븐 250 예열")
  if ((YIELD_LEAD.test(outer) && !isYieldVerb(outer)) || NOTE_LEAD.test(outer)) return true;
  // "Pour 2 brioches", "Pour 10 naans" — 수 뒤가 무엇이든 단위 없이 센 것이면 분량이다 (아는 재료 이름은 아니다)
  if (POUR_COUNT.test(outer) && ingredientKind(outer) === null) return true;
  if (isMethodSentence(t)) return true;
  if (isAsideUse(outer)) return true;
  // 무게 단위 없는 서술문("…정리해볼게요", "…훨씬 좋다!")의 수는 양이 아니다 — 밀가루·물·소금·르방 줄과, 한 줄 목록의
  // 끝 조각(listItem — "…, 버터 30 넣고 반죽해요")은 남긴다
  return (
    !listItem &&
    !numberTokens(t).some((k) => k.kind === 'mass') &&
    coreKind(outer) === null &&
    isChatty(outer.replace(TRAILING_SYMBOLS, ''))
  );
}

/**
 * 머리글의 알맹이 — 괄호 속 메모·머리 기호·대괄호·끝의 쌍점과 꾸밈을 떼고 낱말 사이를 한 칸으로 맞춘 글
 * ("[모카 토핑]" → "모카 토핑", "✔️ 토핑 ~" → "토핑", "For boiling:" → "For boiling", "Filling / 필링" → "Filling 필링", "만 들 기" → "만들기")
 */
function headerCore(line: string): string {
  const outer = outsideParens(line);
  // 줄이 통째로 괄호거나("(만드는 법)") 괄호 밖이 묶음을 세는 글자 하나뿐이면("B (모카 토핑)") 괄호 속이 머리글이다
  const core = (/\p{L}/u.test(outer) && !/^[^\p{L}\p{N}]*[A-Za-z][^\p{L}\p{N}]*$/u.test(outer) ? outer : line.replace(/^[^\p{L}\p{N}]*[A-Za-z][ \t]*(?=\()/u, ''))
    .replace(/[^\p{L}\p{M}\p{N}'’&]+/gu, ' ')
    .trim();
  // 책 사진의 글자마다 띄어 쓴 머리글("만 들 기", "토 핑")은 붙여서 본다
  return /^[가-힣](?: [가-힣])+$/u.test(core) ? core.replace(/ /gu, '') : core;
}

/**
 * 머리글 꼴 (headerCore에 맞춰 본다) — 섹션 머리글은 그 낱말로 끝나는 짧은 줄이다: 낱말뿐("Toppings", "토핑", "Notes:"), 꾸미는 말
 * 뒤("Crumb topping", "모카 토핑", "Baker's notes"), "For the …"·"Pour la …" 뒤("For the topping", "Pour la dorure"),
 * "재료"·"용"·"만들기" 앞("토핑 재료", "토핑용", "시럽 만들기") — 또는 이름씨(leading)로 시작해 전치사구가 따르는 줄("Glaze for
 * the top", "Glaçage au chocolat", "Notes on timing", "Nutrition per serving"). 낱말 뒤에 다른 말이 이어지거나("Boiled Bagels", "시럽 식빵", "덧가루 약간",
 * "Sirop d'érable", "Boil for a minute", "Note: use when doubled") 앞에 전치사가 끼면("Olive oil for topping",
 * "Rolls with icing", "Brioche à la dorure") 제목·재료 줄·조리 문장·한 줄 메모다
 */
function headerShape(words: string, leading: string): RegExp {
  return new RegExp(
    String.raw`^(?:(?:(?:for|pour|to) (?:(?:the|la|le|les) )?)?(?:(?!(?:for|pour|with|avec|à|au|aux|in) )[\p{L}\p{M}\p{N}'’&]+ ){0,4}(?:${words})(?: ?(?:용 ?)?(?:재료|만들기)|용)?|(?:${leading}) (?:for|on|about|per|pour|sur|à|au|aux) [^ ]+(?: [^ ]+){0,4})$`,
    'iu',
  );
}

/**
 * 반죽 밖의 구성요소를 가리키는 머리글 — "데치는 물", "Water bath", "Egg wash", "Toppings", "필링", "Frosting", "To finish",
 * "For the cross", "속재료", "호떡 소" (그 아래 재료는 배합이 아니라 노트로 옮긴다. 반죽에 섞는 충전물·Add-ins·Garniture는 기타
 * 재료로 읽는다). 한글 낱말은 앞말에 붙여 쓰기도 한다("모카토핑", "메이플시럽") — '소'는 홀로 쓴 것만
 */
const ASIDE_SHAPE = headerShape(
  String.raw`(?:water|lye|soda|alkaline) (?:bath|solution)|(?:boil|poach)(?:ing)?(?: (?:water|liquid|bath))?|kettl(?:e|ing)|egg ?wash|glazes?|frostings?|icings?|toppings?|fillings?|cross(?:es)?(?: paste)?|syrups?|dusting|coating|finish(?:ing)?|streusel|crumble|craquelin|custard|pastry cream|cookie dough|(?:piping|tiger) paste|sauce|garnish|decoration|brine|salamoia|saumure|dorure|glaçage|pochage|sirop|finition|dessus|crème (?:pâtissière|d'amande)|fourrage|nappage|décor|[가-힣]*(?:토핑|필링|글레이즈|프로스팅|아이싱|시럽|계란물|달걀물)|데치기|데치는 ?물|데칠 ?물|케틀링(?: ?물)?|덧가루|마무리|속 ?재료|소|소보로|소다 ?물|속 ?버터|쿠키 ?반죽|커스터드(?: ?크림)?|크럼블|스트로이젤|소스|장식|소금 ?물`,
  String.raw`glazes?|frostings?|icings?|toppings?|fillings?|dorure|glaçage`,
);
/** 소금물 — 위에 붓는 것(포카치아)일 수도, 반죽의 소금을 남겨 둔 물에 녹인 것일 수도 있다. 반죽에 소금이 따로 있을 때만 반죽 밖이다 */
const BRINE = /(?<![\p{L}\p{N}])(?:brine|salamoia|saumure)(?![\p{L}\p{N}])|소금[ \t]?물/iu;
/** 그 자체가 재료 하나인 반죽 밖 낱말 — 재료 목록 한가운데에 홀로 적혀 있으면 섹션 머리글이 아니라 그 줄만의 메모다 ("… / egg wash / 250g milk") */
const ASIDE_ITEM = /^(?:[\p{L}\p{M}'’]+ )?(?:egg ?wash|syrups?|sirop|dorure|boiling water)$|^[가-힣]*(?:시럽|계란물|달걀물)$|^덧가루$/iu;
/**
 * 반죽에 넣지 않는다고 밝힌 재료 줄 — "rice flour for dusting", "덧가루용 쌀가루 30g", "충전용 가염버터 8g", "sesame seeds, to coat",
 * "Sesame seeds, to sprinkle with 20g", "속버터 80g" ("to top up"은 양을 채운다는 말이다)
 */
const ASIDE_USE =
  /(?<![\p{L}\p{N}])(?:for[ \t]+(?:dusting|sprinkling|greasing|brushing|topping|boiling|coating|rolling|finishing|serving|garnish(?:ing)?|steam(?:ing)?|the[ \t]+(?:\p{L}+[ \t]+)?(?:pan|tin|bowl|banneton|bath|top|tray))|to[ \t]+(?:coat|finish|serve|garnish|sprinkle|dust|decorate|top(?![ \t]+up)))(?![\p{L}\p{N}])|덧가루|토핑용|장식용|충전용|스팀용|분무용|데치기용|속[ \t]?버터|pour[ \t]+(?:le[ \t]+)?(?:pochage|fleurage)|pour[ \t]+l[ae][ \t]+(?:finition|dessus|buée|vapeur)|fleurage/iu;
/** 반죽 밖에 쓴다고 밝힌 줄인가 — 앞에 plus·extra·여분이 있으면 반죽의 양에 덧붙인 말이다 ("500g flour + a little for dusting") */
function isAsideUse(line: string): boolean {
  const use = ASIDE_USE.exec(line);
  return use !== null && !/(?<![\p{L}\p{N}])(?:plus|extra|more)(?![\p{L}\p{N}])|\+|여분|추가/iu.test(line.slice(0, use.index));
}
/**
 * 반죽 위에 얹거나 곁들이라는 단계 — "Top with 30g of oats and 20g of seeds before baking.", "I also dust the banneton with 20g
 * rice flour", "Serve with 50g butter", "Topped with 30g oats", "Before baking, dust the loaf with 20g rice flour", "The loaves are
 * topped with 40g oats". with 바로 뒤가 그 줄의 첫 양일 때만이다 (첫 양보다 앞의 글에 맞춰 본다) — 제목·재료 이름에 붙은 꾸밈("Focaccia
 * topped with rosemary: …", "Raisins, dusted with flour, 100g")이나 다른 문장이 이어진 줄("Brush a large bowl with oil. Combine
 * 500g …")은 아니다. "Top up with 20g water"는 양을 채운다는 말이다
 */
const ASIDE_VERB =
  /(?<![\p{L}\p{N}-])(?:top|dust|sprinkle|serve|brush|garnish|coat|decorate)(?:s|ed|ped|ing)?(?![ \t]+up(?![\p{L}\p{N}]))(?:[ \t]+[\p{L}'’]+){0,3}?[ \t]+with[ \t]+(?:(?:about|around|approx\.?|roughly|an?|another|some)[ \t]+){0,2}$/iu;
/** 쓰임만 적은 줄도 머리글이다 — "For dusting", "For the pan:", "Pour le fleurage" */
const ASIDE_USE_LEAD = /^(?:for|pour|to)(?![\p{L}\p{N}])/iu;

/** 반죽 밖 구성요소의 머리글 꼴인가 */
function isAsideHeader(line: string): boolean {
  const core = headerCore(line);
  if (matchesLevain(core)) return false;
  // 재료 이름 뒤에 쓰임을 덧붙인 줄("Flaky salt, to finish", "Olive oil to finish", "Sesame seeds to garnish")은 그 줄만의 메모다 —
  // 쓰임 앞의 글이 그대로 반죽 밖 머리글이면("Syrup for brushing") 머리글이다
  const outer = outsideParens(line);
  const use = ASIDE_USE.exec(outer);
  if (use && /\p{L}/u.test(outer.slice(0, use.index)) && !ASIDE_SHAPE.test(headerCore(outer.slice(0, use.index)))) return false;
  return ASIDE_SHAPE.test(core) || (ASIDE_USE_LEAD.test(core) && ASIDE_USE.exec(core)?.index === 0);
}

/** 반죽에 넣는 구성요소의 머리글 — 준비 단계(탕종·Soaker …)와 부재료 ("Add-ins", "Inclusions", "충전물", "Garniture") */
function isComponentHeader(line: string): boolean {
  const core = headerCore(line);
  return (PREP_COMPONENT.test(core) && (core.match(/[\p{L}\p{N}]+/gu) ?? []).length <= 3) || /^(?:add ?ins?|inclusions?|mix ?ins?|충전물|부재료|garnitures?)$/iu.test(core);
}

/** 절을 가르는 자리 — 쉼표·쌍반점·&, and·et */
const CLAUSE_SEPARATOR = /[,;&]|(?<![\p{L}\p{N}])(?:and|et)(?![\p{L}\p{N}])/giu;

/**
 * 양은 앞 절에만 있고 마지막 절이 덧붙인 말이면 앞 절만 남긴다 —
 * - 반죽 밖 쓰임이 따로 무엇을 가리키는 절("약간", "a bit", "some"): "강력분 500g, 덧가루 약간", "500g bread flour, and a bit for
 *   dusting", "Olive oil 20g and a little for the pan". for·pour·to로 시작하는 절("30g sesame seeds, for topping")은 줄 전체의
 *   쓰임이라 그대로 둔다
 * - 조건·다음번 메모로 시작하는 절(줄 머리의 REMARK_LEAD와 같은 말): "Honey 20, if you like it sweeter!", "Eau 350 g, si la farine
 *   est forte"
 */
function dropRemarkClause(line: string): string {
  const cut = lastClause(line, CLAUSE_SEPARATOR);
  if (!cut) return line;
  const [head, tail] = cut;
  if (hasAmount(numberTokens(tail)) || !hasAmount(numberTokens(head))) return line;
  if (REMARK_LEAD.test(stripLeadingSymbols(tail))) return head;
  if (!ASIDE_USE.test(line) || !ASIDE_USE.test(outsideParens(tail)) || ASIDE_USE_LEAD.test(tail.trim())) return line;
  return ASIDE_USE.test(outsideParens(head)) ? line : head;
}

/** 줄의 마지막 절(separator로 가른다)과 그 앞의 글 — 마지막 절 앞의 빈 절("…, and some …"의 쉼표와 and 사이)까지 뗀다. 절이 하나면 null */
function lastClause(line: string, separator: RegExp): [head: string, tail: string] | null {
  const separators: string[] = [];
  const clauses = splitOutside(line, separator, separators);
  if (clauses.length < 2) return null;
  let keep = clauses.length - 1;
  while (keep > 1 && clauses[keep - 1].trim() === '') keep--;
  let end = 0;
  for (let i = 0; i < keep; i++) end += clauses[i].length + (i > 0 ? separators[i - 1].length : 0);
  return [line.slice(0, end), clauses[clauses.length - 1]];
}

/** 덧붙인 말을 가르는 자리 — 절을 가르는 자리와 '+', with·avec·plus */
const ADDED_SEPARATOR = /[,;&+]|(?<![\p{L}\p{N}])(?:and|et|with|avec|plus)(?![\p{L}\p{N}])/giu;

/**
 * 양이 적힌 재료 뒤에 덧붙인, 앞에서 만든 르방을 가리키는 말은 뗀다 — "40g salt + all the poolish", "소금 10g + 르방 전량",
 * "10g salt and all of the levain" (그 줄의 양은 앞 재료의 것이다). 가리키는 말에 양이 있으면 르방 줄이다 ("… + all of the levain 250g")
 */
function dropLevainReference(line: string): string {
  if (!WHOLE_OF.test(line)) return line;
  const cut = lastClause(line, ADDED_SEPARATOR);
  if (!cut) return line;
  const [head, tail] = cut;
  return isLevainReference(tail) && !hasAmount(numberTokens(tail)) && hasAmount(numberTokens(head)) ? head : line;
}

/** 책 배합표의 총배합 머리글 — 최종 반죽 표가 따로 있으면 그쪽만 읽는다 */
const OVERALL_HEADER = /overall|total[ \t]+(?:formula|dough)|formule[ \t]+totale|전체[ \t]*배합|총[ \t]*배합/iu;

/** 베이커스 퍼센트 표기 줄 — "Baker's %", "베이커스 퍼센트" ("baker's flour"는 밀가루다) */
const BAKERS_PERCENT = /bakers?['’]?s?[ \t]*(?:%|percent|math)|베이커스?[ \t]*(?:%|퍼센트)/iu;
/**
 * 레시피 카드의 곁다리 줄 — "4.8 from 212 reviews", "Calories: 152kcal", "★★★★★ 4.8 (리뷰 127개)", "조회수 1,234", "12 comments".
 * 열량·조회 낱말은 수 옆에 있을 때만이다 ("50g zero-calorie sweetener"·"제로 칼로리 감미료 30g"는 재료다)
 */
const CARD_META =
  /(?<![\p{L}\p{N}])(?:reviews?|ratings?|votes?|kcal|리뷰|평점|별점)(?![\p{L}\p{N}])|[0-9][ \t]*kcal|(?<![\p{L}\p{N}-])(?:calories?|칼로리|열량|조회수?|댓글|좋아요|스크랩)[ \t]*[:：]?[ \t]*[0-9]|[0-9][ \t]*(?:calories?|칼로리|comments?|views?|likes?)(?![\p{L}\p{N}])|(?<![\p{L}\p{N}])saved[ \t]+[0-9]/iu;
/** 도구 목록의 머리 — 도구 낱말(앞에 두 낱말까지)과 쌍점: "Matériel :", "Mon matériel :", "Equipment:", "사용한 도구:" */
const EQUIPMENT_LEAD =
  /^[^\p{L}\p{N}]*(?:[\p{L}'’]+[ \t]+){0,2}(?:mat[ée]riel|ustensiles?|[ée]quipements?|equipment|gear|tools|도구)[ \t]*[:：]/iu;
/** 영양 성분의 이름 — 그 낱말뿐인 이름("Fat 1g", "탄수화물 48g", "240mg sodium")은 재료가 아니다 ("protein powder 20g"는 재료다) */
const NUTRIENT_NAME =
  /^(?:(?:total|of[ \t]+which|dont)[ \t]+)?(?:fat|saturate[ds]?(?:[ \t]+fat)?|trans[ \t]+fat|carb(?:ohydrate)?s?|sugars|(?:dietary[ \t]+)?fib(?:re|er)|protein|sodium|cholesterol|energy|énergie|glucides|lipides|protéines|fibres(?:[ \t]+alimentaires)?|sucres|acides[ \t]+gras[ \t]+saturés|탄수화물|단백질|지방|포화지방|트랜스지방|나트륨|당류|콜레스테롤|식이섬유|에너지|식염)$/iu;
function isNutrient(piece: string): boolean {
  return NUTRIENT_NAME.test(ingredientName(outsideParens(piece)));
}
/**
 * 영양 정보·평점 줄인가 — 열량·평점 낱말이 있거나 영양 성분 조각이 둘 이상이면 줄 전체가 재료가 아니다
 * ("Per slice: 118kcal, fat 0.7g, …, salt 0.5g"의 소금도)
 */
function isCardLine(line: string, pieces: string[]): boolean {
  if (CARD_META.test(line) || pieces.filter(isNutrient).length >= 2) return true;
  // 세로줄·쉼표로 가른 칸이 수 없는 낱말(시간을 걷은 "Prep", "Cook")이거나 분량뿐인 줄 — "Prep 20 min | Cook 45 min | Serves 12"
  if (!/[|·,]/u.test(line)) return false;
  const fields = line.split(/[|·,]/u);
  const served = (f: string): boolean => YIELD_LEAD.test(stripLeadingSymbols(f));
  return fields.some((f) => /[0-9]/u.test(f) && served(f)) && fields.every((f) => served(f) || numberTokens(f).length === 0);
}
/**
 * 계량 환산 메모 — "계량컵 1컵 = 240ml", "1 cup = 240 ml", "1큰술 = 15ml" (컵·스푼과 양뿐일 때만. 낱개나 재료 이름이 끼면 그 재료의
 * 양이다: "2 eggs = 100g", "1 stick butter = 113g", "2 tsp = 10g salt")
 */
const CONVERSION_NOTE = new RegExp(
  String.raw`^(?:계량[가-힣]*[ \t]*)?[0-9]+(?:[./][0-9]+)?[ \t]*(?:cups?|컵|tsp|tbsp|tbs|ts|t|teaspoons?|tablespoons?|큰술|작은술|티스푼|스푼|숟가락|숟갈)[ \t]*=[ \t]*[0-9]+(?:[.,][0-9]+)?${BLANKS}(?:ml|cc|g|그램)?[^\p{L}\p{N}]*$`,
  'iu',
);
/** 다음에 해 볼 것을 적은 줄 — "다음엔 물 390g으로", "Next time: 380g water" */
const NEXT_TIME_WORDS = String.raw`(?:다음[ \t]?(?:엔|에는|번엔|번에는|번에|부터는?)|next[ \t]+(?:time|bake)|la[ \t]+prochaine[ \t]+fois)(?![\p{L}\p{N}])`;
/**
 * 배합이 아닌 메모로 시작하는 줄 — 다음에 해 볼 것, 지난번에 한 것, 조건을 단 변형 ("Next bake: try 12g salt and 110g starter",
 * "Last time I used 400g water", "If using whole wheat, increase water by 25g", "Si vous utilisez de la T80, ajoutez 25 g d'eau").
 * 그 줄의 양은 쉼표로 나뉜 조각까지 모두 재료가 아니다
 */
const REMARK_LEAD = new RegExp(
  String.raw`^(?:${NEXT_TIME_WORDS}|(?:(?:지난|저)번(?:엔|에는|에)?|last[ \t]+time|la[ \t]+dernière[ \t]+fois|if|when|si|quand)(?![\p{L}\p{N}]))`,
  'iu',
);
const NEXT_TIME = new RegExp(`^${NEXT_TIME_WORDS}`, 'iu');
/** 문장 뒤에 이어 쓴 다음번 계획 — "…크럼 약간 촘촘. 다음엔 물 390g으로." (그 문장 끝까지) */
const NEXT_TIME_AFTER = new RegExp(String.raw`(?<=[.!?][ \t]{1,3})${NEXT_TIME_WORDS}(?:[^.!?]|\.(?=[0-9]))*`, 'giu');
/**
 * 준비해 둔 것을 통째로 가리키는 말 — "All of the tangzhong", "탕종 전량(약 170g)", "Poolish (see above)", "르방 (위에서 만든 것
 * 전부)". 밀가루 이름의 all("all-purpose", "all rye")은 아니다
 */
const WHOLE_WORDS = String.raw`(?<![\p{L}\p{N}])(?:all(?![\p{L}\p{N}-]|[ \t]+(?:purpose|rye|wheat|white|spelt))|above(?![\p{L}\p{N}]))|전량|전부|모두|위의|위에서`;
const PREP_WHOLE = new RegExp(WHOLE_WORDS, 'iu');
/**
 * 준비해 둔 르방을 통째로 가리키는 말 — 위의 말과 "the whole levain", "the entire levain", "toute la poolish".
 * 재료를 꾸미는 whole은 아니다 ("Whole wheat levain", "Sponge (whole milk)")
 */
const WHOLE_OF = new RegExp(
  String.raw`${WHOLE_WORDS}|(?<![\p{L}\p{N}])(?:the[ \t]+whole(?![ \t-]*(?:wheat|grain|meal|rye|spelt))|whole[ \t]+(?:of|thing|amount|batch|lot)|entire|toute?[ \t]+l[ae']|tous[ \t]+les)(?![\p{L}\p{N}])`,
  'iu',
);

const NAME_TRIM = ' \t\u00A0\u202F\u2009:·.-—|';

/** 이름에서 걷어낼 수와 단위 — 단위에 붙은 조사까지 ("밀가루 500g에" → "밀가루") */
const NAME_AMOUNT = new RegExp(
  String.raw`(?<![A-Za-z0-9])(?:[0-9]+[ \t]+)?[0-9]+(?:\/[0-9]+|(?:[ \u00A0\u202F\u2009][0-9]{3})*(?:[.,][0-9]+)?)[ \t\u00A0\u202F\u2009]*(?:%|(?:${PCT_WORDS}|${MASS_UNITS}|${MEASURE_UNITS})(?![\p{L}\p{M}\p{N}_])|(?:${MASS_UNITS})(?:에|을|를|과|와|으로|로|이랑|랑|하고|은|는|이|가|도)(?![가-힣]))?`,
  'giu',
);

/** 낱개로 센 달걀 — 1: 달걀 낱말 */
const EGG_COUNT = /(?<![A-Za-z0-9])[0-9]+[ \t]+((?:(?:whole[ \t]+)?eggs?|[œo]e?ufs?|jaunes?|yolks?)(?![\p{L}\p{M}\p{N}_]))/giu;

/** 숫자·단위를 걷어낸 재료 이름 */
function ingredientName(line: string): string {
  // 낱개를 세는 달걀 낱말은 단위이면서 이름이다 — 괄호 밖에서는 수만 걷는다 ("1 egg (50g)" → "egg")
  const counted: string[] = [];
  const around = line.search(EGG_COUNT) < 0 ? [line] : splitOutside(line, EGG_COUNT, counted);
  let s = around.map((x, i) => (i > 0 ? counted[i - 1].replace(EGG_COUNT, '$1') : '') + x.replace(NAME_AMOUNT, '')).join('');
  // 빈 괄호와, 이어 쓴 양("Flour 400g + 100g")이 남긴 끝의 '+'
  s = s.replace(/\([ \t]*\)/gu, '').replace(/(?<![ \t])[ \t]*\+[ \t]*$/u, '');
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
  // 걷을 글자의 집합은 한 번만 만든다 (이름을 뽑을 때마다 부른다)
  let set = trimSets.get(chars);
  if (!set) trimSets.set(chars, (set = new Set(chars)));
  let start = 0;
  let end = s.length;
  while (start < end && set.has(s[start])) start++;
  while (end > start && set.has(s[end - 1])) end--;
  return s.slice(start, end);
}

const trimSets = new Map<string, Set<string>>();

/**
 * 유니코드 17이 그림 글자(Extended_Pictographic)에서 뺀 기호 689자(★ ♪ ☐ 같은 글꼴 기호·마작패·트럼프 …) — iOS 17·18과 옛 브라우저의
 * 유니코드 자료는 아직 그림 글자로 본다. 기기마다 이름이 달라지지 않게 늘 그림 글자가 아닌 것으로 본다 (iOS
 * unicode17NonPictographs와 같은 범위)
 */
const UNICODE17_NON_PICTOGRAPHS =
  String.raw`\u{2388}\u{2605}\u{2607}-\u{260D}\u{260F}-\u{2610}\u{2612}\u{2616}-\u{2617}\u{2619}-\u{261C}\u{261E}-\u{261F}` +
  String.raw`\u{2621}\u{2624}-\u{2625}\u{2627}-\u{2629}\u{262B}-\u{262D}\u{2630}-\u{2637}\u{263B}-\u{263F}\u{2641}` +
  String.raw`\u{2643}-\u{2647}\u{2654}-\u{265E}\u{2661}-\u{2662}\u{2664}\u{2667}\u{2669}-\u{267A}\u{267C}-\u{267D}` +
  String.raw`\u{2680}-\u{2685}\u{2690}-\u{2691}\u{2698}\u{269A}\u{269D}-\u{269F}\u{26A2}-\u{26A6}\u{26A8}-\u{26A9}` +
  String.raw`\u{26AC}-\u{26AF}\u{26B2}-\u{26BC}\u{26BF}-\u{26C3}\u{26C6}-\u{26C7}\u{26C9}-\u{26CD}\u{26D0}\u{26D2}` +
  String.raw`\u{26D5}-\u{26E8}\u{26EB}-\u{26EF}\u{26F6}\u{26FB}-\u{26FC}\u{26FE}-\u{2701}\u{2703}-\u{2704}\u{270E}` +
  String.raw`\u{2710}-\u{2711}\u{2765}-\u{2767}\u{1F000}-\u{1F003}\u{1F005}-\u{1F02B}\u{1F030}-\u{1F093}\u{1F0A0}-\u{1F0AE}` +
  String.raw`\u{1F0B1}-\u{1F0BF}\u{1F0C1}-\u{1F0CE}\u{1F0D1}-\u{1F0F5}\u{1F10D}-\u{1F10F}\u{1F12F}\u{1F16C}-\u{1F16F}` +
  String.raw`\u{1F1AD}\u{1F260}-\u{1F265}\u{1F322}-\u{1F323}\u{1F394}-\u{1F395}\u{1F398}\u{1F39C}-\u{1F39D}` +
  String.raw`\u{1F3F1}-\u{1F3F2}\u{1F3F6}\u{1F4FE}\u{1F546}-\u{1F548}\u{1F54F}\u{1F568}-\u{1F56E}\u{1F571}-\u{1F572}` +
  String.raw`\u{1F57B}-\u{1F586}\u{1F588}-\u{1F589}\u{1F58E}-\u{1F58F}\u{1F591}-\u{1F594}\u{1F597}-\u{1F5A3}` +
  String.raw`\u{1F5A6}-\u{1F5A7}\u{1F5A9}-\u{1F5B0}\u{1F5B3}-\u{1F5BB}\u{1F5BD}-\u{1F5C1}\u{1F5C5}-\u{1F5D0}` +
  String.raw`\u{1F5D4}-\u{1F5DB}\u{1F5DF}-\u{1F5E0}\u{1F5E2}\u{1F5E4}-\u{1F5E7}\u{1F5E9}-\u{1F5EE}\u{1F5F0}-\u{1F5F2}` +
  String.raw`\u{1F5F4}-\u{1F5F9}\u{1F6C6}-\u{1F6CA}\u{1F6D3}-\u{1F6D4}\u{1F6E6}-\u{1F6E8}\u{1F6EA}\u{1F6F1}-\u{1F6F2}` +
  String.raw`\u{1F774}-\u{1F77F}\u{1F7D5}-\u{1F7D9}\u{1F8B0}-\u{1F8BB}\u{1F8C0}-\u{1F8C1}\u{1F8D0}-\u{1F8D8}` +
  String.raw`\u{1FA00}-\u{1FA57}\u{1FA60}-\u{1FA6D}`;

/**
 * 이름 끝의 그림 글자 — 이모지(그림 글자·국기·피부색·태그 글자)와 이체 선택자·잇기(ZWJ)·키캡 테두리. 상표 기호 ©·®·™는 이름의
 * 일부다 ("KAMUT®"). 유니코드 17이 그림 글자에서 뺀 기호도 이름의 일부다 ("식빵 ★")
 */
const NAME_PICTOGRAPH = new RegExp(
  String.raw`^(?![\u00A9\u00AE\u2122${UNICODE17_NON_PICTOGRAPHS}])` +
    String.raw`[\p{Extended_Pictographic}\u{1F1E6}-\u{1F1FF}\u{1F3FB}-\u{1F3FF}\u{E0020}-\u{E007F}\u{FE0E}\u{FE0F}\u{200D}\u{20E3}]$`,
  'u',
);
/** 공백 — 탭과 띄어쓰기 글자 모두(U+3000·NBSP …) */
const NAME_SPACE = /^[\p{Zs}\t]$/u;
const NAME_SPACES = /[\p{Zs}\t]+/gu;

/**
 * 돌려줄 이름 — 끝의 그림 글자·공백(과 chars의 글자)을 걷고 앞의 공백을 걷은 뒤, 겹친 공백은 한 칸으로 줄인다 ("올리브유  ❤️" →
 * "올리브유", "강력분　" → "강력분"). 이름의 일부인 ')'·'%'·숫자는 남긴다. 판정에는 쓰지 않는다 — 내보내는 이름만 고친다.
 * 재료 이름(line — 그 재료 줄)의 그림 글자는 남는 이름이 아는 재료면 모두("500g bread flour 🌾", "강력분 🌾 500g"), 아니면 줄 끝에서 양 뒤에
 * 붙인 꾸밈만큼만 걷는다 — 이름 자리의 그림 글자가 이름일 수 있다("무염 🧈 30g"). 제목은 모두 걷는다
 */
function finishName(name: string, chars: string, line?: string): string {
  const cps = [...name];
  let end = cps.length;
  let pictures = line === undefined ? Infinity : undefined;
  while (end > 0) {
    const c = cps[end - 1];
    if (NAME_SPACE.test(c) || chars.includes(c)) end--;
    else if (NAME_PICTOGRAPH.test(c) && (pictures ??= pictureBudget(cps, end, chars, line!)) > 0) {
      pictures--;
      end--;
    } else break;
  }
  let start = 0;
  while (start < end && NAME_SPACE.test(cps[start])) start++;
  return cps.slice(start, end).join('').replace(NAME_SPACES, ' ');
}

/** 재료 이름 끝에서 걷을 그림 글자의 수 — 끝의 그림 글자·공백을 뗀 이름이 아는 재료면 모두, 아니면 줄 끝의 꾸밈만큼 */
function pictureBudget(cps: string[], end: number, chars: string, line: string): number {
  let k = end;
  while (k > 0 && (NAME_SPACE.test(cps[k - 1]) || chars.includes(cps[k - 1]) || NAME_PICTOGRAPH.test(cps[k - 1]))) k--;
  return ingredientKind(cps.slice(0, k).join('')) !== null ? Infinity : amountDecoration(line);
}

/**
 * 줄 끝에서 양 뒤에 붙인 꾸밈 그림 글자의 수 — "올리브유 20g ❤️"는 2(❤ + 이체 선택자), "올리브유 3% 🫒"는 1. 이름 자리의 그림
 * 글자("무염 🧈 30g", 양이 앞선 "500g Raisins 🇫🇷")는 이름의 일부라 세지 않는다
 */
function amountDecoration(line: string): number {
  const cps = [...line];
  let end = cps.length;
  let pictures = 0;
  while (end > 0 && (NAME_SPACE.test(cps[end - 1]) || NAME_PICTOGRAPH.test(cps[end - 1]))) {
    if (!NAME_SPACE.test(cps[end - 1])) pictures++;
    end--;
  }
  if (pictures === 0) return 0;
  const shape = amountShape(cps.slice(0, end).join(''));
  return shape.before && !shape.after ? pictures : 0;
}

/** 제목 끝에서 걷는 꾸밈 기호 (TITLE_TRAILING의 글자) */
const TITLE_TRIM = ' \t*=~_#:|·•,–—-';

/**
 * 돌려줄 레시피 이름 — 재료 이름과 같이 끝의 그림 글자를 걷는다 ("Country loaf 🍞" → "Country loaf"). 걷고 한 자소만 남으면("빵 🍞")
 * 걷지 않는다
 */
function finishTitle(title: string): string {
  const t = finishName(trimTitleEnd(finishName(title, TITLE_TRIM)), TITLE_TRIM);
  return graphemeCount(t) < 2 ? title : t;
}

const LIST_MARKER = /^[A-Za-z0-9]{1,3}(?:\.(?![0-9])|\))[ \t]*/u;
/** 대화 내보내기의 줄 머리 — "[이름] [오후 3:12] " */
const CHAT_LEAD = /^\[[^\][]{1,20}\][ \t]*\[(?:(?:오전|오후|[AaPp][Mm])[ \t]*)?[0-9]{1,2}:[0-5][0-9](?:[ \t]*[AaPp][Mm])?\][ \t]*/u;
/** 번호를 붙인 줄 — "1) …", "2. …" */
const NUMBERED_STEP = /^[ \t]*[0-9]{1,2}(?:\.(?![0-9])|\))/u;
/**
 * 줄 머리의 단계·날·묶음 표시 — "Step 2", "Day 1", "Part 1: Dough", "Stage 2 levain", "2단계", "1일차", 굽는 날을 기준으로 센 날("D-1", "D-day", "D+1", "J-1", 시각 앞의
 * "J")과 지난 시간("T+5:00"). 밀가루 등급 "T-65"와, 빵을 세는 낱말이 따르는 수("Batch 12 loaves")는 아니다
 */
const STEP_LEAD = new RegExp(
  String.raw`^(?:(?:step|étape|etape|day|jour|part|partie|phase|stage|batch)[ \t]*[0-9]{1,2}(?![0-9%]|[.,:][0-9]|[ \t]?(?:kg|g|ml)(?![\p{L}\p{N}])|[ \t]+${BREAD_SIZE_WORDS}(?:${BREAD_NOUNS})(?![\p{L}\p{N}]))|[0-9]{1,2}[ \t]*(?:단계|일[ \t]?차|일째)|[DJ][ \t]?[-+][ \t]?(?:[0-9]{1,2}|day)(?![\p{L}\p{N}])|D[ \t]?day(?![\p{L}\p{N}])|J(?=[ \t]+[0-9])|T[ \t]?\+[ \t]?[0-9]{1,2}(?::[0-5][0-9])?(?![\p{L}\p{N}:]))[ \t]*[:.)–—-]?[ \t]*`,
  'iu',
);
/** 단계·날 번호로 시작하는 줄인가 ("2단계: 반죽 만들기", "Step 2 – Dough", "Day 1 – evening: build the levain", "D-1 22:00 르방: …") */
function hasStepLead(line: string): boolean {
  return STEP_LEAD.test(line.trim().replace(LIST_MARKER, ''));
}

/**
 * 제목 후보에서 "G." "1)" 같은 머리 기호와 앱 배합표 제목 줄의 꾸밈("〔캉파뉴〕 fiche technique") 제거.
 * 마침표 바로 뒤에 숫자가 오면 머리 기호가 아니라 소수다 — "7.5g salt"의 "7."을 떼면 소금 5g이 된다
 */
function cleanTitle(line: string): string {
  return line
    .trim()
    // 대화 내보내기의 머리("[엄마] [오후 3:12] 강력분 500g에 …")는 줄의 글이 아니다
    .replace(CHAT_LEAD, '')
    .replace(LIST_MARKER, '')
    // 단계 표기("Step 2: add water", "Étape 1 —", "2단계.")의 번호는 양이 아니다
    .replace(STEP_LEAD, '')
    .replace(/[〔〕【】「」]/gu, '')
    // "Baguette — fiche technique", "Fiche technique : Pain au levain" (구분 기호까지 뗀다)
    .replace(/(?<![ \t])[ \t]*(?:[—–:-][ \t]*)?fiche[ \t]+technique[ \t]*$/iu, '')
    .replace(/^fiche[ \t]+technique[ \t]*[—–:-][ \t]*(?=\S)/iu, '')
    .trim();
}

/** 줄 끝의 꾸밈(글자·숫자가 아닌 것들) 가운데 marks의 글자가 있는가 — 뒤에서부터 한 번만 훑는다 ("…la veille. 🙂"의 마침표) */
function endsWithMark(line: string, marks: string): boolean {
  const chars = [...line];
  for (let i = chars.length - 1; i >= 0; i--) {
    if (marks.includes(chars[i])) return true;
    if (/[\p{L}\p{N}]/u.test(chars[i])) return false;
  }
  return false;
}

/** 줄 끝의 이모지·문장부호 (!·?는 남긴다) — 앞보기는 기호가 길게 이어진 줄에서 처음 한 번만 훑게 한다 */
const TRAILING_SYMBOLS = /(?<![^\p{L}\p{N}!?])[^\p{L}\p{N}!?]+$/u;

/**
 * 제목 끝의 꾸밈 기호 — 닫는 괄호·%·!·?는 이름의 일부다. 끝의 이모지는 판정하는 동안 남겨 두고 돌려줄 이름에서만 걷는다(finishTitle)
 * (앞보기는 기호가 길게 이어진 줄에서 그 첫머리만 보게 한다)
 */
const TITLE_TRAILING = /(?<![ \t*=~_#:|·•,–—-])[ \t*=~_#:|·•,–—-]+$/u;
/** 짝이 맞지 않을 때만 걷는 닫는 기호와 그 짝 */
const TITLE_CLOSERS: Record<string, string> = {
  ']': '[', '>': '<', '》': '《', '≫': '≪', '»': '«', '"': '"', '”': '“', "'": "'", '’': '‘',
};

/**
 * 제목 끝의 꾸밈을 걷는다 — "[주말 캉파뉴]"(머리 기호는 이미 걷혔다) → "주말 캉파뉴", "**Recipe**" → "Recipe",
 * "my usual loaf:" → "my usual loaf". 짝이 맞는 따옴표·괄호('Baguette "Tradition"', "빵 [2호]")는 남긴다
 */
function trimTitleEnd(title: string): string {
  let t = title;
  for (;;) {
    t = t.replace(TITLE_TRAILING, '');
    const last = t.slice(-1);
    const opener = TITLE_CLOSERS[last];
    if (opener === undefined) return t;
    const body = t.slice(0, -1);
    // 여는 짝이 남아 있으면 이름의 일부다 (같은 글자로 여닫는 따옴표는 앞에 하나 더 있을 때)
    if (opener === last ? body.split(last).length % 2 === 0 : body.includes(opener)) return t;
    t = body;
  }
}

/** 줄 머리의 이모지·글머리표("🍞 ", "▪️", "• ", "✔️ ") — 여는 괄호는 남긴다 */
function stripLeadingSymbols(s: string): string {
  return s.replace(/^[^\p{L}\p{N}(]+/u, '');
}

/**
 * 날짜(월/일, 날이 두 자리면 월.일)로 시작하는 제목인가 — "12/3 굽기 기록", "12/14 깜빠뉴 기록", "12.19 캄파뉴". 그 줄의 수가 그 분수 하나뿐이고 단위가 없으며
 * ("1/2 cup …"), 부엌에서 쓰는 분수(분모 2·3·4·8의 진분수 — "1/2 lemon")가 아닐 때다
 */
function isDatedTitle(line: string): boolean {
  // 날짜를 이름 뒤에 적은 제목도 같다 — "깜빠뉴 12/14", "Sourdough 3/7"
  const m =
    /^(1[0-2]|[1-9])(?:\/([12][0-9]|3[01]|[1-9])|\.([12][0-9]|3[01]))[ \t]+\p{L}/u.exec(line) ??
    /^\p{L}[^0-9]*[ \t](1[0-2]|[1-9])\/([12][0-9]|3[01]|[1-9])$/u.exec(line);
  if (!m) return false;
  const [month, day] = [Number(m[1]), Number(m[2] ?? m[3])];
  const tokens = numberTokens(line);
  return tokens.length === 1 && tokens[0].kind === 'bare' && !(month < day && [2, 3, 4, 8].includes(day));
}

/** 줄 머리의 대괄호 머리글 — 1: 괄호 속의 글 */
const BRACKET_HEAD = /^[ \t]*[[【<〈]([^\]】>〉]{1,20})[\]】>〉]/u;

/** 제목 후보에서 걷어낼 분량 괄호에 든 낱말 — "무화과 호두 캄파뉴 (2개 분량)", "캄파뉴 (2개)" */
const COUNT_WORD = /분량|인분|개|판|덩어리|덩이|loaf|loaves|servings?/iu;

/**
 * 재료보다 앞선, 그램 없는 줄이 레시피 이름이면 그 이름, 아니면 null.
 * % 표기만 있는 줄("캉파뉴 75%")도 이름이 된다
 */
function titleCandidate(line: string): string | null {
  // 분량 괄호는 하나만 걷는다 (짝이 맞는 괄호를 하나씩 본다 — 여는 괄호가 길게 이어진 줄에서도 글 길이만큼만 걸린다)
  const count = parenSpans(line).find(([a, b]) => COUNT_WORD.test(line.slice(a + 1, b)));
  const s = count ? `${line.slice(0, count[0])} ${line.slice(count[1] + 1)}`.replace(/[ \t]{2,}/gu, ' ') : line;
  const tokens = numberTokens(s);
  if (!tokens.every((t) => t.kind === 'pct')) return null;
  // 앞뒤 꾸밈("[주말 캉파뉴]", "**Recipe**", "my usual loaf:")과 이름 라벨("레시피 이름: …", "Recipe: …"), 수를 걷어 비어 버린
  // 괄호("Pain de campagne (version 2)" → "Pain de campagne ()")는 이름이 아니다
  const t = trimTitleEnd(
    stripLeadingSymbols(cleanTitle(s))
      .replace(/^(?:레시피[ \t]*(?:이름|명)|제목|이름|recipe(?:[ \t]+name)?|title|name|recette|nom|titre)[ \t]*[:：][ \t]*(?=[^ \t])/iu, '')
      .replace(/(?<![ \t])[ \t]*\([ \t]*\)/gu, ''),
  );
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
  const end = t.replace(TRAILING_SYMBOLS, '');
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
  if (/[요죠]$/u.test(end)) return true;
  // 양만 적은 재료 한 줄에 붙은 느낌표·물음표("50g whole wheat flour !", "T80 100g !")는 꾸밈이다
  if (/[!?]$/u.test(end)) return !isBareRow(end.replace(/(?<![ \t!?])[ \t!?]+$/u, ''));
  if (!/[다네]$/u.test(end)) return false;
  const cs = [...end];
  const prev = cs[cs.length - 2];
  if (!prev) return false;
  if (prev === '니') return true;
  const c = prev.codePointAt(0)! - 0xac00;
  return c >= 0 && c < 11172 && [4, 18, 20].includes(c % 28);
}

/**
 * 양만 적은 재료 한 줄인가 — 양이 하나이고 줄의 처음이나 끝에 있다 ("소금 10g", "50g whole wheat flour"; "소금 10g 넣기"는 단계다).
 * 무게 단위가 있거나 아는 재료일 때만 ("Loaf number 12"는 아니다) — anyName이면 이름을 가리지 않는다 (재료 목록 속의 줄을
 * 볼 때: 단위 없이 적은 목록의 "설탕 30")
 */
function isBareRow(line: string, anyName = false): boolean {
  const lead = stripLeadingSymbols(outsideParens(line));
  const amounts = numberTokens(lead).filter((t) => t.kind === 'mass' || t.kind === 'bare');
  if (amounts.length !== 1) return false;
  const shape = amountShape(lead);
  return shape.before !== shape.after && (anyName || amounts[0].kind === 'mass' || ingredientKind(lead) !== null);
}

const WEB_ADDRESS =
  /https?:\/\/|www\.|(?<![\p{L}\p{N}])[a-z0-9-]+\.(?:com|net|org|io|kr|co|me|app|ly)(?![\p{L}\p{N}])/iu;

/**
 * 물 줄에 붙은 바시나주 부연 — "물 340g (+ 바시나주 25g)", "물 340g + 바시나주 25g",
 * "물 365g (바시나주 25g 포함)". 키워드 앞이 물 줄이고 앞뒤에 각자 양이 있을 때만 나눈다
 * ('포함'이면 앞의 양에서 뺀다). 아니면 null — 줄 전체가 바시나주다
 */
function bassinageClause(line: string): { water: number; bassinage: number } | null {
  // 원문에서 찾는다 — 소문자로 바꾼 글의 자리는 원문과 어긋날 수 있다 ("İ")
  const keyword = BASSINAGE_WORD.exec(line);
  if (!keyword) return null;
  // 물의 양 뒤 괄호에 그 내역을 적었으면("물 380g (오토리즈 350g + 바시나주 30g)", "Water 380g (350g for autolyse + 30g bassinage)" —
  // 괄호 속 양의 합이 괄호 밖의 양이다) 바시나주라고 적은 몫만 바시나주고 나머지가 물이다
  const span = parenSpans(line).find(([a, b]) => a < keyword.index && keyword.index < b);
  if (span) {
    const outer = outsideParens(line);
    const whole = matchesWater(outer) ? pickGrams(outer) : undefined;
    const inner = line.slice(span[0] + 1, span[1]);
    const part = pickGrams(inner.split(/[+,]/u).find((piece) => BASSINAGE_WORD.test(piece)) ?? '');
    const sum = numberTokens(inner).reduce((a, t) => a + (t.kind === 'mass' || t.kind === 'bare' ? t.value : 0), 0);
    if (whole !== undefined && part !== undefined && part > 0 && whole > part && Math.abs(sum - whole) < 1e-6) return { water: whole - part, bassinage: part };
  }
  const head = line.slice(0, keyword.index);
  const tail = line.slice(keyword.index + keyword[0].length);
  const water = pickGrams(head);
  const extra = pickGrams(tail);
  if (!matchesWater(head) || water === undefined || water <= 0) return null;
  if (extra === undefined || extra <= 0) return null;
  if (tail.includes('포함')) return water > extra ? { water: water - extra, bassinage: extra } : null;
  return { water, bassinage: extra };
}

/** 배합표 제목 줄 — "〔캉파뉴〕 fiche technique" (손으로 쓴 "Baguette — fiche technique" 포함) */
const FICHE_TITLE = /fiche[ \t]+technique[ \t]*$/iu;

/** 붙여넣기에서 바뀐 공백(NBSP류)을 보통 공백으로 */
function plainSpaces(s: string): string {
  return s.replace(/[\u00A0\u202F\u2009]/gu, ' ');
}

/**
 * 앱이 쓴 배합표 제목 줄 — 이름을 〔 〕로 감싼다. 1: 줄 머리의 인용·글머리 기호("> ", "- ")나 대화 머리
 * ("[지혜] [오후 3:15] "), 2: 레시피 이름. 뒤에 붙은 꾸밈("✅", "(12/12 버전)")은 버린다.
 * 이 제목은 이름으로만 읽고(이름에 숫자·재료 낱말·섹션 낱말이 있어도 — "캉파뉴 2", "호밀 100", "르방 캉파뉴 만들기"),
 * 그 뒤의 재료 행은 자리로 읽는다(ficheRow). 손으로 쓴 배합표는 예전처럼 낱말로 읽는다
 */
const APP_FICHE_TITLE = /^([^〔]*)〔(.*)〕[ \t]*fiche[ \t]+technique(?![\p{L}\p{N}]).*$/iu;

/**
 * 앱 배합표의 재료 행 — "이름␠␠900.0 g␠␠(90.0%)". 이름과 그램 사이가 두 칸이고 단위는 늘 g다.
 * 1: 이름, 2: 그램, 3: % 괄호 안(밀가루·소금·르방·액체·이스트·기타 행 — 물·바시나주·합계 행에는 없다).
 * 액체 행은 끝에 "· 수분 88.0%"가 붙는다
 */
const FICHE_ROW =
  /^[ \t]*(.*?[^ \t])[ \t]{2,}([0-9]+(?:\.[0-9]+)?)[ \t]*g(?:[ \t]+\(([^()]*%)\))?(?:[ \t]*·[ \t]*(?:수분|water)[ \t]*[0-9]+(?:\.[0-9]+)?[ \t]*%)?[ \t]*$/iu;
/**
 * 공백이 한 칸으로 줄었거나(웹 게시판·사진 인식) 이름 뒤에 쌍점을 붙인 행 — % 괄호로 끝나는 행만 받는다.
 * % 괄호가 없는 행(물·합계·"분할 2개 — 개당 950.0 g")은 일반 규칙으로 읽는다
 */
const FICHE_ROW_LOOSE =
  /^[ \t]*(.*?[^ \t:：])[ \t]*[:：]?[ \t]+([0-9]+(?:\.[0-9]+)?)[ \t]*g[ \t]+\(([^()]*%)\)(?:[ \t]*·[ \t]*(?:수분|water)[ \t]*[0-9]+(?:\.[0-9]+)?[ \t]*%)?[ \t]*$/iu;

interface FicheRow {
  /** 제목 줄과 같은 머리 기호를 떼고 공백을 맞춘 줄 */
  text: string;
  name: string;
  grams: number;
  /** % 괄호가 있는 행인가 */
  pct: boolean;
}

/**
 * 앱 배합표 제목 뒤의 줄이 재료 행이면 그 값. 제목 줄과 같은 머리 기호(prefix — 메일 인용 "> ")나 행에만 붙은
 * 글머리표("- ", "• " — 메모 앱이 목록으로 바꾼 행)는 떼고, 붙여넣기에서 바뀐 공백(NBSP류·탭)은 두 칸 구분으로 맞춘다
 */
function ficheRow(rawLine: string, prefix: string): FicheRow | null {
  const line = plainSpaces(rawLine);
  const body =
    prefix !== '' && line.startsWith(prefix)
      ? line.slice(prefix.length)
      : line.replace(/^[ \t]*[-*•▪◦·–—][ \t]+(?=\S)/u, '');
  const text = body.replace(/\t/gu, '  ');
  // 느슨한 꼴은 % 괄호가 있는 줄에서만 맞춰 본다 (공백이 길게 이어진 줄을 거듭 훑지 않게)
  const m = FICHE_ROW.exec(text) ?? (text.includes('%)') ? FICHE_ROW_LOOSE.exec(text) : null);
  return m ? { text, name: m[1], grams: Number(m[2]), pct: m[3] !== undefined } : null;
}

/** 배합표의 이스트 행 이름 — 웹 "이스트 (생이스트)"·iOS "인스턴트 이스트"·영어 "Fresh yeast"처럼 이스트 낱말뿐인 이름 */
function isFicheYeastLabel(label: string): boolean {
  return (
    /이스트|yeast/iu.test(label) &&
    label.replace(/생이스트|이스트|인스턴트|드라이|yeast|fresh|instant|dry|[^\p{L}]/giu, '') === ''
  );
}

/** 배합표 르방 행 이름에 적힌 수분율(0~) — "르방 (리퀴드 liquide 100%)", "Stiff levain 50%". 르방 행이 아니면 null */
function ficheLevainHydration(label: string): number | null {
  if (!matchesLevain(label)) return null;
  const m = /([0-9]+(?:\.[0-9]+)?)[ \t]*%/u.exec(label);
  return m ? Number(m[1]) / 100 : null;
}

/** 배합표의 소금 행 이름 (앱 라벨 그대로) */
const FICHE_SALT_LABEL = /^(?:소금|salt)$/iu;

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

/**
 * 르방 줄에 적힌 수분율 (없으면 undefined) — 양보다 앞선 30~150%("르방 (리퀴드 liquide 80%)  200.0 g",
 * "levain liquide à 80% 150g"), 타입 낱말(리퀴드 100%·뒤흐 50%), 그 밖의 30~150%.
 * 앞선 %가 타입 낱말과 어긋나면("Levain liquide 40% 400g") 베이커스 퍼센트다 — 뒤흐도 정확히 75%는 받는다
 * (0.745~0.75 미만은 뒤흐로 분류되지만 %는 반올림해 75로 찍힌다). 30~150% 밖의 %("르방 100g (20%)")도 베이커스 퍼센트
 */
function statedLevainHydration(
  line: string,
  leadPct: number | undefined,
  percent: number | undefined,
): number | undefined {
  const typeH = typeHydration(line);
  if (
    leadPct !== undefined &&
    leadPct >= 30 &&
    leadPct <= 150 &&
    (typeH === undefined || (typeH >= 0.75 ? leadPct >= 75 : leadPct <= 75))
  ) {
    return leadPct / 100;
  }
  if (typeH !== undefined) return typeH;
  return percent !== undefined && percent >= 30 && percent <= 150 ? percent / 100 : undefined;
}

/**
 * 분량 표기 — "빵 2개 분량", "2 loaves", 앱 배합표의 "분할 2개 — 개당"·"Divide by 2 — each",
 * 공정의 "Divide into 6 pieces"·"Shape into 8 bagels"·"Diviser en 4 pâtons"·"6등분"
 */
const SERVINGS =
  /(?:빵\s*)?(?<![0-9])([0-9]{1,2})\s*(?:개|덩이|덩어리)\s*분량|(?<![\p{L}\p{N}])([0-9]{1,2})\s+(?:(?:large|small|medium|big|mini)\s+)?loaves?(?!\p{L})|(?:분할\s*([0-9]{1,2})\s*개|(?<!\p{L})divide\s+by\s+([0-9]{1,2}))\s*[—–-]\s*(?:개당|each)|(?<!\p{L})(?:divide[ds]?|shape[ds]?|split|cut|diviser|divisez)(?!\p{L})[^0-9.]{0,30}?(?<!\p{L})(?:into|en)[ \t]+([0-9]{1,2})(?![0-9]|[.,/][0-9]|[ \t]*(?:%|kg|㎏|g|gr|grams?|그램|ml)(?![\p{L}\p{N}]))|(?<![0-9.,])([0-9]{1,2})[ \t]*(?:등분|분할)/iu;
const BREAD_SIZE = BREAD_SIZE_WORDS;
/**
 * 분량 낱말 뒤의 첫 수 — "Makes 8", "Makes about 12 rolls", "Yield: 2 large loaves", "분량: 8개", "(makes 12)",
 * "— makes 4 baguettes". 무게("Makes 100 g levain")·사람 수("Serves 8")는 개수가 아니다. 시키는 말 make는 수가 바로 뒤에 오고
 * 그 수로 끝나거나 빵을 세는 낱말이 따를 때만 ("(make 12)", "Make 8 bagels" — "make 12-16 hours ahead"·"Make the levain 12
 * hours ahead"는 때를 적은 말이다)
 */
const YIELD_COUNT = new RegExp(
  String.raw`(?:^|[(,–—-]|[.!?][ \t])[ \t]*(?:(?:makes|yields?|batch[ \t]+of|rendement|분량|생산량|수량)(?![\p{L}\p{N}])[^0-9]{0,20}?([0-9]{1,2})(?![0-9]|[.,/:][0-9]|[ \t]*(?:%|kg|㎏|g|gr|grams?|그램|ml|oz|lbs?|인분|명|servings?|people|personnes?)(?![\p{L}\p{N}]))|make[ \t]+(?:about[ \t]+)?([0-9]{1,2})(?=[ \t]*(?:[)]|$|${BREAD_SIZE}(?:${BREAD_NOUNS})(?![\p{L}\p{N}]))))`,
  'iu',
);
/** 빵을 세는 낱말이 붙은 수 */
const BREAD_COUNT = new RegExp(String.raw`(?<![0-9.,/])([0-9]{1,2})[ \t]*${BREAD_SIZE}(?:${BREAD_NOUNS})(?![\p{L}\p{N}])`, 'iu');
/** 제목의 괄호에 적은 분량 — 수와 빵 낱말 사이에 꾸미는 말이 두 낱말까지 낀다 ("(2 braided loaves)", "(12 soft dinner rolls)"; 단위가 붙은 수는 아니다) */
const TITLE_BREAD_COUNT = new RegExp(
  String.raw`^[ \t]*(?:(?:makes?|yields?|about|approx\.?|around)[ \t]+)*([0-9]{1,2})(?:[ \t]+(?!(?:${MASS_UNITS}|${MEASURE_UNITS})(?![\p{L}\p{N}]))[\p{L}\p{M}'’-]+){0,2}[ \t]+(?:${BREAD_NOUNS})[ \t]*$`,
  'iu',
);
/** 한국어 개수 — "8개", "4장", "2덩이" */
const KO_COUNT = /(?<![0-9.,/])([0-9]{1,2})[ \t]*(?:개|장|판|덩이|덩어리)(?:분|로|씩)?(?![\p{L}\p{N}])/u;
function pieceMatch(text: string): RegExpExecArray | null {
  return BREAD_COUNT.exec(text) ?? KO_COUNT.exec(text);
}

function pieceCount(m: RegExpExecArray | null): number | null {
  for (const g of m?.slice(1) ?? []) {
    if (g === undefined) continue;
    const n = Number(g);
    if (n >= 1 && n <= 99) return n;
  }
  return null;
}

/** 무게 × 개수 — "분할 (약 970g x 2)", "Divide: 4 x 250g" (나누는 줄에서만 본다) */
const WEIGHT_TIMES = new RegExp(
  String.raw`[0-9][ \t]*(?:kg|g)[ \t]*[x×][ \t]*([0-9]{1,2})(?![0-9.,]|[ \t]*(?:%|${GRAM_UNITS})(?![\p{L}\p{N}]))|(?<![0-9.,])([0-9]{1,2})[ \t]*[x×][ \t]*[0-9]+(?:[.,][0-9]+)?[ \t]*(?:kg|g)(?![\p{L}\p{N}])`,
  'iu',
);

/**
 * 줄에서 읽은 분할 개수. stated: 분량을 밝힌 표기("2개 분량", "Makes 12", "분할 2개 — 개당")인가 — 나누는 공정("Divide into 6
 * pieces", "6등분")에서 읽은 수보다 앞선다. 재료의 양 뒤에 붙은 메모("250g butter, cut into 16 pieces", "물 350g (2분할 투입)" —
 * 반죽의 무게 뒤면 나누는 공정이다: "반죽 900g을 2등분")와 줄 머리의 단계 번호("3 분할 : 500g")는 개수가 아니다
 */
function servings(line: string): { count: number; stated: boolean } | null {
  const lead = stripLeadingSymbols(line);
  let m = SERVINGS.exec(line);
  const dividing = m !== null && (m[5] !== undefined || m[6] !== undefined);
  if (m !== null && dividing) {
    if (notesIngredient(line.slice(0, m.index)) || /^[0-9]{1,2}[ \t]+(?:등분|분할)/u.test(lead)) m = null;
  }
  // 시각의 분("T+5:00 분할")처럼 개수가 될 수 없는 수는 다음 표기로 넘어간다
  const divided = pieceCount(m);
  const count =
    divided ??
    pieceCount(
      YIELD_COUNT.exec(lead) ??
        (YIELD_LEAD.test(lead) || /분할|yield|(?<!\p{L})(?:divide|division|pesage)(?!\p{L})/iu.test(lead)
          ? (pieceMatch(lead) ?? WEIGHT_TIMES.exec(lead))
          : null),
    ) ??
    // "Pour 2 brioches" — 빵 이름이 무엇이든 분량이다 (사람 수 "Pour 4 personnes"·시간 "Pour 12 heures"는 개수가 아니다)
    (ingredientKind(lead) === null && !/(?<![\p{L}\p{N}])(?:personnes?|parts?|portions?|convives?|gens|heures?|h|minutes?|min|mn|jours?|nuits?|semaines?|mois)(?![\p{L}\p{N}])/iu.test(lead) ? pieceCount(POUR_COUNT.exec(lead)) : null);
  return count === null ? null : { count, stated: !(dividing && divided !== null) };
}

/**
 * 줄 끝에 붙은 분량(tail)과 그 앞의 제목 — 꼬리를 먼저 찾고 제목은 그 앞을 잘라 낸다 (앞에서부터 맞추면 긴 줄에서 글자 수의
 * 제곱만큼 걸린다). 꼬리 앞에 글자가 없으면 제목이 아니다
 */
function splitTail(line: string, tail: RegExp): [title: string, note: string] | null {
  const m = tail.exec(line);
  if (!m) return null;
  let end = m.index;
  while (end > 0 && (line[end - 1] === ' ' || line[end - 1] === '\t')) end--;
  const title = line.slice(0, end);
  return /\p{L}/u.test(title) ? [title, m[0]] : null;
}
/**
 * 줄 끝에 붙은 분량 — "Pizza au levain – 3 pâtons", "French baguettes — makes 4 baguettes", "Dinner rolls, makes 12".
 * 글자·수에 붙은 수("T65 baguettes", "W300 pizzas", "v2 loaves")와 0으로 시작하는 수("Tipo 00 pizza")는 개수가 아니다
 */
const TITLE_YIELD_TAIL =
  /(?:[,–—-][ \t]*)?(?:(?:makes?|yields?|batch[ \t]+of)[ \t]+(?:about[ \t]+)?[0-9]{1,2}(?:[ \t]+\p{L}+){0,2}|(?<![\p{L}\p{N}.,])[1-9][0-9]?[ \t]*(?:loaf|loaves|rolls?|buns?|bagels?|baguettes?|pizzas?|boules?|pains?|pâtons?))[ \t]*$/iu;
/**
 * 제목 끝의 한국어 개수 — "모닝빵 12개", "피자 도우 4장", "버터롤 12개분". 글의 첫 줄에서, 제목이라는 증거가 있을 때만 본다
 * (parseText의 counted): 바로 아래가 빈 줄이거나 빵을 가리키는 낱말이 있거나 '개분'이다 — 재료 목록에 붙여 쓴 "바나나 3개"·"버터
 * 2덩이"는 낱개로 센 첫 재료다
 */
const TITLE_COUNT_TAIL = /[0-9]{1,2}[ \t]*(?:개|장|판|덩이|덩어리)분?[ \t]*$/u;
const KO_BREAD = /빵|번|롤|베이글|바게트|[깜캄캉][빠파]뉴|치아바타|포카치아|브리오슈|크루아상|스콘|머핀|쿠키|도넛|도너츠|피자|프레첼|도우|반죽|개분[ \t]*$/u;

/** 제목 끝에 곱하기로 적은 개수 — "Baguettes x 4", "Bagels ×8" */
const TITLE_TIMES_TAIL = /(?<![\p{L}\p{N}])[x×][ \t]?([1-9][0-9]?)[ \t]*$/iu;
/** 개수와 빵을 세는 낱말뿐인 줄 */
const BREAD_COUNT_ONLY = new RegExp(String.raw`^[^\p{L}\p{N}]*[1-9][0-9]?[ \t]+${BREAD_SIZE}(?:${BREAD_NOUNS})[^\p{L}\p{N}]*$`, 'iu');
/** 수뿐인 괄호의 개수 — "(3)" */
const BARE_COUNT = /^\([ \t]*([0-9]{1,2})[ \t]*$/u;

/** 괄호 속 양이 그 재료를 반죽에 쓰는 몫이라고 밝힌 말 — "(500 g for the dough)", "(본반죽용 450g)", "(500 g pour la pâte)" */
const DOUGH_SHARE =
  /반죽[ \t]*(?:용|에)|(?<!\p{L})(?:for|in|into)[ \t]+(?:the[ \t]+)?(?:(?:main|final)[ \t]+)?dough(?!\p{L})|(?<!\p{L})(?:pour|dans)[ \t]+la[ \t]+pâte/iu;

/** 섹션 머리글 꼴인가 — 반죽·재료 머리글, 반죽 밖 구성요소의 머리글, 빌드 낱말이 든 르방 머리글 (괄호를 뗀 글에서 본다) */
function isSectionHeading(outer: string): boolean {
  return isMainDoughHeader(outer) || isGenericDoughHeader(outer) || isAsideHeader(outer) || isLevainBuildHeader(outer);
}

/**
 * 분량·반죽 무게·틀을 적은 괄호 — "(makes 12)", "(4 baguettes)", "(약 1kg 반죽)", "(one 1 kg mold)".
 * 한국어 개수("(2개)", "(270g x 4장)", "(1덩이, 약 950g)")와 무게 × 개수("(250g x 4)")는 글의 첫 줄(제목)이나 반죽·재료 머리글에서만 —
 * 재료 줄의 "바나나 (1개)"는 분량이 아니다. 분량은 제목과 머리글에서 읽는다: 이름 뒤의 무게가 든 괄호는 섹션 머리글이 아닌 한, 재료
 * 줄이면(owns — parseRecipeText가 가린다) 그 재료의 양이다 ("Salt (10g, added after the dough has rested)", "Butter (30g each loaf)").
 * 반죽에 쓰는 몫이라고 밝힌 괄호("Butter (50 g for the dough)")도 그렇다
 */
function yieldParen(line: string, first: boolean, owns: (outer: string) => boolean): RegExpExecArray | null {
  const m = /\(([^()]*)\)/u.exec(line);
  if (!m) return null;
  const inner = m[1];
  // 글의 첫 줄(제목)에 붙은 수뿐인 괄호는 개수다 — "Baguettes (3)"
  if (first && (BARE_COUNT.test(`(${inner}`) || TITLE_BREAD_COUNT.test(inner))) return m;
  const outer = line.replace(m[0], ' ');
  // 재료 줄은 이름과 괄호뿐이다 — 괄호 밖에 수가 있으면("Shaped into 8 bagels (~130g each), …") 나눈 덩이의 무게다
  if (PAREN_MASS.test(inner) && numberTokens(outer).length === 0 && !isSectionHeading(outer) && owns(outer)) return null;
  if (
    YIELD_COUNT.test(`(${inner}`) ||
    BREAD_COUNT.test(inner) ||
    (/[0-9]/u.test(inner) &&
      /분량|개당|반죽|틀|each|dough|pâte|mou?ld|moule|(?<!\p{L})pour[ \t]+[0-9]/iu.test(inner) &&
      !DOUGH_SHARE.test(inner))
  ) {
    return m;
  }
  return (KO_COUNT.test(inner) || WEIGHT_TIMES.test(inner)) &&
    !matchesEgg(inner) &&
    (first || isMainDoughHeader(outer) || isGenericDoughHeader(outer))
    ? m
    : null;
}

/**
 * 제목·머리글에 붙은 분량을 뗀 글과 개수(없으면 null) — "Sourdough Dinner Rolls (makes 12)", "피자 도우 (270g x 4장)",
 * "재료 (1덩이, 약 950g)", "포카치아 (약 1kg 반죽)", "Pizza au levain – 3 pâtons", "모닝빵 12개"(글의 첫 줄에서만).
 * 분량을 뗀 글에 양이 남으면 재료 줄이라 null
 */
function titleYield(
  line: string,
  first: boolean,
  owns: (outer: string) => boolean,
  counted = first,
): { title: string; count: number | null } | null {
  // 글의 첫 줄이 개수와 빵 낱말뿐이면 분량 줄이다 — "4 baguettes", "12 small rolls"
  if (first && BREAD_COUNT_ONLY.test(line)) return { title: line, count: pieceCount(BREAD_COUNT.exec(line)) };
  let title = line;
  let note = '';
  const paren = yieldParen(line, first, owns);
  if (paren) {
    title = line.replace(paren[0], ' ').trimEnd();
    note = `(${paren[1]}`;
  }
  // 괄호를 뗀 뒤에도 줄 끝의 분량을 본다 — "Country loaf for 2 loaves (900g each)". 곱하기로 적은 개수("Baguettes x 4")는 첫 줄에서만
  const tail = splitTail(title, TITLE_YIELD_TAIL) ?? (first ? splitTail(title, TITLE_TIMES_TAIL) : null) ?? (counted && !paren ? splitTail(title, TITLE_COUNT_TAIL) : null);
  let tailNote = '';
  if (tail) {
    [title, tailNote] = tail;
    // 분량 앞의 이음말은 이름이 아니다 — "Sourdough for 2 loaves" → "Sourdough"
    title = title.replace(/(?:^|(?<![ \t])[ \t]+)(?:for|pour|x|×)[ \t]*$/iu, '');
  } else if (!paren) {
    return null;
  }
  if (hasAmount(numberTokens(title))) return null;
  if (matchesEgg(title) || isYeastLine(title) || /노른자|흰자|난황|난백/u.test(title)) return null;
  const read = (text: string): number | null =>
    pieceCount(YIELD_COUNT.exec(text) ?? pieceMatch(text) ?? BARE_COUNT.exec(text) ?? WEIGHT_TIMES.exec(text) ?? TITLE_BREAD_COUNT.exec(text.slice(1)) ?? TITLE_TIMES_TAIL.exec(text));
  const count = (note === '' ? null : read(note)) ?? (tailNote === '' ? null : read(tailNote));
  // 분량뿐인 줄("For 2 loaves", "Pour 2 pains", "Recette pour 4 baguettes")은 이름이 없다 — 줄은 그대로 두어 분량 줄로 걸러지게 한다
  if (tail && !paren && (!/\p{L}/u.test(title) || /^[ \t]*(?:recipe|recette|ingr[eé]dients?|yield|rendement|batch|[가-힣]*[틀팬])[ \t]*$/iu.test(title))) {
    return { title: line, count };
  }
  if (!/\p{L}/u.test(title)) return null;
  return { title: title.replace(/[ \t]{2,}/gu, ' ').trim(), count };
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

/**
 * 표 머리글의 무게 열 — 단위를 괄호에 적은 칸("중량(g)", "Weight (kg)", "Quantity (g)", "분량(g)"), 단위뿐인 칸("g", "grams",
 * "무게 g"), 무게·양 낱말뿐인 칸("중량", "Weight", "Amount", "양")
 */
const WEIGHT_COLUMN =
  /^(?:[^0-9()]*\((?:kg|g|gr|grams?|grammes?|그램)\)|(?:(?:중량|무게|양|weight|poids|masse|amount|quantité|qty)[ \t]*)?(?:kg|g|gr|grams?|grammes?|그램)|중량|무게|양|수량|weight|poids|masse|amount|quantity|quantité|qty)$/iu;
/** 표 머리글의 % 열 — "%", "비율(%)", "percent", "Baker's %" */
const PERCENT_COLUMN = /%|비율|퍼센트|percent|pct/iu;

/** 표의 열 구분 — 세로줄, 탭·두 칸 이상 공백, 띄어 쓴 빗금("재료 / 비율(%) / 무게(g)"), 쌍반점("Ingrédient ; Poids ; %"), 쉼표 */
const COLUMN_SEPARATORS = [/\|/u, /\t+| {2,}/u, /(?<![ \t])[ \t]+\/[ \t]+/u, /;/u, /,/u];

/** 표 머리글의 총배합 열 — "전체", "총배합", "Total", "Overall" */
const TOTAL_COLUMN = /^(?:전체|총|합계|total|overall)/iu;
/** 구성요소를 열로 나눈 표의 열 구분 — 세로줄, 탭 하나(빈 칸이 자리를 지킨다), 두 칸 이상 공백 */
const PART_SEPARATORS = [/\|/u, /\t/u, / {2,}/u];

/**
 * 표의 머리글 줄이 열의 뜻을 밝히면 그 뜻대로 읽는다 (스프레드시트·노션·책 표 붙여넣기). 표는 빈 줄에서 끝난다.
 * - 무게 열과 % 열이 따로 있는 표("재료 | 중량(g) | 비율(%)", "Ingredient⇥kg⇥%", "ingredient,grams,percent")는 단위 없이 적힌 칸에
 *   단위를 붙인다 ("강력분⇥800⇥80" → "강력분  800 g  80%")
 * - 총배합·르방·본반죽을 열로 나눈 표("재료 | 전체 | 르방 | 본반죽")는 르방 열과 본반죽 열을 머리글이 붙은 두 묶음으로 풀어 쓴다
 *   ("르방 / 강력분  100 / … / (빈 줄) / 본반죽 / 강력분  900 / …" — 그 열에 양이 없는 칸은 그 묶음의 재료가 아니다). 총배합 열은 읽지 않는다
 * - 그 밖의 머리글 줄(탭·세로줄로 가른 칸이 셋 이상이고 수가 없으며 바로 아래가 같은 꼴의 수가 든 행)도 표의 것이다 —
 *   레시피 이름도 섹션 머리글도 아니다 (칸에 '르방'·'본반죽'이 있어도)
 */
function labelColumns(lines: string[]): string[] {
  const cellsOf = (line: string, sep: RegExp): string[] => {
    const cells = line.split(sep).map((c) => c.trim());
    // 마크다운 표의 양 끝 세로줄
    if (cells[0] === '') cells.shift();
    if (cells.length > 0 && cells[cells.length - 1] === '') cells.pop();
    return cells;
  };
  const out: string[] = [];
  // count: 머리글의 칸 수, staged: 첫 칸이 구분(섹션) 열인가 — 첫 칸을 비운 행이 있는 표
  let table: { sep: RegExp; weight: number; percent: number; unit: string; count: number; staged: boolean } | null = null;
  // 구성요소 표 — 르방 열(없으면 -1)·본반죽 열의 자리와 머리글, 풀어 쓸 두 묶음의 행
  let parts: { sep: RegExp; levain: number; dough: number; heads: string[]; build: string[]; main: string[] } | null = null;
  const flush = (): void => {
    if (!parts) return;
    if (parts.build.length > 0) out.push(parts.heads[parts.levain], ...parts.build, '');
    out.push(parts.heads[parts.dough], ...parts.main);
    parts = null;
  };
  // 나란히 놓인 두 묶음으로 풀어 쓴 줄의 끝 (그 앞의 줄은 이미 옮겼다)
  let sideEnd = -1;
  for (const [index, raw] of lines.entries()) {
    if (index < sideEnd) continue;
    const line = raw.trim();
    if (!table && !parts && line !== '' && !/[0-9]/u.test(line) && (line.includes('  ') || line.includes('\t'))) {
      const side = sideBySide(lines, index);
      if (side) {
        out.push(...side.lines);
        sideEnd = side.end;
        continue;
      }
    }
    // 마크다운 표의 구분 줄("| --- | --- |")
    if ((table || parts) && line !== '' && /^[|:\-\s]+$/u.test(line)) continue;
    if (line === '') table = null;
    if (parts) {
      const cells = line === '' ? [] : cellsOf(line, parts.sep);
      if (cells.length >= 2 && /[0-9]/u.test(line)) {
        for (const [column, rows] of [[parts.levain, parts.build], [parts.dough, parts.main]] as const) {
          if (/[0-9]/u.test(cells[column] ?? '')) rows.push(`${cells[0]}  ${cells[column]}`);
        }
        continue;
      }
      // 빈 줄이나 표의 행이 아닌 줄에서 표가 끝난다
      flush();
    }
    if (table) {
      const cells = cellsOf(line, table.sep);
      // 첫 칸을 비워 둔 행("⇥호밀⇥10⇥100" — 구분 열은 묶음의 첫 행에만 적는다)은 빈 칸을 채워 열을 맞춘다
      const indented = /^[ ]*\t/u.test(raw) && cells.length < table.count;
      if (indented) cells.unshift(...Array<string>(table.count - cells.length).fill(''));
      // 무게 칸 — 단위 없는 수. 천 단위를 띄어 쓴 수("1 000")는 붙여 쓴다
      const weighed = /^(?:[0-9]+|[0-9]{1,3}(?:[ \u00A0\u202F\u2009][0-9]{3})+)(?:[.,][0-9]+)?$/u.test(cells[table.weight] ?? '');
      // % 칸은 무게 칸이 어떻게 적혔든("450g", "~10") %다 — 그 행만 % 열을 그램으로 읽지 않게
      const rated = /^[0-9]+(?:[.,][0-9]+)?$/u.test(cells[table.percent] ?? '');
      if (weighed) cells[table.weight] = `${cells[table.weight].replace(/[ \u00A0\u202F\u2009]/gu, '')} ${table.unit}`;
      if (rated) cells[table.percent] += '%';
      if (weighed || rated) {
        // 구분 열에 적힌 말은 그 묶음의 머리글이다 ("본반죽⇥강력분⇥90⇥900" → "본반죽" / "강력분  90%  900 g")
        if (table.staged && !indented && cells[0] !== '') out.push('', cells[0]);
        out.push((table.staged ? cells.slice(1) : cells).join('  ').trim());
        continue;
      }
    } else if (line !== '' && !/[0-9]/u.test(line)) {
      // 머리글 줄의 칸 — 왼쪽 위 칸(재료 이름 열의 머리)을 비워 둔 표("⇥Levain⇥Dough⇥Total")는 바로 아래 행보다 한 칸 적다
      // 빈 줄과 마크다운 표의 구분 줄("|---|---|")은 건너 본다
      let under = index + 1;
      while (under < lines.length && /^[|:\-\s]*$/u.test(lines[under])) under++;
      const row = lines[under]?.trim() ?? '';
      const headsOf = (sep: RegExp): string[] => {
        const cells = cellsOf(line, sep);
        return cells.length >= 2 && cellsOf(row, sep).length === cells.length + 1 ? ['', ...cells] : cells;
      };
      for (const sep of COLUMN_SEPARATORS) {
        const cells = headsOf(sep);
        const weight = cells.findIndex((c) => WEIGHT_COLUMN.test(c));
        const percent = cells.findIndex((c, i) => i !== weight && PERCENT_COLUMN.test(c));
        if (cells.length >= 3 && weight > 0 && percent > 0) {
          let staged = false;
          for (let k = under; k < lines.length && lines[k].trim() !== '' && !staged; k++) {
            staged = /^[ ]*\t/u.test(lines[k]) && cellsOf(lines[k].trim(), sep).length < cells.length;
          }
          table = { sep, weight, percent, unit: /kg/iu.test(cells[weight]) ? 'kg' : 'g', count: cells.length, staged: staged && weight > 1 && percent > 1 };
          break;
        }
      }
      for (const sep of table ? [] : PART_SEPARATORS) {
        const heads = headsOf(sep);
        const dough = heads.findIndex((c, i) => i > 0 && (isMainDoughHeader(c) || isGenericDoughHeader(c)));
        const levain = heads.findIndex((c, i) => i > 0 && i !== dough && matchesLevain(c));
        if (heads.length >= 3 && dough > 0 && (levain > 0 || heads.some((c, i) => i > 0 && i !== dough && TOTAL_COLUMN.test(c)))) {
          parts = { sep, levain, dough, heads, build: [], main: [] };
          break;
        }
      }
      // 머리글 줄은 표의 것이다 — 레시피 이름도, 섹션 머리글 바로 뒤의 줄도 아니다
      if (table || parts) continue;
      const below = row;
      if (
        /[0-9]/u.test(below) &&
        !FICHE_TITLE.test(line) &&
        [/\|/u, /\t+/u].some((sep) => {
          const cells = cellsOf(line, sep);
          if (cells.length >= 3) return cellsOf(below, sep).length >= 3;
          // 두 칸짜리 머리글은 무게 열이 있을 때만 ("Weight | Ingredient", "재료 | 중량") — 르방·반죽 머리글에 단위를 붙인 줄
          // ("Levain build⇥g", "Final dough⇥g")은 섹션 머리글이다
          return (
            cells.length === 2 &&
            cells.some((c) => WEIGHT_COLUMN.test(c)) &&
            !cells.some((c) => matchesLevain(c) || namesDough(c)) &&
            cellsOf(below, sep).length === 2
          );
        })
      ) {
        continue;
      }
    }
    out.push(raw);
  }
  flush();
  return out;
}

/** 나란히 놓인 두 묶음의 칸 구분 — 탭이나 두 칸 이상 공백 */
const SIDE_SEPARATOR = /\t+| {2,}/u;
/**
 * 르방 묶음과 반죽 묶음을 나란히 적은 글(사진 인식·PDF 복사가 두 단을 한 줄씩 이어 붙였다)을 두 묶음으로 풀어 쓴다 —
 * "르방               본반죽 / 스타터 20g          강력분 400g / 강력분 60g          통밀 100g / …". 머리글 줄이 르방 머리글과 반죽
 * 머리글 두 칸뿐이고, 그 아래 줄들(빈 줄 전까지, 둘 이상)이 양이 적힌 칸 하나나 둘이며 두 칸짜리 줄이 둘 이상일 때만이다. 한 칸뿐인
 * 줄은 들여 쓴 자리로 가린다 (오른쪽 머리글의 자리쯤이거나 탭으로 시작하면 오른쪽 묶음). 아니면 null
 */
function sideBySide(lines: string[], index: number): { lines: string[]; end: number } | null {
  const raw = lines[index];
  const heads = raw.trim().split(SIDE_SEPARATOR);
  if (heads.length !== 2) return null;
  const levain = (c: string): boolean => isBareLevainHeader(c) || isLevainBuildHeader(c);
  if (!((levain(heads[0]) && namesDough(heads[1])) || (namesDough(heads[0]) && levain(heads[1])))) return null;
  const right = raw.lastIndexOf(heads[1]);
  const [a, b]: [string[], string[]] = [[], []];
  let paired = 0;
  let k = index + 1;
  for (; k < lines.length && lines[k].trim() !== ''; k++) {
    const cells = lines[k].trim().split(SIDE_SEPARATOR);
    if (cells.length > 2 || cells.some((c) => !/[0-9]/u.test(c) || !/\p{L}/u.test(c))) return null;
    if (cells.length === 2) {
      a.push(cells[0]);
      b.push(cells[1]);
      paired += 1;
    } else {
      const indent = /^[ \t]*/u.exec(lines[k])![0];
      (indent.includes('\t') || indent.length >= Math.max(4, right - 4) ? b : a).push(cells[0]);
    }
  }
  return paired >= 2 ? { lines: [heads[0], ...a, '', heads[1], ...b], end: k } : null;
}

/** 줄 머리의 대괄호 라벨과 뒤따르는 글 — 1: 라벨(괄호째), 2: 괄호 속의 글 (수가 든 "[1일차]"·"[오후 3:15]"는 아니다) */
const BRACKET_LABEL = /^([ \t]*[[【<〈]([^\]】>〉0-9]{1,20})[\]】>〉])[ \t]*(?=[^ \t])/u;
/**
 * 대괄호로 묶은 반죽·르방·준비 단계의 머리글 뒤에 무게가 적힌 재료를 이어 쓴 줄("[비가] 강력분 200g, 물 100g, 이스트 1g",
 * "<본반죽> 강력분 300g", "[Dough] 300g flour, …")은 머리글 줄과 재료 줄로 나눈다 — 머리글을 따로 적은 글과 같이 읽힌다. 다른 말을
 * 묶은 괄호("[지혜] 강력분 500g", "[토핑] 치즈 50g")와 무게 없는 덧말("[비가] 전날 저녁, 16시간")은 그대로 둔다
 */
function splitBracketHeads(lines: string[], heads: Set<number>): string[] {
  const out: string[] = [];
  for (const line of lines) {
    const m = line.includes(']') || line.includes('】') || line.includes('>') || line.includes('〉') ? BRACKET_LABEL.exec(line) : null;
    const label = m ? m[2].trim() : '';
    // 이름 없이 양만 따르는 줄("[비가] 300g")은 그 머리글의 양이다 — 양 뒤에 재료 이름이 아닌 덧말이 붙어도 같다 ("[르방] 100g
    // (리퀴드)", "[Starter] 100g ripe", "[Levain] 100g, [Flour] 500g, …"). 첫 조각이 아는 재료의 이름을 적었거나, 이름 뒤에 양을
    // 적었을 때만 나눈다 ("[반죽] 설탕 30g, …") — 르방 머리글 뒤의 모르는 이름은 양이 적힌 조각이 둘 이상일 때만 재료다 ("[비가]
    // 세몰리나 200g, 물 100g"; "[르방] 리퀴드 100g"은 그 르방의 양이다)
    const rest = m && PAREN_MASS.test(line.slice(m[0].length)) ? splitSegments(line.slice(m[0].length)) : [];
    const first = outsideParens(rest.find((p) => /[\p{L}\p{N}]/u.test(p)) ?? '');
    if (
      m &&
      rest.length > 0 &&
      (namesIngredient(first) ||
        (/\p{L}/u.test(first.slice(0, Math.max(0, first.search(/[0-9]/u)))) &&
          (!matchesLevain(label) || rest.filter((p) => hasAmount(numberTokens(p))).length >= 2))) &&
      (isMainDoughHeader(label) || isGenericDoughHeader(label) || isBareLevainHeader(label) || isLevainBuildHeader(label) || isComponentHeader(label))
    ) {
      // 떼어 낸 머리글 줄의 자리(heads) — 섹션 머리글이지 레시피 이름이 아니다
      heads.add(out.length);
      out.push(m[1], line.slice(m[0].length));
    } else {
      out.push(line);
    }
  }
  return out;
}

/** 이름 뒤에 번호를 띄어 쓰고 양을 적은 줄 — 1: 이름(머리 기호 포함), 2: 번호 ("Water 1 375 g", "Eau 2 25 g") */
const INDEXED_NAME = /^([^\p{L}\p{N}]{0,8}\p{L}[\p{L}'’]*(?:[ \t]\p{L}[\p{L}'’]*){0,3})[ \t]{1,3}([1-9])(?=[ \t]{1,3}[0-9])/u;
/** 라벨 뒤에 재료를 이어 쓴 줄 — 1: 라벨, 2: 쌍점 뒤의 글, 3: 괄호 속의 글 (parseRecipeText의 labelled) */
const LABELLED = /^([^:0-9()]{1,40}?)[ \t]*(?:(?:\([^()]*\)[ \t]*)?:[ \t]*(.+)|\(([^()]+)\)[ \t]*(?:[,;.][^0-9]*)?)$/u;
/** 줄표로 가른 라벨 — 1: 라벨, 2: 뒤의 글. 붙임표는 앞뒤를 띄운 것만 */
const DASH_LABELLED = /^([^:0-9()–—-]{1,40}?)[ \t]*(?:\([^()]*\)[ \t]*)?(?:[–—]|(?<=[ \t])-(?=[ \t]))[ \t]*(.+)$/u;
/** 하루 안의 때 — "아침", "전날 밤", "Morning", "Le soir" */
const DAY_PART = String.raw`(?:(?:(?:전날|당일|다음[ \t]?날)[ \t]*)?(?:아침|저녁|밤|낮|새벽|점심)|전날|당일|(?:(?:the|this|next)[ \t]+)?(?:morning|afternoon|evening|night)|tonight|(?:(?:le|la|ce)[ \t]+)?(?:matin|midi|après-midi|soir|nuit|veille|lendemain))(?![\p{L}\p{N}])`;
/**
 * 라벨 머리의 요일·날·때 — "금", "금요일", "Fri", "Saturday", "Ven.", "J1", "Sat morning", "토요일 저녁", "아침", "Le matin" (시각은
 * stripDurations가, "Day 1"·"D-1"·"1일차"는 STEP_LEAD가 먼저 걷는다)
 */
const SCHEDULE_LABEL = new RegExp(
  String.raw`^(?:(?:[월화수목금토일](?:요일)?|mon(?:day)?|tue(?:s(?:day)?)?|wed(?:nesday)?|thu(?:r(?:s(?:day)?)?)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?|lun(?:di)?|mar(?:di)?|mer(?:credi)?|jeu(?:di)?|ven(?:dredi)?|sam(?:edi)?|dim(?:anche)?|[DJ][ \t]?[0-9]{1,2})(?![\p{L}\p{N}])\.?(?:(?:[ \t]*,[ \t]*|[ \t]+)${DAY_PART})?|${DAY_PART})[ \t]*(?:[,:：–—-][ \t]*)?`,
  'iu',
);
/**
 * 일정 머리(요일·날·때)를 뗀 라벨 줄 — 뒤에 세 낱말까지의 반죽·르방 라벨이 이어질 때만 ("금  반죽: …"(시각을 걷은 "금 20:00 반죽:
 * …"), "Sat morning dough: …", "Morning: dough: …", "J1  pâte : …"; "Sunday bread: …"·"Dim sum dough: …"·"Morning: 600g flour"와,
 * 머리를 떼야 짧은 르방 라벨이 되는 제목 "Mon pain au levain du dimanche: …"는 그대로)
 */
function unscheduledLine(line: string): string {
  const lead = stripLeadingSymbols(line);
  const m = SCHEDULE_LABEL.exec(lead);
  if (!m) return line;
  const rest = lead.slice(m[0].length);
  const head = (LABELLED.exec(rest) ?? DASH_LABELLED.exec(rest))?.[1].trim() ?? '';
  return (head.match(/[\p{L}\p{N}]+/gu) ?? []).length <= 3 &&
    (isMainDoughHeader(head) || isGenericDoughHeader(head) || isBareLevainHeader(head) || isLevainBuildHeader(head))
    ? rest
    : line;
}

/** 양만 적힌 줄 — "500g", "450 grams", "- 350" (수 뒤의 공백은 BLANKS) */
const AMOUNT_ONLY = new RegExp(
  String.raw`^[^\p{L}\p{N}]*[0-9]+(?:[.,][0-9]+)?${BLANKS}(?:${MASS_UNITS})?[^\p{L}\p{N}]*$`,
  'iu',
);

/** %뿐인 줄 — "70%", "(2 %)" */
const PERCENT_ONLY = /^[^\p{L}\p{N}]*[0-9]+(?:[.,][0-9]+)?[ \t]*%[^\p{L}\p{N}]*$/u;
/** 양 뒤에 덧붙인 % — "(100%)", "70 %" */
const PERCENT_NOTE = /\(?(?<![0-9.,])[0-9]+(?:[.,][0-9]+)?[ \t]*%[ \t]*\)?/gu;

/**
 * 이름과 양이 줄마다 갈린 표(칸마다 줄이 나뉜 붙여넣기·사진 인식)를 한 줄씩 잇는다 — 이름 줄과 양 줄이 번갈아 세 쌍
 * 이상이거나("강력분 / 500g / 물 / 350g / …"), 이름 n줄과 양 n줄이 묶음으로 갈렸을 때만(n ≥ 3, 열 단위로 읽힌 표).
 * 재료 목록에서만 잇는다 — 양이 두 줄 넘게 나온 뒤의 만드는 법 머리글부터는 그대로 둔다 (번호와 단계가 줄마다 갈린
 * "만드는 법 / 1 / 재료 섞기 / 2 / 휴지"는 표가 아니다)
 */
function pairLines(lines: string[]): string[] {
  // A: 양만 적힌 줄, N: 이름 줄, n: 양은 없지만 길거나 수가 섞인 글, x: 그 밖(양이 적힌 재료 줄·머리글), _: 빈 줄·꾸밈 줄,
  // P: %뿐인 줄 — 바로 곁(빈 줄은 건너)에 양만 적힌 줄이 있으면 칸마다 줄이 나뉜 표의 % 열이라 꾸밈 줄처럼 건너 보고("Flour / 100% /
  // 500g"), 없으면 그 %가 이름의 양이다 ("Water / 75% / Salt / 2%")
  const kind = (l: string): string => {
    const t = l.trim();
    if (!/[\p{L}\p{N}]/u.test(t)) return '_';
    // %뿐인 줄("70%")은 아래에서 가린다 (P)
    if (PERCENT_ONLY.test(t)) return 'P';
    // 양 뒤에 %를 덧붙인 줄("500g (100%)")도 양만 적힌 줄이다
    if (AMOUNT_ONLY.test(t) || AMOUNT_ONLY.test(t.replace(PERCENT_NOTE, ' '))) return 'A';
    // 재료·반죽 머리글("Ingredients", "재료", "Final dough")은 양의 이름이 아니다 ("본반죽 물"·"물 (본반죽)"은 이름이다)
    if (isGenericDoughHeader(cleanTitle(t))) return 'x';
    // 괄호 속 메모·온도·%("Bread flour (12.7% protein)", "Water (90°F)", "Whole wheat 20%")와 밀가루 등급 "00"은 양이 아니다
    // 이름 줄 앞의 번호("1. Flour")는 양이 아니다
    const outer = outsideParens(stripTemperatures(t.replace(LIST_MARKER, '')));
    const tokens = numberTokens(outer);
    if (!/\p{L}/u.test(outer) || tokens.some((k) => k.kind === 'mass' || k.kind === 'measure')) return 'x';
    // 이름 줄 — 양이 없고("T45"의 숫자는 이름이다) 괄호 밖 낱말이 다섯 개까지
    return tokens.every((k) => k.kind === 'pct' || k.value === 0) && (outer.match(/\p{L}+/gu) ?? []).length <= 5 ? 'N' : 'n';
  };
  // 빈 줄을 뺀 줄 번호와 종류 — 재료 목록의 끝(양이 두 줄 넘게 나온 뒤의 만드는 법 머리글)까지만
  const at: number[] = [];
  let kinds = '';
  let amounts = 0;
  const all = lines.map(kind);
  // 빈 줄·꾸밈 줄을 건너 바로 앞의 줄 종류 — 앞에서부터 한 번만 훑는다
  let before = '_';
  const prior = all.map((k) => {
    const seen = before;
    if (k !== '_') before = k;
    return seen;
  });
  let after = '_';
  for (let i = all.length - 1; i >= 0; i--) {
    const k = all[i];
    if (k === 'P') all[i] = prior[i] === 'A' || after === 'A' ? '_' : 'A';
    if (k !== '_') after = k;
  }
  for (const [i, l] of lines.entries()) {
    const k = all[i];
    if (k === '_') continue;
    if (k === 'N' && amounts >= 2 && isMethodHeader(cleanTitle(l)) && !isPrepHeader(l)) break;
    if (k === 'A' || hasAmount(numberTokens(l))) amounts += 1;
    at.push(i);
    kinds += k;
  }
  const merged = new Map<number, string>();
  const dropped = new Set<number>();
  const join = (nameAt: number, amountAt: number, first: number) => {
    merged.set(first, `${lines[nameAt].trim()} ${lines[amountAt].trim()}`);
    dropped.add(first === nameAt ? amountAt : nameAt);
  };
  // 번갈아 나오는 구간 (같은 종류가 이어지는 곳에서 끊는다 — 앞의 이름 줄은 제목·머리글)
  const stretches: { base: number; part: string }[] = [];
  // 이름과 양의 수가 같은 구간이 그 글의 순서를 정한다 — 이름이 앞('N', "강력분 / 500g")인지 양이 앞('A', "500 g / bread flour")인지
  const votes = { N: 0, A: 0 };
  for (const m of kinds.matchAll(/[NA]{6,}/gu)) {
    const run = m[0];
    const start = m.index;
    const columns = /^(N*)(A{3,})(N*)$/u.exec(run);
    if (columns) {
      const [n, a, after] = [columns[1].length, columns[2].length, columns[3].length];
      if (after === 0 && n >= a) {
        // 이름 n줄 + 양 n줄 — 양 줄 수만큼 바로 앞의 이름 줄과 짝짓는다 (그 앞의 줄은 제목·머리글)
        for (let k = 0; k < a; k++) join(at[start + n - a + k], at[start + n + k], at[start + n - a + k]);
      } else if (after === a && n < 3) {
        // 양 n줄 + 이름 n줄(사진 인식이 양 칸을 먼저 읽었다) — 줄 수가 같을 때만. 앞의 한두 줄은 제목·머리글
        for (let k = 0; k < a; k++) join(at[start + n + a + k], at[start + n + k], at[start + n + k]);
      }
      continue;
    }
    for (const stretch of run.matchAll(/N?(?:AN)+A?/gu)) {
      const part = stretch[0];
      if (part.length % 2 === 0) votes[part[0] as 'N' | 'A'] += 1;
      if (part.length >= 6) stretches.push({ base: start + stretch.index, part });
    }
  }
  const settled = votes.N > votes.A ? 'N' : votes.A > votes.N ? 'A' : null;
  for (let { base, part } of stretches) {
    // 짝의 첫 줄 — 이름과 양의 수가 다른 구간은 한 줄이 짝 없이 남으므로 어느 쪽이 앞인지 정해야 한다
    let lead = part[0];
    if (part.length % 2 === 1 && part[0] === 'N') {
      // 이름으로 시작해 이름으로 끝난다 — 한 줄이 짝 없이 남는다. 두 가지로 이어 보아 소금이 밀가루의 5%를 넘지 않는 쪽이 하나뿐이면
      // 그쪽이다 ("소금빵 / 300g / 강력분 / 200g / 물 / 5g / 소금 / 4g / 이스트"는 양이 앞이고 첫 줄이 제목이다). 가릴 수 없으면: 첫
      // 줄이 빈 줄로 떨어져 있거나("제목 / (빈 줄) / 300 g / rye flour / …") 목록이 재료 이름으로 끝나면("Rye bread / 500g / rye
      // flour / … / 100g / starter" — 재료 목록은 양 없는 재료 이름으로 끝나지 않는다) 첫 줄이 제목이다
      const sound = (first: 'N' | 'A'): boolean | null => {
        let [flour, salt] = [0, 0];
        for (let k = first === 'N' ? 0 : 1; k + 1 < part.length; k += 2) {
          const [name, amount] = first === 'N' ? [at[base + k], at[base + k + 1]] : [at[base + k + 1], at[base + k]];
          const kind = ingredientKind(lines[name]);
          const grams = pickGrams(lines[amount]) ?? 0;
          if (kind === 'flour') flour += grams;
          else if (kind === 'salt') salt += grams;
        }
        return salt === 0 ? null : flour > 0 && salt <= flour * 0.05;
      };
      const [named, amounted] = [sound('N'), sound('A')];
      const titled = at[base + 1] - at[base] > 1 || ingredientKind(lines[at[base + part.length - 1]]) !== null;
      lead = settled ?? (named !== amounted && (named === true || amounted === true) ? (named === true ? 'N' : 'A') : titled ? 'A' : 'N');
    } else if (part.length % 2 === 1) {
      // 양으로 시작해 양으로 끝난다 — 이름 없는 양이 어느 쪽 끝인지는 바로 옆의 양 없는 글("Type 55 flour", 긴 이름)이 알려 준다:
      // 앞에만 있으면 그 줄이 첫 양의 이름이고, 뒤에만 있으면 마지막 양의 이름이다
      const [before, after] = [kinds[base - 1] === 'n', kinds[base + part.length] === 'n'];
      if (before !== after && settled !== (before ? 'A' : 'N')) {
        lead = before ? 'N' : 'A';
        part = before ? `N${part}` : `${part}N`;
        if (before) base -= 1;
      } else if (settled !== null) {
        lead = settled;
      } else if (base > 0) {
        // 알 수 없으면 잇지 않는다 — 글의 첫 줄부터 양이면 양이 앞이다
        continue;
      }
    }
    for (let k = part[0] === lead ? 0 : 1; k + 1 < part.length; k += 2) {
      const [x, y] = [at[base + k], at[base + k + 1]];
      if (lead === 'N') join(x, y, x);
      else join(y, x, x);
    }
  }
  return merged.size === 0 ? lines : lines.flatMap((l, i) => (dropped.has(i) ? [] : [merged.get(i) ?? l]));
}

// ── 섹션 헤더 ───────────────────────────────────────────────────────

/** 르방을 먹이는 단계를 가리키는 낱말 — 머리글("스타터 리프레시", "Rafraîchi du levain")과 빌드의 다음 단계("2차 피딩") */
const BUILD_WORDS = /빌드|build|리프레[시쉬]|refresh|rafra[iî]ch|키우기|밥[ \t]?주기|먹이[ \t]?주기|피딩/iu;
/**
 * 먹이를 준다는 동사 — 조리 문장에도 흔해서("Feed your starter the night before.") 낱말만으로는 머리글이 아니다. 짧은 줄 바로 아래에
 * 빌드의 재료가 따를 때만 르방 머리글처럼 읽는다 ("Feed starter / 20g starter / 50g flour / 50g water", "Starter feed")
 */
const FEED_VERB = /(?<![\p{L}\p{N}])feed(?:ing)?(?![\p{L}\p{N}])/iu;

/** 르방을 먹인다는 말 — "Feed the starter with …", "my starter was fed with …", "Nourrir le levain avec …" */
const FEED_WORD = /(?<![\p{L}\p{N}])(?:feed(?:s|ing)?|fed|refresh(?:e[sd]|ing)?|nourri\p{L}*|rafra[iî]ch\p{L}*)(?![\p{L}\p{N}])|먹이|밥[ \t]?주/iu;

/** 르방 낱말 없이 종을 가리키는 말 — 한 줄 빌드의 조각 "10 g de chef" */
const SEED_WORD = /(?<![\p{L}\p{N}])chef(?![\p{L}\p{N}'’])/iu;

/**
 * 르방 머리글에 덧붙인, 그 빌드로 만드는 양 — "- makes 120g", "(makes 120g)", "120g 만들기" (공백 뒤 자리에서는 시작하지 않는다 — FOLD_TAIL과
 * 같다. 수의 한가운데에서도 시작하지 않는다 — 가장 왼쪽 맞춤은 그대로이고, 수가 길게 이어진 줄을 자리마다 다시 훑지 않는다)
 */
const BUILD_YIELD =
  /(?<![ \t])[ \t]*(?:[-–—:,][ \t]*)?\(?(?:makes?|yields?|gives|to[ \t]+make|pour[ \t]+obtenir|donne)[ \t]+(?:(?:about|approx\.?|around|environ)[ \t]+)?[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)\)?(?![\p{L}\p{N}])|(?<![0-9])[0-9]+(?:[.,][0-9]+)?[ \t]?(?:kg|g)[ \t]*(?=만들기)/iu;
/** 머리글 끝의 차례 번호 — "Levain build 1", "Build 2:" */
const HEADING_ORDINAL = /(?<=\p{L})[ \t]+[1-9][ \t]*(?:[:：][ \t]*)?$/u;
/**
 * 르방 머리글에 붙은, 재료의 양이 아닌 수를 뗀다 — 그 빌드로 만드는 양("Levain (100% hydration) - makes 120g", "르방 120g
 * 만들기")과 차례 번호("Levain build 1", "Build 2"; 빌드 낱말이 없는 "Levain 1"은 묶음의 머리(heads — 앞이 빈 줄이고 바로 아래가
 * 무게가 적힌 줄)에서 1~3일 때만: 목록 속의 "Starter 5"는 양이다). 떼고도 양이 남으면 재료 줄이라 그대로 둔다
 */
function buildHeading(line: string, heads: boolean, built: () => boolean): string {
  // 르방·빌드 낱말을 먼저 본다 — 정규식 둘은 긴 줄에서 비싸다 (모두 글만 보는 판정이라 차례가 결과를 바꾸지 않는다)
  if (!(matchesLevain(line) || BUILD_WORDS.test(line)) || !(BUILD_YIELD.test(line) || HEADING_ORDINAL.test(line))) return line;
  // 만드는 양은 머리글 뒤에 덧붙인 것만 뗀다 ("Makes 100 g levain"은 분량 줄이다) — 아래에 빌드의 재료가 따를 때만이다(built):
  // 재료가 따르지 않으면 그 양이 반죽에 넣는 르방의 양이다 ("르방 150g 만들기 / (빈 줄) / 본반죽 / …")
  const made = built() ? BUILD_YIELD.exec(line) : null;
  let head = made && /\p{L}/u.test(line.slice(0, made.index)) ? line.slice(0, made.index) + line.slice(made.index + made[0].length) : line;
  if ((head.match(/\p{L}+/gu) ?? []).length <= 4 && (BUILD_WORDS.test(head) || (heads && /[1-3][^0-9]*$/u.test(head)))) head = head.replace(HEADING_ORDINAL, '');
  return head !== line && !hasAmount(numberTokens(head)) ? head : line;
}

/** 낱말 뒤에 띄어 쓴 한 자리 번호 — "levain 1", "르방 2 전량" (단위·소수·다른 수가 붙지 않은 것) */
const REFERENCE_ORDINAL = /(?<=\p{L})[ \t]+[1-9](?=[ \t)]|$)/u;

/** 르방 빌드 섹션 헤더 — "르방 만들기", "스타터 리프레시" 등 (숫자 없는 줄) */
function isLevainBuildHeader(line: string): boolean {
  // "르방으로 만드는 깜빠뉴"는 빵 이름이다
  return matchesLevain(line) && (/만들기|(?<!로[ \t]?)만드는/u.test(line) || BUILD_WORDS.test(line));
}

/** 본반죽 섹션 헤더 */
function isMainDoughHeader(line: string): boolean {
  return contains(line, ['본반죽', '본 반죽', '최종반죽', '최종 반죽', 'main dough', 'final dough']);
}

/** 양 없이 르방을 가리키는 줄 — "All of the levain", "르방 전량", "toute la poolish" (머리글이 아니다) */
function isLevainReference(line: string): boolean {
  return matchesLevain(line) && WHOLE_OF.test(line);
}

/**
 * 르방 머리글 — "Levain", "르방", "[스타터]", "For the levain", "르방 (전날 밤)", "Overnight levain", "Stiff sweet levain",
 * "Levain de seigle": 르방 낱말이 든 짧은 줄(괄호 밖 다섯 낱말까지). 레시피 제목("Pain au levain")이나 베이커스 % 줄
 * ("Levain 20%")일 수도 있어, 숫자가 없고 바로 뒤가 재료 줄이며 반죽 머리글이 따로 있을 때만 빌드 섹션으로 본다
 * (parseRecipeText의 isPlainHeader·doughHeaderExists). 르방을 가리키는 줄·조리 문장은 아니다
 */
function isBareLevainHeader(line: string): boolean {
  const outer = stripLeadingSymbols(outsideParens(line));
  return (
    matchesLevain(outer) &&
    (outer.match(/[\p{L}\p{N}]+/gu) ?? []).length <= 5 &&
    // 가리키는 말은 괄호 속에도 온다 — "Levain (all of it)", "르방 (전량)"
    !isLevainReference(line) &&
    !METHOD_LEAD.test(outer) &&
    !isChatty(outer.replace(TRAILING_SYMBOLS, ''))
  );
}

/**
 * 반죽·재료 낱말뿐인 머리글 — "Dough", "For the dough:", "Dough Mix", "반죽", "반죽 만들기", "[반죽 재료]", "재료",
 * "Pour la pâte", "La recette :" (재료가 따르지 않으면 만드는 법 머리글이다 — NOTES_SHAPE). 빌드 섹션을 끝낼 때만 쓴다 (섹션
 * 밖에서는 제목이나 표 머리글이다)
 */
function isGenericDoughHeader(line: string): boolean {
  // 때·차례를 적은 짧은 라벨 뒤의 반죽 낱말도 반죽 머리글이다 — "Morning: dough", "STEP TWO: DOUGH", "아침: 반죽", "Le matin : la pâte"
  const labelled = line.includes(':') || line.includes('：') ? DOUGH_LABEL.exec(line) : null;
  if (labelled && namesDough(line.slice(labelled[0].length)) && !NOTE_LEAD.test(line) && !namesIngredient(labelled[0])) return true;
  const t = outsideParens(line).toLowerCase();
  // 한·영 병기("[반죽 Dough]", "재료 / Ingredients")는 한글 쪽과 로마자 쪽을 따로 본다
  const halves = [t.replace(/[^가-힣]+/gu, ' ').trim(), t.replace(/[^\p{L}\p{N}]+|[가-힣]+/gu, ' ').trim()].filter(
    (h) => h !== '',
  );
  return (
    halves.length > 0 &&
    halves.every((h) =>
      /^(?:(?:for )?(?:the )?(?:main |final |bread )?dough(?: (?:ingredients|mix))?|(?:final |main |dough )?mix|autolyse|for the bread|(?:main )?ingredients|(?:la )?recette|(?:pour )?(?:la )?pâte(?: finale)?|pétri(?:n|ssage)(?: final)?|(?:메인 ?|본 ?|최종 ?|빵 )?반죽(?: ?(?:재료|만들기|하기|배합))?|(?:메인 ?)?도우|(?:본 ?|나머지 ?)?재료)$/u.test(
        h.replace(/ +/gu, ' '),
      ),
    )
  );
}

/** 머리글 앞의 짧은 라벨 — 수 없는 세 낱말까지와 쌍점 ("Morning: ", "Deuxième étape : ") */
const DOUGH_LABEL = /^[^\p{L}\p{N}]*\p{L}[\p{L}'’]*(?:[ \t]+\p{L}[\p{L}'’]*){0,2}[ \t]*[:：][ \t]*(?=\p{L})/u;
/** 반죽에 들어가는 준비물 — 밀가루·물을 미리 익히거나 불린 것 */
const PREP_COMPONENT = /탕종|탕중|유다네|tangzhong|yudane|scald|soaker|roux/iu;
/** 르방 빌드가 아닌 준비 단계 — 탕종·Soaker와 오토리즈 */
const PREP_STAGE = new RegExp(`${PREP_COMPONENT.source}|오토리즈|autoly`, 'iu');
/** 반죽·믹싱 낱말 — "Morning mix", "반죽" */
const DOUGH_WORD = /믹싱|반죽|mix|dough|pâte|pétri/iu;
/**
 * 반죽 낱말이 때·차례를 가리키는 말과 함께 있다 — "반죽 전날 밤", "Night before mixing", "Feed before mixing the dough",
 * "믹싱 직전 한 번 더" (반죽이 아니라 반죽을 기준으로 한 때다) — 이나 전치사·이음말로 끝나 아래 재료로 이어지는 단계의 말이다
 * ("Mix in", "Mix with:", "Mix together with:")
 */
const DOUGH_TIMING =
  /(?<![\p{L}\p{N}])(?:before|after|prior|avant|après)(?![\p{L}\p{N}])|(?<![\p{L}\p{N}])(?:in|into|with|avec|and|et|to)[^\p{L}\p{N}]*$|전날|직전|전에|후에|(?<![가-힣])[전후](?![가-힣])/iu;
/** 반죽을 가리키는 머리글인가 — "Final dough", "본반죽", "Dough", "Final mix", "반죽" (재료 목록의 머리글 "Ingredients"·"재료"는 아니다) */
function namesDough(line: string): boolean {
  return isMainDoughHeader(line) || (isGenericDoughHeader(line) && DOUGH_WORD.test(line));
}

/**
 * 르방 빌드가 아닌 준비 단계·반죽 머리글 — 탕종·오토리즈·Soaker, 반죽·믹싱 낱말("Morning mix", "반죽").
 * 괄호 밖에서 본다 — "2차 리프레시 (반죽 4시간 전)"의 반죽은 때를 가리킨다
 */
function isPrepHeader(line: string): boolean {
  const outer = outsideParens(line);
  return PREP_STAGE.test(outer) || DOUGH_WORD.test(outer);
}

/** 재료 목록 뒤의 덧붙임 머리글 — "Notes", "Baker's notes", "Tips:", "La recette :", "Nutrition Facts", "꿀팁", "참고사항", "노트:" (머리글 꼴일 때만) */
const NOTES_SHAPE = headerShape(
  String.raw`notes?|tips?(?: (?:and|&) tricks)?|recette|réalisation|astuces?|nutrition(?:al)?(?: (?:facts|info|information|values))?|(?:valeurs|informations) nutritionnelles|[가-힣]*팁|참고(?: ?사항)?|노트|메모|영양 ?(?:성분|정보)`,
  String.raw`notes?|tips?|astuces?|nutrition(?:al)?(?: (?:facts|info|information|values))?`,
);
function isNotesHeader(line: string): boolean {
  return NOTES_SHAPE.test(headerCore(line));
}

/**
 * 공정(만드는 법) 섹션 헤더 — 이후 줄은 서술부로 보고 파싱을 멈춘다. 괄호 밖에서 본다 ("olive oil, for the bowl (see note)",
 * "Add-ins (see method)"는 재료 줄이다)
 */
function isMethodHeader(line: string): boolean {
  const core = headerCore(line);
  return (
    !matchesLevain(core) &&
    (contains(core, [
      '만드는 법', '만드는법', '방법', '만들기', '순서', '공정', '과정',
      'method', 'instruction', 'direction', 'préparation', 'étapes',
    ]) ||
      containsWord(core, 'steps') ||
      containsWord(core, 'how to') ||
      containsWord(core, 'procedures?') ||
      NOTES_SHAPE.test(core))
  );
}

// ── 파싱 ────────────────────────────────────────────────────────────

export function parseRecipeText(text: string): ParsedRecipeText {
  tokenCache.clear();
  classCache.clear();
  try {
    return parseText(text);
  } finally {
    tokenCache.clear();
    classCache.clear();
  }
}

function parseText(text: string): ParsedRecipeText {
  let name: string | null = null;
  // 앱 배합표 제목 줄에서 읽은 이름과, 그 밖의 이름을 읽은 줄 — 앱이 쓴 이름은 고치지 않고 돌려준다
  let appName: string | null = null;
  let titleLine = -1;
  const flours: Flour[] = [];
  let water = 0;
  let bassinage = 0;
  let salt = 0;
  let levainGrams = 0;
  let levainHydration = 1.0;
  let levainHydrationExplicit = false;
  let levainName: string | null = null;
  let levainLine = '';
  const liquids: Liquid[] = [];
  const yeast: Yeast = { type: 'fresh', grams: 0 };
  const extras: Extra[] = [];
  let matched = 0;
  // 분할 개수 — 분량을 밝힌 표기에서 읽은 것이 나누는 공정에서 읽은 것보다 앞선다
  let statedPieces: number | null = null;
  let dividedPieces: number | null = null;
  let methodStart: number | null = null;

  // 섹션 상태 — 르방 빌드 섹션 재료는 본반죽에 합산하지 않는다
  // aside: 반죽 밖의 구성요소(데치는 물·토핑·필링)나 총배합 표 — 다음 머리글까지 건너뛴다
  type Section = 'main' | 'levainBuild' | 'aside' | 'stopped';
  let section: Section = 'main';
  let inlineEnd = -1;
  let inlineResume: Section = 'main';
  let inlineUntil = Infinity;
  // 머리글로 연 빌드 섹션이 머리글 없이 끝나는 자리 (buildEnd)
  let buildUntil = Infinity;
  // 조리 문장이라 거른 마지막 조각의 자리 (단위 없는 조각)
  let methodSkipped = -1;
  // 반죽 밖 구성요소의 원문 줄 번호 — 노트 앞에 옮겨 적는다 (총배합 표는 옮기지 않는다)
  const asideLines = new Set<number>();
  let asideNoted = false;
  let buildFlour = 0;
  let buildWater = 0;
  let buildTotal = 0;
  // 빌드 섹션에서 컵·스푼으로 적은 르방·밀가루·물 줄을 읽었는가
  let buildMeasured = false;
  // 조리 문장이 아닌 줄(재료 목록)에 적힌 밀가루·물·소금·르방·바시나주와 그 양 — 본반죽과 빌드 섹션을 따로 센다
  type ListedKind = CoreKind | 'bassinage';
  const listedMain = new Map<ListedKind, number[]>();
  const listedBuild = new Map<ListedKind, number[]>();
  // 번호 없이 적은 재료 줄이 있었는가 (섹션별) — 그 뒤의 번호 붙은 줄은 만드는 법의 단계다
  const unnumbered = new Set<Map<ListedKind, number[]>>();
  const record = (listed: Map<ListedKind, number[]>, kind: ListedKind, grams: number, numbered: boolean): void => {
    const known = listed.get(kind);
    if (known) known.push(grams);
    else listed.set(kind, [grams]);
    if (!numbered) unnumbered.add(listed);
  };
  // 단계에 적힌 밀가루·물·소금·르방 가운데 그때까지의 목록이 주지 않은 것 — 글을 다 읽은 뒤에 더할지 가린다
  const pending: { segment: Segment; grams: number; leadPct: number | undefined; percent: number | undefined; kind: ListedKind; at: number }[] = [];
  // 반죽의 수분율을 적은 말("78% hydration", "수분율 75%")의 % — %만 적은 배합에 물이 따로 없으면 물의 %다
  let statedHydration: number | undefined;
  // 밀가루 대비 %만 적은 재료 줄 — 밀가루 합이 정해진 뒤 그램으로 바꾼다
  const rated: { segment: Segment; pct: number }[] = [];
  // 총 밀가루를 적은 줄("Total flour: 1000g", "총 밀가루 1000g")의 양 — 밀가루 줄이 따로 없는 %만 적은 배합의 기준이다
  let flourBasis: { name: string; grams: number } | undefined;
  // 합계를 적은 줄의 수 — 총 물·총 반죽 무게까지 적은 합계 묶음의 총 밀가루는 르방 속 밀가루까지 더한 값이다
  let totalLines = 0;
  // 컵·스푼·낱개로 적은 물·우유·달걀이 있었는가
  let liquidMeasured = false;
  // 빌드 안의 다음 단계 머리글("2차 리프레시", "아침") 바로 뒤 — 앞 단계에 종이 있었으면 그 단계의 첫 르방 줄은
  // 앞 단계에서 넘겨받은 양이다 ("Stir together, then add: / 20g starter"처럼 종을 뒤에 쓴 한 단계 빌드는 아니다)
  let buildStageStart = false;
  let buildSeedSeen = false;
  let buildLevainHydration: number | undefined;
  // 풀리시·비가의 관례 수분율 — 빌드 섹션의 물/밀가루 비가 있으면 그쪽이 먼저다
  let prefermentDefault: number | undefined;
  // 앱 배합표 제목 줄 다음의 첫 재료들은 이름과 무관하게("Manitoba", "Tipo 00") 밀가루 행이다 — 배합표는 밀가루 행
  // 다음에 늘 본반죽 물 행(0 g이어도)을 쓰므로, 물 줄이나 밀가루가 아닌 첫 재료에서 이 구간이 끝난다
  let ficheFlours = true;
  let ficheFlourSeen = false;
  // 소금·르방 행 다음의 % 괄호 행은 이름과 무관하게 액체(수분 표기)·이스트·기타 재료다
  let ficheTail = false;
  // 앱이 쓰는 순서(밀가루 → 물 → 소금 → 르방 → 액체·이스트·기타)일 때만 자리로 읽는다 — 밀가루 행보다 먼저 소금·르방
  // 행이 나오면 손으로 순서를 바꾼 글이라 그 뒤는 낱말 규칙으로 읽는다
  let ficheByPosition = true;

  // 전처리 + 구분자 분할
  const bracketHeads = new Set<number>();
  const rawLines = splitBracketHeads(pairLines(labelColumns(normalizeText(text).split(NEWLINES))), bracketHeads);
  interface Segment {
    text: string;
    hadDuration: boolean;
    lineIndex: number;
    fiche: boolean;
    /**
     * 단계 번호("2단계: …")나 시각("금요일 밤 10시 …", "21:30 …")을 걷어낸 줄 — 일정표·단계 제목일 수 있어, 바로 뒤가 재료일
     * 때만 섹션 머리글이고 만드는 법 머리글로는 보지 않는다 (예전에는 그 수가 남아 머리글이 아니었다)
     */
    timed: boolean;
    /** 줄 머리에 날·단계 표시나 시각이 붙은 일정의 한 줄 ("21:00 르방 빌드", "D-1 22:00 …", "Day 2 – …") */
    scheduled?: boolean;
    /**
     * 조리 문장 — 첫 양보다 앞에 조리 동사가 있거나("Mix leaven into 700g of the water", "After the autolyse, add 100g levain",
     * "Autolyse: flour 500, water 350") 서술문이다("…넣고 섞는다"). 재료 목록의 줄이 아니라 단계라, 목록에 이미 적힌
     * 밀가루·물·소금·르방을 되풀이한 것이면 다시 더하지 않는다 (일정의 한 줄 scheduled, 번호 붙은 단계 step도 같다)
     */
    sentence: boolean;
    /** 서술문(…요/…다로 끝나거나, 이어 쓰는 서술이거나, 여러 문장을 이은 문단) — 단위 없는 수는 양이 아니다 */
    prose: boolean;
    /** 번호를 붙인 줄("1) 밀가루 + 물 380g 오토리즈", "2. 르방 넣기") — 번호 없는 재료 목록 뒤에서는 만드는 법의 단계다 */
    step?: boolean;
    /** 라벨 뒤에 재료를 이어 쓴 줄의 조각 ("Bake day: flour 500, …", "Next day add: 400g bread flour, …") */
    labelled?: boolean;
    /**
     * 끝말이 붙은 단위 없는 한 줄 목록의 조각("강력분 300, 우유 200, 설탕 30, 소금 5, 이스트 3, 버터 30 넣고 반죽해요") —
     * 재료 목록이 아직 없으면 그 줄이 목록이라, 서술문이어도 조각마다 양으로 읽는다
     */
    list?: boolean;
    /** 앱 배합표의 재료 행 — 이름·그램을 자리로 읽은 값 (전처리·구분자 분할을 거치지 않는다) */
    row?: FicheRow;
    /** 한 줄에 쓴 르방 빌드의 머리글("Levain: 20g starter + 40g water + 40g flour")이면 뒤따르는 재료 조각 수 */
    inlineBuild?: number;
    /** 한 줄을 여러 조각으로 나눈 것 가운데 하나 — 조리 동사로 시작하는 양 없는 조각("Mix with 100g flour and 100g water"의 "Mix")은 머리글이 아니다 */
    fragment?: boolean;
    /** 라벨 없이 쓴 먹이 줄(feedLine)에 끼워 넣은 머리 조각 — 원문에 없는 줄이라 섹션 머리글로 세지 않는다 */
    unlabelled?: boolean;
    /** 같은 줄에서 밀가루·물·소금·르방의 양을 적은 문장보다 뒤의 문장에 든 조각 ("…, 20 salt. oh and bake at 250 for 20 lid on") */
    later?: boolean;
  }
  const segments: Segment[] = [];
  let ficheTitleSeen = false;
  // 앱 배합표 제목 줄 앞의 인용·글머리 기호 — null이면 앱 배합표가 아니다
  let appFichePrefix: string | null = null;
  const firstLine = rawLines.findIndex((l) => l.trim() !== '');
  // 무게가 적힌 줄이 이미 나왔는가 — 그 뒤의 줄은 제목이 아니라 재료 목록의 줄이다
  let amountSeen = false;
  // 재료 종류별로 양이 적힌 마지막 줄 — 필요할 때 한 번만 훑는다
  let lastOfKind: Map<string, number> | undefined;
  /**
   * 괄호 속 무게가 그 줄 재료의 양인가 (괄호 밖의 글 outer로 가린다) — 재료 목록이 시작된 뒤의 줄이거나, 아는 재료 이름인데 그
   * 종류의 재료가 아래에 따로 없을 때다 ("Bread flour (1kg for 2 loaves) / Water 700g / …"). 아래에 따로 있으면 재료 낱말이 든
   * 제목이다 ("소금빵 (개당 60g) / 강력분 500g / … / 소금 10g")
   */
  const ownsParen = (lineIndex: number) => (outer: string): boolean => {
    const kind = ingredientKind(outer);
    // 빈 줄 뒤에 온 모르는 이름의 줄은 다른 구성요소의 제목·머리글이다 ("… / (빈 줄) / 파네토네 (500g 틀 2개) / (빈 줄) / [1차 반죽] …",
    // "(빈 줄) / Valeurs nutritionnelles (pour 100 g) / Énergie …") — 재료 줄은 앞 재료 줄에 붙어 있다
    if (amountSeen) return kind !== null || (lineIndex > 0 && rawLines[lineIndex - 1].trim() !== '');
    if (kind === null) return false;
    if (!lastOfKind) {
      lastOfKind = new Map();
      for (const [i, l] of rawLines.entries()) {
        const k = ingredientKind(l);
        if (k !== null && hasAmount(numberTokens(l))) lastOfKind.set(k, i);
      }
    }
    return (lastOfKind.get(kind) ?? -1) <= lineIndex;
  };
  // 양이 적힌 밀가루 줄들 — 필요할 때 한 번만 훑는다
  let flourRows: Set<number> | undefined;
  const flourLines = (): Set<number> => {
    if (!flourRows) {
      flourRows = new Set();
      for (const [i, l] of rawLines.entries()) {
        if (matchesFlour(l) && hasAmount(numberTokens(l))) flourRows.add(i);
      }
    }
    return flourRows;
  };
  /** 그 줄 밖에 양이 적힌 밀가루 줄이 있는가 */
  const flourElsewhere = (lineIndex: number): boolean => flourLines().size > (flourLines().has(lineIndex) ? 1 : 0);
  /**
   * 머리글 바로 아래(빈 줄은 건너)의 묶음이 빌드의 재료인가 — 첫 줄에 양이 적혀 있고, 양이 적힌 줄이 이어지는 동안(빈 줄이나 양 없는
   * 줄 — 다음 머리글 — 까지, 스무 줄까지 본다) 소금이 없다. 르방 빌드에는 소금이 없다: 소금이 든 묶음은 반죽이다
   */
  const buildBelow = (lineIndex: number): boolean => {
    let k = lineIndex + 1;
    while (k < rawLines.length && rawLines[k].trim() === '') k++;
    if (k >= rawLines.length || !hasAmount(numberTokens(rawLines[k]))) return false;
    for (const end = k + 20; k < rawLines.length && k < end && hasAmount(numberTokens(rawLines[k])); k++) {
      if (matchesSalt(rawLines[k])) return false;
    }
    return true;
  };
  // 양이 적힌 밀가루 줄들의 밀가루 양 (줄을 조각으로 나눠 밀가루 조각만 센다) — 필요할 때 한 번만 훑는다
  let flourSum: number | undefined;
  const flourGrams = (): number => {
    if (flourSum === undefined) {
      flourSum = 0;
      for (const i of flourLines()) for (const piece of splitSegments(rawLines[i])) if (ingredientKind(piece) === 'flour') flourSum += pickGrams(piece) ?? 0;
    }
    return flourSum;
  };
  // 소금의 양을 적은 줄 — 소금 조각에 붙은 무게와 스푼·꼬집·%("2 tsp fine salt", "소금 1작은술", "Salt 2%"), 이름이 세 낱말까지인
  // 조각의 맨 수("소금 10")가 양이다 (문장 속의 수 "Add salt after 30 minutes"는 아니다). 필요할 때 한 번만 훑는다.
  // before: 그 줄보다 앞의 줄만 본다
  let saltRows: number[] | undefined;
  const saltElsewhere = (lineIndex: number, before = false): boolean => {
    if (!saltRows) {
      saltRows = [];
      for (const [i, l] of rawLines.entries()) {
        if (!matchesSalt(l)) continue;
        const given = (p: string): boolean =>
          ingredientKind(p) === 'salt' &&
          numberTokens(p).some((t) => t.kind !== 'bare' || (ingredientName(outsideParens(p)).match(/\p{L}+/gu) ?? []).length <= 3);
        if (splitSegments(l).some(given)) saltRows.push(i);
      }
    }
    return saltRows.some((i) => i !== lineIndex && (!before || i < lineIndex));
  };
  // 같은 이름에 번호를 붙여 나눠 적은 줄들("Water 1 375 g" / "Water 2 25 g")의 번호는 양이 아니다 — 이웃 번호의 줄이 있을 때만
  // 번호를 뗀다 ("Farine T65 1 000 g"의 1은 천 단위의 앞자리다). 필요할 때 한 번만 훑는다
  let indexedNames: Set<string> | undefined;
  const indexed = (m: RegExpExecArray): boolean => {
    if (!indexedNames) {
      indexedNames = new Set();
      for (const l of rawLines) {
        const other = INDEXED_NAME.exec(l);
        if (other) indexedNames.add(`${other[1].trim().toLowerCase()} ${other[2]}`);
      }
    }
    // 1번부터 이어진 번호일 때만이다
    const [name, n] = [m[1].trim().toLowerCase(), Number(m[2])];
    for (let k = 1; k <= Math.max(n, 2); k++) if (!indexedNames.has(`${name} ${k}`)) return false;
    return true;
  };
  for (const [lineIndex, rawLine] of rawLines.entries()) {
    const appTitle = APP_FICHE_TITLE.exec(plainSpaces(rawLine));
    if (appTitle) {
      // 배합표를 두 개 붙여넣었으면(원본 + 변환본, 메일의 인용본) 첫 번째만 읽는다
      if (appFichePrefix !== null) break;
      // 앱 배합표 제목은 이름으로만 읽는다. 그 앞의 줄(메모 제목, 메일·대화 머리)은 배합이 아니다
      name = appTitle[2].trim() || null;
      appName = name;
      segments.length = 0;
      statedPieces = null;
      dividedPieces = null;
      appFichePrefix = appTitle[1];
      ficheTitleSeen = true;
      continue;
    }
    const fiche = ficheTitleSeen;
    if (FICHE_TITLE.test(rawLine)) ficheTitleSeen = true;
    const row = appFichePrefix !== null ? ficheRow(rawLine, appFichePrefix) : null;
    if (row) {
      segments.push({ text: row.text, hadDuration: false, lineIndex, fiche, timed: false, sentence: false, prose: false, row });
      continue;
    }
    // "G." "1)" 같은 머리 기호를 먼저 떼야 헤더("1. 재료")를 제대로 거른다
    const numbered = INDEXED_NAME.exec(rawLine);
    const pre = buildHeading(stripNonAmounts(
      stripTemperatures(stripSocialTokens(cleanTitle(numbered && indexed(numbered) ? rawLine.slice(0, numbered[1].length) + rawLine.slice(numbered[0].length) : rawLine))),
      lineIndex === firstLine,
      numberTokens(rawLines[lineIndex + 1] ?? '').some((t) => t.kind === 'mass'),
    ), (rawLines[lineIndex - 1] ?? '').trim() === '' && numberTokens(rawLines[lineIndex + 1] ?? '').some((t) => t.kind === 'mass'), () => buildBelow(lineIndex));
    const served = servings(pre);
    if (served?.stated) statedPieces ??= served.count;
    else if (served) dividedPieces ??= served.count;
    const body = stripYieldLead(pre);
    let line = stripDurations(body);
    // 시간·차수만 남았던 공정 줄("벌크 발효 4시간", "1차 발효")은 제목 후보가 아니다
    const hadDuration = line !== body;

    // 줄 머리의 시각을 걷고 남은 쌍점은 시각에 딸린 것이다 — "오후 9시 : 르방 밥주기 (…)", "21h : rafraîchi du levain (…)"
    if (hadDuration) line = line.replace(/^[ \t]*[:：][ \t]*/u, '');
    // 제목·머리글에 붙은 분량("… (makes 12)", "재료 (1덩이, 약 950g)")의 수는 재료가 아니다
    // 글자·숫자가 없는 꾸밈 줄("━━━━", "---", ".")은 빈 줄이다
    if (!/[\p{L}\p{N}]/u.test(line)) line = '';
    // 재료 줄 바로 아래에 통째로 괄호에 넣어 적은 줄은 그 재료에 붙인 메모다 — "Liquid levain 305 g / (all less 27 g)"
    if (line.startsWith('(') && parenSpans(line)[0]?.[1] === line.length - 1 && ingredientKind(line) === null && hasAmount(numberTokens(rawLines[lineIndex - 1] ?? ''))) {
      line = '';
    }
    const noted = titleYield(
      line,
      lineIndex === firstLine,
      ownsParen(lineIndex),
      // 줄마다 빈 줄을 둔 목록의 첫 재료("바나나 2개 / (빈 줄) / 강력분 300g / (빈 줄) / …")는 제목이 아니다
      lineIndex === firstLine &&
        (((rawLines[lineIndex + 1] ?? '').trim() === '' && !((rawLines[lineIndex + 2] ?? '').trim() !== '' && (rawLines[lineIndex + 3] ?? '').trim() === '' && (rawLines[lineIndex + 4] ?? '').trim() !== '')) ||
          KO_BREAD.test(line)),
    );
    if (noted) {
      line = noted.title;
      statedPieces ??= noted.count;
    }
    amountSeen ||= numberTokens(line).some((t) => t.kind === 'mass');
    // 번호를 붙인 빌드를 가리키는 줄의 번호는 양이 아니다 — "all of levain 1", "르방 1 전량" (수가 그 한 자리뿐일 때)
    if (REFERENCE_ORDINAL.test(line) && isLevainReference(line) && numberTokens(line).length === 1) line = line.replace(REFERENCE_ORDINAL, '');
    // 앞 재료 줄 대신 쓸 수 있다고 따로 적은 줄("or all-purpose flour 500g", "또는 중력분 500g")은 재료가 아니다
    line = amountSeen && ALT_LEAD.test(line) ? '' : dropAlternative(dropLevainReference(dropRemarkClause(line)));
    // 수·시간을 걷어 낸 자리에 남은 겹친 공백은 칸을 벌려 쓴 표가 아니다 — 원문에 겹친 공백이 있을 때만 표로 본다 ("rest 30 then 3
    // folds every 45"에서 "3 folds"를 걷은 자리)
    let pieces = splitSegments(line, SPACED_TABLE.test(rawLine));
    // 영양 정보·평점 줄과 다음번·지난번·조건 메모는 통째로 재료가 아니다 — 쉼표로 나뉜 조각을 하나씩 읽지 않는다
    // 도구를 늘어놓은 줄("Matériel : cocotte 24 cm, banneton 750 g", "도구: 반느통 1kg용, 무쇠냄비 24cm")의 크기도 양이 아니다
    if (isCardLine(line, pieces) || EQUIPMENT_LEAD.test(line) || (amountSeen && REMARK_LEAD.test(stripLeadingSymbols(line)))) {
      line = '';
      pieces = [''];
    }
    // 반죽 위에 얹거나 곁들이라는 단계의 양은 배합이 아니다 — 줄째 노트로 옮긴다. 그 줄의 소금이 그 글의 하나뿐인 소금이면 반죽에
    // 넣는 것이다 ("Sprinkle with 10g salt and 15g water, then squeeze through"; 반죽의 소금이 따로 있으면 위에 뿌리는 소금이다)
    if (
      ASIDE_VERB.test(line.slice(0, Math.max(0, line.search(/[0-9]/u)))) &&
      !(pieces.some((p) => hasAmount(numberTokens(p)) && ingredientKind(p) === 'salt') && !saltElsewhere(lineIndex))
    ) {
      asideLines.add(lineIndex);
      line = '';
      pieces = [''];
    }
    const timed = hasStepLead(rawLine) || hasClock(body);
    const scheduled = hasStepLead(rawLine) || startsWithClock(body);
    const step = NUMBERED_STEP.test(rawLine);
    // 통째로 괄호에 넣은 줄("(All percentages are based on 500g of flour.)")은 괄호 속을 본다
    const sentenceLead = stripLeadingSymbols(/\p{L}/u.test(outsideParens(line)) ? outsideParens(line) : line.replace(/[()]/gu, ' '));
    const prose =
      isChatty(sentenceLead.replace(TRAILING_SYMBOLS, '')) ||
      KO_CLAUSE.test(sentenceLead) ||
      (/[.!?][ \t]+\p{Lu}/u.test(sentenceLead) && (sentenceLead.match(/\p{L}+/gu) ?? []).length >= 10);
    const beforeAmount = sentenceLead.slice(0, Math.max(0, sentenceLead.search(/[0-9]/u)));
    // 양보다 앞의 글이 낱말 둘 이상이고 with·and·avec·et으로 끝나도 문장이다 — "Feed the starter with 50g flour and 50g water"
    // (밀가루·물 같은 재료 이름 뒤의 "Bread flour with 12% protein 500g"는 아니다)
    const sentence =
      prose ||
      STAGE_LABEL_KO.test(sentenceLead) ||
      RESERVE_LEAD.test(sentenceLead) ||
      METHOD_VERB_INSIDE.test(beforeAmount) ||
      BASIS_LEAD.test(beforeAmount) ||
      BASIS_MARK.test(line) ||
      (/\p{L}[ \t]+[\p{L}'’]+[ \t]+(?:with|and|avec|et)[ \t]+$/iu.test(beforeAmount) && [null, 'levain'].includes(ingredientKind(beforeAmount)));
    // 라벨 뒤에 재료를 이어 쓴 줄 — "Levain: 50g starter + 50g flour + 50g water", "르방 밥주기 (스타터 10g + 밀가루 50g + 물 50g)",
    // "Final dough: 900 g flour, 780 g water, …", "데치는 물: 물 2L + 꿀 2큰술". 라벨과 쌍점 사이에는 괄호 메모가 끼기도 하고
    // ("Levain (night before): …", "Levain (1:5:5): …"), 괄호 뒤에 수 없는 말이 붙기도 한다 ("Levain fed (15 g starter, …), peaked")
    // 일정의 요일·때는 라벨이 아니다 — 그 뒤의 반죽·르방 라벨이 라벨이다
    const labelLine = unscheduledLine(line.trim());
    let labelled = LABELLED.exec(labelLine);
    // 때를 적은 라벨 뒤에 르방 빌드의 라벨이 이어지면 그쪽이 라벨이다 — "Night before: levain build (10g starter + …)", "전날 밤: 르방 빌드 (…)"
    const inner = labelled?.[2] !== undefined ? LABELLED.exec(labelled[2]) : null;
    if (inner && isLevainBuildHeader(inner[1])) labelled = inner;
    // 르방 빌드는 쌍점 대신 줄표로도 쓴다 — "Levain build - 10g starter, 50g flour, 50g water", "르방 빌드 — 스타터 25g, …"
    const dashed = labelled ? null : DASH_LABELLED.exec(labelLine);
    // 르방 빌드를 한 문장으로 쓴 글 — "르방은 전날 밤에 스타터 20g에 밀가루 50g, 물 50g 섞어서 실온에 뒀어요"
    // (르방 낱말로 시작하고 종·밀가루·물이 모두 있을 때만)
    const told = prose && /^[^\p{L}\p{N}]*(?:르방|르뱅|levain)/iu.test(line) && /스타터|starter/iu.test(line);
    if (labelled || dashed || told) {
      // 만들라는 말은 라벨이 아니다 — "Make the levain: …", "Make dough: …"
      const label = labelled || dashed ? stripLeadingSymbols((labelled ?? dashed)![1]).trim().replace(/^(?:make|prepare)[ \t]+(?=\p{L})/iu, '') : '르방';
      const items = splitSegments(labelled ? (labelled[2] ?? labelled[3]) : dashed ? dashed[2] : line).filter((p) => hasAmount(numberTokens(p)));
      // 반죽 밖의 구성요소는 배합이 아니다 — 라벨 뒤가 이름 없는 양 하나면("Boiling water: 80g", "Barley malt syrup: 15g",
      // "Icing sugar (20g)") 라벨이 그 재료의 이름인 보통 재료 행이고, 수가 없는 괄호("Topping (optional)")는 머리글에 붙인 메모다
      const ownRow = items.length === 1 && !/\p{L}/u.test(ingredientName(items[0]));
      const remark = labelled?.[3] !== undefined && numberTokens(labelled[3]).length === 0;
      // 소금물 라벨 뒤의 소금이 그 글의 하나뿐인 소금이면 반죽의 소금이다 ("소금물: 소금 10g, 물 25g")
      const brined = BRINE.test(label) && items.some((p) => ingredientKind(p) === 'salt') && !saltElsewhere(lineIndex);
      if (labelled && isAsideHeader(label) && !ownRow && !remark && !brined) {
        asideLines.add(lineIndex);
        continue;
      }
      // 한 줄 빌드의 조각은 르방·밀가루·물뿐이다 — 풀리시·비가·스펀지에는 이스트도 든다 (이스트로 센다). 라벨을 붙여 쓴 빌드는
      // 머리글 아래에 줄마다 적은 빌드처럼 우유·달걀·설탕도 품는다 ("중종: 강력분 350g, 우유 230g, 이스트 4g") — 밀가루가 있고
      // 소금이 없을 때다 (르방 빌드에는 소금이 없다)
      const fed = (p: string): boolean => !matchesLevain(p) && !isYeastLine(p);
      const kinds = items.map(ingredientKind);
      const build =
        (isBareLevainHeader(label) || isLevainBuildHeader(label) || (FEED_VERB.test(label) && matchesLevain(label))) &&
        (items.every((p) => matchesLevain(p) || matchesFlour(p) || matchesWater(p) || isYeastLine(p) || SEED_WORD.test(p))
          ? labelled || dashed
            ? items.some(fed)
            : items.some((p) => fed(p) && matchesFlour(p)) && items.some((p) => fed(p) && matchesWater(p))
          : (labelled !== null || dashed !== null) && kinds.includes('flour') && !kinds.includes('salt') && !items.some((p) => contains(p, BASSINAGE_KEYWORDS)));
      const doughLabel = isMainDoughHeader(label) || isGenericDoughHeader(label);
      if (items.length >= 2 && (build || ((labelled || dashed) && doughLabel))) {
        // 머리글 줄 + 재료 줄들로 읽는다 — 르방 빌드는 그 줄에서 끝난다
        segments.push({ text: label, hadDuration, lineIndex, fiche, timed, scheduled, sentence: false, prose: false, inlineBuild: build ? items.length : undefined });
        // 조리 낱말 라벨("Autolyse: …", "Mix: …") 뒤의 재료는 단계에 적은 양이다
        const stage = METHOD_LEAD.test(label);
        for (const part of items) segments.push({ text: part, hadDuration, lineIndex, fiche, timed, scheduled, sentence: stage, prose: false, step, labelled: true });
        continue;
      }
      // 배합을 한 줄에 다 적은 글의 머리 라벨은 제목이다 — "호두 무화과 깜빠뉴: 강력분 400g, 물 370g, …", "Country loaf: 500g bread
      // flour, …" (두 낱말 이상이고 재료·섹션·조리 낱말이 아니며, 그 줄에 밀가루가 있고 아래에 무게가 적힌 줄이 없다)
      const rest = labelled ? labelled[2] : dashed?.[2];
      if (
        lineIndex === firstLine &&
        name === null &&
        rest !== undefined &&
        !scheduled &&
        items.length >= 2 &&
        (label.match(/\p{L}+/gu) ?? []).length >= 2 &&
        !/[/|,;·]/u.test(label) &&
        ingredientKind(label) === null &&
        !isSectionHeading(label) &&
        !isComponentHeader(label) &&
        !METHOD_VERB_INSIDE.test(label) &&
        items.some((p) => ingredientKind(p) === 'flour') &&
        !rawLines.some((l, i) => i > lineIndex && numberTokens(l).some((t) => t.kind === 'mass'))
      ) {
        name = titleCandidate(label);
        titleLine = lineIndex;
        if (name !== null) {
          line = rest;
          pieces = splitSegments(line);
        }
      }
    }
    // 르방 라벨 뒤에 여러 재료를 이어 썼는데 한 줄 빌드로 읽히지 않은 줄("Sponge: 200g flour, 200g water, 5g yeast, 8g salt")의 첫
    // 조각은 라벨 뒤의 재료다. 조각이 하나뿐인 줄("Levain: 150g whole wheat", "르방: 통밀 100g")은 라벨이 그 재료의 이름이다
    if (pieces.length > 1 && pieces.slice(1).some((p) => hasAmount(numberTokens(p)))) {
      const head = LEVAIN_LABEL.exec(pieces[0]);
      const after = head && matchesLevain(head[0]) ? pieces[0].slice(head[0].length) : '';
      if (hasAmount(numberTokens(after)) && namesIngredient(after) && !matchesLevain(after)) pieces = [after, ...pieces.slice(1)];
    }
    // 앞 조각의 양을 괄호에 풀어 쓴 조각("780g water, divided (730g + 50g)")은 재료가 아니다
    let parts = pieces.filter((part, i, all) => i === 0 || !isBreakdown(all[i - 1], part));
    // 무게 단위 없는 줄 — 조리 동사를 뗀 나머지가 재료면 그 나머지를 읽는다 ("Add levain 100" → "levain 100",
    // "Mix flour 500, water 350, add salt 10"). 굽기 단계로 시작하는 줄은 통째로 조리 문장이다 — 뒤 조각의 물은 스팀용이라
    // ("Preheat oven 250, pour boiling water 200 into tray") 조각으로 나누지 않는다
    if (!numberTokens(line).some((t) => t.kind === 'mass')) {
      const head = stripLeadingSymbols(outsideParens(parts[0]));
      // (지난 일로 적은 굽기도 같다 — "baked 20 lid on / 22 lid off at 450". 뒤 조각이 아는 재료의 양이면 굽기 줄이 아니라 그날의
      // 기록이다: "Baked this morning, 500 flour, 350 water, 10 salt, 100 starter")
      const baked = BAKED_LEAD.test(head) && PAST_METHOD.test(head) && !parts.slice(1).some((p) => ingredientKind(p) !== null && hasOuterAmount(p));
      parts =
        parts.length > 1 && (BAKE_LEAD.test(head) || baked) && methodIngredient(parts[0]) === null
          ? [line]
          : parts.map((p) => methodIngredient(p) ?? p);
    }
    // 라벨 없이 한 줄에 쓴 르방 먹이는 그 줄만의 빌드다 — 르방의 양이 내역의 합 이상이면 그 르방 조각만 읽는다
    let feed = feedLine(parts);
    // 그 글의 밀가루가 이 줄뿐이면 먹이가 아니라 반죽이다 — 수분율 100%의 반죽도 밀가루와 물의 양이 같다 ("500g rye flour, 500g
    // water, 100g starter / Salt 12g")
    if (feed && 'build' in feed && !flourElsewhere(lineIndex)) feed = null;
    // 종의 양을 적지 않은 먹이는 증거가 더 있어야 한다 — 먹인다는 말이 있거나, 앞 단계의 르방을 통째로 가리키거나("1차 르방 전량,
    // 밀가루 50g, 물 50g"), 그 글의 다른 밀가루가 먹이의 두 배 이상이다. 아니면 반죽을 섞는 문장이다 ("Mélanger le levain avec 300g
    // d'eau et 300g de farine / 200g farine")
    if (feed && 'build' in feed && feed.build.length === 2 && !FEED_WORD.test(line) && !WHOLE_OF.test(line)) {
      const fed = pickGrams(feed.build.find((p) => ingredientKind(p) === 'flour') ?? '') ?? 0;
      if (flourGrams() - fed < fed * 2) feed = null;
    }
    if (feed && 'build' in feed) {
      segments.push({ text: '르방', hadDuration, lineIndex, fiche, timed, scheduled, sentence: false, prose: false, inlineBuild: feed.build.length, unlabelled: true });
      for (const part of feed.build) segments.push({ text: part, hadDuration, lineIndex, fiche, timed, scheduled, sentence: false, prose: false });
      continue;
    }
    if (feed) parts = [feed.levain];
    // 이름에 양 하나를 붙인 짧은 조각 가운데 아는 재료가 둘 이상이면 목록으로 읽힌다 ("강력분 300, 우유 200, …, 버터 30 넣고
    // 반죽해요", "강력분 300g 우유 200g … 버터 30g 넣고 반죽해주세요") — 번호를 매긴 단계는 아니고, 무게 단위가 섞인 줄에서는 단위가
    // 붙은 조각만 목록의 조각이다 ("…, 3 coil folds, uncovered 20"의 단위 없는 수는 양이 아니다)
    const weighed = numberTokens(line).some((t) => t.kind === 'mass') || WRITTEN_MASS.test(line);
    const listed =
      prose &&
      parts.filter(
        (q) =>
          !LIST_MARKER.test(q.trim()) &&
          numberTokens(q).filter((t) => t.kind === 'bare' || t.kind === 'mass').length === 1 &&
          (ingredientName(q).match(/\p{L}+/gu) ?? []).length <= 3 &&
          ingredientKind(q) !== null,
      ).length >= 2;
    // 배합을 적은 문장이 끝난 자리 — 그 뒤 문장의 조각은 later다 (조각은 줄에 적힌 차례대로라 앞에서부터 찾는다)
    let listEnd = -1;
    if (parts.length > 1) {
      let at = 0;
      const told = sentences(line);
      for (const [i, sentence] of told.entries()) {
        at = line.indexOf(sentence, at) + sentence.length;
        if (i < told.length - 1 && hasAmount(numberTokens(sentence)) && coreNames(sentence) >= 1) {
          listEnd = at;
          break;
        }
      }
    }
    let from = 0;
    for (const part of parts) {
      const list = listed && (!weighed || WRITTEN_MASS.test(part));
      // 고쳐 쓴 조각("Water 700g + 50g")은 줄에서 찾지 못한다 — 그 뒤로는 찾지 않는다 (긴 줄을 조각마다 끝까지 훑지 않게)
      const at = listEnd < 0 ? -1 : line.indexOf(part.trim(), from);
      if (at >= 0) from = at + part.trim().length;
      else listEnd = -1;
      segments.push({ text: part, hadDuration, lineIndex, fiche, timed, scheduled, sentence, prose, step, list, labelled: labelled !== null || dashed !== null, fragment: parts.length > 1, later: at >= listEnd && listEnd >= 0 && at >= 0 ? true : undefined });
    }
  }

  const addYeast = (line: string, grams: number): void => {
    yeast.grams += grams;
    if (contains(line, ['인스턴트', '드라이', 'instant', 'dry', 'sèche']) || containsWord(line, 'IDY')) yeast.type = 'instant';
  };

  /** 본반죽의 재료 한 줄을 종류에 맞춰 더한다 — leadPct·percent는 르방 줄에 적힌 % (statedLevainHydration) */
  const addToDough = (segment: Segment, grams: number, leadPct: number | undefined, percent: number | undefined): void => {
    const line = segment.text.trim();
    const cls = classText(line);
    const note = waterRatioNote(line);
    const flourCount = flours.length;
    // 서술문으로 쓴 재료 줄의 이름은 양 앞까지다 — 양 뒤의 서술어·메모("넣어주세요", "기준으로 계산하세요")는 이름이 아니다
    const named = segment.prose ? sentenceRowName(line) : null;
    const label = finishName(named ?? rowName(line, segment.fiche), NAME_TRIM, line);
    if (contains(line, BASSINAGE_KEYWORDS)) {
      const clause = bassinageClause(line);
      if (clause) {
        water += clause.water;
        bassinage += clause.bassinage;
      } else {
        bassinage += grams;
      }
    } else if (matchesLevain(cls)) {
      levainGrams += grams;
      levainName = named ?? ingredientName(line);
      levainLine = line;
      const stated = statedLevainHydration(line, leadPct, percent);
      if (stated !== undefined) {
        levainHydration = stated;
        levainHydrationExplicit = true;
      } else {
        const h = prefermentHydration(line);
        if (h !== undefined) prefermentDefault = h;
      }
    } else if (note) {
      // 수분 표기가 이름의 키워드보다 먼저다 — "Yeast water", "코코넛 워터", 수분율을 고친 우유
      liquids.push({
        id: newId(),
        name: finishName(rowName(note.rest, segment.fiche), NAME_TRIM, line),
        grams,
        waterRatio: note.ratio,
      });
    } else if (matchesSalt(cls)) {
      salt += grams;
    } else if (isYeastLine(cls)) {
      addYeast(line, grams);
    } else if (matchesMilk(cls)) {
      liquids.push({
        id: newId(),
        name: label,
        grams,
        waterRatio: LIQUID_PRESETS.milk.waterRatio,
      });
    } else if (matchesEgg(cls)) {
      liquids.push({
        id: newId(),
        name: label,
        grams,
        waterRatio: LIQUID_PRESETS.egg.waterRatio,
      });
    } else if (matchesWater(cls)) {
      water += grams;
    } else if (matchesFlour(cls) || (segment.fiche && ficheFlours)) {
      flours.push({ id: newId(), name: label, grams });
      // % 열을 지운 배합표의 밀가루 행도 밀가루 구간을 연 것이다
      if (segment.row) ficheFlourSeen = true;
    } else {
      extras.push({ id: newId(), name: label, grams });
    }
    if (flours.length === flourCount) ficheFlours = false;
  };

  // ── 섹션 머리글 판정 (미리 보기와 본 루프가 같은 기준을 쓴다)
  /** 줄의 판정은 한 번만 한다 — 섹션 미리 보기가 같은 줄을 되풀이해 물어도 글 길이의 제곱이 걸리지 않게 */
  const once = (test: (seg: Segment) => boolean): ((seg: Segment) => boolean) => {
    const known = new Map<Segment, boolean>();
    return (seg) => {
      let result = known.get(seg);
      if (result === undefined) known.set(seg, (result = test(seg)));
      return result;
    };
  };
  /**
   * 숫자 없는 머리글 줄인가 — 양이 없고 괄호 밖에 수·단위가 없다 ("Levain 20%"·"계란 2개"는 아니다).
   * 본반죽 머리글은 분량 표기가 붙어도 머리글이다 ("Final dough - 2 loaves")
   */
  const isPlainHeader = once((seg) => {
    if (seg.row || (seg.fragment === true && METHOD_LEAD.test(stripLeadingSymbols(seg.text)))) return false;
    const line = seg.text.trim();
    if (line === '') return false;
    const grams = pickGrams(line);
    if (grams !== undefined && grams > 0) return false;
    const outer = numberTokens(outsideParens(line));
    return outer.length === 0 || (isMainDoughHeader(line) && outer.every((t) => t.kind === 'measure'));
  });
  /** 양이 적힌 재료 줄인가 — 서술문("…넣어 섞는다", "Mix 500g flour …")은 아니다 */
  const isIngredientLine = once((seg) => {
    if (seg.row) return seg.row.grams > 0;
    const line = seg.text.trim();
    if (shouldSkip(line)) return false;
    const grams = pickGrams(line);
    if (grams === undefined || grams <= 0) return false;
    if (isChatty(line.replace(TRAILING_SYMBOLS, ''))) return false;
    return !METHOD_LEAD.test(stripLeadingSymbols(line));
  });
  /** 양이 컵·스푼·낱개로만 적힌 재료 줄인가 ("1 tablespoon mature starter", "2 eggs") */
  const isMeasureLine = (seg: Segment): boolean => {
    const line = seg.text.trim();
    return (
      !seg.row &&
      /\p{L}/u.test(line) &&
      numberTokens(outsideParens(line)).some((t) => t.kind === 'measure') &&
      !shouldSkip(line) &&
      !METHOD_LEAD.test(stripLeadingSymbols(line))
    );
  };
  /**
   * 머리글 바로 다음(빈 줄 건너)이 재료 줄인가 — 공정의 단계 제목("1. 반죽")·서술 속 낱말은 섹션 머리글이 아니다.
   * 양 없이 르방을 가리키는 줄("Final dough / All of the levain / 500 g flour")은 건너 그다음 줄을 본다 — 반죽 머리글 바로
   * 아래의 르방 낱말뿐인 줄("Final mix / Levain / 800g flour")도 그렇다 (재료 머리글 아래의 "Ingredients / Levain / …"은 르방
   * 빌드의 머리글일 수 있어 건너지 않는다). 건너뛴 줄들도 답이 같으므로 함께 기억한다
   */
  const startsKnown: boolean[] = [];
  const startsIngredients = (index: number): boolean => {
    const dough = namesDough(segments[index].text.trim());
    let k = index + 1;
    while (
      k < segments.length &&
      startsKnown[k - 1] === undefined &&
      (segments[k].text.trim() === '' ||
        (isPlainHeader(segments[k]) &&
          (isLevainReference(segments[k].text.trim()) || (dough && k === index + 1 && isBareLevainHeader(segments[k].text.trim())))))
    ) {
      k++;
    }
    // 한 줄에 쓴 먹이("Levain / Mix 40g starter with 80g flour and 80g water")에 끼워 넣은 머리 조각 뒤는 늘 재료다
    const starts =
      startsKnown[k - 1] ??
      (k < segments.length && (segments[k].unlabelled === true || isIngredientLine(segments[k]) || isMeasureLine(segments[k])));
    for (let j = index; j < k; j++) startsKnown[j] = starts;
    return starts;
  };
  /** 바로 앞 줄이 재료 줄인가 — 재료 목록 한가운데의 양 없는 줄("르방 (스타터)")은 섹션 머리글이 아니다 */
  const followsIngredient = (index: number): boolean =>
    index > 0 && segments[index - 1].text.trim() !== '' && isIngredientLine(segments[index - 1]);
  // 자리별로 "그 자리부터 첫 반죽 머리글의 자리"와 "그 자리부터 뒤에 르방이 아닌 밀가루 줄이 있는가" — 빌드 안의 머리글마다 글 끝까지
  // 다시 훑지 않게 필요할 때 한 번만 뒤에서부터 채운다
  let ahead: { dough: number[]; flour: boolean[] } | undefined;
  const lookAhead = (): NonNullable<typeof ahead> => {
    if (ahead) return ahead;
    ahead = { dough: [], flour: [] };
    let [dough, flour] = [-1, false];
    for (let k = segments.length - 1; k >= 0; k--) {
      const t = segments[k].text.trim();
      if (isPlainHeader(segments[k]) && (isMainDoughHeader(t) || isGenericDoughHeader(t))) dough = k;
      flour ||= isIngredientLine(segments[k]) && matchesFlour(t) && !matchesLevain(t);
      ahead.dough[k] = dough;
      ahead.flour[k] = flour;
    }
    return ahead;
  };
  /** from부터 첫 반죽 머리글("Final dough", "본반죽", "Dough")의 자리 (없으면 -1) */
  const laterDoughHeader = (from: number): number => lookAhead().dough[from] ?? -1;
  /** 머리글 아래 묶음(다음 빈 줄까지)의 재료 무게 합 (머리글마다 한 번만 센다) */
  const blockSums = new Map<number, number>();
  const blockGramsAfter = (header: number): number => {
    let sum = blockSums.get(header);
    if (sum !== undefined) return sum;
    let j = header + 1;
    while (j < segments.length && segments[j].text.trim() === '') j++;
    sum = 0;
    for (; j < segments.length && segments[j].text.trim() !== ''; j++) {
      if (isIngredientLine(segments[j])) sum += pickGrams(segments[j].text) ?? 0;
    }
    blockSums.set(header, sum);
    return sum;
  };
  /**
   * 빌드 섹션 안의 다른 머리글(르방 낱말이 없고 바로 뒤가 재료인 줄)에서 빌드가 끝나는가 — 아니면 빌드의 다음 단계다.
   * - 다른 준비 단계·반죽 머리글(탕종·오토리즈·Soaker·"Morning mix"·"Dough day")이면 끝난다. 반죽 낱말이 때를 가리키면
   *   ("2차 리프레시 (반죽 4시간 전)", "반죽 전날 밤", "Night before mixing", "Mix in") 아래 묶음으로 가린다
   * - 그 아래 묶음(다음 빈 줄이나 다음 머리글까지)에 밀가루·물·르방 말고 다른 재료가 있으면 끝난다 — 먹이 낱말 머리글
   *   ("2차 리프레시", "Second build", "2차 피딩") 아래에서는 소금이 있을 때만
   * - 밀가루·물뿐인 묶음은 머리글이 무엇이든("12시간 후", "Before bed", "다음날 아침") 다음 먹이다. 다만 뒤에 반죽 머리글이
   *   있는데 묶음 뒤로 밀가루가 더 없으면 그 묶음이 반죽의 밀가루이고("Levain … / Morning / 400 g flour / 300 g water /
   *   Dough / 100 g levain / 8 g salt"), 앞 빌드의 다섯 배를 넘으면서 뒤 반죽 묶음보다 가볍지도 않으면 본반죽이다
   */
  const endsBuild = (index: number): boolean => {
    const header = segments[index].text.trim();
    const outer = outsideParens(header);
    if (PREP_STAGE.test(outer) || (DOUGH_WORD.test(outer) && (isGenericDoughHeader(header) || !DOUGH_TIMING.test(outer)))) return true;
    const feedHeader = BUILD_WORDS.test(header) || /먹이|feed|급여/iu.test(header);
    let any = false;
    let levainFirst = false;
    let blockGrams = 0;
    let k = index + 1;
    for (; k < segments.length && segments[k].text.trim() !== ''; k++) {
      if (!isIngredientLine(segments[k])) {
        // 빈 줄 없이 이어 쓴 글의 다음 머리글에서 묶음이 끝난다
        if (any && isPlainHeader(segments[k]) && startsIngredients(k)) break;
        continue;
      }
      const l = segments[k].text;
      if (matchesLevain(l)) {
        if (!any) levainFirst = true;
      } else if (!matchesWater(l) && !matchesFlour(l) && (!feedHeader || matchesSalt(l))) {
        return true;
      }
      blockGrams += pickGrams(l) ?? 0;
      any = true;
    }
    if (!any) return true;
    const dough = laterDoughHeader(k);
    const feedSized = (): boolean => dough >= 0 && blockGrams < blockGramsAfter(dough);
    if (levainFirst || feedHeader) return false;
    if (dough >= 0 && lookAhead().flour[k] !== true) return true;
    return !feedSized();
  };
  /** 머리글 다음 첫 재료가 스타터가 아닌 르방 줄인가 — 앞 단계에서 넘겨받은 르방("1차 르방 50g", "50 g levain from the first build") */
  const carriesLevain = (index: number): boolean => {
    for (let k = index + 1; k < segments.length; k++) {
      const t = segments[k].text;
      if (t.trim() === '') continue;
      return isIngredientLine(segments[k]) && /르방|르뱅|levain|leaven/iu.test(t) && !/스타터|starter/iu.test(t);
    }
    return false;
  };
  const isDoughHeaderAt = (index: number): boolean => {
    const seg = segments[index];
    if (!isPlainHeader(seg) || !startsIngredients(index)) return false;
    const line = seg.text.trim();
    return isMainDoughHeader(line) || (isGenericDoughHeader(line) && listsBelow(index));
  };
  /**
   * 만드는 법 머리글이기도 한 재료 머리글("La recette :")은 바로 아래가 양만 적은 재료 줄일 때만 재료 머리글이다 — 양이 든 조리
   * 문장("Dans un saladier, mélangez la farine et 325 g d'eau.")이 따르면 만드는 법이다
   */
  const listsBelow = (index: number): boolean => {
    if (!isNotesHeader(segments[index].text.trim())) return true;
    let k = index + 1;
    while (k < segments.length && segments[k].text.trim() === '') k++;
    return k < segments.length && isBareRow(segments[k].text, true);
  };
  /**
   * 묶음 사이의 빈 줄 바로 뒤인가 — 줄마다 빈 줄을 둔 글("30g olive oil / (빈 줄) / a few sprigs of rosemary / (빈 줄) / …")의
   * 빈 줄은 묶음의 경계가 아니다: 빈 줄 앞의 두 줄이 붙어 있을 때만 본다
   */
  const afterBreak = (index: number): boolean =>
    index >= 3 && segments[index - 1].text.trim() === '' && segments[index - 2].text.trim() !== '' && segments[index - 3].text.trim() !== '';
  /** 그 줄만 건너뛰는 양 없는 줄 — 쓰임을 밝힌 재료("Rice flour for dusting")와 한 줄 메모("Tip: …")는 섹션 머리글이 아니다 */
  const isRemark = (seg: Segment): boolean => {
    const line = seg.text.trim();
    return NOTE_LEAD.test(line) || (isAsideUse(outsideParens(line)) && !isAsideHeader(line));
  };
  // 재료가 딸린 섹션 머리글 — 마지막 자리와, 그 가운데 마지막 반죽 머리글의 자리
  const sectionHeads = segments.map((g, k) => g.unlabelled !== true && isPlainHeader(g) && !isRemark(g) && startsIngredients(k));
  const lastSection = sectionHeads.lastIndexOf(true);
  let lastDoughHeader = lastSection;
  while (lastDoughHeader >= 0 && !isDoughHeaderAt(lastDoughHeader)) lastDoughHeader--;
  /**
   * 머리글 아래 묶음(다음 섹션 머리글까지)이 본반죽에 아직 없는 밀가루·르방·이스트를 가져오는가 (withSalt면 소금도) — 그렇다면
   * 그 줄은 반죽 밖 섹션의 머리글이 아니라 제목이나 목록 속의 한 줄이다. 뒤에 반죽 머리글이 따로 있으면 그쪽이 반죽이다
   * ("Crumb topping / 50g flour … / Dough / 500g flour …")
   */
  // 자리별로 "그 자리부터 다음 섹션 머리글 전까지 나오는 재료 줄의 종류"와 그 머리글의 자리 — 머리글 꼴의 줄마다 글 끝까지 다시
  // 훑지 않게 필요할 때 뒤에서부터 한 번만 채운다
  let blocks: { kinds: number[]; end: number[] } | undefined;
  const KIND_BITS: Record<string, number> = { flour: 1, levain: 2, yeast: 4, salt: 8 };
  const holdsDough = (index: number, withSalt: boolean): boolean => {
    if (!blocks) {
      blocks = { kinds: [], end: [] };
      let [kinds, end] = [0, segments.length];
      for (let k = segments.length - 1; k >= 0; k--) {
        if (sectionHeads[k]) [kinds, end] = [0, k];
        else if (isIngredientLine(segments[k])) kinds |= KIND_BITS[ingredientKind(segments[k].text) ?? ''] ?? 0;
        blocks.kinds[k] = kinds;
        blocks.end[k] = end;
      }
    }
    const kinds = blocks.kinds[index + 1] ?? 0;
    const unleavened = levainGrams === 0 && buildTotal === 0;
    const found =
      ((kinds & 1) !== 0 && flours.length === 0) ||
      ((kinds & 2) !== 0 && unleavened) ||
      ((kinds & 4) !== 0 && unleavened && yeast.grams === 0) ||
      ((kinds & 8) !== 0 && withSalt && salt === 0);
    return found && lastDoughHeader < (blocks.end[index + 1] ?? segments.length);
  };
  const firstContent = segments.findIndex((g) => g.text.trim() !== '');
  /**
   * 반죽 밖 머리글 꼴의 줄이 섹션을 여는가 — 글의 첫 줄은 뒤에 다른 섹션이 있을 때만 머리글이고(아니면 그 글의 제목이다:
   * "Lemon glaze / 100g icing sugar …"), 그 아래 묶음이 반죽의 밀가루·르방·소금이면 재료 목록 속의 한 줄이다
   * ("… / Egg wash / Salt 10g / Starter 100g" — 소금은 바로 앞이 재료 줄일 때만 본다: "2 tsp salt / (빈 줄) / Topping /
   * 5g flaky salt"의 소금은 토핑이다. 소금물 머리글 아래의 소금은 그 위에 소금의 양을 적은 줄이 없으면 — 스푼으로 적은 것도 양이다 —
   * 늘 반죽의 소금이다)
   */
  const opensAside = (index: number): boolean =>
    (index !== firstContent || lastSection > index) &&
    !holdsDough(index, followsIngredient(index) || (BRINE.test(segments[index].text) && !saltElsewhere(segments[index].lineIndex, true)));
  /**
   * 재료 꼴의 반죽 밖 낱말("시럽", "Egg wash") 아래 묶음이 제 물·우유·달걀을 따로 가졌는가 — 반죽에 이미 액체가 있는데 그 아래
   * 묶음(다음 빈 줄까지)에 적은 양의 액체가 또 나오고 반죽에 아직 없는 밀가루·르방·이스트·소금은 없으면, 그 줄은 목록 속의 한 줄이
   * 아니라 그 묶음의 머리글이다 ("… / 우유 300g / 소금 10g / 이스트 5g / 시럽 / 설탕 50g / 물 50g")
   */
  const ownsLiquid = (index: number): boolean => {
    if (!(water > 0 || liquids.length > 0 || liquidMeasured) || holdsDough(index, true)) return false;
    // 덧바르는 것의 액체는 적다 — 밀가루의 4분의 1을 넘으면 반죽의 액체다 ("… / egg wash / 250g milk / 60g butter")
    let [own, grams] = [false, 0];
    for (let k = index + 1; k < segments.length && segments[k].text.trim() !== '' && !sectionHeads[k]; k++) {
      const kind = isIngredientLine(segments[k]) || isMeasureLine(segments[k]) ? ingredientKind(segments[k].text) : null;
      if (kind !== 'water' && kind !== 'milk' && kind !== 'egg') continue;
      own = true;
      grams += pickGrams(segments[k].text) ?? 0;
    }
    return own && grams <= flours.reduce((a, f) => a + f.grams, 0) / 4;
  };
  /** 바로 윗줄(같은 줄의 앞 조각은 건너 본다)이 르방 머리글인가 — 빈 줄을 건너지는 않는다 */
  const underLevain = (index: number): boolean => {
    let k = index - 1;
    while (k >= 0 && segments[k].lineIndex === segments[index].lineIndex) k--;
    if (k < 0 || segments[k].text.trim() === '') return false;
    // 르방 재료 줄 아래의 수분율은 반죽의 것이다 — 이 수분율은 물을 적지 않은 글에서만 쓰이고, 그런 글에서는 물의 양을 알 길이
    // 이것뿐이다 ("Flour 1000g / Starter 200g / Hydration 58% / Salt 20g")
    for (let j = k; j >= 0 && segments[j].lineIndex === segments[k].lineIndex; j--) {
      if (isPlainHeader(segments[j]) && matchesLevain(segments[j].text)) return true;
    }
    return false;
  };
  /** 반죽 머리글 바로 아래의 줄인가 — 그 아래의 양 없는 르방 줄은 그 반죽에 넣는 르방이다 ("Final dough / Levain / 800g flour / …") */
  const underDough = (index: number): boolean =>
    index > 0 && isPlainHeader(segments[index - 1]) && namesDough(segments[index - 1].text.trim());
  // 자리별로 "그 자리부터 뒤에 밀가루 줄이 있는가"와 "그 자리부터 뒤의 다른 재료(물·소금·르방·이스트가 아닌 것) 가운데 가장 무거운
  // 양", 그리고 첫 밀가루 줄의 자리 — 필요할 때 한 번만 훑는다
  let rest: { flour: boolean[]; other: number[]; first: number } | undefined;
  const doughRows = (): NonNullable<typeof rest> => {
    if (rest) return rest;
    rest = { flour: [], other: [], first: segments.length };
    let [flour, other] = [false, 0];
    for (let k = segments.length - 1; k >= 0; k--) {
      const kind = isIngredientLine(segments[k]) ? ingredientKind(segments[k].text) : 'salt';
      if (kind === 'flour') [flour, rest.first] = [true, k];
      else if (kind === null || kind === 'milk' || kind === 'egg') other = Math.max(other, pickGrams(segments[k].text) ?? 0);
      rest.flour[k] = flour;
      rest.other[k] = other;
    }
    return rest;
  };
  /**
   * 빌드 머리글과 재료 사이에 낀 이끄는 문장의 자리 (없으면 -1) — 머리글 바로 아래의, 수가 없고 쌍점으로 끝나거나 서술문·조리
   * 문장인 한 줄이고 그 바로 아래가 재료 줄이다 ("Step 1: Build your levain / Before bed, mix together in a clean jar: / - 20g
   * of your starter …", "STEP 1. 르방 만들기 / 전날 밤에 아래 재료를 섞어 둡니다. / 스타터 20g …"). 머리글 꼴의 줄은 아니다
   */
  const leadIns = new Map<number, number>();
  const leadIn = (index: number): number => {
    let at = leadIns.get(index);
    if (at !== undefined) return at;
    at = -1;
    let k = index + 1;
    while (k < segments.length && segments[k].text.trim() === '') k++;
    const seg = segments[k];
    const next = segments[k + 1];
    if (seg !== undefined && next !== undefined && !seg.row && seg.lineIndex !== segments[index].lineIndex && next.lineIndex !== seg.lineIndex) {
      const t = seg.text.trim();
      const sentence = endsWithMark(t, ':：') || seg.prose || METHOD_VERB_INSIDE.test(t);
      const heading = isMainDoughHeader(t) || isGenericDoughHeader(t) || isAsideHeader(t) || isComponentHeader(t) || isMethodHeader(t) || isLevainBuildHeader(t) || isBareLevainHeader(t);
      if (sentence && !heading && numberTokens(t).length === 0 && isIngredientLine(next)) at = k;
    }
    leadIns.set(index, at);
    return at;
  };
  /**
   * 빌드 머리글이 연 섹션이 머리글 없이 끝나는 자리 (없으면 Infinity) — 빌드 머리글이 아니면 null.
   * - 일정의 한 줄인 머리글("21:00 르방 빌드", "Step 1: Build the levain")로 연 빌드는 다음 일정 줄("07:00 오토리즈 — 강력분
   *   400g, …")에서 끝난다. 바로 다음이 그런 줄이면("오전 8시 르방 밥주기" 다음 "오후 1시 밀가루 600g …") 재료가 딸리지 않은 줄이다
   * - 르방 빌드에는 소금이 없다. 다음 섹션 머리글 전에 소금 줄이 나올 때: 그 앞에 묶음 사이의 빈 줄이 있으면 거기서 빌드가
   *   끝나고("Levain build / … / (빈 줄) / 1000g flour / … / 20g salt"), 같은 묶음이면 머리글이 아니라 제목이거나("르방 바게트 /
   *   T65 500g / … / 소금 10g") 일정의 한 줄이거나("1. 르방 먹이주기 / 2. 밀가루 500g, 물 350g 섞기 / 3. 르방 100g, 소금 10g 넣기")
   *   그 반죽에 넣는 르방이다 ("Final mix / Levain / 800g flour / 600g water / 20g salt")
   * - 빌드 낱말이 없는 르방 머리글(bare — "Levain", "Poolish", 제목일 수도 있다: "Pain au levain")은 증거가 더 있어야 한다.
   *   빌드는 그 글의 하나뿐인 밀가루를 품지 않는다: 그 묶음 밖에 밀가루가 없으면 제목 아래의 본반죽이다 ("Levain country loaf /
   *   1000g flour / 750g water / 200g levain / (빈 줄) / Final mix / 20g salt / 50g water" — 뒤 섹션에 묶음의 밀가루만큼 무거운
   *   모르는 재료가 있으면 이름을 못 알아본 밀가루로 본다). 반죽 머리글이 없는 글(open)에서는
   *   밀가루와 물이 든 르방·밀가루·물·이스트뿐인 묶음 뒤에, 빈 줄을 두고 제 밀가루와 소금이 든 묶음이 올 때만 빌드다
   *   ("Levain / 20g starter / 100g flour / 100g water / (빈 줄) / 900g flour / 650g water / 20g salt")
   */
  const buildEnd = (index: number, bare: boolean, open: boolean, strict = false): number | null => {
    const header = segments[index];
    let fed = false;
    let broke = -1;
    // 머리글과 재료 사이의 이끄는 문장 한 줄은 건너 본다 (leadIn)
    const lead = leadIn(index);
    // 빌드 낱말 머리글 아래, 재료가 나오기 전의 머리글("르방 만들기 / 재료 / …")을 건넜는가 — 0: 아니다, 1: 붙어 있다, 2: 빈 줄 뒤다
    let through = 0;
    // 문장 속에 무게를 적은 르방·밀가루·물이 있었는가 ("르방 만들기 / 스타터 20g에 밀가루 50g, 물 50g을 섞어 둡니다")
    let told = false;
    // 다음 머리글까지의 재료가 모두 르방·밀가루·물·이스트인가와 그 종류 (빈 줄을 건너서도 센다)
    let plain = true;
    const fedKinds = new Set<string | null>();
    // 빈 줄 전의 묶음에 든 재료 종류 — 르방·밀가루·물·이스트뿐인가(pure)와 밀가루·물이 있는가 — 와 묶음의 밀가루 양
    let pure = true;
    const seen = new Set<string | null>();
    let blockFlour = 0;
    let k = index + 1;
    for (; k < segments.length; k++) {
      const seg = segments[k];
      if (seg.text.trim() === '' || k === lead) continue;
      // 다음 섹션 머리글이나 다음 빌드 머리글부터는 그 머리글이 가린다. 빌드 낱말 머리글 아래, 재료가 나오기 전의 머리글("르방 만들기 /
      // 재료 / 스타터 20g …", "르방 만들기 / 전전날 밤 / 스타터 10g …")은 그 빌드에 딸린 머리글이라(본 루프도 그렇게 읽는다) 그 아래
      // 묶음까지 본다 — 본반죽·반죽 밖 구성요소의 머리글은 아니다
      if (sectionHeads[k] || (isPlainHeader(seg) && isLevainBuildHeader(seg.text))) {
        if (bare || strict || fed || through > 0 || !sectionHeads[k] || isLevainBuildHeader(seg.text) || isMainDoughHeader(seg.text) || isAsideHeader(seg.text.trim())) break;
        through = segments[k - 1].text.trim() === '' ? 2 : 1;
        continue;
      }
      if (header.scheduled && seg.scheduled && seg.lineIndex !== header.lineIndex) return fed ? k : null;
      if (fed && broke < 0 && afterBreak(k)) broke = k;
      if (restatedLines.has(seg.lineIndex)) continue;
      // 빌드의 재료 — 양이 적힌 재료 줄과, 컵·스푼으로 적은 르방·밀가루·물 ("1 tbsp starter"; 소금도 본다). 낱개·분량만 적은 줄
      // ("8 bagels", "2개 분량", "계란 2개")은 빌드의 재료가 아니다
      const row = isIngredientLine(seg);
      if (!row && !isMeasureLine(seg)) {
        if (!told && WRITTEN_MASS.test(seg.text)) told = ['levain', 'flour', 'water'].includes(coreKind(seg.text) ?? '');
        continue;
      }
      const kind = ingredientKind(seg.text);
      if (!row && kind !== 'levain' && kind !== 'flour' && kind !== 'water' && kind !== 'salt') continue;
      if (kind === 'salt') {
        if (broke < 0) return null;
        // 글의 첫 줄에 놓인 빌드 낱말 머리글도 반죽 머리글이 없는 글에서는 제목일 수 있다 ("르방 캉파뉴 만들기 / 강력분 500g / 물
        // 350g / (빈 줄) / 르방 100g / 소금 10g") — 같은 증거가 있어야 빌드다
        const titled = !bare && index === firstContent && !doughHeaderExists;
        return !(open || titled) || (pure && seen.has('flour') && seen.has('water') && doughRows().flour[broke]) ? broke : null;
      }
      if (broke < 0) {
        seen.add(kind);
        pure &&= kind === 'levain' || kind === 'flour' || kind === 'water' || kind === 'yeast';
      }
      if (kind === 'flour') blockFlour += pickGrams(seg.text) ?? 0;
      fedKinds.add(kind);
      plain &&= kind === 'levain' || kind === 'flour' || kind === 'water' || kind === 'yeast';
      fed = true;
    }
    if (open) return null;
    // 재료가 하나도 딸리지 않은 머리글은 빌드를 열지 않는다 — 제목이거나("Levain Bagels / 8 bagels / (빈 줄) / Dough / …") 지나가는
    // 말이다 ("J1 : rafraîchir le levain / J2 : pétrir / …")
    if (!fed && !told) return null;
    // 문장 꼴의 빌드 낱말 줄("Refresh your starter first.")은 그 아래 첫 묶음이 밀가루와 물이 든 르방·밀가루·물·이스트뿐일 때만
    // 빌드다. 빈 줄 뒤의 머리글을 건넌 줄("Rafraîchir le levain la veille / (빈 줄) / Ingrédients / …")은 다음 머리글까지의 재료가
    // 그렇거나, 그 재료 뒤에 반죽 머리글이 따로 올 때만이다 ("스펀지 만들기 / (빈 줄) / 재료 / 강력분 … 우유 … / (빈 줄) / 본반죽 / …")
    // (르방·밀가루·물 말고 다른 재료가 든 묶음은 그 뒤에 반죽 머리글이나, 반죽을 가리키며 재료 목록을 여는 머리글("Step 2: Mix the
    // dough.")이 따로 있어야 한다 — "Build the levain! / 15g starter / 45g flour / 45g water / 8g honey / (빈 줄) / Final dough / …")
    if (strict && !(seen.has('flour') && (pure ? seen.has('water') : lastDoughHeader >= k || (k < segments.length && sectionHeads[k] && startsIngredients(k) && isPrepHeader(segments[k].text))))) return null;
    if (through === 2 && !(plain && fedKinds.has('flour') && fedKinds.has('water')) && !(k < segments.length && isDoughHeaderAt(k))) return null;
    // 묶음에 알아본 밀가루가 없으면 따질 것이 없다
    if (!bare || k >= segments.length || blockFlour === 0) return Infinity;
    const rows = doughRows();
    return rows.first < index || rows.flour[k] || rows.other[k] >= blockFlour ? Infinity : null;
  };
  /** 바로 옆(d: −1 앞, +1 뒤)의 글이 있는 줄의 자리, 묶음의 끝이면 −1 — 줄마다 빈 줄을 둔 목록의 빈 줄 하나는 건너 본다 */
  const beside = (index: number, d: number): number => {
    const blank = (k: number): boolean => segments[k] === undefined || segments[k].text.trim() === '';
    const k = index + d;
    if (!blank(k)) return k;
    return segments[k] !== undefined && !blank(k + d) && blank(k + 2 * d) ? k + d : -1;
  };
  /** 이름 뒤에 양 하나와 서술어·메모가 붙은 줄인가 — 이름은 세 낱말까지, 조리 동사 없이 ("통밀 50g 넣었어요", "Rye flour 50g - dark rye works too!") */
  const remarked = once((seg) => {
    if (seg.row || seg.scheduled === true || perLine.get(seg.lineIndex)!.length !== 1) return false;
    const lead = stripLeadingSymbols(outsideParens(seg.text));
    if (numberTokens(lead).filter((t) => t.kind === 'mass' || t.kind === 'bare').length !== 1 || isBareRow(lead, true)) return false;
    const name = lead.slice(0, Math.max(0, lead.search(NAME_AMOUNT)));
    const words = (name.match(/\p{L}+/gu) ?? []).length;
    return words >= 1 && words <= 3 && !METHOD_VERB_INSIDE.test(name);
  });
  // 그런 줄이 이어진 곳을 건너 처음 만나는 줄의 자리(묶음의 끝이면 −1) — 건넌 줄들도 답이 같으므로 함께 기억한다
  const pastRemarks = { '-1': new Map<number, number>(), '1': new Map<number, number>() };
  const past = (index: number, d: -1 | 1): number => {
    const known = pastRemarks[d];
    const walked: number[] = [];
    let k = index;
    let end: number | undefined;
    while (end === undefined) {
      walked.push(k);
      k = beside(k, d);
      end = k >= 0 && remarked(segments[k]) ? known.get(k) : k;
    }
    for (const w of walked) known.set(w, end);
    return end;
  };
  // 그 자리부터 묶음 끝까지의 줄에 이름이 나오는 밀가루·물·소금·르방 — 뒤에서부터 한 번만 채운다
  const kindsAfter = new Map<number, Set<CoreKind>>();
  const kindsFrom = (index: number): Set<CoreKind> => {
    const walked: number[] = [];
    let k = index;
    while (k >= 0 && !kindsAfter.has(k)) {
      walked.push(k);
      k = beside(k, 1);
    }
    let kinds = k >= 0 ? kindsAfter.get(k)! : new Set<CoreKind>();
    for (const w of walked.reverse()) {
      const kind = coreKind(segments[w].text);
      if (kind !== null && !kinds.has(kind)) kinds = new Set(kinds).add(kind);
      kindsAfter.set(w, kinds);
    }
    return kinds;
  };
  /**
   * 서술어·느낌표가 붙었어도 재료 목록의 한 줄인가 ("T80 100g 섞어 사용", "통밀 50g 넣었어요", "Cool water 250g", "100g whole
   * wheat flour - freshly milled is best!") — 그 줄에 양이 하나뿐이고 양만 적은 재료 줄 둘 사이에 끼어 있다. 사이에 같은 꼴의 줄
   * (remarked)이 더 끼어 있어도 되는데, 그때는 목록에 이미 적힌 양(known)이나 그 합을 되풀이하지 않아야 한다 ("통밀 100g 넣었어요 /
   * 호밀 50g도 넣었어요"). 양만 적은 줄 뒤의 목록 끝 줄(그 사이의 같은 꼴 줄이 목록에 아직 없는 밀가루·물·소금·르방을 적었으면 그 줄들
   * 앞의 줄)도 그렇다 — 문장의 꼴이 아니고(단위에 조사가 붙은 "르방 100g을 물에 풀어", 조리 동사 뒤에 양이 묻힌 "Mix leaven into
   * 300g of the water") 되풀이가 아닐 때다. 단위 없는 끝 줄은 목록이 단위 없이 적혔거나("이스트 3 / 버터 30 넣었어요") 양 뒤가
   * 느낌표·물음표뿐일 때만이고("Walnuts 80!"), 그런 줄은 목록의 첫 줄이어도 된다 ("버터 50! / 강력분 500 / …")
   */
  const isRemarkRow = (index: number, grams: number, known: number[]): boolean => {
    const seg = segments[index];
    const lead = stripLeadingSymbols(outsideParens(seg.text));
    const amounts = numberTokens(lead).filter((t) => t.kind === 'mass' || t.kind === 'bare');
    if (amounts.length !== 1) return false;
    // 양만 적은 재료 줄 ("소금 10g 넣기"는 단계다)
    const row = (k: number): boolean => {
      const other = segments[k];
      return (
        other !== undefined &&
        other.lineIndex !== seg.lineIndex &&
        !other.sentence &&
        other.scheduled !== true &&
        isIngredientLine(other) &&
        isBareRow(other.text, true)
      );
    };
    const [before, after] = [beside(index, -1), beside(index, 1)];
    // 섹션 머리글 바로 아래의 줄도 뒤가 재료 줄이면 그 섹션의 첫 재료다 ("Dough / 1. 300g flour / 2. 100g water")
    if (before >= 0 && sectionHeads[before] && row(after)) return true;
    // 양 뒤가 느낌표·물음표뿐인가
    const decorated = /[!?][ \t!?]*$/u.test(lead) && isBareRow(lead.replace(/(?<![ \t!?])[ \t!?]+$/u, ''), true);
    const [first, last] = [past(index, -1), past(index, 1)];
    // 목록의 첫 줄 — 단위 없이 적은 목록에서만 ("Stage 2 ! / Bread flour 40g"의 첫 줄은 머리글이다)
    if (!row(first)) return before < 0 && decorated && row(last) && !numberTokens(segments[last].text).some((t) => t.kind === 'mass');
    const same = (a: number): boolean => Math.abs(a - grams) < 1e-6;
    const repeats = known.some(same) || (known.length > 1 && same(known.reduce((a, b) => a + b, 0)));
    // 단위 없는 줄은 곁의 줄이 아는 재료의 줄이어야 한다 ("오토리즈 30 / 르방 넣고 5"의 수는 양이 아니다)
    const unitless = amounts[0].kind !== 'mass';
    const named = (k: number): boolean => isBareRow(segments[k].text);
    if (row(last)) return (!unitless || named(first) || named(last)) && ((first === before && last === after) || !repeats);
    if (last >= 0 || (unitless && !named(first))) return false;
    // 목록의 끝 — 뒤에 같은 꼴의 줄이 이어졌으면 그 줄들이 목록에 아직 없는 재료를 적었어야 한다 (아니면 목록 뒤의 단계들이다)
    if (after >= 0) {
      const listed = section === 'levainBuild' ? listedBuild : listedMain;
      const own = coreKind(seg.text);
      if (![...kindsFrom(after)].some((kind) => kind !== own && !listed.has(kind))) return false;
    }
    // 단위 없는 끝 줄 — 조리 동사로 시작한 줄("Add levain 100")은 단계다
    if (unitless && ((!decorated && numberTokens(segments[first].text).some((t) => t.kind === 'mass')) || METHOD_LEAD.test(stripLeadingSymbols(cleanTitle(rawLines[seg.lineIndex]))))) return false;
    if (PARTICLE_MASS.test(lead) || RESERVE_LEAD.test(lead) || BASIS_LEAD.test(lead.slice(0, Math.max(0, lead.search(/[0-9]/u)))) || (METHOD_LEAD.test(lead) && (ADD_LEAD.test(lead) || amountShape(lead).after))) return false;
    return !repeats;
  };
  // 한 줄에 하나씩 적은 재료 목록의 양을 한 줄에 다시 늘어놓은 줄 — 양이 적힌 조각이 모두 밀가루·물·소금·르방이고 저마다 목록의 그
  // 재료 양(또는 그 합)과 같으면 목록을 말로 옮긴 것이다 ("This recipe uses 500g of flour and 350g of water, so …" + 목록)
  const restatedLines = new Set<number>();
  const perLine = new Map<number, Segment[]>();
  for (const g of segments) {
    const group = perLine.get(g.lineIndex);
    if (group) group.push(g);
    else perLine.set(g.lineIndex, [g]);
  }
  if ([...perLine.values()].some((group) => group.length >= 2)) {
    const rows = new Map<CoreKind, number[]>();
    for (const [g, more] of perLine.values()) {
      const kind = more === undefined && !g.row && !g.sentence && g.scheduled !== true && isIngredientLine(g) ? coreKind(g.text) : null;
      if (kind === null) continue;
      const known = rows.get(kind);
      if (known) known.push(pickGrams(g.text)!);
      else rows.set(kind, [pickGrams(g.text)!]);
    }
    for (const [lineIndex, group] of rows.size > 0 ? perLine : []) {
      const items = group.filter((g) => !g.row && (pickGrams(g.text) ?? 0) > 0);
      if (items.length < 2 || group.some((g) => g.inlineBuild !== undefined)) continue;
      const echoes = items.every((g) => {
        const known = rows.get(coreKind(g.text) ?? 'flour');
        const grams = pickGrams(g.text)!;
        const same = (a: number): boolean => Math.abs(a - grams) < 1e-6;
        return coreKind(g.text) !== null && known !== undefined && (known.some(same) || same(known.reduce((a, b) => a + b, 0)));
      });
      if (echoes) restatedLines.add(lineIndex);
    }
  }
  // 줄마다 한 번만 보는 것 — 그 줄의 조각들에 양과 함께 이름이 나오는 밀가루·물·소금·르방
  const kindsOnLine = new Map<number, CoreKind[]>();
  const lineKinds = (lineIndex: number): CoreKind[] => {
    let kinds = kindsOnLine.get(lineIndex);
    if (!kinds) {
      kinds = [];
      for (const g of perLine.get(lineIndex)!) {
        const kind = g.row || (pickGrams(g.text) ?? 0) <= 0 ? null : coreKind(g.text);
        if (kind !== null && !kinds.includes(kind)) kinds.push(kind);
      }
      kindsOnLine.set(lineIndex, kinds);
    }
    return kinds;
  };
  /** 그 줄에 밀가루의 그램이 적혀 있는가 */
  const weighsFlour = (lineIndex: number): boolean => lineKinds(lineIndex).includes('flour');
  // 물을 그램으로 적은 글에서 리터로 적은 물은 반죽의 물이 아닐 수 있다 — 데치는 물·스팀·손에 묻힐 물이다 ("300 g d'eau … / 1 l d'eau +
  // 30 g de bicarbonate", "물 280g … / 물 2L (데치기용)"). 그램으로 적은 물과 더하면 그 글의 밀가루보다 많아질 때만 그렇다 — 르방·탕종의
  // 물만 그램으로 적고 반죽의 물을 리터로 적은 글("Levain: 100g flour, 100g water … / Dough: 1.5kg flour, 1 litre water")은 반죽의
  // 물이다. 밀가루·소금·르방이 함께 적힌 줄은 옮기지 않는다. 그 줄은 함께 적힌 재료까지 통째로 노트로 옮긴다
  const bathLines = new Set<number>();
  if (LITRE_HINT.test(text)) {
    const litres: [Segment, number][] = [];
    let [grams, flour] = [0, 0];
    for (const g of segments) {
      const kind = g.row ? null : coreKind(g.text);
      if (kind === 'flour') flour += pickGrams(g.text) ?? 0;
      if (kind !== 'water') continue;
      const tokens = numberTokens(g.text);
      const litre = LITRE_HINT.test(g.text) ? tokens.find((t) => t.litre) : undefined;
      if (litre) litres.push([g, litre.kind === 'mass' ? litre.value : litre.value * 1000]);
      grams += tokens.filter((t) => t.kind === 'mass' && !t.litre).reduce((a, t) => a + t.value, 0);
    }
    for (const [g, amount] of grams > 0 ? litres : []) {
      if (grams + amount > flour && !lineKinds(g.lineIndex).some((kind) => kind === 'flour' || kind === 'salt' || kind === 'levain')) bathLines.add(g.lineIndex);
    }
  }
  // 밀가루와 물을 모두 르방용이라고 괄호로 밝힌 글("Flour (dough) 900g / Flour (levain) 100g / Water (levain) 100g / Starter 20g")에서는
  // 그 줄들이 르방의 것이다 — 밀가루 하나에만 붙은 꼬리표("T65 (르방용) 900g")는 밀가루 이름일 수 있다
  const tags = new Set(segments.map((g) => (g.row ? null : levainTagged(g.text))));
  const builtInline = tags.has('flour') && tags.has('water');
  // 줄마다 한 번만 보는 것 — 스팀을 가리키는 낱말로 시작하는 줄인가, 양뿐인 줄인가, 바로 윗줄이 양 없는 짧은 재료 이름 줄인가
  const steamLines = new Map<number, boolean>();
  const startsWithSteam = (lineIndex: number): boolean => {
    let steam = steamLines.get(lineIndex);
    if (steam === undefined) steamLines.set(lineIndex, (steam = STEAM_LEAD.test(stripLeadingSymbols(cleanTitle(rawLines[lineIndex])))));
    return steam;
  };
  const amountLines = new Map<number, boolean>();
  const amountOnly = (lineIndex: number): boolean => {
    let bare = amountLines.get(lineIndex);
    // 낱개를 세는 달걀 낱말("1 egg (50g)")은 단위이면서 이름이고, 앱 배합표 행의 꼴("00  500.0 g  (100.0%)")은 이름이 수뿐이어도 재료 행이다
    if (bare === undefined) {
      const raw = rawLines[lineIndex];
      amountLines.set(lineIndex, (bare = !/\p{L}/u.test(raw.replace(EGG_COUNT, '$1').replace(NAME_AMOUNT, '')) && !FICHE_ROW.test(raw)));
    }
    return bare;
  };
  const namedLines = new Map<number, boolean>();
  const underName = (lineIndex: number): boolean => {
    let named = namedLines.get(lineIndex);
    if (named === undefined) {
      const above = lineIndex > 0 ? rawLines[lineIndex - 1] : '';
      named =
        ingredientKind(above) !== null &&
        numberTokens(above).length === 0 &&
        (above.match(/\p{L}+/gu) ?? []).length <= 2 &&
        AMOUNT_ONLY.test(rawLines[lineIndex]);
      namedLines.set(lineIndex, named);
    }
    return named;
  };
  /** 양만 적은 재료 줄인가 (조리 문장·일정의 줄은 아니다) */
  const listRow = (g: Segment): boolean => !g.sentence && g.scheduled !== true && isIngredientLine(g) && isBareRow(g.text);
  /**
   * 문장으로 쓴 재료 목록의 첫 자리 (없으면 -1) — 양만 적은 재료 줄이 글에 하나도 없을 때, 양이 적힌 조각이 모두 문장으로 쓴 재료
   * 줄(isSentenceRow)이고 그런 줄이 셋 이상인 첫 묶음이다 ("강력분 300g 넣어주세요 / 우유 200g 넣어주세요 / …", "우유 200g을 데워요 /
   * 설탕 30g을 넣어요 / …"). 그 뒤의 같은 꼴 묶음은 목록을 따라가는 단계다. 한 번만 센다
   */
  let sentenceList: number | undefined;
  const sentenceListStart = (): number => {
    if (sentenceList !== undefined) return sentenceList;
    sentenceList = -1;
    if (segments.some(listRow)) return sentenceList;
    let [from, rows, rowsOnly] = [0, 0, true];
    // 글 전체에 무게가 적힌 조각이 그런 줄뿐이면 줄 수가 적어도 그 첫 묶음이 목록이다 ("우유 200g을 데워요 / 버터 30g을 녹여요")
    let [first, all] = [-1, true];
    for (let k = 0; k <= segments.length; k++) {
      const g = segments[k];
      if (g === undefined || g.text.trim() === '') {
        if (rowsOnly && rows >= 3) return (sentenceList = from);
        if (rowsOnly && rows >= 1 && first < 0) first = from;
        [from, rows, rowsOnly] = [k + 1, 0, true];
      } else if (WRITTEN_MASS.test(g.text) && hasAmount(numberTokens(g.text))) {
        // 단위 없는 수만 적힌 줄("꿀 20, 달게 먹고 싶으면!")은 목록인지를 가리지 않는다
        if (g.prose && g.scheduled !== true && isSentenceRow(g.text)) rows++;
        else rowsOnly = all = false;
      }
    }
    return (sentenceList = all ? first : -1);
  };
  /** 그 줄이 든 묶음(빈 줄 사이)이 재료 목록인가 — 양만 적은 재료 줄이 있거나 문장으로 쓴 재료 목록이다. 묶음의 첫 자리마다 한 번만 센다 */
  const listBlocks = new Map<number, boolean>();
  let blockStarts: number[] | undefined;
  const inListBlock = (index: number): boolean => {
    if (!blockStarts) {
      blockStarts = [];
      let from = 0;
      for (let k = 0; k < segments.length; k++) {
        blockStarts.push(from);
        if (segments[k].text.trim() === '') from = k + 1;
      }
    }
    const start = blockStarts[index];
    let listed = listBlocks.get(start);
    if (listed === undefined) {
      listed = false;
      for (let k = start; k < segments.length && segments[k].text.trim() !== '' && !listed; k++) listed = listRow(segments[k]);
      listed ||= start === sentenceListStart();
      listBlocks.set(start, listed);
    }
    return listed;
  };
  // 르방이 아닌 줄에서 %가 양보다 앞에 두 번 이상 나오면 그 글의 % 는 베이커스 % 열이다
  const pctColumnFirst =
    segments.filter((g) => {
      if (g.row || matchesLevain(g.text)) return false;
      const tokens = numberTokens(g.text);
      const qty = tokens.findIndex((t) => t.kind === 'mass' || t.kind === 'bare');
      return qty > 0 && tokens.slice(0, qty).some((t) => t.kind === 'pct');
    }).length >= 2;
  // 반죽 머리글이 하나라도 있는가 — 르방 낱말뿐인 머리글("Levain")을 빌드 섹션으로 읽을 조건
  const doughHeaderExists = lastDoughHeader >= 0;
  /**
   * 만드는 법 머리글의 꼴인가 — 공정 낱말의 머리글이고 일정의 줄이 아니다. 바로 뒤가 재료인 준비 단계·반죽 머리글("탕종 만들기",
   * "반죽 만들기")은 만드는 법이 아니라 섹션 머리글이다
   */
  const methodHeaderAt = (index: number): boolean => {
    const line = segments[index].text.trim();
    return !segments[index].timed && isMethodHeader(line) && !((isPrepHeader(line) || isGenericDoughHeader(line)) && startsIngredients(index) && listsBelow(index));
  };
  /**
   * 본반죽 섹션의 만드는 법 머리글인가 — 재료를 둘 이상 읽은 뒤의 공정 머리글이다 (%만 적은 재료 줄도 읽은 재료다: "Flour 500g /
   * Water 70% / Salt 2% / (빈 줄) / Method"). 그 전의 공정 낱말 줄은 제목일 수 있다
   */
  const startsMethod = (index: number): boolean =>
    matched + rated.length >= 2 &&
    methodHeaderAt(index) &&
    // 양만 적은 재료 줄 둘 사이에 붙어 있는 줄("물 350g / 만드는 법은 아래에 / 소금 10g")은 머리글이 아니다
    // (앞뒤 줄이 단위를 쓰는 꼴도 같아야 한다 — 단위를 쓴 목록 뒤의 "1 Mix flour and water"는 번호 붙은 단계다)
    // 아래 줄은 목록을 잇는 줄이어야 한다 — 밀가루·물·소금·르방이면 목록에 아직 없는 것이고, 다른 재료면 이름이 세 낱말까지다.
    // 이미 적힌 재료를 다시 말하거나 말이 긴 줄("Method / 100g starter dissolved in the water", "Notes / 20g honey makes it
    // softer")은 만드는 법·메모의 첫 줄이다
    !(
      followsIngredient(index) &&
      segments[index + 1] !== undefined &&
      isIngredientLine(segments[index + 1]) &&
      isBareRow(segments[index + 1].text, true) &&
      WRITTEN_MASS.test(segments[index + 1].text) === WRITTEN_MASS.test(segments[index - 1].text) &&
      [coreKind(segments[index + 1].text)].some((kind) =>
        kind !== null ? !listedMain.has(kind) : (ingredientName(outsideParens(segments[index + 1].text)).match(/\p{L}+/gu) ?? []).length <= 3,
      )
    );
  /**
   * 만드는 법 머리글 다음의 섹션 — 거기서 멈춘다. 섹션 사이의 메모 묶음은 멈추지 않고 다음 섹션 머리글까지 노트로 옮긴다: 뒤에 반죽
   * 머리글이 있는 Notes 머리글("Levain … / Notes / … / Dough …")과, 재료를 둘 이상 읽기 전에 반죽 밖 섹션에서 만난 만드는 법
   * ("Topping / … / Method / … / Dough / …" — 반죽이 아직 뒤에 있을 수 있다)
   */
  const methodSection = (index: number): Section => {
    const segment = segments[index];
    if (matched + rated.length < 2 || (isNotesHeader(segment.text.trim()) && lastDoughHeader > index)) {
      asideNoted = true;
      asideLines.add(segment.lineIndex);
      return 'aside';
    }
    methodStart = segment.lineIndex;
    return 'stopped';
  };

  for (const [index, segment] of segments.entries()) {
    const line = segment.text.trim();
    if (section === 'stopped') continue;
    // 한 줄에 쓴 르방 빌드 — 그 줄의 재료만 빌드이고, 끝나면 앞의 섹션으로 돌아간다
    if (inlineEnd >= 0 && index > inlineEnd) {
      section = inlineResume;
      buildUntil = inlineUntil;
      inlineEnd = -1;
    }
    if (segment.inlineBuild !== undefined) {
      if (inlineEnd < 0) [inlineResume, inlineUntil] = [section, buildUntil];
      inlineEnd = index + segment.inlineBuild;
      section = 'levainBuild';
      buildUntil = Infinity;
      continue;
    }
    // 재료가 하나라도 읽힌 빌드 섹션 안인가 — 컵·스푼으로만 적은 빌드의 재료도 읽힌 것이다 ("Levain / 1 tbsp starter / 1/2 cup
    // flour / 1/4 cup water / (빈 줄) / Dough / …")
    const inBuild = section === 'levainBuild' && (buildTotal > 0 || buildMeasured);
    if (segment.row && ficheByPosition) {
      // 앱 배합표 행은 자리로 읽는다 — 이름에 다른 종류의 낱말이 있어도("아몬드가루", "토핑 소금", "Baker's flour")
      // 밀가루 구간에서는 밀가루, 소금·르방 행 뒤에서는 기타 재료다. 수분 표기 행은 어디서나 액체, 이스트 라벨은 이스트
      const { name: label, grams: rowGrams, pct } = segment.row;
      if (isLevainBreakdownRow(line)) continue;
      const ratio = pct ? waterRatioNote(line) : null;
      const rowHydration = pct ? ficheLevainHydration(label) : null;
      const saltRow = pct && FICHE_SALT_LABEL.test(label);
      if (ratio || (pct && isFicheYeastLabel(label))) {
        if (rowGrams > 0) {
          if (ratio) {
            liquids.push({ id: newId(), name: label, grams: rowGrams, waterRatio: ratio.ratio });
          } else {
            yeast.grams += rowGrams;
            if (contains(label, ['인스턴트', '드라이', 'instant', 'dry'])) yeast.type = 'instant';
          }
          matched += 1;
        }
        continue;
      }
      if ((rowHydration !== null || saltRow) && !ficheFlourSeen) {
        ficheByPosition = false;
      } else if (rowHydration !== null) {
        // 르방 행 — 수분율은 행 이름에 적힌 그대로다 (30~150% 밖이어도, 타입 낱말과 어긋나도)
        ficheFlours = false;
        ficheTail = true;
        levainHydration = rowHydration;
        levainHydrationExplicit = true;
        if (rowGrams > 0) {
          levainGrams += rowGrams;
          record(listedMain, 'levain', rowGrams, false);
          matched += 1;
        }
        continue;
      } else if (saltRow) {
        // 소금 행은 아래 일반 규칙으로 읽고, 그 뒤는 꼬리 구간이다
        ficheFlours = false;
        ficheTail = true;
      } else if (pct && (ficheFlours || ficheTail)) {
        if (ficheFlours) ficheFlourSeen = true;
        if (rowGrams > 0) {
          (ficheFlours ? flours : extras).push({ id: newId(), name: label, grams: rowGrams });
          if (ficheFlours) record(listedMain, 'flour', rowGrams, false);
          matched += 1;
        }
        continue;
      }
    }
    // 빌드 섹션을 끝내는 재료 머리글("재료", "Ingredients")은 표 머리글 거르기보다 먼저 본다 —
    // 빌드 재료가 나오기 전의 "르방 만들기 / 재료"는 빌드의 머리글이다
    if (inBuild && isDoughHeaderAt(index)) {
      section = 'main';
      continue;
    }
    if (isPlainHeader(segment)) {
      // 반죽 밖의 구성요소("Water bath", "토핑")와, 최종 반죽 표가 따로 있는 총배합 표("Overall formula")는 건너뛴다.
      // 최종 반죽 표는 재료 줄이 딸린 반죽 머리글이다 (총배합 표의 앞에 있든 뒤에 있든) — 공정의 단계 제목("Autolyse", "3. Mix", "1. 반죽")뿐이면 총배합 표가 그 글의
      // 배합이다 (표 머리글은 레시피 이름이 아니다)
      // 재료 줄 바로 아래에 꾸밈 없이 적힌 재료 꼴의 낱말("… / 50g sugar / egg wash / 250g milk")은 그 줄만 건너뛴다 — 쌍점·괄호
      // 꾸밈이나 빈 줄이 있어야 섹션 머리글이다
      const item = isAsideHeader(line) && followsIngredient(index) && ASIDE_ITEM.test(headerCore(line)) && !/[:：[\]<>【】]/u.test(rawLines[segment.lineIndex]);
      if (item && section === 'main' && !ownsLiquid(index)) {
        asideLines.add(segment.lineIndex);
        continue;
      }
      const aside = isAsideHeader(line) && opensAside(index);
      const overall = OVERALL_HEADER.test(outsideParens(line)) && startsIngredients(index);
      if (aside || (overall && doughHeaderExists && lastDoughHeader !== index)) {
        section = 'aside';
        asideNoted = aside;
        if (aside) asideLines.add(segment.lineIndex);
        continue;
      }
      if (overall && section === 'main') continue;
      // 다음 섹션 머리글에서 끝난다 — 섹션 안의 양 없는 재료 줄("로즈마리 약간", "a few sprigs of rosemary", "soft butter")은
      // 머리글이 아니다: 묶음 사이의 빈 줄 뒤에 오거나, 반죽 머리글이거나, 그 아래가 본반죽에 아직 없는 밀가루·르방일 때만 끝난다
      if (
        section === 'aside' &&
        sectionHeads[index] &&
        (afterBreak(index) || isDoughHeaderAt(index) || isComponentHeader(line) || holdsDough(index, false))
      ) {
        section = 'main';
      } else if (section === 'aside' && !isAsideHeader(line) && !shouldSkip(line) && !isMainDoughHeader(line) && methodHeaderAt(index)) {
        // 만드는 법 머리글에서도 끝난다 — 그 아래는 재료가 아니라 섹션 머리글이 못 되지만("토핑 / … / (빈 줄) / 만드는 법 / 1. …"),
        // 본반죽 섹션처럼 거기서 멈춘다 (노트에는 섹션과 만드는 법 사이의 빈 줄이 남는다). 본반죽 섹션이 먼저 거르는 줄(서술문)과 반죽
        // 머리글은 만드는 법 머리글이 아니다. 섹션 밖의 공정 낱말 줄과 달리 제목일 수 없어 재료를 읽기 전이어도 끝나고, 그때는 메모
        // 묶음이다 (methodSection)
        section = methodSection(index);
        continue;
      }
    }
    if (section === 'aside') {
      if (asideNoted && line !== '') asideLines.add(segment.lineIndex);
      continue;
    }
    if (section === 'levainBuild' && index === buildUntil) section = 'main';
    // 르방 머리글 바로 아래에 적은 수분율("Starter / Hydration: 100%")은 르방의 것이다
    if (section === 'main' && statedHydration === undefined && !segment.fiche) {
      const stated = hydrationNote(line);
      if (stated !== undefined && !underLevain(index)) statedHydration = stated;
    }
    if (section === 'main' && bathLines.has(segment.lineIndex) && !isPlainHeader(segment)) {
      asideLines.add(segment.lineIndex);
      continue;
    }
    if (section === 'main' && restatedLines.has(segment.lineIndex)) continue;
    // 르방 빌드 머리글은 통계 줄 거르기보다 먼저 본다 — "Levain (100% hydration)".
    // 수분율을 괄호 없이 적은 머리글도 머리글이다 ("Levain build - 100% hydration", "스타터 리프레시 100%", "Levain – 100% hydration",
    // "르방 100%" — 바로 뒤가 재료일 때). 빌드 낱말이 없는 르방 머리글·빌드 낱말뿐인 머리글("1차 빌드", "Refresh")은 재료 목록
    // 한가운데나 반죽 머리글 바로 아래가 아닐 때만 보고, 빌드인지는 buildEnd가 가린다
    const worded = isLevainBuildHeader(line);
    const plain = isPlainHeader(segment);
    const pctOnly = !plain && !segment.row && pickGrams(line) === undefined && numberTokens(line).every((t) => t.kind === 'pct');
    const bare =
      !worded &&
      (plain || pctOnly) &&
      (isBareLevainHeader(line) || (plain && (BUILD_WORDS.test(line) || FEED_VERB.test(line)) && (line.match(/\p{L}+/gu) ?? []).length <= 3)) &&
      !followsIngredient(index) &&
      !underDough(index);
    // 빌드 낱말이 든 줄이 머리글 꼴인가 — 문장으로 끝나거나("Rafraîchir le levain la veille.", "르방은 미리 리프레시 해주세요") 통째로
    // 괄호에 든 줄("(levain build not included)")은 지나가는 말이다: 바로 아래가 빌드의 재료뿐일 때만 머리글로 읽는다 (buildEnd의 strict)
    const outerLine = outsideParens(line);
    const shaped = worded && /\p{L}/u.test(outerLine) && !endsWithMark(line, '.!?。') && !isChatty(line.replace(TRAILING_SYMBOLS, ''));
    // 빌드 낱말이 괄호 속에만 있는 줄("Levain (night-before build)", "Gaufres au levain (sans rafraîchi)")은 빌드 낱말이 없는 르방
    // 머리글처럼 증거를 더 본다
    const loose = bare || (shaped && !isLevainBuildHeader(outerLine));
    const buildHeader =
      (plain && shaped && !loose && !segment.timed) || ((plain || pctOnly) && (worded || bare) && (startsIngredients(index) || leadIn(index) >= 0));
    const buildStop = buildHeader ? buildEnd(index, loose, loose && !doughHeaderExists, worded && !shaped) : null;
    const startsBuild = buildStop !== null;
    // 재료 목록보다 앞에 온 한 줄 목록인가 — 목록 뒤의 글("저는 강력분 600, 통밀 120 …으로 했어요")은 되풀이다
    // 서술어가 붙었어도 목록의 한 줄인 것 — 양만 적은 재료 줄 둘 사이에 끼었거나("우유 200 / 설탕 30 넣었어요 / 소금 5"), 무게 단위에
    // 조사를 붙여 쓴 줄이 양만 적은 재료 줄과 한 묶음에 있다 ("이스트 4g / 우유 200g은 데워서 준비해요 / 버터 30g은 실온에 꺼내 둬요")
    const listItem =
      (segment.list === true && listedMain.size === 0) ||
      (segment.prose && coreNames(line) <= 1 && (isRemarkRow(index, 0, []) || (WRITTEN_MASS.test(line) && inListBlock(index))));
    if (!startsBuild && shouldSkip(line, listItem)) {
      if (TOTAL_WORD.test(line) && /[0-9]/u.test(line) && !(DOUGH_TOTAL.test(line) && !FLOUR_BASIS.test(line))) totalLines += 1;
      if (section === 'main' && !segment.fiche && !flourBasis && FLOUR_BASIS.test(line) && numberTokens(line).filter((t) => t.kind === 'mass').length === 1 && pickGrams(line)! > 0) {
        flourBasis = { name: finishName(ingredientName(outsideParens(line).replace(/총|합계|totale?/iu, ' ')), NAME_TRIM, line), grams: pickGrams(line)! };
      }
      // 합계가 붙은 본반죽 머리글("Final dough – 1000 g total")은 합계 줄로 걸러지지만 섹션은 바꾼다
      if (inBuild && isMainDoughHeader(line) && startsIngredients(index)) section = 'main';
      // 반죽 밖에 쓴다고 밝힌 줄("Rice flour for dusting", "덧가루 약간")은 노트로 옮긴다 — 한 줄의 조각이면 그 줄의 다른 재료는 배합이다
      if (
        isAsideUse(outsideParens(line)) &&
        segments[index - 1]?.lineIndex !== segment.lineIndex &&
        segments[index + 1]?.lineIndex !== segment.lineIndex
      ) {
        asideLines.add(segment.lineIndex);
      }
      continue;
    }
    if (segment.fiche && matchesWater(line)) ficheFlours = false;

    const grams = pickGrams(line);
    // %는 괄호 안("(수분율 100%)")에도 오므로 전체에서 찾되,
    // "(총 수분율 75%)"처럼 반죽 전체를 가리키는 괄호는 이 재료의 %가 아니다
    const pctTokens = numberTokens(dropParens(line, (inner) => /총|반죽|total/iu.test(inner) && ' '));
    const percent = pctTokens.find((t) => t.kind === 'pct')?.value;
    const firstQty = pctTokens.findIndex((t) => t.kind === 'mass' || t.kind === 'bare');
    // 양보다 앞선 % — 르방 줄에서는 수분율이지만, 표의 베이커스 % 열이 양보다 앞에 있는 글("Farine T80 100 % 2 000 g")에서는 아니다
    const leadPct = pctColumnFirst
      ? undefined
      : pctTokens.slice(0, firstQty < 0 ? undefined : firstQty).find((t) => t.kind === 'pct')?.value;
    const cls = classText(line);

    if (grams === undefined || grams <= 0) {
      // 괄호 밖에 컵·스푼·개수만 있는 줄은 그램을 모르는 재료 줄 — 섹션 헤더·제목 후보가 아니다
      // ("본반죽 (빵 2개 분량)"은 머리글)
      const outer = outsideParens(line);
      if (numberTokens(outer).some((t) => t.kind === 'measure') && !isMainDoughHeader(line)) {
        liquidMeasured ||= section === 'main' && ['water', 'milk', 'egg'].includes(ingredientKind(line) ?? '');
        buildMeasured ||= section === 'levainBuild' && ['levain', 'flour', 'water'].includes(ingredientKind(line) ?? '');
        continue;
      }
      // 밀가루 대비 %만 적은 본반죽의 재료 줄인가 ("물 70%", "20% starter") — 서술문 속의 %는 아니다
      // 밀가루의 그램을 적은 문장에 이어 쓴 %("밀가루 500g에 물 75%, 르방 20%, 소금 2% 넣으시면 돼요")는 서술문이어도 배합이다
      const formula = section === 'main' && (!segment.prose || weighsFlour(segment.lineIndex));
      const pct = formula ? flourPercent(line) : null;
      // '+'로 이은 % — "Water 75% + 5% bassinage", "물 70% + 후가수 5%"
      const added = formula && pct === null && line.includes('+') ? splitOutside(line, /\+/gu).map((piece) => ({ segment: { ...segment, text: piece }, pct: flourPercent(piece) })) : [];
      // 숫자 없는 줄: 섹션 헤더 또는 제목 후보
      if (startsBuild) {
        // 빌드 중에 르방 머리글이 또 오고("2차 르방", "Second levain build") 그 첫 재료가 앞 단계의 르방이면 넘겨받은 양이다
        if (inBuild && carriesLevain(index)) buildStageStart = true;
        section = 'levainBuild';
        buildUntil = buildStop;
      } else if (isMainDoughHeader(line)) {
        section = 'main';
      } else if (
        pct !== null &&
        // 재료보다 앞선 줄은 이름일 수 있다 ("Sourdough starter bread 75%") — 이름이 못 되는 줄만 재료다
        (matched > 0 || name !== null || titleCandidate(line) === null)
      ) {
        rated.push({ segment, pct });
      } else if (added.length >= 2 && added.every((x) => x.pct !== null)) {
        rated.push(...(added as typeof rated));
      } else if (
        inBuild &&
        !matchesLevain(line) &&
        (!isMethodHeader(line) || isPrepHeader(line)) &&
        isPlainHeader(segment) &&
        startsIngredients(index) &&
        endsBuild(index)
      ) {
        // 빌드 섹션은 다른 섹션 머리글("Soaker", "토핑", "탕종 만들기")에서도 끝난다 — 그 재료가 르방 무게에 들어가지 않게
        section = 'main';
      } else if (inBuild && isPlainHeader(segment) && !isMethodHeader(line)) {
        buildStageStart = true;
      } else if (startsMethod(index)) {
        section = methodSection(index);
      } else if (
        name === null &&
        matched === 0 &&
        section === 'main' &&
        !segment.hadDuration &&
        // 일정의 한 줄("오전 8시 르방 밥주기"), 빌드 섹션을 열지 못한 빌드 머리글("Levain build"), 앞에서 만든 것을 가리키는 줄
        // ("biga (all)")은 이름이 아니다
        segment.scheduled !== true &&
        // 조리 동사로 시작하는 조각 앞의 조각("Dans un saladier, mélanger 400 g de farine …"의 "Dans un saladier")도 아니다
        !(segment.fragment === true && segments[index + 1]?.lineIndex === segment.lineIndex && METHOD_LEAD.test(stripLeadingSymbols(segments[index + 1].text))) &&
        (!worded || index === firstContent) &&
        !isLevainReference(line) &&
        // 반죽 머리글 바로 아래의 줄("Final dough / Levain / 800g flour")은 그 반죽의 재료다
        !(index > 0 && isDoughHeaderAt(index - 1)) &&
        // "Dough", "[재료]", "Mix" 같은 섹션 머리글은 레시피 이름이 아니다 (배합표 제목 줄 "Dough fiche technique"는 이름)
        !(
          (isMainDoughHeader(line) || isGenericDoughHeader(line)) &&
          !FICHE_TITLE.test(rawLines[segment.lineIndex])
        ) &&
        // 대괄호로 묶은 재료 머리글 뒤에 메모를 덧붙인 줄도 머리글이다 — "[재료] 종이컵 계량 아님! 저울 필수"
        !isGenericDoughHeader(BRACKET_HEAD.exec(rawLines[segment.lineIndex])?.[1] ?? '') &&
        // 재료를 이어 쓴 줄에서 떼어 낸 대괄호 머리글("[르방] 스타터 20g, …"의 "[르방]")도 이름이 아니다
        !bracketHeads.has(segment.lineIndex)
      ) {
        // 이름은 재료보다 앞선 줄에서만 — 재료 뒤의 맺음말("Enjoy", "PFF 20%")·"계란 (2개)"는 이름이 아니다
        name = titleCandidate(line);
        titleLine = segment.lineIndex;
      }
      continue;
    }

    // 스팀으로 시작하는 줄의 물은 스팀용이다 — "Steam: 250ml boiling water", "스팀: 끓는 물 200g" (노트로 옮긴다)
    if (section === 'main' && coreKind(line) === 'water' && startsWithSteam(segment.lineIndex)) {
      asideLines.add(segment.lineIndex);
      continue;
    }
    // 글자 없이 수만 남은 조각("…, 230 20분")이나 양뿐인 줄(날짜 "24.12.19", 별점 "★★★★☆ 4.5", 쪽 번호, "= 960g")은 재료가
    // 아니다. 칸마다 줄이 나뉜 표에서 pairLines가 잇지 못한 양은, 양 없는 짧은 재료 이름 줄 바로 아래에 있을 때만 이름 없는 양으로
    // 남긴다 ("강력분 500g / 물 / 360"). 글자가 있는 줄의 단위 붙은 조각("…, 30 g" 뒤 줄로 넘어간 이름, "Lev. 25 g")은 그대로 읽는다.
    // 배합표 제목 아래 밀가루 자리의 행은 이름이 수뿐이어도("00  500.0 g") 밀가루다
    if (!segment.row && !(segment.fiche && ficheFlours) && (amountOnly(segment.lineIndex) ? !underName(segment.lineIndex) : !/\p{L}/u.test(line))) {
      continue;
    }
    const unitless = !segment.row && !numberTokens(line).some((t) => t.kind === 'mass') && !listItem;
    const named = ingredientKind(line) !== null;
    // 서술문 속의 단위 없는 수("…folds at 30, 60 and 90 minutes", "3번에 나눠 넣으며")는 양이 아니다
    if (segment.prose && unitless && coreKind(line) === null) continue;
    // 모르는 이름의 단위 없는 조각이 조리 문장이면 재료가 아니다 — 조리 동사와 수 둘 이상이 함께 있거나("oh and bake at 250 for 20
    // lid on then 25 lid off"), 배합을 적은 문장 뒤의 문장에서 그 둘 가운데 하나라도 있다 ("…, 20 salt. and then 45 in the oven at
    // 230", "…, salt 10. I bake at 230"). 동사를 뗀 나머지가 재료면("…, fold in 100 cheese") 재료다
    if (unitless && !named && !segment.list) {
      const lead = stripLeadingSymbols(outsideParens(line));
      const verb = METHOD_VERB_INSIDE.test(lead) || (segment.later === true && METHOD_WORD_KO.test(lead));
      const several = numberTokens(lead).filter((t) => t.kind === 'bare').length >= 2;
      // 같은 줄의 바로 앞 조각이 조리 문장이면 그 뒤에 이어 쓴 것이다 ("…, baked 20 lid on / 22 lid off at 450")
      const trailing = segment.later === true || (index > 0 && segments[index - 1].lineIndex === segment.lineIndex && isMethodSentence(segments[index - 1].text));
      // 그런 자리에서도 수 하나에 이름이 붙은 조각은 나중에 넣는 부재료일 수 있다 — 온도·시간 자리의 수("at 230")가 있어야 조리 문장이다
      // ("…. olives 80 at the second fold", "…. 발효버터 30", "…. 성형할 때 치즈 80"은 재료다)
      // 바로 앞 조각이 그렇게 걸러졌으면 이어 쓴 조리 문장이다 ("…. I bake at 230, 20 with steam")
      const chained = trailing && methodSkipped === index - 1 && segments[index - 1].lineIndex === segment.lineIndex;
      if ((trailing ? (verb && several) || ((verb || several) && (chained || TIMED_NUMBER.test(lead))) : verb && several) && methodIngredient(line) === null) {
        methodSkipped = index;
        continue;
      }
    }
    // 글의 첫 줄이 빈 줄로 떨어져 있고 재료 낱말도 무게 단위도 없으면 제목이다 — "12/14 깜빠뉴 기록", "2026 겨울학기 … 클래스".
    // 날짜(월/일)로 시작하는 첫 줄은 빈 줄이 없어도 제목이다 ("12/3 굽기 기록" — 분수 12/3이 아니다)
    if (
      index === firstContent &&
      matched === 0 &&
      section === 'main' &&
      unitless &&
      !named &&
      (isDatedTitle(line) ||
        (segments[index + 1]?.text.trim() === '' &&
          // 줄마다 빈 줄을 둔 목록("버터 100 / (빈 줄) / 강력분 500 / (빈 줄) / …")의 첫 재료는 제목이 아니다 — 이름 뒤에 두 자리 넘는
          // 수가 오고, 다음 재료 뒤에도 빈 줄이 있다
          !(
            /^[^0-9]*[0-9]{2,}(?:[.,][0-9]+)?$/u.test(line) &&
            /^[^0-9]*\p{L}/u.test(line) &&
            segments[index + 2] !== undefined &&
            hasAmount(numberTokens(segments[index + 2].text)) &&
            segments[index + 3]?.text.trim() === ''
          )))
    ) {
      if (name === null) {
        name = titleCandidate(ingredientName(line));
        titleLine = segment.lineIndex;
      }
      continue;
    }

    // 단계(조리 문장, 일정의 한 줄, 번호 없는 목록 뒤의 번호 붙은 줄 "1) 밀가루 + 물 380g 오토리즈")에 적힌 밀가루·물·소금·르방은
    // 재료 목록이 이미 준 양이나 그 일부면("Add remaining 50g water") 되풀이라 더하지 않는다. 목록에 아직 없으면 글을 다 읽은
    // 뒤에 가린다(pending). 서술어·느낌표가 붙었어도 목록의 한 줄이면(isRemarkRow) 재료다
    const listed = section === 'levainBuild' ? listedBuild : listedMain;
    const kind: ListedKind | null = contains(line, BASSINAGE_KEYWORDS) ? 'bassinage' : coreKind(line);
    if (kind !== null) {
      const known = listed.get(kind);
      const stepLike = segment.sentence || segment.scheduled === true || (segment.step === true && unnumbered.has(listed));
      if (!stepLike || (known !== undefined && isRemarkRow(index, grams, known))) {
        record(listed, kind, grams, segment.step === true);
      } else if (section === 'levainBuild') {
        if (known !== undefined) continue;
      } else {
        // 목록에 있는 재료면 되풀이다 — 다만 일정·라벨 줄에서 재료 하나만 이름이 나온 조각("Bake day: flour 500, …", "Next day
        // add: 400g bread flour, …")의 양이 목록의 합보다 크면 목록이 주지 않은 양이다: 앞의 "목록"이 다른 것(먹이 "Friday night:
        // starter 20, flour 60, water 50", 유다네 "Yudane: 100g bread flour + 100g boiling water")이었다. 재료가 둘이면("Mix leaven
        // into 300g of the water") 누구의 양인지 가릴 수 없고, 라벨 없는 조리 문장("Add salt and remaining 50g")은 남긴 양을 말한다
        const staged = !segment.prose && (segment.scheduled === true || segment.labelled === true);
        if (known !== undefined && (!staged || coreNames(line) !== 1 || grams <= known.reduce((a, b) => a + b, 0) + 1e-6)) continue;
        pending.push({ segment, grams, leadPct, percent, kind, at: flours.length });
        matched += 1;
        continue;
      }
    }

    matched += 1;

    // 르방 빌드 섹션: 밀가루/물 비율로 수분율을 추정하고 총량만 기억한다
    if (section === 'levainBuild') {
      // 다음 단계가 앞 단계 르방의 일부로 시작하면("아침 / 르방 40g / 강력분 100g / 물 100g") 앞 단계는 그 양만 남는다 —
      // 넘겨받은 르방을 종으로 다시 더하지 않게 (밀가루·물도 같은 비율로 줄인다)
      const carried = buildStageStart && buildSeedSeen && matchesLevain(cls) && grams <= buildTotal;
      buildStageStart = false;
      if (carried) {
        const k = grams / buildTotal;
        buildFlour *= k;
        buildWater *= k;
        buildTotal = grams;
        continue;
      }
      // 풀리시·스펀지에 넣는 이스트는 르방 무게가 아니라 이스트다
      if (!matchesLevain(cls) && isYeastLine(cls)) {
        addYeast(line, grams);
        continue;
      }
      buildTotal += grams;
      if (matchesLevain(cls)) {
        // 종(chef) — 총량에만 반영. 타입·수분율이 적혀 있으면 기억해 둔다 (밀가루·물 없이 르방 한 줄뿐인 묶음에 쓴다)
        buildSeedSeen = true;
        buildLevainHydration = statedLevainHydration(line, leadPct, percent) ?? buildLevainHydration;
      } else if (matchesMilk(cls)) {
        // 우유·계란으로 갠 스펀지 — 그 속 수분만큼이 르방의 물이다
        buildWater += grams * LIQUID_PRESETS.milk.waterRatio;
      } else if (matchesEgg(cls)) {
        buildWater += grams * LIQUID_PRESETS.egg.waterRatio;
      } else if (matchesWater(cls)) {
        buildWater += grams;
      } else if (matchesFlour(cls)) {
        buildFlour += grams;
      } else {
        // 르방 낱말이 아닌 종("chef", "종", "lievito madre")도 종이다
        buildSeedSeen = true;
      }
      continue;
    }

    if (builtInline && levainTagged(line) !== null) {
      levainGrams += grams;
      continue;
    }
    addToDough(segment, grams, leadPct, percent);
  }

  // 단계에 적힌 양의 정산 — 뒤에 나온 재료 목록이 같은 양(또는 그 재료의 합)을 적었으면 목록을 미리 말한 것이고("밀가루 500g 기준
  // 레시피입니다 … / 강력분 500g"), 앞선 단계의 양을 서술문이 그대로 되풀이했으면("Autolyse: flour 500, water 350 … Mix the
  // flour 500 …") 되풀이다. 그 밖에는 단계에서 더 넣은 양이다 ("08:00 … 물 350g / 09:30 소금 10g, 물 25g" — 일정·라벨 줄끼리는
  // 같은 양이어도 따로 넣은 것이다)
  const stepped = new Map<ListedKind, number[]>();
  // 뒤늦게 더하는 밀가루는 글에 적힌 차례의 자리에 넣는다
  let inserted = 0;
  for (const { segment, grams, leadPct, percent, kind, at } of pending) {
    const same = (a: number): boolean => Math.abs(a - grams) < 1e-6;
    const known = listedMain.get(kind) ?? [];
    const staged = segment.scheduled === true || !segment.prose;
    const earlier = stepped.get(kind);
    if (known.some(same) || (known.length > 1 && same(known.reduce((a, b) => a + b, 0))) || (!staged && earlier?.some(same))) {
      matched -= 1;
      continue;
    }
    if (earlier) earlier.push(grams);
    else stepped.set(kind, [grams]);
    const count = flours.length;
    addToDough(segment, grams, leadPct, percent);
    if (flours.length > count) flours.splice(at + inserted++, 0, flours.pop()!);
  }

  // %만 적은 배합 — 밀가루가 그램으로 적혀 있고 물·소금·르방 가운데 둘 이상이 %로만 적혀 있으면(그램이 따로 없으면) %만 적은
  // 재료를 밀가루 합에 대한 비율로 읽는다 ("500g flour, 75% water, 20% starter, 2% salt", "밀가루 1000g 기준 / 물 70% / 르방 20% /
  // 소금 2%"). 그램이 적힌 재료를 %로 다시 적은 줄(통계)은 더하지 않는다. 르방 줄의 괄호 속 %는 수분율이다
  // 밀가루 줄이 따로 없으면 총 밀가루를 적은 줄이 기준이다 — "Total flour: 1000g / Water: 72% / Salt: 2% / Levain: 20%"
  // 재료를 그램으로 적은 글도 같다 — "Total flour: 500g / Water: 350g / Salt: 10g" (합계 줄이 그 줄 하나뿐일 때)
  if (
    flours.length === 0 &&
    flourBasis &&
    (new Set(rated.map(({ segment }) => coreKind(segment.text)).filter((k) => k !== null)).size >= 2 || (totalLines === 1 && matched > 0))
  ) {
    flours.push({ id: newId(), name: flourBasis.name, grams: flourBasis.grams });
    matched += 1;
  }
  const flourTotal = flours.reduce((a, f) => a + f.grams, 0);
  const weighed: Record<string, boolean> = { water: water > 0, salt: salt > 0, levain: levainGrams > 0, yeast: yeast.grams > 0 };
  const open = rated.filter(({ segment }) => weighed[ingredientKind(segment.text) ?? ''] !== true);
  const openKinds = new Set(open.map(({ segment }) => coreKind(segment.text)).filter((k) => k !== null));
  // 물을 그램으로도 %로도 적지 않고 반죽의 수분율만 밝힌 배합("500g flour, 78% hydration, 2% salt, 20% levain")은 그 수분율이 물의 %다
  // 우유·달걀이나 컵으로 적은 물, 그 물만큼 무거운 다른 재료(맥주·요거트 …)가 있으면 수분율은 그 액체들의 통계다. 물이 어디에도
  // 없으면 다른 재료가 그램으로 적혀 있어도 읽는다 ("500g flour at 75% hydration, 100g starter, 10g salt")
  const stated = (statedHydration ?? 0) * flourTotal / 100;
  const hydrated =
    stated > 0 && !weighed.water && bassinage === 0 && !openKinds.has('water') && liquids.length === 0 && !liquidMeasured && !extras.some((e) => e.grams >= stated / 2);
  if (hydrated) {
    water += stated;
    matched += 1;
  }
  if (flourTotal > 0 && openKinds.size + (hydrated ? 1 : 0) >= 2) {
    // 같은 물·소금·르방을 같은 %로 다시 적은 줄(배합 아래의 요약)은 한 번만 읽는다
    const seen = new Set<string>();
    for (const { segment, pct } of open) {
      const line = segment.text;
      const core = coreKind(line);
      if (core !== null && seen.has(`${core} ${pct}`)) continue;
      seen.add(`${core} ${pct}`);
      const inner = parenSpans(line).map(([a, b]) => line.slice(a + 1, b)).join(' ');
      const hydration = levainRates(line)?.hydration ?? numberTokens(inner).find((t) => t.kind === 'pct')?.value;
      addToDough(segment, (pct * flourTotal) / 100, undefined, hydration);
      matched += 1;
    }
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
    } else if (!levainHydrationExplicit && buildFlour === 0 && buildWater === 0 && buildLevainHydration !== undefined) {
      // "르방 / 르방 뒤흐 150g"처럼 르방 머리글 아래가 르방 한 줄뿐이면 그 줄에 적힌 타입·수분율 그대로
      levainHydration = buildLevainHydration;
      levainHydrationExplicit = true;
    }
  }
  if (!levainHydrationExplicit && !usedBuildRatio && prefermentDefault !== undefined) {
    levainHydration = prefermentDefault;
    levainHydrationExplicit = true;
  }

  // "르방 리퀴드" 자체는 표시용 이름으로 의미 없음
  const levainLabel = levainName === null ? '' : finishName(levainName, NAME_TRIM, levainLine);
  const flourName = levainLabel && !matchesLevain(levainLabel) ? levainLabel : undefined;

  // 노트 — 반죽 밖 구성요소(토핑·데치는 물 …)의 원문 줄 + 공정 머리글부터 끝까지
  const note =
    [
      methodText(rawLines.filter((_, i) => asideLines.has(i) && (methodStart === null || i < methodStart))),
      methodStart === null ? null : methodText(rawLines.slice(methodStart)),
    ]
      .filter((t) => t !== null)
      .join('\n\n') || null;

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
  // 앱이 쓴 이름 — 앱 배합표의 제목 줄, 〔 〕를 지운 배합표 제목("캉파뉴 🍞 fiche technique"), 바로 아래(빈 줄은 건너)가 앱 배합표
  // 행인 줄("캉파뉴 🍞 / (빈 줄) / 강력분  800 g  (72.7%)")은 그 이름 그대로다
  const written = (i: number): boolean => {
    if (FICHE_TITLE.test(rawLines[i])) return true;
    let k = i + 1;
    while (k < rawLines.length && rawLines[k].trim() === '') k++;
    return k < rawLines.length && ficheRow(rawLines[k], '')?.pct === true;
  };
  return {
    name: name === null || name === appName || (titleLine >= 0 && written(titleLine)) ? name : finishTitle(name),
    input,
    matchedLineCount: matched,
    levainHydrationExplicit,
    methodNote: note,
    pieces: statedPieces ?? dividedPieces,
    isAppFiche: ficheByPosition && segments.some((g) => g.row !== undefined),
  };
}
