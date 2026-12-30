import { common } from '@kit.AbilityKit';

/**
 * 全局 Context 持有者：EntryAbility.onCreate 时初始化一次。
 * 服务层（设置、历史、日志）都不依赖页面上下文，直接用这里的 UIAbilityContext。
 */
export class AppCtx {
  private static ctx: common.UIAbilityContext | null = null;

  static init(c: common.UIAbilityContext): void {
    AppCtx.ctx = c;
  }

  static get(): common.UIAbilityContext {
    if (AppCtx.ctx === null) {
      throw new Error('AppCtx 尚未初始化');
    }
    return AppCtx.ctx;
  }

  static ready(): boolean {
    return AppCtx.ctx !== null;
  }
}