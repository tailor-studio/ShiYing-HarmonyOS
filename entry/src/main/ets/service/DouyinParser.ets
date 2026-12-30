import { http } from '@kit.NetworkKit';
import { ContentInfo, ContentType } from '../model/Models';
import { baseHeaders, httpRequest, httpRequestCaptureRedirect, HttpResult } from './HttpClient';
import { DouyinAuthService, DY_DESKTOP_UA } from './DouyinAuthService';
import { DySignedQuery, signDouyinWebQuery } from './DyWebSign';
import { buildCandidatesFor, dewatermark, rewriteQuality, QUALITY_LADDER } from './VideoQuality';
import { LogStore } from '../common/LogStore';

/*
 * 接口返回的 JSON 结构（只保留用得到的字段）。
 * 全部写成 `T | null`：抖音接口里大量字段是显式 null，ArkTS 里 null 和 undefined 不是一回事。
 */
interface UrlObj {
  url_list?: string[] | null;
  data_size?: number | null;
}

interface VideoObj {
  play_addr?: UrlObj | null;
  download_addr?: UrlObj | null;
  cover?: UrlObj | null;
  duration?: number | null;
  width?: number | null;
  height?: number | null;
}

interface ImageVideoObj {
  play_addr?: UrlObj | null;
  download_addr?: UrlObj | null;
}

interface ImageObj {
  url_list?: string[] | null;
  download_url_list?: string[] | null;
  video?: ImageVideoObj | null;
  live_photo_type?: number | null;
  width?: number | null;
  height?: number | null;
}

interface AuthorObj {
  nickname?: string | null;
  sec_uid?: string | null;
  uid?: string | null;
}

interface StatisticsObj {
  digg_count?: number | null;
  comment_count?: number | null;
  share_count?: number | null;
}

interface MusicObj {
  title?: string | null;
  author?: string | null;
  play_url?: UrlObj | null;
}

interface ItemObj {
  aweme_id?: string | null;
  desc?: string | null;
  author?: AuthorObj | null;
  video?: VideoObj | null;
  images?: ImageObj[] | null;
  music?: MusicObj | null;
  create_time?: number | null;
  statistics?: StatisticsObj | null;
  is_ads?: boolean | null;
  is_ad?: boolean | null;
  ad_type?: number | null;
  raw_ad_data?: Object | null;
}

interface PayloadObj {
  aweme_details?: ItemObj[] | null;
  item_list?: ItemObj[] | null;
  aweme_detail?: ItemObj | null;
  status_code?: number | null;
}

function arrOk(a: string[] | undefined | null): boolean {
  return a !== undefined && a !== null && a.length > 0;
}

export class ParseResult {
  info: ContentInfo | null = null;
  error: string = '';
}

/**
 * 抖音解析器 —— 对应安卓版 VideoRepository 的解析部分。
 * 链路：分享文案 → 干净短链 → 短链跳转拿 aweme_id → slidesinfo 接口（首选）
 *      → 分享页 HTML 里的 window._ROUTER_DATA / item_list（兜底）
 */
export class DouyinParser {
  private ttwid: string = '';

  private static shortLinkRe: RegExp =
    new RegExp('https?://(?:v\\.douyin\\.com|www\\.douyin\\.com|www\\.iesdouyin\\.com|vm\\.tiktok\\.com)[^\\s\\u4e00-\\u9fff]*', 'g');

  private static idPatterns: string[] = [
    '/video/(\\d+)',
    '/note/(\\d+)',
    '/slides/(\\d+)',
    'modal_id=(\\d+)',
    'aweme_id=(\\d+)',
    '"aweme_id"\\s*:\\s*"(\\d+)"',
    'aweme\\\\?"?\\s*[:=]\\s*\\\\?"?(\\d{15,})'
  ];

