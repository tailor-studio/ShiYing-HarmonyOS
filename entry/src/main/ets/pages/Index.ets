import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { MainView } from '../views/MainView';
import { DouyinAuthWeb } from '../views/DouyinAuthWeb';
import { ClipboardService } from '../service/ClipboardService';
import { BackBus } from '../common/BackBus';
import { Palette, paletteOf } from '../theme/Theme';

/**
 * 根页面：单页首页（已移除设置页与关于页）。
 * 负责系统深浅色跟随、背景光晕、全局 Toast、系统分享跳转与剪贴板提示检测。
 */
@Entry
@Component
struct Index {
  @State dark: boolean = true;
  @State toastMsg: string = '';
  @StorageProp('systemDark') @Watch('onSystemDark') systemDark: boolean = false;
  @StorageProp('pendingParseLink') @Watch('onPendingParse') pendingParseLink: string = '';

  private toastTimer: number = -1;
  private clipboardTimer: number = -1;
  private lastPendingKey: string = '';
  private clipboardListener: () => void = () => {
    this.onClipboardUpdate();
  };

  aboutToAppear(): void {
    this.refreshTheme();
    try {
      pasteboard.getSystemPasteboard().on('update', this.clipboardListener);
    } catch (e) {
    }
    if (this.pendingParseLink.length > 0) {
      this.onPendingParse('pendingParseLink');
    }
  }

  aboutToDisappear(): void {
    if (this.toastTimer >= 0) {
      clearTimeout(this.toastTimer);
    }
    if (this.clipboardTimer >= 0) {
      clearTimeout(this.clipboardTimer);
    }
    try {
      pasteboard.getSystemPasteboard().off('update', this.clipboardListener);
    } catch (e) {
    }
  }

  onPageShow(): void {
    this.refreshTheme();
    this.checkClipboardNotice();
  }

  /** 首页浮层/预览由 BackBus 逐级回退；首页无内容时返回 false 交由系统退出应用 */
  onBackPress(): boolean {
    return BackBus.handle();
  }

  onSystemDark(propName: string): void {
    this.dark = this.systemDark;
    this.applyWindowBars();
  }

  onPendingParse(propName: string): void {
    if (this.pendingParseLink.length === 0 || this.pendingParseLink === this.lastPendingKey) {
      return;
    }
    this.lastPendingKey = this.pendingParseLink;
    AppStorage.setOrCreate('pendingParseInput', this.pendingParseLink);
  }

  /** 剪贴板有变化时（免权限 hasData 检测）通知首页显示「粘贴」提示 */
  private onClipboardUpdate(): void {
    if (this.clipboardTimer >= 0) {
      clearTimeout(this.clipboardTimer);
    }
    this.clipboardTimer = setTimeout(() => {
      this.clipboardTimer = -1;
      this.checkClipboardNotice();
    }, 300);
  }

  private async checkClipboardNotice(): Promise<void> {
    const has: boolean = await ClipboardService.hasData();
    AppStorage.setOrCreate('clipboardHasData', has);
    AppStorage.setOrCreate('clipboardTick', Date.now());
  }

  private refreshTheme(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const sysDark: boolean = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      this.dark = sysDark;
    } catch (e) {
      this.dark = this.systemDark;
    }
    this.applyWindowBars();
  }

  private applyWindowBars(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      window.getLastWindow(ctx).then((w: window.Window) => {
        try {
          w.setWindowSystemBarProperties({
            statusBarColor: this.dark ? '#0B1210' : '#F3F6F3',
            navigationBarColor: this.dark ? '#0B1210' : '#F3F6F3',
            statusBarContentColor: this.dark ? '#FFFFFF' : '#000000',
            navigationBarContentColor: this.dark ? '#FFFFFF' : '#000000'
          });
        } catch (e) {
        }
      }).catch(() => {
      });
    } catch (e) {
    }
  }

  private pal(): Palette {
    return paletteOf(this.dark);
  }

  private showToast(msg: string): void {
    if (msg.length === 0) {
      return;
    }
    this.toastMsg = msg;
    if (this.toastTimer >= 0) {
      clearTimeout(this.toastTimer);
    }
    this.toastTimer = setTimeout(() => {
      this.toastMsg = '';
      this.toastTimer = -1;
    }, 2200);
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 干净纯色背景：不再叠加高饱和光晕色块
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.pal().bg)

      // 隐藏 1×1 WebView：只在首次/失效时加载抖音页面领取实况解析所需的 UIFID
      DouyinAuthWeb()

      Column() {
        MainView({
          dark: this.dark,
          onToast: (msg: string) => {
            this.showToast(msg);
          }
        })
      }
      .width('100%')
      .height('100%')

      // Toast
      if (this.toastMsg.length > 0) {
        Column() {
          Text(this.toastMsg)
            .fontSize(13)
            .fontColor(this.dark ? '#141517' : '#FFFFFF')
            .backgroundColor(this.dark ? '#F2F0EA' : '#26272B')
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .borderRadius(18)
            .maxLines(3)
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: '86%' })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .padding({ bottom: 48 })
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
  }
}