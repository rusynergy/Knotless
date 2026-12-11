import { buildConfig, parseVless, type Rule } from '../../src/domain';
import type { FragmentSettings } from '../../src/fragment-config';

export type DNS = { transport: 'tcp' | 'doh'; address: string; dohUrl: string; ipv6: boolean };
export const defaultDNS: DNS = { transport: 'tcp', address: '9.9.9.9', dohUrl: 'https://dns.quad9.net/dns-query', ipv6: false };

export function makeProfile(link: string, rules: string, dns = defaultDNS, fragment?: FragmentSettings) {
  const server = parseVless(link);
  const config = buildConfig(server, rules, false, fragment);
  const routing = config.routing as { rules: Array<Rule & { inboundTag?: string[] }> };
  const dnsRules = dns.ipv6 ? [] : [{ qType: '28,65', action: 'return', rCode: 0 }];
  const outbounds = config.outbounds as unknown[];
  if (dns.transport === 'doh') {
    const url = new URL(dns.dohUrl);
    if (url.protocol !== 'https:' || url.username || url.password || url.hash) {
      throw new Error('Для DNS over HTTPS нужен корректный HTTPS URL.');
    }
    config.dns = { servers: [url.href], tag: 'knotless-dns-upstream', queryStrategy: dns.ipv6 ? 'UseIP' : 'UseIPv4', disableFallback: true };
    routing.rules.unshift({ type: 'field', inboundTag: ['knotless-dns-upstream'], outboundTag: 'proxy' });
    outbounds.push({ tag: 'knotless-dns', protocol: 'dns', settings: { rules: dnsRules } });
  } else {
    const address = dns.address;
    const host = new URL(address.includes(':') ? `http://[${address}]/` : `http://${address}/`).hostname;
    const v4 = host === address && /^\d+(?:\.\d+){3}$/.test(host);
    const v6 = host.startsWith('[') && host.endsWith(']');
    if ((!v4 && !v6) || /^(?:0\.0\.0\.0|127\.|22[4-9]\.|23\d\.|\[(?:::|::1|ff[^\]]*)\])/.test(host)) {
      throw new Error('Для DNS по TCP нужен корректный IP-адрес.');
    }
    outbounds.push({
      tag: 'knotless-dns', protocol: 'dns',
      settings: { rewriteNetwork: 'tcp', rewriteAddress: host.replace(/^\[|\]$/g, ''), rewritePort: 53, rules: [...dnsRules, { action: 'direct' }] },
      streamSettings: { sockopt: { dialerProxy: 'proxy' } }
    });
  }
  routing.rules.unshift({ type: 'field', port: '53', outboundTag: 'knotless-dns' });
  return { link: link.trim(), rules, host: server.host, configuration: JSON.stringify(config) };
}
