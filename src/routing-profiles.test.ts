import { describe, expect, it } from 'vitest';
import { compileRouting } from './domain';
import { happProfile } from './routing-profiles';

describe('subscription routing', () => {
  it('converts an encoded Happ header into active RoutingA rules', () => {
    const data = {
      Name: 'Тест', GlobalProxy: 'false', DomainStrategy: 'IPIfNonMatch',
      DirectSites: ['domain:example.org'], ProxyIp: ['192.0.2.0/24'],
      BlockSites: ['keyword:ads'],
    };
    const header = 'happ://routing/onadd/' + Buffer.from(JSON.stringify(data)).toString('base64url');
    const profile = happProfile(header, 'sub:1', 'Subscription');
    expect(profile.name).toBe('Тест');
    expect(compileRouting(profile.source)).toEqual({
      defaultTag: 'direct', domainStrategy: 'IPIfNonMatch',
      rules: [
        { type: 'field', outboundTag: 'block', domain: ['keyword:ads'] },
        { type: 'field', outboundTag: 'direct', domain: ['domain:example.org'] },
        { type: 'field', outboundTag: 'proxy', ip: ['192.0.2.0/24'] },
      ],
    });
  });

  it('rejects malformed or unrelated metadata without creating a default profile', () => {
    expect(() => happProfile('{"Name":"Test"}', 'sub:1', 'Subscription')).toThrow();
    expect(() => happProfile('{"DirectIp":["bad value"]}', 'sub:1', 'Subscription')).toThrow();
  });
});