  /** 从分享文案里抽干净短链（链接后面常粘着中文与时间戳） */
  extractShortLink(text: string): string {
    const re: RegExp = new RegExp(DouyinParser.shortLinkRe.source);
    const m: RegExpExecArray | null = re.exec(text);
    return m !== null ? m[0] : '';
  }

  shortLinkOf(text: string): string {
    const link: string = this.extractShortLink(text);
    return link.length > 0 ? link : '';
  }

  /** 从一段文本里抽出全部抖音链接（批量识别用） */
  extractAllLinks(text: string): string[] {
    const out: string[] = [];
    const re: RegExp = new RegExp(DouyinParser.shortLinkRe.source, 'g');
    let m: RegExpExecArray | null = re.exec(text);
    while (m !== null) {
      if (m[0].length > 0 && !out.includes(m[0])) {
        out.push(m[0]);
      }
      m = re.exec(text);
    }
    return out;
  }

  /**
   * 短链 → 落地页内容 + 最终重定向 URL。
   * 鸿蒙 http 不能「只拿 302 不跟」，所以用 HTTP 拦截器记录重定向目标；
   * 新的 /share/slides/ 分享页 HTML 是空壳，不含作品 ID，必须靠最终 URL 提取。
   */
  async resolveShortUrl(shortUrl: string): Promise<string> {
    const r: HttpResult = await httpRequestCaptureRedirect(shortUrl, http.RequestMethod.GET, baseHeaders(), '', 10);
    let landed: string = r.body;
    if (r.location.length > 0) {
      let target: string = r.location;
      if (target.startsWith('/')) {
        target = 'https://www.iesdouyin.com' + target;
      }
      // 新分享页（/share/slides/）的 HTML 是空壳，不含作品 ID，把最终 URL 拼到末尾供 ID 正则提取
      landed = landed + '\n' + target;
      LogStore.i('parse', '短链重定向目标: ' + target.substring(0, 120));
    }
    LogStore.i('parse', '短链落地 code=' + r.code + ' bodyLen=' + r.body.length + ' redirect=' + r.location.length);
    return landed;
  }

  /** 链接 → aweme_id */
  async extractContentId(raw: string): Promise<string> {
    let url: string = raw.trim();
    const short: string = this.extractShortLink(url);
    if (short.length > 0) {
      url = short;
    }
    if (url.includes('v.douyin.com') || url.includes('vm.tiktok.com') || url.includes('v.tiktok.com')) {
      const landed: string = await this.resolveShortUrl(url);
      if (landed.length > 0) {
        url = landed;
      }
    }
    for (let i = 0; i < DouyinParser.idPatterns.length; i++) {
      const m: RegExpExecArray | null = new RegExp(DouyinParser.idPatterns[i]).exec(url);
      if (m !== null) {
        LogStore.i('parse', '作品 ID: ' + m[1]);
        return m[1];
      }
    }
    LogStore.w('parse', '链接中未找到作品 ID');
    return '';
  }

  /** 注册 ttwid（Cookie） */
  async fetchTtwid(forceRefresh: boolean): Promise<string> {
    if (!forceRefresh && this.ttwid.length > 0) {
      return this.ttwid;
    }
    const body: string = '{"region":"cn","aid":1768,"needFid":false,"service":"www.ixigua.com",' +
      '"migrate_info":{"ticket":"","source":"node"},"cbUrlProtocol":"https","union":true}';
    const h: Record<string, string> = baseHeaders();
    h['Content-Type'] = 'application/json';
    const r: HttpResult =
      await httpRequest('https://ttwid.bytedance.com/ttwid/union/register/', http.RequestMethod.POST, h, body, 10);
    if (r.setCookie.length > 0) {
      const cut: number = r.setCookie.indexOf(';');
      const cookie: string = cut > 0 ? r.setCookie.substring(0, cut) : r.setCookie;
      if (cookie.length > 6) {
        this.ttwid = cookie;
        LogStore.i('parse', 'ttwid 注册成功');
      }
    } else {
      LogStore.w('parse', 'ttwid 注册失败 code=' + r.code);
    }
    return this.ttwid;
  }

