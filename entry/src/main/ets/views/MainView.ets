import { common } from '@kit.AbilityKit';
import { inputMethod } from '@kit.IMEKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  BiliEpisode,
  ContentInfo,
  ContentType,
  DownloadTask,
  TaskStatus,
  HistoryItem,
  formatBytes,
  formatDuration,
  formatDate,
  infoKindLabel,
  taskStatusLabel
} from '../model/Models';
import { SaveQualityOption, SAVE_QUALITIES, saveQualityLabel } from '../model/SettingsModels';
import { DouyinParser } from '../service/DouyinParser';
import { BilibiliParser } from '../service/BilibiliParser';
import { DownloadManager, DownloadOutcome } from '../service/DownloadManager';
import { HistoryStore, HistoryStats } from '../service/HistoryStore';
import { exportFiles } from '../service/ExportService';
import { saveFilesToGallery } from '../service/GalleryService';
import { SettingsService } from '../service/SettingsService';
import { ClipboardService } from '../service/ClipboardService';
import { LogStore } from '../common/LogStore';
import { BackBus } from '../common/BackBus';
import { Palette, paletteOf } from '../theme/Theme';

class TaskExtra {
  info: ContentInfo | null = null;
  selected: number[] | null = null;
  kind: string = 'CONTENT';
  rawLink: string = '';
  /** 合集 / 分P 任务：待解析的分集；info 为空时下载前按需解析播放地址 */
  episode: BiliEpisode | null = null;
  /** 合集整包任务：按顺序下载的所有分集（一个任务卡片，下完全部一起保存） */
  episodes: BiliEpisode[] | null = null;
  authorName: string = '';
}

class PendingInput {
  link: string = '';
  at: number = 0;
}

/**
 * 首页（对应安卓版 MainScreen + MainViewModel）：
 * 链接输入 → 解析预览 → 画质/选图 → 下载任务（暂停/继续/取消/重试/存相册/导出/删除）
 * → 最近保存；支持批量链接识别与系统分享进入。
 */
@Component
export struct MainView {
  @Prop dark: boolean = true;
  onToast: (msg: string) => void = () => {
  };
  @StorageProp('sharedText') @Watch('onSharedChanged') sharedText: string = '';
  @StorageProp('pendingParseInput') @Watch('onPendingInput') pendingParseInput: string = '';
  @StorageProp('historyTick') @Watch('onHistoryChanged') historyTick: number = 0;
  @StorageProp('clipboardTick') @Watch('onClipboardTick') clipboardTick: number = 0;

  @State inputUrl: string = '';
  @State parsing: boolean = false;
  @State errorText: string = '';
  @State preview: ContentInfo | null = null;
  @State selectedImages: number[] = [];
  /** 合集 / 分P 勾选的分集下标 */
  @State collectionSelected: number[] = [];
  @State tasks: DownloadTask[] = [];
  @State recent: HistoryItem[] = [];
  @State stats: HistoryStats = new HistoryStats();
  @State qualityLabel: string = '最高可用';
  @State showQuality: boolean = false;
  @State showMulti: boolean = false;
  @State multiLinks: string[] = [];
  @State playerUrl: string = '';
  @State playerTitle: string = '';
  @State viewerOpen: boolean = false;
  @State viewerIndex: number = 0;
  @State confirmDeleteTaskId: string = '';
  @State showClearConfirm: boolean = false;
  @State clipboardHint: string = '';
  // 应用内播放器：已移除模块化播放器精简/双击/连播/出错跳过，保持系统默认控件
  @State playerControlsVisible: boolean = true;
  @State playerErrorText: string = '';
  @State playerIsPlaying: boolean = false;

  private parser: DouyinParser = new DouyinParser();
  private biliParser: BilibiliParser = new BilibiliParser();
  private seq: number = 0;
  private extras: Map<string, TaskExtra> = new Map<string, TaskExtra>();
  private lastUiUpdate: number = 0;
  private lastShareHandled: string = '';
  private videoController: VideoController = new VideoController();
  private playerQueue: string[] = [];
  private playerQueueTitles: string[] = [];
  private playerQueueIdx: number = 0;

  aboutToAppear(): void {
    BackBus.set(() => this.handleBack());
    this.refreshSettings();
    this.refreshHistory();
    this.refreshClipboardHint();
    if (this.sharedText.length > 0) {
      this.handleShared(this.sharedText);
    }
    if (this.pendingParseInput.length > 0) {
      this.onPendingInput('pendingParseInput');
    }
  }

  aboutToDisappear(): void {
    BackBus.set(null);
  }

  /** 首页返回优先消费：关闭播放器/大图/画质/多链接浮层，再清掉预览卡片 */
  private handleBack(): boolean {
    if (this.playerUrl.length > 0) {
      this.closePlayer();
      return true;
    }
    if (this.viewerOpen) {
      this.viewerOpen = false;
      return true;
    }
    if (this.showQuality) {
      this.showQuality = false;
      return true;
    }
    if (this.showMulti) {
      this.showMulti = false;
      return true;
    }
    if (this.showClearConfirm) {
      this.showClearConfirm = false;
      return true;
    }
    if (this.preview !== null) {
      this.preview = null;
      this.selectedImages = [];
      this.collectionSelected = [];
      this.errorText = '';
      return true;
    }
    if (this.clipboardHint.length > 0) {
      this.clipboardHint = '';
      return true;
    }
    return false;
  }

  private pal(): Palette {
    return paletteOf(this.dark);
  }

  private refreshSettings(): void {
    this.qualityLabel = saveQualityLabel(SettingsService.saveQuality());
  }

  private refreshHistory(): void {
    const all: HistoryItem[] = HistoryStore.list();
    this.recent = all.slice(0, 10);
    this.stats = HistoryStore.stats();
  }

  /** 从一段文本识别抖音 + B 站链接（去重） */
  private allLinks(text: string): string[] {
    const out: string[] = this.parser.extractAllLinks(text);
    const bili: string[] = BilibiliParser.extractLinks(text);
    for (let i = 0; i < bili.length; i++) {
      if (!out.includes(bili[i])) {
        out.push(bili[i]);
      }
    }
    return out;
  }

  private isBiliText(text: string): boolean {
    return BilibiliParser.looksLikeBili(text);
  }

