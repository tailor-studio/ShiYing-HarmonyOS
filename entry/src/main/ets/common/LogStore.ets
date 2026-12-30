import { preferences } from '@kit.ArkData';
import { AppCtx } from './AppCtx';

const STORE_NAME: string = 'app_logs';
const KEY_ITEMS: string = 'items';
const MAX_ITEMS: number = 400;

export class LogEntry {
  time: number = 0;
  level: string = 'I';
  tag: string = 'app';
  msg: string = '';
}

/**
 * 统一日志仓库（对应安卓版 LogStore）：持久化到 preferences，最多保留 400 条，
 * 支持级别筛选、搜索、脱敏/原文导出、清空。
 */
export class LogStore {
  private static items: LogEntry[] = [];
  private static prefs: preferences.Preferences | null = null;
  private static loaded: boolean = false;

  private static store(): preferences.Preferences {
    if (LogStore.prefs === null) {
      const opt: preferences.Options = { name: STORE_NAME };
      LogStore.prefs = preferences.getPreferencesSync(AppCtx.get(), opt);
    }
    return LogStore.prefs;
  }

  static ensureLoaded(): void {
    if (LogStore.loaded) {
      return;
    }
    LogStore.loaded = true;
    try {
      const raw: string = LogStore.store().getSync(KEY_ITEMS, '[]') as string;
      const arr: LogEntry[] = JSON.parse(raw) as LogEntry[];
      if (arr !== null && arr !== undefined) {
        LogStore.items = arr;
      }
    } catch (e) {
      LogStore.items = [];
    }
  }

  private static persist(): void {
    try {
      LogStore.store().putSync(KEY_ITEMS, JSON.stringify(LogStore.items));
      LogStore.store().flush().catch(() => {
      });
    } catch (e) {
      // 日志写盘失败不能再抛异常
    }
  }

  static add(level: string, tag: string, msg: string): void {
    LogStore.ensureLoaded();
    const e: LogEntry = new LogEntry();
    e.time = Date.now();
    e.level = level;
    e.tag = tag;
    e.msg = msg;
    LogStore.items.push(e);
    if (LogStore.items.length > MAX_ITEMS) {
      LogStore.items = LogStore.items.slice(LogStore.items.length - MAX_ITEMS);
    }
    LogStore.persist();
    AppStorage.setOrCreate('logTick', Date.now());
  }

  static i(tag: string, msg: string): void {
    LogStore.add('I', tag, msg);
  }

  static w(tag: string, msg: string): void {
    LogStore.add('W', tag, msg);
  }

  static e(tag: string, msg: string): void {
    LogStore.add('E', tag, msg);
  }

  /** 最新在前 */
  static list(): LogEntry[] {
    LogStore.ensureLoaded();
    const out: LogEntry[] = [];
    for (let i = LogStore.items.length - 1; i >= 0; i--) {
      out.push(LogStore.items[i]);
    }
    return out;
  }

  static count(): number {
    LogStore.ensureLoaded();
    return LogStore.items.length;
  }

  static clear(): void {
    LogStore.items = [];
    LogStore.persist();
    AppStorage.setOrCreate('logTick', Date.now());
  }

  /** 脱敏：长数字串、Cookie 值、token 等替换为 *** */
  static redact(text: string): string {
    let s: string = text;
    s = s.replace(/(cookie|ttwid|token|sessionid|passport|api_key|apikey)["'=:\s]+([A-Za-z0-9_\-%.;=|]{6,})/gi, '$1=***');
    s = s.replace(/(1[3-9]\d)\d{6}(\d{2})/g, '$1******$2');
    return s;
  }

  static exportText(redact: boolean, filterLevel: string, keyword: string): string {
    LogStore.ensureLoaded();
    const lines: string[] = [];
    for (let i = 0; i < LogStore.items.length; i++) {
      const e: LogEntry = LogStore.items[i];
      if (filterLevel !== '' && filterLevel !== 'ALL') {
        if (filterLevel === 'MODULE') {
          if (e.tag !== 'module' && e.tag !== 'spark' && e.tag !== 'hook') {
            continue;
          }
        } else if (e.level !== filterLevel) {
          continue;
        }
      }
      if (keyword.length > 0 &&
        e.msg.toLowerCase().indexOf(keyword.toLowerCase()) < 0 &&
        e.tag.toLowerCase().indexOf(keyword.toLowerCase()) < 0) {
        continue;
      }
      let line: string = '[' + LogStore.timeText(e.time) + '][' + e.level + '][' + e.tag + '] ' + e.msg;
      if (redact) {
        line = LogStore.redact(line);
      }
      lines.push(line);
    }
    return lines.join('\n');
  }

  static timeText(ts: number): string {
    const d: Date = new Date(ts);
    const mo: string = (d.getMonth() + 1).toString().padStart(2, '0');
    const day: string = d.getDate().toString().padStart(2, '0');
    const h: string = d.getHours().toString().padStart(2, '0');
    const mi: string = d.getMinutes().toString().padStart(2, '0');
    const sec: string = d.getSeconds().toString().padStart(2, '0');
    return mo + '-' + day + ' ' + h + ':' + mi + ':' + sec;
  }
}