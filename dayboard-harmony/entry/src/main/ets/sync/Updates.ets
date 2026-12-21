import { bundleManager, common, Want, wantConstant } from '@kit.AbilityKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { fileIo, fileUri, hash, picker } from '@kit.CoreFileKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { util } from '@kit.ArkTS';

const REPO: string = 'yhxi/suishendaiban';
const API: string = 'https://api.github.com/repos/' + REPO + '/releases?per_page=30';
const DOWNLOAD_ROOT: string = 'https://github.com/' + REPO + '/releases/download/';
const MAX_PACKAGE_SIZE: number = 100 * 1024 * 1024;
const DOWNLOAD_IDLE_MS: number = 20000;
const DOWNLOAD_LIMIT_MS: number = 120000;

interface ReleaseAsset {
  name: string;
  size: number;
  digest: string | null;
  state: string;
  browser_download_url: string;
}

interface Release {
  tag_name: string;
  draft: boolean;
  prerelease: boolean;
  assets: ReleaseAsset[];
}

export interface UpdatePackage {
  version: string;
  fileName: string;
  size: number;
  sha256: string;
  url: string;
}

export interface UpdateDownload {
  result: Promise<string>;
  cancel: () => void;
}

function compareVersions(first: string, second: string): number {
  const left = first.split('.').map((part: string) => Number(part));
  const right = second.split('.').map((part: string) => Number(part));
  for (let index = 0; index < 3; index++) {
    if (left[index] !== right[index]) {
      return left[index] - right[index];
    }
  }
  return 0;
}

export function selectUpdate(releases: Release[], current: string): UpdatePackage | null {
  let newest: UpdatePackage | null = null;
  for (const release of releases) {
    if (!release || release.draft !== false || release.prerelease !== false ||
      !/^(?:harmony-)?v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)$/.test(release.tag_name) ||
      !Array.isArray(release.assets)) {
      continue;
    }
    const version = release.tag_name.substring(release.tag_name.startsWith('harmony-') ? 'harmony-v'.length : 1);
    const fileName = 'suishendaiban-harmony-v' + version + '-unsigned.hap';
    const url = DOWNLOAD_ROOT + release.tag_name + '/' + fileName;
    const asset = release.assets.find((item: ReleaseAsset) => item && item.name === fileName &&
      item.state === 'uploaded' && item.browser_download_url === url && Number.isInteger(item.size) &&
      item.size > 0 && item.size <= MAX_PACKAGE_SIZE && /^sha256:[a-f0-9]{64}$/.test(item.digest ?? ''));
    if (!asset || !asset.digest) { continue; }
    if (!newest || compareVersions(version, newest.version) > 0 ||
      (version === newest.version && release.tag_name.startsWith('v'))) {
      newest = { version: version, fileName: fileName, size: asset.size, sha256: asset.digest.substring(7), url: url };
    }
  }
  if (!newest) { throw new Error('GitHub 上的新版本缺少可验证的安装包，请稍后重试。'); }
  return compareVersions(newest.version, current) > 0 ? newest : null;
}

export function installedVersion(): string {
  return bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION).versionName;
}

export async function findUpdate(current: string): Promise<UpdatePackage | null> {
  const session = rcp.createSession({
    requestConfiguration: { transfer: { autoRedirect: false, timeout: { connectMs: 8000, transferMs: 15000 } } }
  });
  try {
    const headers: rcp.RequestHeaders = {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'SuishenTodo-Harmony',
      'X-GitHub-Api-Version': '2022-11-28'
    };
    const response = await session.fetch(new rcp.Request(API, 'GET', headers));
    const body = response.toString();
    if (response.statusCode === 403 || response.statusCode === 429) {
      throw new Error('GitHub 暂时限制了查询频率，请稍后重试。');
    }
    if (response.statusCode !== 200 || !body) {
      throw new Error('无法读取 GitHub 版本信息，请稍后重试。');
    }
    const releases = JSON.parse(body) as Release[];
    if (!Array.isArray(releases)) {
      throw new Error('GitHub 返回了无效的版本信息。');
    }
    return selectUpdate(releases, current);
  } finally {
    session.close();
  }
}

