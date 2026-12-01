// Starlight autogenerates sidebar groups only from directories, but the docs are
// one flat folder, so the groups are built from each page's front matter instead.
import { readdirSync, readFileSync } from 'node:fs';
import { join, basename } from 'node:path';
import matter from 'gray-matter';

/**
 * Read the front matter of every `dir/*.md`, sorted by file name.
 * @param {string} dir
 * @returns {{ slug: string, title: unknown, group: unknown, order: unknown }[]}
 */
export function readPages(dir) {
  return readdirSync(dir)
    .filter((f) => f.endsWith('.md'))
    .sort()
    .map((f) => {
      const { data } = matter(readFileSync(join(dir, f), 'utf8'));
      return { slug: basename(f, '.md'), title: data.title, group: data.group, order: data.order };
    });
}

const byOrderThenTitle = (a, b) => a.order - b.order || String(a.title).localeCompare(String(b.title)) || a.slug.localeCompare(b.slug);

/**
 * Group pages for Starlight's `sidebar` option. Groups are ordered by their
 * lowest page `order` (ties by label); pages by `order`, then title.
 * @param {{ slug: string, title: string, group: string, order: number }[]} pages
 * @returns {{ label: string, items: string[] }[]}
 */
export function buildSidebar(pages) {
  const groups = new Map();
  for (const page of pages) {
    if (!groups.has(page.group)) groups.set(page.group, []);
    groups.get(page.group).push(page);
  }
  return [...groups]
    .map(([label, members]) => ({ label, members: members.toSorted(byOrderThenTitle) }))
    .sort((a, b) => a.members[0].order - b.members[0].order || a.label.localeCompare(b.label))
    .map(({ label, members }) => ({ label, items: members.map((p) => p.slug) }));
}
