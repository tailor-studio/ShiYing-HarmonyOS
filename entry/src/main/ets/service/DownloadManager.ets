import { request } from '@kit.BasicServicesKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { ContentInfo, ContentType, DownloadTask, TaskStatus } from '../model/Models';
import { DownloadConfig } from '../model/SettingsModels';
import { mediaHeaders } from './HttpClient';
import { AudioExtractor } from './AudioExtractor';
import { LogStore } from '../common/LogStore';
import { SettingsService } from './SettingsService';

const MAX_RETRY: number = 3;

export class DownloadOutcome {
  ok: boolean = false;
  paths: string[] = [];
  error: string = '';
}

/**
 * 下载器 —— 对应安卓版 VideoRepository 的下载部分。
 *
 * 与安卓版的落盘差异：安卓用 MediaStore 直接写相册；鸿蒙三方应用不能直接写图库，
 * 这里统一落到应用沙箱 filesDir/douyin/，再由「保存至相册」安全控件（SaveButton）
 * 或「导出」（DocumentViewPicker）写到相册/指定目录。
 *
 * 新增（对齐 v1.32）：
 *  - 文件命名模板（经典 / 作者+标题 / 标题 / 作者+ID）
 *  - 同时下载数限制（2 / 5 / 8 并发）
 *  - 暂停 / 继续
 *  - 下载速度与剩余时间估算
 *  - 图集选图下载（selectedIndices）
 */
export class DownloadManager {
  private static active: Map<string, request.DownloadTask> = new Map<string, request.DownloadTask>();
  private static resolvers: Map<string, (ok: boolean) => void> = new Map<string, (ok: boolean) => void>();
  /** 速度采样：task.id → [上次时间, 上次字节] */
  private static speedLastTime: Map<string, number> = new Map<string, number>();
  private static speedLastBytes: Map<string, number> = new Map<string, number>();
  /** 同时进行的任务数控制 */
  private static runningCount: number = 0;
  /** 合集整包任务的子下载（parent.id → 各分集子任务），让暂停/继续/取消能作用到每一集并发下载 */
  private static children: Map<string, DownloadTask[]> = new Map<string, DownloadTask[]>();

  static setChildren(parentId: string, kids: DownloadTask[]): void {
    DownloadManager.children.set(parentId, kids);
  }

  static clearChildren(parentId: string): void {
    DownloadManager.children.delete(parentId);
  }

  private static async acquireSlot(): Promise<void> {
    const limit: number = SettingsService.loadDownload().concurrency;
    while (DownloadManager.runningCount >= limit) {
      await new Promise<void>((resolve: () => void) => {
        setTimeout(() => {
          resolve();
        }, 150);
      });
    }
    DownloadManager.runningCount++;
  }

  private static releaseSlot(): void {
    if (DownloadManager.runningCount > 0) {
      DownloadManager.runningCount--;
    }
  }

  static pause(task: DownloadTask): void {
    const kids: DownloadTask[] | undefined = DownloadManager.children.get(task.id);
    if (kids !== undefined) {
      for (let i = 0; i < kids.length; i++) {
        DownloadManager.pause(kids[i]);
      }
      task.status = TaskStatus.PAUSED;
      LogStore.i('dl', '暂停合集任务: ' + task.title);
      return;
    }
    const dt: request.DownloadTask | undefined = DownloadManager.active.get(task.id);
    if (dt !== undefined) {
      try {
        dt.pause().catch(() => {
        });
        task.status = TaskStatus.PAUSED;
        LogStore.i('dl', '暂停下载: ' + task.title);
      } catch (e) {
        LogStore.w('dl', '暂停失败');
      }
    }
  }

  static resume(task: DownloadTask): void {
    const kids: DownloadTask[] | undefined = DownloadManager.children.get(task.id);
    if (kids !== undefined) {
      for (let i = 0; i < kids.length; i++) {
        DownloadManager.resume(kids[i]);
      }
      task.status = TaskStatus.DOWNLOADING;
      LogStore.i('dl', '继续合集任务: ' + task.title);
      return;
    }
    const dt: request.DownloadTask | undefined = DownloadManager.active.get(task.id);
    if (dt !== undefined) {
      try {
        dt.resume().catch(() => {
        });
        task.status = TaskStatus.DOWNLOADING;
        LogStore.i('dl', '继续下载: ' + task.title);
      } catch (e) {
        LogStore.w('dl', '继续失败');
      }
    }
  }

