import { describe, expect, it } from 'vitest';
import { defaultDNS, makeProfile } from './config';

const link = 'vless://11111111-2222-4333-8444-555555555555@example.com:8443?type=ws&security=tls';

describe('iOS profile', () => {
  it('uses the shared VLESS parser and preserves RoutingA order and default', () => {
    const profile = makeProfile(link, 'default: direct\ndomain(domain:example.net) -> proxy\nnetwork(udp) && port(443) -> block');
    const { routing, outbounds } = JSON.parse(profile.configuration);
    expect(profile.host).toBe('example.com');
    expect(routing.rules.map((rule: { outboundTag: string }) => rule.outboundTag)).toEqual(['knotless-dns', 'proxy', 'block']);
    expect(outbounds.map((outbound: { tag: string }) => outbound.tag)).toEqual(['direct', 'proxy', 'block', 'knotless-dns']);
    expect(outbounds[1].settings).toEqual({
      address: 'example.com', port: 8443, id: '11111111-2222-4333-8444-555555555555', encryption: 'none'
    });
    expect(outbounds[3].streamSettings.sockopt.dialerProxy).toBe('proxy');
  });

  it('rejects invalid routing rules before saving the profile', () => {
    expect(() => makeProfile(link, 'application(Safari) -> direct')).toThrow('Строка 1');
  });

  it('routes DoH upstream through the server and applies fragmentation only to the proxy', () => {
    const profile = makeProfile(link, 'default: direct', { ...defaultDNS, transport: 'doh' },
      { enabled: true, packets: 'tlshello', length: '100-200', delay: '1-3' });
    const { routing, outbounds, dns } = JSON.parse(profile.configuration);
    expect(dns).toMatchObject({ servers: [defaultDNS.dohUrl], queryStrategy: 'UseIPv4', disableFallback: true });
    expect(routing.rules[1]).toMatchObject({ inboundTag: ['knotless-dns-upstream'], outboundTag: 'proxy' });
    expect(outbounds.find((outbound: { tag: string }) => outbound.tag === 'proxy').streamSettings.finalmask).toBeDefined();
    expect(outbounds.find((outbound: { tag: string }) => outbound.tag === 'direct').streamSettings).toBeUndefined();
  });

  it('rejects plaintext DoH endpoints and hostname placeholders for TCP DNS', () => {
    expect(() => makeProfile(link, 'default: proxy', { ...defaultDNS, transport: 'doh', dohUrl: 'http://example.net' })).toThrow();
    expect(() => makeProfile(link, 'default: proxy', { ...defaultDNS, address: 'example.net' })).toThrow();
  });
});
