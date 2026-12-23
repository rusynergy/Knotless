import { describe, expect, it } from 'vitest';
import './app';

const editor = (globalThis as unknown as {
  knotless: { ruleCount(source: string): number; validateRules(source: string): boolean; defaultRules(): string };
}).knotless;

describe('RoutingA editor bridge', () => {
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
