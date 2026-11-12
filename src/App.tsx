import { useCallback, useEffect, useRef, useState } from 'react';
import { CalculatorPage } from './components/calculator/CalculatorPage';
import { ConverterPage } from './components/converter/ConverterPage';
import { RecipesPage } from './components/recipes/RecipesPage';
import { Fr } from './components/ui/Fr';
import { LR, LangContext } from './components/ui/Lang';
import { ToastStack, useToasts } from './components/ui/Toast';
import { useHashTab, type TabId } from './hooks/useHashTab';
import { usePersistedState } from './hooks/usePersistedState';
import { useRecipes } from './hooks/useRecipes';
import { useWakeLock, wakeLockSupported } from './hooks/useWakeLock';
import { L, LANGUAGES, LF, detectLang, setCurrentLang, type Lang } from './lib/i18n';
import { DRAFT_KEY, SETTINGS_KEY } from './lib/storage';
import {
  calcSaveStatus,
  calcStateFromDough,
  calcStateFromRecipe,
  converterDoughFromCalc,
  converterDoughFromRecipe,
  defaultCalcState,
  defaultSettings,
  isCalcDirty,
  loadOverDirtyPrompt,
  resetCalcState,
  sanitizeCalcState,
  sanitizeSettings,
  sendToCalcPrompt,
  type CalcState,
  type ConverterDough,
} from './state';
import type { Recipe, Settings } from './types';

const TABS: TabId[] = ['calc', 'convert', 'recipes'];

function tabLabel(id: TabId): string {
  switch (id) {
    case 'calc':
      return L('레시피 계산기');
    case 'convert':
      return L('르방 변환기');
    case 'recipes':
      return L('저장된 레시피');
  }
}

/** 헤더 설정 묶음(자릿수·% 기준·언어)의 선택지 버튼 */
const settingOption = (selected: boolean) =>
  `min-h-[36px] whitespace-nowrap rounded px-2.5 font-medium transition-colors motion-reduce:transition-none ${
    selected ? 'bg-paper text-bottle' : 'text-paper/70 hover:text-paper'
  }`;

const FOOTER_LINK =
  'inline-flex min-h-[36px] items-center underline underline-offset-2 hover:text-bottle';

export interface ConverterSource extends ConverterDough {
  seq: number;
}

