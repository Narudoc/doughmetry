import type { ReactNode } from 'react';
import { Fragment, createContext, createElement, useContext } from 'react';
import type { Lang } from '../../lib/i18n';
import { L, frGloss, templateParts } from '../../lib/i18n';
import { Fr } from './Fr';

/**
 * 지금 언어 — App이 넣는다. L()은 전역 언어를 읽으므로 대부분의 컴포넌트는 이 값이 필요 없고,
 * memo로 감싼 컴포넌트와 번역된 문자열을 useMemo에 담는 곳만 useLang()으로 언어 변경을 따라간다
 */
export const LangContext = createContext<Lang>('ko');

export function useLang(): Lang {
  return useContext(LangContext);
}

/** 요소가 섞인 문장 — 템플릿의 %@ 자리에 요소를 넣는다. 어순이 다른 언어는 %1$@·%2$@로 순서를 바꾼다 */
export function LR(ko: string, ...nodes: ReactNode[]): ReactNode {
  const parts = templateParts(L(ko)).map((p) => (typeof p === 'string' ? p : nodes[p.arg]));
  return createElement(Fragment, null, ...parts);
}

/** 라벨 + 프랑스어 원어 병기 — 원어가 라벨과 같으면(영어 "Levain" + levain) 라벨만 */
export function WithFr({ label, fr, className }: { label: string; fr: string; className?: string }) {
  const gloss = frGloss(label, fr);
  if (gloss === null) return <>{label}</>;
  return (
    <>
      {label} <Fr className={className}>{gloss}</Fr>
    </>
  );
}
