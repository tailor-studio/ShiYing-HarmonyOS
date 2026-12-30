import { LogStore } from './LogStore';

/** 兼容旧调用点的轻量日志门面，实际写入统一日志仓库 LogStore */
export class Logger {
  static log(tag: string, msg: string): void {
    LogStore.i(tag, msg);
  }
}