const REPOSITORY = 'https://github.com/mindbox-cloud/ios-sdk';
const DATA = 'https://raw.githubusercontent.com/mindbox-cloud/ios-sdk/ci-history/';
const DAY = 864e5;
const LETTER = 6.4;
const $ = id => document.getElementById(id);
const add = (parent, name, attributes = {}, text) => {
  const node = parent.namespaceURI.endsWith('svg') || name === 'svg'
    ? document.createElementNS('http://www.w3.org/2000/svg', name) : document.createElement(name);
  for (const key in attributes) node.setAttribute(key, attributes[key]);
  if (text != null) node.textContent = text;
  parent.append(node);
  return node;
};
const time = value => Date.parse(value);
const date = (value, format) => new Date(value).toLocaleDateString('en-GB', { ...format, timeZone: 'Europe/Moscow' }).replaceAll(' ', '\u00a0');
const day = value => date(value, { day: 'numeric', month: 'short' });
const fullDay = value => date(value, { day: 'numeric', month: 'short', year: 'numeric' });
const monthYear = value => date(value, { month: 'short', year: 'numeric' });
const number = value => value.toLocaleString('en-GB');
const count = (value, one, many = `${one}s`) => `${number(value)} ${value === 1 ? one : many}`;
const days = (from, to) => count(Math.round((time(to) - time(from)) / DAY), 'day');
const link = (href, text, sort) => ({ href, text: String(text), sort });
const shortTitle = title => title.replace(/^MOBILE-0000: /, '').replace(/^([A-Z]+-\d+: )?\[\d+\] /, '$1').replaceAll('`', '');
const pullLink = pull => `${REPOSITORY}/pull/${pull}`;
const sorting = {};
document.querySelectorAll('[data-icon]').forEach(node => node.prepend(icon(node.dataset.icon)));

const OUTDATED_AFTER = 2 * 365 * DAY;
const SUPPORT = { supported: 'Supported', unsupported: 'Not supported', outdated: 'Outdated' };
const minorOf = version => version.split('.').slice(0, 2).join('.');

function minorVersions(releases) {
  const minors = [...Map.groupBy(releases, release => minorOf(release.version))].sort(([a], [b]) => b.localeCompare(a, 'en', { numeric: true }));
  return minors.map(([minor, patches], index) => {
    const first = patches.reduce((a, b) => time(a.published) < time(b.published) ? a : b);
    return { minor, patches, first, endedBy: index < 2 ? null : minors[index - 2][1].reduce((a, b) => time(a.published) < time(b.published) ? a : b) };
  });
}

function supportOf(release, minors) {
  const { endedBy } = minors.find(({ minor }) => minor === minorOf(release.version));
  return { endedBy, state: !endedBy ? 'supported' : time(release.published) < Date.now() - OUTDATED_AFTER ? 'outdated' : 'unsupported' };
}

const stateBadge = (parent, state) => add(parent, 'span', { class: `state ${state}` }, SUPPORT[state]);

const tip = document.createElement('div');
tip.id = 'tip';
document.body.append(tip);

function showTip(event, { title, note, state, rows = [], foot }) {
  tip.replaceChildren();
  add(tip, 'b', {}, title);
  if (state) add(tip, 'span', { class: state }, state === 'bad' ? ' failed' : '');
  if (note) add(tip, 'div', {}, note);
  if (rows.length) {
    const list = add(tip, 'dl');
    for (const [value, name, change] of rows) {
      add(list, 'dt', {}, value);
      const text = add(list, 'dd', {}, name);
      if (change) add(text, 'span', { class: `soft ${change.state}` }, ` ${change.text}`);
    }
  }
  if (foot) add(tip, 'div', { class: 'small' }, foot);
  tip.style.display = 'block';
  const box = tip.getBoundingClientRect(), target = event.target.getBoundingClientRect();
  const x = event.clientX || target.x, y = event.clientY || target.y, above = y - box.height - 10;
  tip.style.left = `${Math.max(8, x + 14 + box.width > innerWidth - 8 ? x - box.width - 14 : x + 14)}px`;
  tip.style.top = `${above >= 8 ? above : Math.max(8, Math.min(innerHeight - box.height - 8, y + 14))}px`;
}

