"""Run the bundled Node reader against a temporary client without any network or user config."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


@unittest.skipUnless(shutil.which("node"), "TeamClaude requires Node")
class ReaderTests(unittest.TestCase):
    def test_only_transient_get_is_retried_once(self):
        src = Path(__file__).resolve().parents[2] / "Sources/VibeMonitoring/TeamClaudeReader.swift"
        reader = src.read_text().split('reader = #"""', 1)[1].split('"""#', 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "bin").mkdir()
            (root / "lib").mkdir()
            cli = root / "bin/tcclaude"
            cli.touch()
            (root / "lib/config.mjs").write_text("""
                export const configDir = () => '.', loadConfig = () => ({host: 'demo.invalid'})
            """)
            (root / "lib/status.mjs").write_text("""
                export const formatPool = () => 'header'
                export async function fetchPool({host, fetchImpl}) {
                  const mode = process.argv[3]
                  let tries = 0
                  globalThis.fetch = async (url, opts) => {
                    if (opts.redirect !== 'error') throw Error()
                    if (url.endsWith('usage')) { process.stderr.write('U'); return Response.json({}) }
                    process.stderr.write('S')
                    if (Number(mode)) return new Response(null, {status: Number(mode)})
                    if (++tries === 1 || mode === 'persistent') {
                      if (mode === 'timeout') throw new DOMException('timeout', 'TimeoutError')
                      throw Error('failed', {cause: {code: mode === 'tls' ? 'CERT_HAS_EXPIRED' : 'ECONNRESET'}})
                    }
                    return Response.json({accounts: []})
                  }
                  await fetchImpl('https://' + host + '/teamclaude/usage')
                  const res = await fetchImpl('https://' + host + '/teamclaude/status',
                                              {method: mode === 'post' ? 'POST' : 'GET'})
                  if (!res.ok) throw Error()
                  return {status: await res.json(), usage: {}}
                }
            """)
            for mode, calls, code in [('timeout', 'USS', 0), ('reset', 'USS', 0), ('persistent', 'USS', 1),
                                       ('post', 'US', 1), ('tls', 'US', 1), ('401', 'US', 1),
                                       ('403', 'US', 1), ('429', 'US', 1), ('500', 'US', 1)]:
                with self.subTest(mode=mode):
                    result = subprocess.run(['node', '--input-type=module', '--eval', reader, cli, 'full', mode],
                                            capture_output=True, text=True, timeout=5)
                    self.assertEqual((result.stderr, result.returncode), (calls, code))
