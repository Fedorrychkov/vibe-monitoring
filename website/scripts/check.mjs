import { readFileSync, readdirSync, existsSync } from 'node:fs';
import assert from 'node:assert/strict';
import { dmg, tag, release, sha256 } from '../src/release.mjs';

const origin = new URL(process.env.SITE_URL || 'http://127.0.0.1:4321').origin;
const read = (path) => readFileSync('dist/' + path, 'utf8');
const map = read('sitemap.xml');
const files = readdirSync('dist', { recursive: true }).filter((file) => file.endsWith('index.html'));
const titles = new Set();
assert.equal(files.length, [...map.matchAll(/<loc>/g)].length);
assert.ok(read('robots.txt').includes('Sitemap: ' + origin + '/sitemap.xml'));
assert.ok(read('404.html').includes('noindex'));

for (const file of files) {
  const html = read(file);
  const here = origin + '/' + file.slice(0, -10);
  assert.ok(html.includes('rel="canonical" href="' + here + '"'), here);
  assert.ok(!html.includes('noindex') && map.includes('<loc>' + here + '</loc>'), here);
  assert.equal((html.match(/<h1(?:\s|>)/g) || []).length, 1, here);
  const title = html.match(/<title>(.+?)<\/title>/)?.[1];
  assert.ok(title && !titles.has(title), here);
  titles.add(title);
  assert.match(html, /<meta name="description" content="[^"]+"/);
  const schema = JSON.parse(html.match(/<script type="application\/ld\+json">(.+?)<\/script>/s)[1]);
  assert.ok(existsSync('dist' + new URL(schema.image).pathname));
  if (schema['@type'] === 'SoftwareApplication') {
    assert.ok(html.includes(dmg) && html.includes(tag));
    assert.equal(schema.offers.price, '0');
  }
  if (here.endsWith('/releases/'))
    assert.ok(html.includes(dmg) && html.includes(sha256) && html.includes(release));
  if (schema['@type'] === 'TechArticle') assert.ok(schema.datePublished && html.includes('<article'));
  for (const [, value] of html.matchAll(/(?:href|src)="([^"]+)"/g)) {
    const dest = new URL(value, here);
    if (dest.origin !== origin) continue;
    const target = dest.pathname.slice(1) + (dest.pathname.endsWith('/') ? 'index.html' : '');
    assert.ok(existsSync('dist/' + target), 'Link from ' + file + ' to ' + value);
    if (dest.hash) assert.ok(read(target).includes('id="' + dest.hash.slice(1) + '"'), value);
  }
}
console.log(
  'Verified ' +
    files.length +
    ' static pages, metadata, internal links, release references, sitemap and 404.',
);
