import { NativeTone } from './NativeStyle';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { downloadUpdate, findUpdate, installedVersion, openUpdate, openUpdateInBrowser,
  saveUpdate, UpdateDownload, UpdatePackage } from '../sync/Updates';

@Component
export struct UpdatePanel {
  @State private version: string = '';
  @State private status: string = '正在读取版本…';
  @State private update: UpdatePackage | null = null;
  @State private percent: number = 0;
  @State private checking: boolean = false;
  @State private downloading: boolean = false;
  @State private transferOpen: boolean = false;
  @State private downloaded: string = '';
  private active: boolean = false;
  private activeDownload: UpdateDownload | null = null;
  onClose: () => void = () => {};

  aboutToAppear(): void {
    this.active = true;
    this.check();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.cancelDownload();
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async check(): Promise<void> {
    this.checking = true;
    this.status = '正在检查 GitHub 更新…';
    this.update = null;
    this.downloaded = '';
    this.percent = 0;
    try {
      this.version = installedVersion();
      const update = await findUpdate(this.version);
      if (!this.active) { return; }
      this.update = update;
      this.status = update ? '发现新版本 v' + update.version : '当前已是最新版本';
    } catch (error) {
      if (this.active) { this.status = this.errorMessage(error as Error, '无法连接 GitHub，请检查网络后重试。'); }
    } finally {
      if (this.active) { this.checking = false; }
    }
  }

  private errorMessage(error: Error, fallback: string): string {
    return /[\u4e00-\u9fff]/.test(error.message) ? error.message : fallback;
  }

  private async download(): Promise<void> {
    const update = this.update;
    if (!update || this.downloading || this.downloaded) {
      return;
    }
    this.downloading = true;
    this.status = '正在连接下载服务器…';
    this.percent = 0;
    let attempt: UpdateDownload | null = null;
    try {
      attempt = downloadUpdate(this.context(), update, (value: number) => {
        if (!this.active || !attempt || this.activeDownload !== attempt) { return; }
        this.percent = Math.max(this.percent, value);
        this.status = value >= 99 ? '正在校验安装包…' : '正在下载更新…';
      });
      this.activeDownload = attempt;
      const path = await attempt.result;
      if (!this.active || this.activeDownload !== attempt) { return; }
      this.downloaded = path;
      this.status = '下载完成';
    } catch (error) {
      if (!this.active || this.activeDownload !== attempt) { return; }
      this.percent = 0;
      this.status = this.errorMessage(error as Error, '下载失败，请重试或用浏览器下载。');
    } finally {
      if (this.activeDownload === attempt) {
        this.activeDownload = null;
        this.downloading = false;
      }
    }
  }

  private cancelDownload(): void {
    const attempt = this.activeDownload;
    if (!attempt) { return; }
    this.activeDownload = null;
    attempt.cancel();
    this.downloading = false;
    this.percent = 0;
    this.status = '已取消下载。';
  }

  private async openBrowser(): Promise<void> {
    const update = this.update;
    if (!update) { return; }
    try { await openUpdateInBrowser(this.context(), update); }
    catch (_) { if (this.active) { this.status = '无法打开浏览器，请在 GitHub 发行页下载。'; } }
  }

  private async transfer(open: boolean): Promise<void> {
    if (!this.downloaded || !this.update || this.transferOpen) {
      return;
    }
    this.transferOpen = true;
    try {
      if (!await fileIo.access(this.downloaded)) {
        this.downloaded = '';
        this.percent = 0;
        this.status = '下载文件已失效，请重新下载。';
      } else if (open) {
        await openUpdate(this.context(), this.downloaded);
        this.status = '下载完成';
      } else if (await saveUpdate(this.context(), this.downloaded, this.update.fileName)) {
        this.status = '安装包已保存';
      }
    } catch (error) {
      if (open && (error as BusinessError).code === 16000019) {
        this.status = '系统未找到可打开 HAP 的应用。可保存后在签名工具内导入。';
      } else {
        this.status = open ? '无法打开 HAP，可先保存到文件。' : '无法保存安装包，请重试。';
      }
    } finally {
      this.transferOpen = false;
    }
  }

  build() {
    Column({ space: 16 }) {
      Row() {
        Text('版本更新').fontSize(27).fontWeight(FontWeight.Bold).fontColor(NativeTone.ink).layoutWeight(1)
        Button('返回', { type: ButtonType.Normal }).height(36).borderRadius(10)
          .fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
          .onClick(() => { this.onClose(); })
      }.width('100%')
      Column({ space: 12 }) {
        if (this.version) {
          Text('当前版本 v' + this.version).fontSize(13).fontColor(NativeTone.secondary).width('100%')
        }
        Text(this.status).fontSize(17).fontWeight(FontWeight.Medium).fontColor(NativeTone.ink).width('100%')
        if (this.downloading || this.downloaded) {
          Row({ space: 12 }) {
            Progress({ value: this.percent, total: 100, type: ProgressType.Linear }).layoutWeight(1)
              .color(NativeTone.accent).style({ strokeWidth: 6 })
            Text(this.percent.toString() + '%').fontSize(13).fontColor(NativeTone.secondary)
          }.width('100%')
        }
        if (this.update) {
          Text('下载 → 签名 → 覆盖安装。请使用与当前安装一致的签名，并在系统提示中选择覆盖安装。')
            .fontSize(13).fontColor(NativeTone.secondary).width('100%')
        }
        if (this.downloaded) {
          Text('点「打开」，选择 HoKit 等签名工具。也可以保存到文件后在签名工具中导入。').fontSize(13)
            .fontColor(NativeTone.secondary).width('100%')
          Row({ space: 8 }) {
            Button('打开').layoutWeight(1).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction)
              .enabled(!this.transferOpen).onClick(() => { this.transfer(true); })
            Button('保存到文件').layoutWeight(1).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
              .enabled(!this.transferOpen).onClick(() => { this.transfer(false); })
          }.width('100%')
        } else if (this.downloading) {
          Button('取消下载').width('100%').fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
            .onClick(() => { this.cancelDownload(); })
        } else if (this.update) {
          Row({ space: 8 }) {
            Button('下载安装包').layoutWeight(1).backgroundColor(NativeTone.action).fontColor(NativeTone.onAction).onClick(() => { this.download(); })
            Button('用浏览器下载').layoutWeight(1).fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
              .onClick(() => { this.openBrowser(); })
          }.width('100%')
        } else if (!this.checking) {
          Button('重新检查').width('100%').fontColor(NativeTone.accent).backgroundColor(NativeTone.quiet)
            .onClick(() => { this.check(); })
        }
      }.width('100%').padding(16).backgroundColor(NativeTone.surface).borderRadius(15)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
