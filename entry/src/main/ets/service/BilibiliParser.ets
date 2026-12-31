import { http } from '@kit.NetworkKit';
import { BiliEpisode, ContentInfo, ContentType } from '../model/Models';
import { httpRequest, HttpResult } from './HttpClient';
import { LogStore } from '../common/LogStore';

interface BiliOwner {
  mid?: number | null;
  name?: string | null;
}

interface BiliDimension {
  width?: number | null;
  height?: number | null;
}

interface BiliStat {
  like?: number | null;
  reply?: number | null;
  share?: number | null;
}

interface BiliPage {
  cid?: number | null;
  page?: number | null;
  part?: string | null;
  duration?: number | null;
  dimension?: BiliDimension | null;
}

interface BiliArc {
  pic?: string | null;
  duration?: number | null;
  title?: string | null;
  dimension?: BiliDimension | null;
}

interface BiliUgcEpisode {
  bvid?: string | null;
  cid?: number | null;
  aid?: number | null;
  title?: string | null;
  arc?: BiliArc | null;
  pages?: BiliPage[] | null;
}

interface BiliUgcSection {
  title?: string | null;
  episodes?: BiliUgcEpisode[] | null;
}

interface BiliUgcSeason {
  id?: number | null;
  title?: string | null;
  ep_count?: number | null;
  mid?: number | null;
  season_type?: number | null;
  sections?: BiliUgcSection[] | null;
}

interface BiliData {
  bvid?: string | null;
  aid?: number | null;
  cid?: number | null;
  title?: string | null;
  pic?: string | null;
  duration?: number | null;
  owner?: BiliOwner | null;
  dimension?: BiliDimension | null;
  stat?: BiliStat | null;
  pages?: BiliPage[] | null;
  ugc_season?: BiliUgcSeason | null;
}

interface BiliViewResp {
  code?: number | null;
  message?: string | null;
  data?: BiliData | null;
}

interface BiliDurl {
  url?: string | null;
  backup_url?: string[] | null;
}

interface BiliDashAudio {
  baseUrl?: string | null;
  base_url?: string | null;
  backupUrl?: string[] | null;
  backup_url?: string[] | null;
  bandwidth?: number | null;
  codecs?: string | null;
}

interface BiliDash {
  audio?: BiliDashAudio[] | null;
}

interface BiliPlayData {
  durl?: BiliDurl[] | null;
  dash?: BiliDash | null;
  quality?: number | null;
}

interface BiliPlayResp {
  code?: number | null;
  message?: string | null;
  data?: BiliPlayData | null;
}

const BILI_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36';

function biliHeaders(): Record<string, string> {
  const h: Record<string, string> = {
    'User-Agent': BILI_UA,
    'Referer': 'https://www.bilibili.com/',
    'Origin': 'https://www.bilibili.com',
    'Accept': 'application/json, text/plain, */*',
    'Accept-Language': 'zh-CN,zh;q=0.9',
    'Accept-Encoding': 'identity'
  };
  return h;
}

/**
 * B 站解析器：
 *  - 支持 BV 号、av 号、bilibili.com/video 长链、b23.tv / bili2233.cn 短链、整段分享文案；
 *  - view 接口取标题/作者/封面/CID；
 *  - playurl（fnval=0）取音视频合流的 MP4（画面 + 声音）；
 *  - playurl（fnval=16）取 DASH 里的最高码率 AAC 音频，直接保存为 .m4a。
 */
export class BilibiliParser {
  private static linkRe: RegExp =
    new RegExp('https?://(?:www\\.|m\\.)?(?:bilibili\\.com|b23\\.tv|bili2233\\.cn)[^\\s\\u4e00-\\u9fff]*', 'g');

  private static bvRe: RegExp = new RegExp('BV[0-9A-Za-z]{10}');

  private static avRe: RegExp = new RegExp('(?:^|[^A-Za-z0-9])av(\\d{5,})', 'i');

  static looksLikeBili(text: string): boolean {
    const t: string = text.toLowerCase();
    if (t.indexOf('bilibili.com') >= 0 || t.indexOf('b23.tv') >= 0 || t.indexOf('bili2233.cn') >= 0) {
      return true;
    }
    if (BilibiliParser.bvRe.test(text)) {
      return true;
    }
    return BilibiliParser.avRe.test(text);
  }

  static extractLinks(text: string): string[] {
    const out: string[] = [];
    const re: RegExp = new RegExp(BilibiliParser.linkRe.source, 'g');
    let m: RegExpExecArray | null = re.exec(text);
    while (m !== null) {
      if (m[0].length > 0 && !out.includes(m[0])) {
        out.push(m[0]);
      }
      m = re.exec(text);
    }
    return out;
  }

