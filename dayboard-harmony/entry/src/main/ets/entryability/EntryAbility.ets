import { UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

import { TodoWidget } from '../widget/TodoWidget';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want): void {
    this.handleWidgetLaunch(want);
  }
  onNewWant(want: Want): void {
    this.handleWidgetLaunch(want);
  }
  private handleWidgetLaunch(want: Want): void {
    const raw = want.parameters?.['params'];
    if (typeof raw !== 'string') { return; }
    try {
      const params: Record<string, Object> = JSON.parse(raw);
      if (typeof params['taskId'] === 'string' && params['taskId']) { TodoWidget.requestTask(params['taskId'] as string); }
      else if (params['overdueTodo'] === true) { TodoWidget.requestOverdue(); }
      else if (params['quickTodo'] === true) { TodoWidget.requestQuickEntry(); }
    } catch (_) {}
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    stage.loadContent('pages/Index', (error) => {
      if (error.code) {
        hilog.error(0x0000, 'SuishenTodo', 'Failed to load main page: %{public}d', error.code);
      }
    });
  }
}
