import { compileRouting } from './domain';

export type RoutingProfile = { id: string; name: string; source: string };

export function happProfile(header: string, id: string, fallbackName: string): RoutingProfile {
  const encoded = header.trim().replace(/^happ:\/\/routing\/(?:add|onadd)\//i, '');
  const data = JSON.parse(encoded.startsWith('{') ? encoded :
    new TextDecoder('utf-8', { fatal: true }).decode(Uint8Array.from(
      atob(encoded.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0))));
  const groups = [
    ['BlockSites','BlockIp','block'], ['DirectSites','DirectIp','direct'], ['ProxySites','ProxyIp','proxy'],
  ] as const;
  if (!data || typeof data !== 'object' ||
      !('GlobalProxy' in data || groups.some(([sites, ips]) => sites in data || ips in data))) {
    throw new Error('Invalid Happ routing');
  }
  const lines = [`default: ${data.GlobalProxy === false || data.GlobalProxy === 'false' ? 'direct' : 'proxy'}`];
  if (['AsIs', 'IPIfNonMatch', 'IPOnDemand'].includes(data.DomainStrategy)) {
    lines.push(`domainStrategy: ${data.DomainStrategy}`);
  }
  for (const [sites, ips, action] of groups) {
    for (const [field, condition] of [[sites,'domain'], [ips,'ip']] as const) {
      const entries: unknown = data[field] ?? [];
      if (!Array.isArray(entries)) throw new Error('Invalid Happ routing list');
      for (const entry of entries) {
        if (typeof entry !== 'string' || /[\r\n]/.test(entry)) throw new Error('Invalid Happ routing rule');
        const value = entry.trim();
        if (!value) continue;
        const matcher = condition === 'domain'
          ? value.startsWith('keyword:') ? value.replace(/^keyword:/, 'contains:')
            : value.includes(':') ? value : `contains: ${value}`
          : value;
        lines.push(`${condition}(${matcher}) -> ${action}`);
      }
    }
  }
  const source = lines.join('\n') + '\n';
  compileRouting(source);
  return { id, source, name: typeof data.Name === 'string' && data.Name.trim() ? data.Name.trim().slice(0,120) : fallbackName };
}
