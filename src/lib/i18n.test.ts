import { afterEach, describe, expect, it } from 'vitest';
import { LIQUID_PRESETS } from './dough';
import {
  L,
  LF,
  LN,
  detectLang,
  flourLabel,
  flourNameValue,
  frGloss,
  langFromTag,
  setCurrentLang,
  templateParts,
} from './i18n';
import { en, enOne } from './i18n.en';
import { scanSource, type KeyUse } from './i18n.scan';

afterEach(() => setCurrentLang('ko'));

describe('L · LF · LN', () => {
  it('한국어는 원문 그대로, 영어는 사전에서', () => {
    expect(L('소금')).toBe('소금');
    setCurrentLang('en');
    expect(L('소금')).toBe('Salt');
    expect(L('사전에 없는 글')).toBe('사전에 없는 글');
  });

  it('LF는 %@·%d를 순서대로 채우고 인자 속 %는 다시 해석하지 않는다', () => {
    expect(LF("'%@' 레시피를 불러왔습니다", '캉파뉴')).toBe("'캉파뉴' 레시피를 불러왔습니다");
    expect(LF('%d번째 레시피: %@', 2, 'name이 비어 있습니다')).toBe('2번째 레시피: name이 비어 있습니다');
    expect(LF("'%@' 레시피를 불러왔습니다", '50%@ 호밀 %d')).toBe("'50%@ 호밀 %d' 레시피를 불러왔습니다");
    setCurrentLang('en');
    expect(LF("'%@' 레시피를 불러왔습니다", 'Campagne')).toBe("Loaded 'Campagne'");
  });

  it('%%는 글자 %, %1$@는 자리 번호 — 영어 어순이 달라도 같은 인자를 쓴다', () => {
    expect(LF('사진 인식 중… %d%%', 40)).toBe('사진 인식 중… 40%');
    expect(templateParts('%2$@ g instead of %1$@ g')).toEqual([{ arg: 1 }, ' g instead of ', { arg: 0 }, ' g']);
    expect(LF('%@ g 대신 %@ g', '200.0', '150.0')).toBe('200.0 g 대신 150.0 g');
    setCurrentLang('en');
    expect(LF('%@ g 대신 %@ g', '200.0', '150.0')).toBe('150.0 g instead of 200.0 g');
  });

  it('LN은 영어에서 1일 때만 단수형을 쓴다', () => {
    const key = '가져올 새 내용이 없습니다 — %d개 모두 이미 있는 버전이라 건너뜀';
    expect(LN(key, 1)).toBe('가져올 새 내용이 없습니다 — 1개 모두 이미 있는 버전이라 건너뜀');
    setCurrentLang('en');
    expect(LN(key, 1)).toBe(enOne[key]);
    expect(LN(key, 3)).toBe(en[key].replace('%d', '3'));
    expect(LN(key, 3)).not.toBe(LN(key, 1));
  });
});

describe('언어 고르기', () => {
  it('언어 태그의 주 언어만 본다', () => {
    expect(langFromTag('ko-KR')).toBe('ko');
    expect(langFromTag('en_GB')).toBe('en');
    expect(langFromTag('EN')).toBe('en');
    expect(langFromTag('ja-JP')).toBeNull();
    expect(langFromTag('kok')).toBeNull();
  });

  it('브라우저 선호 언어에서 처음 나오는 한국어·영어, 없으면 영어', () => {
    expect(detectLang(['ko-KR', 'ko', 'en-US'])).toBe('ko');
    expect(detectLang(['en-US', 'ko'])).toBe('en');
    expect(detectLang(['ja', 'ko-KR', 'en'])).toBe('ko');
    expect(detectLang(['fr-FR', 'de'])).toBe('en');
    expect(detectLang([])).toBe('en');
  });
});

