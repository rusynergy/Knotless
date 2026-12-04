import { build } from 'esbuild';
import { copyFile, mkdir } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';

const file = path => fileURLToPath(new URL(path, import.meta.url));
await mkdir(file('.build/Web'), { recursive: true });
await Promise.all([
  ...['index.html', 'style.css'].map(name => copyFile(file('Web/' + name), file('.build/Web/' + name))),
  build({ entryPoints: [file('Web/app.ts')], bundle: true, target: 'safari16', outfile: file('.build/Web/app.js') })
]);
