import { picker } from '@kit.CoreFileKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { LogStore } from '../common/LogStore';

/** 导出文件：弹系统文件保存框，把沙箱里的文件写到用户选的位置 */
export async function exportFiles(ctx: common.UIAbilityContext, paths: string[]): Promise<number> {
  if (paths.length === 0) {
    return 0;
  }
  let count: number = 0;
  try {
    const names: string[] = [];
    for (let i = 0; i < paths.length; i++) {
      names.push(paths[i].substring(paths[i].lastIndexOf('/') + 1));
    }
    const saver: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
    const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    opts.newFileNames = names;
    const uris: string[] = await saver.save(opts);
    if (uris.length === 0) {
      return 0;
    }
    for (let i = 0; i < paths.length && i < uris.length; i++) {
      const dest = fs.openSync(uris[i], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        fs.copyFileSync(paths[i], dest.fd);
        count++;
      } finally {
        fs.closeSync(dest);
      }
    }
    LogStore.i('export', '导出文件 ' + count + '/' + paths.length);
  } catch (e) {
    LogStore.e('export', '导出失败: ' + JSON.stringify(e));
  }
  return count;
}

/** 导出文本到用户选择的位置（日志 / 历史备份 / 设置备份） */
export async function exportText(ctx: common.UIAbilityContext, fileName: string, content: string): Promise<boolean> {
  try {
    const saver: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
    const opts: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    opts.newFileNames = [fileName];
    const uris: string[] = await saver.save(opts);
    if (uris.length === 0) {
      return false;
    }
    const dest = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(dest.fd, content);
    } finally {
      fs.closeSync(dest);
    }
    LogStore.i('export', '导出文本: ' + fileName + ' (' + content.length + ' 字符)');
    return true;
  } catch (e) {
    LogStore.e('export', '导出文本失败: ' + JSON.stringify(e));
    return false;
  }
}

/** 选一个文本文件读取（导入历史 / 设置） */
export async function importText(ctx: common.UIAbilityContext): Promise<string> {
  try {
    const pickerObj: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    const uris: string[] = await pickerObj.select(opts);
    if (uris.length === 0) {
      return '';
    }
    const file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
    try {
      const stat: fs.Stat = fs.statSync(file.fd);
      if (stat.size > 20 * 1024 * 1024) {
        LogStore.w('export', '导入文件过大: ' + stat.size);
        return '';
      }
      const buf: ArrayBuffer = new ArrayBuffer(stat.size);
      fs.readSync(file.fd, buf);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
      return decoder.decodeWithStream(new Uint8Array(buf), { stream: false });
    } finally {
      fs.closeSync(file);
    }
  } catch (e) {
    LogStore.e('export', '读取导入文件失败: ' + JSON.stringify(e));
    return '';
  }
}

export async function copyText(text: string): Promise<boolean> {
  try {
    const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    await pasteboard.getSystemPasteboard().setData(data);
    return true;
  } catch (e) {
    LogStore.w('clip', '写剪贴板失败: ' + JSON.stringify(e));
    return false;
  }
}