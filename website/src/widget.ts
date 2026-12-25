const demo = document.querySelector<HTMLElement>('.device')!;
const panel = document.getElementById('monitor')!;
const toggle = demo.querySelector('button.toggle')!;
const tabs = [...demo.querySelectorAll<HTMLButtonElement>('.switcher button')];
const periods = [...demo.querySelectorAll<HTMLButtonElement>('.period button')];
const noMotion = matchMedia('(prefers-reduced-motion: reduce)');
function pop(el: Element) {
  if (!noMotion.matches)
    el.animate(
      [
        { opacity: 0.25, transform: 'translateY(-5px) scale(.98)' },
        { opacity: 1, transform: 'none' },
      ],
      { duration: 270, easing: 'ease-out' },
    );
}
toggle.addEventListener('click', () => {
  panel.hidden = !panel.hidden;
  toggle.setAttribute('aria-expanded', String(!panel.hidden));
  if (!panel.hidden) pop(panel);
});
tabs.forEach((tab) =>
  tab.addEventListener('click', () => {
    tabs.forEach((b) => b.setAttribute('aria-pressed', String(tab === b)));
    const target = document.getElementById(tab.getAttribute('aria-controls')!)!;
    panel.querySelector('.active')?.classList.remove('active');
    target.classList.add('active');
    demo.querySelector('[data-label]')!.textContent = target.dataset.title!;
    pop(target);
  }),
);
periods.forEach((p, i) =>
  p.addEventListener('click', () => {
    periods.forEach((b) => b.setAttribute('aria-pressed', String(b === p)));
    const [price, a, b] = [
      ['4.80', 320, 180],
      ['26.50', 1520, 980],
      ['101.65', 4920, 5080],
    ][i];
    demo.querySelector('[data-price]')!.textContent = '$' + price;
    demo.querySelectorAll('[data-tokens]').forEach((el, j) => {
      const amount = Number(j ? b : a);
      el.textContent = amount + 'k';
      (el.nextElementSibling as HTMLProgressElement).value = (amount * 100) / (Number(a) + Number(b));
    });
  }),
);
const refresh = demo.querySelector('.reset')!;
refresh.addEventListener('click', () => {
  demo.querySelectorAll('details').forEach((el) => (el.open = false));
  periods[0].click();
  tabs[0].click();
  if (!noMotion.matches)
    refresh.animate([{ transform: 'rotate(0)' }, { transform: 'rotate(360deg)' }], { duration: 440 });
});
const hero = document.querySelector<HTMLElement>('.hero')!;
const scene = hero.querySelector<HTMLElement>('.scene')!;
let raf = false;
function onScroll() {
  if (raf) return;
  raf = true;
  requestAnimationFrame(() => {
    raf = false;
    const y = Math.max(0, -hero.getBoundingClientRect().top);
    if (y <= hero.offsetHeight)
      scene.style.transform = noMotion.matches ? 'none' : 'translate3d(0,' + y * 0.24 + 'px,0)';
  });
}
const heroVisibility = new IntersectionObserver(([entry]) => {
  hero.classList.toggle('offscreen', !entry.isIntersecting);
  if (entry.isIntersecting) {
    onScroll();
    window.addEventListener('scroll', onScroll, { passive: true });
  } else {
    window.removeEventListener('scroll', onScroll);
  }
});
heroVisibility.observe(hero);
noMotion.addEventListener('change', onScroll);
onScroll();
const steps = [...document.querySelectorAll<HTMLElement>('[data-step]')];
const images = [...document.querySelectorAll<HTMLElement>('[data-slide]')];
function show(n: string) {
  steps.forEach((el) => el.classList.toggle('selected', el.dataset.step === n));
  images.forEach((el) => {
    el.classList.toggle('selected', el.dataset.slide === n);
    el.setAttribute('aria-hidden', String(el.dataset.slide !== n));
  });
}
const observer = new IntersectionObserver(
  (entries) => {
    for (const e of entries) if (e.isIntersecting) show((e.target as HTMLElement).dataset.step!);
  },
  { rootMargin: '-40% 0px -38%' },
);
steps.forEach((el) => observer.observe(el));
const reveal = new IntersectionObserver((entries) => {
  entries.forEach((e) => {
    if (!e.isIntersecting) return;
    reveal.unobserve(e.target);
    if (!noMotion.matches)
      e.target.animate(
        [
          { transform: 'translateY(22px)', opacity: 0.35 },
          { transform: 'none', opacity: 1 },
        ],
        { duration: 560, easing: 'ease-out' },
      );
  });
});
document.querySelectorAll('[data-reveal]').forEach((el) => reveal.observe(el));

const light = document.querySelector<HTMLElement>('.light')!;
light.hidden = false;
const skyButtons = light.querySelectorAll('button');
skyButtons.forEach((button, index) =>
  button.addEventListener('click', () => {
    document.body.classList.toggle('night', index === 1);
    skyButtons.forEach((b) => b.setAttribute('aria-pressed', String(b === button)));
  }),
);
const zoom = document.querySelector<HTMLDialogElement>('#zoom')!;
for (const shot of document.querySelectorAll<HTMLAnchorElement>('.walk a[href$=".png"]')) {
  shot.addEventListener('click', (e) => {
    if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey || !zoom.showModal) return;
    e.preventDefault();
    const img = zoom.querySelector('img')!;
    img.src = shot.href;
    img.alt = shot.querySelector('img')!.alt;
    zoom.showModal();
    pop(img);
  });
}
zoom.addEventListener('click', (e) => {
  if (e.target === zoom || (e.target as Element).closest('button')) zoom.close();
});
