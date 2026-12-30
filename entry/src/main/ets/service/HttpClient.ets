import { http } from '@kit.NetworkKit';
import { LogStore } from '../common/LogStore';

export const USER_AGENT: string =
  'Mozilla/5.0 (Linux; Android 14; Xiaomi 14 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

export class HttpResult {
  code: number = 0;
  body: string = '';
  location: string = '';
  setCookie: string = '';
}

/** 捕获重定向目标 URL（部分分享页落地 HTML 是空壳，不含作品 ID） */
class RedirectCaptureInterceptor implements http.HttpInterceptor {
  interceptorType: http.InterceptorType = http.InterceptorType.REDIRECTION;
  redirectUrl: string = '';

  async interceptorHandle(reqContext: http.HttpRequestContext, rspContext: http.HttpResponse): Promise<boolean> {
    try {
      const text: string = JSON.stringify(rspContext.header);
      const map: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
      const lower: Object | undefined = map['location'];
      const upper: Object | undefined = map['Location'];
      if (typeof lower === 'string' && (lower as string).length > 0) {
        this.redirectUrl = lower as string;
      } else if (typeof upper === 'string' && (upper as string).length > 0) {
        this.redirectUrl = upper as string;
      } else if (reqContext.url.length > 0) {
        this.redirectUrl = reqContext.url;
      }
    } catch (e) {
      if (reqContext.url.length > 0) {
        this.redirectUrl = reqContext.url;
      }
    }
    return true;
  }
}

export function baseHeaders(): Record<string, string> {
  const h: Record<string, string> = {
    'User-Agent': USER_AGENT,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'Accept-Encoding': 'identity',
    'Connection': 'keep-alive',
    'Referer': 'https://www.douyin.com/',
    'Upgrade-Insecure-Requests': '1'
  };
  return h;
}

/** 下载 CDN 资源用：抖音要求 douyin Referer，B 站 CDN 要求 bilibili Referer + 桌面 UA */
export function mediaHeaders(isImage: boolean, platform: string = 'douyin'): Record<string, string> {
  if (platform === 'bilibili') {
    const hb: Record<string, string> = {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36',
      'Referer': 'https://www.bilibili.com/',
      'Origin': 'https://www.bilibili.com',
      'Accept': isImage ? 'image/jpeg,image/*;q=0.9,*/*;q=0.8' : '*/*'
    };
    return hb;
  }
  const h: Record<string, string> = {
    'User-Agent': USER_AGENT,
    'Referer': 'https://www.douyin.com/',
    'Accept': isImage ? 'image/jpeg,image/*;q=0.9,*/*;q=0.8' : '*/*'
  };
  return h;
}

function readHeaders(header: Object, res: HttpResult): void {
  try {
    const text: string = JSON.stringify(header);
    const map: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
    const loc = map['location'];
    if (typeof loc === 'string') {
      res.location = loc;
    }
    const ckRaw: Object | undefined = map['set-cookie'];
    if (ckRaw !== undefined && ckRaw !== null) {
      const ckText: string = JSON.stringify(ckRaw);
      if (ckText.startsWith('"')) {
        res.setCookie = ckText.substring(1, ckText.length - 1);
      } else if (ckText.startsWith('[')) {
        const arr: string[] = JSON.parse(ckText) as string[];
        if (arr.length > 0) {
          res.setCookie = arr[0];
        }
      }
    }
  } catch (e) {
    LogStore.w('http', 'readHeaders failed');
  }
}

/**
 * 注意 maxRedirects 的坑：设 0 不是「返回 302 让我自己跟」，而是「一次跳转都不许」，
 * 遇到 302 直接抛 2300047（libcurl 语义）。平台也不给最终 URL，所以只能让它跟到底。
 */
export async function httpRequest(url: string, method: http.RequestMethod, headers: Record<string, string>,
  body: string, maxRedirects: number): Promise<HttpResult> {
  const res = new HttpResult();
  const client = http.createHttp();
  try {
    const options: http.HttpRequestOptions = {
      method: method,
      header: headers,
      expectDataType: http.HttpDataType.STRING,
      usingCache: false,
      connectTimeout: 15000,
      readTimeout: 30000,
      maxRedirects: maxRedirects > 0 ? maxRedirects : 10
    };
    if (body.length > 0) {
      options.extraData = body;
    }
    const resp = await client.request(url, options);
    res.code = resp.responseCode;
    if (typeof resp.result === 'string') {
      res.body = resp.result as string;
    }
    readHeaders(resp.header, res);
  } catch (e) {
    LogStore.e('http', '请求失败: ' + url.substring(0, 80) + ' → ' + JSON.stringify(e));
  } finally {
    client.destroy();
  }
  return res;
}

/**
 * 与 httpRequest 相同，但通过 HTTP 拦截器记录重定向目标 URL。
 * 用于抖音短链：某些新分享页（如 /share/slides/）落地 HTML 不包含作品 ID，需要靠最终 URL 取 ID。
 */
export async function httpRequestCaptureRedirect(url: string, method: http.RequestMethod,
  headers: Record<string, string>, body: string, maxRedirects: number): Promise<HttpResult> {
  const res = new HttpResult();
  const client = http.createHttp();
  const interceptor = new RedirectCaptureInterceptor();
  try {
    const chain = new http.HttpInterceptorChain();
    chain.addChain([interceptor]);
    chain.apply(client);
    const options: http.HttpRequestOptions = {
      method: method,
      header: headers,
      expectDataType: http.HttpDataType.STRING,
      usingCache: false,
      connectTimeout: 15000,
      readTimeout: 30000,
      maxRedirects: maxRedirects > 0 ? maxRedirects : 10
    };
    if (body.length > 0) {
      options.extraData = body;
    }
    const resp = await client.request(url, options);
    res.code = resp.responseCode;
    if (typeof resp.result === 'string') {
      res.body = resp.result as string;
    }
    readHeaders(resp.header, res);
    if (interceptor.redirectUrl.length > 0) {
      res.location = interceptor.redirectUrl;
    }
  } catch (e) {
    LogStore.e('http', '重定向捕获请求失败: ' + url.substring(0, 80) + ' → ' + JSON.stringify(e));
  } finally {
    client.destroy();
  }
  return res;
}