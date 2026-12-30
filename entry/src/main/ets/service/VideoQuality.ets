/**
 * 清晰度处理，对应安卓版 VideoQuality.kt。
 *
 * 抖音 web 接口的清晰度由播放地址里的 ratio 参数决定，最高只到 1080p；
 * playwm 是带水印路径，play 才是无水印。
 */

export const QUALITY_LADDER: string[] = ['1080p', '720p', '540p'];
export const BEST_QUALITY_LABEL: string = '1080P';

/** 只去水印、不动 ratio：「跟随抖音」档用 */
export function dewatermark(url: string): string {
  const noPath: string = url.replace(/\/playwm\//g, '/play/').replace(/\/playwm\?/g, '/play?');
  let s: string = noPath.replace(new RegExp('[?&]watermark=[01](?=&|$)', 'g'), '');
  s = s.replace('?&', '?').replace(new RegExp('[?&]$'), '');
  if (s !== noPath && !s.includes('?') && s.includes('&')) {
    s = s.replace('&', '?');
  }
  return s;
}

/** 规范化播放地址：去水印 + 把 ratio 设成目标档位 */
export function rewriteQuality(url: string, target: string): string {
  let u: string = dewatermark(url);
  const ratioRe: RegExp = new RegExp('[?&]ratio=[^&]*');
  if (ratioRe.test(u)) {
    u = u.replace(new RegExp('([?&])ratio=[^&]*', 'g'), '$1ratio=' + target);
  } else {
    u = u + (u.includes('?') ? '&' : '?') + 'ratio=' + target;
  }
  return u;
}

/** 某档保存画质的降级序列（ratio 值，高→低）；auto 返回空 = 不改 ratio */
export function ladderFor(qualityKey: string): string[] {
  if (qualityKey === 'auto') {
    return [];
  }
  if (qualityKey === 'max' || qualityKey === '1080') {
    return ['1080p', '720p', '540p'];
  }
  if (qualityKey === '720') {
    return ['720p', '540p', '480p'];
  }
  if (qualityKey === '480') {
    return ['480p', '360p'];
  }
  return ['1080p', '720p', '540p'];
}

/** 旧调用点：默认 1080 阶梯 */
export function buildCandidates(url: string): string[] {
  return buildCandidatesFor(url, 'max');
}

/** 按保存画质生成候选地址（高清在前） */
export function buildCandidatesFor(url: string, qualityKey: string): string[] {
  const list: string[] = [];
  if (url.length === 0) {
    return list;
  }
  const ladder: string[] = ladderFor(qualityKey);
  if (ladder.length === 0) {
    list.push(dewatermark(url));
    return list;
  }
  for (let i = 0; i < ladder.length; i++) {
    const u: string = rewriteQuality(url, ladder[i]);
    if (!list.includes(u)) {
      list.push(u);
    }
  }
  return list;
}