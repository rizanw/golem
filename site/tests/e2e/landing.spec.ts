// The landing page: the hero, its install snippet and copy button, and the
// header and footer it shares with the docs pages.
import { test, expect, type Page } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { extractRegion } from '../../src/lib/regions.mjs';

const installSource = readFileSync(fileURLToPath(new URL('../../../docs/install.md', import.meta.url)), 'utf8');
/** The install snippet commands as written in docs/install.md, without the fence. */
const commands = extractRegion(installSource, 'install')!.split('\n').slice(1, -1);

const hero = (page: Page) => page.locator('section.hero');

for (const theme of ['dark', 'light'] as const) test(`the hero shows the name, the promise and the install snippet without scrolling, ${theme}`, async ({ page }) => {
  await page.addInitScript((t) => localStorage.setItem('starlight-theme', t), theme);
  await page.goto('/');
  const viewport = page.viewportSize()!;
  const parts = {
    name: hero(page).locator('.hero-name'),
    promise: hero(page).getByText('A tireless worker for your Mac.'),
    snippet: hero(page).locator('.expressive-code figure'),
    copy: hero(page).getByRole('button', { name: 'Copy to clipboard' }),
  };
  for (const [name, part] of Object.entries(parts)) {
    await expect(part, name).toHaveCount(1);
    await expect(part, name).toBeVisible();
    const box = (await part.boundingBox())!;
    expect(box.y, `${name} starts below the header`).toBeGreaterThanOrEqual(0);
    expect(box.y + box.height, `${name} ends above the fold`).toBeLessThanOrEqual(viewport.height);
    expect(box.x + box.width, `${name} stays inside the page`).toBeLessThanOrEqual(viewport.width);
  }
  await expect(parts.name).toHaveText('Golem');
  expect(await page.evaluate(() => window.scrollY)).toBe(0);
  // No horizontal page scroll: a long command scrolls inside its own block.
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(viewport.width);

  // The copy button sits in the frame's title bar, so it never covers a command.
  const button = (await parts.copy.boundingBox())!;
  const code = (await hero(page).locator('.expressive-code pre').boundingBox())!;
  expect(button.y + button.height).toBeLessThanOrEqual(code.y + 1);
  // The meadow is by day in the light theme and by night in the dark one: a dark name on
  // the day sky, a chalk name under the moon, with the shared header as the top of that sky.
  const sky = {
    light: { name: 'rgb(23, 19, 15)', header: 'rgb(169, 214, 236)', logo: /golem-mark-light/, moon: '0' },
    dark: { name: 'rgb(241, 236, 224)', header: 'rgb(12, 23, 41)', logo: /golem-mark-dark/, moon: '1' },
  }[theme];
  await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
  await expect(parts.name).toHaveCSS('color', sky.name);
  await expect(parts.name).toHaveCSS('font-family', /^Archivo/);
  await expect(page.locator('.page > .header')).toHaveCSS('background-color', sky.header);
  await expect(hero(page).locator('.moon')).toHaveCSS('opacity', sky.moon);
  // At night the golem falls into moonlight, and its eyes, mouth and chest light are lit.
  await expect(hero(page).locator('.moonlight')).toHaveCSS('opacity', sky.moon);
  await expect(hero(page).locator('.facelight')).toHaveCSS('opacity', sky.moon);
  const logo = page.locator('a.site-title img').filter({ visible: true });
  await expect(logo).toHaveCount(1);
  await expect(logo).toHaveAttribute('src', sky.logo);
  // The copy button says "Copy" on screen and keeps its full name for assistive technology.
  await expect(parts.copy).toHaveAttribute('title', 'Copy to clipboard');
  expect(await parts.copy.evaluate((b) => getComputedStyle(b, '::after').content)).toMatch(/^"Copy"/);
});

test('the name is read once: one h1, and the drawn name hidden from assistive technology', async ({ page }) => {
  await page.goto('/');
  await expect(page.getByRole('heading', { level: 1 })).toHaveCount(1);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Golem');
  // The hero is not a second landmark named "Golem", and the tab is not titled "Golem | Golem".
  await expect(page.getByRole('region', { name: 'Golem', exact: true })).toHaveCount(0);
  await expect(page).toHaveTitle('Golem: a tireless worker for your Mac');
  await expect(page.locator('meta[name="description"]')).toHaveAttribute('content', /always-on home server/);
  await expect(hero(page).locator('.hero-name')).toHaveAttribute('aria-hidden', 'true');
});

