/**
 * ページ内リンク (`#fn1` など) なら、飛び先の要素の id の候補を返す。ページ内リンクでなければ null。
 * GitHub は本文の id に `user-content-` を付けるが、href には付けないことがあるので両方を候補にする
 */
export function inPageTargetIDs(href: string | null): string[] | null {
  if (!href?.startsWith('#') || href.length === 1) return null;
  const id = decodeURIComponent(href.slice(1));
  return id.startsWith('user-content-') ? [id] : [id, `user-content-${id}`];
}
