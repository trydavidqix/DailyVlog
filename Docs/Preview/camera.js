'use strict'
const $ = (s) => document.querySelector(s)
const $$ = (s) => [...document.querySelectorAll(s)]
const camera = $('#phone')
const icons = {
  sliders:
    'M3 7h3m5 0h10M3 17h10m5 0h3 M11 7a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0M18 17a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0',
  folder: 'M3 5q0-1 1-1h5l2 2h9q1 0 1 1v12q0 1-1 1H4q-1 0-1-1ZM3 9h18',
  down: 'M6 9l6 6 6-6',
  close: 'M6 6l12 12M6 18 18 6',
  grid: 'M2 8h20M2 16h20M8 2v20M16 2v20',
  split: 'M3 4h18v16H3ZM3 12h18',
  crop: 'M3 8V3h5m8 0h5v5M3 16v5h5m8 0h5v-5M16 12a4 4 0 1 0-8 0 4 4 0 1 0 8 0',
  more: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M7 12h.2M12 12h.2M17 12h.2',
  camera: 'M2 8a1 1 0 0 1 1-1h4l2-3h6l2 3h4q1 0 1 1v11H2ZM8 12q4-6 8 0l-2.5-.2M16 14q-4 6-8 0l2 .4',
  rotate: 'M4 8V3m0 5h5M4 8a9 9 0 1 1 0 8M9 10h6v6H9Z',
  motion: 'M2 7h6M2 12h4M2 17h6M22 12a6 6 0 1 0-12 0 6 6 0 1 0 12 0',
  sun: 'M17 12a5 5 0 1 0-10 0 5 5 0 1 0 10 0M12 1v2m0 18v2M1 12h2m18 0h2M4 4l2 2m12 12 2 2M4 20l2-2M18 6l2-2',
  mic: 'M9 5a3 3 0 0 1 6 0v7a3 3 0 0 1-6 0ZM5 11v1a7 7 0 0 0 14 0v-1M12 19v3M9 22h6',
  hand: 'M6 12V6q1-3 3 0v5-8q1-2 3 0v8-9q2-2 3 0v9-6q1-2 3 0v11q0 6-6 6t-9-9q0-2 3 1Z',
  drive: 'M2 13h20v7H2ZM2 13l4-9h12l4 9M6 16.5h.3M10 16.5h.3',
  temp: 'M9 14V5a3 3 0 1 1 6 0v9a5 5 0 1 1-6 0M12 11v7',
  video: 'M2 6h13v12H2ZM18 10l4-3v10l-4-3Z',
  photo: 'M2 8h5l2-3h6l2 3h5v11H2ZM16 13a4 4 0 1 0-8 0 4 4 0 1 0 8 0',
  pause: 'M6 4h3v16H6ZM15 4h3v16h-3Z',
  play: 'M6 3l14 9-14 9Z',
  zebra: 'M22 12a10 10 0 1 0-20 0 10 10 0 1 0 20 0M12 2v20M16 5v14M19 7v10',
}
function icon(node, key) {
  const fill = ['pause', 'play', 'video', 'hand'].includes(key) ? 'currentColor' : 'none'
  node.innerHTML =
    '<svg viewBox="0 0 24 24" fill="' +
    fill +
    '" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="' +
    icons[key] +
    '"/></svg>'
}
$$('[data-icon]').forEach((n) => icon(n, n.dataset.icon))
for (let i = 0; i < 12; i++) $('#bars').appendChild(document.createElement('span'))
for (const h of [
  15, 30, 22, 37, 44, 55, 77, 99, 70, 44, 50, 44, 25, 30, 24, 17, 22, 47, 51, 65, 41, 20, 12,
]) {
  $('#histogram').appendChild(document.createElement('span')).style.height = h + '%'
}
const reduced = matchMedia('(prefers-reduced-motion: reduce)')
let animated = !reduced.matches
const toggle = (el, on) => el.setAttribute('aria-pressed', String(on))
function motionSetting(on) {
  animated = on && !reduced.matches
  toggle($('#motion'), animated)
  $('#motion').disabled = reduced.matches
  $('#motion span').textContent = animated ? 'Movimento' : 'Sem animação'
}
motionSetting(animated)
$('#motion').onclick = () => motionSetting(!animated)
reduced.onchange = () => motionSetting(!reduced.matches)
function pop(el) {
  if (animated)
    Motion.animate(el, { opacity: [0.6, 1], scale: [0.93, 1] }, { duration: 0.24, ease: 'easeOut' })
}
const background = coast()
let zoom = 1,
  brightness = 1,
  selfie = false
