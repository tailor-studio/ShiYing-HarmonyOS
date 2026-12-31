/**
 * 数据模型：对应安卓版 Models.kt / HistoryEntity。
 */
export enum ContentType {
  VIDEO = 0,
  IMAGE_COLLECTION = 1,
  LIVE = 2,
  AUDIO = 3
}

export function contentTypeLabel(t: ContentType): string {
  if (t === ContentType.VIDEO) {
    return '视频';
  }
  if (t === ContentType.IMAGE_COLLECTION) {
    return '图集';
  }
  if (t === ContentType.LIVE) {
    return '实况';
  }
  return '音频';
}

export function contentTypeFromName(name: string): ContentType {
  if (name === 'IMAGE_COLLECTION') {
    return ContentType.IMAGE_COLLECTION;
  }
  if (name === 'LIVE') {
    return ContentType.LIVE;
  }
  if (name === 'AUDIO') {
    return ContentType.AUDIO;
  }
  return ContentType.VIDEO;
}

export enum TaskStatus {
  PENDING = 0,
  DOWNLOADING = 1,
  COMPLETED = 2,
  FAILED = 3,
  PAUSED = 4,
  CANCELLED = 5
}

/** B 站合集 / 分P 里的一个分集 */
export class BiliEpisode {
  bvid: string = '';
  cid: number = 0;
  title: string = '';
  coverUrl: string = '';
  duration: number = 0;
  width: number = 0;
  height: number = 0;
}

export class ContentInfo {
  id: string = '';
  title: string = '';
  author: string = '';
  authorSecUid: string = '';
  coverUrl: string = '';
  createTime: number = 0;
  duration: number = 0;
  width: number = 0;
  height: number = 0;
  type: ContentType = ContentType.VIDEO;
  videoUrl: string = '';
  candidateUrls: string[] = [];
  /** 作品背景音乐/原声（music.play_url），用于单独下载音频时的回退源 */
  audioUrl: string = '';
  audioUrls: string[] = [];
  audioTitle: string = '';
  audioAuthor: string = '';
  imageUrls: string[] = [];
  /** 与 imageUrls 一一对应，空串表示静态图 */
  animatedUrls: string[] = [];
  isAd: boolean = false;
  /** 来源平台：douyin / bilibili */
  platform: string = 'douyin';
  /** 音频地址是否可直接下载（B 站 DASH 音轨）；true 时不再从视频里提取 */
  directAudio: boolean = false;
  /** B 站独立音轨码率（kbps）；0 表示未知或非 B 站直取音轨 */
  audioBitrateKbps: number = 0;
  diggCount: number = 0;
  commentCount: number = 0;
  shareCount: number = 0;
  /** B 站合集类型：'合集'（ugc_season）/ '分P'（pages）/ '' 表示不是合集 */
  collectionKind: string = '';
  /** 合集标题（分P 时为视频标题） */
  collectionTitle: string = '';
  /** 合集 / 分P 的全部分集，按顺序排列 */
  collectionItems: BiliEpisode[] = [];
  /** 当前解析的视频在 collectionItems 中的下标；-1 表示不在列表里 */
  collectionCurrent: number = -1;

  hasCollection(): boolean {
    return this.collectionItems.length > 1;
  }

  liveCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.animatedUrls.length; i++) {
      if (this.animatedUrls[i].length > 0) {
        n++;
      }
    }
    return n;
  }
}

export function infoKindLabel(info: ContentInfo): string {
  if (info.type === ContentType.IMAGE_COLLECTION) {
    if (info.liveCount() > 0) {
      return '实况图集';
    }
    return '图集 ' + info.imageUrls.length + ' 张';
  }
  return '视频';
}

export class DownloadTask {
  id: string = '';
  contentId: string = '';
  title: string = '';
  author: string = '';
  coverUrl: string = '';
  type: ContentType = ContentType.VIDEO;
  kind: string = 'CONTENT';
  status: TaskStatus = TaskStatus.PENDING;
  progress: number = 0;
  totalFiles: number = 1;
  doneFiles: number = 0;
  savedPaths: string[] = [];
  errorMessage: string = '';
  originalUrl: string = '';
  downloadedBytes: number = 0;
  totalBytes: number = 0;
  speedBytesPerSec: number = 0;
  etaSeconds: number = -1;
  savedToGallery: boolean = false;
  cancelled: boolean = false;
  startedAt: number = 0;

  constructor(id: string, title: string) {
    this.id = id;
    this.title = title;
  }
}

export function taskStatusLabel(s: TaskStatus): string {
  if (s === TaskStatus.PENDING) {
    return '排队中';
  }
  if (s === TaskStatus.DOWNLOADING) {
    return '下载中';
  }
  if (s === TaskStatus.COMPLETED) {
    return '已完成';
  }
  if (s === TaskStatus.FAILED) {
    return '失败';
  }
  if (s === TaskStatus.PAUSED) {
    return '已暂停';
  }
  return '已取消';
}

/** 一条下载历史（对应 DownloadHistoryItem + HistoryEntity） */
export class HistoryItem {
  id: string = '';
  contentId: string = '';
  title: string = '';
  author: string = '';
  coverUrl: string = '';
  contentType: number = ContentType.VIDEO;
  originalUrl: string = '';
  downloadTime: number = 0;
  downloadedFiles: string[] = [];
  source: string = 'app';
  kind: string = '';
  authorSecUid: string = '';
}

export function formatBytes(n: number): string {
  if (n <= 0) {
    return '0 B';
  }
  if (n < 1024) {
    return n.toFixed(0) + ' B';
  }
  if (n < 1024 * 1024) {
    return (n / 1024).toFixed(1) + ' KB';
  }
  if (n < 1024 * 1024 * 1024) {
    return (n / 1024 / 1024).toFixed(1) + ' MB';
  }
  return (n / 1024 / 1024 / 1024).toFixed(2) + ' GB';
}

export function formatDuration(sec: number): string {
  if (sec <= 0) {
    return '';
  }
  const total: number = Math.floor(sec);
  const m: number = Math.floor(total / 60);
  const s: number = total % 60;
  if (m > 59) {
    const h: number = Math.floor(m / 60);
    const mm: number = m % 60;
    return h + ':' + mm.toString().padStart(2, '0') + ':' + s.toString().padStart(2, '0');
  }
  return m.toString().padStart(2, '0') + ':' + s.toString().padStart(2, '0');
}

export function formatDate(ts: number): string {
  const d: Date = new Date(ts);
  const y: string = d.getFullYear().toString();
  const mo: string = (d.getMonth() + 1).toString().padStart(2, '0');
  const day: string = d.getDate().toString().padStart(2, '0');
  const h: string = d.getHours().toString().padStart(2, '0');
  const mi: string = d.getMinutes().toString().padStart(2, '0');
  return y + '-' + mo + '-' + day + ' ' + h + ':' + mi;
}