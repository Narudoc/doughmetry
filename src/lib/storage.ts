import type { Extra, Flour, Liquid, Recipe, Yeast } from '../types';
import { levainTypeFor } from './dough';
import { L, LF } from './i18n';
import { newId } from './id';

export const RECIPES_KEY = 'levain-calc:recipes:v1';
export const DRAFT_KEY = 'levain-calc:draft:v1';
export const SETTINGS_KEY = 'levain-calc:settings:v1';
/** 사진 인식 데이터를 한 번 받아 둔 적이 있다 — 첫 내려받기 안내를 다시 띄우지 않는다 (브라우저가 캐시를 지웠을 수도 있는 근사값) */
export const OCR_READY_KEY = 'levain-calc:ocr-ready:v1';

export interface KeyValueStore {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

/**
 * 브라우저 저장소 — 없으면 null. 사이트 데이터를 막아 둔 브라우저(Safari '모든 쿠키 차단', Chrome의 사이트 데이터
 * 차단)는 localStorage를 읽는 것만으로 SecurityError를 던지므로(`typeof`로도 못 막는다) 접근 자체를 감싼다 —
 * 여기서 던지면 모듈 평가가 멈춰 앱 전체가 빈 화면이 된다
 */
export function resolveBrowserStore(
  scope: { localStorage?: KeyValueStore } = globalThis,
): KeyValueStore | null {
  try {
    return scope.localStorage ?? null;
  } catch {
    return null;
  }
}

const browserStore: KeyValueStore | null = resolveBrowserStore();

export function loadJson<T>(key: string, store: KeyValueStore | null = browserStore): T | null {
  if (!store) return null;
  try {
    const raw = store.getItem(key);
    return raw ? (JSON.parse(raw) as T) : null;
  } catch {
    return null;
  }
}

/** 저장에 성공했는가를 돌려준다 — 저장 공간 초과·저장소 없음이어도 앱 동작은 계속한다 */
export function saveJson(
  key: string,
  value: unknown,
  store: KeyValueStore | null = browserStore,
): boolean {
  if (!store) return false;
  try {
    store.setItem(key, JSON.stringify(value));
    return true;
  } catch {
    return false;
  }
}

// ── 레시피 스키마 검증 (v1 → v2 마이그레이션 포함) ─────────────────

const isNonNegNumber = (x: unknown): x is number =>
  typeof x === 'number' && Number.isFinite(x) && x >= 0;

function parseRows(
  x: unknown,
  field: string,
): { ok: true; value: Flour[] | Extra[] } | { ok: false; reason: string } {
  if (x === undefined) return { ok: true, value: [] };
  if (!Array.isArray(x)) return { ok: false, reason: LF('%@가 배열이 아닙니다', field) };
  const rows: Flour[] = [];
  for (let i = 0; i < x.length; i++) {
    const row = x[i] as Record<string, unknown>;
    if (typeof row !== 'object' || row === null) {
      return { ok: false, reason: LF('%@[%d]가 객체가 아닙니다', field, i) };
    }
    if (!isNonNegNumber(row.grams)) {
      return { ok: false, reason: LF('%@[%d].grams가 0 이상의 숫자가 아닙니다', field, i) };
    }
    rows.push({
      id: typeof row.id === 'string' && row.id ? row.id : newId(),
      name: typeof row.name === 'string' ? row.name : '',
      grams: row.grams,
    });
  }
  return { ok: true, value: rows };
}

function parseLiquids(
  x: unknown,
): { ok: true; value: Liquid[] } | { ok: false; reason: string } {
  if (x === undefined) return { ok: true, value: [] };
  if (!Array.isArray(x)) return { ok: false, reason: LF('%@가 배열이 아닙니다', 'liquids') };
  const rows: Liquid[] = [];
  for (let i = 0; i < x.length; i++) {
    const row = x[i] as Record<string, unknown>;
    if (typeof row !== 'object' || row === null) {
      return { ok: false, reason: LF('%@[%d]가 객체가 아닙니다', 'liquids', i) };
    }
    if (!isNonNegNumber(row.grams)) {
      return { ok: false, reason: LF('%@[%d].grams가 0 이상의 숫자가 아닙니다', 'liquids', i) };
    }
    const ratio = row.waterRatio;
    if (typeof ratio !== 'number' || !Number.isFinite(ratio) || ratio < 0 || ratio > 1) {
      return {
        ok: false,
        reason: LF('liquids[%d].waterRatio가 0~1 사이의 소수가 아닙니다 (예: 0.88)', i),
      };
    }
    rows.push({
      id: typeof row.id === 'string' && row.id ? row.id : newId(),
      name: typeof row.name === 'string' ? row.name : '',
      grams: row.grams,
      waterRatio: ratio,
    });
  }
  return { ok: true, value: rows };
}

function parseYeast(x: unknown): { ok: true; value: Yeast } | { ok: false; reason: string } {
  if (x === undefined) return { ok: true, value: { type: 'fresh', grams: 0 } };
  const y = x as Record<string, unknown>;
  if (typeof y !== 'object' || y === null) return { ok: false, reason: L('yeast가 객체가 아닙니다') };
  if (!isNonNegNumber(y.grams)) {
    return { ok: false, reason: L('yeast.grams가 0 이상의 숫자가 아닙니다') };
  }
  return {
    ok: true,
    value: { type: y.type === 'instant' ? 'instant' : 'fresh', grams: y.grams },
  };
}

export function validateRecipe(
  x: unknown,
): { ok: true; recipe: Recipe } | { ok: false; reason: string } {
  if (typeof x !== 'object' || x === null || Array.isArray(x)) {
    return { ok: false, reason: L('레시피가 객체가 아닙니다') };
  }
  const r = x as Record<string, unknown>;

  // v1 레시피는 v2로 마이그레이션 (bassinage 0, liquids [], yeast 0)
  if (r.schemaVersion !== 1 && r.schemaVersion !== 2) {
    return {
      ok: false,
      reason: LF(
        '지원하지 않는 schemaVersion입니다 (기대: 1 또는 2, 실제: %@)',
        String(JSON.stringify(r.schemaVersion)),
      ),
    };
  }
  if (typeof r.name !== 'string' || r.name.trim() === '') {
    return { ok: false, reason: L('name이 비어 있습니다') };
  }

  const flours = parseRows(r.flours, 'flours');
  if (!flours.ok) return { ok: false, reason: flours.reason };
  const extras = parseRows(r.extras, 'extras');
  if (!extras.ok) return { ok: false, reason: extras.reason };
  const liquids = parseLiquids(r.liquids);
  if (!liquids.ok) return { ok: false, reason: liquids.reason };
  const yeast = parseYeast(r.yeast);
  if (!yeast.ok) return { ok: false, reason: yeast.reason };

  if (!isNonNegNumber(r.water)) return { ok: false, reason: L('water가 0 이상의 숫자가 아닙니다') };
  if (r.bassinage !== undefined && !isNonNegNumber(r.bassinage)) {
    return { ok: false, reason: L('bassinage가 0 이상의 숫자가 아닙니다') };
  }
  if (!isNonNegNumber(r.salt)) return { ok: false, reason: L('salt가 0 이상의 숫자가 아닙니다') };

  const lev = r.levain as Record<string, unknown> | undefined;
  if (typeof lev !== 'object' || lev === null) {
    return { ok: false, reason: L('levain이 없습니다') };
  }
  if (!isNonNegNumber(lev.grams)) {
    return { ok: false, reason: L('levain.grams가 0 이상의 숫자가 아닙니다') };
  }
  if (typeof lev.hydration !== 'number' || !Number.isFinite(lev.hydration) || lev.hydration <= 0) {
    return { ok: false, reason: L('levain.hydration이 0보다 큰 숫자가 아닙니다 (소수, 예: 1.0)') };
  }

  const tags = Array.isArray(r.tags)
    ? r.tags.filter((t): t is string => typeof t === 'string')
    : undefined;

  const recipe: Recipe = {
    id: typeof r.id === 'string' && r.id ? r.id : newId(),
    schemaVersion: 2,
    name: r.name.trim(),
    note: typeof r.note === 'string' ? r.note : undefined,
    tags: tags && tags.length > 0 ? tags : undefined,
    createdAt: typeof r.createdAt === 'string' ? r.createdAt : new Date().toISOString(),
    updatedAt: typeof r.updatedAt === 'string' ? r.updatedAt : new Date().toISOString(),
    flours: flours.value,
    water: r.water,
    bassinage: isNonNegNumber(r.bassinage) ? r.bassinage : 0,
    salt: r.salt,
    levain: {
      type: lev.type === 'liquide' || lev.type === 'dur' ? lev.type : levainTypeFor(lev.hydration),
      hydration: lev.hydration,
      grams: lev.grams,
      flourName: typeof lev.flourName === 'string' ? lev.flourName : undefined,
    },
    liquids: liquids.value,
    yeast: yeast.value,
    extras: extras.value,
    targetDoughWeight: isNonNegNumber(r.targetDoughWeight) ? r.targetDoughWeight : undefined,
    pieces: isNonNegNumber(r.pieces) ? r.pieces : undefined,
  };
  return { ok: true, recipe };
}

// ── 저장/불러오기 ──────────────────────────────────────────────────

/**
 * 저장소의 레시피 — patched: 검증이 id·시각을 새로 붙인 항목이 있다 (로드할 때마다 달라진다),
 * dropped: 검증에서 버려진 항목 수
 */
function readRecipes(store: KeyValueStore | null): {
  recipes: Recipe[];
  patched: boolean;
  dropped: number;
} {
  const raw = loadJson<unknown>(RECIPES_KEY, store);
  if (!Array.isArray(raw)) return { recipes: [], patched: false, dropped: 0 };
  const recipes: Recipe[] = [];
  let patched = false;
  let dropped = 0;
  for (const item of raw) {
    const v = validateRecipe(item);
    if (!v.ok) {
      dropped++;
      continue;
    }
    recipes.push(v.recipe);
    const r = item as Record<string, unknown>;
    if (
      !(typeof r.id === 'string' && r.id) ||
      typeof r.createdAt !== 'string' ||
      typeof r.updatedAt !== 'string'
    ) {
      patched = true;
    }
  }
  return { recipes, patched, dropped };
}

export function loadRecipes(store: KeyValueStore | null = browserStore): Recipe[] {
  return readRecipes(store).recipes;
}

export function persistRecipes(
  recipes: Recipe[],
  store: KeyValueStore | null = browserStore,
): boolean {
  return saveJson(RECIPES_KEY, recipes, store);
}

/** 탭이 들고 있는 레시피 목록 */
export interface RecipeList {
  recipes: Recipe[];
  /** 저장소가 이 목록과 같은가 — 마지막 쓰기가 실패했으면 false (저장소가 뒤처져 있다) */
  persisted: boolean;
}

export function loadRecipeList(store: KeyValueStore | null = browserStore): RecipeList {
  const { recipes, patched, dropped } = readRecipes(store);
  // id·시각이 없던 항목은 로드할 때마다 새 id를 받는다 — 변경마다 저장소를 다시 읽는 updateRecipes가
  // 탭이 들고 있는 id를 찾지 못하지 않도록 한 번 써서 고정한다.
  // 버려진 항목이 있으면 쓰지 않는다 (쓰면 사용자 조작 없이 그 항목이 지워진다)
  if (!patched || dropped > 0) return { recipes, persisted: true };
  return { recipes, persisted: persistRecipes(recipes, store) };
}

/**
 * fn을 적용해 저장하고 새 목록을 돌려준다.
 * 저장소가 목록과 같은 동안은 매번 저장소를 다시 읽어야 다른 탭에서 저장·삭제한 내용을 덮어쓰지 않는다.
 * 쓰기가 한 번 실패한 뒤로는 저장소가 뒤처져 있으므로 탭의 목록에 적용한다 — 저장되지 못한 레시피가 목록에서 사라지지 않도록.
 */
export function updateRecipes(
  fn: (current: Recipe[]) => Recipe[],
  prev: RecipeList,
  store: KeyValueStore | null = browserStore,
): RecipeList {
  const recipes = fn(prev.persisted ? loadRecipes(store) : prev.recipes);
  return { recipes, persisted: persistRecipes(recipes, store) };
}

/** 다른 탭이 저장소를 바꿨을 때 — 저장소가 뒤처져 있으면 탭의 목록을 그대로 둔다 */
export function reloadRecipes(
  prev: RecipeList,
  store: KeyValueStore | null = browserStore,
): RecipeList {
  return prev.persisted ? loadRecipeList(store) : prev;
}

export interface ImportMergeResult {
  recipes: Recipe[];
  added: number;
  updated: number;
  skipped: number;
}

/** iOS `LibrarySync.webEpochMillis`가 같은 문법을 읽는다 — Date.parse는 날짜만·시간대 없는 문자열도 받아 준다 */
const ISO_DATE_TIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})$/;

