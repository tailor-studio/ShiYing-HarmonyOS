import { AbilityConstant, UIAbility, Want, Configuration, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { systemShare } from '@kit.ShareKit';
import { AppCtx } from '../common/AppCtx';
import { LogStore } from '../common/LogStore';
import { SettingsService } from '../service/SettingsService';
import { APP_VERSION_NAME } from '../service/UpdateService';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppCtx.init(this.context);
    SettingsService.init();
    LogStore.ensureLoaded();
    try {
      const sysDark: boolean = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      AppStorage.setOrCreate('systemDark', sysDark);
    } catch (e) {
    }
    LogStore.i('app', '应用启动 ' + APP_VERSION_NAME + '（鸿蒙复刻版）');
    this.handleShareWant(want);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.handleShareWant(want);
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    try {
      const sysDark: boolean = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      AppStorage.setOrCreate('systemDark', sysDark);
    } catch (e) {
    }
  }

  /** 从 want.parameters / want.uri 兜底提取分享文本（部分分享面板不经过 ShareKit 标准记录） */
  private extractWantText(want: Want): string {
    let out: string = '';
    try {
      const params: Record<string, Object> | undefined = want.parameters;
      if (params !== undefined && params !== null) {
        const keys: string[] = Object.keys(params);
        for (let i = 0; i < keys.length; i++) {
          const v: Object = params[keys[i]];
          if (typeof v === 'string') {
            const s: string = v as string;
            if (s.length > 0 && (s.includes('http') || s.includes('douyin.com'))) {
              out += (out.length > 0 ? '\n' : '') + s;
            }
          }
        }
      }
    } catch (e) {
    }
    try {
      if (want.uri !== undefined && want.uri !== null && want.uri.length > 0) {
        const u: string = want.uri;
        if (u.startsWith('http') && !out.includes(u)) {
          out += (out.length > 0 ? '\n' : '') + u;
        }
      }
    } catch (e) {
    }
    return out;
  }

  private publishShareText(text: string, source: string): void {
    if (text.length === 0) {
      return;
    }
    AppStorage.setOrCreate('sharedText', 'share:' + Date.now() + ':' + text);
    LogStore.i('app', source + '收到分享内容，长度 ' + text.length);
  }

  /** 接收系统分享（抖音 → 分享 → 抖音下载器），冷启动与热启动都会走到这里 */
  private handleShareWant(want: Want): void {
    if (want === undefined || want === null) {
      return;
    }
    const action: string = want.action === undefined || want.action === null ? '' : want.action;
    if (action !== 'ohos.want.action.sendData' && action !== 'ohos.want.action.viewData' &&
      action !== 'ohos.want.action.send' && action !== 'ohos.want.action.view') {
      return;
    }
    const fallback: string = this.extractWantText(want);
    try {
      systemShare.getSharedData(want).then((data: systemShare.SharedData) => {
        let text: string = '';
        try {
          const records: Array<systemShare.SharedRecord> = data.getRecords();
          for (let i = 0; i < records.length; i++) {
            const rec: systemShare.SharedRecord = records[i];
            if (rec.content !== undefined && rec.content !== null && rec.content.length > 0) {
              text += (text.length > 0 ? '\n' : '') + rec.content;
            }
          }
        } catch (e) {
        }
        if (text.length === 0) {
          text = fallback;
        }
        if (text.length > 0) {
          this.publishShareText(text, '系统分享入口（ShareKit）');
        } else {
          LogStore.w('app', '系统分享未解析到文本内容');
        }
      }).catch(() => {
        if (fallback.length > 0) {
          this.publishShareText(fallback, '系统分享入口（Want 兜底）');
        } else {
          LogStore.w('app', '解析系统分享数据失败');
        }
      });
    } catch (e) {
      if (fallback.length > 0) {
        this.publishShareText(fallback, '系统分享入口（Want 兜底）');
      } else {
        LogStore.w('app', '接收系统分享异常');
      }
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        LogStore.e('app', '加载首页失败: ' + JSON.stringify(err));
      }
    });
  }
}