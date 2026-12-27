#!/usr/bin/env bash
set -euo pipefail

: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence output directory}"
/usr/bin/time -p mkdir -p "$CAPTURE_DIR"
/usr/bin/time -p node --input-type=module <<'NODE'
import { createRequire } from 'node:module'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

const runtime = join(process.env.HOME, '.local/share/omgithub-playwright')
const require = createRequire(join(runtime, 'package.json'))
const { chromium } = require('playwright')
const config = JSON.parse(readFileSync(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'))
if (process.platform === 'linux') process.env.DISPLAY ||= ':' + readFileSync(join(runtime, 'display'), 'utf8').trim()

const url = process.env.CAPTURE_URL
const output = process.env.CAPTURE_DIR
let parsedUrl
try {
  parsedUrl = new URL(url)
  if (!['http:', 'https:'].includes(parsedUrl.protocol)) throw new Error('URL must use HTTP or HTTPS')
} catch (error) {
  console.error(`Invalid CAPTURE_URL: ${error.message}`)
  process.exit(1)
}

let browser
let exitCode = 0
const infrastructureError = error => {
  error.exitCode = 75
  return error
}
try {
  try {
    browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 })
  } catch (error) {
    throw infrastructureError(error)
  }

  for (const [name, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
    let page
    try {
      page = await browser.newPage({ viewport: { width, height } })
    } catch (error) {
      throw infrastructureError(error)
    }
    page.setDefaultTimeout(30000)
    const defects = []
    page.on('pageerror', error => defects.push(`JavaScript error: ${error.message}`))
    page.on('response', response => {
      let responseUrl
      try { responseUrl = new URL(response.url()) } catch { return }
      if (responseUrl.origin !== parsedUrl.origin || responseUrl.pathname === '/favicon.ico') return
      if (response.status() >= 400) defects.push(`HTTP ${response.status()} for ${responseUrl.pathname}`)
    })

    let response
    try {
      response = await page.goto(url, { waitUntil: 'load', timeout: 45000 })
    } catch (error) {
      throw infrastructureError(error)
    }
    if (!response?.ok()) {
      const status = response?.status()
      const transient = !response || [408, 429, 500, 502, 503, 504].includes(status)
      const error = new Error(`Preview navigation returned HTTP ${status ?? 'no response'}`)
      if (transient) infrastructureError(error)
      else error.exitCode = 1
      throw error
    }

    try {
      await page.locator('#roster .fighter-card').first().waitFor({ state: 'visible', timeout: 15000 })
      await page.locator('#previewCanvas').waitFor({ state: 'visible' })
      await page.waitForFunction(() => {
        const roster = document.querySelectorAll('#roster .fighter-card').length
        const canvas = document.querySelector('#previewCanvas')
        return roster > 0 && canvas instanceof HTMLCanvasElement && canvas.width > 0 && canvas.height > 0
      }, undefined, { timeout: 15000 })
      await page.waitForTimeout(1000)
    } catch (error) {
      defects.push(`Rendered app did not become ready: ${error.message}`)
    }

    if (defects.length) {
      console.error(`${name} rendering defects: ${defects.join('; ')}`)
      throw Object.assign(new Error('The preview has rendering defects.'), { exitCode: 1 })
    }

    try {
      await page.screenshot({ path: join(output, `final-${name}.png`), timeout: 30000 })
    } catch (error) {
      if (error.name === 'TimeoutError' || !browser.isConnected()) infrastructureError(error)
      else error.exitCode = 1
      throw error
    } finally {
      await page.close().catch(error => console.error(`Page cleanup warning: ${error.message}`))
    }
    console.log(`Saved ${join(output, `final-${name}.png`)}`)
  }
} catch (error) {
  console.error(error)
  exitCode = error.exitCode || 1
} finally {
  if (browser) {
    try { await browser.close() }
    catch (error) {
      console.error(`Browser cleanup failed: ${error.message}`)
      if (!exitCode) exitCode = 75
    }
  }
}
process.exitCode = exitCode
NODE
