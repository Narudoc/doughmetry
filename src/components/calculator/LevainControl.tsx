import { DEFAULT_LEVAIN_HYDRATION, levainTypeFor } from '../../lib/dough';
import type { Precision } from '../../lib/format';
import { fmtGrams, fmtPct } from '../../lib/format';
import { L, LF } from '../../lib/i18n';
import type { Levain, LevainType } from '../../types';
import { Fr } from '../ui/Fr';
import { LR } from '../ui/Lang';
import { Segmented } from '../ui/Segmented';
import { NumberField, TextField } from '../ui/fields';

interface Props {
  levain: Levain;
  onChange: (l: Levain) => void;
  breakdown: { flour: number; water: number };
  pff: number;
  /** 표시 기준에 따른 르방 행 % — total이면 PFF, added면 르방 무게/첨가 밀가루 */
  levainPct: number;
  basisAdded: boolean;
  precision: Precision;
}

export function LevainControl({
  levain,
  onChange,
  breakdown,
  pff,
  levainPct,
  basisAdded,
  precision,
}: Props) {
  return (
    <div className="space-y-3">
      <Segmented<LevainType>
        ariaLabel={L('르방 타입')}
        value={levain.type}
        onChange={(type) =>
          onChange({ ...levain, type, hydration: DEFAULT_LEVAIN_HYDRATION[type] })
        }
        options={[
          {
            value: 'liquide',
            label: <span>{LR('리퀴드 %@ 100%', <Fr>liquide</Fr>)}</span>,
          },
          {
            value: 'dur',
            label: <span>{LR('뒤흐 %@ 50%', <Fr>dur</Fr>)}</span>,
          },
        ]}
      />
      <div className="grid grid-cols-2 gap-3">
        <NumberField
          label={L('르방 수분율')}
          unit="%"
          min={1}
          value={levain.hydration * 100}
          onChange={(v) =>
            onChange({ ...levain, hydration: v / 100, type: levainTypeFor(v / 100) })
          }
        />
        <NumberField
          label={L('르방 양')}
          unit="g"
          value={levain.grams}
          onChange={(grams) => onChange({ ...levain, grams })}
        />
      </div>
      <TextField
        label={L('르방 밀가루 (표시용)')}
        value={levain.flourName ?? ''}
        onChange={(flourName) => onChange({ ...levain, flourName: flourName || undefined })}
        placeholder={L('예: T65')}
      />
      <p className="text-xs tabular-nums text-ink/70">
        {basisAdded
          ? LF(
              '속 밀가루 %@ g · 속 물 %@ g · 첨가 밀가루 대비 르방 %@ (PFF %@)',
              fmtGrams(breakdown.flour, precision),
              fmtGrams(breakdown.water, precision),
              fmtPct(levainPct),
              fmtPct(pff),
            )
          : LF(
              '속 밀가루 %@ g (PFF %@) · 속 물 %@ g',
              fmtGrams(breakdown.flour, precision),
              fmtPct(pff),
              fmtGrams(breakdown.water, precision),
            )}
      </p>
    </div>
  );
}
