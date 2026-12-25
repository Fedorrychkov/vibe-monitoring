import type { APIContext } from 'astro';
import { routes, root } from '../content';
export function GET({ site }: APIContext) {
  const links = routes.map(
    ({ lang, slug, post }) =>
      '<url><loc>' +
      new URL(root(lang) + slug, site).href +
      '</loc>' +
      (post ? '<lastmod>' + post.date + '</lastmod>' : '') +
      '</url>',
  );
  return new Response(
    '<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">' +
      links.join('') +
      '</urlset>',
    { headers: { 'Content-Type': 'application/xml' } },
  );
}
