// The docs collection reads only the top-level Markdown files in the repo's
// docs/ folder, so anything in a subfolder is never published.
import { defineCollection } from 'astro:content';
import { glob } from 'astro/loaders';
import { z } from 'astro/zod';
import { docsSchema } from '@astrojs/starlight/schema';

export const collections = {
  docs: defineCollection({
    loader: glob({ base: '../docs', pattern: '*.md' }),
    schema: docsSchema({ extend: z.object({ group: z.string(), order: z.number() }) }),
  }),
};
