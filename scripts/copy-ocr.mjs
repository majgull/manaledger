// Copies the OCR engine and English language data into public/tesseract
// so the app never depends on a third-party CDN at runtime.
import { cpSync, mkdirSync, readdirSync, rmSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { createRequire } from 'node:module'

const require = createRequire(import.meta.url)
const out = 'public/tesseract'
rmSync(join(out, 'core'), { recursive: true, force: true }) // no files left from an earlier copy
mkdirSync(join(out, 'core'), { recursive: true })
mkdirSync(join(out, 'lang'), { recursive: true })

const tjs = dirname(require.resolve('tesseract.js/package.json'))
cpSync(join(tjs, 'dist/worker.min.js'), join(out, 'worker.min.js'))

const core = dirname(require.resolve('tesseract.js-core/package.json'))
for (const f of readdirSync(core)) {
  // Only the variants with the engine built in (*.wasm.js): with corePath set to a folder, the worker
  // loads tesseract-core[-simd|-relaxedsimd]-lstm.wasm.js (tesseract.js src/worker-script/browser/getCore.js);
  // the separate .wasm and .js files would only add ~9 MB to every deployment and every offline install.
  if (/^tesseract-core.*lstm\.wasm\.js$/.test(f)) cpSync(join(core, f), join(out, 'core', f))
}

// German model: reads umlauts and ß, and handles English titles just as well.
for (const code of ['deu', 'eng']) {
  const lang = dirname(require.resolve(`@tesseract.js-data/${code}/package.json`))
  cpSync(join(lang, '4.0.0_best_int', `${code}.traineddata.gz`), join(out, 'lang', `${code}.traineddata.gz`))
}
console.log('OCR files copied to', out)