for (const canvas of $$('canvas')) {
  canvas.width = background.width
  canvas.height = background.height
  canvas.getContext('2d').drawImage(background, 0, 0)
  canvas.dataset.crop = 1
}
const portrait = portraitScene()
let dual = new URLSearchParams(location.search).get('dual') === '1'
let rearRatio = '16:9',
  frontRatio = '9:16'
function updateScene() {
  for (const canvas of $$('canvas')) {
    const k = (dual ? 1 : zoom) * Number(canvas.dataset.crop)
    canvas.style.transition = animated ? 'transform .28s ease,filter .2s ease' : 'none'
    canvas.style.transform =
      'scale(' + (canvas.closest('.view').dataset.source === 'Frontal' ? -k : k) + ',' + k + ')'
    canvas.style.filter = 'brightness(' + brightness + ')'
    window.previewApp?.effects(canvas)
  }
}
function selectZoom(btn) {
  const lens = Number.parseFloat(btn.textContent)
  // 0.5x shows all of the illustration. Longer lenses crop around the same point.
  zoom = { 0.5: 1, 1: 1.07, 2: 1.55, 5: 2.55 }[lens]
  $$('#lenses button').forEach((b) => toggle(b, b === btn))
  pop(btn)
  updateScene()
}
$$('#lenses button').forEach((btn) => (btn.onclick = () => selectZoom(btn)))
selectZoom($('#lenses button[aria-pressed=true]'))
for (const view of $$('.view')) {
  const hit = view.querySelector('.focus'),
    reticle = hit.querySelector('b')
  let timer
  hit.onclick = (e) => {
    const rect = hit.getBoundingClientRect()
    reticle.style.left = (e.detail ? e.clientX - rect.left : rect.width * 0.5) + 'px'
    reticle.style.top = (e.detail ? e.clientY - rect.top : rect.height * 0.5) + 'px'
    reticle.style.display = 'block'
    clearTimeout(timer)
    if (animated) Motion.animate(reticle, { scale: [1.4, 1], opacity: [0.5, 1] }, { duration: 0.2 })
    timer = setTimeout(() => (reticle.style.display = 'none'), 1300)
  }
  view.querySelector('.crop').onclick = () =>
    menu(
      'Recorte individual',
      [1, 1.25, 1.5, 2].map((n) => [
        n.toFixed(2) + '×',
        () => {
          view.querySelector('canvas').dataset.crop = n
          view.querySelector('.crop span').textContent = n.toFixed(2) + '×'
          updateScene()
        },
      ]),
    )
}
let layout = 0,
  rotated = false
function arrange() {
  const wide = rotated || matchMedia('(orientation: landscape) and (max-height: 530px)').matches
  camera.classList.toggle('wide', wide)
  camera.classList.toggle('inset', layout !== 0)
  const horizontalMain = wide !== (layout === 2)
  $('#horizontal').classList.toggle('pip', layout !== 0 && !horizontalMain)
  $('#vertical').classList.toggle('pip', layout !== 0 && horizontalMain)
  toggle($('#layout'), layout !== 0)
}
arrange()
window.onresize = arrange
$('#rotate').onclick = () => {
  rotated = !rotated
  arrange()
  pop(camera)
}
$('#layout').onclick = () => {
  layout = (layout + 1) % 3
  arrange()
  pop($('#stage'))
}
$('#grid').onclick = () => toggle($('#grid'), !camera.classList.toggle('no-grid'))
let phase = 'ready',
  photo = false,
  total = 0,
  start = 0,
  lt = true,
  flash = false,
  ev = 0
