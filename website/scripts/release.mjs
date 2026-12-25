import { repo, tag, channel, file, sha256, dmg } from '../src/release.mjs';
import assert from 'node:assert/strict';
const res = await fetch(
  'https://api.github.com/repos/' + repo.split('github.com/')[1] + '/releases?per_page=30',
  { headers: process.env.GITHUB_TOKEN ? { Authorization: `Bearer ${process.env.GITHUB_TOKEN}` } : {} },
);
assert.ok(res.ok, 'GitHub returned ' + res.status);
const latest = (await res.json())
  .filter((r) => r.published_at && !r.draft)
  .sort((a, b) => b.published_at.localeCompare(a.published_at))[0];
assert.equal(latest.tag_name, tag, 'Update src/release.mjs and release copy before publishing');
assert.equal(latest.prerelease, channel === 'Pre-release');
const asset = latest.assets.find((a) => a.name === file);
assert.equal(asset.browser_download_url, dmg);
assert.equal(asset.digest, 'sha256:' + sha256);
console.log(tag, channel, 'verified');
