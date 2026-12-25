const url = new URL(process.env.SITE_URL || 'http://localhost');
if (
  url.protocol !== 'https:' ||
  url.pathname !== '/' ||
  url.search ||
  url.hash ||
  url.username ||
  url.password
) {
  throw Error('Set SITE_URL to the HTTPS origin of the Firebase site before deploying.');
}
