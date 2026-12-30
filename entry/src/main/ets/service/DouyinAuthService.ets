import { preferences } from '@kit.ArkData';
import { AppCtx } from '../common/AppCtx';
import { LogStore } from '../common/LogStore';

/** 与隐藏 WebView 保持一致的桌面 UA，签名接口按这个身份下发 Cookie */
export const DY_DESKTOP_UA: string =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36';

const STORE_NAME: string = 'douyin_auth';
const KEY_AUTH: string = 'cookies';

interface SavedAuth {
  uifid: string;
  ttwid: string;
  fp: string;
  msToken: string;
}

/**
 * 抖音网页版免登录身份（UIFID_TEMP / ttwid / s_v_web_id）。
 * 这些 Cookie 必须由抖音页面自己的 JS 挑战下发，所以由隐藏 WebView 加载 douyin.com 后写入这里，
 * 并持久化，后续解析直接复用，不必每次再开页面。
 */
export class DouyinAuthService {
  private static store: preferences.Preferences | null = null;
  private static loaded: boolean = false;
  private static uifid: string = '';
  private static ttwid: string = '';
  private static fp: string = '';
  private static msToken: string = '';
  private static lastFailAt: number = 0;

  private static getStore(): preferences.Preferences {
    if (DouyinAuthService.store === null) {
      const opt: preferences.Options = { name: STORE_NAME };
      DouyinAuthService.store = preferences.getPreferencesSync(AppCtx.get(), opt);
    }
    return DouyinAuthService.store;
  }

  static loadSaved(): void {
    if (DouyinAuthService.loaded) {
      return;
    }
    DouyinAuthService.loaded = true;
    try {
      const raw: string = DouyinAuthService.getStore().getSync(KEY_AUTH, '') as string;
      if (raw.length > 2) {
        const s: SavedAuth = JSON.parse(raw) as SavedAuth;
        if (s !== null && s !== undefined) {
          DouyinAuthService.uifid = s.uifid !== undefined && s.uifid !== null ? s.uifid : '';
          DouyinAuthService.ttwid = s.ttwid !== undefined && s.ttwid !== null ? s.ttwid : '';
          DouyinAuthService.fp = s.fp !== undefined && s.fp !== null ? s.fp : '';
          DouyinAuthService.msToken = s.msToken !== undefined && s.msToken !== null ? s.msToken : '';
        }
      }
    } catch (e) {
      LogStore.w('auth', '读取抖音身份失败: ' + JSON.stringify(e));
    }
  }

  private static save(): void {
    try {
      const s: SavedAuth = {
        uifid: DouyinAuthService.uifid,
        ttwid: DouyinAuthService.ttwid,
        fp: DouyinAuthService.fp,
        msToken: DouyinAuthService.msToken
      };
      DouyinAuthService.getStore().putSync(KEY_AUTH, JSON.stringify(s));
      DouyinAuthService.getStore().flush().catch(() => {
      });
    } catch (e) {
      LogStore.w('auth', '保存抖音身份失败: ' + JSON.stringify(e));
    }
  }

  static hasAuth(): boolean {
    DouyinAuthService.loadSaved();
    return DouyinAuthService.uifid.length > 8 && DouyinAuthService.ttwid.length > 8 && DouyinAuthService.fp.length > 8;
  }

  static getUifid(): string {
    DouyinAuthService.loadSaved();
    return DouyinAuthService.uifid;
  }

  static getTtwid(): string {
    DouyinAuthService.loadSaved();
    return DouyinAuthService.ttwid;
  }

  static getFp(): string {
    DouyinAuthService.loadSaved();
    return DouyinAuthService.fp;
  }

  static cookieHeader(): string {
    DouyinAuthService.loadSaved();
    const parts: string[] = [];
    if (DouyinAuthService.uifid.length > 0) {
      parts.push('UIFID_TEMP=' + DouyinAuthService.uifid);
      parts.push('UIFID=' + DouyinAuthService.uifid);
    }
    if (DouyinAuthService.ttwid.length > 0) {
      parts.push('ttwid=' + DouyinAuthService.ttwid);
    }
    if (DouyinAuthService.fp.length > 0) {
      parts.push('s_v_web_id=' + DouyinAuthService.fp);
    }
    if (DouyinAuthService.msToken.length > 0) {
      parts.push('msToken=' + DouyinAuthService.msToken);
    }
    return parts.join('; ');
  }

  /** 从 WebView cookie 串（k=v; k=v）中提取需要的身份，齐全后保存并返回 true */
  static updateFromCookieString(raw: string): boolean {
    DouyinAuthService.loadSaved();
    if (raw === null || raw === undefined || raw.length === 0) {
      return false;
    }
    let uifidTemp: string = '';
    let uifidOnly: string = '';
    let ttwid: string = '';
    let fp: string = '';
    let msToken: string = '';
    const parts: string[] = raw.split(';');
    for (let i = 0; i < parts.length; i++) {
      const p: string = parts[i].trim();
      const eq: number = p.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const name: string = p.substring(0, eq).trim().toLowerCase();
      const val: string = p.substring(eq + 1).trim();
      if (val.length === 0) {
        continue;
      }
      if (name === 'uifid_temp' || name === 'uifidtemp') {
        uifidTemp = val;
      } else if (name === 'uifid') {
        uifidOnly = val;
      } else if (name === 'ttwid') {
        ttwid = val;
      } else if (name === 's_v_web_id') {
        fp = val;
      } else if (name === 'mstoken') {
        msToken = val;
      }
    }
    const uifid: string = uifidTemp.length > 0 ? uifidTemp : uifidOnly;
    if (uifid.length > 8) {
      DouyinAuthService.uifid = uifid;
    }
    if (ttwid.length > 8) {
      DouyinAuthService.ttwid = ttwid;
    }
    if (fp.length > 8) {
      DouyinAuthService.fp = fp;
    }
    if (msToken.length > 0) {
      DouyinAuthService.msToken = msToken;
    }
    const ok: boolean = uifid.length > 8 && ttwid.length > 8 && fp.length > 8;
    if (ok) {
      DouyinAuthService.lastFailAt = 0;
      DouyinAuthService.save();
    }
    return ok;
  }

  static invalidate(): void {
    DouyinAuthService.loadSaved();
    DouyinAuthService.uifid = '';
    DouyinAuthService.ttwid = '';
    DouyinAuthService.fp = '';
    DouyinAuthService.msToken = '';
    DouyinAuthService.lastFailAt = 0;
    DouyinAuthService.save();
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, ms);
    });
  }

  /** 等隐藏 WebView 铸造身份；失败后 60 秒内不重复等，直接退回静态图解析 */
  static async ensureAuth(waitMs: number): Promise<boolean> {
    DouyinAuthService.loadSaved();
    if (DouyinAuthService.hasAuth()) {
      return true;
    }
    if (DouyinAuthService.lastFailAt > 0 && Date.now() - DouyinAuthService.lastFailAt < 60000) {
      return false;
    }
    AppStorage.setOrCreate('dyAuthMintTick', Date.now());
    const deadline: number = Date.now() + waitMs;
    while (Date.now() < deadline) {
      await DouyinAuthService.sleep(250);
      if (DouyinAuthService.hasAuth()) {
        DouyinAuthService.lastFailAt = 0;
        return true;
      }
    }
    DouyinAuthService.lastFailAt = Date.now();
    LogStore.w('auth', '等待 UIFID 超时');
    return false;
  }
}