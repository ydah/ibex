import { dirname, normalize, relative } from 'node:path/posix';
import { fileURLToPath } from 'node:url';
import { assets, base, documents } from './documents.mjs';

const repository = fileURLToPath(new URL('../', import.meta.url));

function documentPath(context) {
  const path = context.fileURL && relative(repository, fileURLToPath(context.fileURL));
  return documents.has(path) ? path : undefined;
}

function publicUrl(source, url) {
  const [path, fragment] = url.split('#', 2);
  const target = normalize(`${dirname(source)}/${path}`);
  const suffix = fragment ? `#${fragment}` : '';
  if (documents.has(target)) return `${base}/${documents.get(target)}/${suffix}`;
  if (assets.has(target)) return `${base}/${assets.get(target)}${suffix}`;
  return `https://github.com/ydah/ibex/blob/main/${target}${suffix}`;
}

function rewriteLink(node, context) {
  const source = documentPath(context);
  if (source && !/^(?:[a-z]+:|#|\/)/i.test(node.url)) context.setProperty(node, 'url', publicUrl(source, node.url));
}

export default {
  name: 'ibex-documents',
  heading(node, context) {
    if (node.depth === 1 && documentPath(context)) context.removeNode(node);
  },
  link: rewriteLink,
  definition: rewriteLink
};
