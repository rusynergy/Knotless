import { describe, expect, it } from 'vitest';
import './app';

const editor = (globalThis as unknown as {
  knotless: { probeConfig(link: string, fragment: {enabled: boolean}): string; ruleCount(source: string): number; validateRules(source: string): boolean; defaultRules(): string };
}).knotless;

describe('RoutingA editor bridge', () => {
  it('uses the flat VLESS schema for HTTPS tests as well as VPN', () => {
    const link = 'vless://11111111-2222-4333-8444-555555555555@example.com:443?security=tls&type=tcp&flow=xtls-rprx-vision';
    const { outbounds } = JSON.parse(editor.probeConfig(link, { enabled: false }));
    expect(outbounds[0].settings).toEqual({
      address: 'example.com', port: 443, id: '11111111-2222-4333-8444-555555555555',
      encryption: 'none', flow: 'xtls-rprx-vision'
    });
  });

  it('counts compiled rules and ignores comments and defaults', () => {
    const source = '# sample\ndefault: proxy\ndomain(domain:example.com) -> direct\nnetwork(udp) && port(443) -> block\nip(geoip:private) -> direct';
    expect(editor.ruleCount(source)).toBe(3);
    expect(editor.ruleCount('default: direct')).toBe(0);
    expect(editor.ruleCount(editor.defaultRules())).toBe(1);
  });

  it('rejects invalid input both live and at save time', () => {
    const broken = 'port(99999) -> proxy';
    expect(() => editor.ruleCount(broken)).toThrow();
    expect(() => editor.validateRules(broken)).toThrow();
  });
});