function sources() {
  const both = dual && !photo
  const equal = both && rearRatio === frontRatio
  camera.classList.toggle('dual', both)
  camera.classList.toggle('equal', equal)
  camera.classList.toggle('hh', equal && rearRatio === '16:9')
  camera.classList.toggle('vv', equal && rearRatio === '9:16')
  camera.style.setProperty('--ratio', rearRatio === '16:9' ? 16 / 9 : 9 / 16)
  $('#dual').disabled = $('#front').disabled = $('#rear').disabled = phase !== 'ready'
  toggle($('#dual'), both)
  $('#orientations').hidden = !both
  $('#lenses').hidden = both
  $('#front b').textContent = frontRatio
  $('#rear b').textContent = rearRatio
  $('#format span').textContent = photo
    ? 'Foto dupla'
    : both
      ? '1080p · 30'
      : lt
        ? 'ProRes LT · 30'
        : 'Normal · 30'
  for (const view of $$('.view')) {
    const top = view.id === 'vertical'
    const front = both ? (equal ? top : top === (frontRatio === '9:16')) : selfie
    const ratio = both ? (front ? frontRatio : rearRatio) : top ? '9:16' : '16:9'
    const source = front ? (both ? window.previewApp?.secondary() || 'Frontal' : 'Frontal') : 'Traseira'
    const canvas = view.querySelector('canvas')
    if (view.dataset.source !== source) {
      canvas.getContext('2d').drawImage(source === 'Frontal' ? portrait : background, 0, 0)
      canvas.dataset.crop = 1
      view.querySelector('.crop span').textContent = '1.00×'
    }
    view.dataset.source = source
    view.dataset.ratio = ratio
    const tag = view.querySelector('.tag')
    tag.firstChild.textContent = (both ? source + ' · ' : '') + ratio + ' '
    tag.querySelector('span').textContent = both || top || !lt ? '1080p' : '4K'
    view.querySelector('.focus').setAttribute('aria-label', 'Focar · ' + source + ' ' + ratio)
    view.querySelector('.crop').setAttribute('aria-label', 'Recortar · ' + source + ' ' + ratio)
  }
  updateScene()
}
function toggleDual() {
  if (phase !== 'ready') return
  dual = !dual
  photo = false
  selfie = false
  layout = 0
  arrange()
  render()
  pop($('#stage'))
}
$('#dual').onclick = toggleDual
for (const key of ['front', 'rear']) {
  $('#' + key).onclick = () => {
    if (phase !== 'ready') return
    const next = (ratio) => (ratio === '9:16' ? '16:9' : '9:16')
    if (key === 'front') frontRatio = next(frontRatio)
    else rearRatio = next(rearRatio)
    sources()
    window.previewApp?.sync()
    pop($('#stage'))
  }
}
const takes = []
const elapsed = () => total + (phase === 'recording' ? performance.now() - start : 0)
function clock(ms) {
  return [3600, 60, 1]
    .map((n) => String(Math.floor(ms / 1000 / n) % (n === 3600 ? 100 : 60)).padStart(2, '0'))
    .join(':')
}
function tick() {
  const stamp = clock(elapsed() / (window.previewApp?.speed() || 1))
  if ($('time').textContent !== stamp) $('time').textContent = stamp
}
function action(id, key, label, active) {
  const btn = $(id)
  icon(btn.querySelector('i'), key)
  btn.querySelector('span').textContent = label
  if (typeof active === 'boolean') toggle(btn, active)
  else btn.removeAttribute('aria-pressed')
}
function render() {
  const ready = phase === 'ready',
    paused = phase === 'paused'
  camera.dataset.phase = phase
  camera.classList.toggle('photo', photo)
  $('#phase').textContent = { ready: 'Pronto', recording: 'A gravar', paused: 'Em pausa' }[phase]
  $('#title').disabled = $('#library').disabled = $('#format').disabled = $('#flip').disabled = !ready
  sources()
  $('#take').textContent = String(takes.length + 1).padStart(3, '0')
  $('#record').setAttribute(
    'aria-label',
    ready ? (photo ? 'Tirar duas fotos' : 'Gravar dois vídeos') : 'Parar gravação',
  )
  const core = $('#record span')
  const target = { width: ready ? 60 : 30, height: ready ? 60 : 30, borderRadius: ready ? 30 : 8 }
  if (animated) Motion.animate(core, target, { type: 'spring', stiffness: 390, damping: 31 })
  else for (const [k, v] of Object.entries(target)) core.style[k] = v + 'px'
  if (ready) {
    action('#left', 'video', 'Vídeo', !photo)
    action('#right', 'photo', 'Foto', photo)
  } else {
    action('#left', paused ? 'play' : 'pause', paused ? 'Retomar' : 'Pausar', paused)
    action('#right', 'zebra', 'Zebra', camera.classList.contains('zebra'))
  }
  tick()
  pop($('#phase'))
  pop($('#left'))
  window.previewApp?.sync()
}
$('#record').onclick = () => {
  if (phase === 'ready' && !photo) {
    start = performance.now()
    phase = 'recording'
  } else {
    window.previewApp?.saveTake()
    takes.unshift(
      photo
        ? 'Foto dupla'
        : clock(elapsed()) +
            ' · ' +
            (dual ? 'Traseira ' + rearRatio + ' + Frontal ' + frontRatio : lt ? '4K + 1080p' : '2 × 1080p'),
    )
    total = 0
    phase = 'ready'
    camera.classList.remove('zebra')
    if (photo) pop($('#stage'))
  }
  render()
}
$('#left').onclick = () => {
  if (phase === 'recording') {
    total = elapsed()
    window.previewApp?.paused()
    phase = 'paused'
  } else if (phase === 'paused') {
    start = performance.now()
    phase = 'recording'
  } else photo = false
  render()
}
$('#right').onclick = () => {
  if (phase === 'ready') photo = true
  else camera.classList.toggle('zebra')
  render()
}
setInterval(tick, 100)
function menu(title, items) {
  const dialog = $('dialog')
  $('h2').textContent = title
  $('#options').replaceChildren()
  for (const [label, fn] of items) {
    const row = document.createElement(fn ? 'button' : 'p')
    row.textContent = label
    if (fn)
      row.onclick = () => {
        dialog.close()
        fn()
      }
    $('#options').append(row)
  }
  dialog.showModal()
  pop(dialog)
}
$('#close').onclick = () => $('dialog').close()
$('dialog').onclick = (e) => {
  if (e.target !== $('dialog')) return
  const rect = e.target.getBoundingClientRect()
  if (e.clientX < rect.left || e.clientX > rect.right || e.clientY < rect.top || e.clientY > rect.bottom)
    e.target.close()
}
$('#library').onclick = () =>
  menu(
    'Takes simulados',
    takes.length
      ? takes.map((v, i) => ['Take ' + String(takes.length - i).padStart(3, '0') + ' · ' + v])
      : [['Grave um take para ver a duração aqui.']],
  )
