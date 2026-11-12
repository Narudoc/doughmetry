import ts from 'typescript';

/**
 * 소스에서 번역 키와 감싸지 않은 한글 문자열을 찾는다 — i18n.test.ts 전용 (앱 번들에는 들어가지 않는다).
 * iOS의 ios/scripts/check_l10n.py에 해당한다.
 */

const HANGUL = /[\u3131-\u318E\uAC00-\uD7A3]/;
/** 첫 인자가 사전 키인 함수 */
const KEY_FUNCTIONS = new Set(['L', 'LF', 'LN', 'LR']);
/** 이 표시가 있는 줄의 한글 리터럴은 번역 대상이 아니다 (언어 이름·데이터 비교값) */
export const RAW_MARK = 'l10n-raw';

export interface KeyUse {
  key: string;
  fn: string;
  file: string;
  line: number;
}

export interface ScanResult {
  uses: KeyUse[];
  /** 리터럴이 아닌 인자로 부른 곳 — "파일: 인자 식" */
  nonLiteral: string[];
  /** 번역 함수로 감싸지 않은 한글 문자열 — "파일:줄 글자" */
  raw: string[];
}

export function scanSource(file: string, text: string, rawAllowed: boolean): ScanResult {
  const kind = file.endsWith('x') ? ts.ScriptKind.TSX : ts.ScriptKind.TS;
  const source = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, kind);
  const lines = text.split('\n');
  const result: ScanResult = { uses: [], nonLiteral: [], raw: [] };
  const wrapped = new Set<ts.Node>();
  const lineOf = (node: ts.Node) => source.getLineAndCharacterOfPosition(node.getStart(source)).line;

  const collectKeys = (arg: ts.Expression, fn: string): boolean => {
    if (ts.isParenthesizedExpression(arg)) return collectKeys(arg.expression, fn);
    if (ts.isConditionalExpression(arg)) {
      const a = collectKeys(arg.whenTrue, fn);
      const b = collectKeys(arg.whenFalse, fn);
      return a && b;
    }
    if (ts.isStringLiteral(arg) || ts.isNoSubstitutionTemplateLiteral(arg)) {
      wrapped.add(arg);
      result.uses.push({ key: arg.text, fn, file, line: lineOf(arg) + 1 });
      return true;
    }
    return false;
  };

  const visit = (node: ts.Node) => {
    if (ts.isCallExpression(node) && ts.isIdentifier(node.expression) && KEY_FUNCTIONS.has(node.expression.text)) {
      const arg = node.arguments[0];
      if (arg && !collectKeys(arg, node.expression.text)) {
        result.nonLiteral.push(`${file}: ${arg.getText(source)}`);
      }
    }
    const literal =
      ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node) || ts.isJsxText(node)
        ? node.text
        : ts.isTemplateHead(node) || ts.isTemplateMiddle(node) || ts.isTemplateTail(node)
          ? node.text
          : null;
    if (literal !== null && HANGUL.test(literal) && !wrapped.has(node) && !rawAllowed) {
      const line = lineOf(node);
      if (!lines[line].includes(RAW_MARK)) {
        result.raw.push(`${file}:${line + 1} ${literal.trim().slice(0, 40)}`);
      }
    }
    ts.forEachChild(node, visit);
  };
  visit(source);
  return result;
}
