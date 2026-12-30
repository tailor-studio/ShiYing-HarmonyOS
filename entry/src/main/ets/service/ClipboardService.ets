import { pasteboard } from '@kit.BasicServicesKit';

/**
 * 剪贴板服务（HarmonyOS 7）：
 * 系统把静默读取剪贴板（ohos.permission.READ_PASTEBOARD）列为受限权限，
 * 零售机本地签名无法获授权（安装会被拒），只能通过系统安全控件 PasteButton 读取。
 * 因此这里用免权限的 hasData() 做「有新剪贴板内容」检测与提示，真正的读取与自动解析
 * 在首页「粘贴」安全控件点击后完成（点击后立即读取并解析，无需再点解析）。
 */
export class ClipboardService {
  /** 免权限：系统剪贴板当前是否有数据 */
  static async hasData(): Promise<boolean> {
    try {
      return await pasteboard.getSystemPasteboard().hasData();
    } catch (e) {
      return false;
    }
  }

  /** 读取剪贴板主文本：必须在 PasteButton 安全控件点击后的临时授权窗口内调用 */
  static async readText(): Promise<string> {
    try {
      const data: pasteboard.PasteData = await pasteboard.getSystemPasteboard().getData();
      const text: string = data.getPrimaryText();
      return text === undefined || text === null ? '' : text;
    } catch (e) {
      return '';
    }
  }
}