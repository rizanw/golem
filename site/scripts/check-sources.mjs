// Checks the Markdown pages in docs/ before Astro runs, and fails the build naming
// the file at fault when:
//   - a region the README shares with a docs page differs from the docs page's copy
//   - a relative `.md` link in a docs page points nowhere
//   - a docs page lacks `title`, `group` or `order` in its front matter
//   - a line of the install snippet starts with a prompt character, which would
//     break copy and paste
import { readdirSync, readFileSync, existsSync } from 'node:fs';
import { join, relative, resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import matter from 'gray-matter';
import { unified } from 'unified';
import remarkParse from 'remark-parse';
import { visit } from 'unist-util-visit';
import { extractRegion, diffRegion, openMarker, closeMarker } from '../src/lib/regions.mjs';
import { rewriteDocLink } from '../src/lib/remark-doc-links.mjs';

/** Regions shared with the README, and the docs page that owns each. */
export const REGIONS = [
  { name: 'install', source: 'install.md' },
  { name: 'support-table', source: 'what-golem-changes.md' },
];

export const FIELDS = ['title', 'group', 'order'];

const isMissing = (v) => v === undefined || v === null || (typeof v === 'string' && v.trim() === '');

/**
 * Check the Markdown pages in `{root}/docs` and the README at `{root}/README.md`.
 * @param {string} root repository root
 * @returns {string[]} one message per problem, each naming the file; empty when clean
 */
export function checkSources(root) {
  const docsDir = join(root, 'docs');
  const readmePath = join(root, 'README.md');
  const rel = (p) => relative(root, p);
  const errors = [];

  const files = readdirSync(docsDir).filter((f) => f.endsWith('.md')).sort();
  const slugs = files.map((f) => f.slice(0, -'.md'.length));
  const parser = unified().use(remarkParse);

  for (const f of files) {
    const path = join(docsDir, f);
    const { data, content } = matter(readFileSync(path, 'utf8'));

    for (const field of FIELDS) {
      if (isMissing(data[field])) errors.push(`${rel(path)}: missing ${field}`);
    }
    if (!isMissing(data.order) && typeof data.order !== 'number') {
      errors.push(`${rel(path)}: order must be a number, got ${JSON.stringify(data.order)}`);
    }

    visit(parser.parse(content), ['link', 'definition'], (node) => {
      const result = rewriteDocLink(node.url, slugs);
      if ('error' in result) errors.push(`${rel(path)}: broken link ${node.url}`);
    });
  }

  const readme = existsSync(readmePath) ? readFileSync(readmePath, 'utf8') : null;
  if (readme === null) errors.push(`${rel(readmePath)}: file not found`);

  for (const { name, source } of REGIONS) {
    const sourcePath = join(docsDir, source);
    if (!existsSync(sourcePath)) {
      errors.push(`${rel(sourcePath)}: file not found (holds region "${name}")`);
      continue;
    }
    const expected = extractRegion(readFileSync(sourcePath, 'utf8'), name);
    if (expected === null) {
      errors.push(`${rel(sourcePath)}: region "${name}" missing (${openMarker(name)} … ${closeMarker(name)})`);
      continue;
    }

    if (name === 'install') {
      expected.split('\n').forEach((line, i) => {
        if (line.startsWith('$ ') || line.startsWith('% ')) {
          errors.push(`${rel(sourcePath)}: region "install" line ${i + 1} starts with a prompt character: ${line}`);
        }
      });
    }

    if (readme === null) continue;
    const actual = extractRegion(readme, name);
    if (actual === null) {
      errors.push(`${rel(readmePath)}: region "${name}" missing (${openMarker(name)} … ${closeMarker(name)})`);
      continue;
    }
    const diff = diffRegion(expected, actual);
    if (diff) {
      errors.push(
        `${rel(readmePath)} region "${name}" differs from ${rel(sourcePath)} at line ${diff.line}\n` +
          `  expected: ${diff.expected ?? '(no line)'}\n` +
          `  actual:   ${diff.actual ?? '(no line)'}`,
      );
    }
  }

  return errors;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const root = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
  const errors = checkSources(root);
  for (const e of errors) console.error(e);
  if (errors.length) {
    console.error(`check-sources: ${errors.length} problem${errors.length === 1 ? '' : 's'}`);
    process.exit(1);
  }
  console.log('check-sources: ok');
}
