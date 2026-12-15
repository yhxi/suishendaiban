import { util } from '@kit.ArkTS';
import { Cloud, loadSession, saveSession, clearSession, LOGIN_REQUIRED, Snapshot, SyncState, Todo,
  Acknowledgement } from '../sync/Cloud';
import { UpdatePanel } from './UpdatePanel';

@Entry
@Component
struct Index {
  @State private tasks: Todo[] = [];
  @State private title: string = '';
  @State private username: string = '';
  @State private password: string = '';
  @State private signedIn: boolean = false;
  @State private settingsOpen: boolean = false;
  @State private updatesOpen: boolean = false;
  @State private busy: boolean = false;
  @State private ready: boolean = false;
  @State private status: string = '正在连接';
  @State private windows: string = '未确认';
  @State private harmony: string = '未确认';
  @State private message: string = '';
  private cloud: Cloud | null = null;
  private clock: number = -1;
  private draftId: string = '';
  private draftTitle: string = '';

  async aboutToAppear(): Promise<void> {
    const session = await loadSession();
    if (session) {
      this.cloud = new Cloud(session.token);
      this.username = session.username;
      this.signedIn = true;
      await this.refresh();
    } else {
      this.settingsOpen = true;
      this.status = '登录账号后自动同步';
    }
  }

  onPageShow(): void {
    if (this.clock < 0) {
      this.clock = setInterval(() => {
        this.refresh();
      }, 15000);
    }
    this.refresh();
  }

  onPageHide(): void {
    clearInterval(this.clock);
    this.clock = -1;
  }

  private platformState(device: Acknowledgement | null, revision: number): string {
    if (device === null) {
      return '未连接';
    }
    return device.revision === revision ? '已同步' : '等待同步';
  }

  private async apply(cloud: Cloud, snapshot: Snapshot): Promise<void> {
    if (!Array.isArray(snapshot.tasks) || !Number.isInteger(snapshot.revision)) {
      throw new Error('服务器数据格式有误。');
    }
    this.tasks = snapshot.tasks;
    this.ready = true;
    let state: SyncState;
    try {
      state = await cloud.seen(snapshot.revision);
    } catch (error) {
      if ((error as Error).message === LOGIN_REQUIRED) {
        throw new Error(LOGIN_REQUIRED);
      }
      throw new Error('已收到待办，但服务器未确认同步状态。请刷新重试。');
    }
    this.windows = this.platformState(state.windows, state.revision);
    this.harmony = this.platformState(state.harmony, state.revision);
    if (state.revision !== snapshot.revision) {
      this.status = '服务器有更新';
    } else if (this.windows === '已同步' && this.harmony === '已同步') {
      this.status = '两端数据已同步';
    } else {
      this.status = '已保存到云端，等待另一端';
    }
  }

  private failed(error: Error): void {
    this.status = '同步未确认';
    this.windows = '未确认';
    this.harmony = '未确认';
    this.message = /[\u4e00-\u9fff]/.test(error.message)
      ? error.message : '暂时无法连接同步服务，请检查网络后重试。';
    if (error.message === LOGIN_REQUIRED) {
      this.resetAccount();
      this.status = '登录已失效';
      clearSession().catch(() => {});
    }
  }

  private async refresh(): Promise<void> {
    const cloud = this.cloud;
    if (!cloud || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.apply(cloud, await cloud.tasks());
      this.message = '';
    } catch (error) {
      this.failed(error as Error);
    } finally {
      this.busy = false;
    }
  }

  private async connect(register: boolean): Promise<void> {
    const name = this.username.trim().toLowerCase();
    if (this.busy) {
      return;
    }
    if (!/^[a-z0-9_.-]{3,32}$/.test(name) || this.password.length < 10) {
      this.message = '请输入随身待办用户名和至少 10 位的密码。';
      return;
    }
    this.busy = true;
    try {
      const session = await new Cloud().signIn(name, this.password, register);
      const cloud = new Cloud(session.token);
      await saveSession(session);
      this.cloud = cloud;
      this.signedIn = true;
      this.username = session.username;
      this.password = '';
      this.settingsOpen = false;
      await this.apply(cloud, await cloud.tasks());
      this.message = '';
    } catch (error) {
      this.failed(error as Error);
    } finally {
      this.busy = false;
    }
  }