const hideTip = () => { tip.style.display = 'none'; };
const spoken = ({ title, note, rows = [] }) => [title, note, ...rows.map(([value, name, change]) => [value, name, change?.text].filter(Boolean).join(' '))].filter(Boolean).join(', ');

function interactive(node, about, href) {
  node.setAttribute('class', 'hit');
  node.setAttribute('tabindex', 0);
  node.setAttribute('aria-label', spoken(about));
  for (const name of ['pointermove', 'focus']) node.addEventListener(name, event => showTip(event, about));
  for (const name of ['pointerleave', 'blur']) node.addEventListener(name, hideTip);
  if (href) {
    node.addEventListener('click', typeof href === 'function' ? href : () => new URL(href, location).origin === location.origin ? location.assign(href) : open(href));
    node.addEventListener('keydown', event => { if (event.key === 'Enter') node.dispatchEvent(new Event('click')); });
  }
}

function fill(cell, value) {
  if (Array.isArray(value)) value.forEach((item, index) => { if (index && !item?.code && !item?.log) add(cell, 'br'); fill(cell, item); });
  else if (value?.href) add(cell, 'a', { href: value.href, ...(value.state && { class: `state ${value.state}`, title: SUPPORT[value.state] }) }, value.text);
  else if (value?.code) add(value.source ? add(cell, 'a', { href: value.source }) : cell, 'code', { title: value.code }, value.code);
  else if (value?.log) {
    const details = add(cell, 'details');
    add(details, 'summary', { class: 'small' }, 'End of the log');
    add(details, 'pre', {}, value.log);
  } else if (value?.draw) value.draw(cell);
  else if (value?.kind) add(cell, 'span', { class: `soft ${value.kind}` }, value.text);
  else if (value?.text != null) cell.append(value.text);
  else cell.append(typeof value === 'number' ? number(value) : value ?? '');
}

const sortValue = value => Array.isArray(value) ? sortValue(value[0]) : value?.sort ?? value?.text ?? value?.code ?? value ?? '';

function compare(a, b) {
  const [first, second] = [sortValue(a), sortValue(b)];
  if (first === '' || second === '') return (first === '') - (second === '');
  return typeof first === 'number' && typeof second === 'number' ? first - second : String(first).localeCompare(String(second), 'en', { numeric: true });
}

function keepFocus(box, redraw) {
  const controls = () => [...box.querySelectorAll('a, button')], focused = controls().indexOf(document.activeElement);
  redraw();
  if (focused >= 0) (controls()[focused] || controls().at(-1))?.focus({ preventScroll: true });
}

function table(id, columns, rows, { empty = 'Nothing in this period.', targets, sort, most = Infinity } = {}) {
  const box = $(id), [sorted, descending] = sorting[id] || sort || [];
  box.replaceChildren();
  if (!rows.length) return add(box, 'p', { style: 'margin-top:10px' }, empty);
  const root = add(box, 'table'), head = add(add(root, 'thead'), 'tr'), body = add(root, 'tbody');
  const numeric = column => column.startsWith('#');
  columns.forEach((column, index) => {
    const isSorted = index === sorted, cell = add(head, 'th', { ...(numeric(column) && { class: 'number' }), ...(isSorted && { 'aria-sort': descending ? 'descending' : 'ascending' }) });
    if (!column || rows.some(row => row[index]?.draw)) return cell.append(column.replace('#', ''));
    add(cell, 'button', {}, `${column.replace('#', '')}${isSorted ? (descending ? ' ↓' : ' ↑') : ''}`).onclick = () => {
      sorting[id] = [index, isSorted ? !descending : numeric(column) || rows.some(row => typeof row[index]?.sort === 'number')];
      keepFocus(box, () => table(id, columns, rows, { empty, targets, sort, most }));
    };
  });
  const order = rows.map((row, position) => [row, targets?.[position]]);
  if (sorted != null) order.sort(([a], [b]) => {
    const isEmpty = [a, b].some(row => sortValue(row[sorted]) === '');
    return compare(a[sorted], b[sorted]) * (descending && !isEmpty ? -1 : 1);
  });
  for (const [row, target] of order.slice(0, most)) {
    const line = add(body, 'tr', target ? { class: 'row' } : {});
    row.forEach((value, index) => fill(add(line, 'td', numeric(columns[index]) ? { class: 'number' } : {}), value));
    if (target) line.addEventListener('click', event => { if (!event.target.closest('a')) location.assign(target); });
  }
}

