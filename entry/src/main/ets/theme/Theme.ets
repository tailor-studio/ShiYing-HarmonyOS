/** 主题色板：与绿色应用图标呼应的翡翠绿 + 温润中性底色 */
export class Palette {
  dark: boolean = true;
  bg: string = '#0B1210';
  surface: string = '#131C18';
  surfaceAlt: string = '#1C2924';
  text: string = '#F2F7F4';
  sub: string = '#9EB0A7';
  faint: string = '#6E8178';
  line: string = '#25332D';
  accent: string = '#3DDC97';
  onAccent: string = '#07130D';
  accentSoft: string = '#173A2D';
  success: string = '#3DDC97';
  danger: string = '#FF7A7A';
  warn: string = '#F2B84B';
  chipBg: string = '#1E2D26';
  overlay: string = 'rgba(0,0,0,0.65)';
  inputBg: string = '#17231E';
}

export function paletteOf(dark: boolean): Palette {
  const p: Palette = new Palette();
  p.dark = dark;
  if (dark) {
    return p;
  }
  p.bg = '#F3F6F3';
  p.surface = '#FFFFFF';
  p.surfaceAlt = '#EDF3EF';
  p.text = '#17231D';
  p.sub = '#5C6C64';
  p.faint = '#94A29B';
  p.line = '#E3EAE5';
  p.accent = '#0E8F65';
  p.onAccent = '#FFFFFF';
  p.accentSoft = '#DDF2E8';
  p.success = '#0E8F65';
  p.danger = '#D64545';
  p.warn = '#B7791F';
  p.chipBg = '#EAF2ED';
  p.overlay = 'rgba(10,18,14,0.45)';
  p.inputBg = '#F3F7F4';
  return p;
}