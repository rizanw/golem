// Docs pages end to end: the sidebar, alerts as asides, search with no match,
// the not-found page, edit links and the logo.
import { test, expect } from '@playwright/test';
import { fileURLToPath } from 'node:url';
import { readPages } from '../../src/lib/sidebar.mjs';

const pages = readPages(fileURLToPath(new URL('../../../docs', import.meta.url))) as {
  slug: string;
  title: string;
  group: string;
  order: number;
}[];

type SidebarGroup = { label: string; items: { href: string; current: string | null }[] };

/** Read the sidebar as rendered, whether or not the mobile pane is open. */
async function readSidebar(page: import('@playwright/test').Page): Promise<SidebarGroup[]> {
  return page.locator('#starlight__sidebar ul.top-level > li > details').evaluateAll((groups) =>
    groups.map((g) => ({
      label: g.querySelector('summary .group-label')?.textContent?.trim() ?? '',
      items: [...g.querySelectorAll(':scope > ul > li > a')].map((a) => ({
        href: a.getAttribute('href') ?? '',
        current: a.getAttribute('aria-current'),
      })),
    })),
  );
}

test('every docs page is in the sidebar, in its group and order, with the open page marked', async ({ page }) => {
  expect(pages.length).toBeGreaterThan(0);
  const minOrder = (group: string) => Math.min(...pages.filter((p) => p.group === group).map((p) => p.order));

  for (const source of pages) {
    await page.goto(`/${source.slug}/`);
    const sidebar = await readSidebar(page);

    // Every docs page appears exactly once, under its own group.
    const listed = sidebar.flatMap((g) => g.items.map((i) => ({ group: g.label, ...i })));
    expect(listed.map((i) => i.href).toSorted()).toEqual(pages.map((p) => `/${p.slug}/`).toSorted());
    for (const p of pages) {
      expect(listed.find((i) => i.href === `/${p.slug}/`)?.group, p.slug).toBe(p.group);
    }

    // Groups run by their lowest order; pages within a group by order.
    const groupMins = sidebar.map((g) => minOrder(g.label));
    expect(groupMins).toEqual(groupMins.toSorted((a, b) => a - b));
    for (const g of sidebar) {
      const orders = g.items.map((i) => pages.find((p) => `/${p.slug}/` === i.href)!.order);
      expect(orders, g.label).toEqual(orders.toSorted((a, b) => a - b));
    }

    // Only the open page carries aria-current="page".
    expect(listed.filter((i) => i.current === 'page').map((i) => i.href)).toEqual([`/${source.slug}/`]);
  }
});

test('GitHub alerts render as Starlight asides', async ({ page }) => {
  await page.goto('/remote-access/');
  await expect(page.locator('aside.starlight-aside')).toHaveCount(2);

  const warning = page.locator('aside.starlight-aside--caution');
  await expect(warning).toHaveAttribute('aria-label', 'Warning');
  await expect(warning).toContainText('you could lock yourself out');

  const important = page.locator('aside.starlight-aside--note');
  await expect(important).toHaveAttribute('aria-label', 'Important');
  await expect(important).toContainText('Remote access starts off');

  await expect(page.locator('.sl-markdown-content')).not.toContainText('[!');
});

test('a search with no match says nothing matched', async ({ page }) => {
  await page.goto('/requirements/');
  await page.getByRole('button', { name: 'Search' }).click();
  const input = page.getByRole('dialog', { name: 'Search' }).getByRole('textbox', { name: 'Search' });
  await input.fill('zqxjvwk');
  await expect(page.getByText('No results for zqxjvwk')).toBeVisible();
});

test('an unknown address shows the not-found page', async ({ page }) => {
  const response = await page.goto('/no-such-page/');
  expect(response?.status()).toBe(404);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('404');
  await expect(page.getByText('Page not found.')).toBeVisible();
  await expect(page.locator('a.site-title')).toHaveAttribute('href', '/');
  await expect(page.getByRole('button', { name: 'Search' })).toBeVisible();
});

test('every docs page has an edit link to its Markdown file on GitHub', async ({ page }) => {
  for (const source of pages) {
    await page.goto(`/${source.slug}/`);
    await expect(page.getByRole('link', { name: 'Edit page' })).toHaveAttribute(
      'href',
      `https://github.com/rizanw/golem/edit/main/docs/${source.slug}.md`,
    );
  }
});

test('a page with no headings has no "On this page" list; a page with headings keeps it', async ({ page }) => {
  await page.goto('/remote-access/');
  await expect(page.locator('starlight-toc, mobile-starlight-toc')).toHaveCount(0);
  await page.goto('/uninstall/');
  await expect(page.locator('starlight-toc, mobile-starlight-toc')).not.toHaveCount(0);
});

test('the logo is on every page, matching the theme, and is the tab icon', async ({ page }) => {
  const visibleMark = (p: typeof page) =>
    p.locator('a.site-title img').filter({ visible: true });

  for (const path of [...pages.map((p) => `/${p.slug}/`), '/no-such-page/']) {
    for (const theme of ['dark', 'light'] as const) {
      await page.addInitScript((t) => localStorage.setItem('starlight-theme', t), theme);
      await page.goto(path);
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      const mark = visibleMark(page);
      await expect(mark, `${theme} ${path}`).toHaveCount(1);
      // The logo is decorative beside the visible title; the link is read once as "Golem".
      await expect(mark).toHaveAttribute('alt', '');
      await expect(page.locator('a.site-title')).toHaveAccessibleName('Golem');
      await expect(mark).toHaveAttribute('src', new RegExp(`golem-mark-${theme}`));
      expect(await mark.evaluate((img: HTMLImageElement) => img.complete && img.naturalWidth > 0)).toBe(true);
    }
    await expect(page.locator('link[rel="shortcut icon"], link[rel="icon"]').first()).toHaveAttribute('href', '/favicon.svg');
  }

  const favicon = await page.request.get('/favicon.svg');
  expect(favicon.ok()).toBe(true);
  const svg = await favicon.text();
  // One file for every tab strip: the light logo on a rounded dark plate.
  expect(svg).toMatch(/<rect[^>]*fill="#222326"/);
  expect(svg).toMatch(/<path[^>]*fill="#f2f2f0"[^>]*fill-rule="evenodd"/);
  expect(svg).not.toContain('prefers-color-scheme');
});