  /** slidesinfo 接口（实况图与高分辨率图片只有这里给） */
  private async fetchSlidesInfo(contentId: string, ttwid: string): Promise<string> {
    const ids: string = encodeURIComponent('[' + contentId + ']');
    const url: string = 'https://www.douyin.com/web/api/v2/aweme/slidesinfo/?aweme_ids=' + ids +
      '&aid=6383&device_platform=webapp&version_code=190500&version_name=19.5.0';
    const h: Record<string, string> = baseHeaders();
    h['Accept'] = 'application/json, text/plain, */*';
    if (ttwid.length > 0) {
      h['Cookie'] = ttwid;
    }
    const r: HttpResult = await httpRequest(url, http.RequestMethod.GET, h, '', 10);
    if (r.code === 200 && r.body.includes('aweme_details')) {
      LogStore.i('parse', 'slidesinfo 返回 ' + r.body.length + 'B');
      return r.body;
    }
    LogStore.w('parse', 'slidesinfo 不可用 code=' + r.code + ' len=' + r.body.length);
    return '';
  }

  /**
   * 带网页签名的详情接口（x-secsdk-web-signature）。
   * 只有这个接口会返回 images[].video（实况动图 3 秒 MP4），slidesinfo 只给静态图。
   */
  private async fetchSignedDetail(contentId: string): Promise<string> {
    const ok: boolean = await DouyinAuthService.ensureAuth(6000);
    if (!ok) {
      LogStore.w('parse', '未取得 UIFID，跳过签名详情接口');
      return '';
    }
    const uifid: string = DouyinAuthService.getUifid();
    const fp: string = DouyinAuthService.getFp();
    const signed: DySignedQuery = signDouyinWebQuery(contentId, uifid, fp, Date.now());
    const url: string = 'https://www.douyin.com/aweme/v1/web/aweme/detail/?' + signed.query;
    const h: Record<string, string> = baseHeaders();
    h['User-Agent'] = DY_DESKTOP_UA;
    h['Accept'] = 'application/json, text/plain, */*';
    h['Referer'] = 'https://www.douyin.com/';
    h['Cookie'] = DouyinAuthService.cookieHeader();
    h['uifid'] = uifid;
    h['x-secsdk-web-signature'] = signed.signature;
    h['x-secsdk-web-expire'] = signed.expire;
    const r: HttpResult = await httpRequest(url, http.RequestMethod.GET, h, '', 10);
    if (r.code === 200 && r.body.includes('aweme_detail')) {
      LogStore.i('parse', '签名详情返回 ' + r.body.length + 'B');
      return r.body;
    }
    LogStore.w('parse', '签名详情不可用 code=' + r.code + ' len=' + r.body.length +
      ' head=' + r.body.substring(0, Math.min(120, r.body.length)));
    // 身份/签名失效：清掉缓存，下次解析由隐藏页重新领取
    if (r.code === 403 || r.body.includes('Blocked') || r.body.includes('verify')) {
      DouyinAuthService.invalidate();
      AppStorage.setOrCreate('dyAuthMintTick', Date.now());
    }
    return '';
  }