  /** 用户点删除：先打标记，再中止底层任务 */
  static async cancel(task: DownloadTask): Promise<void> {
    task.cancelled = true;
    const kids: DownloadTask[] | undefined = DownloadManager.children.get(task.id);
    if (kids !== undefined) {
      for (let i = 0; i < kids.length; i++) {
        await DownloadManager.cancel(kids[i]);
      }
      LogStore.w('dl', '已中止合集任务: ' + task.title);
      return;
    }
    const dt: request.DownloadTask | undefined = DownloadManager.active.get(task.id);
    if (dt !== undefined) {
      try {
        dt.suspend();
      } catch (e) {
      }
      try {
        dt.delete();
      } catch (e) {
      }
      DownloadManager.active.delete(task.id);
    }
    const finish: ((ok: boolean) => void) | undefined = DownloadManager.resolvers.get(task.id);
    if (finish !== undefined) {
      finish(false);
      DownloadManager.resolvers.delete(task.id);
      LogStore.w('dl', '已中止下载: ' + task.title);
    }
  }

  /** 删掉某个作品留下的所有文件（含下载到一半、还没记进 savedPaths 的） */
  static deleteByContentId(ctx: common.UIAbilityContext, contentId: string): number {
    const dir: string = DownloadManager.ensureDir(ctx);
    let n: number = 0;
    try {
      const names: string[] = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        if (names[i].includes('_' + contentId + '_')) {
          try {
            fs.unlinkSync(dir + '/' + names[i]);
            n++;
          } catch (e) {
          }
        }
      }
    } catch (e) {
      LogStore.w('dl', '扫描目录失败');
    }
    return n;
  }

  static deleteFiles(paths: string[]): number {
    let n: number = 0;
    for (let i = 0; i < paths.length; i++) {
      try {
        if (fs.accessSync(paths[i])) {
          fs.unlinkSync(paths[i]);
          n++;
        }
      } catch (e) {
        LogStore.w('dl', '删除失败: ' + paths[i]);
      }
    }
    return n;
  }

  static fileExists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (e) {
      return false;
    }
  }

  static ensureDir(ctx: common.UIAbilityContext): string {
    const dir: string = ctx.filesDir + '/douyin';
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
    } catch (e) {
      try {
        fs.mkdirSync(dir);
      } catch (e2) {
        LogStore.e('dl', '创建目录失败: ' + dir);
      }
    }
    return dir;
  }

  static cacheSize(ctx: common.UIAbilityContext): number {
    let total: number = 0;
    try {
      const cacheDir: string = ctx.cacheDir;
      const files: string[] = fs.listFileSync(cacheDir, { recursion: true });
      for (let i = 0; i < files.length; i++) {
        try {
          const p: string = files[i].startsWith('/') ? files[i] : cacheDir + '/' + files[i];
          const st: fs.Stat = fs.statSync(p);
          total += st.size;
        } catch (e) {
        }
      }
    } catch (e) {
    }
    return total;
  }

  static clearCache(ctx: common.UIAbilityContext): number {
    let removed: number = 0;
    try {
      const cacheDir: string = ctx.cacheDir;
      const files: string[] = fs.listFileSync(cacheDir);
      for (let i = 0; i < files.length; i++) {
        try {
          fs.rmdirSync(cacheDir + '/' + files[i]);
          removed++;
        } catch (e) {
          try {
            fs.unlinkSync(cacheDir + '/' + files[i]);
            removed++;
          } catch (e2) {
          }
        }
      }
    } catch (e) {
    }
    return removed;
  }

  private static headersFor(info: ContentInfo, isImage: boolean): Record<string, string> {
    return mediaHeaders(isImage, info.platform);
  }

  static fileOk(path: string): boolean {
    try {
      const st: fs.Stat = fs.statSync(path);
      return st.size > 0;
    } catch (e) {
      return false;
    }
  }

  private static downloadOne(ctx: common.UIAbilityContext, task: DownloadTask, url: string, filePath: string,
    headers: Record<string, string>, onPct: (p: number, received: number, total: number) => void): Promise<boolean> {
    return new Promise<boolean>((resolve: (v: boolean) => void) => {
      request.downloadFile(ctx, {
        url: url,
        header: headers,
        filePath: filePath
      }).then((dt: request.DownloadTask) => {
        DownloadManager.active.set(task.id, dt);
        const finish = (ok: boolean): void => {
          DownloadManager.resolvers.delete(task.id);
          DownloadManager.active.delete(task.id);
          resolve(ok);
        };
        DownloadManager.resolvers.set(task.id, finish);
        dt.on('progress', (received: number, total: number) => {
          if (total > 0) {
            onPct(received / total, received, total);
          }
        });
        dt.on('complete', () => {
          finish(true);
        });
        dt.on('fail', (err: number) => {
          LogStore.w('dl', '下载失败 code=' + err);
          finish(false);
        });
      }).catch((err: BusinessError) => {
        DownloadManager.resolvers.delete(task.id);
        DownloadManager.active.delete(task.id);
        LogStore.e('dl', 'downloadFile 异常 code=' + err.code);
        resolve(false);
      });
    });
  }

  private static async downloadWithRetry(ctx: common.UIAbilityContext, task: DownloadTask, url: string,
    filePath: string, headers: Record<string, string>, onPct: (p: number, received: number, total: number) => void): Promise<boolean> {
    for (let attempt = 0; attempt < MAX_RETRY; attempt++) {
      if (task.cancelled) {
        DownloadManager.removeQuietly(filePath);
        return false;
      }
      const ok: boolean = await DownloadManager.downloadOne(ctx, task, url, filePath, headers, onPct);
      if (task.cancelled) {
        DownloadManager.removeQuietly(filePath);
        return false;
      }
      if (ok && DownloadManager.fileOk(filePath)) {
        return true;
      }
      try {
        if (fs.accessSync(filePath)) {
          fs.unlinkSync(filePath);
        }
      } catch (e) {
      }
      LogStore.w('dl', '第 ' + (attempt + 1) + ' 次失败，重试中');
      if (attempt < MAX_RETRY - 1) {
        await new Promise<void>((resolve: () => void) => {
          setTimeout(() => {
            resolve();
          }, 600 * (attempt + 1));
        });
      }
    }
    return false;
  }

  /** 依据命名模板拼文件基名（保证包含 _{id}_ 以便删除任务时清扫） */
  private static baseFor(info: ContentInfo, cfg: DownloadConfig, stamp: number, suffix: string): string {
    const tpl: string = SettingsService.baseName(cfg.naming, info.author, info.title, info.id);
    if (tpl.length === 0) {
      return 'Douyin_' + info.id + '_' + suffix + stamp;
    }
    return tpl + '_' + info.id + '_' + suffix + stamp;
  }

  private static updateSpeed(task: DownloadTask, fileOffsetBytes: number, fileProgress: number, totalFiles: number): void {
    const now: number = Date.now();
    const totalDone: number = Math.floor(fileOffsetBytes + fileProgress * 0);
    // 用整任务累计字节（调用方已把其余文件字节算进 task.downloadedBytes）
    const lastT: number = DownloadManager.speedLastTime.get(task.id) ?? 0;
    const lastB: number = DownloadManager.speedLastBytes.get(task.id) ?? 0;
    if (lastT > 0 && now > lastT) {
      const dt: number = (now - lastT) / 1000;
      const db: number = task.downloadedBytes - lastB;
      if (dt > 0.2 && db >= 0) {
        const inst: number = db / dt;
        task.speedBytesPerSec = task.speedBytesPerSec > 0 ? Math.floor(task.speedBytesPerSec * 0.6 + inst * 0.4) : Math.floor(inst);
      }
    }
    DownloadManager.speedLastTime.set(task.id, now);
    DownloadManager.speedLastBytes.set(task.id, task.downloadedBytes);
    if (task.speedBytesPerSec > 0 && task.totalBytes > task.downloadedBytes) {
      task.etaSeconds = Math.ceil((task.totalBytes - task.downloadedBytes) / task.speedBytesPerSec);
    } else {
      task.etaSeconds = -1;
    }
    if (totalFiles > 0) {
      // 占位，避免未使用参数
    }
    if (totalDone < 0) {
      task.etaSeconds = -1;
    }
  }

  /**
   * 下载入口。
   * @param selected 图集选中的下标（null=全部）
   * @param kind CONTENT=整作品；COVER=只下封面图；AUDIO=只要音频（提取音轨为 m4a）；
   *             LIVEVIDEO=图集里只下载实况视频
   */
  static async download(ctx: common.UIAbilityContext, info: ContentInfo, task: DownloadTask,
    onUpdate: () => void, selected: number[] | null, kind: string): Promise<DownloadOutcome> {
    const outcome: DownloadOutcome = new DownloadOutcome();
    const cfg: DownloadConfig = SettingsService.loadDownload();
    task.status = TaskStatus.PENDING;
    task.progress = 0;
    task.speedBytesPerSec = 0;
    task.downloadedBytes = 0;
    task.totalBytes = 0;
    task.etaSeconds = -1;
    DownloadManager.speedLastTime.delete(task.id);
    DownloadManager.speedLastBytes.delete(task.id);

    await DownloadManager.acquireSlot();
    task.status = TaskStatus.DOWNLOADING;
    task.startedAt = Date.now();
    try {
      const dir: string = DownloadManager.ensureDir(ctx);
      const stamp: number = Date.now();

      if (kind === 'COVER') {
        const coverUrl: string = info.coverUrl;
        if (coverUrl.length === 0) {
          outcome.error = '没有封面地址';
          return outcome;
        }
        const path: string = dir + '/' + DownloadManager.baseFor(info, cfg, stamp, 'cover_') + '.jpg';
        const ok: boolean = await DownloadManager.downloadWithRetry(ctx, task, coverUrl, path, DownloadManager.headersFor(info, true),
          (p: number, received: number, total: number) => {
            task.progress = p;
            task.totalBytes = total;
            task.downloadedBytes = received;
            DownloadManager.updateSpeed(task, 0, p, 1);
            onUpdate();
          });
        if (ok) {
          task.savedPaths = [path];
          task.doneFiles = 1;
          task.progress = 1;
          outcome.ok = true;
          outcome.paths = [path];
        } else {
          outcome.error = task.cancelled ? '已取消' : '封面下载失败';
        }
        return outcome;
      }

      if (kind === 'AUDIO') {
        return await DownloadManager.downloadAudio(ctx, info, task, onUpdate, outcome);
      }

      if (kind === 'LIVEVIDEO') {
        return await DownloadManager.downloadLiveVideos(ctx, info, task, onUpdate, outcome, selected);
      }

      if (info.type === ContentType.VIDEO) {
        const candidates: string[] = info.candidateUrls.length > 0 ? info.candidateUrls : [info.videoUrl];
        for (let i = 0; i < candidates.length; i++) {
          if (task.cancelled) {
            return outcome;
          }
          const filePath: string = dir + '/' + DownloadManager.baseFor(info, cfg, stamp, '') + '.mp4';
          LogStore.i('dl', '尝试第 ' + (i + 1) + '/' + candidates.length + ' 档清晰度');
          const ok: boolean = await DownloadManager.downloadWithRetry(ctx, task, candidates[i], filePath,
            DownloadManager.headersFor(info, false), (p: number, received: number, total: number) => {
              task.progress = p;
              task.totalBytes = total;
              task.downloadedBytes = received;
              DownloadManager.updateSpeed(task, 0, p, 1);
              onUpdate();
            });
          if (task.cancelled) {
            DownloadManager.removeQuietly(filePath);
            outcome.error = '已取消';
            return outcome;
          }
          if (ok) {
            task.savedPaths = [filePath];
            task.doneFiles = 1;
            task.progress = 1;
            outcome.ok = true;
            outcome.paths = [filePath];
            LogStore.i('dl', '视频下载完成: ' + filePath.substring(filePath.lastIndexOf('/') + 1));
            return outcome;
          }
        }
        outcome.error = '所有清晰度都下载失败';
        return outcome;
      }

      // 图集
      const indices: number[] = [];
      if (selected !== null && selected.length > 0) {
        for (let i = 0; i < selected.length; i++) {
          if (selected[i] >= 0 && selected[i] < info.imageUrls.length) {
            indices.push(selected[i]);
          }
        }
      } else {
        for (let i = 0; i < info.imageUrls.length; i++) {
          indices.push(i);
        }
      }
      const total: number = indices.length;
      if (total === 0) {
        outcome.error = '没有可下载的图片';
        return outcome;
      }
      task.totalFiles = total;
      let done: number = 0;
      for (let k = 0; k < total; k++) {
        if (task.cancelled) {
          break;
        }
        const i: number = indices[k];
        const url: string = info.imageUrls[i];
        const ext: string = DownloadManager.guessExt(url);
        const imgPath: string = dir + '/' + DownloadManager.baseFor(info, cfg, stamp, (i + 1).toString() + '_') + '.' + ext;
        const ok: boolean = await DownloadManager.downloadWithRetry(ctx, task, url, imgPath, DownloadManager.headersFor(info, true),
          (p: number, received: number, totalBytes: number) => {
            task.progress = (done + p) / total;
            task.totalBytes = totalBytes * total;
            task.downloadedBytes = Math.floor(done * (totalBytes > 0 ? totalBytes : 0) + received);
            DownloadManager.updateSpeed(task, 0, p, total);
            onUpdate();
          });
        if (task.cancelled) {
          DownloadManager.removeQuietly(imgPath);
          break;
        }
        let imgSaved: boolean = ok;
        if (ok) {
          task.savedPaths = task.savedPaths.concat([imgPath]);
          done++;
          task.doneFiles = done;
          LogStore.i('dl', '图片 ' + (k + 1) + '/' + total + ' 完成');
        }
        const liveUrl: string = i < info.animatedUrls.length ? info.animatedUrls[i] : '';
        if (liveUrl.length > 0) {
          // 实况图保留「图片 + 3 秒视频」两个源文件，保存到相册时用鸿蒙原生动态照片接口（MOVING_PHOTO）写入，
          // 不再压成 Android Motion Photo JPEG（鸿蒙相册会当普通静态图片显示）。
          const livePath: string = dir + '/' + DownloadManager.baseFor(info, cfg, stamp, (i + 1).toString() + '_') + '_live.mp4';
          const liveOk: boolean = await DownloadManager.downloadWithRetry(ctx, task, liveUrl, livePath,
            DownloadManager.headersFor(info, false), (p: number, received: number, totalBytes: number) => {
            });
          if (liveOk) {
            task.savedPaths = task.savedPaths.concat([livePath]);
            LogStore.i('dl', '实况图 ' + (i + 1) + ' 已下载图片与实况视频，待保存为动态照片');
          } else {
            LogStore.w('dl', '实况图 ' + (i + 1) + ' 实况视频下载失败，仅保留图片');
          }
        }
        task.progress = done / total;
        onUpdate();
      }
      if (!task.cancelled) {
        task.progress = done >= total ? 1 : task.progress;
      }
      outcome.ok = done > 0;
      outcome.paths = task.savedPaths.slice();
      if (!outcome.ok) {
        outcome.error = task.cancelled ? '已取消' : '图片下载全部失败';
      }
      return outcome;
    } finally {
      DownloadManager.releaseSlot();
      DownloadManager.speedLastTime.delete(task.id);
      DownloadManager.speedLastBytes.delete(task.id);
    }
  }

  /**
   * 只要音频（对齐安卓版 DownloadKind.AUDIO）：
   *  1. 下最低档视频到临时文件 → 原生模块无损提取音轨封装成 .m4a（AAC 原样重封装）；
   *  2. 提取失败（无音轨/非 AAC 编码/原生模块异常）时，回退直接下载抖音原声地址（music.play_url）。
   * 临时视频不进 savedPaths，成功或失败都会清理。
   */
  private static async downloadAudio(ctx: common.UIAbilityContext, info: ContentInfo, task: DownloadTask,
    onUpdate: () => void, outcome: DownloadOutcome): Promise<DownloadOutcome> {
    const cfg: DownloadConfig = SettingsService.loadDownload();
    const dir: string = DownloadManager.ensureDir(ctx);
    const stamp: number = Date.now();
    const base: string = dir + '/' + DownloadManager.baseFor(info, cfg, stamp, 'audio_');
    const m4aPath: string = base + '.m4a';
    let finalPath: string = '';

    // 方案零：B 站 DASH 独立音轨（AAC）直接下载为 .m4a，不必先下整段视频
    if (info.directAudio && info.audioUrls.length > 0) {
      for (let i = 0; i < info.audioUrls.length && finalPath.length === 0; i++) {
        if (task.cancelled) {
          outcome.error = '已取消';
          return outcome;
        }
        if (info.audioUrls[i].length === 0) {
          continue;
        }
        LogStore.i('audio', '直接下载独立音轨 ' + (i + 1) + '/' + info.audioUrls.length);
        DownloadManager.removeQuietly(m4aPath);
        const ok: boolean = await DownloadManager.downloadWithRetry(ctx, task, info.audioUrls[i], m4aPath,
          DownloadManager.headersFor(info, false), (p: number, received: number, total: number) => {
            task.progress = p * 0.95;
            task.totalBytes = total;
            task.downloadedBytes = received;
            DownloadManager.updateSpeed(task, 0, p, 1);
            onUpdate();
          });
        if (task.cancelled) {
          DownloadManager.removeQuietly(m4aPath);
          outcome.error = '已取消';
          return outcome;
        }
        if (ok && DownloadManager.fileOk(m4aPath)) {
          finalPath = m4aPath;
        } else {
          DownloadManager.removeQuietly(m4aPath);
        }
      }
    }

    // 方案一：下载最低档视频 → 提取音轨（与原版「保存音频」一致：取的是视频里的实际声音）
    if (finalPath.length === 0 && info.type === ContentType.VIDEO) {
      const candidates: string[] = (info.candidateUrls.length > 0 ? info.candidateUrls : [info.videoUrl]).slice().reverse();
      for (let i = 0; i < candidates.length && finalPath.length === 0; i++) {
        if (task.cancelled) {
          outcome.error = '已取消';
          return outcome;
        }
        if (candidates[i].length === 0) {
          continue;
        }
        const tmp: string = dir + '/' + DownloadManager.baseFor(info, cfg, stamp, 'audiosrc_') + '.mp4';
        LogStore.i('audio', '下载第 ' + (i + 1) + '/' + candidates.length + ' 档（由低到高）用于提取音频');
        const dlOk: boolean = await DownloadManager.downloadWithRetry(ctx, task, candidates[i], tmp, DownloadManager.headersFor(info, false),
          (p: number, received: number, total: number) => {
            task.progress = p * 0.8;
            task.totalBytes = total;
            task.downloadedBytes = received;
            DownloadManager.updateSpeed(task, 0, p, 1);
            onUpdate();
          });
        if (task.cancelled) {
          DownloadManager.removeQuietly(tmp);
          outcome.error = '已取消';
          return outcome;
        }
        if (dlOk && DownloadManager.fileOk(tmp)) {
          task.progress = 0.85;
          onUpdate();
          if (AudioExtractor.extract(tmp, m4aPath)) {
            finalPath = m4aPath;
          } else {
            LogStore.w('audio', '音轨提取失败，尝试回退到原声地址');
          }
        }
        DownloadManager.removeQuietly(tmp);
      }
    }

    // 方案二：直接下载抖音原声/背景音乐地址（music.play_url），换一个后缀为 mp3/m4a 的文件名
    if (finalPath.length === 0 && info.audioUrls.length > 0) {
      for (let i = 0; i < info.audioUrls.length && finalPath.length === 0; i++) {
        if (task.cancelled) {
          outcome.error = '已取消';
          return outcome;
        }
        const ext: string = DownloadManager.audioExtFromUrl(info.audioUrls[i]);
        const alt: string = base + '_music.' + ext;
        LogStore.i('audio', '回退下载原声地址 ' + (i + 1) + '/' + info.audioUrls.length);
        DownloadManager.removeQuietly(alt);
        const dlOk: boolean = await DownloadManager.downloadWithRetry(ctx, task, info.audioUrls[i], alt, DownloadManager.headersFor(info, false),
          (p: number, received: number, total: number) => {
            task.progress = 0.2 + p * 0.8;
            task.totalBytes = total;
            task.downloadedBytes = received;
            DownloadManager.updateSpeed(task, 0, p, 1);
            onUpdate();
          });
        if (task.cancelled) {
          DownloadManager.removeQuietly(alt);
          outcome.error = '已取消';
          return outcome;
        }
        if (dlOk && DownloadManager.fileOk(alt)) {
          finalPath = alt;
        } else {
          DownloadManager.removeQuietly(alt);
        }
      }
    }

    if (finalPath.length === 0) {
      DownloadManager.removeQuietly(m4aPath);
      outcome.error = task.cancelled ? '已取消'
        : (info.type === ContentType.VIDEO ? '音频提取失败（该视频可能没有音轨，且没有可用的原声地址）'
          : '这个作品没有可单独下载的音频');
      return outcome;
    }
    try {
      task.downloadedBytes = fs.statSync(finalPath).size;
    } catch (e) {
    }
    task.savedPaths = [finalPath];
    task.doneFiles = 1;
    task.progress = 1;
    outcome.ok = true;
    outcome.paths = [finalPath];
    LogStore.i('audio', '音频下载完成: ' + finalPath.substring(finalPath.lastIndexOf('/') + 1));
    return outcome;
  }

  /** 图集只下载实况视频（不下载图片）：selected 为选中的下标，null=全部实况 */
  private static async downloadLiveVideos(ctx: common.UIAbilityContext, info: ContentInfo, task: DownloadTask,
    onUpdate: () => void, outcome: DownloadOutcome, selected: number[] | null): Promise<DownloadOutcome> {
    const cfg: DownloadConfig = SettingsService.loadDownload();
    const dir: string = DownloadManager.ensureDir(ctx);
    const stamp: number = Date.now();
    const indices: number[] = [];
    for (let i = 0; i < info.animatedUrls.length; i++) {
      if (info.animatedUrls[i].length > 0 && (selected === null || selected.includes(i))) {
        indices.push(i);
      }
    }
    if (indices.length === 0) {
      outcome.error = task.cancelled ? '已取消' : '没有可下载的实况视频';
      return outcome;
    }
    const total: number = indices.length;
    task.totalFiles = total;
    let done: number = 0;
    for (let k = 0; k < total; k++) {
      if (task.cancelled) {
        break;
      }
      const i: number = indices[k];
      const liveUrl: string = info.animatedUrls[i];
      const livePath: string = dir + '/' + DownloadManager.baseFor(info, cfg, stamp, (i + 1).toString() + '_liveonly_') + '.mp4';
      const ok: boolean = await DownloadManager.downloadWithRetry(ctx, task, liveUrl, livePath, DownloadManager.headersFor(info, false),
        (p: number, received: number, totalBytes: number) => {
          task.progress = (done + p) / total;
          task.totalBytes = totalBytes * total;
          task.downloadedBytes = Math.floor(done * (totalBytes > 0 ? totalBytes : 0) + received);
          DownloadManager.updateSpeed(task, 0, p, total);
          onUpdate();
        });
      if (task.cancelled) {
        DownloadManager.removeQuietly(livePath);
        break;
      }
      if (ok) {
        task.savedPaths = task.savedPaths.concat([livePath]);
        done++;
        task.doneFiles = done;
        LogStore.i('dl', '实况视频 ' + (k + 1) + '/' + total + ' 完成');
      }
      task.progress = done / total;
      onUpdate();
    }
    if (!task.cancelled) {
      task.progress = done >= total ? 1 : task.progress;
    }
    outcome.ok = done > 0;
    outcome.paths = task.savedPaths.slice();
    if (!outcome.ok) {
      outcome.error = task.cancelled ? '已取消' : '实况视频下载失败';
    }
    return outcome;
  }

  private static audioExtFromUrl(url: string): string {
    const path: string = url.split('?')[0].toLowerCase();
    if (path.endsWith('.m4a')) {
      return 'm4a';
    }
    if (path.endsWith('.aac')) {
      return 'aac';
    }
    if (path.endsWith('.wav')) {
      return 'wav';
    }
    return 'mp3';
  }

  private static guessExt(url: string): string {
    const path: string = url.split('?')[0].toLowerCase();
    if (path.endsWith('.png')) {
      return 'png';
    }
    if (path.endsWith('.webp')) {
      return 'webp';
    }
    return 'jpg';
  }

  private static removeQuietly(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (e) {
      LogStore.w('dl', '清理失败: ' + path);
    }
  }
}