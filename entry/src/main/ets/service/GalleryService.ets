import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileUri, fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { LogStore } from '../common/LogStore';

function isGalleryReadyImage(path: string): boolean {
  const p: string = path.toLowerCase();
  return p.endsWith('.jpg') || p.endsWith('.jpeg') || p.endsWith('.png') || p.endsWith('.bmp');
}

function isVideo(path: string): boolean {
  return path.toLowerCase().endsWith('.mp4');
}

function baseNameWithoutExt(path: string): string {
  const slash: number = path.lastIndexOf('/');
  const dot: number = path.lastIndexOf('.');
  const start: number = slash >= 0 ? slash + 1 : 0;
  return dot > start ? path.substring(start, dot) : path.substring(start);
}

/** 动态照片标题不能带路径非法字符 */
function safeTitle(path: string): string {
  let t: string = baseNameWithoutExt(path);
  const bad: string[] = ['..', '\\', '/', ':', '*', '?', '"', '\'', '`', '<', '>', '|', '{', '}', '[', ']'];
  for (let i = 0; i < bad.length; i++) {
    t = t.split(bad[i]).join('_');
  }
  if (t.length === 0) {
    return 'Douyin_live_' + Date.now();
  }
  return t.substring(0, 60);
}

/**
 * 抖音图集接口给的是 WebP，部分图库版本不能直接把 WebP 建为相册资产，会表现为「保存失败」。
 * 这里在保存前用 ImageKit 解码 WebP 再打包成 JPEG，存完立即删除临时 JPEG。
 */
async function convertToJpeg(path: string): Promise<string> {
  const dot: number = path.lastIndexOf('.');
  const base: string = dot > 0 ? path.substring(0, dot) : path;
  const out: string = base + '_gallery.jpg';
  let fd: number = -1;
  let source: image.ImageSource | null = null;
  let pixel: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    fd = fs.openSync(path, fs.OpenMode.READ_ONLY).fd;
    source = image.createImageSource(fd);
    pixel = await source.createPixelMap();
    packer = image.createImagePacker();
    const opts: image.PackingOption = { format: 'image/jpeg', quality: 95 };
    const data: ArrayBuffer = await packer.packToData(pixel, opts);
    const file = fs.openSync(out, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, data);
    } finally {
      fs.closeSync(file);
    }
    LogStore.i('gallery', '已转换为 JPEG: ' + out.substring(out.lastIndexOf('/') + 1));
    return out;
  } catch (e) {
    LogStore.w('gallery', '转 JPEG 失败: ' + JSON.stringify(e));
    try {
      if (fs.accessSync(out)) {
        fs.unlinkSync(out);
      }
    } catch (e2) {
    }
    return '';
  } finally {
    if (pixel !== null) {
      try {
        pixel.release();
      } catch (e) {
      }
    }
    if (source !== null) {
      try {
        source.release();
      } catch (e) {
      }
    }
    if (packer !== null) {
      try {
        packer.release();
      } catch (e) {
      }
    }
    if (fd >= 0) {
      try {
        fs.closeSync(fd);
      } catch (e) {
      }
    }
  }
}

/** 保存单张静态图片（jpg/png 直接写入，WebP 先转 JPEG） */
async function saveSingleImage(helper: photoAccessHelper.PhotoAccessHelper, ctx: common.UIAbilityContext,
  path: string): Promise<boolean> {
  let tempPath: string = '';
  try {
    let savePath: string = path;
    if (!isGalleryReadyImage(path)) {
      tempPath = await convertToJpeg(path);
      if (tempPath.length > 0) {
        savePath = tempPath;
      }
    }
    const uri: string = fileUri.getUriFromPath(savePath);
    const request: photoAccessHelper.MediaAssetChangeRequest =
      photoAccessHelper.MediaAssetChangeRequest.createImageAssetRequest(ctx, uri);
    await helper.applyChanges(request);
    LogStore.i('gallery', '已存入相册: ' + path.substring(path.lastIndexOf('/') + 1));
    return true;
  } catch (e) {
    LogStore.e('gallery', '存入相册失败: ' + JSON.stringify(e));
    return false;
  } finally {
    if (tempPath.length > 0) {
      try {
        if (fs.accessSync(tempPath)) {
          fs.unlinkSync(tempPath);
        }
      } catch (e) {
      }
    }
  }
}

