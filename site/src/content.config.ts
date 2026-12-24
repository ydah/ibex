import { defineCollection } from 'astro:content';
import { glob } from 'astro/loaders';
import { docsSchema } from '@astrojs/starlight/schema';
import { documents } from '../documents.mjs';

const pages = 'site/src/content/docs/';

export const collections = {
  docs: defineCollection({
    loader: glob({
      base: '..',
      pattern: [`${pages}**/*.md`, ...documents.keys()],
      generateId: ({ entry }) => documents.get(entry) ?? entry.replace(pages, '').replace(/\.md$/, '')
    }),
    schema: docsSchema()
  })
};