export default function App() {
  const [tab, setTab] = useHashTab();
  const { toasts, show } = useToasts();
  const api = useRecipes();
  const [settings, setSettings] = usePersistedState<Settings>(
    SETTINGS_KEY,
    defaultSettings,
    sanitizeSettings,
    { syncTabs: true },
  );
  // 고른 언어가 없으면 브라우저 선호 언어. L()이 읽는 전역 언어를 그리는 도중에 맞춘다 — 바로 아래 계산기 첫 상태
  // (예시 이름)와 자식들이 이 언어로 그려진다. 값이 같으면 아무 일도 없어 여러 번 그려도 안전하다
  const [detectedLang] = useState(detectLang);
  const lang = settings.language ?? detectedLang;
  setCurrentLang(lang);
  const [calc, setCalc] = usePersistedState<CalcState>(
    DRAFT_KEY,
    defaultCalcState,
    sanitizeCalcState,
  );
  const [convSource, setConvSource] = useState<ConverterSource | null>(null);
  const convSeq = useRef(0);
  // 지원하지 않는 브라우저에는 지키지 못할 설정을 보이지 않는다
  const [canKeepAwake] = useState(() => wakeLockSupported());
  useWakeLock(tab === 'calc' && settings.keepScreenAwake);

  const panelRefs = {
    calc: useRef<HTMLDivElement>(null),
    convert: useRef<HTMLDivElement>(null),
    recipes: useRef<HTMLDivElement>(null),
  };
  // 다른 탭에서 넘겨받을 때만 새 탭의 맨 위에서 시작한다 — 탭 버튼·뒤로 가기는 브라우저의 스크롤 복원에 맡긴다
  const pendingHandoff = useRef<TabId | null>(null);
  const focusPanel = (t: TabId) => {
    window.scrollTo({ top: 0 });
    panelRefs[t].current?.focus({ preventScroll: true });
  };

  // 첫 화면(계산기)의 한국어 제목은 index.html의 제목과 같다 — 검색·공유 미리보기가 읽는 제목이다 (i18n.test.ts가 검사)
  useEffect(() => {
    document.documentElement.lang = lang;
    document.title =
      tab === 'calc'
        ? L('도우메트리 · Doughmetry — 사워도우 계산기')
        : LF('%@ · 도우메트리 Doughmetry', tabLabel(tab));
  }, [tab, lang]);

  useEffect(() => {
    // hashchange가 비동기로 오므로 이때는 새 탭의 hidden이 이미 풀려 있다
    if (pendingHandoff.current !== tab) return;
    pendingHandoff.current = null;
    focusPanel(tab);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [tab]);

  const handOff = useCallback(
    (target: TabId) => {
      if (tab === target) {
        focusPanel(target);
        return;
      }
      pendingHandoff.current = target;
      setTab(target);
    },
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [tab, setTab],
  );

  const sendToConverter = useCallback(
    (dough: ConverterDough) => {
      convSeq.current += 1;
      setConvSource({ ...dough, seq: convSeq.current });
      handOff('convert');
      show(LF("'%@' 배합을 변환기로 불러왔습니다", dough.name || L('이름 없는 배합')));
    },
    [handOff, show],
  );

  const openInCalculator = useCallback(
    (r: Recipe) => {
      if (isCalcDirty(calc, api.recipes) && !window.confirm(loadOverDirtyPrompt())) return;
      setCalc(calcStateFromRecipe(r));
      handOff('calc');
      show(LF("'%@' 레시피를 계산기로 열었습니다", r.name));
    },
    [calc, api.recipes, setCalc, handOff, show],
  );

  const sendToCalculator = useCallback(
    (dough: ConverterDough) => {
      if (isCalcDirty(calc, api.recipes) && !window.confirm(sendToCalcPrompt())) return;
      setCalc(calcStateFromDough(dough, calc));
      handOff('calc');
      show(LF("'%@'을(를) 계산기로 보냈습니다", dough.name));
    },
    [calc, api.recipes, setCalc, handOff, show],
  );

  const markExported = useCallback(
    () => setSettings((s) => ({ ...s, lastExportAt: new Date().toISOString() })),
    [setSettings],
  );

  const changeLanguage = (next: Lang) => {
    if (next === lang) return;
    // 손대지 않은 예시 배합은 새 언어의 예시로 바꾼다 — 그대로 두면 옛 언어 이름이 남아 고친 배합으로 보인다.
    // 판단은 옛 언어로, 새 예시는 새 언어로 만든다
    const untouchedExample = calcSaveStatus(calc, api.recipes) === 'example';
    setCurrentLang(next);
    if (untouchedExample) setCalc(resetCalcState(false));
    setSettings((s) => ({ ...s, language: next }));
  };

  /** 한국어 화면의 푸터 링크에 붙이는 영어 병기 — 영어 화면에서는 라벨이 이미 영어다 */
  const enGloss = (text: string) =>
    lang === 'ko' ? (
      <>
        &nbsp;<i lang="en">{text}</i>
      </>
    ) : null;

  return (
    <LangContext.Provider value={lang}>
      <div className="flex min-h-screen flex-col">
        <header className="no-print bg-bottle text-paper">
          <div className="mx-auto w-full max-w-5xl px-4 pt-5">
            <div className="flex flex-wrap items-start justify-between gap-3">
              <div>
                <h1 className="font-display text-2xl font-bold uppercase tracking-[0.2em]">
                  Doughmetry
                </h1>
                <p className="mt-0.5 text-xs text-paper/70">
                  {LR('도우메트리 — 사워도우 레시피 계산기 · %@', <Fr>pain au levain</Fr>)}
                </p>
              </div>
              <div className="mt-1 flex flex-wrap gap-2 sm:flex-col sm:items-end sm:gap-1">
                <div className="flex flex-wrap gap-2 sm:justify-end sm:gap-1">
                  <div
                    role="radiogroup"
                    aria-label={L('언어')}
                    className="inline-flex rounded border border-paper/30 p-0.5 text-xs"
                  >
                    {LANGUAGES.map((l) => (
                      <button
                        key={l.id}
                        type="button"
                        role="radio"
                        lang={l.id}
                        aria-checked={lang === l.id}
                        onClick={() => changeLanguage(l.id)}
                        className={settingOption(lang === l.id)}
                      >
                        {l.label}
                      </button>
                    ))}
                  </div>
                  <div
                    role="radiogroup"
                    aria-label={L('표시 자릿수')}
                    className="inline-flex rounded border border-paper/30 p-0.5 text-xs"
                  >
                    {([0.1, 1] as const).map((p) => (
                      <button
                        key={p}
                        type="button"
                        role="radio"
                        aria-checked={settings.precision === p}
                        onClick={() => setSettings({ ...settings, precision: p })}
                        className={`tabular-nums ${settingOption(settings.precision === p)}`}
                      >
                        {p === 0.1 ? '0.1 g' : '1 g'}
                      </button>
                    ))}
                  </div>
                </div>
                <div
                  role="radiogroup"
                  aria-label={L('% 표기 기준')}
                  title={L('표시만 바뀝니다 — 계산과 총 수분율·PFF는 항상 총 밀가루 기준입니다.')}
                  className="inline-flex rounded border border-paper/30 p-0.5 text-xs"
                >
                  {(['total', 'added'] as const).map((b) => (
                    <button
                      key={b}
                      type="button"
                      role="radio"
                      aria-checked={settings.pctBasis === b}
                      onClick={() => setSettings({ ...settings, pctBasis: b })}
                      className={settingOption(settings.pctBasis === b)}
                    >
                      {b === 'total' ? L('총 밀가루 %') : L('베이커스 %')}
                    </button>
                  ))}
                </div>
                {canKeepAwake && (
                  <div className="inline-flex rounded border border-paper/30 p-0.5 text-xs">
                    <button
                      type="button"
                      role="switch"
                      aria-checked={settings.keepScreenAwake}
                      // iOS 설정의 화면 켜두기 토글과 같은 문구 — 웹은 배합표가 있는 계산기 탭에서 켜 둔다
                      aria-label={L('배합표·레시피를 보는 동안 화면 켜두기')}
                      title={L('배합표·레시피를 보는 동안 화면 켜두기')}
                      onClick={() =>
                        setSettings({ ...settings, keepScreenAwake: !settings.keepScreenAwake })
                      }
                      className={`inline-flex min-h-[36px] items-center gap-2 whitespace-nowrap rounded px-2.5 font-medium transition-colors motion-reduce:transition-none ${
                        settings.keepScreenAwake ? 'text-paper' : 'text-paper/70 hover:text-paper'
                      }`}
                    >
                      <span
                        aria-hidden="true"
                        className={`relative h-4 w-7 shrink-0 rounded-full transition-colors motion-reduce:transition-none ${
                          settings.keepScreenAwake ? 'bg-paper' : 'bg-paper/30'
                        }`}
                      >
                        <span
                          className={`absolute top-0.5 h-3 w-3 rounded-full transition-[left] motion-reduce:transition-none ${
                            settings.keepScreenAwake ? 'left-3.5 bg-bottle' : 'left-0.5 bg-paper'
                          }`}
                        />
                      </span>
                      {L('화면 켜두기')}
                    </button>
                  </div>
                )}
              </div>
            </div>
            <nav className="mt-4 flex gap-1 overflow-x-auto" aria-label={L('주요 탭')}>
              {TABS.map((t) => (
                <button
                  key={t}
                  type="button"
                  onClick={() => setTab(t)}
                  aria-current={tab === t ? 'page' : undefined}
                  className={`min-h-[44px] whitespace-nowrap rounded-t px-4 text-sm font-medium transition-colors motion-reduce:transition-none ${
                    tab === t ? 'bg-paper text-bottle' : 'text-paper/70 hover:text-paper'
                  }`}
                >
                  {tabLabel(t)}
                </button>
              ))}
            </nav>
          </div>
        </header>

        <main className="mx-auto w-full max-w-5xl flex-1 px-4 py-6">
          {/* 배합표 인쇄는 계산기 탭에만 있다 — 다른 탭에서 ⌘P를 눌러도 빈 종이가 나오지 않게 */}
          {tab !== 'calc' && <p className="print-only text-sm">{L('배합표는 계산기 탭에서 인쇄하세요.')}</p>}
          <div
            ref={panelRefs.calc}
            hidden={tab !== 'calc'}
            tabIndex={-1}
            role="region"
            aria-label={tabLabel('calc')}
            className="outline-none focus-visible:ring-0 focus-visible:ring-offset-0"
          >
            <CalculatorPage
              state={calc}
              onChange={setCalc}
              settings={settings}
              api={api}
              onSendToConverter={sendToConverter}
              toast={show}
            />
          </div>
          <div
            ref={panelRefs.convert}
            hidden={tab !== 'convert'}
            tabIndex={-1}
            role="region"
            aria-label={tabLabel('convert')}
            className="outline-none focus-visible:ring-0 focus-visible:ring-offset-0"
          >
            <ConverterPage
              source={convSource}
              api={api}
              getCalcDough={() => converterDoughFromCalc(calc, api.recipes)}
              onSendToCalculator={sendToCalculator}
              settings={settings}
              toast={show}
            />
          </div>
          <div
            ref={panelRefs.recipes}
            hidden={tab !== 'recipes'}
            tabIndex={-1}
            role="region"
            aria-label={tabLabel('recipes')}
            className="outline-none focus-visible:ring-0 focus-visible:ring-offset-0"
          >
            <RecipesPage
              api={api}
              settings={settings}
              onExportedAll={markExported}
              onOpenInCalculator={openInCalculator}
              onSendToConverter={(r) => sendToConverter(converterDoughFromRecipe(r))}
              toast={show}
            />
          </div>
        </main>

        <footer className="no-print mx-auto w-full max-w-5xl space-y-1 px-4 pb-8 text-xs text-ink/70">
          <p>
            {L("레시피는 이 브라우저에만 저장됩니다 · 저장된 레시피 탭의 '전체 내보내기'로 백업하세요")}
          </p>
          <p>{L('한 번 열어 둔 뒤에는 오프라인에서도 동작합니다 (사진 인식 제외)')}</p>
          <nav aria-label={L('사이트 정보')} className="flex flex-wrap gap-x-4">
            <a href={`${import.meta.env.BASE_URL}privacy.html`} className={FOOTER_LINK}>
              {L('개인정보 처리방침')}
              {enGloss('Privacy')}
            </a>
            <a href={`${import.meta.env.BASE_URL}support.html`} className={FOOTER_LINK}>
              {L('지원')}
              {enGloss('Support')}
            </a>
            <a href="https://apps.apple.com/app/id6827977830" className={FOOTER_LINK}>
              {L('iPhone·iPad 앱')}
              {enGloss('App Store')}
            </a>
            <a href="https://github.com/Narudoc/doughmetry" className={FOOTER_LINK}>
              GitHub
            </a>
          </nav>
        </footer>
        {/* 화면 아래 고정 요약 바(SummaryBar, 계산기 탭·모바일)가 푸터 링크를 가리지 않게 */}
        {tab === 'calc' && <div className="no-print h-20 lg:hidden" aria-hidden="true" />}

        <ToastStack toasts={toasts} raised={tab === 'calc'} />
      </div>
    </LangContext.Provider>
  );
}
