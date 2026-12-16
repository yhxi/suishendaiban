export interface FocusSnapshot {
  focus: number;
  rest: number;
  mode: string;
  state: string;
  available: number;
  deadline: number;
}

export class FocusTimer {
  private value: FocusSnapshot = { focus: 25, rest: 5, mode: 'focus', state: 'idle', available: 1500000, deadline: 0 };
  status(): string { return this.value.state; }
  mode(): string { return this.value.mode; }
  focusMinutes(): number { return this.value.focus; }
  restMinutes(): number { return this.value.rest; }
  snapshot(): FocusSnapshot {
    return { focus: this.value.focus, rest: this.value.rest, mode: this.value.mode, state: this.value.state,
      available: this.value.available, deadline: this.value.deadline };
  }
  private duration(): number { return (this.mode() === 'rest' ? this.value.rest : this.value.focus) * 60000; }
  private static minutes(n: number): boolean { return Number.isInteger(n) && n >= 1 && n <= 180; }
  restore(v: FocusSnapshot): boolean {
    if (!FocusTimer.minutes(v.focus) || !FocusTimer.minutes(v.rest) ||
      (v.mode !== 'focus' && v.mode !== 'rest') ||
      (v.state !== 'idle' && v.state !== 'paused' && v.state !== 'running') ||
      !Number.isFinite(v.available) || v.available <= 0 || v.available > (v.mode === 'rest' ? v.rest : v.focus) * 60000 ||
      !Number.isFinite(v.deadline) || (v.state === 'running' ? v.deadline <= 0 : v.deadline !== 0)) { return false; }
    this.value = v;
    return true;
  }
  configure(focus: number, rest: number): boolean {
    if (this.status() !== 'idle' || !FocusTimer.minutes(focus) || !FocusTimer.minutes(rest)) { return false; }
    this.value.focus = focus;
    this.value.rest = rest;
    this.reset();
    return true;
  }
  remainingMs(now: number = Date.now()): number {
    return this.status() === 'running'
      ? Math.min(this.value.available, Math.max(0, this.value.deadline - now)) : this.value.available;
  }
  start(now: number = Date.now()): void {
    if (this.status() === 'running') { return; }
    this.value.deadline = now + this.value.available;
    this.value.state = 'running';
  }
  pause(now: number = Date.now()): void {
    if (this.status() !== 'running' || this.value.deadline <= now) { return; }
    this.value.available = this.remainingMs(now);
    this.value.deadline = 0;
    this.value.state = 'paused';
  }
  reset(): void {
    this.value.state = 'idle';
    this.value.available = this.duration();
    this.value.deadline = 0;
  }
  releaseTask(): void {
    this.value.mode = 'focus';
    this.reset();
  }
  takeCompletion(now: number = Date.now()): boolean {
    if (this.status() !== 'running' || now < this.value.deadline) { return false; }
    this.value.mode = this.mode() === 'focus' ? 'rest' : 'focus';
    this.reset();
    return true;
  }
}
