/**
 * 返回手势/返回键分发：当前展示的页面组件注册一个「先消费返回」的回调，
 * 根页面 Index 的 onBackPress 先交给它（关弹层/关预览/关详情），
 * 没有可消费的再走「子页 → 设置 → 首页 → 退出」的层级返回，避免侧滑返回直接退出应用。
 */
export type BackHandler = () => boolean;

export class BackBus {
  private static handler: BackHandler | null = null;

  static set(handler: BackHandler | null): void {
    BackBus.handler = handler;
  }

  static handle(): boolean {
    const h: BackHandler | null = BackBus.handler;
    if (h === null) {
      return false;
    }
    try {
      return h();
    } catch (e) {
      return false;
    }
  }
}