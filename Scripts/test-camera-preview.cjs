// Optional desktop preview checks. No browser build or package is bundled in iOS.
const assert = require('node:assert/strict')
const { resolve } = require('node:path')
const { pathToFileURL } = require('node:url')
const { chromium } = require(process.env.PLAYWRIGHT_CORE || 'playwright-core')

async function test(browser, reducedMotion) {
  const page = await browser.newPage({ viewport: { width: 1250, height: 940 }, reducedMotion })
  page.setDefaultTimeout(5000)
  const errors = []
  page.on('pageerror', (e) => errors.push(e.message))
  page.on('request', (req) => {
    if (!req.url().startsWith('file:')) errors.push(req.url())
  })
  const click = (selector) => page.locator(selector).click()
  const phase = () => page.getAttribute('#phone', 'data-phase')
  const assertSize = async (target) => {
    await page.waitForFunction(
      (size) => Math.abs(document.querySelector('#record span').getBoundingClientRect().width - size) < 0.3,
      target,
    )
  }
  await page.goto(pathToFileURL(resolve(__dirname, '../Docs/Preview/index.html')).href)
  assert.equal(await page.evaluate(() => typeof Motion.animate), 'function')
  assert.equal(await page.isDisabled('#motion'), reducedMotion === 'reduce')
  await click('#record')
  await assertSize(30)
  assert.equal(await phase(), 'recording')
  await page.waitForFunction(() => document.querySelector('time').textContent === '00:00:01')
  await click('#left')
  assert.equal(await phase(), 'paused')
  const frozen = await page.textContent('time')
  await page.waitForTimeout(1200)
  assert.equal(await page.textContent('time'), frozen)
  await click('#left')
  assert.equal(await phase(), 'recording')
  await page.waitForFunction((t) => document.querySelector('time').textContent !== t, frozen)
  for (let i = 0; i < 5; i++) {
    await page.keyboard.press('p')
    assert.equal(await phase(), 'paused')
    await page.keyboard.press('p')
    assert.equal(await phase(), 'recording')
  }
  await click('#left')
  await click('#record')
  await assertSize(60)
  assert.equal(await phase(), 'ready')
  assert.equal(await page.textContent('time'), '00:00:00')
  await click('#library')
  assert.match(await page.textContent('#options'), /Take 001/)
  await click('#close')
  await click('#format')
  await click('#options button:last-child')
  assert.equal(await page.textContent('#horizontal .tag span'), '1080p')
  await click('#grid')
  assert.equal(await page.getAttribute('#grid', 'aria-pressed'), 'false')
  await click('#vertical .focus')
  assert.ok(await page.isVisible('#vertical b'))
  await click('#horizontal .crop')
  await click('#options button:last-child')
  assert.equal(await page.textContent('#horizontal .crop span'), '2.00×')
  assert.equal(await page.textContent('#vertical .crop span'), '1.00×')
  await click('#rotate')
  assert.ok(await page.locator('#phone.wide').count())
  await click('#rotate')
  await page.waitForTimeout(400)
  for (const [width, height] of [
    [320, 568],
    [375, 667],
    [402, 874],
    [844, 390],
    [568, 320],
    [1250, 940],
  ]) {
    await page.setViewportSize({ width, height })
    await page.waitForFunction(
      (wide) => document.querySelector('#phone').classList.contains('wide') === wide,
      width > height && height <= 530,
    )
    for (let i = 0; i < 3; i++) {
      if (i) await click('#layout')
      await page.waitForTimeout(300)
      const result = await page.evaluate(() => {
        const box = (s) => document.querySelector(s).getBoundingClientRect()
        const stage = box('#stage')
        const views = ['#vertical', '#horizontal'].map(box)
        const inside = views.every(
          (b) =>
            b.x >= stage.x - 1 &&
            b.y >= stage.y - 1 &&
            b.right <= stage.right + 1 &&
            b.bottom <= stage.bottom + 1,
        )
        const controls = [...document.querySelectorAll('header button, nav button, footer button')]
        const usable = controls.every((element) => {
          const b = element.getBoundingClientRect()
          if (!b.width && !b.height) return true
          return (
            b.left >= 0 &&
            b.right <= innerWidth + 1 &&
            b.bottom <= innerHeight + 1 &&
            element.contains(document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2))
          )
        })
        return {
          inside,
          usable,
          pip: document.querySelectorAll('.view.pip').length,
          ratios: views.map((b) => Math.round((b.width / b.height) * 1000)),
        }
      })
      assert.deepEqual(
        result,
        { inside: true, usable: true, pip: i ? 1 : 0, ratios: [563, 1778] },
        width + ' × ' + height + ' mode ' + i + ' ' + JSON.stringify(result),
      )
    }
    await click('#layout')
  }
  await click('#dual')
  assert.equal(await page.textContent('#format span'), '1080p · 30')
  assert.equal(
    await page.evaluate(
      () =>
        document.images.length === 0 &&
        getComputedStyle(document.querySelector('.mark')).backgroundImage.includes('DailyVlog-Icon.png'),
    ),
    true,
  )
  for (const [button, rear, front] of [
    [null, '16:9', '9:16'],
    ['front', '16:9', '16:9'],
    ['rear', '9:16', '16:9'],
    ['front', '9:16', '9:16'],
  ]) {
    if (button) await click('#' + button)
    for (const [width, height] of [
      [402, 874],
      [844, 390],
    ]) {
      await page.setViewportSize({ width, height })
      await page.waitForFunction(
        (wide) => document.querySelector('#phone').classList.contains('wide') === wide,
        width > height,
      )
      for (let mode = 0; mode < 3; mode++) {
        for (const [name, ratio] of [
          ['Traseira', rear],
          ['Frontal', front],
        ]) {
          const el = page.locator('[data-source="' + name + '"]')
          const box = await el.boundingBox()
          assert.equal(await el.getAttribute('data-ratio'), ratio)
          assert.ok(Math.abs(box.width / box.height - (ratio === '16:9' ? 16 / 9 : 9 / 16)) < 0.002)
        }
        await click('#layout')
      }
    }
    await page.setViewportSize({ width: 402, height: 874 })
    await page.waitForFunction(() => !document.querySelector('#phone').classList.contains('wide'))
    await click('#record')
    for (const id of ['#dual', '#rear', '#front']) assert.equal(await page.isDisabled(id), true)
    await click('#left')
    assert.equal(await phase(), 'paused')
    assert.equal(await page.isDisabled('#rear'), true)
    await click('#record')
  }
  await click('#dual')
  assert.equal(await page.isVisible('#lenses'), true)
  assert.deepEqual(errors, [])
  await page.close()
  console.log(
    reducedMotion +
      ' passed: recording, pauses, timer, crop, format, six sizes, three layouts and four front/back combinations',
  )
}

async function main() {
  const browser = await chromium.launch({ headless: true })
  try {
    await Promise.all(['reduce', 'no-preference'].map((mode) => test(browser, mode)))
  } finally {
    await browser.close()
  }
}
main().catch((error) => {
  console.error(error)
  process.exitCode = 1
})