/** iOS `LibrarySync.isNewerOnWeb`과 같다 — 둘 다 해석되면 실제 시각으로, 아니면 문자열로 비교 */
function isNewer(a: string, b: string): boolean {
  const ta = ISO_DATE_TIME.test(a) ? Date.parse(a) : NaN;
  const tb = ISO_DATE_TIME.test(b) ? Date.parse(b) : NaN;
  return Number.isNaN(ta) || Number.isNaN(tb) ? a > b : ta > tb;
}

/** 정렬된 키로 직렬화 — 키 순서가 달라도 같은 값이면 같은 문자열 (undefined 필드는 없는 것으로 본다) */
export function stableJson(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(stableJson).join(',')}]`;
  if (typeof v === 'object' && v !== null) {
    const entries = Object.entries(v)
      .filter(([, x]) => x !== undefined)
      .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
    return `{${entries.map(([k, x]) => `${JSON.stringify(k)}:${stableJson(x)}`).join(',')}}`;
  }
  return JSON.stringify(v);
}

/** 시각(createdAt·updatedAt)을 뺀 내용이 같은가 */
function sameContent(a: Recipe, b: Recipe): boolean {
  return (
    stableJson({ ...a, createdAt: '', updatedAt: '' }) ===
    stableJson({ ...b, createdAt: '', updatedAt: '' })
  );
}

/**
 * JSON 가져오기 병합 — iOS `LibrarySync.importable`과 같은 규칙.
 * - 파일 안에서 같은 id가 반복되면 첫 행만 쓴다
 * - 같은 id가 없으면 id·createdAt·updatedAt을 그대로 두고 추가
 * - 있으면 가져온 updatedAt이 더 새롭고 내용도 다를 때만 교체(로컬 createdAt 유지), 아니면 건너뜀
 */
export function mergeImported(prev: Recipe[], items: Recipe[]): ImportMergeResult {
  const recipes = [...prev];
  const seen = new Set<string>();
  let added = 0;
  let updated = 0;
  let skipped = 0;
  for (const item of items) {
    if (seen.has(item.id)) {
      skipped++;
      continue;
    }
    seen.add(item.id);
    const idx = recipes.findIndex((r) => r.id === item.id);
    if (idx < 0) {
      recipes.push(item);
      added++;
    } else if (
      isNewer(item.updatedAt, recipes[idx].updatedAt) &&
      !sameContent(recipes[idx], item)
    ) {
      recipes[idx] = { ...item, createdAt: recipes[idx].createdAt };
      updated++;
    } else {
      skipped++;
    }
  }
  return { recipes, added, updated, skipped };
}

// ── 백업 안내 ─────────────────────────────────────────────────────

const BACKUP_STALE_MS = 7 * 24 * 60 * 60 * 1000;

/**
 * 전체 내보내기를 권할 때인가 — 레시피는 이 브라우저에만 있고 Safari 등은 한동안 방문하지 않은 사이트의 저장소를 지운다.
 * changed: 마지막 백업 이후 바뀐 레시피 수 (백업한 적이 없으면 전부).
 * 바뀐 것이 있고, 백업한 적이 없이 레시피가 2개 이상이거나 마지막 백업이 7일 이상 지났을 때 보인다
 */
export function backupNudge(
  recipes: Recipe[],
  lastExportAt: string | undefined,
  now: Date,
): { show: boolean; changed: number } {
  const at = lastExportAt ?? '';
  const exportedAt = ISO_DATE_TIME.test(at) ? Date.parse(at) : NaN;
  if (Number.isNaN(exportedAt)) {
    return { show: recipes.length >= 2, changed: recipes.length };
  }
  const changed = recipes.filter((r) => isNewer(r.updatedAt, at)).length;
  return { show: changed > 0 && now.getTime() - exportedAt >= BACKUP_STALE_MS, changed };
}

/**
 * 저장소를 '지속' 상태로 요청한다 (한 번만) — Chrome·Edge(북마크·설치한 사이트)와 Firefox(자체 확인 창)에 효과가 있고,
 * Firefox가 묻기 때문에 페이지를 열 때가 아니라 저장하는 순간에 부른다. Safari는 홈 화면 웹 앱에만 허용한다
 */
let persistRequested = false;
export function requestPersistentStorage(): void {
  if (persistRequested) return;
  persistRequested = true;
  const storage = typeof navigator === 'undefined' ? undefined : navigator.storage;
  if (!storage?.persist || !storage.persisted) return;
  storage
    .persisted()
    .then((already) => (already ? undefined : storage.persist()))
    .catch(() => undefined);
}

// ── JSON 내보내기 / 가져오기 ───────────────────────────────────────

export function exportJson(recipes: Recipe[]): string {
  return JSON.stringify(
    { app: 'levain-calc', schemaVersion: 2, exportedAt: new Date().toISOString(), recipes },
    null,
    2,
  );
}

export function importJson(
  text: string,
): { ok: true; recipes: Recipe[] } | { ok: false; reason: string } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch (e) {
    return { ok: false, reason: LF('JSON 파싱 실패: %@', e instanceof Error ? e.message : String(e)) };
  }

  let items: unknown[];
  if (Array.isArray(parsed)) {
    items = parsed;
  } else if (typeof parsed === 'object' && parsed !== null && 'recipes' in parsed) {
    const rs = (parsed as { recipes: unknown }).recipes;
    if (!Array.isArray(rs)) return { ok: false, reason: L('recipes 필드가 배열이 아닙니다') };
    items = rs;
  } else if (typeof parsed === 'object' && parsed !== null) {
    items = [parsed]; // 단일 레시피 객체
  } else {
    return { ok: false, reason: L('레시피 목록을 찾을 수 없습니다') };
  }

  if (items.length === 0) return { ok: false, reason: L('가져올 레시피가 없습니다') };

  const recipes: Recipe[] = [];
  for (let i = 0; i < items.length; i++) {
    const v = validateRecipe(items[i]);
    if (!v.ok) return { ok: false, reason: LF('%d번째 레시피: %@', i + 1, v.reason) };
    recipes.push(v.recipe);
  }
  return { ok: true, recipes };
}
