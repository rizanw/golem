// GitHub alerts (`> [!WARNING]` blockquotes) in the docs pages become Starlight
// asides. The plugin emits the `containerDirective` node that
// Starlight's own remark-asides plugin (which runs after user remark plugins)
// renders, so the sources keep plain GitHub syntax.
import { visit } from 'unist-util-visit';

const VARIANTS = { NOTE: 'note', TIP: 'tip', IMPORTANT: 'note', WARNING: 'caution', CAUTION: 'danger' };
export const ALERT_KINDS = Object.keys(VARIANTS);

/**
 * @param {string} kind NOTE | TIP | IMPORTANT | WARNING | CAUTION (any case)
 * @returns {'note' | 'tip' | 'caution' | 'danger' | null}
 */
export function alertToAside(kind) {
  return VARIANTS[kind.toUpperCase()] ?? null;
}

const MARKER = /^\[!([a-z]+)\][ \t]*(?:\n|$)/i;
const label = (kind) => kind.charAt(0) + kind.slice(1).toLowerCase();

/** Remark plugin: turn GitHub alert blockquotes into Starlight aside directives. */
export default function remarkGfmAlerts() {
  return (tree) => {
    visit(tree, 'blockquote', (node, index, parent) => {
      const first = node.children[0];
      const text = first?.type === 'paragraph' ? first.children[0] : undefined;
      if (text?.type !== 'text') return;
      const match = MARKER.exec(text.value);
      const variant = match && alertToAside(match[1]);
      if (!variant || !parent || index === undefined) return;

      text.value = text.value.slice(match[0].length);
      if (text.value === '') first.children.shift();
      const body = first.children.length === 0 ? node.children.slice(1) : node.children;

      parent.children[index] = {
        type: 'containerDirective',
        name: variant,
        attributes: {},
        children: [
          { type: 'paragraph', data: { directiveLabel: true }, children: [{ type: 'text', value: label(match[1].toUpperCase()) }] },
          ...body,
        ],
        position: node.position,
      };
    });
  };
}