  /** 主入口：ID → 内容信息（qualityKey = auto/max/1080/720/480） */
  async getContentInfo(contentId: string, qualityKey: string): Promise<ContentInfo | null> {
    let ttwid: string = await this.fetchTtwid(false);
    const slidesJson: string = await this.fetchSlidesInfo(contentId, ttwid);
    let baseInfo: ContentInfo | null = null;
    if (slidesJson.length > 0) {
      baseInfo = this.parsePayload(slidesJson, contentId, qualityKey);
      if (baseInfo !== null) {
        // 图集先用 slidesinfo 拿到图片；若没有实况视频再请求签名详情补全 images[].video
        if (baseInfo.type === ContentType.IMAGE_COLLECTION && baseInfo.liveCount() === 0) {
          LogStore.i('parse', 'slidesinfo 无实况视频，尝试签名详情接口');
        } else {
          return baseInfo;
        }
      } else {
        LogStore.w('parse', 'slidesinfo 解析失败，转分享页');
      }
    }

    const detailJson: string = await this.fetchSignedDetail(contentId);
    if (detailJson.length > 0) {
      const detailInfo: ContentInfo | null = this.parsePayload(detailJson, contentId, qualityKey);
      if (detailInfo !== null) {
        LogStore.i('parse', '签名详情解析成功，实况 ' + detailInfo.liveCount() + ' 张');
        if (baseInfo === null || detailInfo.liveCount() >= baseInfo.liveCount()) {
          return detailInfo;
        }
      }
    }
    if (baseInfo !== null) {
      return baseInfo;
    }

    const pages: string[] = [
      'https://m.douyin.com/share/video/' + contentId + '/',
      'https://m.douyin.com/share/note/' + contentId + '/'
    ];
    for (let attempt = 0; attempt < 2; attempt++) {
      ttwid = await this.fetchTtwid(attempt > 0);
      for (let i = 0; i < pages.length; i++) {
        const h: Record<string, string> = baseHeaders();
        if (ttwid.length > 0) {
          h['Cookie'] = ttwid;
        }
        const r: HttpResult = await httpRequest(pages[i], http.RequestMethod.GET, h, '', 10);
        const html: string = r.body;
        if (html.length < 10000) {
          LogStore.w('parse', 'HTML 过短(' + html.length + 'B)，跳过');
          continue;
        }
        const router: string = this.extractRouterData(html);
        if (router.length > 0) {
          const info: ContentInfo | null = this.parseRouterData(router, contentId, qualityKey);
          if (info !== null) {
            LogStore.i('parse', '解析成功（分享页 ROUTER_DATA）');
            return info;
          }
        }
        const list: string = this.extractItemList(html);
        if (list.length > 0) {
          const info: ContentInfo | null = this.parseItemArray(list, contentId, qualityKey);
          if (info !== null) {
            LogStore.i('parse', '解析成功（分享页 item_list）');
            return info;
          }
        }
        if (html.includes('SYSTEM_ITEM_NOT_EXIST')) {
          LogStore.w('parse', 'item_list 被风控挖空，刷新 ttwid');
          break;
        }
      }
    }
    LogStore.e('parse', '全部链路失败: ' + contentId);
    return null;
  }

  /* ----------------------- HTML 里的 JSON 抽取 ----------------------- */

  private extractRouterData(html: string): string {
    const marker: string = 'window._ROUTER_DATA = ';
    const idx: number = html.indexOf(marker);
    if (idx < 0) {
      return '';
    }
    return this.extractJsonObject(html, idx + marker.length);
  }

  private extractItemList(html: string): string {
    const idx: number = html.indexOf('"item_list"');
    if (idx < 0) {
      return '';
    }
    let start: number = idx;
    while (start < html.length && html.charAt(start) !== '[') {
      start++;
    }
    return this.extractJsonArray(html, start);
  }

  private extractJsonObject(json: string, start: number): string {
    if (start >= json.length || json.charAt(start) !== '{') {
      return '';
    }
    let depth: number = 0;
    let inStr: boolean = false;
    let esc: boolean = false;
    for (let i = start; i < json.length; i++) {
      const c: string = json.charAt(i);
      if (esc) {
        esc = false;
        continue;
      }
      if (c === '\\' && inStr) {
        esc = true;
        continue;
      }
      if (c === '"') {
        inStr = !inStr;
        continue;
      }
      if (inStr) {
        continue;
      }
      if (c === '{') {
        depth++;
      } else if (c === '}') {
        depth--;
        if (depth === 0) {
          return json.substring(start, i + 1);
        }
      }
    }
    return '';
  }

