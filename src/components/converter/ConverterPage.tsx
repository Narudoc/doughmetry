import { useEffect, useMemo, useState } from 'react';
import type { ConverterSource } from '../../App';
import type { RecipesApi } from '../../hooks/useRecipes';
import type { ConvertError, DeltaDistribution, DoughInput } from '../../lib/dough';
import {
  computeStats,
  convertFixedMass,
  convertFixedPff,
  levainTypeFor,
  withLevainMass,
} from '../../lib/dough';
import { ficheText } from '../../lib/fiche';
import type { Precision } from '../../lib/format';
import { fmtGrams, fmtPct } from '../../lib/format';
import { L, LF, flourLabel, flourNameValue } from '../../lib/i18n';
import { newId } from '../../lib/id';
import { canShareText, shareOrCopy } from '../../lib/share';
import type { ConverterDough } from '../../state';
import {
  convertedDoughName,
  converterDoughFromRecipe,
  defaultCalcState,
  recipeFromConversion,
} from '../../state';
import type { Recipe, Settings } from '../../types';
import { IngredientForm } from '../calculator/IngredientForm';
import { RecipePickerDialog } from '../recipes/RecipePickerDialog';
import { Button } from '../ui/Button';
import { SaveRecipeDialog } from '../ui/Dialog';
import { LR, useLang } from '../ui/Lang';
import { Segmented } from '../ui/Segmented';
import { NumberField, TextField } from '../ui/fields';
import { BeforeAfter } from './BeforeAfter';

type ConvMode = 'fixed-mass' | 'fixed-pff';

interface Props {
  source: ConverterSource | null;
  api: RecipesApi;
  getCalcDough: () => ConverterDough;
  /** 변환한 배합을 계산기로 — 계산기에 저장하지 않은 입력이 있으면 먼저 묻는다 */
  onSendToCalculator: (dough: ConverterDough) => void;
  settings: Settings;
  toast: (message: string) => void;
}

const modeDesc = (mode: ConvMode) =>
  mode === 'fixed-mass'
    ? L('르방 무게를 그대로 두고 첨가 밀가루·물을 조정합니다 — PFF(발효종 밀가루 비율)가 변합니다.')
    : L('발효종 밀가루 양(PFF)을 유지합니다 — 필요한 르방 무게가 달라지고, 첨가 물이 그만큼 조정됩니다.');

