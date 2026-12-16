/** In-memory, task-scoped countdown. The view owns ticks and any completion UI. */
export class FocusTimer {
  private durationMs: number;
  private availableMs: number;
  private deadlineMs: number = 0;
  private phase: string = 'idle';
  private completionPending: boolean = false;

  constructor(durationMs: number = 25 * 60 * 1000) {
    this.durationMs = durationMs;
    this.availableMs = durationMs;
  }

  status(): string {
    return this.phase;
  }

  remainingMs(nowMs: number = Date.now()): number {
    if (this.phase === 'running') {
      return Math.min(this.availableMs, Math.max(0, this.deadlineMs - nowMs));
    }
    return this.availableMs;
  }

  start(nowMs: number = Date.now()): void {
    if (this.phase !== 'idle' && this.phase !== 'paused') {
      return;
    }
    this.deadlineMs = nowMs + this.availableMs;
    this.phase = 'running';
  }

  pause(nowMs: number = Date.now()): void {
    if (this.phase !== 'running') {
      return;
    }
    this.update(nowMs);
    if (this.phase !== 'running') {
      return;
    }
    this.availableMs = this.remainingMs(nowMs);
    this.deadlineMs = 0;
    this.phase = 'paused';
  }

  reset(): void {
    this.availableMs = this.durationMs;
    this.deadlineMs = 0;
    this.phase = 'idle';
    this.completionPending = false;
  }

  /** Returns true once per countdown, even if a late pause already observed its expiry. */
  takeCompletion(nowMs: number = Date.now()): boolean {
    this.update(nowMs);
    if (!this.completionPending) {
      return false;
    }
    this.completionPending = false;
    return true;
  }

  private update(nowMs: number): void {
    if (this.phase === 'running' && nowMs >= this.deadlineMs) {
      this.availableMs = 0;
      this.deadlineMs = 0;
      this.phase = 'finished';
      this.completionPending = true;
    }
  }
}
