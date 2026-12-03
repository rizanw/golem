import { describe, it, expect } from 'vitest';
import * as fc from 'fast-check';
import { unified } from 'unified';
import remarkParse from 'remark-parse';
import { visit } from 'unist-util-visit';
import remarkDocLinks, { rewriteDocLink } from './remark-doc-links.mjs';

const slug = fc.stringMatching(/^[a-z][a-z0-9-]{0,12}$/);
const anchor = fc.oneof(fc.constant(''), fc.stringMatching(/^#[a-z0-9-]{0,12}$/));
const prefix = fc.constantFrom('', './');

describe('doc links resolve or fail, never pass broken', () => {
  it('resolves a link to a known slug to /{slug}/ plus the anchor', () => {
    fc.assert(
      fc.property(fc.uniqueArray(slug, { minLength: 1 }), fc.nat(), prefix, anchor, (slugs, i, pre, a) => {
        const target = slugs[i % slugs.length];
        expect(rewriteDocLink(`${pre}${target}.md${a}`, slugs)).toEqual({ url: `/${target}/${a}` });
      }),
    );
  });

  it('returns an error naming the href when the target is not a known slug', () => {
    fc.assert(
      fc.property(fc.uniqueArray(slug), slug, prefix, anchor, (slugs, target, pre, a) => {
        fc.pre(!slugs.includes(target));
        const href = `${pre}${target}.md${a}`;
        const result = rewriteDocLink(href, slugs);
        expect(result).toHaveProperty('error');
        expect(result.error).toContain(href);
      }),
    );
  });

  it('rejects .md links that leave the docs folder', () => {
    for (const href of ['../README.md', 'brand/notes.md#x', '../docs/install.md']) {
      expect(rewriteDocLink(href, ['install', 'notes', 'README'])).toEqual({ error: `broken doc link: ${href}` });
    }
  });

  it('leaves non-doc links unchanged', () => {
    for (const href of ['https://github.com/rizanw/golem', 'mailto:a@b.c', '#section', '/install/', 'image.png', 'https://x.dev/a.md']) {
      expect(rewriteDocLink(href, ['install'])).toEqual({ url: href });
    }
  });
});

describe('remarkDocLinks plugin', () => {
  const run = (md, slugs) => {
    const processor = unified().use(remarkParse).use(remarkDocLinks, { slugs });
    const tree = processor.runSync(processor.parse(md), { path: 'docs/install.md' });
    const urls = [];
    visit(tree, ['link', 'definition'], (n) => {
      urls.push(n.url);
    });
    return urls;
  };

  it('rewrites inline and reference links', () => {
    const md = 'See [req](./requirements.md#mac) and [ref][r] or [gh](https://github.com).\n\n[r]: uninstall.md\n';
    expect(run(md, ['requirements', 'uninstall'])).toEqual(['/requirements/#mac', 'https://github.com', '/uninstall/']);
  });

  it('fails the build naming the file, line and href', () => {
    expect(() => run('ok\n\n[x](./missing.md)\n', ['install'])).toThrow('docs/install.md:3: broken doc link: ./missing.md');
  });
});