export function ConverterPage({
  source,
  api,
  getCalcDough,
  onSendToCalculator,
  settings,
  toast,
}: Props) {
  const precision = settings.precision;
  const lang = useLang();
  const [name, setName] = useState(() => L('캉파뉴'));
  const [input, setInput] = useState<DoughInput>(() => defaultCalcState().input);
  // 처음 보이는 예시 배합 그대로인가 — 그동안은 언어를 바꾸면 예시 이름도 따라간다. 불러오거나 고치면 사용자의 배합이다
  const [isExample, setIsExample] = useState(true);
  useEffect(() => {
    if (isExample) setName(L('캉파뉴'));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [lang]);
  const editName = (next: string) => {
    setIsExample(false);
    setName(next);
  };
  const editInput = (next: DoughInput) => {
    setIsExample(false);
    setInput(next);
  };
  // 원본의 분할 개수·태그 — 변환 결과를 저장할 때 이어받는다 (화면에서 고치지 않는다)
  const [pieces, setPieces] = useState<number | undefined>(undefined);
  const [tags, setTags] = useState<string[]>([]);
  const [targetHydrationPct, setTargetHydrationPct] = useState(50);
  const [convMode, setConvMode] = useState<ConvMode>('fixed-mass');
  const [distFlourId, setDistFlourId] = useState('');
  const [editOpen, setEditOpen] = useState(false);
  const [saveOpen, setSaveOpen] = useState(false);
  const [loadOpen, setLoadOpen] = useState(false);

  // 반대 방향 프리셋: 현재 르방이 리퀴드 계열이면 뒤흐(50%)로, 아니면 리퀴드(100%)로
  const suggestTarget = (d: DoughInput) =>
    setTargetHydrationPct(levainTypeFor(d.levain.hydration) === 'liquide' ? 50 : 100);

  const adoptInput = (d: ConverterDough) => {
    setIsExample(false);
    setName(d.name);
    setInput(d.input);
    setPieces(d.pieces);
    setTags(d.tags ?? []);
    suggestTarget(d.input);
    setDistFlourId('');
  };
  const loadRecipe = (r: Recipe) => {
    adoptInput(converterDoughFromRecipe(r));
    setLoadOpen(false);
  };

  // 모드 B의 불가능한 목표 조합(음수 밀가루·물)은 변환기에 들이지 않는다 — 불러오기 창은 열어 둬 레시피를 고를 수 있게
  const adoptCalcDough = () => {
    const d = getCalcDough();
    if (d.input.water < -1e-9 || d.input.flours.some((f) => f.grams < -1e-9)) {
      toast(L('목표 조합이 불가능합니다 — 계산기에서 PFF를 낮추세요'));
      return;
    }
    adoptInput(d);
    setLoadOpen(false);
  };

  useEffect(() => {
    if (source) adoptInput(structuredClone(source));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [source?.seq]);

  const sourceStats = useMemo(() => computeStats(input), [input]);
  const newHydration = targetHydrationPct / 100;
  const dist: DeltaDistribution = distFlourId
    ? { mode: 'single', flourId: distFlourId }
    : { mode: 'pro-rata' };

  const result = useMemo(
    () =>
      convMode === 'fixed-mass'
        ? convertFixedMass(input, newHydration, dist)
        : convertFixedPff(input, newHydration),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [input, newHydration, convMode, distFlourId],
  );

  // '직접 입력'도 실제로 선택 가능하도록 파생값이 아니라 상태로 들고, 수분율 변경 시 동기화한다
  const [presetSel, setPresetSel] = useState<'dur' | 'liquide' | 'custom'>('dur');
  useEffect(() => {
    setPresetSel(targetHydrationPct === 50 ? 'dur' : targetHydrationPct === 100 ? 'liquide' : 'custom');
  }, [targetHydrationPct]);

  const handleSave = (data: { name: string; tags: string[]; note?: string }) => {
    if (!result.ok) return;
    const recipe = recipeFromConversion(result.output, data, pieces, newId(), new Date().toISOString());
    if (api.save(recipe)) toast(L('변환 결과를 새 레시피로 저장했습니다'));
  };

  const convertedName = convertedDoughName(name, targetHydrationPct);
  const canShare = canShareText();
  const shareConverted = () => {
    if (!result.ok) return;
    void shareOrCopy(
      convertedName,
      ficheText(convertedName, result.output, result.after, {
        pieces,
        precision,
        basis: settings.pctBasis,
      }),
      toast,
    );
  };
  const sendConverted = () => {
    if (!result.ok) return;
    onSendToCalculator({ name: convertedName, input: structuredClone(result.output), pieces });
  };

  return (
    <div className="no-print space-y-6">
      {/* 소스 선택 + 변환 설정 */}
      <section className="space-y-4 rounded-lg border border-line bg-white p-4">
        <div className="flex flex-wrap items-end gap-2">
          <TextField
            label={L('레시피 이름')}
            value={name}
            onChange={editName}
            className="min-w-[180px] flex-1"
          />
          <Button onClick={() => setLoadOpen(true)}>{L('불러오기')}</Button>
          <Button onClick={() => setEditOpen((v) => !v)}>
            {editOpen ? L('편집 닫기') : L('원본 직접 편집')}
          </Button>
        </div>

        {editOpen && (
          <div className="rounded border border-line bg-paper p-4">
            <IngredientForm
              input={input}
              onChange={editInput}
              stats={sourceStats}
              precision={precision}
              basis={settings.pctBasis}
            />
          </div>
        )}

        <div className="flex flex-wrap items-end gap-3">
          <div>
            <span className="mb-1 block text-xs font-medium text-ink/70">{L('목표 르방 수분율')}</span>
            <div className="flex items-center gap-2">
              <Segmented<'dur' | 'liquide' | 'custom'>
                ariaLabel={L('목표 르방 수분율 프리셋')}
                value={presetSel}
                onChange={(v) => {
                  setPresetSel(v);
                  if (v === 'dur') setTargetHydrationPct(50);
                  else if (v === 'liquide') setTargetHydrationPct(100);
                }}
                options={[
                  { value: 'dur', label: L('뒤흐 50%') },
                  { value: 'liquide', label: L('리퀴드 100%') },
                  { value: 'custom', label: L('직접 입력') },
                ]}
              />
              <NumberField
                value={targetHydrationPct}
                onChange={setTargetHydrationPct}
                unit="%"
                min={1}
                className="w-24"
                ariaLabel={L('목표 르방 수분율 (%)')}
              />
            </div>
          </div>
          <div>
            <span className="mb-1 block text-xs font-medium text-ink/70">{L('변환 모드')}</span>
            <Segmented<ConvMode>
              ariaLabel={L('변환 모드')}
              value={convMode}
              onChange={setConvMode}
              options={[
                { value: 'fixed-mass', label: L('르방 질량 고정') },
                { value: 'fixed-pff', label: L('PFF 고정') },
              ]}
            />
          </div>
          {convMode === 'fixed-mass' && input.flours.length > 1 && (
            <label className="block">
              <span className="mb-1 block text-xs font-medium text-ink/70">{L('ΔF 배분')}</span>
              <select
                value={distFlourId}
                onChange={(e) => setDistFlourId(e.target.value)}
                className="min-h-[44px] rounded border border-line bg-white px-3 text-base focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-brass"
              >
                <option value="">{L('모든 밀가루에 비례 배분 (기본)')}</option>
                {input.flours.map((f, i) => (
                  <option key={f.id} value={f.id}>
                    {LF("'%@'에서만 증감", flourLabel(f, i))}
                  </option>
                ))}
              </select>
            </label>
          )}
        </div>
        <p className="text-xs text-ink/70">{modeDesc(convMode)}</p>
      </section>

      {result.ok ? (
        <>
          <BeforeAfter result={result} inputBefore={input} precision={precision} />
          <InvariantChecklist result={result} precision={precision} />
          <AdviceNotes result={result} mode={convMode} precision={precision} />
          <div className="flex flex-wrap gap-2">
            <Button variant="primary" onClick={() => setSaveOpen(true)}>
              {L('변환 결과를 새 레시피로 저장')}
            </Button>
            <Button onClick={sendConverted}>{L('계산기로 보내기')}</Button>
            <Button onClick={shareConverted}>{canShare ? L('배합표 공유') : L('배합표 복사')}</Button>
          </div>
        </>
      ) : (
        <ErrorPanel
          error={result.error}
          input={input}
          precision={precision}
          onApplyMax={(grams) => editInput(withLevainMass(input, grams))}
        />
      )}

      <SaveRecipeDialog
        open={saveOpen}
        onClose={() => setSaveOpen(false)}
        title={L('변환 결과 저장')}
        initialName={convertedName}
        initialTags={tags}
        preview={
          result.ok && pieces !== undefined && pieces > 0 ? (
            <p className="text-sm tabular-nums text-ink/80">
              {LF('분할 %@개 — 개당', String(pieces))}{' '}
              <span className="font-semibold text-brass">
                {fmtGrams(result.after.doughWeight / pieces, precision)} g
              </span>
            </p>
          ) : undefined
        }
        onSave={(d) => handleSave(d)}
      />

      <RecipePickerDialog
        open={loadOpen}
        onClose={() => setLoadOpen(false)}
        recipes={api.recipes}
        precision={precision}
        onPick={loadRecipe}
        topAction={{ label: L('계산기 배합 가져오기'), onSelect: adoptCalcDough }}
      />
    </div>
  );
}

// ── 보존 체크리스트 ────────────────────────────────────────────────

function InvariantChecklist({
  result,
  precision,
}: {
  result: Extract<ReturnType<typeof convertFixedMass>, { ok: true }>;
  precision: Precision;
}) {
  const { before, after } = result;
  const items: Array<{ label: string; b: number; a: number; unit: string }> = [
    { label: L('총 밀가루'), b: before.totalFlour, a: after.totalFlour, unit: 'g' },
    { label: L('총 물'), b: before.totalWater, a: after.totalWater, unit: 'g' },
    { label: L('총 수분율'), b: before.hydrationPct, a: after.hydrationPct, unit: '%' },
    { label: L('총 반죽 무게'), b: before.doughWeight, a: after.doughWeight, unit: 'g' },
  ];
  return (
    <section className="rounded-lg border border-line bg-white p-4">
      <h2 className="font-display text-sm font-semibold uppercase tracking-widest text-bottle">
        {L('보존되는 값')}
      </h2>
      <ul className="mt-2 grid gap-1.5 text-sm sm:grid-cols-2">
        {items.map((it) => {
          const kept = Math.abs(it.a - it.b) < 0.01;
          const value = it.unit === 'g' ? `${fmtGrams(it.a, precision)} g` : fmtPct(it.a);
          return (
            <li key={it.label} className="flex items-center gap-2 tabular-nums">
              <span
                aria-hidden="true"
                className={`inline-flex h-5 w-5 items-center justify-center rounded-full text-xs font-bold ${
                  kept ? 'bg-bottle text-paper' : 'bg-danger text-white'
                }`}
              >
                {kept ? '✓' : '!'}
              </span>
              <span>
                {it.label} {value} {kept ? L('유지') : L('변동')}
              </span>
            </li>
          );
        })}
      </ul>
    </section>
  );
}

// ── PFF·풍미 안내 ─────────────────────────────────────────────────

function AdviceNotes({
  result,
  mode,
  precision,
}: {
  result: Extract<ReturnType<typeof convertFixedMass>, { ok: true }>;
  mode: ConvMode;
  precision: Precision;
}) {
  const { before, after, output } = result;
  const pffUp = after.pffPct > before.pffPct + 0.005;
  const pffDown = after.pffPct < before.pffPct - 0.005;
  const pffChanged = pffUp || pffDown;

  return (
    <div className="space-y-3">
      <div className="rounded border border-bottle/30 bg-bottle/5 p-3 text-sm">
        {mode === 'fixed-mass' ? (
          pffChanged ? (
            <p>
              {LR(
                pffUp
                  ? '르방 양은 같지만 발효종 밀가루 비율(PFF)이 %@로 올라갑니다. 같은 온도라면 1차 발효가 다소 빨라질 수 있습니다.'
                  : '르방 양은 같지만 발효종 밀가루 비율(PFF)이 %@로 내려갑니다. 같은 온도라면 1차 발효가 다소 느려질 수 있습니다.',
                <strong className="tabular-nums">
                  {fmtPct(before.pffPct)} → {fmtPct(after.pffPct)}
                </strong>,
              )}
            </p>
          ) : (
            <p>{L('발효종 밀가루 비율(PFF)이 사실상 변하지 않아 발효 속도 특성이 유지됩니다.')}</p>
          )
        ) : (
          <p>
            {LR(
              '발효종 밀가루 비율(PFF %@)이 유지되어 발효 속도 특성이 비슷하게 유지됩니다. 르방은 %@을 수분율 %@로 준비하세요.',
              <span className="tabular-nums">{fmtPct(after.pffPct)}</span>,
              <strong className="tabular-nums">
                {LF(
                  '%@ g 대신 %@ g',
                  fmtGrams(before.levainFlour + before.levainWater, precision),
                  fmtGrams(output.levain.grams, precision),
                )}
              </strong>,
              `${(output.levain.hydration * 100).toFixed(0)}%`,
            )}
          </p>
        )}
      </div>
      <div className="rounded border border-line bg-white p-3 text-sm text-ink/70">
        {L(
          '르방 뒤흐는 초산(acetic acid) 생성이 상대적으로 우세해 산미가 날카롭고 향이 강해지는 경향이 있고, 르방 리퀴드는 젖산(lactic acid) 우세로 산미가 부드럽습니다.',
        )}
      </div>
    </div>
  );
}

// ── 오류 안내 ─────────────────────────────────────────────────────

function ErrorPanel({
  error,
  input,
  precision,
  onApplyMax,
}: {
  error: ConvertError;
  input: DoughInput;
  precision: Precision;
  onApplyMax: (grams: number) => void;
}) {
  let message: string;
  let maxLevain: number | null = null;

  if (error.code === 'F_ADD_NEGATIVE') {
    message = L('르방 속 밀가루가 총 밀가루를 초과합니다. 르방 양을 줄이세요.');
    maxLevain = error.maxLevainGrams;
  } else if (error.code === 'W_ADD_NEGATIVE') {
    message = L(
      '본반죽 물이 부족해서 이 수분율로 변환할 수 없습니다. 르방 양을 줄이거나 총 수분율을 높이세요.',
    );
    maxLevain = error.maxLevainGrams;
  } else {
    const flour = input.flours.find((f) => f.id === error.flourId);
    message = LF(
      "'%@'에서 %@ g을 빼야 하지만 %@ g뿐입니다. 비례 배분을 사용하거나 다른 밀가루를 선택하세요.",
      (flour && flourNameValue(flour.name)) || L('선택한 밀가루'),
      fmtGrams(error.needed, precision),
      fmtGrams(error.available, precision),
    );
  }

  return (
    <section className="space-y-3 rounded-lg border border-danger/40 bg-danger/5 p-4">
      <p className="text-sm font-medium text-danger">{message}</p>
      {maxLevain !== null && Number.isFinite(maxLevain) && (
        <div className="flex flex-wrap items-center gap-3 text-sm">
          <span className="tabular-nums">
            {L('변환 가능한 최대 르방:')} <strong>{fmtGrams(maxLevain, precision)} g</strong>
            <span className="text-ink/70"> {L('(총 밀가루·총 물 유지 기준)')}</span>
          </span>
          <Button small onClick={() => onApplyMax(maxLevain)}>
            {L('최대 르방 질량 적용')}
          </Button>
        </div>
      )}
    </section>
  );
}
