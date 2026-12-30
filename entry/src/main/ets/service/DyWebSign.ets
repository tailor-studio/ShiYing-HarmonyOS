/*
 * 抖音网页版 x-secsdk-web-signature 签名（纯 ArkTS，无原生依赖）。
 * 算法：md5(uifid_timestamp_A96D855A08C0A9707F8BEF0D9A527E4E_query)
 * 参考公开实现 DYEXWebSign（duongl/Douyin-Video-Downloader）。
 */

const WEBSIGN_SALT: string = 'A96D855A08C0A9707F8BEF0D9A527E4E';

export class DySignedQuery {
  query: string = '';
  signature: string = '';
  expire: string = '';
}

function rotl(x: number, c: number): number {
  return ((x << c) | (x >>> (32 - c))) >>> 0;
}

function hexLE(x: number): string {
  let out: string = '';
  for (let i = 0; i < 4; i++) {
    const b: number = (x >>> (i * 8)) & 0xff;
    out += (b < 16 ? '0' : '') + b.toString(16);
  }
  return out;
}

const MD5_S: number[] = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
];

function md5K(): number[] {
  const k: number[] = [];
  for (let i = 0; i < 64; i++) {
    k.push(Math.floor(Math.abs(Math.sin(i + 1)) * 4294967296) >>> 0);
  }
  return k;
}

const MD5_K: number[] = md5K();

/** UTF-8 编码后计算 MD5，返回 32 位小写十六进制 */
export function md5Hex(input: string): string {
  const bytes: number[] = [];
  for (let i = 0; i < input.length; i++) {
    let c: number = input.charCodeAt(i);
    if (c < 0x80) {
      bytes.push(c);
    } else if (c < 0x800) {
      bytes.push(0xc0 | (c >> 6));
      bytes.push(0x80 | (c & 0x3f));
    } else if (c >= 0xd800 && c <= 0xdbff && i + 1 < input.length) {
      const c2: number = input.charCodeAt(i + 1);
      const cp: number = 0x10000 + ((c & 0x3ff) << 10) + (c2 & 0x3ff);
      i++;
      bytes.push(0xf0 | (cp >> 18));
      bytes.push(0x80 | ((cp >> 12) & 0x3f));
      bytes.push(0x80 | ((cp >> 6) & 0x3f));
      bytes.push(0x80 | (cp & 0x3f));
    } else {
      bytes.push(0xe0 | (c >> 12));
      bytes.push(0x80 | ((c >> 6) & 0x3f));
      bytes.push(0x80 | (c & 0x3f));
    }
  }
  const bitLen: number = bytes.length * 8;
  bytes.push(0x80);
  while (bytes.length % 64 !== 56) {
    bytes.push(0);
  }
  bytes.push(bitLen & 0xff, (bitLen >>> 8) & 0xff, (bitLen >>> 16) & 0xff, (bitLen >>> 24) & 0xff, 0, 0, 0, 0);

  let a0: number = 0x67452301;
  let b0: number = 0xefcdab89;
  let c0: number = 0x98badcfe;
  let d0: number = 0x10325476;

  for (let off = 0; off < bytes.length; off += 64) {
    const m: number[] = [];
    for (let j = 0; j < 16; j++) {
      const p: number = off + j * 4;
      m.push((bytes[p] | (bytes[p + 1] << 8) | (bytes[p + 2] << 16) | (bytes[p + 3] << 24)) >>> 0);
    }
    let A: number = a0;
    let B: number = b0;
    let C: number = c0;
    let D: number = d0;
    for (let i = 0; i < 64; i++) {
      let f: number = 0;
      let g: number = 0;
      if (i < 16) {
        f = (B & C) | ((~B) & D);
        g = i;
      } else if (i < 32) {
        f = (D & B) | ((~D) & C);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = B ^ C ^ D;
        g = (3 * i + 5) % 16;
      } else {
        f = C ^ (B | (~D));
        g = (7 * i) % 16;
      }
      f = (f + A + MD5_K[i] + m[g]) >>> 0;
      const tmp: number = D;
      D = C;
      C = B;
      B = (B + rotl(f, MD5_S[i])) >>> 0;
      A = tmp;
    }
    a0 = (a0 + A) >>> 0;
    b0 = (b0 + B) >>> 0;
    c0 = (c0 + C) >>> 0;
    d0 = (d0 + D) >>> 0;
  }
  return hexLE(a0) + hexLE(b0) + hexLE(c0) + hexLE(d0);
}

/** 对应 JS encodeURIComponent，并额外转义 ! ~ ' ( ) */
export function dyEncodePairValue(s: string): string {
  let e: string = encodeURIComponent(s);
  e = e.split('!').join('%21');
  e = e.split('~').join('%7E');
  e = e.split("'").join('%27');
  e = e.split('(').join('%28');
  e = e.split(')').join('%29');
  return e;
}

/**
 * 生成带 x-secsdk-web-signature 的详情接口 query。
 * 注意签名原文里的 query 必须与最终发送的 query（不含 x-secsdk-web-signature）逐字节一致。
 */
export function signDouyinWebQuery(awemeId: string, uifid: string, fp: string, nowMs: number): DySignedQuery {
  const stamp: string = Math.floor(nowMs / 1000).toString();
  const pairs: string[][] = [
    ['aweme_id', awemeId],
    ['aid', '6383'],
    ['device_platform', 'webapp'],
    ['version_code', '190500'],
    ['version_name', '19.5.0'],
    ['verifyFp', fp],
    ['fp', fp],
    ['uifid', uifid],
    ['timestamp', stamp]
  ];
  const encoded: string[] = [];
  for (let i = 0; i < pairs.length; i++) {
    encoded.push(dyEncodePairValue(pairs[i][0]) + '=' + dyEncodePairValue(pairs[i][1]));
  }
  const query: string = encoded.join('&');
  const sig: string = md5Hex(uifid + '_' + stamp + '_' + WEBSIGN_SALT + '_' + query);
  const res: DySignedQuery = new DySignedQuery();
  res.query = query + '&x-secsdk-web-signature=' + sig;
  res.signature = sig;
  res.expire = stamp;
  return res;
}