  static extractBvid(text: string): string {
    const m: RegExpExecArray | null = new RegExp(BilibiliParser.bvRe.source).exec(text);
    return m !== null ? m[0] : '';
  }

  private async resolveShortLink(url: string): Promise<string> {
    if (!url.includes('b23.tv') && !url.includes('bili2233.cn')) {
      return '';
    }
    const h: Record<string, string> = {
      'User-Agent': BILI_UA,
      'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9',
      'Accept-Encoding': 'identity'
    };
    const r: HttpResult = await httpRequest(url, http.RequestMethod.GET, h, '', 10);
    const bv: string = BilibiliParser.extractBvid(r.body);
    if (bv.length > 0) {
      LogStore.i('bili', '短链落地识别到 ' + bv);
    }
    return bv;
  }

  private async fetchView(query: string, input: string): Promise<BiliData | null> {
    const url: string = 'https://api.bilibili.com/x/web-interface/view?' + query;
    const r: HttpResult = await httpRequest(url, http.RequestMethod.GET, biliHeaders(), '', 5);
    LogStore.i('bili', 'view code=' + r.code + ' len=' + r.body.length);
    if (r.code !== 200 || r.body.length === 0) {
      return null;
    }
    try {
      const obj: BiliViewResp = JSON.parse(r.body) as BiliViewResp;
      if (obj.code === undefined || obj.code === null || obj.code !== 0 ||
        obj.data === undefined || obj.data === null) {
        LogStore.w('bili', 'view 失败 code=' + (obj.code ?? -1) + ' msg=' + (obj.message ?? ''));
        return null;
      }
      return obj.data;
    } catch (e) {
      LogStore.w('bili', 'view JSON 解析失败');
      return null;
    }
  }

  private async fetchPlay(bvid: string, cid: number, qn: number, dash: boolean): Promise<BiliPlayData | null> {
    const fnval: number = dash ? 16 : 0;
    const url: string = 'https://api.bilibili.com/x/player/playurl?bvid=' + encodeURIComponent(bvid) +
      '&cid=' + cid + '&qn=' + qn + '&fnval=' + fnval + '&fnver=0&fourk=1';
    const r: HttpResult = await httpRequest(url, http.RequestMethod.GET, biliHeaders(), '', 5);
    if (r.code !== 200 || r.body.length === 0) {
      LogStore.w('bili', 'playurl 请求失败 code=' + r.code);
      return null;
    }
    try {
      const obj: BiliPlayResp = JSON.parse(r.body) as BiliPlayResp;
      if (obj.code === undefined || obj.code === null || obj.code !== 0 ||
        obj.data === undefined || obj.data === null) {
        LogStore.w('bili', 'playurl 失败 code=' + (obj.code ?? -1) + ' msg=' + (obj.message ?? ''));
        return null;
      }
      return obj.data;
    } catch (e) {
      LogStore.w('bili', 'playurl JSON 解析失败');
      return null;
    }
  }