  private resetAccount(): void {
    this.cloud = null;
    this.signedIn = false;
    this.ready = false;
    this.tasks = [];
    this.title = '';
    this.draftId = '';
    this.draftTitle = '';
    this.settingsOpen = true;
    this.windows = '未确认';
    this.harmony = '未确认';
  }

  private async disconnect(): Promise<void> {
    const cloud = this.cloud;
    if (!cloud || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await clearSession();
      this.resetAccount();
      this.status = '已退出账号';
      this.message = '';
      await cloud.signOut().catch(() => {});
    } catch (_) {
      this.message = '无法清除本机登录状态，请重试。';
    } finally {
      this.busy = false;
    }
  }

  private async add(): Promise<void> {
    const cloud = this.cloud;
    const title = this.title.trim();
    if (!cloud || this.busy || !title) {
      return;
    }
    if (title !== this.draftTitle || !this.draftId) {
      this.draftId = util.generateRandomUUID();
      this.draftTitle = title;
    }
    this.busy = true;
    try {
      const snapshot = await cloud.add(this.draftId, title);
      this.title = '';
      this.draftId = '';
      await this.apply(cloud, snapshot);
      this.message = '';
    } catch (error) {
      this.failed(error as Error);
    } finally {
      this.busy = false;
    }
  }

  private async setDone(task: Todo): Promise<void> {
    const cloud = this.cloud;
    if (!cloud || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.apply(cloud, await cloud.toggle(task.id, task.completedAt === null));
      this.message = '';
    } catch (error) {
      this.failed(error as Error);
    } finally {
      this.busy = false;
    }
  }

  @Builder
  private device(label: string, state: string) {
    Column({ space: 4 }) {
      Text(label).fontSize(12).fontColor('#566D60')
      Text(state).fontSize(14).fontWeight(FontWeight.Medium)
        .fontColor(state === '已同步' ? '#17604E' : '#624F33')
    }.alignItems(HorizontalAlign.Start).layoutWeight(1)
  }

