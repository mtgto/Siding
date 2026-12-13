// 差分ビューをアプリなしでブラウザで確かめるページ (dev.html)。`pnpm dev` で開発サーバーを起動して /dev.html を開く。
// 見本 (dev-fixtures.ts) か JSON ファイルの FilePayload を描き、差分ビューがアプリへ送るメッセージを右下に出す
import './main.ts';
import { fixtures, type Fixture } from './dev-fixtures.ts';
import type { FilePayload, ViewOptions } from './protocol.ts';

const bar = document.getElementById('dev-bar')!;
const log = document.getElementById('dev-log')!;

const style = document.createElement('style');
style.textContent = `
  body { padding-bottom: 200px; }
  #dev-bar, #dev-log {
    position: fixed; right: 8px; z-index: 1000; margin: 0; padding: 8px;
    font: 12px -apple-system, sans-serif; background: Canvas; color: CanvasText;
    border: 1px solid GrayText; border-radius: 6px; box-shadow: 0 2px 8px rgba(0, 0, 0, 0.2);
  }
  #dev-bar { bottom: 168px; display: flex; flex-direction: column; gap: 6px; }
  #dev-log { bottom: 8px; width: 420px; height: 140px; overflow: auto; padding-left: 28px; }
`;
document.head.appendChild(style);

// アプリ (WKWebView) の代わりにメッセージを受け取る
window.webkit = {
  messageHandlers: {
    siding: {
      postMessage(message) {
        const item = document.createElement('li');
        item.textContent = JSON.stringify(message);
        log.appendChild(item);
        log.scrollTop = log.scrollHeight;
      },
    },
  },
};

const options: ViewOptions = { diffStyle: 'unified', expandAll: false };
let shown: Fixture = fixtures[0];

function show(fixture: Fixture) {
  shown = fixture;
  window.siding.showFile(fixture.file, options, fixture.findings, fixture.reveal);
}

/** アプリから書き出した JSON。FilePayload だけか、指摘と移動先の行も入ったもの */
function parseFixture(name: string, text: string): Fixture {
  const json = JSON.parse(text) as Partial<Fixture> & Partial<FilePayload>;
  if (json.file) return { name, file: json.file, findings: json.findings ?? [], reveal: json.reveal ?? null };
  return { name, file: json as FilePayload, findings: [], reveal: null };
}

const select = document.createElement('select');
fixtures.forEach((fixture, index) => select.add(new Option(fixture.name, String(index))));
select.addEventListener('change', () => {
  location.hash = select.value;
  show(fixtures[Number(select.value)]);
});

function checkbox(label: string, onChange: (checked: boolean) => void): HTMLLabelElement {
  const element = document.createElement('label');
  const input = document.createElement('input');
  input.type = 'checkbox';
  input.addEventListener('change', () => onChange(input.checked));
  element.append(input, ` ${label}`);
  return element;
}

const split = checkbox('左右に並べる', (checked) => {
  options.diffStyle = checked ? 'split' : 'unified';
  window.siding.setOptions(options);
});
const expandAll = checkbox('ファイル全体', (checked) => {
  options.expandAll = checked;
  window.siding.setOptions(options);
});

const reveal = document.createElement('button');
reveal.textContent = '移動先の行へもう一度';
reveal.addEventListener('click', () => {
  if (shown.reveal) window.siding.revealLine(shown.reveal);
});

const fileInput = document.createElement('input');
fileInput.type = 'file';
fileInput.accept = 'application/json';
fileInput.addEventListener('change', async () => {
  const selected = fileInput.files?.[0];
  if (!selected) return;
  show(parseFixture(selected.name, await selected.text()));
});

bar.append(select, split, expandAll, reveal, fileInput);

const initial = Number(location.hash.slice(1));
select.value = String(Number.isInteger(initial) && fixtures[initial] ? initial : 0);
show(fixtures[Number(select.value)]);