  private async fetchBiliWithRetry(input: string): Promise<ContentInfo | null> {
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const info: ContentInfo | null = await this.biliParser.getContentInfo(input, SettingsService.saveQuality());
        if (info !== null) {
          return info;
        }
      } catch (e) {
        LogStore.w('bili', 'B站解析异常，重试 ' + (attempt + 1));
      }
    }
    return null;
  }

  private async parseAny(raw: string): Promise<ContentInfo | null> {
    if (this.isBiliText(raw)) {
      return await this.fetchBiliWithRetry(raw);
    }
    const id: string = await this.parser.extractContentId(raw);
    if (id.length === 0) {
      return null;
    }
    return await this.fetchInfoWithRetry(id);
  }

  onClipboardTick(propName: string): void {
    this.refreshClipboardHint();
  }

  /** 只用免权限 hasData 检测剪贴板是否有内容；真正读取由「粘贴」安全控件完成 */
  private async refreshClipboardHint(): Promise<void> {
    if (this.inputUrl.length > 0) {
      return;
    }
    const has: boolean = await ClipboardService.hasData();
    if (has) {
      this.clipboardHint = '检测到剪贴板有新内容 · 点下方「粘贴」立即读取并解析';
    } else if (this.clipboardHint.length > 0) {
      this.clipboardHint = '';
    }
  }

  onHistoryChanged(propName: string): void {
    this.refreshHistory();
  }

  onSharedChanged(propName: string): void {
    if (this.sharedText.length > 0) {
      this.handleShared(this.sharedText);
    }
  }

  private lastPendingHandled: string = '';

  onPendingInput(propName: string): void {
    if (this.pendingParseInput.length === 0 || this.pendingParseInput === this.lastPendingHandled) {
      return;
    }
    this.lastPendingHandled = this.pendingParseInput;
    try {
      const req: PendingInput = JSON.parse(this.pendingParseInput) as PendingInput;
      if (req.link.length === 0) {
        return;
      }
      this.inputUrl = req.link;
      this.clipboardHint = '';
      this.errorText = '';
      this.parseAndMaybeDownload();
    } catch (e) {
      LogStore.w('ui', '待解析链接格式错误');
    }
  }

  private handleShared(payload: string): void {
    if (payload === this.lastShareHandled) {
      return;
    }
    this.lastShareHandled = payload;
    const first: number = payload.indexOf(':');
    const second: number = payload.indexOf(':', first + 1);
    const text: string = second > 0 ? payload.substring(second + 1) : payload;
    if (text.trim().length === 0) {
      return;
    }
    const links: string[] = this.allLinks(text);
    this.inputUrl = links.length > 0 ? links[0] : text.trim();
    this.errorText = '';
    LogStore.i('ui', '收到系统分享文本，链接数 ' + links.length);
    this.onToast('收到系统分享，正在解析并自动下载');
    this.parseAndDownload(true);
  }

  async pasteFromClipboard(): Promise<void> {
    try {
      const text: string = await ClipboardService.readText();
      if (text.length === 0) {
        this.onToast('剪贴板里没有文字或读取被系统拦截，可长按输入框手动粘贴');
        return;
      }
      const links: string[] = this.allLinks(text);
      if (links.length > 0) {
        this.inputUrl = links[0];
        this.clipboardHint = '';
        LogStore.i('ui', '剪贴板 → 输入框: ' + links[0]);
        this.parseAndMaybeDownload();
      } else if (this.isBiliText(text)) {
        this.inputUrl = text.trim();
        this.clipboardHint = '';
        this.parseAndMaybeDownload();
      } else {
        this.inputUrl = text.trim();
        this.clipboardHint = '';
        this.onToast('没认出抖音 / B站链接，已把原文粘进来');
      }
    } catch (e) {
      LogStore.w('ui', '读剪贴板失败');
      this.onToast('读剪贴板失败，可长按输入框手动粘贴');
    }
  }

  /** 收起软键盘（点解析时先收起，避免键盘遮挡解析结果） */
  private hideKeyboard(): void {
    try {
      let p: Promise<boolean> = inputMethod.getController().stopInputSession();
      p.then((ok: boolean) => {
      }).catch((e: Error) => {
      });
    } catch (e) {
    }
  }

  async parseAndMaybeDownload(): Promise<void> {
    this.hideKeyboard();
    const raw: string = this.inputUrl.trim();
    if (raw.length === 0) {
      this.errorText = '先粘贴一条抖音 / B站分享链接';
      return;
    }
    if (this.parsing) {
      return;
    }
    const links: string[] = this.allLinks(raw);
    if (links.length >= 2) {
      this.multiLinks = links;
      this.showMulti = true;
      return;
    }
    const candidate: string = links.length > 0 ? links[0] : raw;
    this.parsing = true;
    this.errorText = '';
    this.preview = null;
    try {
      if (!this.isBiliText(candidate) && links.length === 0) {
        const id: string = await this.parser.extractContentId(candidate);
        if (id.length === 0) {
          this.errorText = '没认出链接，支持抖音 / B站分享链接或整段分享文案';
          LogStore.w('ui', '解析失败：未识别到作品 ID');
          return;
        }
      }
      const info: ContentInfo | null = await this.parseAny(candidate);
      if (info === null) {
        this.errorText = '解析失败，链接可能已失效或受平台限制，请稍后重试';
        return;
      }
      this.preview = info;
      this.selectedImages = [];
      this.collectionSelected = [];
      if (info.type === ContentType.IMAGE_COLLECTION) {
        for (let i = 0; i < info.imageUrls.length; i++) {
          this.selectedImages.push(i);
        }
      }
      if (info.hasCollection()) {
        // 合集默认全选，可按需取消勾选
        for (let i = 0; i < info.collectionItems.length; i++) {
          this.collectionSelected.push(i);
        }
      }
      LogStore.i('ui', '解析成功(' + info.platform + '): ' + info.title.substring(0, 30));
    } finally {
      this.parsing = false;
    }
  }

  private async fetchInfoWithRetry(id: string): Promise<ContentInfo | null> {
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const info: ContentInfo | null = await this.parser.getContentInfo(id, SettingsService.saveQuality());
        if (info !== null) {
          return info;
        }
      } catch (e) {
        LogStore.w('ui', '解析异常，重试 ' + (attempt + 1));
      }
    }
    return null;
  }

  /** 解析并直接下载（剪贴板自动解析 / 分享即下载 / 批量） */
  async parseAndDownload(auto: boolean): Promise<void> {
    await this.parseAndMaybeDownload();
    if (auto && this.preview !== null) {
      const info: ContentInfo = this.preview;
      this.startDownload(info, null, 'CONTENT');
    }
  }

  async parseSingleLink(link: string): Promise<ContentInfo | null> {
    return await this.parseAny(link);
  }

  async onMultiAll(): Promise<void> {
    this.showMulti = false;
    const links: string[] = this.multiLinks;
    let okCount: number = 0;
    let failCount: number = 0;
    this.onToast('开始解析 ' + links.length + ' 条链接');
    for (let i = 0; i < links.length; i++) {
      try {
        const info: ContentInfo | null = await this.parseSingleLink(links[i]);
        if (info !== null) {
          okCount++;
          this.startDownloadFromLink(info, links[i], null, 'CONTENT');
        } else {
          failCount++;
        }
      } catch (e) {
        failCount++;
      }
    }
    this.onToast('已加入 ' + okCount + ' 条，失败 ' + failCount + ' 条');
  }

  onMultiFirst(): void {
    this.showMulti = false;
    if (this.multiLinks.length > 0) {
      this.inputUrl = this.multiLinks[0];
      this.parseAndMaybeDownload();
    }
  }

  /* ------------------------------ 下载 ------------------------------ */

  startDownload(info: ContentInfo, selected: number[] | null, kind: string): void {
    this.startDownloadFromLink(info, this.inputUrl, selected, kind);
  }

  startDownloadFromLink(info: ContentInfo, rawLink: string, selected: number[] | null, kind: string): void {
    this.seq++;
    const isCover: boolean = kind === 'COVER';
    const isAudio: boolean = kind === 'AUDIO';
    const isLiveVideo: boolean = kind === 'LIVEVIDEO';
    let title: string = info.title;
    if (isCover) {
      title = '封面 · ' + info.title;
    } else if (isAudio) {
      title = '音频 · ' + info.title;
    } else if (isLiveVideo) {
      title = '实况视频 · ' + info.title;
    }
    const task: DownloadTask = new DownloadTask('task_' + Date.now() + '_' + this.seq, title);
    task.type = isAudio ? ContentType.AUDIO : (isLiveVideo ? ContentType.LIVE : info.type);
    task.kind = kind;
    task.coverUrl = info.coverUrl;
    task.author = info.author;
    if (isCover) {
      task.contentId = info.id + '#cover';
    } else if (isAudio) {
      task.contentId = info.id + '#audio';
    } else if (isLiveVideo) {
      task.contentId = info.id + '#livevideo';
    } else {
      task.contentId = info.id;
    }
    task.originalUrl = rawLink;
    if (isCover || isAudio) {
      task.totalFiles = 1;
    } else if (info.type === ContentType.IMAGE_COLLECTION) {
      task.totalFiles = isLiveVideo ? this.liveIndicesOf(info, selected).length
        : (selected !== null ? selected.length : info.imageUrls.length);
    } else {
      task.totalFiles = 1;
    }
    task.status = TaskStatus.PENDING;
    const extra: TaskExtra = new TaskExtra();
    extra.info = info;
    extra.selected = selected;
    extra.kind = kind;
    extra.rawLink = rawLink;
    this.extras.set(task.id, extra);
    this.tasks = [task].concat(this.tasks);
    this.runTask(task);
  }

  /* ------------------------------ 合集 / 分P ------------------------------ */

  private resolveTail: Promise<void> = Promise.resolve();

  /** 串行解析分集地址：避免一次点下载几十集时并发打爆接口被限流 */
  private async resolveEpisodeSerial(ep: BiliEpisode, author: string): Promise<ContentInfo | null> {
    const prev: Promise<void> = this.resolveTail;
    let release: () => void = () => {
    };
    this.resolveTail = new Promise<void>((res: () => void) => {
      release = res;
    });
    await prev;
    try {
      for (let attempt = 0; attempt < 2; attempt++) {
        try {
          const info: ContentInfo | null = await this.biliParser.getEpisodeContent(ep, author, SettingsService.saveQuality());
          if (info !== null) {
            return info;
          }
        } catch (e) {
          LogStore.w('bili', '分集解析异常，重试 ' + (attempt + 1));
        }
        await new Promise<void>((res: () => void) => {
          setTimeout(() => {
            res();
          }, 500);
        });
      }
      return null;
    } finally {
      release();
    }
  }

  /** 给合集里的某集单独建一个下载任务（播放地址在 runTask 里按需解析） */
  startEpisodeDownload(coll: ContentInfo, ep: BiliEpisode, idx: number, kind: string): void {
    this.seq++;
    const isAudio: boolean = kind === 'AUDIO';
    const title: string = isAudio ? ('音频 · ' + ep.title) : ep.title;
    const task: DownloadTask = new DownloadTask('task_' + Date.now() + '_' + this.seq, title);
    task.type = isAudio ? ContentType.AUDIO : ContentType.VIDEO;
    task.kind = kind;
    task.coverUrl = ep.coverUrl;
    task.author = coll.author;
    task.contentId = isAudio ? (ep.bvid + '#audio') : ep.bvid;
    task.originalUrl = 'https://www.bilibili.com/video/' + ep.bvid;
    task.totalFiles = 1;
    task.status = TaskStatus.PENDING;
    const extra: TaskExtra = new TaskExtra();
    extra.info = null;
    extra.episode = ep;
    extra.authorName = coll.author;
    extra.kind = kind;
    extra.rawLink = task.originalUrl;
    this.extras.set(task.id, extra);
    this.tasks = [task].concat(this.tasks);
    this.runTask(task);
    if (idx < 0) {
      LogStore.w('ui', '分集下标异常');
    }
  }

  /**
   * 合集整包下载：把所选的若干集合并成【一个】下载任务，
   * 依次下载完后在任务卡片上一次性「保存至图库」或「导出」，不用一集一集保存。
   */
  private startCollectionDownload(coll: ContentInfo, indices: number[], kind: string): void {
    const items: BiliEpisode[] = coll.collectionItems;
    const eps: BiliEpisode[] = [];
    for (let k = 0; k < indices.length; k++) {
      const idx: number = indices[k];
      if (idx < 0 || idx >= items.length) {
        continue;
      }
      eps.push(items[idx]);
    }
    if (eps.length === 0) {
      this.onToast('先勾选要下载的分集');
      return;
    }
    this.seq++;
    const isAudio: boolean = kind === 'AUDIO';
    const kindTag: string = isAudio ? 'COLLECTION_AUDIO' : 'COLLECTION';
    const title: string = (isAudio ? '合集音频 · ' : '合集 · ') + coll.collectionTitle + '（' + eps.length + ' 集）';
    const task: DownloadTask = new DownloadTask('task_' + Date.now() + '_' + this.seq, title);
    task.type = isAudio ? ContentType.AUDIO : ContentType.VIDEO;
    task.kind = kindTag;
    task.coverUrl = coll.coverUrl;
    task.author = coll.author;
    task.contentId = 'coll_' + (isAudio ? 'audio_' : '') + coll.id + '_' + Date.now();
    task.originalUrl = 'https://www.bilibili.com/video/' + coll.id;
    task.totalFiles = eps.length;
    task.status = TaskStatus.PENDING;
    const extra: TaskExtra = new TaskExtra();
    extra.info = coll;
    extra.episodes = eps;
    extra.authorName = coll.author;
    extra.kind = kindTag;
    extra.rawLink = task.originalUrl;
    this.extras.set(task.id, extra);
    this.tasks = [task].concat(this.tasks);
    this.runTask(task);
    this.onToast('已加入 ' + (isAudio ? '合集音频' : '合集') + '任务（共 ' + eps.length + ' 集），全部下完可一次性保存');
  }

  /**
   * 合集整包任务：多集并行下载（并发数 = 同时下载数设置，默认 5），
   * 每集是内部子任务，完成后合并到同一个任务卡片上一次保存。
   */
  private async runCollectionTask(task: DownloadTask, extra: TaskExtra, kind: string,
    outcome: DownloadOutcome): Promise<DownloadOutcome> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const eps: BiliEpisode[] | null = extra.episodes;
    if (eps === null || eps.length === 0) {
      outcome.error = '没有可下载的分集';
      return outcome;
    }
    const total: number = eps.length;
    const author: string = extra.authorName.length > 0 ? extra.authorName
      : (extra.info !== null ? extra.info.author : '');
    let limit: number = SettingsService.loadDownload().concurrency;
    if (limit < 1) {
      limit = 1;
    }
    if (limit > 8) {
      limit = 8;
    }
    const workerCount: number = Math.min(limit, total);
    task.totalFiles = total;
    task.doneFiles = 0;
    task.progress = 0;
    task.status = TaskStatus.DOWNLOADING;
    task.startedAt = Date.now();

    const prog: number[] = [];
    const bytes: number[] = [];
    const totals: number[] = [];
    for (let i = 0; i < total; i++) {
      prog.push(0);
      bytes.push(0);
      totals.push(0);
    }
    let done: number = 0;
    let failed: number = 0;
    let nextIdx: number = 0;
    let lastT: number = 0;
    let lastB: number = 0;
    let curSpeed: number = 0;
    const collected: string[] = [];
    const children: DownloadTask[] = [];
    DownloadManager.setChildren(task.id, children);

    const sleep = (ms: number): Promise<void> => new Promise<void>((res: () => void) => {
      setTimeout(() => {
        res();
      }, ms);
    });

    const recompute = (): void => {
      let sumP: number = 0;
      let sumB: number = 0;
      let knownTotal: number = 0;
      let knownCount: number = 0;
      for (let i = 0; i < total; i++) {
        sumP += prog[i];
        sumB += bytes[i];
        if (totals[i] > 0) {
          knownTotal += totals[i];
          knownCount++;
        }
      }
      let estTotal: number = 0;
      if (knownCount > 0) {
        estTotal = knownTotal + (total - knownCount) * (knownTotal / knownCount);
      }
      const now: number = Date.now();
      if (lastT > 0 && now > lastT && sumB >= lastB) {
        const inst: number = (sumB - lastB) * 1000 / (now - lastT);
        curSpeed = curSpeed > 0 ? Math.floor(curSpeed * 0.6 + inst * 0.4) : Math.floor(inst);
      }
      lastT = now;
      lastB = sumB;
      task.downloadedBytes = sumB;
      task.totalBytes = Math.round(estTotal);
      task.speedBytesPerSec = curSpeed;
      task.etaSeconds = (curSpeed > 0 && estTotal > sumB) ? Math.ceil((estTotal - sumB) / curSpeed) : -1;
      task.progress = sumP / total;
      task.doneFiles = done;
      this.uiTick();
    };

    const waitIfPaused = async (): Promise<void> => {
      while (task.status === TaskStatus.PAUSED && !task.cancelled) {
        await sleep(300);
      }
    };

    const worker = async (): Promise<void> => {
      while (!task.cancelled) {
        await waitIfPaused();
        if (task.cancelled) {
          return;
        }
        const k: number = nextIdx;
        nextIdx++;
        if (k >= total) {
          return;
        }
        const ep: BiliEpisode = eps[k];
        const info: ContentInfo | null = await this.resolveEpisodeSerial(ep, author);
        if (task.cancelled) {
          return;
        }
        await waitIfPaused();
        if (task.cancelled) {
          return;
        }
        if (info === null) {
          failed++;
          prog[k] = 1;
          LogStore.w('dl', '合集第 ' + (k + 1) + ' 集解析失败：' + ep.title.substring(0, 20));
          recompute();
          continue;
        }
        const child: DownloadTask = new DownloadTask(task.id + '#p' + k, ep.title);
        child.type = kind === 'AUDIO' ? ContentType.AUDIO : ContentType.VIDEO;
        child.kind = kind;
        child.totalFiles = 1;
        children.push(child);
        const onChild = (): void => {
          prog[k] = child.progress;
          bytes[k] = child.downloadedBytes;
          if (child.totalBytes > 0) {
            totals[k] = child.totalBytes;
          }
          recompute();
        };
        let subOutcome: DownloadOutcome = new DownloadOutcome();
        try {
          subOutcome = await DownloadManager.download(ctx, info, child, onChild, null, kind);
        } catch (e) {
          subOutcome.ok = false;
          subOutcome.error = '下载异常';
          LogStore.e('dl', '合集分集下载异常: ' + JSON.stringify(e));
        }
        if (task.cancelled) {
          return;
        }
        if (subOutcome.ok && child.savedPaths.length > 0) {
          for (let i = 0; i < child.savedPaths.length; i++) {
            collected.push(child.savedPaths[i]);
          }
          done++;
          prog[k] = 1;
          if (child.totalBytes > 0) {
            totals[k] = child.totalBytes;
          }
          if (child.downloadedBytes > bytes[k]) {
            bytes[k] = child.downloadedBytes;
          }
          LogStore.i('dl', '合集进度 ' + done + '/' + total + '：' + ep.title.substring(0, 20));
        } else {
          failed++;
          prog[k] = 1;
          LogStore.w('dl', '合集第 ' + (k + 1) + ' 集下载失败：' + subOutcome.error);
        }
        recompute();
      }
    };

    const workers: Promise<void>[] = [];
    for (let w = 0; w < workerCount; w++) {
      workers.push(worker());
    }
    LogStore.i('dl', '合集任务开始：' + total + ' 集，并发 ' + workerCount + ' 集同时下载');
    await Promise.all(workers);
    if (task.cancelled) {
      for (let i = 0; i < children.length; i++) {
        const c: DownloadTask = children[i];
        if (c.status === TaskStatus.DOWNLOADING || c.status === TaskStatus.PAUSED || c.status === TaskStatus.PENDING) {
          await DownloadManager.cancel(c);
        }
      }
    }
    DownloadManager.clearChildren(task.id);
    task.savedPaths = collected;
    task.speedBytesPerSec = 0;
    task.etaSeconds = -1;
    if (task.cancelled) {
      outcome.ok = false;
      outcome.error = '已取消';
      return outcome;
    }
    outcome.ok = done > 0;
    outcome.paths = collected.slice();
    if (!outcome.ok) {
      outcome.error = '合集全部下载失败';
    } else if (failed > 0) {
      task.errorMessage = '有 ' + failed + ' 集失败，可点重试重新下载';
      LogStore.w('dl', '合集部分完成：成功 ' + done + ' 集，失败 ' + failed + ' 集');
    }
    return outcome;
  }

  private downloadOneEpisode(idx: number): void {
    const info: ContentInfo | null = this.preview;
    if (info === null || idx < 0 || idx >= info.collectionItems.length) {
      return;
    }
    const ep: BiliEpisode = info.collectionItems[idx];
    this.onToast('已单独加入：' + ep.title);
    this.startEpisodeDownload(info, ep, idx, 'CONTENT');
  }

  private isCollSelected(i: number): boolean {
    return this.collectionSelected.includes(i);
  }

  private toggleColl(i: number): void {
    if (this.collectionSelected.includes(i)) {
      this.collectionSelected = this.collectionSelected.filter((x: number) => x !== i);
    } else {
      this.collectionSelected = this.collectionSelected.concat([i]).sort((a: number, b: number) => a - b);
    }
  }

  private toggleCollAll(): void {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return;
    }
    if (this.collectionSelected.length === info.collectionItems.length) {
      this.collectionSelected = [];
      return;
    }
    const all: number[] = [];
    for (let i = 0; i < info.collectionItems.length; i++) {
      all.push(i);
    }
    this.collectionSelected = all;
  }

  /** 下载所选分集的音频 */
  private downloadCollectionAudio(): void {
    const info: ContentInfo | null = this.preview;
    if (info === null || !info.hasCollection()) {
      return;
    }
    if (this.collectionSelected.length === 0) {
      this.onToast('先勾选要下载的分集');
      return;
    }
    this.startCollectionDownload(info, this.collectionSelected.slice(), 'AUDIO');
  }

  /** 主按钮文字：合集时显示「下载合集 (N)」或「下载已选 (N)」 */
  private primaryBtnLabel(): string {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return '下载视频';
    }
    if (info.type === ContentType.IMAGE_COLLECTION) {
      return '下载已选';
    }
    if (info.hasCollection()) {
      return '下载合集 (' + this.collectionSelected.length + ')';
    }
    return '下载视频';
  }

  private primaryBtnEnabled(): boolean {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return false;
    }
    if (info.type === ContentType.IMAGE_COLLECTION) {
      return this.selectedImages.length > 0;
    }
    if (info.hasCollection()) {
      return this.collectionSelected.length > 0;
    }
    return info.type === ContentType.VIDEO;
  }

  private collectionSummary(): string {
    const info: ContentInfo | null = this.preview;
    if (info === null || !info.hasCollection()) {
      return '';
    }
    return info.collectionKind + ' · ' + info.collectionTitle;
  }

  private collectionListHeight(): number {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return 0;
    }
    const h: number = info.collectionItems.length * 52;
    return h > 260 ? 260 : (h < 52 ? 52 : h);
  }

  private collItems(): BiliEpisode[] {
    const info: ContentInfo | null = this.preview;
    return info === null ? [] : info.collectionItems;
  }

  private collCount(): number {
    const info: ContentInfo | null = this.preview;
    return info === null ? 0 : info.collectionItems.length;
  }

  private collCurrent(): number {
    const info: ContentInfo | null = this.preview;
    return info === null ? -1 : info.collectionCurrent;
  }

  private uiTick(): void {
    const now: number = Date.now();
    if (now - this.lastUiUpdate > 120) {
      this.lastUiUpdate = now;
      this.tasks = this.tasks.slice();
    }
  }

  async runTask(task: DownloadTask): Promise<void> {
    const extra: TaskExtra | undefined = this.extras.get(task.id);
    if (extra === undefined || (extra.info === null && extra.episode === null)) {
      task.status = TaskStatus.FAILED;
      task.errorMessage = '任务信息丢失';
      this.tasks = this.tasks.slice();
      return;
    }
    // 合集 / 分P：下载前才解析该分集的播放地址（地址有时效，按需取最稳妥）
    if (extra.info === null && extra.episode !== null) {
      const resolved: ContentInfo | null = await this.resolveEpisodeSerial(extra.episode, extra.authorName);
      if (task.cancelled) {
        task.status = TaskStatus.CANCELLED;
        return;
      }
      if (resolved === null) {
        task.status = TaskStatus.FAILED;
        task.errorMessage = '分集播放地址解析失败，可点「重试」';
        this.onToast('「' + extra.episode.title + '」解析失败');
        this.tasks = this.tasks.slice();
        return;
      }
      extra.info = resolved;
    }
    if (extra.info === null) {
      task.status = TaskStatus.FAILED;
      task.errorMessage = '任务信息丢失';
      this.tasks = this.tasks.slice();
      return;
    }
    const info: ContentInfo = extra.info;
    const ctx = getContext(this) as common.UIAbilityContext;
    const isCollectionTask: boolean = extra.kind === 'COLLECTION' || extra.kind === 'COLLECTION_AUDIO';
    let outcome: DownloadOutcome = new DownloadOutcome();
    try {
      if (isCollectionTask) {
        outcome = await this.runCollectionTask(task, extra,
          extra.kind === 'COLLECTION_AUDIO' ? 'AUDIO' : 'CONTENT', outcome);
      } else {
        outcome = await DownloadManager.download(ctx, info, task, () => {
          this.uiTick();
        }, extra.selected, extra.kind);
      }
    } catch (e) {
      outcome.ok = false;
      outcome.error = '下载异常';
      LogStore.e('dl', '下载异常: ' + JSON.stringify(e));
    }
    if (task.cancelled) {
      task.status = TaskStatus.CANCELLED;
      for (let i = 0; i < task.savedPaths.length; i++) {
        DownloadManager.deleteFiles([task.savedPaths[i]]);
      }
      this.tasks = this.tasks.slice();
      return;
    }
    if (outcome.ok && task.savedPaths.length > 0) {
      task.status = TaskStatus.COMPLETED;
      task.progress = 1;
      if (!isCollectionTask) {
        task.doneFiles = task.totalFiles;
      }
      task.speedBytesPerSec = 0;
      task.etaSeconds = -1;
      this.saveHistory(task, info, extra);
      if (task.errorMessage.length > 0) {
        this.onToast('下载完成 ' + task.savedPaths.length + ' 个文件（' + task.errorMessage + '）');
      } else if (task.kind === 'AUDIO' || task.kind === 'COLLECTION_AUDIO') {
        this.onToast('音频下载完成，点「导出」保存到文件管理（导出后自动清理缓存）');
      } else if (isCollectionTask) {
        this.onToast('合集全部下载完成，点「保存至相册」一次性保存全部（保存后自动删除任务并清理缓存）');
      } else {
        this.onToast('下载完成，点「保存至相册」（保存后自动删除任务并清理缓存）');
      }
    } else {
      task.status = TaskStatus.FAILED;
      task.errorMessage = outcome.error.length > 0 ? outcome.error : '下载失败，稍后重试';
      this.onToast('下载失败：' + task.errorMessage);
    }
    this.tasks = this.tasks.slice();
  }

  private saveHistory(task: DownloadTask, info: ContentInfo, extra: TaskExtra): void {
    const h: HistoryItem = new HistoryItem();
    h.id = task.contentId;
    h.contentId = info.id;
    h.title = task.title;
    h.author = info.author;
    h.coverUrl = info.coverUrl;
    h.contentType = task.type;
    h.originalUrl = extra.rawLink.length > 0 ? extra.rawLink : this.inputUrl;
    h.downloadTime = Date.now();
    h.downloadedFiles = task.savedPaths.slice();
    h.source = info.platform;
    h.kind = extra.kind;
    h.authorSecUid = info.authorSecUid;
    HistoryStore.add(h, true);
  }

  onPause(task: DownloadTask): void {
    DownloadManager.pause(task);
    this.tasks = this.tasks.slice();
  }

  onResume(task: DownloadTask): void {
    DownloadManager.resume(task);
    this.tasks = this.tasks.slice();
  }

  async onCancel(task: DownloadTask): Promise<void> {
    task.cancelled = true;
    await DownloadManager.cancel(task);
    this.tasks = this.tasks.filter((t: DownloadTask) => t.id !== task.id);
    this.onToast('已取消下载并清理文件');
  }

  async onDeleteTask(task: DownloadTask): Promise<void> {
    if (task.status === TaskStatus.DOWNLOADING || task.status === TaskStatus.PAUSED || task.status === TaskStatus.PENDING) {
      await DownloadManager.cancel(task);
    }
    if (task.savedPaths.length > 0) {
      DownloadManager.deleteFiles(task.savedPaths);
    }
    // 删除下载任务只清理本地缓存文件，保留「最近保存」里的记录
    const ctx = getContext(this) as common.UIAbilityContext;
    DownloadManager.clearCache(ctx);
    if (task.savedPaths.length > 0) {
      HistoryStore.removeFiles(task.contentId, task.savedPaths);
    }
    this.tasks = this.tasks.filter((t: DownloadTask) => t.id !== task.id);
    this.extras.delete(task.id);
    this.refreshHistory();
    this.onToast('已删除任务和缓存文件，最近保存记录保留');
  }

  /** 保存/导出成功后：删掉任务与沙箱文件、清空缓存，只保留「最近保存」文字记录 */
  private async finishTaskAndCleanup(task: DownloadTask, successMessage: string): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    DownloadManager.deleteFiles(task.savedPaths);
    DownloadManager.clearCache(ctx);
    HistoryStore.clearFiles(task.contentId);
    this.tasks = this.tasks.filter((t: DownloadTask) => t.id !== task.id);
    this.extras.delete(task.id);
    this.tasks = this.tasks.slice();
    this.refreshHistory();
    this.onToast(successMessage);
  }

  onClearHistory(): void {
    HistoryStore.clear();
    this.refreshHistory();
    this.showClearConfirm = false;
    this.onToast('已清空最近保存记录');
  }

  async onRetry(task: DownloadTask): Promise<void> {
    const extra: TaskExtra | undefined = this.extras.get(task.id);
    if (extra === undefined || (extra.info === null && extra.episode === null)) {
      if (task.originalUrl.length > 0) {
        this.inputUrl = task.originalUrl;
        this.onToast('正在重新解析…');
        await this.parseAndMaybeDownload();
        if (this.preview !== null) {
          this.startDownload(this.preview, null, 'CONTENT');
        }
      }
      return;
    }
    // 合集重试时先清掉上次已下好的文件，避免重复占空间
    if ((task.kind === 'COLLECTION' || task.kind === 'COLLECTION_AUDIO') && task.savedPaths.length > 0) {
      DownloadManager.deleteFiles(task.savedPaths);
      HistoryStore.removeFiles(task.contentId, task.savedPaths);
      this.refreshHistory();
    }
    task.status = TaskStatus.PENDING;
    task.errorMessage = '';
    task.progress = 0;
    task.savedPaths = [];
    task.doneFiles = 0;
    task.cancelled = false;
    task.savedToGallery = false;
    this.tasks = this.tasks.slice();
    this.runTask(task);
  }

  async saveTaskToGallery(task: DownloadTask, result: SaveButtonOnClickResult): Promise<void> {
    if (result !== SaveButtonOnClickResult.SUCCESS) {
      this.onToast('没有拿到相册写入授权，请再点一次');
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const count: number = await saveFilesToGallery(ctx, task.savedPaths);
    if (count > 0) {
      await this.finishTaskAndCleanup(task, '已存入相册 ' + count + ' 个文件，任务已删除并清理缓存');
    } else {
      this.onToast('存入相册失败，任务和文件已保留，可重试或导出');
    }
  }

  async exportTask(task: DownloadTask): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const n: number = await exportFiles(ctx, task.savedPaths);
    if (n > 0) {
      await this.finishTaskAndCleanup(task, '已导出 ' + n + ' 个文件，任务已删除并清理缓存');
    } else {
      this.onToast('已取消导出');
    }
  }

  /* ------------------------------ 预览操作 ------------------------------ */

  private isSelected(i: number): boolean {
    return this.selectedImages.includes(i);
  }

  private toggleImage(i: number): void {
    if (this.selectedImages.includes(i)) {
      this.selectedImages = this.selectedImages.filter((x: number) => x !== i);
    } else {
      this.selectedImages = this.selectedImages.concat([i]);
    }
  }

  private selectAllImages(): void {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return;
    }
    if (this.selectedImages.length === info.imageUrls.length) {
      this.selectedImages = [];
    } else {
      const all: number[] = [];
      for (let i = 0; i < info.imageUrls.length; i++) {
        all.push(i);
      }
      this.selectedImages = all;
    }
  }

  /** 图集里带实况视频的下标（可按当前勾选过滤） */
  private liveIndicesOf(info: ContentInfo, selected: number[] | null): number[] {
    const out: number[] = [];
    for (let i = 0; i < info.animatedUrls.length; i++) {
      if (info.animatedUrls[i].length > 0 && (selected === null || selected.includes(i))) {
        out.push(i);
      }
    }
    return out;
  }

  private selectedLiveIndices(): number[] {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return [];
    }
    return this.liveIndicesOf(info, this.selectedImages);
  }

  /** 只下载实况视频（不下载图片）：优先按已勾选里带实况的图，没勾或勾选里没有实况则下全部实况 */
  private downloadPreviewLiveVideos(): void {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return;
    }
    const picked: number[] = this.liveIndicesOf(info, this.selectedImages);
    const all: number[] = this.liveIndicesOf(info, null);
    if (all.length === 0) {
      this.onToast('这个图集里没有实况视频');
      return;
    }
    const sel: number[] | null = picked.length > 0 ? picked : null;
    this.startDownload(info, sel, 'LIVEVIDEO');
  }

  /** 单独下载音频：视频从音轨提取；图集没有独立音轨，提示不可用 */
  private downloadPreviewAudio(): void {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return;
    }
    if (info.type !== ContentType.VIDEO) {
      if (info.type === ContentType.IMAGE_COLLECTION && info.liveCount() > 0) {
        this.onToast('图集没有独立音频，可点「下载实况视频」保存视频片段');
      } else {
        this.onToast('只有视频可以单独提取音频');
      }
      return;
    }
    this.startDownload(info, null, 'AUDIO');
  }

  private downloadPreviewContent(): void {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return;
    }
    if (info.type === ContentType.IMAGE_COLLECTION) {
      if (this.selectedImages.length === 0) {
        this.onToast('先勾选要下载的图片');
        return;
      }
      const total: number = info.imageUrls.length;
      const sel: number[] | null = this.selectedImages.length === total ? null : this.selectedImages.slice();
      this.startDownload(info, sel, 'CONTENT');
    } else if (info.hasCollection()) {
      if (this.collectionSelected.length === 0) {
        this.onToast('先勾选要下载的分集');
        return;
      }
      this.startCollectionDownload(info, this.collectionSelected.slice(), 'CONTENT');
    } else {
      this.startDownload(info, null, 'CONTENT');
    }
  }

  private openPlayer(): void {
    const info: ContentInfo | null = this.preview;
    if (info === null || info.videoUrl.length === 0) {
      return;
    }
    this.playerQueue = [info.videoUrl];
    this.playerQueueTitles = [info.title];
    this.playerQueueIdx = 0;
    this.playerIsPlaying = false;
    this.playerErrorText = '';
    this.playerControlsVisible = true;
    this.playerTitle = info.title;
    this.playerUrl = info.videoUrl;
  }

  private closePlayer(): void {
    this.playerUrl = '';
    this.playerErrorText = '';
    this.playerIsPlaying = false;
  }

  private onPlayerFinish(): void {
    this.playerIsPlaying = false;
  }

  private onPlayerError(): void {
    LogStore.w('player', '视频播放出错：' + this.playerTitle);
    this.playerErrorText = '播放出错，可点「关闭」返回重试';
  }

  private openViewer(index: number): void {
    this.viewerIndex = index;
    this.viewerOpen = true;
  }

  private statusColor(s: TaskStatus): string {
    const p: Palette = this.pal();
    if (s === TaskStatus.COMPLETED) {
      return p.success;
    }
    if (s === TaskStatus.FAILED) {
      return p.danger;
    }
    if (s === TaskStatus.PAUSED) {
      return p.warn;
    }
    return p.sub;
  }

  private taskMeta(t: DownloadTask): string {
    if (t.status === TaskStatus.FAILED) {
      return t.errorMessage.length > 0 ? t.errorMessage : '下载失败';
    }
    if (t.status === TaskStatus.COMPLETED) {
      let s: string = '已完成 · ' + t.savedPaths.length + ' 个文件';
      if (t.errorMessage.length > 0) {
        s += ' · ' + t.errorMessage;
      }
      return s;
    }
    if (t.status === TaskStatus.PAUSED) {
      return '已暂停 · ' + Math.floor(t.progress * 100) + '%';
    }
    if (t.status === TaskStatus.PENDING) {
      return '排队中…';
    }
    const parts: string[] = [];
    if (t.totalFiles > 1) {
      parts.push(t.doneFiles + '/' + t.totalFiles + ' 个');
    } else {
      parts.push(Math.floor(t.progress * 100) + '%');
    }
    if (t.downloadedBytes > 0) {
      parts.push(formatBytes(t.downloadedBytes));
    }
    if (t.speedBytesPerSec > 0) {
      parts.push(formatBytes(t.speedBytesPerSec) + '/s');
    }
    if (t.etaSeconds > 0) {
      parts.push('剩 ' + t.etaSeconds + 's');
    }
    return parts.join(' · ');
  }

  private previewKindText(): string {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return '';
    }
    let s: string = infoKindLabel(info);
    if (info.type === ContentType.VIDEO && info.duration > 0) {
      s += ' · ' + formatDuration(info.duration);
    }
    return s;
  }

  private platformLabel(): string {
    const info: ContentInfo | null = this.preview;
    if (info !== null && info.platform === 'bilibili') {
      return 'B站';
    }
    return '抖音';
  }

  private recentBadge(h: HistoryItem): string {
    let label: string = '视频';
    if (h.kind === 'COLLECTION') {
      label = '合集';
    } else if (h.kind === 'COLLECTION_AUDIO') {
      label = '合集音频';
    } else if (h.kind === 'AUDIO') {
      label = '音频';
    } else if (h.kind === 'COVER') {
      label = '封面';
    } else if (h.kind === 'LIVEVIDEO') {
      label = '实况视频';
    } else if (h.contentType === ContentType.IMAGE_COLLECTION) {
      label = '图集';
    } else if (h.contentType === ContentType.AUDIO) {
      label = '音频';
    }
    return (h.source === 'bilibili' ? 'B站 · ' : '抖音 · ') + label;
  }

  private previewSizeText(): string {
    const info: ContentInfo | null = this.preview;
    if (info === null || info.width <= 0 || info.height <= 0) {
      return '';
    }
    return info.width + '×' + info.height;
  }

  private qualityRowTitle(): string {
    return (this.preview !== null && this.preview.type === ContentType.IMAGE_COLLECTION) ? '图片画质' : '视频画质';
  }

  /** 明确画质设置只作用于视频/图片，音频单独按各自规则获取 */
  private qualityRowHint(): string {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return '';
    }
    if (info.type === ContentType.IMAGE_COLLECTION) {
      return '仅影响图片清晰度';
    }
    if (info.platform === 'bilibili') {
      return '仅影响视频 · 音频默认最高 AAC' +
        (info.audioBitrateKbps > 0 ? (' ' + info.audioBitrateKbps + 'kbps') : '');
    }
    return '仅影响视频 · 音频默认提取原声';
  }

  private audioHintText(): string {
    const info: ContentInfo | null = this.preview;
    if (info === null) {
      return '';
    }
    if (info.platform === 'bilibili') {
      let s: string = '音频：「下载音频」默认保存最高码率 AAC 音轨' +
        (info.audioBitrateKbps > 0 ? ('（' + info.audioBitrateKbps + ' kbps）') : '') +
        '；视频为音视频合流 MP4';
      if (info.hasCollection()) {
        s += '。「下载音频」只取当前视频，合集音频用上方「下载所选音频」';
      }
      return s;
    }
    return '音频：「下载音频」优先提取视频原声（不跟随视频画质），失败时回退背景音乐';
  }

  private viewerUrls(): string[] {
    const info: ContentInfo | null = this.preview;
    return info === null ? [] : info.imageUrls;
  }

  /* ------------------------------ UI ------------------------------ */

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Scroll() {
        Column() {
          this.headerSection()
          this.inputSection()
          if (this.errorText.length > 0) {
            this.errorSection()
          }
          if (this.preview !== null) {
            this.previewSection()
          }
          if (this.tasks.length > 0) {
            this.tasksSection()
          }
          this.recentSection()
          Blank().height(40)
        }
        .width('100%')
        .padding({ left: 20, right: 20 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
      .edgeEffect(EdgeEffect.Spring)

      if (this.showQuality) {
        this.qualityOverlay()
      }
      if (this.showMulti) {
        this.multiOverlay()
      }
      if (this.showClearConfirm) {
        this.clearConfirmOverlay()
      }
      if (this.playerUrl.length > 0) {
        this.playerOverlay()
      }
      if (this.viewerOpen) {
        this.viewerOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

@Builder
  headerSection() {
    Row() {
      Image($r('app.media.app_icon'))
        .width(46)
        .height(46)
        .borderRadius(14)
        .objectFit(ImageFit.Cover)
      Column() {
        Row() {
          Text('拾影')
            .fontSize(27)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pal().text)
          Text('鸿蒙版')
            .fontSize(10)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().accent)
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .backgroundColor(this.pal().accentSoft)
            .borderRadius(8)
            .margin({ left: 8 })
        }
        .alignItems(VerticalAlign.Center)
        Text('把喜欢的视频与声音收进来')
          .fontSize(12)
          .fontColor(this.pal().sub)
          .margin({ top: 4 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12 })
      Text('抖音 · B站')
        .fontSize(11)
        .fontColor(this.pal().sub)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .backgroundColor(this.pal().surface)
        .border({ width: 1, color: this.pal().line })
        .borderRadius(14)
        .margin({ left: 8 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: 20, bottom: 4 })
  }

  @Builder
  inputSection() {
    Column() {
      Row() {
        Text('粘贴分享链接')
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
        Blank()
        if (this.inputUrl.length > 0) {
          Text('清空')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().accent)
            .padding({ left: 10, top: 4, bottom: 4 })
            .onClick(() => {
              this.inputUrl = '';
              this.preview = null;
              this.collectionSelected = [];
              this.errorText = '';
              this.clipboardHint = '';
            })
        } else {
          Text('支持抖音 / B站')
            .fontSize(11)
            .fontColor(this.pal().faint)
        }
      }
      .width('100%')
      .margin({ bottom: 10 })

      TextInput({ text: this.inputUrl, placeholder: '粘贴分享链接或整段分享文案' })
        .width('100%')
        .height(56)
        .fontSize(15)
        .fontColor(this.pal().text)
        .placeholderColor(this.pal().faint)
        .backgroundColor(this.pal().inputBg)
        .borderRadius(16)
        .padding({ left: 16, right: 16 })
        .maxLength(2000)
        .onChange((v: string) => {
          this.inputUrl = v;
        })

      if (this.clipboardHint.length > 0) {
        Row() {
          Text('●')
            .fontSize(7)
            .fontColor(this.pal().accent)
            .margin({ right: 6 })
          Text(this.clipboardHint)
            .fontSize(12)
            .fontColor(this.pal().sub)
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 2, right: 2, top: 10 })
      }

      Row() {
        // 安全控件：系统要求样式/字号走默认，避免授权回调 code=2
        PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
          .width('48%')
          .height(48)
          .fontColor(this.pal().onAccent)
          .iconColor(this.pal().onAccent)
          .backgroundColor(this.pal().accent)
          .borderRadius(24)
          .onClick((event: ClickEvent, result: PasteButtonOnClickResult, error?: BusinessError<void>) => {
            if (result !== PasteButtonOnClickResult.SUCCESS) {
              LogStore.w('ui', 'PasteButton 校验失败 code=' + (error !== undefined ? String(error.code) : '-'));
              this.onToast('系统未允许本次粘贴，请再点一次「粘贴」');
              return;
            }
            this.pasteFromClipboard();
          })
        Button(this.parsing ? '解析中…' : (this.preview !== null ? '重新解析' : '解析链接'))
          .height(48)
          .width('48%')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().onAccent)
          .backgroundColor(this.pal().accent)
          .borderRadius(24)
          .margin({ left: 10 })
          .enabled(!this.parsing)
          .onClick(() => {
            this.parseAndMaybeDownload();
          })
      }
      .width('100%')
      .margin({ top: 12 })
    }
    .width('100%')
    .padding(16)
    .backgroundColor(this.pal().surface)
    .border({ width: 1, color: this.pal().line })
    .borderRadius(22)
    .margin({ top: 18 })
  }

  @Builder
  errorSection() {
    Row() {
      Text('!')
        .fontSize(12)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().danger)
        .width(22)
        .height(22)
        .textAlign(TextAlign.Center)
        .backgroundColor(this.pal().surfaceAlt)
        .borderRadius(11)
        .margin({ right: 10 })
      Text(this.errorText)
        .fontSize(13)
        .fontColor(this.pal().danger)
        .layoutWeight(1)
      Text('重试')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.pal().accent)
        .padding({ left: 12, right: 12, top: 7, bottom: 7 })
        .backgroundColor(this.pal().accentSoft)
        .borderRadius(15)
        .margin({ left: 8 })
        .onClick(() => {
          this.parseAndMaybeDownload();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding(14)
    .backgroundColor(this.pal().surface)
    .border({ width: 1, color: this.pal().line })
    .borderRadius(18)
    .margin({ top: 12 })
  }

  @Builder
  previewSection() {
    Column() {
      Row() {
        Text('✓')
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .width(22)
          .height(22)
          .textAlign(TextAlign.Center)
          .backgroundColor(this.pal().success)
          .borderRadius(11)
        Text('解析成功')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().success)
          .margin({ left: 8 })
        Text(this.platformLabel())
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().accent)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor(this.pal().accentSoft)
          .borderRadius(10)
          .margin({ left: 8 })
        Blank()
        Text(this.previewKindText())
          .fontSize(12)
          .fontColor(this.pal().sub)
      }
      .width('100%')

      Text(this.preview !== null ? this.preview.title : '')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.pal().text)
        .lineHeight(24)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 14 })

      Row() {
        Text('@' + (this.preview !== null ? this.preview.author : ''))
          .fontSize(13)
          .fontColor(this.pal().sub)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.previewSizeText().length > 0) {
          Text(this.previewSizeText())
            .fontSize(12)
            .fontColor(this.pal().faint)
            .margin({ left: 8 })
        }
        if (this.preview !== null && this.preview.diggCount > 0) {
          Text('♥ ' + this.preview.diggCount)
            .fontSize(12)
            .fontColor(this.pal().faint)
            .margin({ left: 10 })
        }
      }
      .width('100%')
      .margin({ top: 6 })

      if (this.preview !== null && this.preview.hasCollection()) {
        this.collectionSection()
      }

      if (this.preview !== null && this.preview.type === ContentType.IMAGE_COLLECTION) {
        Row() {
          Text('选择要保存的图片')
            .fontSize(12)
            .fontColor(this.pal().sub)
          Text('已选 ' + this.selectedImages.length + '/' + this.preview.imageUrls.length)
            .fontSize(12)
            .fontColor(this.pal().text)
            .margin({ left: 8 })
          Blank()
          Text(this.selectedImages.length === this.preview.imageUrls.length ? '取消全选' : '全选')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().accent)
            .padding({ left: 8, top: 4, bottom: 4 })
            .onClick(() => {
              this.selectAllImages();
            })
        }
        .width('100%')
        .margin({ top: 12, bottom: 8 })

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.preview.imageUrls, (url: string, idx: number) => {
            Text((idx + 1).toString())
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.isSelected(idx) ? this.pal().onAccent : this.pal().sub)
              .width(44)
              .height(44)
              .textAlign(TextAlign.Center)
              .backgroundColor(this.isSelected(idx) ? this.pal().accent : this.pal().surfaceAlt)
              .border({ width: 1, color: this.isSelected(idx) ? this.pal().accent : this.pal().line })
              .borderRadius(14)
              .margin({ right: 8, bottom: 8 })
              .onClick(() => {
                this.toggleImage(idx);
              })
          }, (url: string, idx: number) => idx + '_' + (this.isSelected(idx) ? '1' : '0') + '_' + url.substring(url.length - 10))
        }
        .width('100%')
      }

      Row() {
        Column() {
          Text(this.qualityRowTitle())
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().text)
          Text(this.qualityRowHint())
            .fontSize(11)
            .fontColor(this.pal().sub)
            .margin({ top: 3 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ right: 8 })
        Text(this.qualityLabel)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
        Text('›')
          .fontSize(16)
          .fontColor(this.pal().faint)
          .margin({ left: 4 })
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 10, bottom: 10 })
      .backgroundColor(this.pal().surfaceAlt)
      .borderRadius(14)
      .margin({ top: 6, bottom: 12 })
      .onClick(() => {
        this.showQuality = true;
      })

      Row({ space: 8 }) {
        Button(this.primaryBtnLabel())
          .height(50)
          .layoutWeight(1)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().onAccent)
          .backgroundColor(this.pal().accent)
          .borderRadius(25)
          .padding({ left: 0, right: 0 })
          .enabled(this.primaryBtnEnabled())
          .onClick(() => {
            this.downloadPreviewContent();
          })
        if (this.preview !== null && this.preview.type === ContentType.VIDEO) {
          Button('下载音频')
            .height(50)
            .layoutWeight(1)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().accent)
            .backgroundColor(this.pal().accentSoft)
            .borderRadius(25)
            .padding({ left: 0, right: 0 })
            .onClick(() => {
              this.downloadPreviewAudio();
            })
        }
        if (this.preview !== null && this.preview.type === ContentType.IMAGE_COLLECTION &&
          this.preview.liveCount() > 0) {
          Button('实况视频')
            .height(50)
            .layoutWeight(1)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().accent)
            .backgroundColor(this.pal().accentSoft)
            .borderRadius(25)
            .padding({ left: 0, right: 0 })
            .onClick(() => {
              this.downloadPreviewLiveVideos();
            })
        }
        Button('下载封面')
          .height(50)
          .layoutWeight(1)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().accent)
          .backgroundColor(this.pal().accentSoft)
          .borderRadius(25)
          .padding({ left: 0, right: 0 })
          .onClick(() => {
            if (this.preview !== null) {
              this.startDownload(this.preview, null, 'COVER');
            }
          })
      }
      .width('100%')

      if (this.preview !== null && this.preview.type === ContentType.IMAGE_COLLECTION &&
        this.preview.liveCount() > 0) {
        Text('「实况视频」只保存动态片段，不下载图片' +
          (this.selectedLiveIndices().length > 0 ? ('（已选 ' + this.selectedLiveIndices().length + ' 段）') : ''))
          .fontSize(11)
          .fontColor(this.pal().faint)
          .width('100%')
          .margin({ top: 8 })
      }
      if (this.preview !== null && this.preview.type === ContentType.VIDEO) {
        Text(this.audioHintText())
          .fontSize(11)
          .fontColor(this.pal().faint)
          .lineHeight(16)
          .width('100%')
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.pal().surface)
    .border({ width: 1, color: this.pal().line })
    .borderRadius(22)
    .margin({ top: 14 })
  }

  @Builder
  collectionSection() {
    Column() {
      Row() {
        Text(this.collectionSummary())
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text('已选 ' + this.collectionSelected.length + '/' + this.collCount())
          .fontSize(11)
          .fontColor(this.pal().sub)
          .margin({ left: 8 })
        Text(this.collectionSelected.length === this.collCount() ? '取消全选' : '全选')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().accent)
          .padding({ left: 10, top: 4, bottom: 4 })
          .onClick(() => {
            this.toggleCollAll();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 10 })

      List({ space: 6 }) {
        ForEach(this.collItems(), (ep: BiliEpisode, idx: number) => {
          ListItem() {
            Row() {
              Text(this.isCollSelected(idx) ? '✓' : (idx + 1).toString())
                .fontSize(11)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.isCollSelected(idx) ? this.pal().onAccent : this.pal().sub)
                .width(26)
                .height(26)
                .textAlign(TextAlign.Center)
                .backgroundColor(this.isCollSelected(idx) ? this.pal().accent : this.pal().surfaceAlt)
                .border({ width: 1, color: this.isCollSelected(idx) ? this.pal().accent : this.pal().line })
                .borderRadius(13)
              Text(ep.title)
                .fontSize(12)
                .fontWeight(this.isCollSelected(idx) ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.isCollSelected(idx) ? this.pal().text : this.pal().sub)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
                .margin({ left: 10 })
              if (idx === this.collCurrent()) {
                Text('当前')
                  .fontSize(10)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.pal().accent)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor(this.pal().accentSoft)
                  .borderRadius(8)
                  .margin({ left: 6 })
              }
              if (ep.duration > 0) {
                Text(formatDuration(ep.duration))
                  .fontSize(11)
                  .fontColor(this.pal().faint)
                  .margin({ left: 8 })
              }
              Text('↓')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.pal().accent)
                .width(28)
                .height(28)
                .textAlign(TextAlign.Center)
                .backgroundColor(this.pal().accentSoft)
                .borderRadius(14)
                .margin({ left: 6 })
                .onClick(() => {
                  this.downloadOneEpisode(idx);
                })
            }
            .width('100%')
            .height(46)
            .padding({ left: 8, right: 8 })
            .backgroundColor(this.pal().surface)
            .borderRadius(12)
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              this.toggleColl(idx);
            })
          }
        }, (ep: BiliEpisode, idx: number) => idx + '_' + ep.bvid + '_' + (this.isCollSelected(idx) ? '1' : '0') +
          '_' + (idx === this.collCurrent() ? 'c' : ''))
      }
      .width('100%')
      .height(this.collectionListHeight())
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)

      Row() {
        Text('勾选集数后「下载合集」合成一个任务，下完一次保存；点 ↓ 单独下载该集')
          .fontSize(11)
          .fontColor(this.pal().faint)
          .layoutWeight(1)
        Text('下载所选音频')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().accent)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .backgroundColor(this.pal().accentSoft)
          .borderRadius(14)
          .margin({ left: 8 })
          .onClick(() => {
            this.downloadCollectionAudio();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.pal().surfaceAlt)
    .border({ width: 1, color: this.pal().line })
    .borderRadius(16)
    .margin({ top: 12 })
  }

  @Builder
  tasksSection() {
    Column() {
      Row() {
        Text('下载任务')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
        Text(this.tasks.length.toString())
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().accent)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .backgroundColor(this.pal().accentSoft)
          .borderRadius(9)
          .margin({ left: 8 })
      }
      .width('100%')
      .margin({ top: 20, bottom: 10 })

      ForEach(this.tasks, (t: DownloadTask) => {
        this.taskCard(t)
      }, (t: DownloadTask) => t.id + '_' + t.status + '_' + Math.floor(t.progress * 50) + '_' + t.savedPaths.length
        + '_' + t.errorMessage.length + '_' + (t.savedToGallery ? '1' : '0'))
    }
    .width('100%')
  }

  @Builder
  taskCard(t: DownloadTask) {
    Column() {
      Row() {
        Text(t.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(taskStatusLabel(t.status))
          .fontSize(12)
          .fontColor(this.statusColor(t.status))
          .margin({ left: 8 })
      }
      .width('100%')

      if (t.status === TaskStatus.DOWNLOADING || t.status === TaskStatus.PAUSED || t.status === TaskStatus.PENDING) {
        Progress({ value: Math.floor(t.progress * 100), total: 100, type: ProgressType.Linear })
          .width('100%')
          .height(5)
          .color(this.pal().accent)
          .backgroundColor(this.pal().line)
          .margin({ top: 12 })
      }

      Text(this.taskMeta(t))
        .fontSize(12)
        .fontColor(t.status === TaskStatus.FAILED ? this.pal().danger : this.pal().sub)
        .width('100%')
        .margin({ top: 8 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Row() {
        if (t.status === TaskStatus.DOWNLOADING) {
          this.statusAction('暂停', () => {
            this.onPause(t);
          })
          this.statusAction('取消', () => {
            this.onCancel(t);
          })
        } else if (t.status === TaskStatus.PAUSED) {
          this.statusAction('继续', () => {
            this.onResume(t);
          })
          this.statusAction('取消', () => {
            this.onCancel(t);
          })
        } else if (t.status === TaskStatus.PENDING) {
          this.statusAction('取消', () => {
            this.onCancel(t);
          })
        } else if (t.status === TaskStatus.FAILED) {
          this.statusAction('重试', () => {
            this.onRetry(t);
          })
          this.statusAction('删除', () => {
            this.onDeleteTask(t);
          })
        } else if (t.status === TaskStatus.COMPLETED) {
          if (t.type === ContentType.AUDIO) {
            Text('音频已存本地')
              .fontSize(12)
              .fontColor(this.pal().success)
              .padding({ left: 4, right: 8, top: 6, bottom: 6 })
          } else if (!t.savedToGallery) {
            SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_TO_GALLERY, buttonType: ButtonType.Capsule })
              .height(34)
              .onClick((event: ClickEvent, result: SaveButtonOnClickResult) => {
                this.saveTaskToGallery(t, result);
              })
          } else {
            Text('已存相册')
              .fontSize(12)
              .fontColor(this.pal().success)
              .padding({ left: 8, right: 8, top: 6, bottom: 6 })
          }
          this.statusAction('导出', () => {
            this.exportTask(t);
          })
          this.statusAction('删除', () => {
            this.onDeleteTask(t);
          })
        }
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(16)
    .backgroundColor(this.pal().surface)
    .border({ width: 1, color: this.pal().line })
    .borderRadius(20)
    .margin({ bottom: 10 })
  }

  @Builder
  statusAction(label: string, action: () => void) {
    Text(label)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.pal().sub)
      .height(34)
      .padding({ left: 14, right: 14 })
      .backgroundColor(this.pal().surfaceAlt)
      .borderRadius(17)
      .margin({ right: 8 })
      .onClick(() => {
        action();
      })
  }

  @Builder
  recentSection() {
    Column() {
      Row() {
        Text('最近保存')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
        Text('累计 ' + this.stats.total + ' 条')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().accent)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor(this.pal().accentSoft)
          .borderRadius(10)
          .margin({ left: 8 })
        Blank()
        Text('清空')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().sub)
          .height(30)
          .padding({ left: 12, right: 12 })
          .backgroundColor(this.pal().surface)
          .border({ width: 1, color: this.pal().line })
          .borderRadius(15)
          .opacity(this.recent.length > 0 ? 1 : 0.45)
          .onClick(() => {
            if (this.recent.length > 0) {
              this.showClearConfirm = true;
            } else {
              this.onToast('最近保存记录已经是空的');
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 20, bottom: 10 })

      if (this.recent.length === 0) {
        Column() {
          Text('↓')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pal().accent)
            .width(46)
            .height(46)
            .textAlign(TextAlign.Center)
            .backgroundColor(this.pal().accentSoft)
            .borderRadius(23)
          Text('还没有保存记录')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.pal().text)
            .margin({ top: 12 })
          Text('解析一条链接，下载完成后会单独记录在这里')
            .fontSize(12)
            .fontColor(this.pal().faint)
            .margin({ top: 6 })
        }
        .width('100%')
        .padding({ top: 26, bottom: 26 })
        .backgroundColor(this.pal().surface)
        .border({ width: 1, color: this.pal().line })
        .borderRadius(20)
      } else {
        ForEach(this.recent, (h: HistoryItem) => {
          Column() {
            Row() {
              Text(this.recentBadge(h))
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.pal().sub)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .backgroundColor(this.pal().surfaceAlt)
                .borderRadius(10)
              Blank()
              Text(formatDate(h.downloadTime))
                .fontSize(11)
                .fontColor(this.pal().faint)
            }
            .width('100%')
            Text(h.title)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.pal().text)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 9 })
            Text('@' + h.author)
              .fontSize(12)
              .fontColor(this.pal().sub)
              .margin({ top: 5 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .backgroundColor(this.pal().surface)
          .border({ width: 1, color: this.pal().line })
          .borderRadius(18)
          .margin({ bottom: 10 })
        }, (h: HistoryItem) => h.id + '_' + h.downloadTime)
      }
    }
    .width('100%')
  }

  /* ------------------------------ 浮层 ------------------------------ */

  @Builder
  qualityOverlay() {
    Column() {
      Blank().layoutWeight(1).width('100%').onClick(() => {
        this.showQuality = false;
      })
      Column() {
        Row() {
          Column()
            .width(38)
            .height(4)
            .backgroundColor(this.pal().line)
            .borderRadius(2)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: 16 })
        Text('下载画质')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
          .width('100%')
          .margin({ bottom: 4 })
        Text('只影响视频或图片清晰度；音频单独按最高规则获取，不跟随此设置')
          .fontSize(12)
          .fontColor(this.pal().sub)
          .width('100%')
          .margin({ bottom: 10 })
        ForEach(SAVE_QUALITIES, (q: SaveQualityOption) => {
          Row() {
            Column() {
              Text(q.label)
                .fontSize(15)
                .fontColor(this.pal().text)
              Text(q.description)
                .fontSize(12)
                .fontColor(this.pal().sub)
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            if (saveQualityLabel(SettingsService.saveQuality()) === q.label) {
              Text('✓')
                .fontSize(16)
                .fontColor(this.pal().success)
            }
          }
          .width('100%')
          .padding({ top: 12, bottom: 12 })
          .onClick(() => {
            SettingsService.setSaveQuality(q.key);
            this.refreshSettings();
            this.showQuality = false;
            this.onToast('下载画质已设为「' + q.label + '」');
          })
        }, (q: SaveQualityOption) => q.key)
      }
      .width('100%')
      .padding({ left: 22, right: 22, top: 16, bottom: 30 })
      .backgroundColor(this.pal().surface)
      .borderRadius({ topLeft: 26, topRight: 26 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().overlay)
  }

  @Builder
  multiOverlay() {
    Column() {
      Blank().layoutWeight(1)
      Column() {
        Row() {
          Column()
            .width(38)
            .height(4)
            .backgroundColor(this.pal().line)
            .borderRadius(2)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: 16 })
        Text('检测到 ' + this.multiLinks.length + ' 条链接')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
          .width('100%')
        Text('可以全部解析并加入下载，失败的会单独跳过。')
          .fontSize(13)
          .fontColor(this.pal().sub)
          .width('100%')
          .margin({ top: 8, bottom: 18 })
        Button('全部解析并加入下载')
          .width('100%')
          .height(50)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().onAccent)
          .backgroundColor(this.pal().accent)
          .borderRadius(25)
          .onClick(() => {
            this.onMultiAll();
          })
        Button('只解析第一条')
          .width('100%')
          .height(50)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().accent)
          .backgroundColor(this.pal().accentSoft)
          .borderRadius(25)
          .margin({ top: 10 })
          .onClick(() => {
            this.onMultiFirst();
          })
        Text('取消')
          .fontSize(14)
          .fontColor(this.pal().sub)
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 14, bottom: 4 })
          .onClick(() => {
            this.showMulti = false;
          })
      }
      .width('100%')
      .padding({ left: 22, right: 22, top: 16, bottom: 20 })
      .backgroundColor(this.pal().surface)
      .borderRadius({ topLeft: 26, topRight: 26 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().overlay)
  }

  @Builder
  clearConfirmOverlay() {
    Column() {
      Blank().layoutWeight(1).onClick(() => {
        this.showClearConfirm = false;
      })
      Column() {
        Row() {
          Column()
            .width(38)
            .height(4)
            .backgroundColor(this.pal().line)
            .borderRadius(2)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: 16 })
        Text('清空最近保存记录')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
          .width('100%')
        Text('只清空最近保存列表与累计次数，不会删除已经保存到相册或导出的文件，也不影响下载任务。')
          .fontSize(13)
          .fontColor(this.pal().sub)
          .width('100%')
          .margin({ top: 8, bottom: 18 })
        Button('确认清空')
          .width('100%')
          .height(50)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .backgroundColor(this.pal().danger)
          .borderRadius(25)
          .onClick(() => {
            this.onClearHistory();
          })
        Button('取消')
          .width('100%')
          .height(50)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.pal().text)
          .backgroundColor(this.pal().surfaceAlt)
          .borderRadius(25)
          .margin({ top: 10 })
          .onClick(() => {
            this.showClearConfirm = false;
          })
      }
      .width('100%')
      .padding({ left: 22, right: 22, top: 16, bottom: 24 })
      .backgroundColor(this.pal().surface)
      .borderRadius({ topLeft: 26, topRight: 26 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pal().overlay)
  }

  @Builder
  playerOverlay() {
    Column() {
      Row() {
        Text(this.playerTitle)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text('关闭')
          .fontSize(14)
          .fontColor('#FFFFFF')
          .padding({ left: 14 })
          .onClick(() => {
            this.closePlayer();
          })
      }
      .width('100%')
      .padding({ top: 14, bottom: 14, left: 16, right: 16 })
      Video({ src: this.playerUrl, controller: this.videoController })
        .width('100%')
        .aspectRatio(16 / 9)
        .controls(true)
        .autoPlay(true)
        .objectFit(ImageFit.Contain)
        .onStart(() => {
          this.playerIsPlaying = true;
        })
        .onPause(() => {
          this.playerIsPlaying = false;
        })
        .onFinish(() => {
          this.onPlayerFinish();
        })
        .onError(() => {
          this.onPlayerError();
        })
      if (this.playerErrorText.length > 0) {
        Text(this.playerErrorText)
          .fontSize(12)
          .fontColor('#FF8FA3')
          .margin({ top: 12 })
      }
      Blank()
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }

  @Builder
  viewerOverlay() {
    Column() {
      Row() {
        Text((this.viewerIndex + 1) + ' / ' + this.viewerUrls().length)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
        Text('关闭')
          .fontSize(14)
          .fontColor('#FFFFFF')
          .onClick(() => {
            this.viewerOpen = false;
          })
      }
      .width('100%')
      .padding({ top: 14, bottom: 14, left: 16, right: 16 })
      Blank()
      if (this.viewerUrls().length > 0) {
        Image(this.viewerUrls()[this.viewerIndex])
          .width('100%')
          .layoutWeight(1)
          .objectFit(ImageFit.Contain)
      }
      Blank()
      Row() {
        Text('上一张')
          .fontSize(14)
          .fontColor('#FFFFFF')
          .padding(14)
          .onClick(() => {
            const n: number = this.viewerUrls().length;
            if (n > 0 && this.viewerIndex > 0) {
              this.viewerIndex--;
            }
          })
        Blank()
        Text('下一张')
          .fontSize(14)
          .fontColor('#FFFFFF')
          .padding(14)
          .onClick(() => {
            const n: number = this.viewerUrls().length;
            if (n > 0 && this.viewerIndex < n - 1) {
              this.viewerIndex++;
            }
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 20 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}