/** 保存单条视频 */
async function saveSingleVideo(helper: photoAccessHelper.PhotoAccessHelper, ctx: common.UIAbilityContext,
  path: string): Promise<boolean> {
  try {
    const uri: string = fileUri.getUriFromPath(path);
    const request: photoAccessHelper.MediaAssetChangeRequest =
      photoAccessHelper.MediaAssetChangeRequest.createVideoAssetRequest(ctx, uri);
    await helper.applyChanges(request);
    LogStore.i('gallery', '已存入相册: ' + path.substring(path.lastIndexOf('/') + 1));
    return true;
  } catch (e) {
    LogStore.e('gallery', '存入相册失败: ' + JSON.stringify(e));
    return false;
  }
}

/**
 * 保存为鸿蒙原生动态照片（MOVING_PHOTO）：
 * 同一资产的 IMAGE_RESOURCE + VIDEO_RESOURCE，相册里长按/实况播放能看到 3 秒动态效果。
 * 之前压成 Android Motion Photo JPEG 会被鸿蒙相册当成普通静态图片。
 */
async function saveMovingPhoto(helper: photoAccessHelper.PhotoAccessHelper, ctx: common.UIAbilityContext,
  imagePath: string, videoPath: string): Promise<boolean> {
  let tempJpeg: string = '';
  try {
    let jpegPath: string = imagePath;
    const low: string = imagePath.toLowerCase();
    if (!low.endsWith('.jpg') && !low.endsWith('.jpeg')) {
      tempJpeg = await convertToJpeg(imagePath);
      if (tempJpeg.length === 0) {
        return false;
      }
      jpegPath = tempJpeg;
    }
    const opts: photoAccessHelper.CreateOptions = {
      title: safeTitle(imagePath),
      subtype: photoAccessHelper.PhotoSubtype.MOVING_PHOTO
    };
    const request: photoAccessHelper.MediaAssetChangeRequest =
      photoAccessHelper.MediaAssetChangeRequest.createAssetRequest(ctx, photoAccessHelper.PhotoType.IMAGE, 'jpg', opts);
    request.addResource(photoAccessHelper.ResourceType.IMAGE_RESOURCE, fileUri.getUriFromPath(jpegPath));
    request.addResource(photoAccessHelper.ResourceType.VIDEO_RESOURCE, fileUri.getUriFromPath(videoPath));
    await helper.applyChanges(request);
    LogStore.i('gallery', '已存入相册（动态照片）: ' + baseNameWithoutExt(imagePath));
    return true;
  } catch (e) {
    LogStore.e('gallery', '动态照片保存失败: ' + JSON.stringify(e));
    return false;
  } finally {
    if (tempJpeg.length > 0) {
      try {
        if (fs.accessSync(tempJpeg)) {
          fs.unlinkSync(tempJpeg);
        }
      } catch (e) {
      }
    }
  }
}

/**
 * 保存到系统相册（必须在 SaveButton 安全控件的 onClick 回调里调用）。
 * 三方应用不能静默写图库，安全控件点击后给一次性授权，直接从沙箱文件建资产。
 * 实况图在 savedPaths 中是「图片 + 同名 _live.mp4」成对出现，这里合并写成一条原生动态照片；
 * 若动态照片写入失败，则退回分别保存图片与视频，保证内容不丢。
 */
export async function saveFilesToGallery(ctx: common.UIAbilityContext, paths: string[]): Promise<number> {
  if (paths.length === 0) {
    return 0;
  }
  let success: number = 0;
  const handled: string[] = [];
  const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
  for (let i = 0; i < paths.length; i++) {
    const path: string = paths[i];
    if (handled.includes(path)) {
      continue;
    }
    if (!isVideo(path)) {
      const dot: number = path.lastIndexOf('.');
      const imgBase: string = dot > 0 ? path.substring(0, dot) : path;
      const liveCandidate: string = imgBase + '_live.mp4';
      const liveIdx: number = paths.indexOf(liveCandidate);
      if (liveIdx >= 0 && liveIdx !== i) {
        handled.push(liveCandidate);
        const movingOk: boolean = await saveMovingPhoto(helper, ctx, path, liveCandidate);
        if (movingOk) {
          success++;
          continue;
        }
        // 动态照片写入失败：退回单图 + 单视频保存
        LogStore.w('gallery', '动态照片失败，退回分别保存图片和视频');
        const imgOk: boolean = await saveSingleImage(helper, ctx, path);
        if (imgOk) {
          success++;
        }
        const vidOk: boolean = await saveSingleVideo(helper, ctx, liveCandidate);
        if (vidOk) {
          success++;
        }
        continue;
      }
    }
    if (isVideo(path)) {
      const vidOk: boolean = await saveSingleVideo(helper, ctx, path);
      if (vidOk) {
        success++;
      }
    } else {
      const imgOk: boolean = await saveSingleImage(helper, ctx, path);
      if (imgOk) {
        success++;
      }
    }
  }
  return success;
}