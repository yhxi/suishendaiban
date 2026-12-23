// Foreground sync timing only. Manual refresh and durable local changes call
// refresh directly; this gate is exclusively for periodic automatic polling.
export class SyncCadence {
  private lastActivity: number = -1;
  private lastRequest: number = -1;

  noteActivity(now: number): void {
    this.lastActivity = now;
  }

  noteRequest(now: number): void {
    this.lastRequest = now;
  }

  shouldPoll(now: number, pending: boolean, recovering: boolean): boolean {
    if (this.lastRequest < 0 || now < this.lastRequest) { return true; }
    const active = this.lastActivity >= 0 &&
      (now < this.lastActivity || now - this.lastActivity < 60000);
    const interval = active || pending || recovering ? 15000 : 45000;
    return now - this.lastRequest >= interval;
  }
}
