import { preferences } from '@kit.ArkData';
import { AppCtx } from '../common/AppCtx';
import { LogStore } from '../common/LogStore';
import { ContentType, HistoryItem } from '../model/Models';

const STORE_NAME: string = 'douyin_history';
const KEY_ITEMS: string = 'items';
const MAX_ITEMS: number = 500;

/**
 * 下载历史（对应安卓版 HistoryRepository / Room + 模块 JSONL 合并）。
 * 鸿蒙版存 preferences JSON，字段与 DownloadHistoryItem 对齐：
 * id / contentId / title / author / coverUrl / contentType / originalUrl /
 * downloadTime / downloadedFiles / source / kind / authorSecUid。
 */
export class HistoryStore {
  private static store: preferences.Preferences | null = null;

  private static getStore(): preferences.Preferences {
    if (HistoryStore.store === null) {
      const opt: preferences.Options = { name: STORE_NAME };
      HistoryStore.store = preferences.getPreferencesSync(AppCtx.get(), opt);
    }
    return HistoryStore.store;
  }

  private static normalize(it: HistoryItem): HistoryItem {
    if (it.downloadedFiles === undefined || it.downloadedFiles === null) {
      it.downloadedFiles = [];
    }
    if (it.source === undefined || it.source === null || it.source.length === 0) {
      it.source = 'app';
    }
    if (it.kind === undefined || it.kind === null) {
      it.kind = '';
    }
    if (it.authorSecUid === undefined || it.authorSecUid === null) {
      it.authorSecUid = '';
    }
    if (it.title === undefined || it.title === null || it.title.length === 0) {
      it.title = '无标题';
    }
    if (it.author === undefined || it.author === null || it.author.length === 0) {
      it.author = '未知作者';
    }
    return it;
  }

  private static readAll(): HistoryItem[] {
    try {
      const raw: string = HistoryStore.getStore().getSync(KEY_ITEMS, '[]') as string;
      const arr: HistoryItem[] = JSON.parse(raw) as HistoryItem[];
      if (arr === null || arr === undefined) {
        return [];
      }
      const out: HistoryItem[] = [];
      for (let i = 0; i < arr.length; i++) {
        if (arr[i] !== null && arr[i] !== undefined) {
          out.push(HistoryStore.normalize(arr[i]));
        }
      }
      return out;
    } catch (e) {
      LogStore.w('history', '读取历史失败: ' + JSON.stringify(e));
      return [];
    }
  }

  private static write(items: HistoryItem[]): void {
    try {
      HistoryStore.getStore().putSync(KEY_ITEMS, JSON.stringify(items));
      HistoryStore.getStore().flush().catch(() => {
      });
      AppStorage.setOrCreate('historyTick', Date.now());
    } catch (e) {
      LogStore.e('history', '写入历史失败: ' + JSON.stringify(e));
    }
  }

  static list(): HistoryItem[] {
    const items: HistoryItem[] = HistoryStore.readAll();
    items.sort((a: HistoryItem, b: HistoryItem) => b.downloadTime - a.downloadTime);
    return items;
  }

  /**
   * 写一条历史（同 id 覆盖）。
   * 选子集重下或补下时：新文件清单与旧清单取并集，避免旧文件丢失记录。
   */
  static add(item: HistoryItem, mergeExistingFiles: boolean): HistoryItem[] {
    const items: HistoryItem[] = HistoryStore.list();
    const existing: HistoryItem | null = HistoryStore.find(items, item.id);
    let target: HistoryItem = item;
    if (existing !== null && (mergeExistingFiles || item.downloadedFiles.length < existing.downloadedFiles.length)) {
      const merged: string[] = [];
      for (let i = 0; i < existing.downloadedFiles.length; i++) {
        if (!merged.includes(existing.downloadedFiles[i])) {
          merged.push(existing.downloadedFiles[i]);
        }
      }
      for (let i = 0; i < item.downloadedFiles.length; i++) {
        if (!merged.includes(item.downloadedFiles[i])) {
          merged.push(item.downloadedFiles[i]);
        }
      }
      target = item;
      target.downloadedFiles = merged;
    }
    const kept: HistoryItem[] = items.filter((it: HistoryItem) => it.id !== target.id);
    kept.unshift(target);
    const trimmed: HistoryItem[] = kept.slice(0, MAX_ITEMS);
    HistoryStore.write(trimmed);
    return trimmed;
  }

  private static find(items: HistoryItem[], id: string): HistoryItem | null {
    for (let i = 0; i < items.length; i++) {
      if (items[i].id === id) {
        return items[i];
      }
    }
    return null;
  }

  static remove(id: string): HistoryItem[] {
    const items: HistoryItem[] = HistoryStore.list().filter((it: HistoryItem) => it.id !== id);
    HistoryStore.write(items);
    return items;
  }

