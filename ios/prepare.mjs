import { build } from 'esbuild';
import { copyFile, mkdir } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';

const file = path => fileURLToPath(new URL(path, import.meta.url));
await mkdir(file('.build/Web'), { recursive: true });
await Promise.all([
  copyFile(file('Web/index.html'), file('.build/Web/index.html')),
  build({ entryPoints: [file('Web/app.ts')], bundle: true, target: 'safari16', outfile: file('.build/Web/app.js') })
]);