  /** 输入任意 B 站分享文本/链接/BV 号 → ContentInfo */
  async getContentInfo(input: string, qualityKey: string): Promise<ContentInfo | null> {
    const raw: string = input.trim();
    if (raw.length === 0) {
      return null;
    }
    let bvid: string = BilibiliParser.extractBvid(raw);
    let awemeId: string = '';
    let query: string = '';
    if (bvid.length > 0) {
      query = 'bvid=' + encodeURIComponent(bvid);
    } else {
      const av: RegExpExecArray | null = new RegExp(BilibiliParser.avRe.source, 'i').exec(raw);
      if (av !== null) {
        query = 'aid=' + av[1];
      } else {
        bvid = await this.resolveShortLink(raw);
        if (bvid.length > 0) {
          query = 'bvid=' + encodeURIComponent(bvid);
        }
      }
    }
    if (query.length === 0) {
      LogStore.w('bili', '未识别到 BV 号');
      return null;
    }
    const data: BiliData | null = await this.fetchView(query, raw);
    if (data === null) {
      return null;
    }
    let canonical: string = (data.bvid !== undefined && data.bvid !== null) ? data.bvid : bvid;
    if (canonical.length === 0) {
      canonical = 'bili' + (data.aid ?? Date.now());
    }
    let cid: number = (data.cid !== undefined && data.cid !== null) ? data.cid : 0;
    if (cid <= 0 && data.pages !== undefined && data.pages !== null && data.pages.length > 0) {
      const p: BiliPage = data.pages[0];
      if (p.cid !== undefined && p.cid !== null) {
        cid = p.cid;
      }
    }
    if (cid <= 0) {
      LogStore.w('bili', '没有 cid，无法取播放地址');
      return null;
    }

    const info: ContentInfo = new ContentInfo();
    info.platform = 'bilibili';
    info.id = canonical;
    info.title = (data.title !== undefined && data.title !== null && data.title.length > 0) ? data.title : 'B站视频';
    info.author = '未知UP主';
    if (data.owner !== undefined && data.owner !== null &&
      data.owner.name !== undefined && data.owner.name !== null && data.owner.name.length > 0) {
      info.author = data.owner.name;
    }
    info.coverUrl = (data.pic !== undefined && data.pic !== null) ? data.pic.replace('http://', 'https://') : '';
    info.duration = (data.duration !== undefined && data.duration !== null) ? data.duration : 0;
    if (data.dimension !== undefined && data.dimension !== null) {
      info.width = (data.dimension.width !== undefined && data.dimension.width !== null) ? data.dimension.width : 0;
      info.height = (data.dimension.height !== undefined && data.dimension.height !== null) ? data.dimension.height : 0;
    }
    if (data.stat !== undefined && data.stat !== null) {
      info.diggCount = (data.stat.like !== undefined && data.stat.like !== null) ? data.stat.like : 0;
      info.commentCount = (data.stat.reply !== undefined && data.stat.reply !== null) ? data.stat.reply : 0;
      info.shareCount = (data.stat.share !== undefined && data.stat.share !== null) ? data.stat.share : 0;
    }

    // 合集（ugc_season）优先；没有合集时把多 P 视频的 pages 当作分P列表
    this.fillCollection(info, data, canonical, cid);

    const ok: boolean = await this.attachPlayUrls(info, canonical, cid, qualityKey);
    if (!ok) {
      return null;
    }
    return info;
  }

  /** 把 view 接口里的合集 / 分P 信息写入 info.collection* */
  private fillCollection(info: ContentInfo, data: BiliData, canonical: string, cid: number): void {
    const season: BiliUgcSeason | null | undefined = data.ugc_season;
    if (season !== undefined && season !== null && season.sections !== undefined && season.sections !== null &&
      this.isOwnerSeason(season, data)) {
      const items: BiliEpisode[] = [];
      for (let s = 0; s < season.sections.length; s++) {
        const sec: BiliUgcSection = season.sections[s];
        if (sec.episodes === undefined || sec.episodes === null) {
          continue;
        }
        for (let i = 0; i < sec.episodes.length; i++) {
          const raw: BiliUgcEpisode = sec.episodes[i];
          const bv: string = (raw.bvid !== undefined && raw.bvid !== null) ? raw.bvid : '';
          const epCid: number = (raw.cid !== undefined && raw.cid !== null) ? raw.cid : 0;
          if (bv.length === 0 || epCid <= 0) {
            continue;
          }
          const ep: BiliEpisode = new BiliEpisode();
          ep.bvid = bv;
          ep.cid = epCid;
          let t: string = (raw.title !== undefined && raw.title !== null) ? raw.title : '';
          if (raw.arc !== undefined && raw.arc !== null) {
            if (t.length === 0 && raw.arc.title !== undefined && raw.arc.title !== null) {
              t = raw.arc.title;
            }
            if (raw.arc.pic !== undefined && raw.arc.pic !== null) {
              ep.coverUrl = raw.arc.pic.replace('http://', 'https://');
            }
            if (raw.arc.duration !== undefined && raw.arc.duration !== null) {
              ep.duration = raw.arc.duration;
            }
            if (raw.arc.dimension !== undefined && raw.arc.dimension !== null) {
              ep.width = raw.arc.dimension.width ?? 0;
              ep.height = raw.arc.dimension.height ?? 0;
            }
          }
          ep.title = t.length > 0 ? t : ('第 ' + (items.length + 1) + ' 集');
          items.push(ep);
        }
      }
      if (items.length > 1) {
        info.collectionKind = '合集';
        info.collectionTitle = (season.title !== undefined && season.title !== null && season.title.length > 0)
          ? season.title : '合集';
        info.collectionItems = items;
        info.collectionCurrent = this.indexOfEpisode(items, canonical, cid);
        LogStore.i('bili', '识别到合集「' + info.collectionTitle + '」共 ' + items.length + ' 集');
        return;
      }
    }
    // 分P：pages 多于 1 个时按分P 处理
    if (data.pages !== undefined && data.pages !== null && data.pages.length > 1) {
      const items: BiliEpisode[] = [];
      for (let i = 0; i < data.pages.length; i++) {
        const p: BiliPage = data.pages[i];
        const pCid: number = (p.cid !== undefined && p.cid !== null) ? p.cid : 0;
        if (pCid <= 0) {
          continue;
        }
        const ep: BiliEpisode = new BiliEpisode();
        ep.bvid = canonical;
        ep.cid = pCid;
        const part: string = (p.part !== undefined && p.part !== null) ? p.part.trim() : '';
        ep.title = part.length > 0 ? ('P' + (i + 1) + ' ' + part) : ('P' + (i + 1));
        ep.coverUrl = info.coverUrl;
        ep.duration = (p.duration !== undefined && p.duration !== null) ? p.duration : 0;
        if (p.dimension !== undefined && p.dimension !== null) {
          ep.width = p.dimension.width ?? 0;
          ep.height = p.dimension.height ?? 0;
        }
        items.push(ep);
      }
      if (items.length > 1) {
        info.collectionKind = '分P';
        info.collectionTitle = info.title;
        info.collectionItems = items;
        info.collectionCurrent = this.indexOfEpisode(items, canonical, cid);
        LogStore.i('bili', '识别到分P 视频共 ' + items.length + ' P');
      }
    }
  }

