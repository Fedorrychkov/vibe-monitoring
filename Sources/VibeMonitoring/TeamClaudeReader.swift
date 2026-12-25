import Foundation
import VibeMonitoringCore

struct PoolReading {
    let report: TeamClaudeReport?
    let activity: TeamClaudeActivity?
}

extension TeamClaudeClient {
    // Use the installed client's config, authentication and quota formatter inside Node.
    // Only the account rows, personal totals and shared activity leave that process.
    private static let reader = #"""
    import { realpathSync } from 'node:fs'
    import { pathToFileURL } from 'node:url'
    const lib = new URL('../lib/', pathToFileURL(realpathSync(process.argv[1])))
    const full = process.argv[2] === 'full'
    const modules = await Promise.all(['config', 'status'].map(
      name => import(new URL(name + '.mjs', lib)))).catch(() => process.exit(78))
    const [{loadConfig, configDir, DEFAULT_HOST}, {fetchPool, formatPool}] = modules
    if (![loadConfig, configDir, fetchPool, formatPool, globalThis.fetch].every(f => typeof f === 'function')) process.exit(78)
    try {
      const cfg = loadConfig(configDir())
      const host = cfg.host || DEFAULT_HOST
      const fetchImpl = async (url, options) => {
        const path = new URL(url).pathname
        if (path === '/teamclaude/usage' && !full) return Response.json({})
        if (!['/teamclaude/status', '/teamclaude/usage'].includes(path)) throw Error()
        // Retry only the failed GET, within the 12 s process deadline. A received
        // HTTP response (including 401, 403 or 429) is always final.
        const get = () => fetch(url, {...options, redirect:'error', signal:AbortSignal.timeout(5000)})
        try {
          return await get()
        } catch (error) {
          const transient = error.name === 'TimeoutError' ||
            ['ETIMEDOUT', 'ECONNRESET', 'EAI_AGAIN', 'UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_SOCKET']
              .includes(error.cause?.code)
          if (!transient || (options?.method ?? 'GET').toUpperCase() !== 'GET') throw error
          return get()
        }
      }
      const {status, usage} = await fetchPool({...cfg, host, fetchImpl})
      const accounts = status.accounts
      if (!Array.isArray(accounts) || accounts.length > 500) throw Error()
      const names = new Set(accounts.map(a => a.name))
      const report = full ? 'Pool → local\n' + formatPool({status, usage, caller:cfg.name, host:'local'})
        .split('\n').slice(1).join('\n') : null
      const rotation = accounts.every(a => typeof a.inRotation === 'boolean')
        ? accounts.filter(a => a.inRotation).length : null
      const events = []
      for (const [model, rows] of Object.entries(status.servingNow ?? {})) {
        if (!Array.isArray(rows) || model.length > 128) continue
        for (const row of rows) {
          if (names.has(row?.name) && Number.isFinite(row.at) && events.length < 500)
            events.push({model, name:row.name, at:row.at})
        }
      }
      const activity = status.servingNow != null || rotation != null ? {events, rotation} : null
      process.stdout.write(JSON.stringify({report, activity}))
    } catch { process.exitCode = 1 }
    """#

    func readPool(_ check: TeamClaudePolling.Check) async -> PoolReading? {
        struct Response: Decodable {
            let report: String?
            let activity: TeamClaudeActivity?
        }
        let bin = URL(fileURLWithPath: executable).deletingLastPathComponent()
        let node = [bin.appendingPathComponent("node").path, "/opt/homebrew/bin/node", "/usr/local/bin/node"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
        if let node {
            let result = await CommandRunner.run(node, ["--input-type=module", "--eval", Self.reader,
                                                       executable, check == .full ? "full" : "activity"], timeout: 12)
            if result.status != 78 {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .millisecondsSince1970
                guard result.status == 0, let response = try? decoder.decode(Response.self, from: result.output) else { return nil }
                let report = response.report.flatMap { TeamClaudeReport(output: Data($0.utf8)) }
                guard check == .activity || report != nil else { return nil }
                return PoolReading(report: report, activity: response.activity)
            }
        }
        // Older client without the status module. Do not fall back after a failed network check.
        guard check == .full, let report = await readStatus() else { return nil }
        return PoolReading(report: report, activity: nil)
    }
}