function drawShare(parent, share) {
  const color = share >= .7 ? 'supported' : share >= .4 ? 'unsupported' : 'outdated';
  add(add(parent, 'div', { class: 'track' }), 'div', { style: `background:var(--${color});width:${share * 100}%` });
}

function changeOf(now, before, unit, moreIsBetter) {
  const amount = Number((unit === '%' ? 100 * (now / before - 1) : now - before).toFixed(unit === 'points' ? 1 : 0));
  if (!Number.isFinite(amount)) return null;
  const sign = amount < 0 ? '−' : amount ? '+' : '', state = !amount || moreIsBetter == null ? 'small' : amount > 0 === moreIsBetter ? 'good' : 'bad';
  return { amount, text: `${sign}${number(Math.abs(amount))}${unit === 'points' ? ' points' : unit}`, state };
}

function drawTiles(box, tiles) {
  box.replaceChildren();
  box.className = tiles.length % 3 ? 'tiles four' : 'tiles';
  for (const [name, value, note, href, share, change] of tiles) {
    const tile = add(box, 'div', { class: 'card' }), title = add(tile, 'div', { class: 'small' }, href ? null : name);
    if (href) add(title, 'a', { href }, name);
    const shown = add(tile, 'div', { class: 'value' }, value);
    if (change?.amount) add(shown, 'span', { class: `change ${change.state}` }, change.text);
    if (share != null) drawShare(tile, share);
    const about = add(tile, 'div', { class: 'small' });
    for (const [text, kind] of [note].flat().map(part => [part].flat())) add(about, 'span', kind && { class: `soft ${kind}` }, text);
  }
}

function drawDays(chart, first, last, x, y, format = day) {
  const room = format(first).length * LETTER * 1.5 + 24, ticks = Math.max(1, Math.min(7, Math.floor((x(last) - x(first)) / room)));
  let previousDay = '';
  for (let tick = 0; tick <= ticks; tick++) {
    const at = first + (last - first) * tick / ticks;
    if (format(at) !== previousDay) add(chart, 'text', { x: x(at), y, 'text-anchor': tick === 0 ? 'start' : tick === ticks ? 'end' : 'middle' }, format(at));
    previousDay = format(at);
  }
}

function selectable(chart, { left, right, top, bottom, choose }) {
  const place = event => {
    const box = chart.getBoundingClientRect();
    return Math.min(right, Math.max(left, (event.clientX - box.x) / box.width * chart.viewBox.baseVal.width));
  };
  chart.classList.add('selectable');
  chart.addEventListener('pointerdown', pressed => {
    if (pressed.pointerType === 'touch' || pressed.button) return;
    const start = place(pressed), watched = new AbortController(), { signal } = watched;
    let area;
    addEventListener('pointermove', event => {
      const end = place(event);
      if (!area && Math.abs(end - start) < 8) return;
      hideTip();
      area ??= add(chart, 'rect', { class: 'selection', y: top, height: bottom - top });
      area.setAttribute('x', Math.min(start, end));
      area.setAttribute('width', Math.abs(end - start));
    }, { signal });
    addEventListener('pointercancel', () => { watched.abort(); area?.remove(); }, { signal });
    addEventListener('pointerup', event => {
      watched.abort();
      if (!area) return;
      area.remove();
      const ignoreClick = click => { click.stopPropagation(); click.preventDefault(); };
      addEventListener('click', ignoreClick, true);
      setTimeout(() => removeEventListener('click', ignoreClick, true));
      const end = place(event);
      if (Math.abs(end - start) < 8) return;
      choose(Math.min(start, end), Math.max(start, end));
    }, { signal });
  });
}