  /** 清空某条记录的本地文件清单，但保留「最近保存」记录本身（保存到相册后删任务时用） */
  static clearFiles(id: string): void {
    const items: HistoryItem[] = HistoryStore.list();
    for (let i = 0; i < items.length; i++) {
      if (items[i].id === id) {
        items[i].downloadedFiles = [];
      }
    }
    HistoryStore.write(items);
  }

  /** 只从记录的文件清单里移除指定文件，记录本身保留 */
  static removeFiles(id: string, paths: string[]): void {
    const items: HistoryItem[] = HistoryStore.list();
    for (let i = 0; i < items.length; i++) {
      if (items[i].id === id) {
        items[i].downloadedFiles = items[i].downloadedFiles.filter((p: string) => !paths.includes(p));
      }
    }
    HistoryStore.write(items);
  }

  static removeMany(ids: string[]): number {
    const items: HistoryItem[] = HistoryStore.list();
    const kept: HistoryItem[] = items.filter((it: HistoryItem) => !ids.includes(it.id));
    HistoryStore.write(kept);
    return items.length - kept.length;
  }

  static clear(): void {
    HistoryStore.write([]);
  }

  /** 按条件过滤：搜索词（标题/作者/链接/ID）+ 类型（null=全部）+ 作者 */
  static query(keyword: string, type: number, authorKey: string): HistoryItem[] {
    const items: HistoryItem[] = HistoryStore.list();
    const kw: string = keyword.trim().toLowerCase();
    const out: HistoryItem[] = [];
    for (let i = 0; i < items.length; i++) {
      const it: HistoryItem = items[i];
      if (type >= 0 && it.contentType !== type) {
        continue;
      }
      if (authorKey.length > 0) {
        const key: string = it.authorSecUid.length > 0 ? it.authorSecUid : ('name:' + it.author);
        if (key !== authorKey) {
          continue;
        }
      }
      if (kw.length > 0) {
        const hay: string = (it.title + '\n' + it.author + '\n' + it.originalUrl + '\n' + it.contentId).toLowerCase();
        if (hay.indexOf(kw) < 0) {
          continue;
        }
      }
      out.push(it);
    }
    return out;
  }

  static authorKeyOf(it: HistoryItem): string {
    return it.authorSecUid.length > 0 ? it.authorSecUid : ('name:' + it.author);
  }

  static countForAuthor(authorKey: string): number {
    const items: HistoryItem[] = HistoryStore.list();
    let n: number = 0;
    for (let i = 0; i < items.length; i++) {
      if (HistoryStore.authorKeyOf(items[i]) === authorKey) {
        n++;
      }
    }
    return n;
  }

  static exportAll(): string {
    return JSON.stringify(HistoryStore.list());
  }

  static importAll(raw: string): number {
    try {
      const arr: HistoryItem[] = JSON.parse(raw) as HistoryItem[];
      if (arr === null || arr === undefined) {
        return 0;
      }
      const map: Map<string, HistoryItem> = new Map<string, HistoryItem>();
      const current: HistoryItem[] = HistoryStore.list();
      for (let i = 0; i < current.length; i++) {
        map.set(current[i].id, current[i]);
      }
      for (let i = 0; i < arr.length; i++) {
        const it: HistoryItem = HistoryStore.normalize(arr[i]);
        if (it.id === undefined || it.id.length === 0) {
          continue;
        }
        const old: HistoryItem | undefined = map.get(it.id);
        if (old === undefined || it.downloadTime >= old.downloadTime) {
          map.set(it.id, it);
        }
      }
      const merged: HistoryItem[] = [];
      map.forEach((v: HistoryItem) => {
        merged.push(v);
      });
      merged.sort((a: HistoryItem, b: HistoryItem) => b.downloadTime - a.downloadTime);
      HistoryStore.write(merged.slice(0, MAX_ITEMS));
      return arr.length;
    } catch (e) {
      return 0;
    }
  }

  /** 统计信息：用于首页 / 历史页 */
  static stats(): HistoryStats {
    const items: HistoryItem[] = HistoryStore.list();
    const st: HistoryStats = new HistoryStats();
    st.total = items.length;
    const now: Date = new Date();
    const dayStart: number = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
    for (let i = 0; i < items.length; i++) {
      const it: HistoryItem = items[i];
      if (it.downloadTime >= dayStart) {
        st.today++;
      }
      if (it.contentType === ContentType.VIDEO) {
        st.video++;
      } else if (it.contentType === ContentType.IMAGE_COLLECTION) {
        st.image++;
      } else if (it.contentType === ContentType.LIVE) {
        st.live++;
      } else {
        st.audio++;
      }
    }
    return st;
  }
}

export class HistoryStats {
  total: number = 0;
  today: number = 0;
  video: number = 0;
  image: number = 0;
  live: number = 0;
  audio: number = 0;
}