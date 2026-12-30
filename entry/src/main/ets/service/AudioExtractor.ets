import audioNative from 'libaudioextract.so';
import { fileIo as fs } from '@kit.CoreFileKit';
import { LogStore } from '../common/LogStore';

/**
 * 从已下载到本地的 MP4 中无损提取音轨为 M4A（AAC 原样重封装，不解码不重编码）。
 * 底层是自带的原生模块 libaudioextract.so（AVCodec Kit：OH_AVSource/AVDemuxer/AVMuxer）。
 */
export class AudioExtractor {
  static extract(videoPath: string, m4aPath: string): boolean {
    try {
      const code: number = audioNative.extractAudio(videoPath, m4aPath);
      if (code !== 0) {
        LogStore.w('audio', '音轨提取失败 code=' + code);
        return false;
      }
      const st: fs.Stat = fs.statSync(m4aPath);
      if (st.size > 1024) {
        LogStore.i('audio', '音轨提取成功，大小 ' + st.size + 'B');
        return true;
      }
      LogStore.w('audio', '音轨提取结果过小: ' + st.size + 'B');
      return false;
    } catch (e) {
      LogStore.e('audio', '音轨提取异常: ' + JSON.stringify(e));
      return false;
    }
  }
}