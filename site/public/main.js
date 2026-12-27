document.documentElement.classList.add('js');

// The DMG has the version in its name, so the direct link comes from GitHub.
// Without it, the buttons still open the latest release page.
fetch('https://api.github.com/repos/esafirm/cleanshot-z/releases/latest')
  .then((response) => (response.ok ? response.json() : Promise.reject(response.status)))
  .then((release) => {
    const dmg = release.assets.find((asset) => asset.name.endsWith('.dmg'));
    if (!dmg) return;
    for (const link of document.querySelectorAll('[data-download]')) link.href = dmg.browser_download_url;
    const version = release.tag_name.replace(/^v/, '');
    document.querySelector('[data-release]').textContent = `Version ${version}, ${(dmg.size / 1e6).toFixed(1)} MB. `;
  })
  .catch(() => {});

// The hero selection: a live size, and a new one wherever the visitor drags.
const hero = document.querySelector('[data-hero]');
const selection = document.querySelector('[data-selection]');
const size = document.querySelector('[data-size]');
new ResizeObserver(() => {
  size.textContent = `${Math.round(selection.offsetWidth)} × ${Math.round(selection.offsetHeight)}`;
}).observe(selection);

let start = null;
let returning = 0;
const clamp = (value, max) => Math.min(Math.max(value, 0), max);
const point = (event) => {
  const box = hero.getBoundingClientRect();
  return { x: clamp(event.clientX - box.left, box.width), y: clamp(event.clientY - box.top, box.height) };
};

hero.addEventListener('pointerdown', (event) => {
  if (event.pointerType !== 'mouse' || event.button !== 0 || event.target.closest('a, button')) return;
  event.preventDefault();
  start = point(event);
  hero.setPointerCapture(event.pointerId);
});

hero.addEventListener('pointermove', (event) => {
  if (!start) return;
  const end = point(event);
  if (!hero.classList.contains('dragging') && Math.hypot(end.x - start.x, end.y - start.y) < 6) return;
  clearTimeout(returning);
  hero.classList.remove('returning');
  hero.classList.add('dragging');
  selection.style.animation = 'none';
  const { offsetWidth: width, offsetHeight: height } = hero;
  selection.style.inset = [
    Math.min(start.y, end.y),
    width - Math.max(start.x, end.x),
    height - Math.max(start.y, end.y),
    Math.min(start.x, end.x),
  ].map((edge) => `${edge}px`).join(' ');
});

const finish = () => {
  start = null;
  if (!hero.classList.contains('dragging')) return;
  returning = setTimeout(() => {
    hero.classList.replace('dragging', 'returning');
    selection.style.inset = '';
    returning = setTimeout(() => hero.classList.remove('returning'), 700);
  }, 900);
};
hero.addEventListener('pointerup', finish);
hero.addEventListener('pointercancel', finish);

const status = document.querySelector('[data-status]');
for (const button of document.querySelectorAll('[data-copy]')) {
  button.addEventListener('click', async () => {
    const command = document.getElementById(button.dataset.copy);
    try {
      await navigator.clipboard.writeText(command.textContent);
      button.textContent = 'Copied';
      status.textContent = 'Command copied';
    } catch {
      getSelection().selectAllChildren(command);
      button.textContent = 'Press ⌘C';
    }
    setTimeout(() => {
      button.textContent = 'Copy';
      status.textContent = '';
    }, 2000);
  });
}