const keptAtEnd = new WeakSet();
function showNewest(box) {
  const scroll = () => { box.scrollLeft = box.scrollWidth; };
  scroll();
  if (keptAtEnd.has(box)) return;
  keptAtEnd.add(box);
  let width = box.clientWidth, isAtEnd = true;
  box.addEventListener('scroll', () => { if (box.clientWidth === width) isAtEnd = box.scrollLeft + width >= box.scrollWidth - 2; });
  new ResizeObserver(() => {
    if (box.clientWidth === width) return;
    width = box.clientWidth;
    if (isAtEnd) scroll();
  }).observe(box);
}

function niceStep(longest, steps) {
  return steps.find(size => longest / size <= 5) || steps.at(-1);
}

function offerDownload(id, name, text) {
  const node = $(id);
  node.href = URL.createObjectURL(new Blob([text]));
  node.download = name;
}

async function load(address) {
  const answer = await fetch(address);
  if (!answer.ok) throw new Error(`${address}: ${answer.status}`);
  return answer.json();
}

function drawChoice(box, options, chosen, choose) {
  box.className = 'choice';
  box.replaceChildren();
  for (const [value, text] of options) {
    add(box, 'button', { 'aria-pressed': value === chosen }, text).onclick = () => keepFocus(box, () => choose(value));
  }
}

function drawMarks(chart, marks, { x, left, right, top, bottom }) {
  const shown = marks.map(mark => ({ ...mark, place: x(mark.at) })).filter(({ place }) => place >= left && place <= right);
  for (const { place } of shown) add(chart, 'line', { x1: place, x2: place, y1: top - 14, y2: bottom, stroke: 'var(--muted)', 'stroke-dasharray': '3 3' });
  let labelStart = right + 20;
  for (const { place, label, about, href } of shown.toReversed()) {
    const start = place - label.length * LETTER - 4, mark = add(chart, 'g');
    add(mark, 'line', { x1: place, x2: place, y1: top - 20, y2: top, stroke: 'transparent', 'stroke-width': 14 });
    add(mark, 'line', { x1: place, x2: place, y1: top, y2: bottom, stroke: 'transparent', 'stroke-width': 4 });
    if (place < labelStart - 8 && start >= left) {
      add(mark, 'text', { x: place - 5, y: top - 8, 'text-anchor': 'end', class: 'label' }, label);
      labelStart = start;
    }
    interactive(mark, about, href);
  }
}

function choiceInAddress(defaults) {
  const choice = Object.fromEntries(Object.entries(defaults).map(([name, value]) => [name, new URLSearchParams(location.search).get(name) ?? value]));
  return [choice, (name, value) => {
    choice[name] = value;
    const changed = new URLSearchParams(Object.entries(choice).filter(([key, current]) => current !== defaults[key]));
    window.history.replaceState(window.history.state, '', `${location.pathname}${changed.size ? `?${changed}` : ''}${location.hash}`);
  }];
}

let isPlaced = false, placeTimer;

function foldedBlocks() {
  const boxes = Map.groupBy(document.querySelectorAll('details'), details => details.closest('[id]')?.id);
  return [...boxes].flatMap(([id, blocks]) => blocks.map((details, index) => [`${id} ${index}`, details]));
}

function rememberPlace() {
  clearTimeout(placeTimer);
  if (!isPlaced) return;
  const folded = Object.fromEntries(foldedBlocks().map(([name, { open }]) => [name, open]));
  window.history.replaceState({ ...window.history.state, top: scrollY, folded }, '');
}

function showPlace(usual = 0) {
  const { top = usual, folded = {} } = window.history.state || {};
  window.history.scrollRestoration = 'manual';
  isPlaced = true;
  for (const [name, details] of foldedBlocks()) details.open = folded[name] ?? details.open;
  scrollTo(0, top);
}

addEventListener('scroll', () => {
  clearTimeout(placeTimer);
  placeTimer = setTimeout(rememberPlace, 200);
});
addEventListener('popstate', () => clearTimeout(placeTimer));
addEventListener('pagehide', rememberPlace);
for (const name of ['click', 'toggle']) document.addEventListener(name, rememberPlace, true);