  private extractJsonArray(json: string, start: number): string {
    if (start >= json.length || json.charAt(start) !== '[') {
      return '';
    }
    let depth: number = 0;
    let inStr: boolean = false;
    let esc: boolean = false;
    for (let i = start; i < json.length; i++) {
      const c: string = json.charAt(i);
      if (esc) {
        esc = false;
        continue;
      }
      if (c === '\\' && inStr) {
        esc = true;
        continue;
      }
      if (c === '"') {
        inStr = !inStr;
        continue;
      }
      if (inStr) {
        continue;
      }
      if (c === '[') {
        depth++;
      } else if (c === ']') {
        depth--;
        if (depth === 0) {
          return json.substring(start, i + 1);
        }
      }
    }
    return '';
  }

  /* --------------------------- JSON 解析 --------------------------- */

  private parseRouterData(json: string, contentId: string, qualityKey: string): ContentInfo | null {
    const re: RegExp = new RegExp('"item_list"\\s*:\\s*\\[');
    const m: RegExpExecArray | null = re.exec(json);
    if (m !== null) {
      const arrText: string = this.extractJsonArray(json, m.index + m[0].length - 1);
      if (arrText.length > 0) {
        const info: ContentInfo | null = this.parseItemArray(arrText, contentId, qualityKey);
        if (info !== null) {
          return info;
        }
      }
    }
    return this.parsePayload(json, contentId, qualityKey);
  }

  private parsePayload(json: string, contentId: string, qualityKey: string): ContentInfo | null {
    try {
      const obj: PayloadObj = JSON.parse(json) as PayloadObj;
      const details: ItemObj[] | null | undefined = obj.aweme_details;
      if (details !== undefined && details !== null && details.length > 0) {
        const item: ItemObj | null = this.pickItem(details, contentId);
        if (item !== null) {
          const info: ContentInfo | null = this.toContentInfo(item, qualityKey);
          if (info !== null) {
            return info;
          }
        }
      }
      const list: ItemObj[] | null | undefined = obj.item_list;
      if (list !== undefined && list !== null && list.length > 0) {
        const item: ItemObj | null = this.pickItem(list, contentId);
        if (item !== null) {
          const info: ContentInfo | null = this.toContentInfo(item, qualityKey);
          if (info !== null) {
            return info;
          }
        }
      }
      const single: ItemObj | null | undefined = obj.aweme_detail;
      if (single !== undefined && single !== null) {
        const info: ContentInfo | null = this.toContentInfo(single, qualityKey);
        if (info !== null) {
          return info;
        }
      }
    } catch (e) {
      LogStore.w('parse', 'payload 解析异常: ' + this.errText(e));
    }
    return this.parseItemArray(json, contentId, qualityKey);
  }

  private errText(e: Object): string {
    try {
      const err = e as Error;
      if (err !== null && err !== undefined && err.message !== undefined) {
        return err.message;
      }
      return JSON.stringify(e);
    } catch (ignored) {
      return 'unknown';
    }
  }

  private parseItemArray(json: string, contentId: string, qualityKey: string): ContentInfo | null {
    try {
      const arr: ItemObj[] = JSON.parse(json) as ItemObj[];
      if (arr.length > 0) {
        const item: ItemObj | null = this.pickItem(arr, contentId);
        if (item !== null) {
          const info: ContentInfo | null = this.toContentInfo(item, qualityKey);
          if (info !== null) {
            return info;
          }
        }
      }
    } catch (e) {
      LogStore.w('parse', '数组解析异常: ' + this.errText(e));
    }
    return null;
  }

  private pickItem(items: ItemObj[], contentId: string): ItemObj | null {
    for (let i = 0; i < items.length; i++) {
      if (items[i].aweme_id === contentId) {
        return items[i];
      }
    }
    for (let i = 0; i < items.length; i++) {
      const it: ItemObj = items[i];
      let hasVideo: boolean = false;
      if (it.video !== undefined && it.video !== null) {
        const pa: UrlObj | null | undefined = it.video.play_addr;
        hasVideo = pa !== undefined && pa !== null && arrOk(pa.url_list);
      }
      let hasImage: boolean = false;
      if (it.images !== undefined && it.images !== null) {
        for (let k = 0; k < it.images.length; k++) {
          if (arrOk(it.images[k].url_list)) {
            hasImage = true;
            break;
          }
        }
      }
      if (hasVideo || hasImage) {
        return it;
      }
    }
    return items.length > 0 ? items[0] : null;
  }

