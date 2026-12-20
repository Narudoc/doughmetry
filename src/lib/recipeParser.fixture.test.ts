import { describe, expect, it } from 'vitest';
import { coreRight, judge, probe, type Fixture } from '../../scripts/parserProbe';

// The same file pins the iOS parser (RecipeTextParserFixtureTests.swift) — web and iOS must return identical results.
// After a rule change: `npm run parser:fixture`, review the diff, then port the rule to the other platform.
const raw = import.meta.glob<string>('../../ios/DoughmetryCore/Tests/DoughmetryCoreTests/Fixtures/parser-cases.json', {
  query: '?raw',
  import: 'default',
  eager: true,
});
const fixture: Fixture = JSON.parse(Object.values(raw)[0]);

describe('recipe parser fixture (shared with iOS)', () => {
  it('returns the pinned result for every case', () => {
    const diffs: string[] = [];
    for (const c of fixture.cases) {
      const out = probe(c.text);
      for (const key of Object.keys(c.out)) {
        const [want, got] = [JSON.stringify(c.out[key]), JSON.stringify(out[key])];
        if (want !== got) diffs.push(`${c.id} · ${key}: expected ${want}, got ${got}`);
      }
    }
    expect(diffs.slice(0, 20)).toEqual([]);
    expect(fixture.cases.length).toBeGreaterThan(900);
  });

  it('keeps the gold-labelled recipes at or above the accuracy floor', () => {
    const gold = fixture.cases.filter((c) => c.gold);
    const right = gold.filter((c) => coreRight(judge(c.gold!, c.text))).length;
    expect(right).toBeGreaterThanOrEqual(fixture.coreFloor);
  });
});