export function downloadUpdate(context: common.UIAbilityContext, update: UpdatePackage,
  progress: (percent: number) => void): UpdateDownload {
  const path = context.cacheDir + '/' + update.fileName;
  const staging = path + '.' + util.generateRandomUUID() + '.part';
  let canceled = false;
  let closed = false;
  let receivedBytes = 0;
  let idleTimer = -1;
  let stop: (error: Error) => void = () => {};
  const interrupted = new Promise<string>((_resolve, reject) => { stop = reject; });
  const session = rcp.createSession({
    requestConfiguration: {
      transfer: { autoRedirect: true, maxAutoRedirects: 4,
        timeout: { connectMs: 10000, transferMs: DOWNLOAD_LIMIT_MS, inactivityMs: DOWNLOAD_IDLE_MS } },
      tracing: {
        httpEventsHandler: {
          onDownloadProgress: (_total: number, received: number) => {
            if (canceled || received <= receivedBytes) { return; }
            receivedBytes = received;
            resetIdleTimer();
            progress(Math.min(99, Math.floor(received * 100 / update.size)));
          }
        }
      }
    }
  });
  const closeSession = (): void => {
    if (closed) { return; }
    closed = true;
    try { session.close(); } catch (_) {}
  };
  const interrupt = (message: string): void => {
    if (canceled) { return; }
    canceled = true;
    stop(new Error(message));
    try { session.cancel(); } catch (_) {}
    closeSession();
  };
  const resetIdleTimer = (): void => {
    clearTimeout(idleTimer);
    idleTimer = setTimeout(() => { interrupt('下载长时间没有进展，请重试或用浏览器下载。'); }, DOWNLOAD_IDLE_MS);
  };
  resetIdleTimer();
  const limitTimer = setTimeout(() => { interrupt('下载超时，请重试或用浏览器下载。'); }, DOWNLOAD_LIMIT_MS);
  const transfer = async (): Promise<string> => {
    try {
      const response = await session.downloadToFile(update.url, { kind: 'file', file: staging, keepLocal: false });
      clearTimeout(idleTimer);
      if (canceled) { return ''; }
      if (response.statusCode !== 200) { throw new Error('GitHub 下载失败，请重试或用浏览器下载。'); }
      progress(99);
      if ((await fileIo.stat(staging)).size !== update.size ||
        (await hash.hash(staging, 'sha256')).toLowerCase() !== update.sha256) {
        throw new Error('安装包校验失败，请重新下载。');
      }
      if (canceled) { return ''; }
      await fileIo.rename(staging, path);
      if (!canceled) { progress(100); }
      return path;
    } finally {
      closeSession();
      await fileIo.unlink(staging).catch(() => {});
    }
  };
  const result = Promise.race([transfer(), interrupted]).finally(() => {
    clearTimeout(idleTimer);
    clearTimeout(limitTimer);
  });
  return { result: result, cancel: () => { interrupt('已取消下载。'); } };
}

export async function openUpdateInBrowser(context: common.UIAbilityContext, update: UpdatePackage): Promise<void> {
  await context.openLink(update.url, { appLinkingOnly: false });
}

export async function saveUpdate(context: common.UIAbilityContext, path: string, name: string): Promise<boolean> {
  const options = new picker.DocumentSaveOptions();
  options.newFileNames = [name];
  const locations = await new picker.DocumentViewPicker(context).save(options);
  if (locations.length === 0) {
    return false;
  }
  const destination = await fileIo.open(locations[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    await fileIo.copyFile(path, destination.fd);
  } finally {
    await fileIo.close(destination);
  }
  return true;
}

export async function openUpdate(context: common.UIAbilityContext, path: string): Promise<void> {
  const request: Want = {
    action: 'ohos.want.action.viewData',
    type: uniformTypeDescriptor.UniformDataType.OPENHARMONY_HAP,
    uri: fileUri.getUriFromPath(path),
    flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION | wantConstant.Flags.FLAG_START_WITHOUT_TIPS,
    parameters: { 'ohos.ability.params.showDefaultPicker': true }
  };
  await context.startAbility(request);
}