  /* ------------------------ item → ContentInfo ------------------------ */

  private toContentInfo(item: ItemObj, qualityKey: string): ContentInfo | null {
    const info: ContentInfo = new ContentInfo();
    info.id = (item.aweme_id !== undefined && item.aweme_id !== null) ? item.aweme_id : '';
    info.isAd = item.is_ads === true || item.is_ad === true || (item.raw_ad_data !== undefined && item.raw_ad_data !== null) ||
      (item.ad_type !== undefined && item.ad_type !== null && item.ad_type > 0);
    info.title = (item.desc !== undefined && item.desc !== null && item.desc.length > 0) ? item.desc : '无标题';
    let authorName: string = '未知作者';
    if (item.author !== undefined && item.author !== null) {
      if (item.author.nickname !== undefined && item.author.nickname !== null && item.author.nickname.length > 0) {
        authorName = item.author.nickname;
      }
      if (item.author.sec_uid !== undefined && item.author.sec_uid !== null) {
        info.authorSecUid = item.author.sec_uid;
      }
    }
    info.author = authorName;
    info.createTime = (item.create_time !== undefined && item.create_time !== null) ? item.create_time : 0;

    // 音乐/原声（music.play_url）：单独下载音频失败时的回退音源
    if (item.music !== undefined && item.music !== null) {
      const music: MusicObj = item.music;
      if (music.title !== undefined && music.title !== null) {
        info.audioTitle = music.title;
      }
      if (music.author !== undefined && music.author !== null) {
        info.audioAuthor = music.author;
      }
      const audios: string[] = [];
      if (music.play_url !== undefined && music.play_url !== null && arrOk(music.play_url.url_list)) {
        const list: string[] = music.play_url.url_list as string[];
        for (let i = 0; i < list.length; i++) {
          const u: string = list[i];
          if (u !== undefined && u !== null && u.length > 8 && u.startsWith('http') && !audios.includes(u)) {
            audios.push(u);
          }
        }
      }
      info.audioUrls = audios;
      info.audioUrl = audios.length > 0 ? audios[0] : '';
      if (audios.length > 0) {
        LogStore.i('parse', '解析到原声地址 ' + audios.length + ' 个');
      }
    }

    if (item.video !== undefined && item.video !== null) {
      const video: VideoObj = item.video;
      if (video.cover !== undefined && video.cover !== null && arrOk(video.cover.url_list)) {
        const coverList: string[] = video.cover.url_list as string[];
        info.coverUrl = coverList[0];
      }
      info.duration = (video.duration !== undefined && video.duration !== null) ? video.duration : 0;
      info.width = (video.width !== undefined && video.width !== null) ? video.width : 0;
      info.height = (video.height !== undefined && video.height !== null) ? video.height : 0;
    }

    if (item.images !== undefined && item.images !== null && item.images.length > 0) {
      const imageUrls: string[] = [];
      const animatedUrls: string[] = [];
      for (let i = 0; i < item.images.length; i++) {
        const img: ImageObj = item.images[i];
        let url: string = this.pickBestImageUrl(img.url_list);
        if (url.length === 0) {
          url = this.pickBestImageUrl(img.download_url_list);
        }
        if (url.length === 0) {
          continue;
        }
        imageUrls.push(url);
        animatedUrls.push(this.pickLiveVideoUrl(img.video));
      }
      if (imageUrls.length > 0) {
        info.type = ContentType.IMAGE_COLLECTION;
        info.imageUrls = imageUrls;
        info.animatedUrls = animatedUrls;
        if (info.coverUrl.length === 0) {
          info.coverUrl = imageUrls[0];
        }
        LogStore.i('parse', '图集 ' + imageUrls.length + ' 张，实况 ' + info.liveCount() + ' 张');
        return info;
      }
    }

    let videoUrl: string = '';
    if (item.video !== undefined && item.video !== null) {
      const v: VideoObj = item.video;
      if (v.play_addr !== undefined && v.play_addr !== null && arrOk(v.play_addr.url_list)) {
        videoUrl = (v.play_addr.url_list as string[])[0];
      } else if (v.download_addr !== undefined && v.download_addr !== null && arrOk(v.download_addr.url_list)) {
        videoUrl = (v.download_addr.url_list as string[])[0];
      }
    }
    if (videoUrl.length === 0) {
      return null;
    }
    info.type = ContentType.VIDEO;
    info.videoUrl = qualityKey === 'auto' ? dewatermark(videoUrl) : rewriteQuality(videoUrl, QUALITY_LADDER[0]);
    info.candidateUrls = buildCandidatesFor(videoUrl, qualityKey);
    if (info.candidateUrls.length === 0) {
      info.candidateUrls = [info.videoUrl];
    }
    if (item.statistics !== undefined && item.statistics !== null) {
      const st: StatisticsObj = item.statistics;
      info.diggCount = (st.digg_count !== undefined && st.digg_count !== null) ? st.digg_count : 0;
      info.commentCount = (st.comment_count !== undefined && st.comment_count !== null) ? st.comment_count : 0;
      info.shareCount = (st.share_count !== undefined && st.share_count !== null) ? st.share_count : 0;
    }
    LogStore.i('parse', '视频解析成功，候选 ' + info.candidateUrls.length + ' 档');
    return info;
  }