  /**
   * 只认 UP 主自己建的真实合集；像「bilibili入站必刷」这类官方活动合集的 mid 与 UP 主不一致，忽略。
   */
  private isOwnerSeason(season: BiliUgcSeason, data: BiliData): boolean {
    const ownerMid: number = (data.owner !== undefined && data.owner !== null &&
      data.owner.mid !== undefined && data.owner.mid !== null) ? data.owner.mid : 0;
    const seasonMid: number = (season.mid !== undefined && season.mid !== null) ? season.mid : 0;
    if (season.season_type !== undefined && season.season_type !== null && season.season_type === 0 &&
      ownerMid > 0 && seasonMid > 0 && seasonMid !== ownerMid) {
      LogStore.i('bili', '忽略官方活动合集「' + (season.title ?? '') + '」');
      return false;
    }
    if (ownerMid > 0 && seasonMid > 0 && seasonMid !== ownerMid) {
      return false;
    }
    return true;
  }

  private indexOfEpisode(items: BiliEpisode[], bvid: string, cid: number): number {
    for (let i = 0; i < items.length; i++) {
      if (cid > 0 && items[i].cid === cid) {
        return i;
      }
    }
    for (let i = 0; i < items.length; i++) {
      if (items[i].bvid === bvid) {
        return i;
      }
    }
    return -1;
  }

  private qnOf(qualityKey: string): number {
    if (qualityKey === '480') {
      return 32;
    }
    if (qualityKey === '720') {
      return 64;
    }
    if (qualityKey === 'auto') {
      return 64;
    }
    return 80;
  }

  /**
   * 取某个分集的完整播放信息（供合集 / 分P 批量下载时按需解析）。
   * 已知 bvid + cid 时只请求 playurl，不再请求 view。
   */
  async getEpisodeContent(ep: BiliEpisode, author: string, qualityKey: string): Promise<ContentInfo | null> {
    let bvid: string = ep.bvid;
    let cid: number = ep.cid;
    if (bvid.length === 0) {
      return null;
    }
    if (cid <= 0) {
      const data: BiliData | null = await this.fetchView('bvid=' + encodeURIComponent(bvid), '');
      if (data === null) {
        return null;
      }
      if (data.cid !== undefined && data.cid !== null && data.cid > 0) {
        cid = data.cid;
      } else if (data.pages !== undefined && data.pages !== null && data.pages.length > 0 &&
        data.pages[0].cid !== undefined && data.pages[0].cid !== null) {
        cid = data.pages[0].cid;
      }
    }
    if (cid <= 0) {
      LogStore.w('bili', '分集没有 cid：' + bvid);
      return null;
    }
    const info: ContentInfo = new ContentInfo();
    info.platform = 'bilibili';
    info.id = bvid;
    info.title = ep.title.length > 0 ? ep.title : 'B站视频';
    info.author = author.length > 0 ? author : '未知UP主';
    info.coverUrl = ep.coverUrl;
    info.duration = ep.duration;
    info.width = ep.width;
    info.height = ep.height;
    info.type = ContentType.VIDEO;
    const ok: boolean = await this.attachPlayUrls(info, bvid, cid, qualityKey);
    return ok ? info : null;
  }

