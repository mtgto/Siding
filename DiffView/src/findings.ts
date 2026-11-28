import type { FindingPayload } from './protocol';

/** 1 行に付く指摘 (複数可) のマーカー。クリックすると指摘の一覧でその指摘を選ぶ */
export function renderFindings(findings: FindingPayload[], onClick: (id: string) => void): HTMLElement {
  const container = document.createElement('div');
  container.className = 'findings';
  for (const finding of findings) {
    const marker = document.createElement('button');
    marker.type = 'button';
    marker.className = `finding ${finding.severity}`;
    marker.title = '指摘の一覧で選ぶ';

    const badge = document.createElement('span');
    badge.className = 'badge severity';
    badge.textContent = finding.severity;
    const title = document.createElement('span');
    title.className = 'finding-title';
    title.textContent = finding.title;
    marker.append(badge, ' ', title);
    if (finding.startLine != null) {
      const range = document.createElement('span');
      range.className = 'finding-range';
      range.textContent = `${finding.startLine}〜${finding.line} 行目`;
      marker.append(' ', range);
    }

    marker.addEventListener('click', (event) => {
      event.stopPropagation();
      onClick(finding.id);
    });
    container.appendChild(marker);
  }
  return container;
}
