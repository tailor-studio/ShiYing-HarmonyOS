import { preferences } from '@kit.ArkData';
import { AppCtx } from '../common/AppCtx';
import { DownloadConfig } from '../model/SettingsModels';

class Pref {
  private p: preferences.Preferences;

  constructor(name: string) {
    const opt: preferences.Options = { name: name };
    this.p = preferences.getPreferencesSync(AppCtx.get(), opt);
  }

  str(key: string, def: string): string {
    try {
      const v = this.p.getSync(key, def);
      if (v === null || v === undefined) {
        return def;
      }
      return v as string;
    } catch (e) {
      return def;
    }
  }

  put(key: string, value: string | boolean | number): void {
    try {
      this.p.putSync(key, value);
      this.p.flush().catch(() => {
      });
    } catch (e) {
    }
  }
}

/** 下载配置与画质：设置页已移除，只保留首页画质选择与固定默认值 */
export class SettingsService {
  private static inited: boolean = false;
  private static dl: Pref | null = null;

  static init(): void {
    if (SettingsService.inited) {
      return;
    }
    SettingsService.inited = true;
    SettingsService.dl = new Pref('download_settings');
  }

  private static d(): Pref {
    SettingsService.init();
    return SettingsService.dl as Pref;
  }

  static bump(): void {
    AppStorage.setOrCreate('settingsTick', Date.now());
  }

  static loadDownload(): DownloadConfig {
    const c: DownloadConfig = new DownloadConfig();
    c.saveQuality = SettingsService.saveQuality();
    c.naming = 'CLASSIC';
    c.albumName = 'Douyin';
    c.concurrency = 5;
    c.mobilePolicy = 'ALLOW';
    c.autoParseClipboard = true;
    c.shareAutoDownload = true;
    c.defaultToGallery = true;
    c.saveDirLabel = '默认（相册）';
    return c;
  }

  static saveQuality(): string {
    return SettingsService.d().str('save_quality', 'max');
  }

  static setSaveQuality(key: string): void {
    SettingsService.d().put('save_quality', key);
    SettingsService.bump();
  }

  static sanitizeAlbum(raw: string): string {
    const cleaned: string = SettingsService.sanitizeComponent(raw, 40);
    return cleaned.length === 0 ? 'Douyin' : cleaned;
  }

  static sanitizeComponent(raw: string, maxLength: number): string {
    let s: string = raw.replace(/[\\/:*?"<>|]/g, '_').replace(/\s+/g, ' ').trim();
    while (s.startsWith('.')) {
      s = s.substring(1).trim();
    }
    while (s.endsWith('.')) {
      s = s.substring(0, s.length - 1).trim();
    }
    if (s.length > maxLength) {
      s = s.substring(0, maxLength).trim();
    }
    return s;
  }

  static baseName(template: string, author: string, title: string, contentId: string): string {
    if (template === 'CLASSIC') {
      return '';
    }
    let safeAuthor: string = SettingsService.sanitizeComponent(author, 60);
    let safeTitle: string = SettingsService.sanitizeComponent(title, 60);
    const safeId: string = SettingsService.sanitizeComponent(contentId, 32);
    if (safeAuthor.length === 0) {
      safeAuthor = '未知作者';
    }
    if (safeTitle.length === 0) {
      safeTitle = '无标题';
    }
    if (template === 'AUTHOR_TITLE') {
      return safeAuthor + '_' + safeTitle;
    }
    if (template === 'TITLE') {
      return safeTitle;
    }
    if (template === 'AUTHOR_ID') {
      return safeAuthor + '_' + (safeId.length > 0 ? safeId : 'douyin');
    }
    return '';
  }
}