  /** 取合流 MP4 与 DASH 音频地址写入 info；拿不到可用视频流返回 false */
  private async attachPlayUrls(info: ContentInfo, bvid: string, cid: number, qualityKey: string): Promise<boolean> {
    const qn: number = this.qnOf(qualityKey);
    // 音视频合流 MP4（B 站未登录一般最高 480P/720P，实际以接口返回为准）
    const videoData: BiliPlayData | null = await this.fetchPlay(bvid, cid, qn, false);
    const candidates: string[] = [];
    if (videoData !== null && videoData.durl !== undefined && videoData.durl !== null) {
      for (let i = 0; i < videoData.durl.length; i++) {
        const d: BiliDurl = videoData.durl[i];
        if (d.url !== undefined && d.url !== null && d.url.length > 8) {
          const u: string = d.url.startsWith('http') ? d.url : ('https:' + d.url);
          if (!candidates.includes(u)) {
            candidates.push(u);
          }
        }
        if (d.backup_url !== undefined && d.backup_url !== null) {
          for (let k = 0; k < d.backup_url.length; k++) {
            const bu: string = d.backup_url[k];
            if (bu !== undefined && bu !== null && bu.length > 8 && !candidates.includes(bu)) {
              candidates.push(bu);
            }
          }
        }
      }
    }
    if (candidates.length === 0) {
      LogStore.w('bili', '没有拿到可用视频流：' + bvid + ' cid=' + cid);
      return false;
    }
    info.type = ContentType.VIDEO;
    info.videoUrl = candidates[0];
    info.candidateUrls = candidates;

    // DASH 音频（AAC）：优先最高码率的 mp4a 音轨，单独下载音频时直接落盘为 .m4a
    const dashData: BiliPlayData | null = await this.fetchPlay(bvid, cid, qn, true);
    const audioUrls: string[] = [];
    let bestBw: number = -1;
    if (dashData !== null && dashData.dash !== undefined && dashData.dash !== null &&
      dashData.dash.audio !== undefined && dashData.dash.audio !== null && dashData.dash.audio.length > 0) {
      let best: BiliDashAudio | null = null;
      for (let i = 0; i < dashData.dash.audio.length; i++) {
        const a: BiliDashAudio = dashData.dash.audio[i];
        const codecs: string = (a.codecs !== undefined && a.codecs !== null) ? a.codecs : '';
        const bw: number = (a.bandwidth !== undefined && a.bandwidth !== null) ? a.bandwidth : 0;
        if (codecs.length > 0 && !codecs.startsWith('mp4a')) {
          continue;
        }
        if (bw > bestBw) {
          bestBw = bw;
          best = a;
        }
      }
      if (best !== null) {
        const main: string = (best.baseUrl !== undefined && best.baseUrl !== null && best.baseUrl.length > 0)
          ? best.baseUrl : ((best.base_url !== undefined && best.base_url !== null) ? best.base_url : '');
        if (main.length > 8) {
          audioUrls.push(main.startsWith('http') ? main : ('https:' + main));
        }
        const backups: string[] | null = (best.backupUrl !== undefined && best.backupUrl !== null)
          ? best.backupUrl : ((best.backup_url !== undefined && best.backup_url !== null) ? best.backup_url : null);
        if (backups !== null) {
          for (let i = 0; i < backups.length; i++) {
            if (backups[i] !== undefined && backups[i] !== null && backups[i].length > 8 &&
              !audioUrls.includes(backups[i])) {
              audioUrls.push(backups[i]);
            }
          }
        }
      }
    }
    if (audioUrls.length > 0) {
      info.directAudio = true;
      info.audioUrls = audioUrls;
      info.audioUrl = audioUrls[0];
      info.audioBitrateKbps = bestBw > 0 ? Math.round(bestBw / 1000) : 0;
      info.audioTitle = info.title;
      info.audioAuthor = info.author;
      LogStore.i('bili', 'B站解析成功：' + info.title.substring(0, 30) + '，视频流 ' + candidates.length +
        ' 条，音频流 ' + audioUrls.length + ' 条');
    } else {
      // 没有 DASH 音频时仍可由合流 MP4 提取音轨
      info.audioTitle = info.title;
      info.audioAuthor = info.author;
      LogStore.i('bili', 'B站解析成功：' + info.title.substring(0, 30) + '，视频流 ' + candidates.length + ' 条（音频走提取）');
    }
    return true;
  }
}