test('the install snippet is the docs/install.md region, and the copy button copies it exactly', async ({ page, context }) => {
  await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  await page.goto('/');
  const lines = hero(page).locator('.expressive-code .ec-line');
  await expect(lines).toHaveText(commands);

  const copy = hero(page).getByRole('button', { name: 'Copy to clipboard' });
  await copy.click();
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(commands.join('\n'));
  // No accent hue: the confirmation is ink on ground, not green.
  const feedback = hero(page).locator('.copy .feedback');
  const [bg, ink] = await page.evaluate(() => {
    const probe = document.createElement('span');
    document.body.append(probe);
    return ['--sl-color-text', '--sl-color-black'].map((token) => {
      probe.style.color = `var(${token})`;
      return getComputedStyle(probe).color;
    });
  });
  await expect(feedback).toHaveCSS('background-color', bg);
  await expect(feedback).toHaveCSS('color', ink);
  // Confirmed visibly and, through the polite live region, to screen readers.
  const live = hero(page).locator('.copy [aria-live="polite"]');
  await expect(live).toHaveText('Copied!');
  await expect(live.locator('.feedback')).toBeVisible();
});

test('the install command wraps inside its box, and a link explains what it runs', async ({ page }) => {
  await page.goto('/');
  const pre = hero(page).locator('.hero-install pre');
  const [client, scroll, frame] = await pre.evaluate((el) => [el.clientWidth, el.scrollWidth, el.parentElement!.clientWidth]);
  // The whole command is readable before it is copied: no sideways scrolling.
  expect(scroll).toBeLessThanOrEqual(client);
  // The pre fills its frame; the page's own `.wrap` column class must not reach it.
  expect(frame - client).toBeLessThanOrEqual(4);
  const note = hero(page).getByRole('link', { name: 'What the script does, or build it by hand' });
  await expect(note).toBeInViewport();
  await expect(note).toHaveAttribute('href', '/install/');
});

