import { Want } from '@kit.AbilityKit';
import { FormExtensionAbility, formBindingData, formProvider } from '@kit.FormKit';
import { TodoWidget } from './TodoWidget';

export default class TodoFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const id = want.parameters?.['ohos.extra.param.key.form_identity'];
    const name = want.parameters?.['ohos.extra.param.key.form_name'];
    const rows = TodoWidget.rowsForForm(typeof name === 'string' ? name : '');
    if (typeof id === 'string') {
      try { TodoWidget.register(this.context, id, rows); } catch (_) {}
    }
    return TodoWidget.binding(this.context, rows);
  }
  onUpdateForm(id: string): void {
    formProvider.updateForm(id, TodoWidget.binding(this.context, TodoWidget.rowsForId(this.context, id))).catch(() => {});
  }
  onRemoveForm(id: string): void {
    TodoWidget.remove(this.context, id);
  }
}
