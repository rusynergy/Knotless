import { buildConfig, parseVless, type Rule } from '../../src/domain';

export function makeProfile(link: string, rules: string) {
  const server = parseVless(link);
  const config = buildConfig(server, rules);
  const routing = config.routing as { rules: Rule[] };
  // Keep the system resolver reachable through the VPN even with default: direct.
  routing.rules.unshift({ type: 'field', port: '53', outboundTag: 'knotless-dns' });
  (config.outbounds as unknown[]).push({
    tag: 'knotless-dns',
    protocol: 'dns',
    settings: { rewriteNetwork: 'tcp', rewriteAddress: '9.9.9.9', rewritePort: 53, rules: [{ action: 'direct' }] },
    streamSettings: { sockopt: { dialerProxy: 'proxy' } }
  });
  return { link: link.trim(), rules, host: server.host, configuration: JSON.stringify(config) };
}
