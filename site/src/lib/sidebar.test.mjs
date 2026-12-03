import { describe, it, expect } from 'vitest';
import * as fc from 'fast-check';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { buildSidebar, readPages } from './sidebar.mjs';

const page = fc.record({
  title: fc.string(),
  group: fc.constantFrom('Get started', 'Use', 'Reference', 'Troubleshoot'),
  order: fc.integer({ min: -5, max: 20 }),
});
const pages = fc
  .uniqueArray(fc.tuple(fc.stringMatching(/^[a-z][a-z0-9-]{0,12}$/), page), { selector: ([slug]) => slug, maxLength: 15 })
  .map((ps) => ps.map(([slug, p]) => ({ slug, ...p })));

describe('every page appears once, in its group and order', () => {
  it('lists each slug exactly once, under its own group, with non-decreasing order', () => {
    fc.assert(
      fc.property(pages, (ps) => {
        const sidebar = buildSidebar(ps);
        const bySlug = new Map(ps.map((p) => [p.slug, p]));
        const listed = sidebar.flatMap((g) => g.items);
        expect(listed.toSorted()).toEqual([...bySlug.keys()].sort());
        expect(new Set(sidebar.map((g) => g.label)).size).toBe(sidebar.length);
        for (const g of sidebar) {
          expect(g.items.length).toBeGreaterThan(0);
          const orders = g.items.map((s) => {
            expect(bySlug.get(s).group).toBe(g.label);
            return bySlug.get(s).order;
          });
          for (let i = 1; i < orders.length; i++) expect(orders[i]).toBeGreaterThanOrEqual(orders[i - 1]);
        }
        const firsts = sidebar.map((g) => bySlug.get(g.items[0]).order);
        for (let i = 1; i < firsts.length; i++) expect(firsts[i]).toBeGreaterThanOrEqual(firsts[i - 1]);
      }),
    );
  });

  it('breaks order ties by title', () => {
    const sidebar = buildSidebar([
      { slug: 'b', title: 'Beta', group: 'Use', order: 2 },
      { slug: 'a', title: 'Alpha', group: 'Use', order: 2 },
      { slug: 'i', title: 'Install', group: 'Get started', order: 1 },
    ]);
    expect(sidebar).toEqual([
      { label: 'Get started', items: ['i'] },
      { label: 'Use', items: ['a', 'b'] },
    ]);
  });
});

describe('readPages', () => {
  it('reads title, group and order from each .md file, slug from its name', () => {
    const dir = mkdtempSync(join(tmpdir(), 'golem-sidebar-'));
    try {
      writeFileSync(join(dir, 'install.md'), '---\ntitle: Install\ngroup: Get started\norder: 1\n---\n# Install\n');
      writeFileSync(join(dir, 'notes.txt'), 'ignored');
      writeFileSync(join(dir, 'bare.md'), '# No front matter\n');
      expect(readPages(dir)).toEqual([
        { slug: 'bare', title: undefined, group: undefined, order: undefined },
        { slug: 'install', title: 'Install', group: 'Get started', order: 1 },
      ]);
    } finally {
      rmSync(dir, { recursive: true });
    }
  });
});
