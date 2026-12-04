import { describe, expect, it } from 'vitest';
import { makeProfile } from './config';

const link = 'vless://11111111-2222-4333-8444-555555555555@example.com:8443?type=ws&security=tls';

describe('iOS profile', () => {
  it('uses the shared VLESS parser and preserves RoutingA order and default', () => {
    const profile = makeProfile(link, 'default: direct\ndomain(domain:example.net) -> proxy\nnetwork(udp) && port(443) -> block');
    const { routing, outbounds } = JSON.parse(profile.configuration);
    expect(profile.host).toBe('example.com');
    expect(routing.rules.map((rule: { outboundTag: string }) => rule.outboundTag)).toEqual(['knotless-dns', 'proxy', 'block']);
    expect(outbounds.map((outbound: { tag: string }) => outbound.tag)).toEqual(['direct', 'proxy', 'block', 'knotless-dns']);
    expect(outbounds[1].settings.vnext[0].port).toBe(8443);
    expect(outbounds[3].streamSettings.sockopt.dialerProxy).toBe('proxy');
  });

  it('rejects invalid routing rules before saving the profile', () => {
    expect(() => makeProfile(link, 'application(Safari) -> direct')).toThrow('Строка 1');
  });
});
