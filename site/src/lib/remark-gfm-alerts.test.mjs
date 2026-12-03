import { describe, it, expect } from 'vitest';
import * as fc from 'fast-check';
import { unified } from 'unified';
import remarkParse from 'remark-parse';
import remarkGfmAlerts, { alertToAside, ALERT_KINDS } from './remark-gfm-alerts.mjs';

const MAPPING = { NOTE: 'note', TIP: 'tip', IMPORTANT: 'note', WARNING: 'caution', CAUTION: 'danger' };

const parse = (md) => unified().use(remarkParse).parse(md);
const transform = (md) => {
  const p = unified().use(remarkParse).use(remarkGfmAlerts);
  return p.runSync(p.parse(md));
};
const stripPositions = (node) =>
  JSON.parse(JSON.stringify(node, (k, v) => (k === 'position' ? undefined : v)));

// Markdown blocks that parse the same inside and outside a blockquote.
const word = fc.stringMatching(/^[a-z]{1,8}$/);
const words = fc.array(word, { minLength: 1, maxLength: 6 }).map((ws) => ws.join(' '));
const inline = fc.oneof(words, words.map((w) => `*${w}*`), words.map((w) => `\`${w}\``), words.map((w) => `**${w}**`));
const paragraph = fc.array(inline, { minLength: 1, maxLength: 3 }).map((xs) => xs.join(' '));
const list = fc.array(paragraph, { minLength: 1, maxLength: 3 }).map((xs) => xs.map((x) => `- ${x}`).join('\n'));
const code = words.map((w) => '```sh\n' + w + '\n```');
const body = fc.array(fc.oneof(paragraph, list, code), { minLength: 1, maxLength: 4 }).map((bs) => bs.join('\n\n'));
const kind = fc.constantFrom(...ALERT_KINDS).chain((k) => fc.constantFrom(k, k.toLowerCase()));

const quote = (md) => md.split('\n').map((l) => (l ? `> ${l}` : '>')).join('\n');

describe('alertToAside', () => {
  it('maps every GitHub alert kind to its aside type', () => {
    for (const [k, v] of Object.entries(MAPPING)) expect(alertToAside(k)).toBe(v);
    expect(alertToAside('DANGER')).toBeNull();
  });
});

describe('every alert kind maps to a styled aside', () => {
  it('yields one aside of the mapped type with the body nodes unchanged', () => {
    fc.assert(
      fc.property(kind, body, fc.boolean(), (k, b, blankAfterMarker) => {
        const md = quote(`[!${k}]\n${blankAfterMarker ? '\n' : ''}${b}`);
        const tree = transform(md);
        expect(tree.children).toHaveLength(1);
        const [aside] = tree.children;
        expect(aside.type).toBe('containerDirective');
        expect(aside.name).toBe(MAPPING[k.toUpperCase()]);
        const [title, ...rest] = aside.children;
        expect(title.data).toEqual({ directiveLabel: true });
        expect(title.children).toEqual([{ type: 'text', value: k.charAt(0).toUpperCase() + k.slice(1).toLowerCase() }]);
        expect(stripPositions(rest)).toEqual(stripPositions(parse(b).children));
      }),
    );
  });

  it('leaves ordinary blockquotes and unknown kinds alone', () => {
    fc.assert(
      fc.property(fc.oneof(body, body.map((b) => `[!DANGER]\n${b}`), body.map((b) => `see [!NOTE]\n${b}`)), (b) => {
        const md = quote(b);
        expect(transform(md)).toEqual(parse(md));
      }),
    );
  });
});
