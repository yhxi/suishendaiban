import { TodoCard } from '../TodoCard';

interface LaunchParams {
  quickTodo: boolean;
  overdueTodo: boolean;
}
interface LaunchAction {
  action: string;
  abilityName: string;
  params: LaunchParams;
}
const storage = new LocalStorage();
@Entry(storage)
@Component
struct Today {
  @LocalStorageProp('lines') private lines: string = '';
  @LocalStorageProp('extra') private extra: number = 0;
  @LocalStorageProp('overdue') private overdue: number = 0;
  @LocalStorageProp('rows') private rows: number = 3;
  @LocalStorageProp('total') private total: number = 0;
  @LocalStorageProp('countOnly') private countOnly: boolean = false;
  @LocalStorageProp('emptyLabel') private emptyLabel: string = '打开应用查看';

  private launch(quick: boolean, overdue: boolean = false): void {
    const action: LaunchAction = {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { quickTodo: quick, overdueTodo: overdue }
    };
    postCardAction(this, action);
  }

  build() {
    Column() {
      TodoCard({
        lines: this.lines, extra: this.extra, overdue: this.overdue, rows: this.rows,
        total: this.total, countOnly: this.countOnly, emptyLabel: this.emptyLabel,
        onOpen: () => this.launch(false), onAdd: () => this.launch(true),
        onOverdue: () => this.launch(false, true)
      })
    }.width('100%').height('100%')
  }
}
