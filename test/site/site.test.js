import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { readdir, readFile, stat } from "node:fs/promises";
import test from "node:test";
import { DefaultRubyVM } from "@ruby/4.0-wasm-wasi/dist/node";
import { parse } from "yaml";

const output = new URL("../../tmp/site/", import.meta.url);

function rubyString(vm, value) {
  const bytes = new TextEncoder().encode(value);
  const hex = Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
  return vm.eval(`["${hex}"].pack("H*").force_encoding("UTF-8")`);
}

async function htmlPages() {
  const entries = await readdir(output, { recursive: true });
  const paths = entries.filter((path) => path.endsWith(".html") && !path.startsWith("api/"));
  return Promise.all(paths.map(async (path) => ({ path, html: await readFile(new URL(path, output), "utf8") })));
}

test("every page is self-hosted and allows only its own scripts", async () => {
  const pages = await htmlPages();
  assert.ok(pages.length > 30);

  for (const { path, html } of pages) {
    const policy = html.match(/<meta http-equiv="Content-Security-Policy" content="([^"]+)">/)?.[1];
    assert.ok(policy, `${path} has no policy`);
    assert.doesNotMatch(policy, /script-src[^;]*'unsafe-inline'/, path);
    assert.doesNotMatch(html, /<(?:script|img)\b[^>]+src=["']https?:/, path);
    assert.doesNotMatch(html, /<link\b[^>]+rel=["'](?:stylesheet|preconnect|preload)["'][^>]+href=["']https?:/, path);
    assert.match(html, /rel="canonical"|noindex|404/, path);
  }
});

test("every manifest document and public URL is published", async () => {
  const manifest = parse(await readFile(new URL("../../docs/index.yml", import.meta.url), "utf8"));
  const urls = [
    "", "getting-started/", "docs/", "guides/", "reference/", "concepts/", "examples/", "gallery/", "playground/",
    "compatibility/", "extensions/", "experimental/", "project/", "project/status/",
    ...manifest.documents.map(({ slug }) => `docs/${slug}/`)
  ];
  const missing = urls.filter((url) => !existsSync(new URL(`${url}index.html`, output)));
  assert.deepEqual(missing, []);
  for (const { href } of manifest.assets) assert.ok(existsSync(new URL(`docs/${href}`, output)), href);
});

test("internal links and fragments resolve", async () => {
  const pages = new Map((await htmlPages()).map(({ path, html }) => [path, html]));
  const broken = [];
  for (const [path, html] of pages) {
    for (const [, href] of html.matchAll(/<a\b[^>]*?\bhref="([^"]+)"/g)) {
      const url = new URL(href.replaceAll("&amp;", "&"), `https://ydah.github.io/ibex/${path.replace(/index\.html$/, "")}`);
      if (url.origin !== "https://ydah.github.io" || url.pathname.startsWith("/ibex/api/")) continue;

      const file = url.pathname.replace(/^\/ibex\//, "").replace(/(^|\/)$/, "$1index.html");
      const id = decodeURIComponent(url.hash.slice(1));
      const target = pages.get(file);
      if (!target && !existsSync(new URL(file, output))) broken.push(`${path}: ${href}`);
      else if (target && id && !target.includes(`id="${id}"`)) broken.push(`${path}: ${href}`);
    }
  }
  assert.deepEqual(broken, []);
});

test("experimental page states what is not shipped", async () => {
  const experimental = await readFile(new URL("experimental/index.html", output), "utf8");
  assert.match(experimental, /incremental CST sessions are shipped as Experimental/);
  assert.match(experimental, /Generalized LR and GLR ambiguity handling are not shipped/);
});

test("playground ships its Ruby and WebAssembly assets", async () => {
  const ruby = await stat(new URL("playground/ibex.rb", output));
  assert.ok(ruby.size > 100_000);

  const assets = await readdir(new URL("_astro/", output));
  const wasm = assets.filter((name) => /^ruby.*\.wasm$/.test(name));
  assert.equal(wasm.length, 1);
  assert.ok((await stat(new URL(`_astro/${encodeURIComponent(wasm[0])}`, output))).size > 1_000_000);
});

test("playground exposes labelled controls and live status", async () => {
  const html = await readFile(new URL("playground/index.html", output), "utf8");

  assert.match(html, /role="status" aria-live="polite"/);
  for (const id of ["grammar-source", "sample", "algorithm"]) {
    assert.match(html, new RegExp(`for="${id}"`));
    assert.match(html, new RegExp(`id="${id}"`));
  }
  for (const name of ["summary", "diagnostics", "conflicts", "automaton"]) {
    assert.match(html, new RegExp(`aria-controls="panel-${name}"`));
    assert.match(html, new RegExp(`aria-labelledby="tab-${name}"`));
  }
});

test("ruby.wasm loads the browser bundle and analyzes a grammar", { timeout: 30_000 }, async () => {
  const wasmUrl = import.meta.resolve("@ruby/4.0-wasm-wasi/dist/ruby+stdlib.wasm");
  const rubyModule = await WebAssembly.compile(await readFile(new URL(wasmUrl)));
  const { vm } = await DefaultRubyVM(rubyModule);
  vm.eval(await readFile(new URL("playground/ibex.rb", output), "utf8"));
  const analyzer = vm.eval("IbexPlayground");
  const source = [
    "class SmokeParser",
    "token NUMBER",
    "rule",
    '  value : NUMBER { result = "#{raise "must not execute"}" }',
    "end",
    ""
  ].join("\n");
  const result = analyzer.call(
    "analyze",
    rubyString(vm, source),
    rubyString(vm, "lalr")
  );
  const document = JSON.parse(result.toString());

  assert.equal(document.ok, true);
  assert.equal(document.algorithm, "lalr1");
  assert.ok(document.summary.states > 0);
});
