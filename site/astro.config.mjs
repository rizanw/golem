// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import { unified } from '@astrojs/markdown-remark';
import { fileURLToPath } from 'node:url';
import { readPages, buildSidebar } from './src/lib/sidebar.mjs';
import remarkGfmAlerts from './src/lib/remark-gfm-alerts.mjs';
import remarkDocLinks from './src/lib/remark-doc-links.mjs';
import { golemDark, golemLight } from './src/lib/code-themes.mjs';

const pages = readPages(fileURLToPath(new URL('../docs', import.meta.url)));

export default defineConfig({
  site: 'https://golem.rzndwb.xyz',
  // Renamed pages keep their old address working.
  redirects: { '/usage/': '/cli/' },
  markdown: {
    // Our plugins run before Starlight's, which turn the alert directives into asides.
    processor: unified({
      remarkPlugins: [remarkGfmAlerts, [remarkDocLinks, { slugs: pages.map((p) => p.slug) }]],
    }),
  },
  integrations: [
    starlight({
      title: 'Golem',
      // One logo file per colour scheme, since Starlight renders the logo as an image.
      // Empty alt: the visible "Golem" title in the same link is its text alternative.
      logo: { dark: './src/assets/golem-mark-dark.svg', light: './src/assets/golem-mark-light.svg', alt: '' },
      favicon: '/favicon.svg',
      // iOS home screen icon. public/favicon.ico is not linked: browsers that cannot take
      // the SVG tab icon ask for /favicon.ico by themselves, and the SVG stays the first icon.
      // The share card for every page; Starlight already sets title, description and
      // twitter:card=summary_large_image, but no image of its own.
      head: [
        { tag: 'link', attrs: { rel: 'apple-touch-icon', href: '/apple-touch-icon.png' } },
        { tag: 'meta', attrs: { property: 'og:image', content: 'https://golem.rzndwb.xyz/og.png' } },
        { tag: 'meta', attrs: { property: 'og:image:width', content: '1280' } },
        { tag: 'meta', attrs: { property: 'og:image:height', content: '640' } },
        { tag: 'meta', attrs: { property: 'og:image:alt', content: 'Golem: a tireless worker for your Mac.' } },
        { tag: 'meta', attrs: { name: 'twitter:image', content: 'https://golem.rzndwb.xyz/og.png' } },
      ],
      // The Markdown pages live in ../docs, outside src/content/docs, so Starlight's asides and
      // heading links must be told where they are.
      markdown: { headingLinks: true, processedDirs: ['../docs'] },
      sidebar: buildSidebar(/** @type {any} */ (pages)),
      expressiveCode: {
        themes: [golemDark, golemLight],
        useStarlightUiThemeColors: true,
        styleOverrides: {
          borderRadius: '10px',
          // No accent hue: the "Copied!" confirmation is ink on ground, not green.
          frames: {
            terminalTitlebarDotsOpacity: '0',
            tooltipSuccessBackground: 'var(--sl-color-text)',
            tooltipSuccessForeground: 'var(--sl-color-black)',
          },
        },
      },
      customCss: ['./src/styles/golem.css'],
      routeMiddleware: './src/route-data.ts',
      social: [{ icon: 'github', label: 'GitHub', href: 'https://github.com/rizanw/golem' }],
      // A "Docs" link sits before the GitHub icon in the header.
      components: { SocialIcons: './src/components/SocialIcons.astro' },
    }),
  ],
});