describe('라벨 도우미', () => {
  it('flourLabel — 빈 이름은 번호를 붙이고, 목표 역산의 "밀가루"는 지금 언어로', () => {
    expect(flourLabel({ name: 'T65' }, 0)).toBe('T65');
    expect(flourLabel({ name: '' }, 1)).toBe('밀가루 2');
    expect(flourLabel({ name: '밀가루' }, 0)).toBe('밀가루');
    setCurrentLang('en');
    expect(flourLabel({ name: 'T65' }, 0)).toBe('T65');
    expect(flourLabel({ name: '' }, 1)).toBe('Flour 2');
    expect(flourLabel({ name: '밀가루' }, 0)).toBe('Flour');
  });

  it('flourNameValue — 이름 칸에는 목표 역산의 "밀가루"만 지금 언어로, 빈 이름은 빈 채로', () => {
    expect(flourNameValue('밀가루')).toBe('밀가루');
    expect(flourNameValue('')).toBe('');
    setCurrentLang('en');
    expect(flourNameValue('밀가루')).toBe('Flour');
    expect(flourNameValue('T65')).toBe('T65');
    expect(flourNameValue('')).toBe('');
    expect(flourNameValue('밀가루 2')).toBe('밀가루 2');
  });

  it('frGloss — 라벨을 되풀이하는 프랑스어 원어는 뺀다', () => {
    expect(frGloss('바시나주', 'bassinage')).toBe('bassinage');
    expect(frGloss('Bassinage', 'bassinage')).toBeNull();
    expect(frGloss('Levain', 'levain')).toBeNull();
    expect(frGloss('Salt', 'sel')).toBe('sel');
  });
});

// ── 사전 검사 (iOS ios/scripts/check_l10n.py에 해당) ─────────────────────────────

const sources = import.meta.glob<string>('../**/*.{ts,tsx}', { query: '?raw', import: 'default', eager: true });
const iosDictionary = import.meta.glob<string>('../../ios/Doughmetry/Localization.swift', {
  query: '?raw',
  import: 'default',
  eager: true,
});
const indexHtml = import.meta.glob<string>('../../index.html', { query: '?raw', import: 'default', eager: true });

/** 한글 리터럴을 그대로 두는 파일 — 가져오기 파서의 낱말, 계산 코어의 데이터(iOS 코어와 같은 값), 사전 자체 */
const RAW_ALLOWED = [/\/recipeParser\.ts$/, /\/dough\.ts$/, /\/i18n\.en\.ts$/];

