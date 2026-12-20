import { cleanForParsing, parseRecipeText } from '../src/lib/recipeParser';

/**
 * Shared parser fixture — the same file is read by the web test (src/lib/recipeParser.fixture.test.ts) and the
 * iOS test (RecipeTextParserFixtureTests.swift), so both parsers are pinned to identical results.
 * Regenerate with `npm run parser:fixture` after a rule change and review the diff.
 */
export const FIXTURE_PATH = 'ios/DoughmetryCore/Tests/DoughmetryCoreTests/Fixtures/parser-cases.json';

export interface Gold {
  flour?: number;
  water?: number;
  salt?: number;
  levain?: number;
  levainHydration?: number;
  yeast?: number;
  liquids?: number;
  extras?: number;
  pieces?: number | null;
  name?: string | null;
}

export interface FixtureCase {
  id: string;
  text: string;
  /** hand-written expectation (totals in grams) — used for the accuracy floor, not required */
  gold?: Gold;
  /** pinned parser output (see probe) */
  out: Record<string, unknown>;
}

export interface Fixture {
  about: string;
  /** number of gold cases whose flour·water·salt·levain are all right — the web test fails below this */
  coreFloor: number;
  cases: FixtureCase[];
}

/** C `%.9g` — the Swift side uses String(format: "%.9g") */
export function num(v: number): string {
  if (v === 0) return '0';
  let s = v.toPrecision(9);
  if (s.includes('e')) {
    const [m, e] = s.split('e');
    const mm = m.includes('.') ? m.replace(/\.?0+$/, '') : m;
    const n = Number(e);
    return `${mm}e${n < 0 ? '-' : '+'}${String(Math.abs(n)).padStart(2, '0')}`;
  }
  if (s.includes('.')) s = s.replace(/\.?0+$/, '');
  return s;
}

/** Parser output in a platform-neutral shape (numbers as %.9g strings) */
export function probe(text: string): Record<string, unknown> {
  const r = parseRecipeText(cleanForParsing(text));
  const i = r.input;
  return {
    name: r.name,
    flours: i.flours.map((f) => `${f.name}=${num(f.grams)}`),
    water: num(i.water),
    bassinage: num(i.bassinage),
    salt: num(i.salt),
    levain: `${num(i.levain.grams)}@${num(i.levain.hydration)}/${i.levain.type}/${i.levain.flourName ?? ''}`,
    explicit: r.levainHydrationExplicit,
    liquids: i.liquids.map((l) => `${l.name}=${num(l.grams)}*${num(l.waterRatio)}`),
    yeast: `${i.yeast.type}:${num(i.yeast.grams)}`,
    extras: i.extras.map((e) => `${e.name}=${num(e.grams)}`),
    pieces: r.pieces,
    matched: r.matchedLineCount,
    note: r.methodNote,
    appFiche: r.isAppFiche,
  };
}

const close = (a: number, b: number) => Math.abs(a - b) <= Math.max(0.05, Math.abs(b) * 0.001);
export const CORE_FIELDS = ['flour', 'water', 'salt', 'levain'] as const;

/** Fields of the gold expectation the parser gets wrong (empty = all right) */
export function judge(gold: Gold, text: string): string[] {
  const r = parseRecipeText(cleanForParsing(text));
  const i = r.input;
  const sum = (xs: { grams: number }[]) => xs.reduce((a, x) => a + x.grams, 0);
  const got: Record<string, number> = {
    flour: sum(i.flours),
    water: i.water + i.bassinage,
    salt: i.salt,
    levain: i.levain.grams,
    yeast: i.yeast.grams,
    liquids: sum(i.liquids),
    extras: sum(i.extras),
  };
  const bad: string[] = [];
  for (const k of [...CORE_FIELDS, 'yeast', 'liquids', 'extras'] as const) {
    if (!close(got[k], gold[k] ?? 0)) bad.push(k);
  }
  if (gold.levainHydration !== undefined && !close(i.levain.hydration, gold.levainHydration)) bad.push('levainHydration');
  if (gold.pieces !== undefined && r.pieces !== gold.pieces) bad.push('pieces');
  if (gold.name !== undefined && r.name !== gold.name) bad.push('name');
  return bad;
}

export const coreRight = (bad: string[]) => !bad.some((k) => (CORE_FIELDS as readonly string[]).includes(k));
