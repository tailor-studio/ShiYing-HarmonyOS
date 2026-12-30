/** 下载与主题所需的数据模型（设置页已移除，仅保留首页使用的下载画质与默认下载配置） */

export class SaveQualityOption {
  key: string = '';
  label: string = '';
  description: string = '';

  constructor(key: string, label: string, description: string) {
    this.key = key;
    this.label = label;
    this.description = description;
  }
}

export const SAVE_QUALITIES: SaveQualityOption[] = [
  new SaveQualityOption('auto', '跟随抖音', '抖音给什么存什么'),
  new SaveQualityOption('max', '最高可用', '原画优先，文件最大'),
  new SaveQualityOption('1080', '1080p', '清晰，体积适中'),
  new SaveQualityOption('720', '720p', '省流量，保存更快'),
  new SaveQualityOption('480', '480p', '体积最小')
];

export function saveQualityLabel(key: string): string {
  for (let i = 0; i < SAVE_QUALITIES.length; i++) {
    if (SAVE_QUALITIES[i].key === key) {
      return SAVE_QUALITIES[i].label;
    }
  }
  return '最高可用';
}

export class DownloadConfig {
  saveQuality: string = 'max';
  naming: string = 'CLASSIC';
  albumName: string = 'Douyin';
  concurrency: number = 5;
  mobilePolicy: string = 'ALLOW';
  autoParseClipboard: boolean = true;
  shareAutoDownload: boolean = true;
  defaultToGallery: boolean = true;
  saveDirLabel: string = '默认（相册）';
}

export class AuroraPreset {
  name: string = '';
  c1: string = '';
  c2: string = '';
  c3: string = '';

  constructor(name: string, c1: string, c2: string, c3: string) {
    this.name = name;
    this.c1 = c1;
    this.c2 = c2;
    this.c3 = c3;
  }
}

export const AURORA_PRESETS: AuroraPreset[] = [
  new AuroraPreset('月白', '#8E9AAF', '#C5CAD6', '#6C7A93'),
  new AuroraPreset('绯樱', '#FF4D6D', '#FF8FA3', '#C9184A'),
  new AuroraPreset('青岚', '#2EC4B6', '#72EFDD', '#1B9AAA'),
  new AuroraPreset('琥珀', '#FF9F1C', '#FFBF69', '#E07A00')
];