import { defineConfig, passthroughImageService } from 'astro/config';
import { satteri } from '@astrojs/markdown-satteri';
import starlight from '@astrojs/starlight';
import { base } from './documents.mjs';
import markdownDocuments from './markdown-documents.mjs';

const doc = (label, slug) => ({ label, slug: `docs/${slug}` });

export default defineConfig({
  site: 'https://ydah.github.io',
  base,
  outDir: '../tmp/site',
  cacheDir: '../tmp/astro',
  trailingSlash: 'always',
  image: { service: passthroughImageService() },
  vite: { worker: { format: 'es' } },
  markdown: { processor: satteri({ mdastPlugins: [markdownDocuments] }) },
  redirects: {
    '/getting-started': `${base}/docs/getting-started/`,
    '/guides': `${base}/docs/`,
    '/reference': `${base}/docs/`,
    '/concepts': `${base}/docs/`,
    '/examples': `${base}/gallery/`,
    '/project/status': `${base}/docs/status/`
  },
  integrations: [
    starlight({
      title: 'Ibex',
      description: 'A racc-compatible LR parser generator written in Ruby.',
      logo: { light: './src/assets/ibex-lockup.svg', dark: './src/assets/ibex-lockup-dark.svg', replacesTitle: true },
      favicon: '/favicon.svg',
      components: { PageTitle: './src/DocsTitle.astro' },
      customCss: ['@fontsource-variable/public-sans', './src/styles/custom.css'],
      head: [{ tag: 'meta', attrs: { property: 'og:image', content: `https://ydah.github.io${base}/social-preview.svg` } }],
      markdown: { processedDirs: ['../docs'] },
      social: [{ icon: 'github', label: 'GitHub', href: 'https://github.com/ydah/ibex' }],
      sidebar: [
        {
          label: 'Learn',
          items: [
            doc('Getting started', 'getting-started'),
            { label: 'Examples', link: '/gallery/' },
            doc('Migrating from racc', 'racc-migration'),
            doc('Migrating a lexer', 'lexer-migration'),
            doc('Migrating syntax trees', 'cst-migration'),
            doc('Importing Bison grammars', 'bison-import'),
            doc('Editor setup', 'editor-setup')
          ]
        },
        {
          label: 'Concepts',
          items: [
            doc('Architecture', 'architecture'),
            doc('Configuration model', 'configuration-model'),
            doc('IELR(1) construction', 'ielr'),
            doc('Syntax trees', 'cst'),
            doc('Syntax sessions', 'syntax-sessions'),
            doc('Grammar impact', 'impact')
          ]
        },
        {
          label: 'Reference',
          items: [
            doc('Grammar', 'grammar-reference'),
            { label: 'Ruby API', link: '/api/' },
            { label: 'Compatible mode', slug: 'compatibility' },
            { label: 'Extended mode', slug: 'extensions' },
            { label: 'Experimental features', slug: 'experimental' },
            doc('Configuration report', 'configuration-report'),
            doc('Verification report', 'verification-report'),
            doc('Table artifact', 'table-artifact')
          ]
        },
        {
          label: 'Project',
          items: [
            { label: 'Overview', link: '/project/' },
            doc('Status', 'status'),
            doc('Stability', 'stability'),
            doc('Maturity', 'maturity'),
            doc('Development', 'development')
          ]
        },
        {
          label: 'Policies and evidence',
          collapsed: true,
          items: [
            doc('v1.0 readiness', 'release-readiness'),
            doc('Runtime ABI evolution', 'runtime-abi-evolution'),
            doc('Verifier trust boundary', 'verifier-trust-boundary'),
            doc('Comparison policy', 'comparison-policy'),
            doc('Workloads', 'workloads'),
            doc('Error UX evidence', 'error-ux'),
            doc('Error UX review rubric', 'error-ux-review-rubric-v1'),
            doc('Direct IELR decision', 'direct-ielr-decision'),
            doc('Multi-entry decision', 'direct-multi-entry-decision')
          ]
        }
      ]
    })
  ]
});
