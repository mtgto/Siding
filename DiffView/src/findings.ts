import type { FindingAction, FindingPayload } from './protocol';

export interface ActionButton {
  action: FindingAction;
  label: string;
  disabled: boolean;
}

/** カードに並べるボタン。指摘リストの選んだ行と同じ操作 */
export function actionButtons(finding: FindingPayload): ActionButton[] {
  const buttons: ActionButton[] = [
    { action: 'queue', label: '指摘する…', disabled: finding.isStale },
    { action: 'dismiss', label: '見送り…', disabled: false },
    { action: 'discuss', label: 'Claude と相談', disabled: !finding.canAskClaude },
    { action: 'try-fix', label: 'Claude に修正案を試させる', disabled: !finding.canAskClaude },
  ];
  if (finding.isStale) buttons.push({ action: 'recheck', label: 'Claude に再確認させる', disabled: !finding.canAskClaude });
  return buttons;
}

/** 進み具合の表示。表示しないときは null */
export function progressLabel(finding: FindingPayload): string | null {
  switch (finding.fixProgress) {
    case 'requested':
      return '修正案を依頼済み';
    case 'trying':
      return '修正案を試し中';
    case 'failed':
      return '修正案を試せなかった';
    default:
      return null;
  }
}

/** 「続きを表示」で開いた指摘。描き直しても開いたままにする */
const expanded = new Set<string>();

function span(className: string, text: string): HTMLSpanElement {
  const element = document.createElement('span');
  element.className = className;
  element.textContent = text;
  return element;
}

function renderCard(
  finding: FindingPayload,
  onClick: (id: string) => void,
  onAction: (id: string, action: FindingAction) => void,
): HTMLElement {
  const card = document.createElement('div');
  card.className = `finding ${finding.severity}`;
  card.title = '指摘の一覧で選ぶ';
  card.addEventListener('click', (event) => {
    event.stopPropagation();
    onClick(finding.id);
  });

  const header = document.createElement('div');
  header.className = 'finding-header';
  header.append(span('badge severity', finding.severity), ' ', span('finding-title', finding.title), ' ', span('finding-id', finding.id));
  if (finding.line == null) header.append(' ', span('finding-range', 'ファイル全体'));
  if (finding.startLine != null) header.append(' ', span('finding-range', `${finding.startLine}〜${finding.line} 行目`));
  if (finding.suggestion != null) header.append(' ', span('badge suggestion', '修正案あり'));
  if (finding.verified != null && finding.fixProgress !== 'failed') header.append(' ', span('badge verified', 'テスト済み'));
  if (finding.isStale) header.append(' ', span('badge stale', '古いコミット'));
  const progress = progressLabel(finding);
  if (progress) header.append(' ', span(`finding-progress ${finding.fixProgress}`, progress));
  card.appendChild(header);

  const body = document.createElement('div');
  body.className = 'finding-body';
  body.textContent = finding.body;
  if (expanded.has(finding.id)) body.classList.add('expanded');
  card.appendChild(body);

  const details = document.createElement('div');
  details.className = 'finding-details';
  if (finding.suggestion != null) {
    const pre = document.createElement('pre');
    pre.className = 'finding-suggestion';
    pre.textContent = finding.suggestion;
    details.appendChild(pre);
  }
  if (finding.verified != null) {
    details.appendChild(
      span(
        `finding-verified ${finding.fixProgress === 'failed' ? 'failed' : 'ok'}`,
        `${finding.fixProgress === 'failed' ? '✕' : '✓'} ${finding.verified}`,
      ),
    );
  }
  if (details.childElementCount > 0) {
    if (!expanded.has(finding.id)) details.hidden = true;
    card.appendChild(details);
  }

  const actions = document.createElement('div');
  actions.className = 'finding-actions';
  for (const button of actionButtons(finding)) {
    const element = document.createElement('button');
    element.type = 'button';
    element.textContent = button.label;
    element.disabled = button.disabled;
    element.addEventListener('click', (event) => {
      event.stopPropagation();
      onAction(finding.id, button.action);
    });
    actions.appendChild(element);
  }
  // 本文が長い、または修正案などがあるときだけ「続きを表示」を出す (長さは描画後でないとわからないので、本文の文字数で決める)
  if (details.childElementCount > 0 || finding.body.length > 160 || finding.body.includes('\n')) {
    const toggle = document.createElement('button');
    toggle.type = 'button';
    toggle.className = 'finding-toggle';
    const update = () => {
      toggle.textContent = expanded.has(finding.id) ? '折りたたむ' : '続きを表示';
    };
    update();
    toggle.addEventListener('click', (event) => {
      event.stopPropagation();
      if (expanded.has(finding.id)) expanded.delete(finding.id);
      else expanded.add(finding.id);
      body.classList.toggle('expanded', expanded.has(finding.id));
      details.hidden = !expanded.has(finding.id);
      update();
    });
    actions.appendChild(toggle);
  }
  card.appendChild(actions);
  return card;
}

/** 1 行 (またはファイルの先頭) に付く未決の指摘 (複数可) のカード。本文とボタンを出し、カードをクリックすると指摘の一覧でその指摘を選ぶ */
export function renderFindings(
  findings: FindingPayload[],
  onClick: (id: string) => void,
  onAction: (id: string, action: FindingAction) => void,
): HTMLElement {
  const container = document.createElement('div');
  container.className = 'findings';
  for (const finding of findings) container.appendChild(renderCard(finding, onClick, onAction));
  return container;
}
