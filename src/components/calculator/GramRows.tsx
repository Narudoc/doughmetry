import { useState } from 'react';
import { fmtPct } from '../../lib/format';
import { LF } from '../../lib/i18n';
import { newId } from '../../lib/id';
import { Button } from '../ui/Button';
import { NumberField, TextField } from '../ui/fields';

interface Row {
  id: string;
  name: string;
  grams: number;
}

interface Props {
  rows: Row[];
  onChange: (rows: Row[]) => void;
  addLabel: string;
  /** 이름 칸이 비었을 때 화면 읽기 프로그램이 부르는 이름 (행 이름·무게·삭제) */
  namePlaceholder: string;
  /** 이름 칸에 보이는 예시 — 없으면 namePlaceholder */
  nameExample?: string;
  /** 저장된 이름 → 이름 칸·화면 읽기 이름에 보이는 값 (목표 역산의 "밀가루"를 현재 언어로) — 없으면 그대로 */
  nameValue?: (name: string) => string;
  /** 각 행의 총 밀가루 대비 % (id → pct) */
  pcts?: Map<string, number>;
  minRows?: number;
}

export function GramRows({
  rows,
  onChange,
  addLabel,
  namePlaceholder,
  nameExample,
  nameValue,
  pcts,
  minRows = 0,
}: Props) {
  const update = (id: string, patch: Partial<Row>) =>
    onChange(rows.map((r) => (r.id === id ? { ...r, ...patch } : r)));
  const shown = (row: Row) => (nameValue ? nameValue(row.name) : row.name);
  // 이름 칸에 지금 치고 있는 글은 옮기지 않고 그대로 보인다 — 영어 화면에서 "밀가루 강력"을 치는 도중 "밀가루"가
  // "Flour"로 바뀌어 "Flour 강력"이 저장되지 않게. 칸을 떠나면 다시 nameValue로 보인다
  const [typing, setTyping] = useState<{ id: string; name: string } | null>(null);
  const fieldValue = (row: Row) => (typing?.id === row.id && typing.name === row.name ? row.name : shown(row));

  return (
    <div className="space-y-2">
      {rows.map((row) => (
        // 이름 칸이 7rem보다 좁아질 자리(좁은 다이얼로그 등)에서는 무게·%·삭제를 묶어 다음 줄 오른쪽으로 내린다
        <div key={row.id} className="flex flex-wrap items-center gap-2">
          <TextField
            className="min-w-[7rem] flex-1 basis-28"
            value={fieldValue(row)}
            onChange={(name) => {
              setTyping({ id: row.id, name });
              update(row.id, { name });
            }}
            onBlur={() => setTyping(null)}
            placeholder={nameExample ?? namePlaceholder}
            ariaLabel={LF('%@ 이름', namePlaceholder)}
          />
          <div className="ml-auto flex shrink-0 items-center gap-2">
            <NumberField
              className="w-28 shrink-0"
              value={row.grams}
              onChange={(grams) => update(row.id, { grams })}
              unit="g"
              ariaLabel={LF('%@ 무게', shown(row) || namePlaceholder)}
            />
            {pcts && (
              <span className="w-14 shrink-0 text-right text-xs tabular-nums text-ink/70">
                {fmtPct(pcts.get(row.id) ?? 0)}
              </span>
            )}
            <Button
              small
              variant="ghost"
              aria-label={LF('%@ 행 삭제', shown(row) || namePlaceholder)}
              disabled={rows.length <= minRows}
              onClick={() => onChange(rows.filter((r) => r.id !== row.id))}
              className="shrink-0"
            >
              ×
            </Button>
          </div>
        </div>
      ))}
      <Button
        small
        variant="ghost"
        onClick={() => onChange([...rows, { id: newId(), name: '', grams: 0 }])}
      >
        + {addLabel}
      </Button>
    </div>
  );
}
