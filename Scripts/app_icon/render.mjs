// 渲染 app_icon.svg → macOS AppIcon.appiconset 各尺寸 PNG。
// 用法：npm i @resvg/resvg-js && node Scripts/app_icon/render.mjs
import { Resvg } from '@resvg/resvg-js';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const svg = readFileSync(join(here, 'app_icon.svg'), 'utf8');
const out = process.argv[2] ??
  join(here, '../../App/LexinemaApp/Assets.xcassets/AppIcon.appiconset');

for (const size of [16, 32, 64, 128, 256, 512, 1024]) {
  const png = new Resvg(svg, { fitTo: { mode: 'width', value: size } }).render().asPng();
  writeFileSync(join(out, `app_icon_${size}.png`), png);
  console.log(`app_icon_${size}.png`);
}