const scan = (() => {
  const uses: KeyUse[] = [];
  const nonLiteral: string[] = [];
  const raw: string[] = [];
  let files = 0;
  for (const [path, text] of Object.entries(sources)) {
    // src/ 기준 경로 — 이 테스트는 src/lib에 있다
    const file = path.startsWith('./') ? `lib/${path.slice(2)}` : path.replace(/^\.\.\//, '');
    if (/\.test\.tsx?$/.test(file)) continue;
    files += 1;
    const r = scanSource(file, text, RAW_ALLOWED.some((p) => p.test(path)));
    uses.push(...r.uses);
    nonLiteral.push(...r.nonLiteral);
    raw.push(...r.raw);
  }
  return { uses, nonLiteral, raw, files };
})();

const usedKeys = new Set(scan.uses.map((u) => u.key));
const argsOf = (template: string) =>
  [...new Set(templateParts(template).flatMap((p) => (typeof p === 'string' ? [] : [p.arg])))].sort();
const PLACEHOLDER = /%(?:\d+\$)?[@d]|%%/;

describe('영어 사전', () => {
  it('소스를 실제로 읽었다', () => {
    expect(scan.files).toBeGreaterThan(30);
    expect(usedKeys.size).toBeGreaterThan(200);
  });

  it('L()/LF()/LN()/LR()의 키마다 영어 항목이 있다', () => {
    const missing = scan.uses.filter((u) => !(u.key in en)).map((u) => `${u.file}:${u.line} ${u.key}`);
    expect(missing).toEqual([]);
  });

  it('쓰지 않는 영어 항목이 없다', () => {
    const extra = new Set<string>(Object.values(LIQUID_PRESETS).map((p) => p.name));
    expect(Object.keys(en).filter((k) => !usedKeys.has(k) && !extra.has(k))).toEqual([]);
  });

  it('단수형(enOne)은 LN()으로 쓰는 키에만 있다', () => {
    const counted = new Set(scan.uses.filter((u) => u.fn === 'LN').map((u) => u.key));
    expect(Object.keys(enOne).filter((k) => !counted.has(k) || !(k in en))).toEqual([]);
  });

  it('리터럴이 아닌 키는 정해진 곳뿐이다 — 그 값들은 따로 검사한다', () => {
    expect(scan.nonLiteral.sort()).toEqual([
      // 액체 프리셋 이름 (dough.ts LIQUID_PRESETS) — 아래에서 사전에 있는지 본다
      'components/calculator/LiquidRows.tsx: LIQUID_PRESETS.egg.name',
      'components/calculator/LiquidRows.tsx: LIQUID_PRESETS.milk.name',
      // 번역 함수 자신의 인자
      'components/ui/Lang.tsx: ko',
      'lib/i18n.ts: ko',
      'lib/i18n.ts: ko',
    ]);
    for (const preset of Object.values(LIQUID_PRESETS)) expect(en[preset.name], preset.name).toBeTruthy();
  });

  it('사용자에게 보이는 한글 문자열은 모두 번역 함수로 감쌌다', () => {
    expect(scan.raw).toEqual([]);
  });

  it('원문과 번역의 자리 표시(%@·%d)가 같다', () => {
    const mismatched = Object.entries(en)
      .filter(([ko, english]) => JSON.stringify(argsOf(ko)) !== JSON.stringify(argsOf(english)))
      .map(([ko]) => ko);
    expect(mismatched).toEqual([]);
    // 단수형은 개수를 빼도 된다 ("it's already here")
    const one = Object.entries(enOne)
      .filter(([ko, english]) => argsOf(english).some((a) => !argsOf(ko).includes(a)))
      .map(([ko]) => ko);
    expect(one).toEqual([]);
  });

  it('L()로만 쓰는 키에는 자리 표시가 없다 — 채우지 않은 %@가 화면에 나오지 않게', () => {
    const formatted = new Set(scan.uses.filter((u) => u.fn !== 'L').map((u) => u.key));
    const plain = scan.uses.filter((u) => u.fn === 'L' && !formatted.has(u.key));
    expect(plain.filter((u) => PLACEHOLDER.test(u.key) || PLACEHOLDER.test(en[u.key] ?? '')).map((u) => u.key)).toEqual([]);
  });

  it('첫 화면 제목의 원문은 index.html의 제목과 같다', () => {
    const html = Object.values(indexHtml)[0];
    const title = /<title>([^<]*)<\/title>/.exec(html)?.[1];
    expect(title).toBeTruthy();
    expect(usedKeys.has(title!)).toBe(true);
  });
});

// ── iOS 사전과의 일치 ─────────────────────────────────────────────────────

/** Swift 문자열 리터럴 → 값 (\" \\ \u{…}만 쓴다) */
const unescapeSwift = (s: string) =>
  s.replace(/\\u\{([0-9A-Fa-f]+)\}/g, (_, hex: string) => String.fromCodePoint(parseInt(hex, 16))).replace(/\\(["\\])/g, '$1');

function iosEnglish(): Map<string, string> {
  const swift = Object.values(iosDictionary)[0] ?? '';
  const table = /private let en: \[String: String\] = \[(.*?)\n\]/s.exec(swift)?.[1] ?? '';
  const lit = '"((?:[^"\\\\\\n]|\\\\.)*)"';
  const entries = new Map<string, string>();
  for (const m of table.matchAll(new RegExp(`^\\s*${lit}\\s*:\\s*${lit}`, 'gm'))) {
    entries.set(unescapeSwift(m[1]), unescapeSwift(m[2]));
  }
  return entries;
}

/** 같은 원문인데 웹이 다르게 옮기는 것 (값은 iOS의 번역) — 이유가 있는 것만 둔다 */
const IOS_DIFFERENT: Record<string, string> = {
  // iOS는 '가져오기' 메뉴 안의 항목이고 웹은 혼자 선 버튼이다 — 웹 "Import from photo"
  '사진에서 가져오기': 'From photo',
  // iOS는 설정의 선택지이고 웹은 배합표의 제목이다 — 웹 "Baker's percentages"
  '베이커스 퍼센트': "Baker's %",
};

describe('iOS 영어 사전과의 일치', () => {
  const ios = iosEnglish();

  it('iOS 사전을 읽었다', () => {
    expect(ios.size).toBeGreaterThan(300);
    expect(ios.get('소금')).toBe('Salt');
  });

  it('같은 원문은 iOS와 같은 영어로 옮긴다 (용어가 두 앱에서 갈리지 않게)', () => {
    const different = Object.entries(en)
      .filter(([ko, english]) => ios.has(ko) && ios.get(ko) !== english && IOS_DIFFERENT[ko] !== ios.get(ko))
      .map(([ko, english]) => `${ko}: 웹 "${english}" ≠ iOS "${ios.get(ko)}"`);
    expect(different).toEqual([]);
  });

  it('예외 목록은 실제로 다른 것만 담는다', () => {
    expect(Object.keys(IOS_DIFFERENT).filter((ko) => !(ko in en) || en[ko] === ios.get(ko))).toEqual([]);
  });
});
