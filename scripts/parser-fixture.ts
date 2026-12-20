import { readFileSync, writeFileSync } from 'node:fs';
import { FIXTURE_PATH, coreRight, judge, probe, type Fixture } from './parserProbe';

// usage: npm run parser:fixture [-- --allow-lower]
// Re-pins every case's `out` to what the web parser returns now and prints what changed.
// Refuses to write when fewer gold cases are right than before, unless --allow-lower is given.
const allowLower = process.argv.includes('--allow-lower');
const fixture: Fixture = JSON.parse(readFileSync(FIXTURE_PATH, 'utf8'));

const changed: string[] = [];
let core = 0;
let all = 0;
let gold = 0;
for (const c of fixture.cases) {
  const out = probe(c.text);
  if (JSON.stringify(out) !== JSON.stringify(c.out)) changed.push(c.id);
  c.out = out;
  if (!c.gold) continue;
  gold += 1;
  const bad = judge(c.gold, c.text);
  if (coreRight(bad)) core += 1;
  if (bad.length === 0) all += 1;
}
console.log(`cases ${fixture.cases.length} (gold ${gold}) — core right ${core} (floor ${fixture.coreFloor}), every field right ${all}`);
console.log(`changed outputs: ${changed.length}${changed.length ? `\n  ${changed.join('\n  ')}` : ''}`);
if (core < fixture.coreFloor && !allowLower) {
  console.error(`core right ${core} is below the floor ${fixture.coreFloor} — not written (pass --allow-lower to accept)`);
  process.exit(1);
}
fixture.coreFloor = core;
// one case per line keeps diffs reviewable
const lines = fixture.cases.map((c) => JSON.stringify({ id: c.id, text: c.text, ...(c.gold ? { gold: c.gold } : {}), out: c.out }));
writeFileSync(
  FIXTURE_PATH,
  `{\n"about": ${JSON.stringify(fixture.about)},\n"coreFloor": ${fixture.coreFloor},\n"cases": [\n${lines.join(',\n')}\n]\n}\n`,
);
