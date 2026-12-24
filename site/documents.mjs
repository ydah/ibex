import { readFileSync } from 'node:fs';
import { parse } from 'yaml';

const repository = new URL('../', import.meta.url);
const manifest = parse(readFileSync(new URL('docs/index.yml', repository), 'utf8'));

export const base = '/ibex';
export const documents = new Map(manifest.documents.map(({ slug, path }) => [`docs/${path}`, `docs/${slug}`]));
export const assets = new Map(manifest.assets.map(({ href, path }) => [`docs/${path}`, `docs/${href}`]));
