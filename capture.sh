#!/usr/bin/env bash
set -euo pipefail

CAPTURE_URL="${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
CAPTURE_DIR="${CAPTURE_DIR:?Set CAPTURE_DIR to an evidence directory outside the source tree}"
PLAYWRIGHT_ROOT="${HOME}/.local/share/omgithub-playwright"

/usr/bin/time -p mkdir -p "$CAPTURE_DIR"
/usr/bin/time -p node - "$CAPTURE_URL" "$CAPTURE_DIR" "$PLAYWRIGHT_ROOT" <<'NODE'
const fs = require('node:fs')
const path = require('node:path')
const { createRequire } = require('node:module')

const [url, output, runtime] = process.argv.slice(2)
if (process.platform === 'linux' && !process.env.DISPLAY) {
  const displayFile = path.join(runtime, 'display')
  if (fs.existsSync(displayFile)) process.env.DISPLAY = ':' + fs.readFileSync(displayFile, 'utf8').trim()
}
const fail = (message, code = 1) => { console.error(message); process.exitCode = code }
const requireFromRuntime = createRequire(path.join(runtime, 'package.json'))
let chromium
try { ({ chromium } = requireFromRuntime('playwright')) }
catch (error) { fail(`Playwright browser dependency is unavailable: ${error.message}`, 75) }

;(async () => {
  if (!chromium) return
  let browser
  try {
    const configPath = path.join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json')
    let launchOptions = { headless: true }
    if (fs.existsSync(configPath)) {
      const config = JSON.parse(fs.readFileSync(configPath, 'utf8'))
      launchOptions = { ...(config.browser?.launchOptions || launchOptions), timeout: 30000 }
    }
    try { browser = await chromium.launch(launchOptions) }
    catch (error) { fail(`Could not launch the capture browser: ${error.message}`, 75); return }

    const allDefects = []
    for (const [name, width, height] of [['desktop', 1280, 800], ['mobile', 390, 844]]) {
      const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 })
      page.setDefaultTimeout(30000)
      const defects = []
      page.on('pageerror', error => defects.push(`Page error: ${error.message}`))
      page.on('response', response => {
        if (response.status() >= 400 && new URL(response.url()).origin === new URL(url).origin) {
          defects.push(`HTTP ${response.status()} for ${response.url()}`)
        }
      })
      let response
      try {
        response = await page.goto(url, { waitUntil: 'load', timeout: 45000 })
      } catch (error) {
        await page.close().catch(() => {})
        fail(`Navigation/browser infrastructure failure for ${url}: ${error.message}`, 75)
        return
      }
      if (!response) {
        await page.close().catch(() => {})
        fail(`No HTTP response while loading ${url}`, 75)
        return
      }
      if (response.status() >= 500 || response.status() === 408 || response.status() === 429) {
        await page.close().catch(() => {})
        fail(`Preview temporarily unavailable (HTTP ${response.status()}): ${url}`, 75)
        return
      }
      if (!response.ok()) defects.push(`Preview returned HTTP ${response.status()}: ${url}`)
      try {
        await page.locator('body').waitFor({ state: 'visible' })
        await page.waitForFunction(() => document.readyState === 'complete' && document.fonts.status === 'loaded', { timeout: 30000 })
        await page.waitForTimeout(1000)
        const rendered = await page.evaluate(() => {
          const body = document.body
          const box = body?.getBoundingClientRect()
          const visibleContent = [...document.querySelectorAll('canvas, img, svg, video, main, [role="main"]')]
            .some(el => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0 })
          return Boolean(body && box && box.width > 0 && box.height > 0 && (body.innerText.trim().length > 0 || visibleContent))
        })
        if (!rendered) throw new Error('The page loaded but contains no visible rendered content.')
        await page.screenshot({ path: path.join(output, `final-${name}.png`), fullPage: false, timeout: 30000 })
      } catch (error) {
        fail(`Rendering defect in ${name} view: ${error.message}`)
        await page.close().catch(() => {})
        return
      }
      await page.close()
      allDefects.push(...defects.map(defect => `${name}: ${defect}`))
      console.log(`Captured ${name} view at ${width}x${height}.`)
    }
    if (allDefects.length) fail(`The preview has rendering/HTTP defects: ${allDefects.join('; ')}`)
  } catch (error) {
    fail(`Capture script defect: ${error.stack || error.message}`)
  } finally {
    if (browser) {
      try { await browser.close() }
      catch (error) { fail(`Could not close the capture browser: ${error.message}`, 75) }
    }
  }
})().catch(error => fail(`Capture script defect: ${error.stack || error.message}`))
NODE