  private pickBestImageUrl(urls: string[] | undefined | null): string {
    if (!arrOk(urls)) {
      return '';
    }
    const list: string[] = urls as string[];
    const usable: string[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i] !== undefined && list[i] !== null && list[i].length > 0) {
        usable.push(list[i]);
      }
    }
    if (usable.length === 0) {
      return '';
    }
    for (let i = 0; i < usable.length; i++) {
      const path: string = usable[i].split('?')[0].toLowerCase();
      if (path.endsWith('.jpeg') || path.endsWith('.jpg')) {
        return usable[i];
      }
    }
    for (let i = 0; i < usable.length; i++) {
      if (usable[i].split('?')[0].toLowerCase().endsWith('.png')) {
        return usable[i];
      }
    }
    return usable[0];
  }

  private pickLiveVideoUrl(v: ImageVideoObj | undefined | null): string {
    if (v === undefined || v === null) {
      return '';
    }
    if (v.play_addr !== undefined && v.play_addr !== null && arrOk(v.play_addr.url_list)) {
      const u: string = (v.play_addr.url_list as string[])[0];
      if (u !== undefined && u !== null && u.length > 0) {
        return u;
      }
    }
    if (v.download_addr !== undefined && v.download_addr !== null && arrOk(v.download_addr.url_list)) {
      const list: string[] = v.download_addr.url_list as string[];
      for (let i = 0; i < list.length; i++) {
        if (list[i] !== undefined && list[i] !== null && list[i].includes('/aweme/v1/play/')) {
          return this.stripWatermarkParam(list[i]);
        }
      }
      for (let i = 0; i < list.length; i++) {
        if (list[i] !== undefined && list[i] !== null && list[i].length > 0) {
          return list[i];
        }
      }
    }
    return '';
  }

  private stripWatermarkParam(url: string): string {
    let u: string = url.replace(new RegExp('[?&]watermark=1(?=&|$)'), '').replace(new RegExp('[?&]watermark=0(?=&|$)'), '');
    u = u.replace('?&', '?').replace(new RegExp('[?&]$'), '');
    return u;
  }
}