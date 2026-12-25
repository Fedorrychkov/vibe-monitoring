export type Lang = 'ru' | 'en';
export const langs: Lang[] = ['ru', 'en'];
export const root = (lang: Lang) => (lang === 'ru' ? '/' : '/en/');
export const paths = ['', 'releases/', 'articles/', 'privacy/'];
const files = import.meta.glob('./articles/*/*.md', { eager: true });
export function posts(lang: Lang) {
  return Object.entries(files)
    .filter(([key]) => key.startsWith('./articles/' + lang + '/'))
    .map(([key, mod]: [string, any]) => ({
      slug: 'articles/' + key.split('/').pop()!.slice(0, -3) + '/',
      ...mod.frontmatter,
      Content: mod.Content,
    }))
    .sort((a, b) => b.date.localeCompare(a.date) || Number(!!b.featured) - Number(!!a.featured));
}
export const routes = langs.flatMap((lang) => [
  ...paths.map((slug) => ({ lang, slug, post: null })),
  ...posts(lang).map((post) => ({ lang, slug: post.slug, post })),
]);
export const translated = (lang: Lang, slug: string) =>
  routes.some((r) => r.lang === lang && r.slug === slug);
