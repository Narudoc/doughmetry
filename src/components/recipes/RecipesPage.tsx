import { memo, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { RecipesApi } from '../../hooks/useRecipes';
import type { DoughInput } from '../../lib/dough';
import type { Precision } from '../../lib/format';
import { fmtDate } from '../../lib/format';
import { L, LF, LN } from '../../lib/i18n';
import { newId } from '../../lib/id';
import { OCR_FIRST_DOWNLOAD_MB, OcrError, recognizeImage, type OcrPhase } from '../../lib/ocr';
import { cleanForParsing, parseRecipeText } from '../../lib/recipeParser';
import { OCR_READY_KEY, backupNudge, exportJson, importJson, loadJson, saveJson } from '../../lib/storage';
import type { Recipe, Settings } from '../../types';
import { Button } from '../ui/Button';
import { ConfirmDialog, Dialog, PromptDialog } from '../ui/Dialog';
import { useLang } from '../ui/Lang';
import { TextField } from '../ui/fields';
import { ImportReviewDialog, type ImportedDraft } from './ImportReviewDialog';
import { recipeSummaryText } from './RecipePickerDialog';

interface Props {
  api: RecipesApi;
  settings: Settings;
  onOpenInCalculator: (r: Recipe) => void;
  onSendToConverter: (r: Recipe) => void;
  /** 전체 내보내기(백업)를 마쳤다 — 백업 안내의 기준 시각이 된다 */
  onExportedAll: () => void;
  toast: (message: string) => void;
}

type CardAction = 'open' | 'convert' | 'rename' | 'duplicate' | 'export' | 'delete';

function downloadText(filename: string, text: string) {
  const blob = new Blob([text], { type: 'application/json' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.click();
  URL.revokeObjectURL(url);
}

export function RecipesPage({
  api,
  settings,
  onOpenInCalculator,
  onSendToConverter,
  onExportedAll,
  toast,
}: Props) {
  const [query, setQuery] = useState('');
  const [activeTag, setActiveTag] = useState<string | null>(null);
  const [renameTarget, setRenameTarget] = useState<Recipe | null>(null);
  const [deleteTarget, setDeleteTarget] = useState<Recipe | null>(null);
  const [importError, setImportError] = useState<string | null>(null);
  const fileRef = useRef<HTMLInputElement>(null);

  // AI 레시피 가져오기 (사진·텍스트 → 규칙 기반 파서 → 확인 후 저장)
  const imageRef = useRef<HTMLInputElement>(null);
  const [textImportOpen, setTextImportOpen] = useState(false);
  const [reviewDraft, setReviewDraft] = useState<ImportedDraft | null>(null);
  const [aiImportFail, setAiImportFail] = useState<{
    message: string;
    recognizedText?: string;
  } | null>(null);
  const [ocr, setOcr] = useState<{ progress: number; phase: OcrPhase } | null>(null);
  const [ocrNoticeOpen, setOcrNoticeOpen] = useState(false);

  // 어느 탭에서 저장했든 여기서 알린다 — 이 페이지는 다른 탭을 보는 동안에도 마운트되어 있다
  useEffect(() => {
    if (api.writeFailCount > 0) toast(L('저장 공간에 쓰지 못했습니다 — JSON으로 내보내 백업하세요'));
  }, [api.writeFailCount, toast]);

  const allTags = useMemo(
    () => [...new Set(api.recipes.flatMap((r) => r.tags ?? []))].sort(),
    [api.recipes],
  );
  // 고른 태그가 목록에서 사라지면(그 태그의 마지막 레시피 삭제·덮어쓰기·가져오기) 필터를 푼다 — 칩 줄이 없어져
  // 끌 방법이 없는 채로 남은 레시피가 전부 숨지 않게. 그리는 값(shownTag)부터 풀어 빈 목록이 깜박이지 않는다
  const shownTag = activeTag !== null && allTags.includes(activeTag) ? activeTag : null;
  useEffect(() => {
    if (activeTag !== shownTag) setActiveTag(shownTag);
  }, [activeTag, shownTag]);

  const nudge = useMemo(
    () => backupNudge(api.recipes, settings.lastExportAt, new Date()),
    [api.recipes, settings.lastExportAt],
  );

  const exportAll = () => {
    downloadText('doughmetry-recipes.json', exportJson(api.recipes));
    onExportedAll();
    toast(L('전체 레시피를 JSON으로 내보냈습니다'));
  };

  // 카드는 memo로 감싸고 동작은 하나의 안정된 함수로 넘긴다 — 계산기 입력마다 모든 카드가 다시 그려지지 않게
  const actionsRef = useRef<Record<CardAction, (r: Recipe) => void>>(null!);
  actionsRef.current = {
    open: onOpenInCalculator,
    convert: onSendToConverter,
    rename: setRenameTarget,
    delete: setDeleteTarget,
    duplicate: (r) => {
      api.duplicate(r.id);
      toast(LF("'%@' 레시피를 복제했습니다", r.name));
    },
    export: (r) => downloadText(`${r.name}.json`, exportJson([r])),
  };
  const onCardAction = useCallback((k: CardAction, r: Recipe) => actionsRef.current[k](r), []);

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    return api.recipes
      .filter((r) => {
        if (shownTag && !(r.tags ?? []).includes(shownTag)) return false;
        if (!q) return true;
        const haystack = [r.name, r.note ?? '', ...(r.tags ?? [])].join(' ').toLowerCase();
        return haystack.includes(q);
      })
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
  }, [api.recipes, query, shownTag]);

  const handleImportFile = async (file: File) => {
    let text: string;
    try {
      text = await file.text();
    } catch {
      setImportError(L('파일을 읽을 수 없습니다'));
      return;
    }
    const res = importJson(text);
    if (res.ok) {
      const { added, updated, skipped } = api.importAll(res.recipes);
      setImportError(null);
      if (added + updated === 0) {
        toast(LN('가져올 새 내용이 없습니다 — %d개 모두 이미 있는 버전이라 건너뜀', skipped));
      } else {
        const parts = [
          added > 0 && LF('%d개 추가', added),
          updated > 0 && LF('%d개 갱신', updated),
          skipped > 0 && LF('%d개는 이미 있는 버전이라 건너뜀', skipped),
        ].filter(Boolean);
        toast(LF('레시피를 가져왔습니다 — %@', parts.join(', ')));
      }
    } else {
      setImportError(res.reason);
    }
  };

  /** 텍스트 → 파서 → 확인 다이얼로그 (사진·텍스트 공통 경로) */
  const handleRecognizedText = (raw: string) => {
    const text = cleanForParsing(raw);
    const parsed = parseRecipeText(text);
    if (parsed.matchedLineCount === 0) {
      setAiImportFail({
        message: L('재료를 인식하지 못했습니다. 재료와 g 수량이 줄 단위로 적힌 텍스트가 필요합니다.'),
        recognizedText: text.trim() || undefined,
      });
      return;
    }
    setAiImportFail(null);
    setReviewDraft({
      name: parsed.name ?? '',
      input: parsed.input,
      note: parsed.methodNote ?? '',
      pieces: parsed.pieces ?? 0,
      recognizedText: text,
    });
  };

  const pickImage = () => {
    if (loadJson<boolean>(OCR_READY_KEY) === true) imageRef.current?.click();
    else setOcrNoticeOpen(true);
  };

  const handleImageFile = async (file: File) => {
    setOcr({ progress: 0, phase: 'download' });
    try {
      const text = await recognizeImage(file, (progress, phase) => setOcr({ progress, phase }));
      saveJson(OCR_READY_KEY, true);
      // iOS와 동일하게 '글자 없음'은 사진 경로에서만 판정한다
      if (text.trim() === '') {
        setAiImportFail({ message: L('사진에서 글자를 찾지 못했습니다.') });
        return;
      }
      handleRecognizedText(text);
    } catch (e) {
      setAiImportFail({
        message:
          e instanceof OcrError && e.kind === 'unreadable-image'
            ? L('이미지를 읽을 수 없습니다. 다른 사진으로 다시 시도하세요.')
            : LF(
                '문자 인식 데이터(첫 사용 시 약 %d MB)를 내려받지 못했습니다. 네트워크 연결을 확인한 뒤 다시 시도하세요.',
                OCR_FIRST_DOWNLOAD_MB,
              ),
      });
    } finally {
      setOcr(null);
    }
  };

  const handleReviewSave = (
    name: string,
    input: DoughInput,
    note: string | undefined,
    pieces: number | undefined,
  ) => {
    const now = new Date().toISOString();
    const recipe: Recipe = {
      id: newId(),
      schemaVersion: 2,
      name,
      note,
      createdAt: now,
      updatedAt: now,
      ...structuredClone(input),
      pieces,
    };
    if (api.save(recipe)) toast(LF("'%@' 레시피를 가져왔습니다", name));
  };

  return (
    <div className="no-print space-y-5">
      <div className="flex flex-wrap items-center gap-2">
        <TextField
          value={query}
          onChange={setQuery}
          placeholder={L('이름·태그·메모 검색')}
          ariaLabel={L('레시피 검색')}
          className="min-w-[200px] flex-1"
        />
        <Button disabled={ocr !== null} onClick={pickImage}>
          {ocr === null
            ? L('사진에서 가져오기')
            : ocr.phase === 'download'
              ? L('인식 엔진 내려받는 중…')
              : ocr.phase === 'loading'
                ? LF('인식 데이터 준비 중… %d%%', Math.round(ocr.progress * 100))
                : LF('사진 인식 중… %d%%', Math.round(ocr.progress * 100))}
        </Button>
        <Button disabled={ocr !== null} onClick={() => setTextImportOpen(true)}>
          {L('텍스트에서 가져오기')}
        </Button>
        <Button disabled={ocr !== null} onClick={() => fileRef.current?.click()}>
          {L('JSON 가져오기')}
        </Button>
        <Button disabled={api.recipes.length === 0} onClick={exportAll}>
          {L('전체 내보내기')}
        </Button>
        <input
          ref={fileRef}
          type="file"
          accept=".json,application/json"
          className="hidden"
          onChange={(e) => {
            const f = e.target.files?.[0];
            if (f) void handleImportFile(f);
            e.target.value = '';
          }}
        />
        <input
          ref={imageRef}
          type="file"
          accept="image/*"
          className="hidden"
          onChange={(e) => {
            const f = e.target.files?.[0];
            if (f) void handleImageFile(f);
            e.target.value = '';
          }}
        />
      </div>

      {nudge.show && (
        <div className="space-y-2 rounded border border-line bg-white p-3 text-sm text-ink">
          <p>
            {LN(
              '레시피는 이 브라우저에만 저장됩니다. Safari 등 브라우저는 한동안 방문하지 않은 사이트의 데이터를 지울 수 있어요 — 마지막 백업 이후 바뀐 레시피 %d개.',
              nudge.changed,
            )}
          </p>
          <div className="flex flex-wrap items-center gap-3">
            <Button variant="primary" onClick={exportAll}>
              {L('전체 내보내기')}
            </Button>
            <span className="text-xs tabular-nums text-ink/70">
              {settings.lastExportAt
                ? LF('마지막 백업: %@', fmtDate(settings.lastExportAt))
                : L('아직 백업한 적 없음')}
            </span>
          </div>
        </div>
      )}

      {api.writeFailed && (
        <div className="rounded border border-danger/40 bg-danger/5 p-3 text-sm text-danger">
          {L(
            '이 브라우저 저장 공간에 쓰지 못했습니다 — 최근 변경은 새로 고치면 사라지니 전체 내보내기로 백업하세요.',
          )}
        </div>
      )}

      {importError && (
        <div className="rounded border border-danger/40 bg-danger/5 p-3 text-sm text-danger">
          {LF('가져오기 실패: %@', importError)}
        </div>
      )}

      {aiImportFail && (
        <div className="space-y-2 rounded border border-danger/40 bg-danger/5 p-3 text-sm">
          <p className="font-medium text-danger">{aiImportFail.message}</p>
          {aiImportFail.recognizedText && (
            <details>
              <summary className="cursor-pointer text-xs text-ink/70">{L('인식된 원본 텍스트')}</summary>
              <pre className="mt-1 max-h-40 overflow-y-auto whitespace-pre-wrap rounded bg-white p-2 text-xs text-ink/70">
                {aiImportFail.recognizedText}
              </pre>
            </details>
          )}
          <Button small onClick={() => setAiImportFail(null)}>
            {L('닫기')}
          </Button>
        </div>
      )}

      {allTags.length > 0 && (
        <div className="flex flex-wrap gap-1.5" role="group" aria-label={L('태그 필터')}>
          <TagChip label={L('전체')} active={shownTag === null} onClick={() => setActiveTag(null)} />
          {allTags.map((t) => (
            <TagChip
              key={t}
              label={t}
              active={shownTag === t}
              onClick={() => setActiveTag(shownTag === t ? null : t)}
            />
          ))}
        </div>
      )}

      <h2 className="sr-only">{L('저장된 레시피 목록')}</h2>
      {filtered.length === 0 ? (
        <p className="rounded-lg border border-dashed border-line bg-white/50 p-8 text-center text-sm text-ink/70">
          {api.recipes.length === 0
            ? L('저장된 레시피가 없습니다. 계산기에서 레시피를 만들어 저장해 보세요.')
            : L('검색 결과가 없습니다.')}
        </p>
      ) : (
        <ul className="grid grid-cols-1 gap-3 sm:grid-cols-2">
          {filtered.map((r) => (
            <RecipeCard key={r.id} recipe={r} precision={settings.precision} onAction={onCardAction} />
          ))}
        </ul>
      )}

      <PromptDialog
        open={renameTarget !== null}
        onClose={() => setRenameTarget(null)}
        title={L('이름 변경')}
        label={L('레시피 이름')}
        initialValue={renameTarget?.name ?? ''}
        submitLabel={L('변경')}
        onSubmit={(name) => {
          if (renameTarget) {
            api.rename(renameTarget.id, name);
            toast(L('이름을 변경했습니다'));
          }
        }}
      />
      <ConfirmDialog
        open={deleteTarget !== null}
        onClose={() => setDeleteTarget(null)}
        title={L('레시피 삭제')}
        message={LF("'%@' 레시피를 삭제할까요? 되돌릴 수 없습니다.", deleteTarget?.name ?? '')}
        onConfirm={() => {
          if (deleteTarget) {
            api.remove(deleteTarget.id);
            toast(LF("'%@' 레시피를 삭제했습니다", deleteTarget.name));
          }
        }}
      />
      <ConfirmDialog
        open={ocrNoticeOpen}
        onClose={() => setOcrNoticeOpen(false)}
        title={L('사진에서 가져오기')}
        message={LF(
          '처음 한 번 문자 인식 데이터 약 %d MB를 내려받습니다. 이후에는 브라우저에 저장되어 바로 인식합니다. (Wi-Fi 권장)',
          OCR_FIRST_DOWNLOAD_MB,
        )}
        confirmLabel={L('계속')}
        confirmVariant="primary"
        onConfirm={() => imageRef.current?.click()}
      />
      <TextImportDialog
        open={textImportOpen}
        onClose={() => setTextImportOpen(false)}
        onSubmit={handleRecognizedText}
      />
      {reviewDraft !== null && (
        <ImportReviewDialog
          onClose={() => setReviewDraft(null)}
          draft={reviewDraft}
          settings={settings}
          onSave={handleReviewSave}
        />
      )}
    </div>
  );
}

/** 텍스트 붙여넣기 입력 다이얼로그 */
function TextImportDialog({
  open,
  onClose,
  onSubmit,
}: {
  open: boolean;
  onClose: () => void;
  onSubmit: (text: string) => void;
}) {
  const [text, setText] = useState('');
  useEffect(() => {
    if (open) setText('');
  }, [open]);

  return (
    <Dialog
      open={open}
      onClose={onClose}
      title={L('텍스트에서 가져오기')}
      confirmDismiss={text.trim() !== ''}
      footer={
        <>
          <Button onClick={onClose}>{L('취소')}</Button>
          <Button
            variant="primary"
            disabled={text.trim() === ''}
            onClick={() => {
              onClose();
              onSubmit(text);
            }}
          >
            {L('분석')}
          </Button>
        </>
      }
    >
      <textarea
        value={text}
        onChange={(e) => setText(e.target.value)}
        rows={10}
        autoFocus
        placeholder={L(
          '레시피 텍스트를 붙여넣으세요\n\n예)\n캉파뉴\nT65 900g\n물 620g\n소금 20g\n르방 리퀴드 200g',
        )}
        className="w-full rounded border border-line bg-white px-3 py-2 text-sm focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-brass"
      />
      {/* 클립보드 읽기를 지원하는 브라우저만 — 저장은 여전히 확인 다이얼로그를 거친다 */}
      {text.trim() === '' && typeof navigator.clipboard?.readText === 'function' && (
        <Button
          className="mt-2"
          onClick={async () => {
            let pasted: string;
            try {
              pasted = await navigator.clipboard.readText();
            } catch {
              return; // 권한 거부 — 직접 붙여넣으면 된다
            }
            if (pasted.trim() === '') return;
            onClose();
            onSubmit(pasted);
          }}
        >
          {L('붙여넣고 분석')}
        </Button>
      )}
    </Dialog>
  );
}

function TagChip({ label, active, onClick }: { label: string; active: boolean; onClick: () => void }) {
  return (
    <button
      type="button"
      aria-pressed={active}
      onClick={onClick}
      className={`min-h-[36px] rounded-full border px-3 text-xs font-medium transition-colors motion-reduce:transition-none ${
        active
          ? 'border-bottle bg-bottle text-paper'
          : 'border-line bg-white text-ink/70 hover:border-bottle/40'
      }`}
    >
      {label}
    </button>
  );
}

interface CardProps {
  recipe: Recipe;
  precision: Precision;
  onAction: (action: CardAction, recipe: Recipe) => void;
}

const RecipeCard = memo(function RecipeCard({ recipe, precision, onAction }: CardProps) {
  // memo라 props가 같으면 다시 그리지 않는다 — 언어가 바뀌면 요약 줄과 버튼 글자를 다시 그리게 한다
  const lang = useLang();
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const summary = useMemo(() => recipeSummaryText(recipe, precision), [recipe, precision, lang]);

  return (
    <li className="min-w-0 rounded-lg border border-line bg-white p-4">
      <div className="flex items-start justify-between gap-2">
        <h3 className="min-w-0 font-semibold [overflow-wrap:anywhere]">{recipe.name}</h3>
        <span className="shrink-0 text-xs tabular-nums text-ink/70">{fmtDate(recipe.updatedAt)}</span>
      </div>
      {recipe.tags && recipe.tags.length > 0 && (
        <div className="mt-1 flex flex-wrap gap-1">
          {recipe.tags.map((t) => (
            <span key={t} className="rounded-full bg-bottle/10 px-2 py-0.5 text-xs text-bottle">
              {t}
            </span>
          ))}
        </div>
      )}
      <p className="mt-2 text-sm tabular-nums text-ink/70">{summary}</p>
      {recipe.note && <p className="mt-1 truncate text-xs text-ink/70">{recipe.note}</p>}
      <div className="mt-3 flex flex-wrap gap-1.5">
        <Button small onClick={() => onAction('open', recipe)}>
          {L('계산기로')}
        </Button>
        <Button small onClick={() => onAction('convert', recipe)}>
          {L('변환기로')}
        </Button>
        <Button small variant="ghost" onClick={() => onAction('rename', recipe)}>
          {L('이름 변경')}
        </Button>
        <Button small variant="ghost" onClick={() => onAction('duplicate', recipe)}>
          {L('복제')}
        </Button>
        <Button small variant="ghost" onClick={() => onAction('export', recipe)}>
          JSON
        </Button>
        <Button
          small
          variant="ghost"
          className="text-danger hover:bg-danger/5"
          onClick={() => onAction('delete', recipe)}
        >
          {L('삭제')}
        </Button>
      </div>
    </li>
  );
});
