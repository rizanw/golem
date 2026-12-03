// Accessibility: axe checks text contrast and accessible names on every docs
// page and the not-found page, in both the dark and light themes.
import { test, expect, type Page } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';
import { fileURLToPath } from 'node:url';
import { readPages } from '../../src/lib/sidebar.mjs';

const slugs = readPages(fileURLToPath(new URL('../../../docs', import.meta.url))).map((p) => p.slug);
const paths = [...slugs.map((s) => `/${s}/`), '/no-such-page/'];

const RULES = [
  'color-contrast',
  'link-in-text-block',
  'link-name',
  'button-name',
  'select-name',
  'label',
  'aria-input-field-name',
  'image-alt',
  'svg-img-alt',
  'document-title',
];

/** Open `path` in the given theme, as if the reader had picked it. */
async function open(page: Page, path: string, theme: 'dark' | 'light') {
  await page.addInitScript((t) => localStorage.setItem('starlight-theme', t), theme);
  await page.goto(path);
  await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
}

/**
 * Contrast of the element at `selector` against the nearest ancestor with an
 * opaque background, for the nodes axe leaves undecided (overlap, pseudo
 * elements). Returns the ratio and the AA threshold for its text size.
 */
async function measure(page: Page, selector: string) {
  return page.locator(selector).first().evaluate((el) => {
    const rgb = (c: string) => (c.match(/[\d.]+/g) ?? []).map(Number);
    const lum = ([r, g, b]: number[]) => {
      const f = (v: number) => ((v /= 255) <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
      return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
    };
    let bg: number[] | null = null;
    for (let n: Element | null = el; n && !bg; n = n.parentElement) {
      const c = rgb(getComputedStyle(n).backgroundColor);
      if (c.length === 3 || c[3] === 1) bg = c.slice(0, 3);
    }
    const style = getComputedStyle(el);
    const fg = rgb(style.color).slice(0, 3);
    const [a, b] = [lum(fg), lum(bg ?? [255, 255, 255])].sort((x, y) => y - x);
    const size = parseFloat(style.fontSize);
    const large = size >= 24 || (size >= 18.66 && Number(style.fontWeight) >= 700);
    return { ratio: (a + 0.05) / (b + 0.05), min: large ? 3 : 4.5, color: style.color, bg: bg?.join(',') };
  });
}

/** Run axe and fail on violations; settle the contrast axe leaves undecided. */
async function audit(page: Page, label: string) {
  const { violations, incomplete } = await new AxeBuilder({ page }).withRules(RULES).analyze();
  const describe = (rs: typeof violations) =>
    rs.flatMap((r) => r.nodes.map((n) => `${r.id}: ${n.target.join(' ')} — ${n.failureSummary ?? n.any[0]?.message}`));
  expect(describe(violations), `${label} violations`).toEqual([]);

  const undecided = incomplete
    .filter((r) => r.id === 'color-contrast')
    .flatMap((r) => r.nodes)
    // Glyph-only content (the ⌘ in the search shortcut) carries no text to read.
    .filter((n) => !n.any.some((c) => /only non-text characters/.test(c.message)));
  const failing: string[] = [];
  for (const n of undecided) {
    const selector = n.target.join(' ');
    const m = await measure(page, selector);
    if (m.ratio < m.min) failing.push(`${selector}: ${m.ratio.toFixed(2)} < ${m.min} (${m.color} on rgb(${m.bg}))`);
  }
  expect(failing, `${label} undecided contrast below AA`).toEqual([]);
}

for (const theme of ['dark', 'light'] as const) {
  test.describe(`${theme} theme`, () => {
    for (const path of paths) {
      test(`axe passes on ${path}`, async ({ page }) => {
        await open(page, path, theme);
        await audit(page, `${theme} ${path}`);
      });
    }

    test('caution and danger asides meet contrast', async ({ page }) => {
      // /remote-access/ has a real WARNING (caution) but the docs hold no CAUTION
      // alert, so a danger copy is cloned from the page's own aside rather than
      // adding site-only markup to the docs.
      await open(page, '/remote-access/', theme);
      await expect(page.locator('aside.starlight-aside--caution')).toHaveCount(1);
      await page.locator('aside.starlight-aside--note').evaluate((aside) => {
        for (const variant of ['danger']) {
          const copy = aside.cloneNode(true) as HTMLElement;
          copy.className = `starlight-aside starlight-aside--${variant}`;
          copy.setAttribute('aria-label', variant);
          copy.querySelector('.starlight-aside__title')!.lastChild!.textContent = variant;
          aside.after(copy);
        }
      });
      await expect(page.locator('aside.starlight-aside--danger')).toHaveCount(1);
      await audit(page, `${theme} asides`);
    });

    test('search dialog meets contrast with a query typed', async ({ page }) => {
      await open(page, '/requirements/', theme);
      await page.getByRole('button', { name: 'Search' }).click();
      await page.getByRole('dialog', { name: 'Search' }).getByRole('textbox', { name: 'Search' }).fill('install');
      await expect(page.locator('.pagefind-ui__result').first()).toBeVisible();
      await audit(page, `${theme} search`);
    });
  });
}

test.describe('keyboard, narrow screens and motion', () => {
  test('every page fits 360 px with no sideways scroll', async ({ page }) => {
    await page.setViewportSize({ width: 360, height: 640 });
    for (const path of paths) {
      await page.goto(path);
      const width = await page.evaluate(() => document.documentElement.scrollWidth);
      expect(width, path).toBeLessThanOrEqual(360);
    }
  });

  test('a wide table scrolls inside its own box at 360 px', async ({ page }) => {
    await page.setViewportSize({ width: 360, height: 640 });
    await page.goto('/what-golem-changes/');
    const table = page.locator('.sl-markdown-content table').first();
    const box = await table.evaluate((t) => ({
      overflowX: getComputedStyle(t).overflowX,
      fits: t.getBoundingClientRect().right <= document.documentElement.clientWidth,
    }));
    expect(box.overflowX).toBe('auto');
    expect(box.fits).toBe(true);
  });

  test('table cells never split a word across lines', async ({ page }) => {
    for (const width of [360, 1280]) {
      await page.setViewportSize({ width, height: 800 });
      await page.goto('/what-golem-changes/');
      const split = await page.evaluate(() => {
        const broken: string[] = [];
        for (const cell of document.querySelectorAll('.sl-markdown-content :is(th, td)')) {
          const walker = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT);
          for (let node = walker.nextNode(); node; node = walker.nextNode()) {
            const text = node.textContent ?? '';
            for (const m of text.matchAll(/\S+/g)) {
              // Paths and URLs may break; ordinary words may not.
              if (/[/.:]/.test(m[0])) continue;
              const range = document.createRange();
              range.setStart(node, m.index!);
              range.setEnd(node, m.index! + m[0].length);
              const tops = new Set([...range.getClientRects()].map((r) => Math.round(r.top)));
              if (tops.size > 1) broken.push(m[0]);
            }
          }
        }
        return broken;
      });
      expect(split, `${width}px`).toEqual([]);
    }
  });

  test('keyboard focus shows a 2px ring in --focus on links and controls', async ({ page }) => {
    for (const theme of ['dark', 'light'] as const) {
      await open(page, '/install/', theme);
      const focus = await page.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--focus').trim());
      const toRgb = await page.evaluate((c) => {
        const el = document.createElement('i');
        el.style.color = c;
        document.body.append(el);
        const rgb = getComputedStyle(el).color;
        el.remove();
        return rgb;
      }, focus);
      const seen = new Set<string>();
      // Tab through the first stops: skip link, logo, search, links, theme select, sidebar…
      for (let i = 0; i < 12; i++) {
        await page.keyboard.press('Tab');
        const ring = await page.evaluate(() => {
          const el = document.activeElement as HTMLElement | null;
          if (!el || el === document.body) return null;
          const s = getComputedStyle(el);
          return { tag: el.tagName, style: s.outlineStyle, width: s.outlineWidth, color: s.outlineColor };
        });
        if (!ring) continue;
        seen.add(ring.tag);
        expect(ring, `${theme} stop ${i} (${ring.tag})`).toMatchObject({ style: 'solid', width: '2px', color: toRgb });
      }
      expect(seen.has('A'), `${theme}: links reached`).toBe(true);
      expect([...seen].some((t) => t === 'BUTTON' || t === 'SELECT'), `${theme}: controls reached`).toBe(true);
    }
  });

  test('the status light breathes, and holds still under reduced motion', async ({ page }) => {
    const addLight = () =>
      page.evaluate(() => {
        const led = document.createElement('span');
        led.className = 'led';
        led.setAttribute('aria-hidden', 'true');
        document.body.prepend(led);
        return getComputedStyle(led).animationName;
      });

    await page.emulateMedia({ reducedMotion: 'no-preference' });
    await page.goto('/requirements/');
    expect(await addLight()).toBe('led-breathe');

    await page.emulateMedia({ reducedMotion: 'reduce' });
    await page.goto('/requirements/');
    expect(await addLight()).toBe('none');
    // Starlight adds no page transitions, and none are added here.
    const animated = await page.evaluate(() =>
      [...document.querySelectorAll('*')].filter((el) => getComputedStyle(el).animationName !== 'none').length,
    );
    expect(animated).toBe(0);
  });
});
