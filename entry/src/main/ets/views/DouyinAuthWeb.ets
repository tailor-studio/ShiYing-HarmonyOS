import { webview } from '@kit.ArkWeb';
import { DouyinAuthService, DY_DESKTOP_UA } from '../service/DouyinAuthService';
import { LogStore } from '../common/LogStore';

/**
 * 1×1 隐藏 WebView：加载一次抖音首页，让页面自己的 JS 完成 WAF 挑战并下发 UIFID_TEMP，
 * 拿到后立即停掉页面并回到 about:blank，不占 CPU。
 */
@Component
export struct DouyinAuthWeb {
  @StorageProp('dyAuthMintTick') @Watch('onMintTick') mintTick: number = 0;
  private controller: webview.WebviewController = new webview.WebviewController();
  private pollTimer: number = -1;
  private running: boolean = false;
  private attached: boolean = false;
  private deadline: number = 0;

  aboutToAppear(): void {
    DouyinAuthService.loadSaved();
  }

  aboutToDisappear(): void {
    this.clearTimer();
  }

  onMintTick(): void {
    if (this.attached && !this.running && !DouyinAuthService.hasAuth()) {
      setTimeout(() => {
        if (this.attached && !this.running && !DouyinAuthService.hasAuth()) {
          this.startMint();
        }
      }, 600);
    }
  }

  private clearTimer(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private startMint(): void {
    if (this.running) {
      return;
    }
    this.running = true;
    this.deadline = Date.now() + 15000;
    try {
      this.controller.setCustomUserAgent(DY_DESKTOP_UA);
    } catch (e) {
      LogStore.w('auth', '设置 UA 失败: ' + JSON.stringify(e));
    }
    try {
      this.controller.loadUrl('https://www.douyin.com/');
      LogStore.i('auth', '开始加载抖音页面以获取 UIFID');
    } catch (e) {
      LogStore.w('auth', '加载抖音页失败: ' + JSON.stringify(e));
      this.running = false;
      return;
    }
    this.clearTimer();
    this.pollTimer = setInterval(() => {
      this.poll();
    }, 600);
  }

  private poll(): void {
    if (!this.running) {
      return;
    }
    try {
      const cookies: string = webview.WebCookieManager.fetchCookieSync('https://www.douyin.com');
      if (cookies !== undefined && cookies !== null && cookies.length > 0 && DouyinAuthService.updateFromCookieString(cookies)) {
        LogStore.i('auth', 'UIFID 获取成功');
        this.finish();
        return;
      }
    } catch (e) {
      // Web 尚未产生 Cookie 时可能抛 17100002，忽略继续等
    }
    if (Date.now() > this.deadline) {
      LogStore.w('auth', '获取 UIFID 超时，停止隐藏页');
      this.finish();
    }
  }

  private finish(): void {
    this.running = false;
    this.clearTimer();
    try {
      this.controller.stop();
      this.controller.loadUrl('about:blank');
    } catch (e) {
    }
  }

  build() {
    Web({ src: 'about:blank', controller: this.controller })
      .width(1)
      .height(1)
      .opacity(0)
      .position({ x: 0, y: 0 })
      .hitTestBehavior(HitTestMode.None)
      .javaScriptAccess(true)
      .domStorageAccess(true)
      .fileAccess(false)
      .onControllerAttached(() => {
        this.attached = true;
        try {
          this.controller.setCustomUserAgent(DY_DESKTOP_UA);
        } catch (e) {
        }
        if (!DouyinAuthService.hasAuth()) {
          // 等初始 about:blank 提交完成再导航，否则会被初始空页的跳转取消（ERR_ABORTED -3）
          setTimeout(() => {
            if (this.attached && !this.running && !DouyinAuthService.hasAuth()) {
              this.startMint();
            }
          }, 700);
        }
      })
      .onPageEnd(() => {
        this.poll();
      })
  }
}