$('#format').onclick = $('#title').onclick = () =>
  dual && !photo
    ? menu('Frente + atrás', [
        ['Dois vídeos em 1080p30. Altere os formatos pelos botões Traseira e Frontal.'],
        ['Voltar a uma câmera', toggleDual],
      ])
    : menu('Saídas simuladas', [
        [
          'ProRes LT · 30 fps · H 4K + V 1080p',
          () => {
            lt = true
            render()
          },
        ],
        [
          'Normal · 30 fps · H e V 1080p',
          () => {
            lt = false
            render()
          },
        ],
      ])
function exposure() {
  brightness = 2 ** ev * (flash ? 1.2 : 1)
  $('#ev').textContent = (ev >= 0 ? '+' : '') + ev.toFixed(1) + ' EV'
  $('#scene').textContent = brightness > 1.3 ? 'Luz forte' : brightness < 0.8 ? 'Pouca luz' : 'Luz média'
  updateScene()
}
$('#settings').onclick = () =>
  menu(
    'Exposição',
    [-1, -0.5, 0, 0.5, 1].map((n) => [
      (n >= 0 ? '+' : '') + n.toFixed(1) + ' EV',
      () => {
        ev = n
        exposure()
      },
    ]),
  )
$('#more').onclick = () =>
  menu('Opções da prévia', [
    [
      flash ? 'Desligar lanterna' : 'Simular lanterna',
      () => {
        flash = !flash
        toggle($('#more'), flash)
        exposure()
      },
    ],
    [
      'Restaurar enquadramentos',
      () => {
        $$('.crop span').forEach((n) => (n.textContent = '1.00×'))
        $$('canvas').forEach((c) => (c.dataset.crop = 1))
        selectZoom($$('#lenses button')[1])
      },
    ],
  ])
$('#flip').onclick = () =>
  menu('Câmera simulada', [
    [dual ? 'Desligar frente + atrás' : 'Frente + atrás · 1080p30', toggleDual],
    [
      'Traseira',
      () => {
        dual = false
        selfie = false
        render()
      },
    ],
    [
      'Frontal · espelhar',
      () => {
        dual = false
        selfie = true
        render()
      },
    ],
  ])
window.onkeydown = (e) => {
  if (window.previewApp?.shortcut(e) || $('dialog').open || e.repeat || e.ctrlKey || e.altKey || e.metaKey)
    return
  if (e.code === 'Space' && document.activeElement?.matches('button:focus-visible')) return
  if (e.code === 'KeyR' && innerWidth < 560) return
  const target = {
    Space: '#record',
    KeyP: phase === 'ready' ? null : '#left',
    KeyV: '#layout',
    KeyR: '#rotate',
  }[e.code]
  if (target) {
    e.preventDefault()
    $(target).click()
  }
}
render()
