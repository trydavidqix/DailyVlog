// Offline product walkthrough. No camera, microphone, disk, or Photos APIs.
;(function () {
  const nav = {
    camera: ['camera', 'Câmera'],
    routes: ['split', 'Câmeras e formatos'],
    outputs: ['video', 'Qualidade e FPS'],
    lens: ['sliders', 'Controles manuais'],
    sound: ['mic', 'Áudio e voz'],
    tools: ['crop', 'Visores e captura'],
    library: ['folder', 'Biblioteca'],
    projects: ['drive', 'Projetos e sessões'],
    status: ['temp', 'Diagnóstico'],
  }
  const titles = {
    ...Object.fromEntries(Object.entries(nav).map(([id, v]) => [id, v[1]])),
    settings: 'Ajustes',
    review: 'Rever take',
    share: 'Exportar',
    help: 'Atalhos e ajuda',
    about: 'Sobre o Daily Vlog',
    credits: 'Licenças',
    edit: 'Nome',
    delete: 'Remover',
    reset: 'Redefinir ajustes',
    crop: 'Recorte individual',
  }
  const disabled = (b) => (b ? ' disabled' : '')
  const escape = (s) =>
    String(s)
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
  const btn = (a, t, cl = 'secondary', off = false) =>
    '<button data-act="' + a + '" class="' + cl + '"' + disabled(off) + '>' + t + '</button>'
  const row = (...values) => '<div class="row">' + values.join('') + '</div>'
  const block = (...values) => '<div class="block">' + values.join('') + '</div>'
  const hint = (t, cl = '') => '<p class="' + cl + '">' + t + '</p>'
  const head = (t) => '<h3>' + t + '</h3>'
  const read = (k, v) => '<div class="reading"><span>' + k + '</span><strong>' + v + '</strong></div>'
  const summary = (k, v) => '<div class="summary"><b>' + k + '</b><small>' + v + '</small></div>'
  const segments = (key, list, selected, off = false) =>
    '<div class="segments">' +
    list
      .map(
        ([id, text]) =>
          '<button data-act="' +
          key +
          ':' +
          id +
          '" aria-pressed="' +
          (String(selected) === String(id)) +
          '"' +
          disabled(off) +
          '>' +
          text +
          '</button>',
      )
      .join('') +
    '</div>'
  const check = (id, t, on, off = false) =>
    '<label>' +
    t +
    '<input type="checkbox" data-field="' +
    id +
    '" ' +
    (on ? 'checked' : '') +
    disabled(off) +
    '></label>'
  const select = (id, t, v, options, off = false) =>
    '<label>' +
    t +
    '<select data-field="' +
    id +
    '"' +
    disabled(off) +
    '>' +
    options
      .map((k) => '<option ' + (String(v) === String(k) ? 'selected' : '') + '>' + k + '</option>')
      .join('') +
    '</select></label>'
  const slider = (id, t, v, min, max, step = 1, units = '', off = false) =>
    '<label class="track">' +
    t +
    '<output>' +
    v +
    units +
    '</output><input type="range" min="' +
    min +
    '" max="' +
    max +
    '" step="' +
    step +
    '" value="' +
    v +
    '" data-field="' +
    id +
    '" data-unit="' +
    units +
    '"' +
    disabled(off) +
    '></label>'
  const links = (keys) =>
    keys
      .map(
        (key) =>
          '<button data-go="' + key + '"><i data-icon="' + nav[key][0] + '"></i>' + nav[key][1] + '</button>',
      )
      .join('')
  const fmt = (n) => n.toLocaleString('pt-BR', { maximumFractionDigits: 2 })
  const number = (n) => String(n).padStart(3, '0')
  const busy = () => phase !== 'ready'
  const pairMode = () => dual && !photo
  const noticeText = 'Simulação local. Nada será salvo no iPhone ou enviado a terceiros.'
  const defaults = {
    review: true,
    mirror: true,
    secondLens: 'Frontal',
    tracking: false,
    reticle: false,
    level: false,
    stable: true,
    horizon: false,
    hist: true,
    speed: 1,
    mic: 'Automático',
    wind: false,
    voice: false,
    manual: false,
    iso: 100,
    shutter: 60,
    focus: 50,
    auto: true,
    temperature: 5500,
    tint: 0,
    sensor: 1,
    heat: 'Normal',
    free: 125.79,
  }
  let cfg = { ...defaults }
  const baseProfile = () => ({
    mode: 'Normal',
    sizeA: '1080p',
    sizeB: '1080p',
    fpsA: 30,
    fpsB: 30,
    signal: 'SDR',
  })
  const profiles = [baseProfile(), baseProfile(), baseProfile()]
  let editProfile,
    selectedCrop,
    seq = 4,
    playing = false,
    playPos = 0,
    lastPlay = 0,
    loop,
    clipMode = 'two',
    delivery = 'PCM original'
  let panel = '',
    history = [],
    toastTimer,
    focusReturn,
    reviewing,
    partIndex = 0,
    filter = 'all',
    group = false,
    chosen = new Set(),
    pending = [],
    editAction
  const projects = [
    {
      title: 'Ovar',
      scenes: [
        { name: 'Farol', id: 1 },
        { name: 'Bastidores', id: 2 },
      ],
    },
  ]
  let active = 1,
    sceneCount = 2
  const scene = () => projects.flatMap((p) => p.scenes).find((s) => s.id === active)
  const project = () => projects.find((p) => p.scenes.includes(scene()))
  const counters = { 1: 3, 2: 2 }
  const next = () => counters[active] || 1
  const initialProject = () => escape(project().title) + ' / ' + escape(scene().name)
  const profile = () => profiles[pairMode() ? 1 : selfie ? 2 : 0]
  const isPro = (p) => p.mode.startsWith('ProRes')
  const fast = (p) => p.mode === 'Misto 60'
  const outputLabel = (view) => view.dataset.source + ' · ' + view.dataset.ratio
  const channel = (view) =>
    pairMode() ? (view.dataset.source === 'Traseira' ? 'A' : 'B') : view.id === 'horizontal' ? 'A' : 'B'
  const modes = (p) => p.mode + ' · ' + p.fpsA + (p.fpsB !== p.fpsA ? '/' + p.fpsB : '')
  const speed = () => (photo ? 1 : cfg.speed)
  function bitrate(p) {
    if (fast(p)) return 264
    if (isPro(p)) return p.mode === 'ProRes HQ' ? 1104 : 512
    return (
      ['A', 'B'].reduce(
        (sum, id) =>
          sum + (p['size' + id] === '4K' ? (p['fps' + id] > 30 ? 60 : 38) : p['fps' + id] > 30 ? 22 : 12),
        0,
      ) * (p.mode === 'Eco' ? 2 / 3 : p.mode === 'Alta' ? 1.35 : 1)
    )
  }
  const gb = (p) => bitrate(p) * 0.0075
  const markUrl = getComputedStyle($('.mark')).backgroundImage.slice(5, -2)
  const fav = document.createElement('link')
  fav.rel = 'icon'
  fav.href = markUrl
  document.head.append(fav)
  $('#map').innerHTML = links(Object.keys(nav))
  $('#map')
    .querySelectorAll('i')
    .forEach((n) => icon(n, n.dataset.icon))
  camera.insertAdjacentHTML(
    'beforeend',
    '<div id="veil" hidden></div><section id="sheet" hidden aria-labelledby="heading"><div><button id="back" class="circle" aria-label="Voltar"><i></i></button><h2 id="heading"></h2><button id="done" class="circle" aria-label="Fechar"><i></i></button></div><div id="content"></div><div class="actionsBar"></div></section><div role="status" id="notice"></div>',
  )
  icon($('#back i'), 'down')
  $('#back i').style.transform = 'rotate(90deg)'
  icon($('#done i'), 'close')
  const sheet = $('#sheet'),
    content = $('#content'),
    bar = $('.actionsBar')
  const setActive = (id) =>
    $$('#map button').forEach((b) => b.setAttribute('aria-current', b.dataset.go === id ? 'page' : 'false'))
  function toast(s) {
    clearTimeout(toastTimer)
    $('#notice').textContent = s
    toastTimer = setTimeout(() => ($('#notice').textContent = ''), 2900)
  }
  function stopPlay() {
    playing = false
    cancelAnimationFrame(loop)
  }
  function close() {
    stopPlay()
    const previous = panel
    panel = ''
    history = []
    sheet.hidden = $('#veil').hidden = true
    for (const el of camera.children) el.inert = false
    setActive('camera')
    if (previous && focusReturn?.isConnected) focusReturn.focus({ preventScroll: true })
  }
  function back() {
    const target = history.pop()
    if (target) go(target, false)
    else close()
  }
  function go(id, push = true) {
    if (id === 'camera') return close()
    if (busy() && ['routes', 'outputs', 'library', 'projects'].includes(id))
      return toast('Encerre o take para abrir esta tela.')
    stopPlay()
    if (!panel) focusReturn = document.activeElement
    if (push && panel && panel !== id) history.push(panel)
    if (id === 'outputs') editProfile = { ...profile() }
    if (id === 'library') {
      group = false
      chosen.clear()
    }
    panel = id
    for (const el of camera.children) el.inert = ![sheet, $('#veil'), $('#notice')].includes(el)
    $('#notice').textContent = ''
    sheet.hidden = $('#veil').hidden = false
    setActive(
      { review: 'library', share: 'library', about: 'status', credits: 'status', crop: 'lens' }[id] || id,
    )
    draw()
    $('#done').focus({ preventScroll: true })
    if (animated)
      Motion.animate(sheet, { y: [22, 0], opacity: [0.6, 1] }, { duration: 0.22, ease: 'easeOut' })
  }
  $('#back').onclick = back
  $('#done').onclick = close
  $('#veil').onclick = close
  function draw(keep = false) {
    const scroll = keep ? content.scrollTop : 0
    const peek = ['lens', 'crop'].includes(panel)
    sheet.classList.toggle('peek', peek)
    $('#veil').classList.toggle('peek', peek)
    $('#heading').textContent = titles[panel]
    $('#back').style.visibility = history.length ? 'visible' : 'hidden'
    bar.replaceChildren()
    content.innerHTML = pages[panel]()
    content.querySelectorAll('i[data-icon]').forEach((n) => icon(n, n.dataset.icon))
    content.scrollTop = scroll
  }
  let exchange = false
  let pairedLayout = 1,
    soloLayout = 1
  function syncGlass() {
    const paired = pairMode()
    const wide = camera.classList.contains('wide')
    const p = profile()
    for (const v of $$('.view')) {
      const second = paired
        ? (v.dataset.source !== 'Traseira') !== exchange
        : (v.id === 'horizontal') !== wide
      v.classList.toggle('small', second)
      v.classList.toggle('pip', Boolean(layout) && second)
      v.style.setProperty('--shape', v.dataset.ratio === '16:9' ? 16 / 9 : 9 / 16)
    }
    toggle($('#solo'), !paired)
    toggle($('#torch'), flash)
    $('#solo').disabled = busy()
    $('#solo').textContent = photo ? 'Voltar ao vídeo' : 'Duplo'
    $('#flip').disabled = busy() && !paired
    $('#flip').ariaLabel = paired ? 'Inverter visores' : 'Trocar câmera'
    $('#layout').ariaLabel = layout
      ? 'Tela dividida'
      : paired
        ? 'Câmera flutuante'
        : 'Sobrepor enquadramentos'
    $('#layout').title = $('#layout').ariaLabel
    icon($('#layout i'), layout ? 'split' : 'window')
    $('#lensButton').textContent = selfie ? 'Frontal' : $('#lenses [aria-pressed=true]')?.textContent || '1×'
    if (!photo && cfg.speed === 1)
      $('#format span').textContent =
        (p.sizeA === '4K' || p.sizeB === '4K' ? '4K' : 'HD') +
        '  ' +
        p.fpsA +
        (p.fpsB === p.fpsA ? '' : '/' + p.fpsB) +
        (p.mode.startsWith('ProRes') ? ' ' + p.mode.slice(-2) : '')
    if (paired) pairedLayout = layout
    else soloLayout = layout
  }
  function sync() {
    const p = profile()
    $('#title small').firstChild.textContent = scene().name + ' · Take '
    $('#take').textContent = number(next())
    $('#format span').textContent = photo
      ? 'Foto dupla'
      : cfg.speed !== 1
        ? 'Timelapse · ' + cfg.speed + '×'
        : modes(p)
    $('#fps').textContent = p.fpsA + ' / ' + p.fpsB + ' fps'
    $('#health span:first-child').lastChild.textContent = ' ' + cfg.heat
    $('#health span:nth-child(2)').lastChild.textContent = ' ' + fmt(cfg.free) + ' GB'
    $('#left').disabled = busy() && cfg.speed !== 1
    $('#front').firstChild.textContent = cfg.secondLens + ' '
    $('#front').setAttribute('aria-label', 'Mudar orientação · ' + cfg.secondLens)
    const dualLabel = pairMode() && cfg.secondLens !== 'Frontal' ? 'Duas traseiras' : 'Frente + atrás'
    const textNode = Array.from($('#dual').childNodes).find((n) => n.nodeType === 3 && n.textContent.trim())
    if (textNode) textNode.textContent = dualLabel
    $('#histogram').hidden = !cfg.hist
    camera.classList.toggle('tracking', cfg.tracking)
    camera.classList.toggle('no-reticle', !cfg.reticle)
    camera.classList.toggle('level', cfg.level)
    for (const view of $$('.view')) {
      view.querySelector('.tag span').textContent = p['size' + channel(view)]
      if (!cfg.tracking) view.querySelector('.focus').classList.remove('active')
    }
    syncGlass()
    updateScene()
  }
  function effects(canvas) {
    const name = canvas.closest('.view').dataset.source
    const k =
      (pairMode()
        ? name === 'Tele 5×'
          ? 2.55
          : name === 'Traseira' && cfg.secondLens === 'Ultra 0,5×'
            ? 1.5
            : 1
        : zoom) *
      Number(canvas.dataset.crop) *
      (pairMode() && name !== 'Traseira' ? 1 : cfg.sensor)
    canvas.style.transform = 'scale(' + (name === 'Frontal' && cfg.mirror ? -k : k) + ',' + k + ')'
    const b = cfg.manual ? Math.max(0.14, Math.min(3, ((cfg.iso / 100) * 60) / cfg.shutter)) : brightness
    const tone =
      profile().signal === 'Apple Log'
        ? 'contrast(.72) saturate(.72)'
        : profile().signal === 'HDR HLG'
          ? 'contrast(1.09) saturate(1.14)'
          : ''
    canvas.style.filter =
      'brightness(' +
      b +
      ') blur(' +
      (cfg.auto ? 0 : Math.abs(cfg.focus - 50) / 10) +
      'px) sepia(' +
      Math.abs(cfg.temperature - 5500) / 8500 +
      ') hue-rotate(' +
      ((5500 - cfg.temperature) / 200 + cfg.tint / 10) +
      'deg) ' +
      tone
  }
  function routes() {
    const current = pairMode() ? 'both' : selfie ? 'front' : 'rear'
    const screen = pairMode()
      ? block(
          ...['rear', 'front'].map((key, i) =>
            select(key, i ? cfg.secondLens : 'Traseira', i ? frontRatio : rearRatio, ['16:9', '9:16']),
          ),
        )
      : block(read('Arquivo 1', '16:9 · horizontal'), read('Arquivo 2', '9:16 · vertical'))
    return (
      summary(
        pairMode() ? 'Traseira + ' + cfg.secondLens : selfie ? 'Câmera frontal' : 'Câmera traseira',
        pairMode()
          ? 'Uma saída por câmera, com o mesmo áudio.'
          : 'Dois enquadramentos a partir de uma lente.',
      ) +
      segments(
        'route',
        [
          ['rear', 'Traseira'],
          ['front', 'Frontal'],
          ['both', 'Frente + atrás'],
        ],
        current,
      ) +
      (pairMode()
        ? head('Câmera secundária') +
          block(select('secondLens', 'Segunda lente', cfg.secondLens, ['Frontal', 'Ultra 0,5×', 'Tele 5×']))
        : '') +
      head('Saídas independentes') +
      screen +
      hint(
        pairMode()
          ? 'Mude cada proporção acima ou nos botões abaixo dos visores. A câmera dupla solicita 1080p30 SDR.'
          : 'A câmera única oferece recortes individuais e grava os dois vídeos ao mesmo tempo.',
      ) +
      (current === 'rear'
        ? head('Lente') +
          segments(
            'lens',
            Array.from($$('#lenses button'), (b, i) => [i, b.textContent]),
            $$('#lenses button').findIndex((b) => b.ariaPressed === 'true'),
          )
        : '') +
      head('Disposição na tela') +
      segments(
        'layout',
        [
          [0, 'Tela dividida'],
          [1, pairMode() ? 'Flutuante' : 'Sobrepostos'],
        ],
        layout,
      ) +
      hint(
        'A disposição dos visores não altera o formato dos arquivos. As câmeras disponíveis dependem do aparelho.',
      ) +
      row(btn('go:outputs', 'Configurar qualidade'), btn('close', 'Ver câmera', 'primary'))
    )
  }
  function outputs() {
    const p = editProfile,
      pro = isPro(p),
      special = pro || fast(p)
    bar.innerHTML = btn('back', 'Cancelar') + btn('apply', 'Aplicar', 'primary')
    const options = ['Eco', 'Normal', 'Alta']
    if (!pairMode() && !selfie) options.push('ProRes LT', 'ProRes HQ', 'Misto 60')
    const codec = photo
      ? 'JPEG · sRGB'
      : pro
        ? 'Apple ProRes 422'
        : fast(p)
          ? 'HEVC + ProRes 422 LT'
          : p.signal
    let s = summary(
      photo ? 'Duas fotos' : modes(p),
      codec + (photo ? '' : ' · ' + fmt(gb(p)) + ' GB/min de vídeo'),
    )
    if (!photo)
      s +=
        head('Perfil de gravação') +
        block(
          select('mode', 'Qualidade', p.mode, options),
          ...(!special && !pairMode()
            ? [
                select(
                  'signal',
                  'Cor',
                  p.signal,
                  selfie ? ['SDR', 'HDR HLG'] : ['SDR', 'HDR HLG', 'Apple Log'],
                ),
              ]
            : []),
        )
    if (pro)
      s +=
        head('Saída em 4K') +
        segments(
          'axis',
          [
            ['A', 'Horizontal'],
            ['B', 'Vertical'],
          ],
          p.sizeA === '4K' ? 'A' : 'B',
        ) +
        hint(
          'LT prioriza a duração. HQ usa mais espaço. O outro vídeo fica em 1080p e ambos gravam a 30 fps.',
        )
    if (fast(p))
      s += hint(
        '4K HEVC horizontal + 1080p ProRes LT vertical. Exige calibração e capacidade térmica no iPhone.',
        'tip',
      )
    for (const slot of ['A', 'B']) {
      const name = pairMode()
        ? slot === 'A'
          ? 'Traseira · ' + rearRatio
          : cfg.secondLens + ' · ' + frontRatio
        : slot === 'A'
          ? 'Horizontal · 16:9'
          : 'Vertical · 9:16'
      const f = p['fps' + slot],
        other = p[slot === 'A' ? 'fpsB' : 'fpsA']
      s +=
        head(name) +
        block(
          select('size' + slot, 'Resolução', p['size' + slot], ['1080p', '4K'], !photo && special),
          ...(photo ? [] : [select('fps' + slot, 'Quadros por segundo', f, [24, 25, 30, 50, 60], special)]),
        )
    }
    if (!photo && !special)
      s += hint(
        '25 e 50 fps seguem o padrão PAL. Se a taxa maior não for múltipla da menor, os dois canais adotam a taxa escolhida.',
      )
    if (!photo)
      s +=
        block(
          read('Vídeo total', '≈ ' + fmt(bitrate(p)) + ' Mb/s'),
          read('Duração teórica', Math.floor(cfg.free / gb(p)) + ' min'),
        ) +
        hint(
          'Estimativa sem áudio, cópias em Fotos ou margem de segurança. O iPhone testa as combinações compatíveis.',
        )
    if (p.sizeA === '4K' || p.sizeB === '4K')
      s += hint(
        'O recorte pode precisar de ampliação. Confira a orientação e o zoom antes de gravar em 4K.',
        'warning',
      )
    return s
  }
  function lens() {
    return (
      head('Objetiva') +
      block(
        slider('sensor', 'Zoom do sensor', cfg.sensor, 1, 6, 0.1, '×'),
        check('auto', 'Foco automático', cfg.auto),
        slider('focus', 'Foco manual', cfg.focus, 0, 100, 1, '%', cfg.auto),
      ) +
      head('Exposição') +
      block(
        slider('ev', 'Compensação', ev, -3, 3, 0.1, ' EV', cfg.manual),
        check('manual', 'Exposição manual', cfg.manual),
        slider('iso', 'ISO', cfg.iso, 50, 1600, 25, '', !cfg.manual),
        slider('shutter', 'Obturador · 1/s', cfg.shutter, 30, 500, 5, '', !cfg.manual),
      ) +
      head('Balanço de branco') +
      block(
        slider('temperature', 'Temperatura', cfg.temperature, 2500, 9000, 50, ' K'),
        slider('tint', 'Verde / magenta', cfg.tint, -150, 150),
        btn('white', 'Repor automático', 'item'),
      ) +
      row(btn('defaultLens', 'Restaurar lente'), btn('close', 'Concluído', 'primary'))
    )
  }
  function crop() {
    const value = Number(selectedCrop.querySelector('canvas').dataset.crop)
    return (
      summary(outputLabel(selectedCrop), 'O ajuste afeta apenas este visor.') +
      head('Enquadramento') +
      block(slider('crop', 'Recorte', value, 0.5, 4, 0.05, '×')) +
      segments(
        'crop',
        [
          [0.56, 'Com barras'],
          [1, 'Preencher'],
          [1.5, '1,5×'],
          [2, '2×'],
        ],
        value,
      ) +
      hint('Abaixo de 1× você vê mais da cena. A ampliação pode reduzir os detalhes.') +
      row(btn('uncrop', 'Repor os dois'), btn('close', 'Concluído', 'primary'))
    )
  }
  function sound() {
    return (
      summary(
        cfg.speed !== 1 ? 'Timelapse sem som' : cfg.voice ? 'Realce de voz' : 'Áudio original · PCM',
        'Uma entrada para os dois arquivos. Os valores da prévia são ilustrativos.',
      ) +
      head('Entrada') +
      block(
        select('mic', 'Microfone', cfg.mic, ['Automático', 'iPhone', 'Bluetooth', 'USB / cabo'], busy()),
        read('Rota de exemplo', cfg.mic === 'Automático' ? 'iPhone' : cfg.mic),
        read('Pista', '48 kHz · mono'),
      ) +
      (cfg.mic === 'Bluetooth'
        ? hint(
            'A qualidade depende da rota Bluetooth. O modo de chamadas pode limitar a faixa de áudio.',
            'warning',
          )
        : '') +
      head('Processamento') +
      block(
        check('wind', 'Redução de vento', cfg.wind, busy()),
        check('voice', 'Realçar voz e nivelar ganho', cfg.voice, busy()),
      ) +
      hint(
        'Com o realce desligado, os dois arquivos recebem o mesmo PCM. No compartilhamento, você pode manter o original ou preparar AAC com verificação de picos.',
      ) +
      head('Teste visual do medidor') +
      block(slider('db', 'Sinal de exemplo', demoDb, -60, 0, 1, ' dBFS')) +
      '<p id="audioHelp" class="tip">' +
      audioHelp() +
      '</p>' +
      row(btn('close', 'Voltar à câmera', 'primary'))
    )
  }
  let demoDb = -18
  const audioHelp = () =>
    demoDb >= -1
      ? 'SAT · Pico no limite. Afaste o microfone ou reduza o nível na fonte.'
      : 'Medidor simulado. Nenhum som real está sendo capturado.'
  function meterUpdate() {
    const db = cfg.speed === 1 ? demoDb : -60
    $$('#bars span').forEach((el, i) => (el.style.opacity = 11 - i < (db + 60) / 5 ? '1' : '.2'))
    $('#meter > span').textContent = db >= -1 ? 'SAT' : db + ' dB'
    $('#meter').style.borderColor = db >= -1 ? '#ff525b' : ''
    if ($('#audioHelp')) $('#audioHelp').textContent = audioHelp()
  }
  function tools() {
    return (
      head('Visores') +
      block(
        check('grid', 'Grade de terços', !camera.classList.contains('no-grid')),
        check('reticle', 'Mira central', cfg.reticle),
        check('zebra', 'Zebra de altas luzes', camera.classList.contains('zebra')),
        check('hist', 'Histograma', cfg.hist),
        check('level', 'Nível de horizonte', cfg.level),
        check('pip', 'Imagem sobre imagem', layout !== 0),
        check('mirror', 'Espelhar câmera frontal', cfg.mirror),
        check('flash', 'Lanterna simulada', flash),
      ) +
      head('Movimento') +
      block(
        check('tracking', 'Seguir pessoa', cfg.tracking),
        check('stable', 'Estabilização automática', cfg.stable, busy()),
        check('horizon', 'Corrigir inclinação', cfg.horizon, pairMode()),
      ) +
      hint(
        'Com o seguimento ativo, toque na ilustração para marcar a pessoa. O rastreamento e a estabilização reais dependem do aparelho.',
      ) +
      head('Gravação') +
      block(
        select(
          'speed',
          'Timelapse',
          cfg.speed === 1 ? 'Desligado' : cfg.speed + '×',
          ['Desligado', '5×', '10×', '15×', '30×', '60×'],
          busy() || photo,
        ),
        check('review', 'Rever ao terminar', cfg.review),
      ) +
      hint('No timelapse, o relógio mostra a duração final. Pausa e áudio ficam indisponíveis.') +
      row(btn('uncrop', 'Repor recortes'), btn('close', 'Ver câmera', 'primary'))
    )
  }
  const artwork = [background, portrait].map((c) => c.toDataURL('image/jpeg', 0.9))
  const demoViews = (both = false) => [
    { source: 'Traseira', ratio: '16:9', src: artwork[0] },
    { source: both ? 'Frontal' : 'Traseira', ratio: '9:16', src: artwork[both ? 1 : 0] },
  ]
  const part = (duration, profile, views) => ({
    duration,
    profile: { ...profile },
    views,
    a: 0,
    b: duration,
    saved: false,
  })
  const library = [
    {
      id: 2,
      n: 2,
      scene: 1,
      photo: false,
      dual: true,
      favorite: true,
      parts: [part(36500, profiles[1], demoViews(true))],
    },
    {
      id: 1,
      n: 1,
      scene: 1,
      photo: false,
      dual: false,
      parts: [part(54200, profiles[0], demoViews()), part(21600, baseProfile(), demoViews())],
    },
    { id: 3, n: 1, scene: 2, photo: true, dual: false, parts: [part(0, baseProfile(), demoViews())] },
  ]
  let pauseCount = 0
  function saveTake() {
    const duration = photo ? 0 : Math.max(34, Math.round(elapsed() / speed()))
    const views = $$('.view')
      .sort((a, b) => channel(a).localeCompare(channel(b)))
      .map((v) => {
        const canvas = v.querySelector('canvas')
        return {
          source: v.dataset.source,
          ratio: v.dataset.ratio,
          src: artwork[v.dataset.source === 'Frontal' ? 1 : 0],
          filter: canvas.style.filter,
          transform: canvas.style.transform,
        }
      })
    const record = {
      id: seq++,
      n: next(),
      scene: active,
      photo,
      dual: pairMode(),
      pauses: pauseCount,
      voice: cfg.voice,
      speed: speed(),
      parts: [part(duration, profile(), views)],
    }
    counters[active] = record.n + 1
    pauseCount = 0
    library.unshift(record)
    setTimeout(() => {
      if (cfg.review) {
        history = []
        openTake(record, false)
      } else toast('Take ' + number(record.n) + ' na biblioteca de demonstração')
    }, 0)
  }
  const currentPart = () => reviewing.parts[partIndex]
  const takeTitle = (t) => (t.photo ? 'Foto ' : 'Take ') + number(t.n)
  function openTake(t, push = true) {
    reviewing = t
    partIndex = 0
    playPos = currentPart().a
    clipMode = 'two'
    delivery = 'PCM original'
    go('review', push)
  }
  const sessionClips = () => library.filter((t) => t.scene === active)
  function libraryPage() {
    const list = sessionClips().filter((t) => filter === 'all' || (filter === 'fav' ? t.favorite : t.photo))
    if (group)
      bar.innerHTML =
        btn('batchFav', '★ Favoritos', 'secondary', !chosen.size) +
        btn('batchDel', 'Apagar (' + chosen.size + ')', 'secondary danger', !chosen.size)
    return (
      row(btn('go:projects', initialProject()), btn('batch', group ? 'Concluir' : 'Selecionar')) +
      segments(
        'filter',
        [
          ['all', 'Todos'],
          ['fav', 'Favoritos'],
          ['photos', 'Fotos'],
        ],
        filter,
      ) +
      (list.length
        ? list
            .map(
              (t) =>
                '<div class="card">' +
                (group
                  ? '<input type="checkbox" aria-label="Selecionar ' +
                    takeTitle(t) +
                    '" data-field="choose:' +
                    t.id +
                    '" ' +
                    (chosen.has(t.id) ? 'checked' : '') +
                    '>'
                  : '') +
                '<button data-act="take:' +
                t.id +
                '"><img alt="" src="' +
                t.parts[0].views[0].src +
                '"><span>' +
                takeTitle(t) +
                '<small>' +
                (t.photo
                  ? '2 fotos'
                  : clock(t.parts.reduce((n, x) => n + x.b - x.a, 0)) +
                    ' · ' +
                    (t.parts.length > 1
                      ? t.parts.length + ' partes'
                      : t.dual
                        ? 'Duas câmeras'
                        : t.parts[0].profile.mode)) +
                '</small><small>' +
                t.parts[0].views.map((v) => v.ratio).join(' + ') +
                '</small></span></button><button aria-label="Favorito ' +
                takeTitle(t) +
                '" class="iconButton" data-act="fav:' +
                t.id +
                '" aria-pressed="' +
                !!t.favorite +
                '">' +
                (t.favorite ? '★' : '☆') +
                '</button></div>',
            )
            .join('')
        : hint('Nada nesta seleção. Grave um take ou escolha outra sessão.', 'tip')) +
      hint('Os exemplos e suas gravações simuladas ficam disponíveis até recarregar a página.') +
      row(btn('close', 'Voltar à câmera', 'primary'))
    )
  }
  function projectPage() {
    return (
      summary(initialProject(), 'Sessão em uso · próximo take ' + number(next())) +
      projects
        .map(
          (p, i) =>
            head(escape(p.title)) +
            block(
              ...p.scenes.map(
                (s) =>
                  '<div class="field"><button data-act="use:' +
                  s.id +
                  '">' +
                  (s.id === active ? '✓ ' : '') +
                  escape(s.name) +
                  ' (' +
                  library.filter((t) => t.scene === s.id).length +
                  ')</button>' +
                  btn('renameScene:' + s.id, 'Nome', 'mini') +
                  (active !== s.id && !library.some((t) => t.scene === s.id) && p.scenes.length > 1
                    ? btn('removeScene:' + s.id, 'Remover', 'mini danger')
                    : '') +
                  '</div>',
              ),
              '<div class="field">' +
                btn('newScene:' + i, '+ Sessão', 'mini') +
                btn('renameProject:' + i, 'Renomear projeto', 'mini') +
                '</div>',
            ),
        )
        .join('') +
      row(btn('newProject', '+ Novo projeto', 'primary'), btn('go:library', 'Biblioteca'))
    )
  }
  function editPage() {
    const [kind, id] = editAction
    const value =
      kind === 'renameProject'
        ? projects[id].title
        : kind === 'renameScene'
          ? projects.flatMap((p) => p.scenes).find((s) => s.id === id).name
          : ''
    return (
      head(kind.endsWith('Scene') ? 'Sessão' : 'Projeto') +
      '<input autocomplete="off" type="text" id="name" aria-label="Nome" placeholder="Digite o nome" maxlength="36" value="' +
      escape(value) +
      '">' +
      row(btn('back', 'Cancelar'), btn('commit', 'Salvar', 'primary'))
    )
  }
  function commit() {
    const input = $('#name').value.trim()
    if (!input) return toast('Digite um nome.')
    const [kind, id] = editAction
    if (kind === 'newProject') {
      active = ++sceneCount
      projects.push({ title: input, scenes: [{ name: 'Sessão 1', id: active }] })
    }
    if (kind === 'newScene') {
      active = ++sceneCount
      projects[id].scenes.push({ name: input, id: active })
    }
    if (kind === 'renameScene') projects.flatMap((p) => p.scenes).find((s) => s.id === id).name = input
    if (kind === 'renameProject') projects[id].title = input
    sync()
    back()
  }
  function images(x) {
    const pip = ['rear', 'front'].includes(clipMode)
    const main = clipMode === 'rear' ? 0 : 1
    return (
      '<div class="media ' +
      (pip ? 'merged' : '') +
      '">' +
      x.views
        .map((v, i) => {
          if ((clipMode === '0' || clipMode === '1') && i !== Number(clipMode)) return ''
          const klass = pip ? (main === i ? 'mainVideo' : 'smallVideo') : clipMode === 'two' ? '' : 'solo'
          return (
            '<figure class="' +
            klass +
            ' ' +
            (v.ratio === '16:9' ? 'landscape' : 'portrait') +
            '"><img alt="' +
            v.source +
            '" style="filter:' +
            (v.filter || 'none') +
            ';transform:' +
            (v.transform || 'none') +
            '" src="' +
            v.src +
            '"><figcaption>' +
            v.source +
            ' · ' +
            v.ratio +
            '</figcaption></figure>'
          )
        })
        .join('') +
      '</div>'
    )
  }
  function review() {
    const x = currentPart(),
      t = reviewing
    bar.innerHTML = btn('go:library', 'Biblioteca') + btn('go:share', 'Salvar ou partilhar', 'primary')
    const options = [
      ['two', 'Duplo'],
      ['0', t.dual ? x.views[0].source : x.views[0].ratio],
      ['1', t.dual ? x.views[1].source : x.views[1].ratio],
    ]
    return (
      '<div class="split"><strong>' +
      takeTitle(t) +
      '</strong><span style="flex:1"></span>' +
      btn('reviewFav', t.favorite ? '★ Favorito' : '☆ Favoritar', 'mini') +
      '</div>' +
      (t.parts.length > 1
        ? segments(
            'part',
            t.parts.map((_, i) => [i, 'Parte ' + (i + 1)]),
            partIndex,
          )
        : '') +
      images(x) +
      segments('display', options, clipMode) +
      (t.photo
        ? ''
        : row(
            btn('play', playing ? 'Pausar' : 'Reproduzir', 'mini'),
            '<span id="counter">' + clock(playPos) + ' / ' + clock(x.b) + '</span>',
          ) +
          '<input type="range" aria-label="Posição do vídeo" style="width:100%" min="' +
          x.a +
          '" max="' +
          x.b +
          '" value="' +
          playPos +
          '" step="1" data-field="seek">' +
          hint('Reprodução ilustrada. Os dois visores usam o mesmo relógio.') +
          head('Corte reversível · segundos') +
          block(
            slider('a', 'Início', x.a / 1000, 0, x.duration / 1000, 0.001, ' s'),
            slider('b', 'Fim', x.b / 1000, 0, x.duration / 1000, 0.001, ' s'),
            btn('undo', 'Repor corte', 'item'),
          )) +
      head('Detalhes') +
      block(
        ...x.views.map((v, i) =>
          read(
            v.source + ' · ' + v.ratio,
            x.profile[i ? 'sizeB' : 'sizeA'] +
              (t.photo ? ' · JPEG' : ' · ' + x.profile[i ? 'fpsB' : 'fpsA'] + ' fps'),
          ),
        ),
        ...(t.photo
          ? []
          : [
              read('Áudio', t.speed > 1 ? 'Timelapse · sem som' : t.voice ? 'Voz realçada' : 'PCM original'),
              read('Pausas', t.pauses || 0),
            ]),
      ) +
      row(btn('remove', 'Apagar take', 'secondary danger'))
    )
  }
  function frame(now) {
    if (!playing || panel !== 'review') return
    const x = currentPart()
    playPos = Math.min(x.b, playPos + now - lastPlay)
    lastPlay = now
    $('#counter').textContent = clock(playPos) + ' / ' + clock(x.b)
    $('[data-field="seek"]').value = playPos
    if (animated)
      $$('.media img').forEach((el) => (el.style.scale = 1 + 0.07 * Math.sin(playPos / 2600) ** 2))
    if (playPos >= x.b) {
      stopPlay()
      draw(true)
    } else loop = requestAnimationFrame(frame)
  }
  function share() {
    const x = currentPart(),
      photo = reviewing.photo
    const pip = reviewing.dual && x.profile.signal === 'SDR' && !photo
    const options = [
      ['two', 'Ambos'],
      ['0', x.views[0].source + ' ' + x.views[0].ratio],
      ['1', x.views[1].source + ' ' + x.views[1].ratio],
    ]
    return (
      images(x) +
      head('Arquivos') +
      segments('display', options, clipMode) +
      (pip
        ? head('Combinar em uma janela') +
          segments(
            'display',
            [
              ['rear', 'Traseira principal'],
              ['front', x.views[1].source + ' principal'],
            ],
            clipMode,
          )
        : !photo
          ? hint('Combinar requer duas câmeras e os dois arquivos em SDR.')
          : '') +
      (!photo
        ? head('Áudio na partilha') +
          block(
            select('delivery', 'Cópia', delivery, ['PCM original', 'AAC verificado'], reviewing.speed > 1),
            read('Duração do corte', fmt((x.b - x.a) / 1000) + ' s'),
          ) +
          hint(
            delivery === 'PCM original'
              ? 'Mantém a pista de áudio do take.'
              : 'No iPhone, a cópia AAC é decodificada para conferir os picos. Esta simulação não processa áudio.',
          )
        : '') +
      row(
        btn('save', x.saved ? 'Salvo na prévia ✓' : 'Salvar originais em Fotos', 'secondary', x.saved),
        btn('send', 'Partilhar', 'primary'),
      ) +
      hint(noticeText, 'tip')
    )
  }
  function status() {
    const p = profile()
    return (
      summary(
        'iPhone 16 Pro · exemplo',
        'Dados simulados para explorar a interface. O navegador não mede o aparelho.',
      ) +
      head('Sessão') +
      block(
        read('Câmeras', pairMode() ? 'Traseira + ' + cfg.secondLens : selfie ? 'Frontal' : 'Traseira'),
        read('Perfil', photo ? 'Foto dupla' : modes(p)),
        read('Cor', photo ? 'sRGB' : p.signal),
        ...$$('.view').map((v) =>
          read(
            outputLabel(v),
            p['size' + channel(v)] + (photo ? '' : ' · ' + p['fps' + channel(v)] + ' fps'),
          ),
        ),
        read('Microfone', cfg.mic),
        read('Estabilização', cfg.stable ? 'Automática' : 'Desligada'),
      ) +
      head('Condições de exemplo') +
      block(
        select('heat', 'Temperatura', cfg.heat, ['Normal', 'Elevada', 'Séria', 'Crítica']),
        slider('free', 'Espaço disponível', cfg.free, 0, 256, 0.01, ' GB'),
      ) +
      '<p class="tip" id="budget">' +
      budget() +
      '</p>' +
      hint(
        'A política nativa considera pressão das câmeras, encoders, espaço e perdas. Um ajuste de qualidade pode criar outra parte do take.',
      ) +
      row(btn('go:about', 'Informações e licenças'))
    )
  }
  function budget() {
    return cfg.heat === 'Crítica'
      ? 'Pressão crítica. Aguarde o resfriamento.'
      : cfg.free < 1
        ? 'Pouco espaço livre para gravar.'
        : (cfg.heat === 'Séria' ? 'A câmera pode reduzir o perfil. ' : '') +
          'Estimativa teórica de vídeo · ' +
          Math.floor(cfg.free / gb(profile())) +
          ' min.'
  }
  const pages = {
    settings: () =>
      head('Câmera') +
      '<div class="subnav">' +
      links(['routes', 'outputs', 'lens', 'sound', 'tools']) +
      '</div>' +
      head('Organizar') +
      '<div class="subnav">' +
      links(['library', 'projects', 'status']) +
      '</div>' +
      row(btn('go:help', 'Ajuda'), btn('go:reset', 'Redefinir ajustes', 'secondary danger')),
    routes,
    outputs,
    lens,
    crop,
    sound,
    tools,
    library: libraryPage,
    projects: projectPage,
    edit: editPage,
    review,
    share,
    status,
    about: () =>
      summary('Daily Vlog', 'AppCam · câmera para iPhone') +
      hint(
        'A câmera do app usa permissões de câmera, microfone e Fotos. Esta demonstração roda em memória e não pede acesso a esses recursos.',
      ) +
      head('Créditos') +
      block(
        read('Vídeo', 'AVFoundation e Metal'),
        read('Referências', 'HorizonCamera, DualCam-Studio e NextLevel'),
        read('Animações da prévia', 'Motion 12.23.24'),
      ) +
      row(btn('go:credits', 'Ver licenças')),
    credits: () => '<pre>' + escape($('#notices').content.textContent) + '</pre>',
    help: () =>
      summary(
        'Uma prévia para testar',
        'Experimente os controles. As ilustrações representam as câmeras e os dados ficam nesta aba.',
      ) +
      head('Atalhos') +
      block(
        read('Gravar ou encerrar', 'Espaço'),
        read('Pausar e retomar', 'P'),
        read('Trocar visores', 'V'),
        read('Girar a tela', 'R'),
        read('Voltar', 'Esc'),
      ) +
      head('Experimente') +
      hint(
        'Ative Frente + atrás. Escolha um formato em cada botão abaixo dos visores. Inicie a gravação, pause e encerre. Na revisão, faça um corte e compare os dois arquivos.',
      ) +
      hint(
        'Na biblioteca, abra o primeiro take para testar a combinação em janela. O segundo tem duas partes. Em Projetos, escolha Bastidores para ver uma foto dupla.',
      ) +
      row(btn('go:settings', 'Todos os controles'), btn('close', 'Ver câmera', 'primary')),
    delete: () =>
      hint(
        'Apagar ' + pending.length + ' item(ns) da biblioteca simulada? A operação só afeta esta aba.',
        'tip',
      ) + row(btn('back', 'Cancelar'), btn('confirmDelete', 'Apagar', 'secondary danger')),
    reset: () =>
      hint(
        'Restaurar a câmera, perfis, áudio e visores? A biblioteca desta demonstração será mantida.',
        'tip',
      ) + row(btn('back', 'Cancelar'), btn('reset', 'Redefinir', 'primary')),
  }
  function choose(id) {
    if (chosen.has(id)) chosen.delete(id)
    else chosen.add(id)
    draw(true)
  }
  function changeCrop(value) {
    selectedCrop.querySelector('canvas').dataset.crop = value
    selectedCrop.querySelector('.crop span').textContent = Number(value).toFixed(2) + '×'
    updateScene()
  }
  function run(action) {
    const [id, v] = action.split(':')
    const n = Number(v)
    switch (id) {
      case 'go':
        return go(v)
      case 'back':
        return back()
      case 'close':
        return close()
      case 'route':
        if (busy()) return
        cfg.secondLens = 'Frontal'
        dual = v === 'both'
        selfie = v === 'front'
        photo = false
        exchange = false
        layout = dual ? pairedLayout : soloLayout
        selectZoom($$('#lenses button')[1])
        arrange()
        render()
        break
      case 'lens':
        selectZoom($$('#lenses button')[n])
        break
      case 'layout':
        layout = n
        arrange()
        break
      case 'axis':
        editProfile.sizeA = v === 'A' ? '4K' : '1080p'
        editProfile.sizeB = v === 'B' ? '4K' : '1080p'
        break
      case 'apply':
        if (!busy()) {
          Object.assign(profile(), editProfile)
          lt = profile().sizeA === '4K'
          render()
          close()
          toast('Perfil simulado aplicado · ' + (photo ? 'Foto dupla' : modes(profile())))
        }
        return
      case 'white':
        cfg.temperature = 5500
        cfg.tint = 0
        break
      case 'defaultLens':
        for (const k of ['temperature', 'tint', 'auto', 'focus', 'sensor', 'manual', 'iso', 'shutter'])
          cfg[k] = defaults[k]
        ev = 0
        exposure()
        break
      case 'uncrop':
        $$('.view').forEach((v) => {
          v.querySelector('canvas').dataset.crop = 1
          v.querySelector('.crop span').textContent = '1.00×'
        })
        toast('Recortes restaurados')
        break
      case 'crop':
        changeCrop(n)
        break
      case 'take':
        return group ? choose(n) : openTake(library.find((t) => t.id === n))
      case 'filter':
        filter = v
        chosen.clear()
        break
      case 'batch':
        group = !group
        chosen.clear()
        break
      case 'fav': {
        const t = library.find((t) => t.id === n)
        t.favorite = !t.favorite
        break
      }
      case 'batchFav': {
        const items = library.filter((t) => chosen.has(t.id)),
          fav = !items.every((t) => t.favorite)
        items.forEach((t) => (t.favorite = fav))
        group = false
        chosen.clear()
        break
      }
      case 'reviewFav':
        reviewing.favorite = !reviewing.favorite
        break
      case 'newScene':
      case 'renameScene':
      case 'newProject':
      case 'renameProject':
        editAction = [id, n]
        go('edit')
        $('#name').focus()
        return
      case 'commit':
        return commit()
      case 'removeScene':
        for (const p of projects)
          if (n !== active && !library.some((t) => t.scene === n) && p.scenes.length > 1)
            p.scenes = p.scenes.filter((s) => s.id !== n)
        break
      case 'use':
        active = n
        filter = 'all'
        sync()
        toast('Sessão ativa · ' + scene().name)
        break
      case 'display':
        clipMode = v
        break
      case 'part':
        partIndex = n
        playPos = currentPart().a
        clipMode = 'two'
        break
      case 'play':
        if (playing) {
          stopPlay()
          draw(true)
          return
        }
        if (playPos >= currentPart().b) playPos = currentPart().a
        playing = true
        lastPlay = performance.now()
        draw(true)
        loop = requestAnimationFrame(frame)
        return
      case 'undo':
        currentPart().a = playPos = 0
        currentPart().b = currentPart().duration
        break
      case 'save':
        currentPart().saved = true
        toast('Simulação concluída. A fototeca não foi acessada.')
        break
      case 'send':
        return toast(
          'Partilha simulada · ' + (reviewing.photo ? 'JPEG' : delivery) + '. Nenhum arquivo enviado.',
        )
      case 'batchDel':
      case 'remove':
        pending = id === 'remove' ? [reviewing.id] : [...chosen]
        return go('delete')
      case 'confirmDelete':
        for (let i = library.length - 1; i >= 0; i--)
          if (pending.includes(library[i].id)) library.splice(i, 1)
        history = []
        return go('library', false)
      case 'reset':
        if (busy()) return toast('Encerre a gravação primeiro.')
        cfg = { ...defaults }
        layout = pairedLayout = soloLayout = 1
        exchange = false
        ev = 0
        flash = false
        dual = false
        selfie = false
        photo = false
        demoDb = -18
        rearRatio = '16:9'
        frontRatio = '9:16'
        profiles.forEach((p) => Object.assign(p, baseProfile()))
        camera.classList.remove('zebra')
        camera.classList.add('no-grid')
        toggle($('#grid'), false)
        $$('.view').forEach((v) => {
          v.querySelector('canvas').dataset.crop = 1
          v.querySelector('.crop span').textContent = '1.00×'
        })
        selectZoom($$('#lenses button')[1])
        arrange()
        exposure()
        render()
        meterUpdate()
        close()
        toast('Ajustes restaurados')
        return
    }
    stopPlay()
    sync()
    if (panel) draw(true)
  }
  function change(el, isRange) {
    const [id, extra] = el.dataset.field.split(':')
    const v = el.type === 'checkbox' ? el.checked : el.value
    const val = isRange ? Number(v) : v
    if (isRange && el.parentElement.querySelector('output'))
      el.parentElement.querySelector('output').textContent = fmt(val) + el.dataset.unit
    if (panel === 'outputs') {
      const p = editProfile
      if (id === 'mode') {
        p.mode = v
        if (isPro(p) || fast(p)) {
          p.signal = 'SDR'
          p.fpsA = p.fpsB = fast(p) ? 60 : 30
          p.sizeA = '4K'
          p.sizeB = '1080p'
        }
      } else if (id === 'fpsA' || id === 'fpsB') {
        const other = id === 'fpsA' ? 'fpsB' : 'fpsA'
        p[id] = Number(v)
        if (Math.max(p[id], p[other]) % Math.min(p[id], p[other])) p[other] = Number(v)
      } else p[id] = v
      draw(true)
      return
    }
    switch (id) {
      case 'secondLens':
        cfg.secondLens = v
        render()
        break
      case 'rear':
        rearRatio = v
        render()
        break
      case 'front':
        frontRatio = v
        render()
        break
      case 'grid':
        camera.classList.toggle('no-grid', !v)
        toggle($('#grid'), v)
        break
      case 'zebra':
        camera.classList.toggle('zebra', v)
        if (busy()) toggle($('#right'), v)
        break
      case 'flash':
        flash = v
        exposure()
        break
      case 'pip':
        layout = v ? 1 : 0
        arrange()
        break
      case 'speed':
        cfg.speed = parseInt(v) || 1
        meterUpdate()
        break
      case 'ev':
        ev = val
        exposure()
        break
      case 'crop':
        changeCrop(val)
        break
      case 'db':
        demoDb = val
        meterUpdate()
        break
      case 'free':
        cfg.free = val
        $('#budget').textContent = budget()
        break
      case 'choose':
        return choose(Number(extra))
      case 'seek':
        playPos = val
        $('#counter').textContent = clock(val) + ' / ' + clock(currentPart().b)
        return
      case 'a':
      case 'b': {
        stopPlay()
        const x = currentPart()
        if (id === 'a') x.a = Math.min(x.b - 1, Math.round(val * 1000))
        else x.b = Math.max(x.a + 1, Math.round(val * 1000))
        playPos = x.a
        el.value = x[id] / 1000
        el.parentElement.querySelector('output').textContent = x[id] / 1000 + ' s'
        return
      }
      case 'delivery':
        delivery = v
        break
      default:
        if (Object.hasOwn(cfg, id)) cfg[id] = val
    }
    sync()
    if (!isRange) draw(true)
  }
  sheet.addEventListener('input', (e) => {
    if (e.target.type === 'range') change(e.target, true)
  })
  sheet.addEventListener('change', (e) => {
    if (!e.target.dataset.field) return
    if (e.target.type !== 'range') change(e.target, false)
    else if (['a', 'b', 'crop'].includes(e.target.dataset.field)) draw(true)
  })
  document.addEventListener('click', (e) => {
    const button = e.target.closest('button')
    if (!button || button.disabled) return
    if (button.dataset.go) {
      if (button.closest('aside')) {
        history = []
        go(button.dataset.go, false)
      } else go(button.dataset.go)
    } else if (button.dataset.act) run(button.dataset.act)
  })
  function shortcut(e) {
    if (!panel) return false
    if (e.code === 'Escape') back()
    if (e.code === 'Enter' && e.target.id === 'name') commit()
    return true
  }
  window.previewApp = {
    secondary: () => cfg.secondLens,
    speed,
    sync,
    effects,
    saveTake,
    shortcut,
    paused: () => pauseCount++,
  }
  $('#settings').onclick = () => go('settings')
  $('#library').onclick = () => {
    filter = 'all'
    go('library')
  }
  $('#format').onclick = $('#title').onclick = () => go('outputs')
  $('#more').onclick = () => go('tools')
  $('#flip').onclick = () => go('routes')
  for (const v of $$('.view')) {
    v.querySelector('.crop').onclick = () => {
      camera.classList.remove('showCrop')
      selectedCrop = v
      go('crop')
    }
    const hit = v.querySelector('.focus')
    hit.addEventListener('click', (e) => {
      if (cfg.tracking) {
        const rect = hit.getBoundingClientRect()
        hit.style.setProperty('--target-x', (e.detail ? e.clientX - rect.left : rect.width * 0.5) + 'px')
        hit.style.setProperty('--target-y', (e.detail ? e.clientY - rect.top : rect.height * 0.5) + 'px')
        hit.classList.add('active')
      } else {
        cfg.auto = true
        updateScene()
      }
    })
  }
  const originalRecord = $('#record').onclick
  $('#record').onclick = () => {
    if (!busy() && (cfg.free < 1 || cfg.heat === 'Crítica')) return toast(budget())
    if (!busy() && !photo) {
      const landscape = camera.classList.contains('wide')
      const scaled = $$('.view').filter(
        (view) =>
          profile()['size' + channel(view)] === '4K' &&
          ((view.dataset.ratio === '16:9') !== landscape ||
            Number(view.querySelector('canvas').dataset.crop) > 1 ||
            cfg.sensor > 1),
      )
      if (scaled.length) {
        menu('Recorte ampliado', [
          [scaled.map(outputLabel).join(' e ') + ' pode exigir ampliação para 4K. Exemplo com sensor 16:9.'],
          ['Simular com ampliação', () => originalRecord()],
          [
            'Preparar os dois em 1080p30',
            () => {
              Object.assign(profile(), baseProfile())
              render()
            },
          ],
          ['Voltar à câmera', () => {}],
        ])
        return
      }
    }
    originalRecord()
  }
  $('#meter').onclick = () => go('sound')
  $('#exposure').onclick = () => go('lens')
  $('#health').onclick = () => go('status')
  for (const id of ['meter', 'exposure', 'health']) {
    const n = $('#' + id)
    n.tabIndex = 0
    n.setAttribute('role', 'button')
    n.style.cursor = 'pointer'
    n.onkeydown = (e) => {
      if (['Enter', 'Space'].includes(e.code)) {
        e.preventDefault()
        e.stopPropagation()
        n.click()
      }
    }
  }
  prepareGlass()
  function prepareGlass() {
    icons.window = 'M3 4h18v16H3ZM12 7h6v5h-6Z'
    icons.flash = 'M14 2 4 14h7l-1 8 10-13h-7Z'
    icons.flip = 'M20 5v5h-5M4 19v-5h5M20 10a8 8 0 0 0-15-2M4 14a8 8 0 0 0 15 2'
    camera.classList.add('glass', 'no-grid')
    toggle($('#grid'), false)
    layout = 1
    lt = false
    camera.insertAdjacentHTML(
      'beforeend',
      '<div id="topBar"><button id="torch" aria-label="Lanterna"><i></i></button></div><div id="lowerBar"><button id="lensButton" aria-label="Lentes e captura">1×</button><div id="modes"><button id="solo">Duplo</button></div></div><div id="quick" hidden></div>',
    )
    icon($('#torch i'), 'flash')
    icon($('#flip i'), 'flip')
    $('#topBar').append($('time'), $('#format'), $('#layout'), $('#settings'))
    $('#modes').append($('#dual'))
    $('#lowerBar').prepend($('#orientations'))
    $('footer').prepend($('#library'))
    $('footer').append($('#flip'))
    $('#quick').append($('#lenses'), $('#right'))
    $('#quick').insertAdjacentHTML(
      'beforeend',
      '<button id="cropPair" aria-label="Recortes"><i></i></button>',
    )
    icon($('#cropPair i'), 'crop')
    $('#cropPair').onclick = () => camera.classList.toggle('showCrop')
    $('#library').classList.add('mark')
    $('#library').style.backgroundImage = getComputedStyle($('.brand .mark')).backgroundImage
    $('#lenses').addEventListener('click', syncGlass)
    $('#record').addEventListener('click', () => camera.classList.remove('showCrop'))
    const hide = () => {
      $('#quick').hidden = true
    }
    $('#lensButton').onclick = () => {
      $('#quick').hidden = !$('#quick').hidden
    }
    $('#quick').addEventListener('click', hide)
    document.addEventListener('click', (e) => {
      if (!e.target.closest('#lensButton,#quick')) hide()
    })
    $('#solo').onclick = () => {
      if (!busy() && (pairMode() || photo)) run('route:rear')
    }
    $('#dual').onclick = () => {
      if (!busy() && (!pairMode() || cfg.secondLens !== 'Frontal')) run('route:both')
    }
    $('#torch').onclick = () => {
      flash = !flash
      exposure()
      syncGlass()
    }
    $('#layout').onclick = () => {
      layout = layout ? 0 : 1
      arrange()
      syncGlass()
      pop($('#stage'))
    }
    $('#flip').onclick = () => {
      if (pairMode()) {
        exchange = !exchange
        syncGlass()
        pop($('#stage'))
      } else if (!busy()) run(selfie ? 'route:rear' : 'route:front')
    }
    const originalRotate = $('#rotate').onclick
    $('#rotate').onclick = () => {
      originalRotate()
      syncGlass()
    }
    window.addEventListener('resize', syncGlass)
    arrange()
    ;['@coast@', '@selfie@'].forEach((src, i) => {
      const img = new Image()
      img.onload = () => {
        const canvas = i ? portrait : background
        canvas.getContext('2d').drawImage(img, 0, 0, canvas.width, canvas.height)
        artwork[i] = canvas.toDataURL('image/jpeg', 0.9)
        for (const v of $$('.view')) {
          if ((v.dataset.source === 'Frontal') === Boolean(i))
            v.querySelector('canvas').getContext('2d').drawImage(canvas, 0, 0)
        }
      }
      img.src = src
    })
  }
  setActive('camera')
  render()
  meterUpdate()
})()
