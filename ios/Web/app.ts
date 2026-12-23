import { DEFAULT_RULES, buildConfig, compileRouting, parseVless } from '../../src/domain';
import { fragmentMask } from '../../src/fragment-config';
import { happProfile } from '../../src/routing-profiles';
import { iosServer, makeProfile } from './config';

Object.assign(globalThis, {
  knotless: {
    defaultRules: () => DEFAULT_RULES,
    ruleCount: (source: string) => compileRouting(source).rules.length,
    validateRules: (source: string) => { compileRouting(source); return true; },
    validateFragment: (value: Parameters<typeof fragmentMask>[0]) => { if (value.enabled) fragmentMask(value); return true; },
    parseLinks: (text: string) => {
      const links: { link: string; name: string; host: string; port: number; transport: string; security: string; identity: string }[] = [];
      let skipped = 0;
      const seen = new Set<string>();
      for (const link of text.trim().split(/\s+/).filter(Boolean)) {
        try {
          const { name, host, port, transport, security, outbound } = parseVless(link);
          const identity = JSON.stringify(outbound);
          if (seen.has(identity)) continue;
          seen.add(identity);
          links.push({ link, name, host, port, transport, security, identity });
        } catch { skipped++; }
      }
      if (!links.length) throw new Error('Не найдено ни одной поддерживаемой ссылки VLESS.');
      return { links, skipped };
    },
    probeConfig: (link: string, fragment: Parameters<typeof fragmentMask>[0]) =>
      JSON.stringify(buildConfig(iosServer(link), '', true, fragment)),
    happProfile,
    makeProfile
  }
});