test('the mascot stands in the meadow at every width, as a decorative picture', async ({ page }) => {
  await page.goto('/');
  const mascot = hero(page).locator('picture.hero-mascot img');
  await expect(mascot).toHaveCount(1);
  await expect(mascot).toHaveAttribute('alt', '');
  // Served by the site itself, in modern formats, with a reserved box.
  await expect(mascot).toHaveAttribute('width', /^\d+$/);
  await expect(mascot).toHaveAttribute('height', /^\d+$/);
  const sources = await hero(page).locator('picture.hero-mascot source').evaluateAll((els) =>
    els.map((el) => [el.getAttribute('type'), el.getAttribute('srcset')]));
  expect(sources.map(([type]) => type)).toEqual(['image/avif', 'image/webp']);
  for (const [, srcset] of sources) expect(srcset).toMatch(/^\/_astro\//);

  await expect(mascot).toBeVisible();
  await expect.poll(() => mascot.evaluate((img: HTMLImageElement) => img.complete && img.naturalWidth > 0)).toBe(true);
  const box = (await mascot.boundingBox())!;
  const pitch = (await hero(page).locator('.hero-pitch').boundingBox())!;
  if (page.viewportSize()!.width >= 800) {
    // Beside the pitch, inside the first screen.
    expect(box.x).toBeGreaterThanOrEqual(pitch.x + pitch.width);
    expect(box.y + box.height).toBeLessThanOrEqual(page.viewportSize()!.height);
  } else {
    // Under the pitch, so the snippet keeps the first screen.
    expect(box.y).toBeGreaterThanOrEqual(pitch.y + pitch.height);
  }
  // A still picture: its light is painted in, and nothing is added or animated by CSS.
  // (At night separate layers shade it and light its face; the picture is untouched.)
  const style = await mascot.evaluate((img) => {
    const s = getComputedStyle(img);
    return [s.boxShadow, s.filter, s.animationName, s.transitionDuration];
  });
  expect(style).toEqual(['none', 'none', 'none', '0s']);
});

test('jumping to a section never scrolls the meadow inside itself', async ({ page }) => {
  await page.goto('/#install');
  await page.setViewportSize({ width: 520, height: 900 });
  // The blurred blades hang past the meadow's bottom; a scrollable meadow would shift its
  // layers up by that overhang and show a strip of its own background above the turf.
  expect(await page.locator('.meadow').evaluate((m) => [m.scrollTop, getComputedStyle(m).overflowY])).toEqual([0, 'clip']);
});

test('the landing page shares its header and footer with a docs page', async ({ page }) => {
  /** The shell as a visitor meets it: every header link and control, and the footer's place. */
  const shell = () =>
    page.evaluate(() => {
      const header = document.querySelector('header.header')!;
      const footer = document.querySelector('main footer');
      const style = (el: Element) => {
        const s = getComputedStyle(el);
        // The colours differ on purpose: on the landing page the header is the top of the sky.
        return [s.fontFamily, s.height];
      };
      return {
        links: [...header.querySelectorAll('a')].map((a) => [a.getAttribute('href'), a.textContent!.trim()]),
        // Pagefind fills its search box in when it loads, so its own buttons are left out.
        controls: [...header.querySelectorAll('button, select')].filter((c) => !c.closest('.pagefind-ui')).map((c) => c.getAttribute('aria-label') ?? c.textContent!.trim()),
        headerStyle: style(header),
        hasFooter: footer !== null && footer.closest('.content-panel') !== null,
        ground: getComputedStyle(document.body).backgroundColor,
      };
    });
  await page.goto('/');
  const landing = await shell();
  await page.goto('/requirements/');
  const docs = await shell();
  expect(landing).toEqual(docs);
  expect(landing.hasFooter).toBe(true);
  expect(landing.links.length).toBeGreaterThan(0);
});

const changesSource = readFileSync(fileURLToPath(new URL('../../../docs/what-golem-changes.md', import.meta.url)), 'utf8');
const supportRegion = extractRegion(changesSource, 'support-table')!;
/** The cells of each Markdown table row in the region, header first, separator dropped. */
const supportRows = supportRegion
  .split('\n')
  .filter((line) => line.startsWith('|'))
  .filter((line) => !/^\|[\s:|-]+\|$/.test(line))
  .map((line) => line.slice(1, -1).split('|').map((cell) => cell.trim()));

test('the Mac support table is the docs/what-golem-changes.md region', async ({ page }) => {
  await page.goto('/');
  const section = page.locator('section#macs');
  await expect(section.getByRole('heading', { level: 2, name: 'What Golem does on each Mac' })).toBeVisible();
  const table = section.locator('table');
  await expect(table).toHaveCount(1);
  const rendered = await table.locator('tr').evaluateAll((rows) =>
    rows.map((row) => [...row.children].map((cell) => cell.textContent!.trim())));
  expect(rendered).toEqual(supportRows);
  expect(supportRows.length).toBeGreaterThan(5);
  // The footnote and its Discussions link come with the region; no raw Markdown is left over.
  await expect(section.getByText('¹ Expected to work, but not tested yet.')).toBeVisible();
  await expect(section.getByRole('link', { name: 'Discussions' })).toHaveAttribute('href', 'https://github.com/rizanw/golem/discussions');
  await expect(section).not.toContainText('|');
  await expect(section).not.toContainText('golem:support-table');

  // The same table as on its docs page.
  await page.goto('/what-golem-changes/');
  const docs = await page.locator('.sl-markdown-content table').first().locator('tr').evaluateAll((rows) =>
    rows.map((row) => [...row.children].map((cell) => cell.textContent!.trim())));
  expect(docs).toEqual(rendered);
});

test('the page fits its width; the table scrolls inside its own box', async ({ page }) => {
  await page.goto('/');
  const viewport = page.viewportSize()!;
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(viewport.width);
  const box = page.getByRole('region', { name: 'What Golem does on each Mac' });
  const bounds = (await box.boundingBox())!;
  expect(bounds.x + bounds.width).toBeLessThanOrEqual(viewport.width);
  await expect(box).toHaveCSS('overflow-x', 'auto');
  // A box that scrolls can be reached and scrolled from the keyboard.
  await expect(box).toHaveAttribute('tabindex', '0');
  // No docs-table styling leaks in: no scroll-shadow gradients, and the first column is not clipped.
  await expect(box.locator('table')).toHaveCSS('background-image', 'none');
  const firstCell = box.locator('tbody td').first();
  expect(await firstCell.evaluate((td) => td.getBoundingClientRect().left >= td.closest('.scroll')!.getBoundingClientRect().left)).toBe(true);
});

test('the root-service warning links to the page that lists every change', async ({ page }) => {
  await page.goto('/');
  const warning = page.getByRole('complementary', { name: 'Golem runs a root service and changes power and firewall settings.' });
  await expect(warning).toHaveCount(1);
  await expect(warning).toBeVisible();
  await expect(warning).toContainText('Golem runs a root service and changes power and firewall settings.');
  await expect(warning).toContainText('Before you install, see everything Golem changes on your Mac.');
  const link = warning.getByRole('link');
  await expect(link).toHaveAttribute('href', '/what-golem-changes/');
  await link.click();
  await expect(page).toHaveURL(/\/what-golem-changes\/$/);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('What Golem changes on your Mac');
});

test('the page links to the docs, the repository and Discussions', async ({ page }) => {
  await page.goto('/');
  const next = page.getByRole('navigation', { name: 'Next steps' });
  await expect(next.getByRole('link', { name: 'Repository' })).toHaveAttribute('href', 'https://github.com/rizanw/golem');
  await expect(next.getByRole('link', { name: 'Discussions' })).toHaveAttribute('href', 'https://github.com/rizanw/golem/discussions');
  const docs = next.getByRole('link', { name: 'Read the docs' });
  await expect(docs).toHaveAttribute('href', '/requirements/');
  await docs.click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Requirements');
});
