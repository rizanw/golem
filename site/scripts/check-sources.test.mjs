import { describe, it, expect, afterEach } from 'vitest';
import * as fc from 'fast-check';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { checkSources, FIELDS } from './check-sources.mjs';

const INSTALL = '```sh\ngit clone https://example.com/golem.git\ncd golem\n```';
const TABLE = '| | A | B |\n|---|:-:|:-:|\n| x | ✓ | |\n\n¹ footnote';
const fence = (name, body) => `<!-- golem:${name} -->\n${body}\n<!-- /golem:${name} -->`;

const frontMatter = (fields) =>
  `---\n${Object.entries(fields)
    .map(([k, v]) => `${k}: ${JSON.stringify(v)}`)
    .join('\n')}\n---\n\n`;

const FULL = { title: 'T', group: 'Reference', order: 1 };

/** A clean fixture repo; `overrides` replaces files (null deletes). */
function baseFiles() {
  return {
    'README.md': `# Golem\n\n${fence('support-table', TABLE)}\n\n## Install\n\n${fence('install', INSTALL)}\n`,
    'docs/install.md': `${frontMatter({ title: 'Install', group: 'Get started', order: 1 })}${fence('install', INSTALL)}\n\nSee [usage](./usage.md#flags).\n`,
    'docs/what-golem-changes.md': `${frontMatter({ title: 'Changes', group: 'Reference', order: 2 })}${fence('support-table', TABLE)}\n`,
    'docs/usage.md': `${frontMatter({ title: 'Usage', group: 'Use', order: 3 })}Back to [install](install.md) or [GitHub](https://github.com).\n`,
  };
}

const roots = [];
function makeRepo(overrides = {}) {
  const root = mkdtempSync(join(tmpdir(), 'golem-check-'));
  roots.push(root);
  mkdirSync(join(root, 'docs'));
  for (const [path, text] of Object.entries({ ...baseFiles(), ...overrides })) {
    if (text !== null) writeFileSync(join(root, path), text);
  }
  return root;
}
afterEach(() => {
  while (roots.length) rmSync(roots.pop(), { recursive: true, force: true });
});

describe('check-sources on fixtures', () => {
  it('passes a clean repo', () => {
    expect(checkSources(makeRepo())).toEqual([]);
  });

  const cases = [
    {
      name: 'README install region differs',
      overrides: { 'README.md': baseFiles()['README.md'].replace('cd golem', 'cd golem2') },
      file: 'README.md',
      expect: ['region "install" differs from docs/install.md at line 3', 'expected: cd golem', 'actual:   cd golem2'],
    },
    {
      name: 'README support table has an extra line',
      overrides: { 'README.md': baseFiles()['README.md'].replace('¹ footnote', '¹ footnote\nextra') },
      file: 'README.md',
      expect: ['region "support-table" differs from docs/what-golem-changes.md at line 6', '(no line)'],
    },
    {
      name: 'README lacks a region',
      overrides: { 'README.md': '# Golem\n\n' + fence('install', INSTALL) + '\n' },
      file: 'README.md',
      expect: ['region "support-table" missing'],
    },
    {
      name: 'docs page lacks its region',
      overrides: { 'docs/install.md': `${frontMatter({ title: 'Install', group: 'Get started', order: 1 })}${INSTALL}\n` },
      file: 'docs/install.md',
      expect: ['region "install" missing'],
    },
    {
      name: 'broken doc link',
      overrides: { 'docs/usage.md': `${frontMatter({ title: 'Usage', group: 'Use', order: 3 })}See [gone](./nope.md#x).\n` },
      file: 'docs/usage.md',
      expect: ['broken link ./nope.md#x'],
    },
    {
      name: 'broken reference-style link',
      overrides: { 'docs/usage.md': `${frontMatter({ title: 'Usage', group: 'Use', order: 3 })}See [gone][g].\n\n[g]: missing.md\n` },
      file: 'docs/usage.md',
      expect: ['broken link missing.md'],
    },
    {
      name: 'missing front matter',
      overrides: { 'docs/extra.md': 'No front matter here.\n' },
      file: 'docs/extra.md',
      expect: ['missing title', 'missing group', 'missing order'],
    },
    {
      name: 'order is not a number',
      overrides: { 'docs/extra.md': `${frontMatter({ title: 'X', group: 'Use', order: 'first' })}x\n` },
      file: 'docs/extra.md',
      expect: ['order must be a number'],
    },
    {
      name: 'prompt character in the install snippet',
      overrides: (() => {
        const bad = INSTALL.replace('cd golem', '$ cd golem');
        const files = baseFiles();
        return {
          'docs/install.md': files['docs/install.md'].replace(INSTALL, bad),
          'README.md': files['README.md'].replace(INSTALL, bad),
        };
      })(),
      file: 'docs/install.md',
      expect: ['line 3 starts with a prompt character: $ cd golem'],
    },
    {
      name: 'zsh prompt character in the install snippet',
      overrides: (() => {
        const bad = INSTALL.replace('cd golem', '% cd golem');
        const files = baseFiles();
        return {
          'docs/install.md': files['docs/install.md'].replace(INSTALL, bad),
          'README.md': files['README.md'].replace(INSTALL, bad),
        };
      })(),
      file: 'docs/install.md',
      expect: ['starts with a prompt character: % cd golem'],
    },
  ];

  for (const c of cases) {
    it(`fails and names ${c.file}: ${c.name}`, () => {
      const errors = checkSources(makeRepo(c.overrides));
      expect(errors.length).toBeGreaterThan(0);
      const joined = errors.join('\n');
      expect(errors.every((e) => e.startsWith(c.file))).toBe(true);
      for (const part of c.expect) expect(joined).toContain(part);
    });
  }
});

describe('a missing front-matter field always names the file', () => {
  const missingSubset = fc.subarray(FIELDS, { minLength: 1 });
  const emptyValue = fc.constantFrom('absent', 'null', 'empty');
  const fileName = fc.stringMatching(/^[a-z][a-z0-9-]{0,15}$/).filter((s) => !['install', 'usage', 'what-golem-changes'].includes(s));

  it('fails with the path and every missing field', () => {
    fc.assert(
      fc.property(fileName, missingSubset, emptyValue, (name, missing, how) => {
        const fields = { ...FULL };
        for (const f of missing) {
          if (how === 'absent') delete fields[f];
          else fields[f] = how === 'null' ? null : '';
        }
        const root = makeRepo({ [`docs/${name}.md`]: `${frontMatter(fields)}Body.\n` });
        const errors = checkSources(root);
        const path = `docs/${name}.md`;
        for (const f of missing) expect(errors).toContain(`${path}: missing ${f}`);
        for (const f of FIELDS.filter((x) => !missing.includes(x))) expect(errors).not.toContain(`${path}: missing ${f}`);
        rmSync(root, { recursive: true, force: true });
        roots.splice(roots.indexOf(root), 1);
      }),
      { numRuns: 50 },
    );
  });
});

describe('the CLI', () => {
  it('passes on this repository', () => {
    const script = fileURLToPath(new URL('./check-sources.mjs', import.meta.url));
    expect(execFileSync('node', [script], { encoding: 'utf8' })).toContain('check-sources: ok');
  });
});
