// Sends one request along the route each time a way to treat it is chosen.
// Without this script, or with reduced motion, the page shows the end result.
const stage = document.querySelector('.stage');
const packet = stage.querySelector('.packet');
const says = packet.querySelector('text');
const [first, second] = stage.querySelectorAll('.way');
const still = matchMedia('(prefers-reduced-motion: reduce)');
let turn = 0;

// What is said beside the route appears once the request has got there.
function reach(step) {
  for (const el of stage.querySelectorAll('[data-at]')) {
    el.classList.toggle('later', Number(el.dataset.at) > step);
  }
}

function move(way, back, mine) {
  const length = way.getTotalLength();
  const start = performance.now();
  return new Promise((done) => {
    requestAnimationFrame(function frame(now) {
      if (mine !== turn) return;
      const t = Math.min(1, Math.max(0, (now - start) / 850));
      const eased = t < 0.5 ? 2 * t * t : 1 - 2 * (1 - t) * (1 - t);
      const at = way.getPointAtLength(length * (back ? 1 - eased : eased));
      packet.setAttribute('transform', `translate(${at.x} ${at.y})`);
      if (t < 1) requestAnimationFrame(frame);
      else done();
    });
  });
}

const wait = (ms) => new Promise((done) => setTimeout(done, ms));

async function send() {
  const mine = ++turn;
  const mode = stage.dataset.mode;
  packet.classList.remove('ours');
  says.textContent = still.matches ? '200' : 'GET';
  packet.style.display = '';
  if (still.matches) return reach(4);

  reach(0);
  await move(first, false, mine);
  if (mode === 'read' || mode === 'change' || mode === 'elsewhere') {
    await move(second, false, mine);
    reach(2);
    await wait(350);
    if (mine !== turn) return;
    says.textContent = '200';
    await move(second, true, mine);
  } else {
    reach(2);
    await wait(350);
    if (mine !== turn) return;
  }
  if (mode === 'block') {
    packet.style.display = 'none';
    return reach(4);
  }
  if (mode !== 'read' && mode !== 'elsewhere') packet.classList.add('ours');
  says.textContent = '200';
  await move(first, true, mine);
  reach(4);
}

for (const input of stage.querySelectorAll('input[name=mode]')) {
  // A browser may keep the choice over a reload.
  if (input.checked) stage.dataset.mode = input.value;
  input.addEventListener('change', () => {
    stage.dataset.mode = input.value;
    send();
  });
}
stage.querySelector('.again').addEventListener('click', send);

new IntersectionObserver((entries, seen) => {
  if (!entries.some((entry) => entry.isIntersecting)) return;
  seen.disconnect();
  send();
}, { threshold: 0.4 }).observe(stage.querySelector('.route'));

// The breakpoint: what is written there is what arrives.
const hold = document.querySelector('.hold');
const result = hold.querySelector('.result');
const waiting = hold.querySelector('.waiting');
const status = hold.elements.status;

hold.addEventListener('submit', (event) => {
  event.preventDefault();
  result.querySelector('mark').textContent = JSON.stringify(status.value);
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
