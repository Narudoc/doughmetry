import type { ReactNode } from 'react';
import type { DoughInput, DoughStats } from '../../lib/dough';
import { convertYeast } from '../../lib/dough';
import type { Precision } from '../../lib/format';
import { fmtGrams, fmtPct, uiPct } from '../../lib/format';
import { L, LF, flourLabel } from '../../lib/i18n';
import type { PctBasis } from '../../types';
import { Fr } from '../ui/Fr';
import { LR } from '../ui/Lang';

interface Props {
  input: DoughInput;
  stats: DoughStats;
  precision: Precision;
  pieces?: number;
  basis?: PctBasis;
}

interface RowData {
  key: string;
  name: ReactNode;
  grams: number;
  pct: number;
  note: ReactNode;
  indent?: boolean;
}

export function BakersTable({ input, stats, precision, pieces, basis = 'total' }: Props) {
  // 표시 기준(설정)에 따른 % — PFF와 르방 분해 행은 항상 총 밀가루 기준
  const pctOf = (g: number) => uiPct(stats, g, basis);
  const pctTotal = (g: number) => (stats.totalFlour > 0 ? (g / stats.totalFlour) * 100 : 0);
  const levainName =
    input.levain.type === 'liquide'
      ? LR('르방 (리퀴드 %@)', <Fr>liquide</Fr>)
      : LR('르방 (뒤흐 %@)', <Fr>dur</Fr>);
  const fresh = input.yeast.type === 'fresh';

  const rows: RowData[] = [
    ...input.flours.map((f, i) => ({
      key: `flour-${f.id}`,
      name: flourLabel(f, i),
      grams: f.grams,
      pct: pctOf(f.grams),
      note: L('첨가 밀가루'),
    })),
    {
      key: 'water',
      name: L('물 (본반죽)'),
      grams: input.water,
      pct: pctOf(input.water),
      note: L('첨가 물'),
    },
    ...(input.bassinage > 0
      ? [
          {
            key: 'bassinage',
            name: L('바시나주'),
            grams: input.bassinage,
            pct: pctOf(input.bassinage),
            note: LR('%@ — 후반 급수', <Fr>bassinage</Fr>),
          },
        ]
      : []),
    { key: 'salt', name: L('소금'), grams: input.salt, pct: pctOf(input.salt), note: '' },
    {
      key: 'levain',
      name: levainName,
      grams: input.levain.grams,
      pct: pctOf(input.levain.grams),
      note: `${LF('수분율 %@', `${(input.levain.hydration * 100).toFixed(0)}%`)}${input.levain.flourName ? ` · ${input.levain.flourName}` : ''}`,
    },
    {
      key: 'levain-flour',
      name: `↳ ${L('속 밀가루')}`,
      grams: stats.levainFlour,
      pct: stats.pffPct,
      note: L('발효종 밀가루 (PFF)'),
      indent: true,
    },
    {
      key: 'levain-water',
      name: `↳ ${L('속 물')}`,
      grams: stats.levainWater,
      pct: pctTotal(stats.levainWater),
      note: '',
      indent: true,
    },
    ...input.liquids.map((l, i) => ({
      key: `liquid-${l.id}`,
      name: l.name || LF('액체 %d', i + 1),
      grams: l.grams,
      pct: pctOf(l.grams),
      note: LF(
        '수분 %@ = %@ g',
        `${(l.waterRatio * 100).toFixed(0)}%`,
        fmtGrams(l.grams * l.waterRatio, precision),
      ),
    })),
    ...(input.yeast.grams > 0
      ? [
          {
            key: 'yeast',
            name: fresh ? L('이스트 (생이스트)') : L('이스트 (인스턴트 드라이)'),
            grams: input.yeast.grams,
            pct: pctOf(input.yeast.grams),
            note: LF(
              '= %@ %@ g',
              fresh ? L('인스턴트 드라이') : L('생이스트'),
              fmtGrams(
                convertYeast(input.yeast.grams, input.yeast.type, fresh ? 'instant' : 'fresh'),
                precision,
              ),
            ),
          },
        ]
      : []),
    ...input.extras.map((e, i) => ({
      key: `extra-${e.id}`,
      name: e.name || LF('기타 %d', i + 1),
      grams: e.grams,
      pct: pctOf(e.grams),
      note: L('수분 계산 제외'),
    })),
  ];

  const footNote =
    pieces && pieces > 0
      ? LF('분할 %@ × %@ g', String(pieces), fmtGrams(stats.doughWeight / pieces, precision))
      : L('총 수분율 기준');

  // 좁은 화면에서는 비고 열 대신 재료 이름 아래에 적는다 — 인쇄(PrintFiche)는 늘 비고 열을 쓴다
  return (
    <div className="overflow-x-auto">
      <table className="bakers-table w-full border-collapse text-sm">
        <caption className="mb-2 text-left font-display text-sm font-semibold uppercase tracking-widest text-bottle">
          {L('베이커스 퍼센트')}{' '}
          <span className="font-normal normal-case italic text-bottle/80">
            {basis === 'added'
              ? L('— %는 첨가 밀가루 대비 (베이커스 퍼센트)')
              : L('— %는 총 밀가루(첨가 + 르방 속) 대비')}
          </span>
        </caption>
        <thead>
          <tr className="bg-bottle text-left text-paper">
            <th className="rounded-l-sm px-3 py-2 font-medium">{L('재료')}</th>
            <th className="px-3 py-2 text-right font-medium">{L('무게 (g)')}</th>
            <th className="rounded-r-sm px-3 py-2 text-right font-medium sm:rounded-none print:rounded-none">
              %
            </th>
            <th className="hidden rounded-r-sm px-3 py-2 font-medium sm:table-cell print:table-cell">
              {L('비고')}
            </th>
          </tr>
        </thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.key} className={`border-b border-line ${r.indent ? 'text-ink/70' : ''}`}>
              <td className={`px-3 py-2 ${r.indent ? 'pl-7 text-xs' : ''}`}>
                {r.name}
                {r.note && (
                  <div className="text-xs text-ink/70 sm:hidden print:hidden">{r.note}</div>
                )}
              </td>
              <td className="px-3 py-2 text-right tabular-nums">{fmtGrams(r.grams, precision)}</td>
              <td className="px-3 py-2 text-right tabular-nums">{fmtPct(r.pct)}</td>
              <td className="hidden px-3 py-2 text-xs text-ink/70 sm:table-cell print:table-cell">
                {r.note}
              </td>
            </tr>
          ))}
        </tbody>
        <tfoot>
          <tr className="border-t-2 border-bottle font-semibold">
            <td className="px-3 py-2">
              {L('합계 (반죽)')}
              <div className="text-xs font-normal text-ink/70 sm:hidden print:hidden">{footNote}</div>
            </td>
            <td className="px-3 py-2 text-right tabular-nums">
              {fmtGrams(stats.doughWeight, precision)}
            </td>
            <td className="px-3 py-2 text-right tabular-nums">{fmtPct(stats.hydrationPct)}</td>
            <td className="hidden px-3 py-2 text-xs text-ink/70 sm:table-cell print:table-cell">
              {footNote}
            </td>
          </tr>
        </tfoot>
      </table>
      {/* iOS 배합표 합계 footer와 같은 문장 */}
      <p className="mt-2 text-xs text-ink/70">
        {L(
          '총 수분율 = 총 물 ÷ 총 밀가루. 총 물에는 본반죽 물·바시나주·르방 속 물·액체 재료의 수분이 모두 들어가서, 본반죽 물 ÷ 밀가루로 적은 레시피의 수분율보다 높게 나옵니다.',
        )}
      </p>
    </div>
  );
}
