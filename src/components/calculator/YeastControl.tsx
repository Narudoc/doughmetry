import { convertYeast } from '../../lib/dough';
import { fmtGrams, fmtPct } from '../../lib/format';
import { L, LF } from '../../lib/i18n';
import type { Yeast, YeastType } from '../../types';
import { Segmented } from '../ui/Segmented';
import { NumberField } from '../ui/fields';

const yeastLabel = (type: YeastType) => (type === 'fresh' ? L('생이스트') : L('인스턴트 드라이'));

interface Props {
  yeast: Yeast;
  onChange: (y: Yeast) => void;
  /** 표시 기준(설정)에 따라 계산된 % */
  pct: number;
  /** %가 첨가 밀가루 대비인가 (베이커스 퍼센트 표시) — 아니면 총 밀가루 대비 */
  basisAdded?: boolean;
}

/** 이스트 — 생이스트 기본, 인스턴트 드라이 전환 시 40% 비율로 자동 환산 */
export function YeastControl({ yeast, onChange, pct, basisAdded = false }: Props) {
  const other: YeastType = yeast.type === 'fresh' ? 'instant' : 'fresh';

  return (
    <div className="space-y-3">
      <Segmented<YeastType>
        ariaLabel={L('이스트 종류')}
        value={yeast.type}
        onChange={(type) =>
          onChange({ type, grams: convertYeast(yeast.grams, yeast.type, type) })
        }
        options={[
          { value: 'fresh', label: yeastLabel('fresh') },
          { value: 'instant', label: L('인스턴트 드라이 (IDY)') },
        ]}
      />
      <NumberField
        label={LF('%@ 양 (0 = 사용 안 함)', yeastLabel(yeast.type))}
        unit="g"
        value={yeast.grams}
        onChange={(grams) => onChange({ ...yeast, grams })}
        className="max-w-[220px]"
      />
      {yeast.grams > 0 && (
        <p className="text-xs tabular-nums text-ink/70">
          {LF(
            '= %@ %@ g (환산 비율 40%%)',
            yeastLabel(other),
            fmtGrams(convertYeast(yeast.grams, yeast.type, other), 0.1),
          )}{' '}
          ·{' '}
          {basisAdded
            ? LF('첨가 밀가루 대비 %@', fmtPct(pct, 2))
            : LF('총 밀가루 대비 %@', fmtPct(pct, 2))}
        </p>
      )}
    </div>
  );
}
