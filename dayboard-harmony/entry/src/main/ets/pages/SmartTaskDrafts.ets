import { validBulkDate } from '../sync/BulkReschedule';
import { dateKey } from './TaskViews';

export interface SmartTaskDraft {
  title: string;
  dueDate: string | null;
  notes: string;
  priority: number;
  reminderTime?: string;
}

export interface SmartDraftDefaults {
  dueDate: string | null;
  notes: string;
  priority: number;
}

const DATE_PREFIX: RegExp = /^(今天|明天|后天|(?:本|这|下)?(?:周|星期)[一二三四五六日天]|(?:\d{4}年)?[一二两三四五六七八九十\d]{1,3}月[一二两三四五六七八九十\d]{1,3}[日号]|\d{4}-\d{2}-\d{2})(?:之前|以前|截止|前)?\s*/;
const CLAUSE_BOUNDARY: RegExp = /[。！？!?；;\n]+|[，,]?\s*(?:然后(?:再)?|接着|另外|再就是)[，,：:\s]*|[，,]\s*(?=(?:今天|明天|后天|(?:本|这|下)?(?:周|星期)[一二三四五六日天]|[一二两三四五六七八九十\d]{1,3}月[一二两三四五六七八九十\d]{1,3}[日号]|\d{4}-\d{2}-\d{2}|上午|下午|晚上|还要|记得|帮我))/;
const CLOCK_PREFIX: RegExp = /^((?:凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*(?:\d{1,2}[:：]\d{2}|[零一二两三四五六七八九十\d]{1,3}(?:点|时)(?:(?:[零一二两三四五六七八九十\d]{1,3}分)|半|一刻|三刻)?))\s*/;
const WEEK_DAYS: string = '一二三四五六日';

function spokenNumber(value: string): number {
  if (!value) { return 0; }
  if (/^\d+$/.test(value)) { return Number(value); }
  const digits = '零一二三四五六七八九';
  const parts = value.replace(/两/g, '二').split('十');
  if (parts.length === 2) {
    const tens = parts[0] ? digits.indexOf(parts[0]) : 1;
    const ones = parts[1] ? digits.indexOf(parts[1]) : 0;
    return tens < 0 || ones < 0 ? -1 : tens * 10 + ones;
  }
  return parts.length === 1 && parts[0].length === 1 ? digits.indexOf(parts[0]) : -1;
}

function resolveDate(raw: string, today: Date): string | null {
  const day = new Date(today.getFullYear(), today.getMonth(), today.getDate());
  const relative = ['今天', '明天', '后天'].indexOf(raw);
  if (relative >= 0) {
    day.setDate(day.getDate() + relative);
    return dateKey(day);
  }
  if (/^\d{4}-/.test(raw)) { return validBulkDate(raw) ? raw : null; }
  const calendarDate = /^(?:(\d{4})年)?([一二两三四五六七八九十\d]{1,3})月([一二两三四五六七八九十\d]{1,3})[日号]$/.exec(raw);
  if (calendarDate) {
    const year = calendarDate[1] ? Number(calendarDate[1]) : day.getFullYear();
    const suffix = '-' + spokenNumber(calendarDate[2]).toString().padStart(2, '0') + '-' +
      spokenNumber(calendarDate[3]).toString().padStart(2, '0');
    const current = year.toString() + suffix;
    if (!validBulkDate(current)) { return null; }
    const chosen = !calendarDate[1] && current < dateKey(day) ? (year + 1).toString() + suffix : current;
    return validBulkDate(chosen) ? chosen : null;
  }
  const weekday = raw.endsWith('天') ? 6 : WEEK_DAYS.indexOf(raw.slice(-1));
  if (weekday < 0) { return null; }
  const todayIndex = (day.getDay() + 6) % 7;
  const offset = raw.startsWith('下') ? 7 + weekday - todayIndex :
    raw.startsWith('本') || raw.startsWith('这') ? weekday - todayIndex : (weekday - todayIndex + 7) % 7;
  day.setDate(day.getDate() + offset);
  return dateKey(day);
}

function clockNote(raw: string): string {
  const match = /^(凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*([零一二两三四五六七八九十\d]{1,3})(?:[:：](\d{2})|[点时](半|一刻|三刻|[零一二两三四五六七八九十\d]{1,3}分)?)/.exec(raw);
  if (!match) { return '时间：' + raw; }
  let hours = spokenNumber(match[2]);
  const part = match[4] ?? '';
  const minutes = match[3] ? Number(match[3]) : part === '半' ? 30 : part === '一刻' ? 15 :
    part === '三刻' ? 45 : spokenNumber(part.replace(/分$/, ''));
  if (hours < 0 || hours > 23 || minutes < 0 || minutes > 59) { return '时间：' + raw; }
  if (!match[1] && !match[3] && hours > 0 && hours <= 12) { return '时间：' + raw; }
  if ((match[1] === '下午' || match[1] === '傍晚' || match[1] === '晚上') && hours < 12) { hours += 12; }
  if (match[1] === '中午' && hours < 6) { hours += 12; }
  if (match[1] === '凌晨' && hours === 12) { hours = 0; }
  return '时间：' + hours.toString().padStart(2, '0') + ':' + minutes.toString().padStart(2, '0');
}

export function usableReminder(date: string | null, time: string | undefined, now: Date = new Date()): boolean {
  if (!date || !time || !/^\d{2}:\d{2}$/.test(time) || !validBulkDate(date)) { return false; }
  const parts = time.split(':').map((part: string) => Number(part));
  if (parts[0] > 23 || parts[1] > 59) { return false; }
  const day = date.split('-').map((part: string) => Number(part));
  return new Date(day[0], day[1] - 1, day[2], parts[0], parts[1]).getTime() > now.getTime();
}

export function organizeTaskDrafts(transcript: string, today: Date = new Date(),
  defaults?: SmartDraftDefaults): SmartTaskDraft[] {
  const drafts: SmartTaskDraft[] = [];
  for (const clause of transcript.split(CLAUSE_BOUNDARY)) {
    const original = clause.trim().replace(/^[，,、\s]+|[，,、\s]+$/g, '');
    if (!original) { continue; }
    let title = original.replace(/^(?:请帮我|帮我|提醒我|记一下|记得|还要)\s*[，,：:]?\s*/, '');
    const dateMatch = DATE_PREFIX.exec(title);
    const dueDate = dateMatch ? resolveDate(dateMatch[1], today) : null;
    if (dateMatch && dueDate) { title = title.slice(dateMatch[0].length); }
    const clock = CLOCK_PREFIX.exec(title);
    if (clock) { title = title.slice(clock[0].length); }
    title = title.replace(/^(?:请帮我|帮我|提醒我|记得)\s*/, '');
    const note = /[，,\s]*(?:备注|补充说明)[：:]?\s*(.+)$/.exec(title);
    if (note && note.index > 0) { title = title.slice(0, note.index); }
    const flag = /(?:[，,\s]+(?:优先级[：:]?\s*)?|优先级[：:]?\s*)(紧急|重要|普通)$/.exec(title);
    if (flag && flag.index > 0) { title = title.slice(0, flag.index); }
    title = title.replace(/^[，,、\s]+|[，,、\s]+$/g, '');
    if (!title) {
      const previous = drafts[drafts.length - 1];
      if (previous && (dueDate || clock) && (!dueDate || !previous.dueDate)) {
        if (dueDate) { previous.dueDate = dueDate; }
        if (clock) { previous.notes = [previous.notes, clockNote(clock[1].trim())].filter((value: string) => !!value).join('\n'); }
      } else {
        drafts.push({ title: original, dueDate: null, notes: '', priority: drafts.length === 0 ? defaults?.priority ?? 0 : 0 });
      }
      continue;
    }
    const notes: string[] = [];
    if (clock) { notes.push(clockNote(clock[1].trim())); }
    if (note && note.index > 0) { notes.push(note[1].trim()); }
    const priority = flag && flag.index > 0 ? (flag[1] === '紧急' ? 2 : flag[1] === '重要' ? 1 : 0) :
      (drafts.length === 0 ? defaults?.priority ?? 0 : 0);
    drafts.push({ title: title, dueDate: dueDate, notes: notes.join('\n'), priority: priority });
  }
  if (defaults && drafts.length > 0) {
    drafts.forEach((draft: SmartTaskDraft) => { draft.dueDate = draft.dueDate ?? defaults.dueDate; });
    const editorNotes = defaults.notes.trim();
    if (editorNotes && drafts[0].notes !== editorNotes) {
      drafts[0].notes = drafts[0].notes ? editorNotes + '\n' + drafts[0].notes : editorNotes;
    }
  }
  drafts.forEach((draft: SmartTaskDraft) => {
    const identified = /^时间：(\d{2}:\d{2})$/m.exec(draft.notes);
    if (identified && usableReminder(draft.dueDate ?? dateKey(today), identified[1], today)) {
      draft.dueDate = draft.dueDate ?? dateKey(today);
      draft.reminderTime = identified[1];
    }
  });
  return drafts;
}
