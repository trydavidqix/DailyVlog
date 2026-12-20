// An original, deterministic scene for both simulated viewfinders. Draw once.
function coast() {
  const canvas = document.createElement('canvas')
  const W = (canvas.width = 1920),
    H = (canvas.height = 1080)
  const c = canvas.getContext('2d')
  let seed = 142
  const r = () => (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296
  function rect(x, y, w, h, ink) {
    c.fillStyle = ink
    c.fillRect(x, y, w, h)
  }
  function grad(y, end, ...colors) {
    const g = c.createLinearGradient(0, y, 0, end)
    colors.forEach((v, i) => g.addColorStop(i / (colors.length - 1), v))
    return g
  }
  function disc(x, y, radius, ink) {
    c.beginPath()
    c.arc(x, y, radius, 0, Math.PI * 2)
    c.fillStyle = ink
    c.fill()
  }
  function poly(ink, ...points) {
    c.beginPath()
    for (const [x, y] of points) c.lineTo(x, y)
    c.closePath()
    c.fillStyle = ink
    c.fill()
  }
  function glow(x, y, radius, ...colors) {
    const g = c.createRadialGradient(x, y, 1, x, y, radius)
    colors.forEach((v, i) => g.addColorStop(i / (colors.length - 1), v))
    disc(x, y, radius, g)
  }
  rect(0, 0, W, 548, grad(0, 548, '#25446a', '#797497', '#e59690', '#ffb772', '#ffe6ab'))
  glow(838, 467, 640, '#ffecadae', '#ffad624c', '#fd926500')
  for (let i = 0; i < 165; i++) {
    const x = r() * 2050,
      y = r() ** 0.7 * 460
    const width = 50 + r() * 325,
      height = (0.5 + r()) * (510 - y) * 0.05
    const color = y < 310 ? '#ffbf9630' : '#ec826550'
    for (let j = 0; j < 35; j++) {
      const u = r()
      rect(
        x + u * width,
        y - r() * height * Math.sin(Math.PI * u) + u * height * 0.3,
        width * (1 - u) * r(),
        1 + r() * 2,
        color,
      )
    }
  }
  glow(833, 445, 225, '#ffffbdf0', '#ffd57e80', '#ffad5500')
  disc(833, 445, 59, '#ffffdc')
  rect(0, 542, W, H, grad(542, H, '#e1a58f', '#ad8891', '#516784', '#234668', '#102d43'))
  for (let i = 0; i < 14400; i++) {
    const y = 542 + r() ** 1.4 * 540,
      x = r() * W
    const d = (y - 520) / 580
    rect(x, y, r() * (10 + 100 * d), 0.7 + 2 * d * r(), r() < 0.5 ? '#16295429' : '#f9d1bd3a')
  }
  for (let i = 0; i < 3800; i++) {
    const d = r() ** 1.6,
      x = 833 + (r() + r() + r() - 1.5) * (100 + 365 * d)
    c.globalAlpha = (1 - d * 0.8) * r()
    rect(x, 542 + d * 537, 3 + r() * 32, 1 + d * 4, r() < 0.6 ? '#fff5b4' : '#ffb456')
  }
  c.globalAlpha = 1
  // Fractal coastlines, with separate sunlit edges.
  function ridge(points, rough = 0.16) {
    const out = [points[0]]
    function add(a, b) {
      const dx = b[0] - a[0],
        dy = b[1] - a[1]
      if (Math.hypot(dx, dy) < 4) return out.push(b)
      const mid = [a[0] + dx / 2 + rough * dy * (r() - 0.5), a[1] + dy / 2 + rough * dx * (r() - 0.5)]
      add(a, mid)
      add(mid, b)
    }
    for (let i = 1; i < points.length; i++) add(points[i - 1], points[i])
    return out
  }
  function headland(points, base, ink) {
    const path = ridge(points, 0.24)
    poly(ink, ...path, [points.at(-1)[0], base], [points[0][0], base])
  }
  headland(
    [
      [0, 265],
      [206, 360],
      [395, 393],
      [526, 454],
      [620, 445],
      [732, 523],
      [925, 550],
    ],
    550,
    '#ca8982',
  )
  headland(
    [
      [1920, 175],
      [1620, 235],
      [1390, 380],
      [1230, 465],
      [1060, 490],
      [885, 559],
    ],
    559,
    '#b67e7e',
  )
  headland(
    [
      [0, 250],
      [250, 337],
      [336, 419],
      [427, 424],
      [648, 514],
      [775, 574],
    ],
    574,
    '#865d73',
  )
  headland(
    [
      [1920, 222],
      [1676, 293],
      [1411, 423],
      [1340, 475],
      [1121, 532],
      [1009, 595],
    ],
    595,
    '#855a70',
  )
  headland(
    [
      [0, 288],
      [197, 379],
      [261, 475],
      [371, 487],
      [504, 556],
      [647, 618],
    ],
    618,
    '#534966',
  )
  headland(
    [
      [0, 397],
      [136, 432],
      [222, 589],
      [311, 587],
      [439, 677],
    ],
    677,
    '#293556',
  )
  headland(
    [
      [1919, 400],
      [1670, 435],
      [1473, 559],
      [1390, 618],
    ],
    618,
    '#423854',
  )
  for (const [x, y, k] of [
    [754, 308, 12],
    [792, 275, 16],
    [830, 304, 8],
    [738, 348, 6],
    [969, 402, 8],
    [1203, 323, 10],
    [1234, 330, 6],
  ]) {
    c.save()
    c.translate(x, y)
    c.rotate(r() - 0.5)
    poly(
      '#362639',
      [-k, -k * 0.31],
      [-k * 0.35, -k * 0.24],
      [0, 0],
      [k * 0.6, -0.4 * k],
      [k, -0.34 * k],
      [0, k * 0.24],
    )
    c.restore()
  }
  const cliff = [
    [739, 1080],
    [730, 1006],
    [874, 907],
    [863, 852],
    [962, 749],
    [951, 661],
    [1010, 600],
    [1171, 574],
    [1285, 621],
    [1389, 643],
    [1650, 585],
    [1921, 498],
  ]
  const face = ridge(cliff, 0.23)
  poly(grad(555, H, '#5e3a43', '#312738', '#161b2c'), ...face, [W, H])
  for (const [x, y] of face) {
    const len = 10 + r() * 180,
      w = r() * 45
    poly(
      r() < 0.48 ? '#120f2255' : '#e875403a',
      [x, y],
      [x + w, y + 8],
      [x + w * 0.4 - 48, y + len],
      [x - 24, y + len * 0.6],
    )
  }
  headland(
    [
      [1111, 600],
      [1254, 623],
      [1395, 665],
      [1662, 604],
      [1920, 493],
    ],
    1080,
    '#1b2435',
  )
  // Lantern and keeper's house.
  rect(1115, 547, 91, 44, '#efaa75')
  rect(1165, 547, 41, 44, '#70414a')
  poly('#432533', [1103, 549], [1131, 524], [1202, 524], [1217, 550])
  for (let x = 1127; x < 1202; x += 21) rect(x, 557, 9, 16, '#3e2e3b')
  const tower = c.createLinearGradient(1033, 0, 1118, 0)
  ;['#ffa755', '#ffe9b6', '#e4ac88', '#756172', '#32354e'].forEach((v, i) => tower.addColorStop(i / 4, v))
  poly(tower, [1049, 379], [1102, 379], [1124, 598], [1029, 598])
  poly('#ae3933', [1042, 446], [1109, 446], [1114, 493], [1038, 493])
  poly('#511c2f', [1087, 446], [1109, 446], [1114, 493], [1090, 493])
  rect(1064, 548, 19, 49, '#36283a')
  for (let y = 413; y < 527; y += 49) rect(1072, y, 9, 14, '#392c3f')
  rect(1033, 376, 84, 10, '#282033')
  rect(1049, 329, 53, 43, '#ffc252')
  for (let x = 1049; x <= 1101; x += 13) rect(x, 329, 3, 44, '#301e31')
  rect(1044, 364, 63, 12, '#462334')
  poly('#872d37', [1039, 330], [1076, 296], [1111, 330])
  rect(1074, 274, 3, 25, '#392237')
  for (let x = 1034; x < 1118; x += 10) rect(x, 354, 2, 23, '#1d2131')
  rect(1034, 354, 83, 2, '#262838')
  glow(1066, 345, 70, '#fffebe', '#ffa54e60', '#ffac4400')
  disc(1066, 345, 7, '#fffddf')
  headland(
    [
      [935, 694],
      [1007, 591],
      [1155, 589],
      [1366, 647],
      [1660, 587],
      [1990, 484],
    ],
    740,
    '#392937',
  )
  headland(
    [
      [1920, 471],
      [1500, 650],
      [1170, 658],
      [1003, 755],
      [848, 953],
      [701, 1080],
    ],
    1100,
    '#1c2432',
  )
  for (let i = 0; i < 13000; i++) {
    const x = 900 + r() * 1020,
      y = 580 + r() * 520
    if (y < Math.max(579, 600 + (x - 1050) * 0.2, 640 - (x - 997) * 1.6)) continue
    const l = 2 + r() * (y - 500) * 0.045
    poly(r() < 0.7 ? '#050d2339' : '#d2784146', [x, y], [x + l, y - l * 0.3], [x + l * 1.6, y + l * 0.4])
  }
  for (const [x, y, k] of [
    [1522, 685, 155],
    [1582, 680, 237],
    [1802, 687, 311],
    [1874, 652, 460],
    [540, 1142, 284],
    [352, 1173, 556],
    [244, 1153, 438],
    [133, 1104, 591],
    [14, 1112, 674],
    [675, 1128, 180],
    [1403, 1090, 247],
  ]) {
    const color = '#101d2c'
    rect(x, y - k, 5, k, color)
    for (let i = 0; i < 240; i++) {
      const v = r() * 0.85,
        len = (r() - 0.5) * k * v * 0.65
      poly(color, [x, y - k + k * v], [x + len, y - k + k * v + k * 0.12], [x, y - k + k * v + k * 0.08])
    }
  }
  const track = [
    [1055, 596],
    [1010, 625],
    [1157, 687],
    [994, 772],
    [1174, 898],
    [944, 1080],
  ]
  for (let i = 1; i < track.length; i++) {
    const [x, y] = track[i - 1],
      [u, v] = track[i]
    const b = 2 + (y - 590) * 0.14,
      e = 2 + (v - 590) * 0.14
    poly(
      '#aa6148',
      ...ridge(
        [
          [x - b, y],
          [u - e, v],
        ],
        0.055,
      ),
      ...ridge(
        [
          [u + e, v],
          [x + b, y],
        ],
        0.045,
      ),
    )
    for (let j = 0; j < 20; j++) {
      const a = j / 20
      rect(x + (u - x) * a - b * 0.5, y + (v - y) * a, b * r() * 1.7, 1 + r() * i, '#40213866')
    }
  }
  const film = c.getImageData(0, 0, W, H)
  for (let i = 0; i < film.data.length; i += 4) {
    const noise = (r() - 0.5) * 13
    for (let j = 0; j < 3; j++) film.data[i + j] += noise
  }
  c.putImageData(film, 0, 0)
  return canvas
}

// Separate illustrated front-camera feed. No access to live camera data.
function portraitScene() {
  const panel = document.createElement('canvas')
  panel.width = 1920
  panel.height = 1080
  const p = panel.getContext('2d')
  const base = p.createLinearGradient(0, 0, 1800, 1020)
  ;['#1b214c', '#5a3f9f', '#ba688e', '#392861'].forEach((v, i) => base.addColorStop(i / 3, v))
  p.fillStyle = base
  p.fillRect(0, 0, 1920, 1080)
  function disk(x, y, r, ink) {
    p.fillStyle = ink
    p.beginPath()
    p.arc(x, y, r, 0, Math.PI * 2)
    p.fill()
  }
  function path(ink, d) {
    p.fillStyle = ink
    p.fill(new Path2D(d))
  }
  function line(ink, w, d) {
    p.lineWidth = w
    p.strokeStyle = ink
    p.lineCap = 'round'
    p.stroke(new Path2D(d))
  }
  for (let i = 0; i < 33; i++) {
    const x = (i * 6337) % 1920
    const y = 520 + Math.sin(i * 17) * 270
    const g = p.createRadialGradient(x, y, 0, x, y, 120)
    g.addColorStop(0, '#ffb872a6')
    g.addColorStop(1, '#ff9b8400')
    disk(x, y, 120, g)
    disk(x, y, 8 + ((i * 19) % 58), '#ffdfaf33')
  }
  line('#c4acff88', 12, 'M435 0v1080 M448 0v1080 M1510 0v1080 M1497 0v1080')
  path('#15122a', 'M415 1080 Q450 861 738 817 L825 762 L1109 752 L1200 812 Q1440 870 1511 1080Z')
  path('#6356ae', 'M415 1080 Q450 861 738 817 L825 762 L790 845 Q533 899 510 1080Z')
  path('#ff947f', 'M1511 1080 Q1440 870 1200 812 Q1380 933 1435 1080Z')
  path('#c2645c', 'M844 619 L824 815 Q956 1008 1101 822 L1067 615Z')
  path('#72313c', 'M844 618 L830 785 Q963 887 1089 764 L1067 615Z')
  disk(760, 498, 52, '#d37a73')
  disk(1149, 498, 52, '#ffa06f')
  const skin = p.createLinearGradient(735, 450, 1174, 520)
  ;['#803f64', '#d77065', '#ffa571', '#ffcf91'].forEach((v, i) => skin.addColorStop(i / 3, v))
  path(skin, 'M753 383 Q768 163 967 187 Q1160 170 1165 399 L1133 613 Q1090 754 959 762 Q822 750 780 613Z')
  path(
    '#211b35',
    'M768 494 Q693 380 730 248 Q697 154 829 126 Q875 79 970 123 Q1106 83 1154 199 Q1227 223 1155 471 L1125 386 Q1090 324 1103 267 Q1027 345 936 288 Q805 337 791 303Z',
  )
  path(
    '#49407a',
    'M723 335 Q690 275 749 204 Q766 108 889 115 Q956 67 1043 126 Q883 122 896 170 Q768 174 723 335Z',
  )
  line('#392035', 19, 'M812 417 Q876 385 911 421 M995 418 Q1057 386 1102 416')
  for (const x of [870, 1047]) {
    disk(x, 462, 19, '#2d1731')
    disk(x + 5, 455, 5, '#fff')
    line('#231831', 11, 'M' + (x - 37) + ' 461 q35 -26 72 -4')
  }
  line('#a14a4b', 11, 'M951 467 L929 543 Q942 558 964 551')
  path(
    '#56293c',
    'M772 508 Q822 622 874 606 Q954 575 1032 604 Q1106 617 1150 492 L1138 617 Q1086 778 960 786 Q818 763 778 617Z',
  )
  path(
    '#281c32',
    'M782 586 Q827 671 874 672 Q963 754 1050 666 Q1107 653 1137 582 L1120 665 Q1058 790 958 787 Q832 766 792 659Z',
  )
  path('#fff0dc', 'M876 619 Q958 644 1042 613 Q964 718 876 619Z')
  line('#b99efb', 9, 'M764 823 Q937 1116 1147 823')
  line('#efeaff', 8, 'M736 867 L702 1080 M1181 863 L1218 1080')
  return panel
}
