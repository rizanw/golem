// Each docs page gets an edit link to its Markdown file on GitHub. The link is
// built from the entry id rather than Starlight's `editLink.baseUrl`, which
// would join the base onto the loader's `../docs` file path.
import { defineRouteMiddleware } from '@astrojs/starlight/route-data';

const EDIT_BASE = 'https://github.com/rizanw/golem/edit/main/';

/** The GitHub edit address of the Markdown file behind entry `id`. */
export function editUrlFor(id: string): URL {
  return new URL(`docs/${id}.md`, EDIT_BASE);
}

type TocItem = { children: TocItem[] };

/** Number of entries in a table of contents, nested ones included. */
export function tocSize(items: TocItem[]): number {
  return items.reduce((n, item) => n + 1 + tocSize(item.children), 0);
}

export const onRequest = defineRouteMiddleware((context) => {
  const route = context.locals.starlightRoute;
  // A page with no headings would show a table of contents holding only "Overview"; drop it.
  if (route.toc && tocSize(route.toc.items) <= 1) route.toc = undefined;
  // Pages that opt out (Starlight's own 404 sets `editUrl: false`) keep no link.
  if (route.entry.data.editUrl === false) return;
  route.editUrl = editUrlFor(route.entry.id);
});
