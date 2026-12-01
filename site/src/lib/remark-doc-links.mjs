// The docs pages link to each other GitHub-style
// (`./install.md#homebrew`); on the site those become `/install/#homebrew`.
import { visit } from 'unist-util-visit';

const SCHEME = /^[a-z][a-z0-9+.-]*:/i;

/**
 * Map a relative `.md` link to its site route. Other links come back unchanged.
 * @param {string} href
 * @param {Iterable<string>} slugs slugs of the existing docs pages
 * @returns {{ url: string } | { error: string }}
 */
export function rewriteDocLink(href, slugs) {
  if (SCHEME.test(href) || href.startsWith('/') || href.startsWith('#')) return { url: href };
  const hashAt = href.indexOf('#');
  const path = hashAt === -1 ? href : href.slice(0, hashAt);
  const anchor = hashAt === -1 ? '' : href.slice(hashAt);
  if (!path.toLowerCase().endsWith('.md')) return { url: href };
  const slug = path.replace(/^(\.\/)+/, '').slice(0, -'.md'.length);
  if (!new Set(slugs).has(slug)) return { error: `broken doc link: ${href}` };
  return { url: `/${slug}/${anchor}` };
}

/**
 * Remark plugin: rewrite doc links in `link` and `definition` nodes, and fail
 * on a link to a page that does not exist, naming the file and href.
 * @param {{ slugs: Iterable<string> }} options
 */
export default function remarkDocLinks({ slugs }) {
  const known = [...slugs];
  return (tree, file) => {
    visit(tree, ['link', 'definition'], (node) => {
      const result = rewriteDocLink(node.url, known);
      if ('error' in result) {
        const where = node.position ? `:${node.position.start.line}` : '';
        throw new Error(`${file?.path ?? '<markdown>'}${where}: ${result.error}`);
      }
      node.url = result.url;
    });
  };
}
