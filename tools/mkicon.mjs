import { deflateSync } from 'node:zlib';
import { writeFileSync } from 'node:fs';

const S = 1024;
const SS = 2; // 超采样倍数
const px = Buffer.alloc(S * S * 4);

const clamp = (v, a = 0, b = 1) => (v < a ? a : v > b ? b : v);

// 圆角矩形 SDF（中心在原点）
function sdRoundBox(px_, py_, halfW, halfH, r) {
  const qx = Math.abs(px_) - halfW + r;
  const qy = Math.abs(py_) - halfH + r;
  const ax = Math.max(qx, 0);
  const ay = Math.max(qy, 0);
  return Math.sqrt(ax * ax + ay * ay) + Math.min(Math.max(qx, qy), 0) - r;
}

// 线段 SDF
function sdSegment(px_, py_, ax, ay, bx, by) {
  const abx = bx - ax, aby = by - ay;
  const apx = px_ - ax, apy = py_ - ay;
  const t = clamp((apx * abx + apy * aby) / (abx * abx + aby * aby));
  const dx = apx - abx * t, dy = apy - aby * t;
  return Math.sqrt(dx * dx + dy * dy);
}

const CX = S / 2, CY = S / 2;
// 画面框：中心 (512, 584)，半宽 300，半高 300，圆角 150，线宽 68
const FRAME_CX = 512, FRAME_CY = 584;
const HALF_W = 292, HALF_H = 292, ROUND = 150, LINE_W = 68;
// 斜杠
const A = [300, 772], B = [726, 362];
const STROKE = 36;

for (let y = 0; y < S; y++) {
  for (let x = 0; x < S; x++) {
    let cover = 0;
    for (let sy = 0; sy < SS; sy++) {
      for (let sx = 0; sx < SS; sx++) {
        const ux = x + (sx + 0.5) / SS;
        const uy = y + (sy + 0.5) / SS;
        // 框描边
        const dFrame = Math.abs(sdRoundBox(ux - FRAME_CX, uy - FRAME_CY, HALF_W, HALF_H, ROUND)) - LINE_W / 2;
        const inFrame = dFrame < 0;
        // 斜杠
        const dLine = sdSegment(ux, uy, A[0], A[1], B[0], B[1]) - STROKE;
        const inLine = dLine < 0;
        // 圆头
        const dCapA = Math.hypot(ux - A[0], uy - A[1]) - STROKE;
        const dCapB = Math.hypot(ux - B[0], uy - B[1]) - STROKE;
        const inWhite = inFrame || inLine || dCapA < 0 || dCapB < 0;
        if (inWhite) cover += 1;
      }
    }
    cover /= SS * SS;

    // 底色：系统蓝，轻微垂直渐变让图标不发糊
    const t = clamp(y / (S - 1));
    const R = 10 + (0 - 10) * t * 0.18;
    const G = 132 + (110 - 132) * t * 0.18;
    const Bl = 255 + (245 - 255) * t * 0.18;

    const i = (y * S + x) * 4;
    px[i] = (R * (1 - cover) + 255 * cover) | 0;
    px[i + 1] = (G * (1 - cover) + 255 * cover) | 0;
    px[i + 2] = (Bl * (1 - cover) + 255 * cover) | 0;
    px[i + 3] = 255;
  }
}

const raw = Buffer.alloc(S * (S * 4 + 1));
for (let y = 0; y < S; y++) {
  raw[y * (S * 4 + 1)] = 0;
  px.copy(raw, y * (S * 4 + 1) + 1, y * S * 4, (y + 1) * S * 4);
}

function crc32(buf) {
  let c, crc = 0xffffffff;
  for (let n = 0; n < buf.length; n++) {
    c = (crc ^ buf[n]) & 0xff;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crc = (crc >>> 8) ^ c;
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const t = Buffer.from(type, 'ascii');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([t, data])));
  return Buffer.concat([len, t, data, crc]);
}

const ihdr = Buffer.alloc(13);
ihdr.writeUInt32BE(S, 0); ihdr.writeUInt32BE(S, 4);
ihdr[8] = 8; ihdr[9] = 6;

const png = Buffer.concat([
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
  chunk('IHDR', ihdr),
  chunk('IDAT', deflateSync(raw, { level: 9 })),
  chunk('IEND', Buffer.alloc(0))
]);
writeFileSync(process.argv[2] || 'icon1024.png', png);
console.log('icon:', png.length, 'bytes');