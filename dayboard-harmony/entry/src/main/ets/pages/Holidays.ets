import { util } from '@kit.ArkTS';
import { dateKey, fromDateKey } from './TaskViews';

interface HolidayPeriod {
  name: string;
  start: string;
  end: string;
  workdays: string[];
}

interface HolidayYear {
  year: number;
  holidays: HolidayPeriod[];
}

export interface HolidayDay {
  name: string;
  workday: boolean;
}

export class HolidayCalendar {
  private days: Map<string, HolidayDay> = new Map();
  private years: Set<number> = new Set();

  constructor(raw: Uint8Array) {
    const plans = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(raw)) as HolidayYear[];
    for (const plan of plans) {
      this.years.add(plan.year);
      for (const period of plan.holidays) {
        const date = fromDateKey(period.start);
        for (let key = dateKey(date); key <= period.end; key = dateKey(date)) {
          this.days.set(key, { name: period.name, workday: false });
          date.setDate(date.getDate() + 1);
        }
        for (const workday of period.workdays) {
          this.days.set(workday, { name: period.name, workday: true });
        }
      }
    }
  }

  mark(key: string): string {
    const day = this.days.get(key);
    return day ? day.workday ? '班' : '休' : '';
  }

  describe(key: string): string {
    const day = this.days.get(key);
    return day ? day.name + (day.workday ? ' · 调休上班' : ' · 放假') : '';
  }

  covers(key: string): boolean {
    return this.years.has(Number(key.slice(0, 4)));
  }
}
