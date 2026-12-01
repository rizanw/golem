// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

export default defineConfig({
  site: 'https://golem.rzndwb.xyz',
  integrations: [
    starlight({
      title: 'Golem',
      // The Markdown pages live in ../docs, outside src/content/docs, so Starlight's asides and
      // heading links must be told where they are.
      markdown: { headingLinks: true, processedDirs: ['../docs'] },
      social: [{ icon: 'github', label: 'GitHub', href: 'https://github.com/rizanw/golem' }],
    }),
  ],
});
