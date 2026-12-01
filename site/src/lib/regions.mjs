// Shared regions: the install snippet and the Mac support table are written once,
// in a docs page, fenced by HTML comments, and copied into the README:
//   <!-- golem:install --> … <!-- /golem:install -->
//   <!-- golem:support-table --> … <!-- /golem:support-table -->

/** Normalise CRLF and lone CR line endings to LF. */
export function normalizeEol(text) {
  return text.replace(/\r\n?/g, '\n');
}

export const openMarker = (name) => `<!-- golem:${name} -->`;
export const closeMarker = (name) => `<!-- /golem:${name} -->`;

/**
 * Return the inner text of region `name`, LF-normalised, or null when either
 * marker is missing. One line break directly after the opening marker and one
 * directly before the closing marker belong to the fence, not the body.
 * @param {string} markdown
 * @param {string} name
 * @returns {string | null}
 */
export function extractRegion(markdown, name) {
  const text = normalizeEol(markdown);
  const open = openMarker(name);
  const start = text.indexOf(open);
  if (start === -1) return null;
  const bodyStart = start + open.length;
  const end = text.indexOf(closeMarker(name), bodyStart);
  if (end === -1) return null;
  let body = text.slice(bodyStart, end);
  if (body.startsWith('\n')) body = body.slice(1);
  if (body.endsWith('\n')) body = body.slice(0, -1);
  return body;
}

/**
 * Compare two region bodies after LF normalisation.
 * @param {string} a expected (the docs page copy)
 * @param {string} b actual (the README copy)
 * @returns {null | { line: number, expected: string | null, actual: string | null }}
 *   null when equal; otherwise the first differing line (1-based), with null
 *   standing for a line that one side does not have.
 */
export function diffRegion(a, b) {
  const x = normalizeEol(a);
  const y = normalizeEol(b);
  if (x === y) return null;
  const xs = x.split('\n');
  const ys = y.split('\n');
  for (let i = 0; ; i++) {
    if (xs[i] !== ys[i]) {
      return { line: i + 1, expected: xs[i] ?? null, actual: ys[i] ?? null };
    }
  }
}
