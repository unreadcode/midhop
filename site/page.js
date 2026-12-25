// The window at the top: sources filter the list, a request opens beside it.
const app = document.querySelector('.window');
const rows = [...app.querySelectorAll('label.row')];
const pages = [...app.querySelectorAll('.info article')];
const totals = app.querySelectorAll('.total');

app.addEventListener('change', ({ target }) => {
  if (target.name === 'request') {
    pages.forEach((page, i) => { page.hidden = i !== Number(target.value); });
    return;
  }
  const [kind, name] = target.value.split(':');
  for (const row of rows) row.hidden = kind !== '' && row.dataset[kind] !== name;
  const open = rows.find((row) => row.control.checked);
  if (open.hidden) rows.find((row) => !row.hidden).click();
});

// A browser may keep what was chosen over a reload.
for (const input of app.querySelectorAll('input')) input.checked = input.defaultChecked;

// The requests come in once, one after the other.
if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
  const show = (n) => {
    rows.forEach((row, i) => row.classList.toggle('soon', i >= n));
    for (const total of totals) total.textContent = n;
    if (n < rows.length) setTimeout(show, 170 + 260 * Math.random(), n + 1);
  };
  show(1);
}

// The breakpoint: what is written there is what arrives.
const hold = document.querySelector('.hold');
const result = hold.querySelector('.result');
const waiting = hold.querySelector('.waiting');
const { status } = hold.elements;

hold.addEventListener('submit', (event) => {
  event.preventDefault();
  result.querySelector('i').textContent = JSON.stringify(status.value);
  result.hidden = false;
  waiting.hidden = true;
});
status.addEventListener('input', () => {
  result.hidden = true;
  waiting.hidden = false;
});

// The number of stars comes from GitHub. The badge shows none
// without an answer, and none as long as there are none.
const stars = document.querySelector('.stars b');

async function count() {
  let known = sessionStorage.getItem('stars');
  if (known === null) {
    const answer = await fetch('https://api.github.com/repos/unreadcode/midhop');
    if (!answer.ok) return;
    known = (await answer.json()).stargazers_count;
    sessionStorage.setItem('stars', known);
  }
  if (!Number(known)) return;
  stars.textContent = new Intl.NumberFormat('en', { notation: 'compact' }).format(known);
  stars.hidden = false;
}
count().catch(() => {});
