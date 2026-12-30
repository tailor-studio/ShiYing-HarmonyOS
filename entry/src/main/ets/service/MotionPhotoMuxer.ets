import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Logger } from '../common/Logger';

/**
 * 动态照片（Motion Photo）合成，逐行对应安卓版 MotionPhotoMuxer.kt。
 *
 * 格式（小米相册可识别，兼容 Google MicroVideo V1 与 MiCamera 命名空间）：
 *   1. JPEG 主图，XMP 里写入 GCamera:MicroVideo* 标记
 *   2. 文件末尾原样追加 MP4 字节
 *   3. MicroVideoOffset = 从文件末尾往回数到 MP4 起点的字节数
 *
 * 注意：主图必须是真 JPEG（FFD8 开头）。抖音 CDN 有时对 .jpg 后缀仍回 webp，
 * 那种情况调用方要跳过合成，否则会拼出一个相册打不开的文件。
 */

const XMP_HEADER: string = 'http://ns.adobe.com/xap/1.0/\u0000';

function buildXmpPacket(mp4Size: number): string {
  return '<?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>\n' +
    '<x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 5.4-c0 85.0">\n' +
    ' <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\n' +
    '  <rdf:Description rdf:about=""\n' +
    '    xmlns:GCamera="http://ns.google.com/photos/1.0/camera/"\n' +
    '    xmlns:MiCamera="http://ns.xiaomi.com/photos/1.0/camera/"\n' +
    '   GCamera:MicroVideo="1"\n' +
    '   GCamera:MicroVideoVersion="1"\n' +
    '   GCamera:MicroVideoOffset="' + mp4Size.toString() + '"\n' +
    '   GCamera:MicroVideoPresentationTimestampUs="1500000"\n' +
    '   MiCamera:XMPMeta="1"/>\n' +
    ' </rdf:RDF>\n' +
    '</x:xmpmeta>\n' +
    '<?xpacket end="w"?>';
}

/** XMP APP1 段：FFE1 + 2字节长度 + "http://ns.adobe.com/xap/1.0/\0" + 包体 */
function buildXmpApp1(mp4Size: number): Uint8Array {
  const encoder: util.TextEncoder = new util.TextEncoder();
  const headerBytes: Uint8Array = encoder.encodeInto(XMP_HEADER);
  const packetBytes: Uint8Array = encoder.encodeInto(buildXmpPacket(mp4Size));
  const segmentLen: number = 2 + headerBytes.length + packetBytes.length;
  const app1: Uint8Array = new Uint8Array(2 + segmentLen);
  app1[0] = 0xFF;
  app1[1] = 0xE1;
  app1[2] = (segmentLen >> 8) & 0xFF;
  app1[3] = segmentLen & 0xFF;
  app1.set(headerBytes, 4);
  app1.set(packetBytes, 4 + headerBytes.length);
  return app1;
}

function concatChunks(chunks: Uint8Array[]): Uint8Array {
  let total: number = 0;
  for (let i = 0; i < chunks.length; i++) {
    total += chunks[i].length;
  }
  const out: Uint8Array = new Uint8Array(total);
  let offset: number = 0;
  for (let i = 0; i < chunks.length; i++) {
    out.set(chunks[i], offset);
    offset += chunks[i].length;
  }
  return out;
}

/**
 * 合成动态照片：去掉原 JPEG 里已有的 XMP APP1 段，在 SOI 后插入新 XMP，
 * 再把 MP4 原样追加到末尾。
 */
export function muxMotionPhoto(jpeg: Uint8Array, mp4: Uint8Array): Uint8Array {
  const app1: Uint8Array = buildXmpApp1(mp4.length);
  const chunks: Uint8Array[] = [];
  // SOI
  chunks.push(jpeg.subarray(0, 2));
  chunks.push(app1);

  let restStart: number = -1;
  let i: number = 2;
  while (i + 1 < jpeg.length) {
    if (jpeg[i] !== 0xFF) {
      restStart = i;
      break;
    }
    const marker: number = jpeg[i + 1];
    // SOS：之后是压缩数据，原样写到底
    if (marker === 0xDA) {
      restStart = i;
      break;
    }
    if (marker === 0xD9) {
      chunks.push(jpeg.subarray(i, i + 2));
      i += 2;
      continue;
    }
    // RSTn / SOI / TEM 没有长度字段
    if ((marker >= 0xD0 && marker <= 0xD8) || marker === 0x01) {
      chunks.push(jpeg.subarray(i, i + 2));
      i += 2;
      continue;
    }
    if (i + 3 >= jpeg.length) {
      restStart = i;
      break;
    }
    const segLen: number = (jpeg[i + 2] << 8) | jpeg[i + 3];
    if (segLen < 2 || i + 2 + segLen > jpeg.length) {
      restStart = i;
      break;
    }
    // 已有 XMP（APP1 + "http:"）丢掉，其余段保留
    const isXmp: boolean = marker === 0xE1 && i + 9 < jpeg.length &&
      jpeg[i + 4] === 0x68 && jpeg[i + 5] === 0x74 && jpeg[i + 6] === 0x74 &&
      jpeg[i + 7] === 0x70 && jpeg[i + 8] === 0x3A && jpeg[i + 9] === 0x2F;
    if (!isXmp) {
      chunks.push(jpeg.subarray(i, i + 2 + segLen));
    }
    i += 2 + segLen;
  }
  if (restStart >= 0 && restStart < jpeg.length) {
    chunks.push(jpeg.subarray(restStart));
  }
  chunks.push(mp4);
  return concatChunks(chunks);
}

export function readFileBytes(path: string): Uint8Array {
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const stat: fs.Stat = fs.statSync(path);
    const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
    fs.readSync(file.fd, buffer);
    return new Uint8Array(buffer);
  } finally {
    fs.closeSync(file);
  }
}

export function writeFileBytes(path: string, data: Uint8Array): void {
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, data.buffer);
  } finally {
    fs.closeSync(file);
  }
}

export function isJpeg(bytes: Uint8Array): boolean {
  return bytes.length > 3 && bytes[0] === 0xFF && bytes[1] === 0xD8 && bytes[2] === 0xFF;
}

/**
 * 文件级合成：读静图 + 实况 MP4，写出合成后的 .jpg。
 * 主图不是真 JPEG（比如 CDN 回了 webp）或 MP4 太小时返回 false，由调用方保留两个独立文件。
 */
export function muxFiles(jpegPath: string, mp4Path: string, outPath: string): boolean {
  try {
    const jpeg: Uint8Array = readFileBytes(jpegPath);
    if (!isJpeg(jpeg)) {
      Logger.log('mux', '主图不是 JPEG，跳过合成');
      return false;
    }
    const mp4: Uint8Array = readFileBytes(mp4Path);
    if (mp4.length < 1024) {
      Logger.log('mux', '实况视频过小，跳过合成');
      return false;
    }
    const out: Uint8Array = muxMotionPhoto(jpeg, mp4);
    writeFileBytes(outPath, out);
    Logger.log('mux', '动态照片合成: 图 ' + jpeg.length + 'B + 视频 ' + mp4.length + 'B → ' + out.length + 'B');
    return true;
  } catch (e) {
    Logger.log('mux', '合成异常: ' + JSON.stringify(e));
    return false;
  }
}