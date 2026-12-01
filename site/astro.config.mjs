// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import { unified } from '@astrojs/markdown-remark';
import { fileURLToPath } from 'node:url';
import { readPages, buildSidebar } from './src/lib/sidebar.mjs';
import remarkGfmAlerts from './src/lib/remark-gfm-alerts.mjs';
import remarkDocLinks from './src/lib/remark-doc-links.mjs';

const pages = readPages(fileURLToPath(new URL('../docs', import.meta.url)));

export default defineConfig({
  site: 'https://golem.rzndwb.xyz',
  markdown: {
    // Our plugins run before Starlight's, which turn the alert directives into asides.
    processor: unified({
      remarkPlugins: [remarkGfmAlerts, [remarkDocLinks, { slugs: pages.map((p) => p.slug) }]],
    }),
  },
  integrations: [
    starlight({
      title: 'Golem',
      // The Markdown pages live in ../docs, outside src/content/docs, so Starlight's asides and
      // heading links must be told where they are.
      markdown: { headingLinks: true, processedDirs: ['../docs'] },
      sidebar: buildSidebar(/** @type {any} */ (pages)),
      routeMiddleware: './src/route-data.ts',
      social: [{ icon: 'github', label: 'GitHub', href: 'https://github.com/rizanw/golem' }],
    }),
  ],
});
