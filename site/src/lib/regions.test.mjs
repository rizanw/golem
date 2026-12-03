import { describe, it, expect } from 'vitest';
import * as fc from 'fast-check';
import { extractRegion, diffRegion, normalizeEol, openMarker, closeMarker } from './regions.mjs';

const NAMES = ['install', 'support-table'];
const name = fc.constantFrom(...NAMES);

// Markdown-ish lines: plain text, headings, code fences, comments, CRLF endings.
const line = fc.oneof(
  fc.string(),
  fc.constantFrom('# Heading', '```sh', '```', '| a | b |', '<!-- note -->', '> [!NOTE]', ''),
);
const lfText = fc.array(line, { maxLength: 8 }).map((ls) => normalizeEol(ls.join('\n')));
const anyEolText = fc
  .tuple(fc.array(line, { maxLength: 8 }), fc.constantFrom('\n', '\r\n'))
  .map(([ls, eol]) => ls.join(eol));

const hasMarker = (s) => NAMES.some((n) => s.includes(openMarker(n)) || s.includes(closeMarker(n)));

describe('a region reads back exactly what was written', () => {
  it('extractRegion returns the body written between the markers', () => {
    fc.assert(
      fc.property(name, anyEolText, lfText, anyEolText, fc.constantFrom('\n', '\r\n'), (n, before, body, after, eol) => {
        fc.pre(!hasMarker(before) && !hasMarker(body));
        const md = `${before}${eol}${openMarker(n)}${eol}${body.replaceAll('\n', eol)}${eol}${closeMarker(n)}${eol}${after}`;
        expect(extractRegion(md, n)).toBe(body);
      }),
    );
  });

  it('returns null when a marker is missing', () => {
    fc.assert(
      fc.property(name, lfText, (n, text) => {
        fc.pre(!hasMarker(text));
        expect(extractRegion(text, n)).toBeNull();
        expect(extractRegion(`${openMarker(n)}\n${text}`, n)).toBeNull();
        expect(extractRegion(`${text}\n${closeMarker(n)}`, n)).toBeNull();
      }),
    );
  });

  it('reads the named region when both are present', () => {
    const md = `${openMarker('install')}\nbrew install golem\n${closeMarker('install')}\n\n${openMarker('support-table')}\n| x |\n${closeMarker('support-table')}`;
    expect(extractRegion(md, 'install')).toBe('brew install golem');
    expect(extractRegion(md, 'support-table')).toBe('| x |');
  });
});

describe('the README check passes only on equal regions', () => {
  // Pairs that are often equal (identical, or equal up to CRLF) and often near misses.
  const pair = fc.oneof(
    fc.tuple(anyEolText, anyEolText),
    lfText.map((a) => [a, a.replaceAll('\n', '\r\n')]),
    fc.tuple(lfText, fc.nat(), line).map(([a, i, l]) => {
      const ls = a.split('\n');
      ls.splice(i % (ls.length + 1), 0, l);
      return [a, ls.join('\n')];
    }),
  );

  it('is null exactly when the bodies are equal after LF normalisation', () => {
    fc.assert(
      fc.property(pair, fc.boolean(), ([a, b], swap) => {
        const [x, y] = swap ? [b, a] : [a, b];
        const d = diffRegion(x, y);
        const equal = normalizeEol(x) === normalizeEol(y);
        expect(d === null).toBe(equal);
        if (d) {
          const xs = normalizeEol(x).split('\n');
          const ys = normalizeEol(y).split('\n');
          expect(xs.slice(0, d.line - 1)).toEqual(ys.slice(0, d.line - 1));
          expect(d.expected).toBe(xs[d.line - 1] ?? null);
          expect(d.actual).toBe(ys[d.line - 1] ?? null);
          expect(d.expected).not.toBe(d.actual);
        }
      }),
    );
  });

  it('names the first differing line', () => {
    expect(diffRegion('a\nb\nc', 'a\nB\nc')).toEqual({ line: 2, expected: 'b', actual: 'B' });
    expect(diffRegion('a\nb', 'a\nb\n')).toEqual({ line: 3, expected: null, actual: '' });
    expect(diffRegion('a\r\nb', 'a\nb')).toBeNull();
  });
});