  @Builder
  private todoPage() {
      Row({ space: 8 }) {
        Text('随身待办').fontSize(31).fontWeight(FontWeight.Bold).fontColor('#17392D').layoutWeight(1)
        Button('更新', { type: ButtonType.Normal })
          .borderRadius(10).fontColor('#17604E').backgroundColor('#E8EEE7').height(36)
          .onClick(() => { this.updatesOpen = true; })
        Button(this.settingsOpen && this.signedIn ? '返回' : '账号', { type: ButtonType.Normal })
          .borderRadius(10).fontColor('#17604E').backgroundColor('#E8EEE7').height(36)
          .enabled(!this.busy).onClick(() => { this.settingsOpen = !this.settingsOpen || !this.signedIn; })
      }.width('100%')

      Column({ space: 12 }) {
        Row() {
          Text(this.busy ? '正在同步…' : this.status).fontSize(16).fontWeight(FontWeight.Medium)
            .fontColor('#17392D').layoutWeight(1)
          Button('刷新', { type: ButtonType.Normal }).height(32).borderRadius(8)
            .fontColor('#17604E').backgroundColor('#FBFDF9')
            .enabled(this.cloud !== null && !this.busy).onClick(() => { this.refresh(); })
        }.width('100%')
        Row({ space: 14 }) {
          this.device('Windows', this.windows)
          this.device('鸿蒙', this.harmony)
        }.width('100%')
      }.width('100%').padding(15).borderRadius(18).backgroundColor('#E2EFE5')

      if (this.message) {
        Text(this.message).fontSize(13).fontColor('#984023').width('100%')
      }

      if (this.settingsOpen || !this.signedIn) {
        Column({ space: 12 }) {
          if (this.signedIn) {
            Text(this.username).fontSize(18).fontWeight(FontWeight.Medium).width('100%')
            Button('退出登录', { type: ButtonType.Normal }).borderRadius(10).width('100%')
              .backgroundColor('#17604E').enabled(!this.busy).onClick(() => { this.disconnect(); })
          } else {
            Text('登录随身待办').fontSize(18).fontWeight(FontWeight.Medium).width('100%')
            Text('使用 Windows 上的同一个账号').fontSize(13).fontColor('#566D60').width('100%')
            TextInput({ placeholder: '用户名', text: this.username }).maxLength(32).height(44)
              .enabled(!this.busy).onChange((text: string) => { this.username = text; })
            TextInput({ placeholder: '密码', text: this.password }).type(InputType.Password).maxLength(128).height(44)
              .enabled(!this.busy).onChange((text: string) => { this.password = text; })
              .onSubmit(() => { this.connect(false); })
            Button('登录', { type: ButtonType.Normal }).borderRadius(10).width('100%')
              .backgroundColor('#17604E').enabled(!this.busy).onClick(() => { this.connect(false); })
            Button('注册账号', { type: ButtonType.Normal }).borderRadius(10).width('100%')
              .fontColor('#17604E').backgroundColor('#E8EEE7')
              .enabled(!this.busy).onClick(() => { this.connect(true); })
          }
        }.width('100%').padding(16).backgroundColor('#FFFFFF').borderRadius(15)
      } else {
        Row({ space: 9 }) {
          TextInput({ placeholder: '写一条待办', text: this.title }).layoutWeight(1).height(45)
            .backgroundColor('#FFFFFF').borderRadius(11).maxLength(160)
            .enabled(this.ready && !this.busy).onChange((text: string) => { this.title = text; })
            .onSubmit(() => { this.add(); })
          Button('添加', { type: ButtonType.Normal }).height(45).borderRadius(11)
            .backgroundColor('#17604E').enabled(this.ready && !this.busy && this.title.trim().length > 0)
            .onClick(() => { this.add(); })
        }.width('100%')
        if (this.tasks.length === 0) {
          Text(this.ready ? '还没有待办，先加一条。' : '连接成功后会显示云端待办。')
            .fontSize(14).fontColor('#566D60').padding(12).width('100%')
        } else {
          List({ space: 7 }) {
            ForEach(this.tasks, (task: Todo) => {
              ListItem() {
                Row({ space: 10 }) {
                  Checkbox({ name: task.id })
                    .select(task.completedAt !== null).selectedColor('#17604E').enabled(!this.busy)
                    .onChange(() => { this.setDone(task); })
                  Column({ space: 4 }) {
                    Text(task.title).fontSize(16).fontColor(task.completedAt ? '#67796E' : '#17392D')
                      .decoration({ type: task.completedAt ? TextDecorationType.LineThrough : TextDecorationType.None })
                    if (task.dueDate) {
                      Text('到期 ' + task.dueDate).fontSize(12).fontColor('#566D60')
                    }
                    if (task.priority > 0) {
                      Text(task.priority === 2 ? '紧急' : '重要').fontSize(12).fontColor('#984023')
                    }
                    if (task.notes) {
                      Text(task.notes).fontSize(13).fontColor('#566D60').maxLines(3)
                    }
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                }.width('100%').padding(12).backgroundColor('#FFFFFF').borderRadius(13)
              }
            }, (task: Todo) => task.id + task.updatedAt)
          }.width('100%').layoutWeight(1)
        }
      }
  }

  build() {
    Column({ space: 14 }) {
      if (this.updatesOpen) {
        UpdatePanel({ onClose: () => { this.updatesOpen = false; } })
      } else {
        this.todoPage()
      }
    }.width('100%').height('100%').padding({ top: 22, bottom: 16, left: 18, right: 18 })
      .backgroundColor('#F3F6F0').alignItems(HorizontalAlign.Start)
  }
}
