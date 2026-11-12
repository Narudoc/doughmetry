import type { DoughInput, DoughStats } from '../../lib/dough';
import type { Precision } from '../../lib/format';
import { fmtGrams, fmtPct, rebasePct } from '../../lib/format';
import { L, LF } from '../../lib/i18n';
import type { PctBasis } from '../../types';
import { BakersTable } from './BakersTable';

interface Props {
  name: string;
  input: DoughInput;
  stats: DoughStats;
  pieces?: number;
  precision: Precision;
  basis?: PctBasis;
}

/** 인쇄 전용 — A4 한 장짜리 fiche technique */
export function PrintFiche({ name, input, stats, pieces, precision, basis = 'total' }: Props) {
  const today = new Date();
  const date = `${today.getFullYear()}.${String(today.getMonth() + 1).padStart(2, '0')}.${String(today.getDate()).padStart(2, '0')}`;

  return (
    <section className="print-only">
      <div className="mb-4 border-b-2 border-black pb-3">
        <p className="font-display text-xs uppercase tracking-[0.2em]">
          Fiche technique · pain au levain
        </p>
        <h1 className="font-display text-3xl font-bold">{name || L('이름 없는 레시피')}</h1>
        <p className="mt-1 text-sm tabular-nums">
          {date} · {L('총 수분율')} {fmtPct(stats.hydrationPct)} · {L('소금')}{' '}
          {fmtPct(rebasePct(stats, stats.saltPct, basis))} · PFF {fmtPct(stats.pffPct)} ·{' '}
          {L('총 반죽')} {fmtGrams(stats.doughWeight, precision)} g
          {pieces && pieces > 0
            ? ` · ${LF('분할 %@ × %@ g', String(pieces), fmtGrams(stats.doughWeight / pieces, precision))}`
            : ''}
        </p>
      </div>
      <BakersTable input={input} stats={stats} precision={precision} pieces={pieces} basis={basis} />
    </section>
  );
}
