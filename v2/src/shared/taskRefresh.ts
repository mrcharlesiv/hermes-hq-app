// Event-driven, not polling. A burst across several gateways schedules one
// trailing refresh, at most once per 15 seconds. Manual refresh stays explicit.
export class TaskRefresh {
  private next = 0
  private timer?: ReturnType<typeof setTimeout>
  constructor(private refresh: () => void, private now = () => Date.now()) {}
  started() {
    this.next = this.now() + 15_000
    clearTimeout(this.timer)
    this.timer = undefined
  }
  changed() {
    if (this.timer !== undefined) return
    this.timer = setTimeout(() => {
      this.timer = undefined
      this.started()
      this.refresh()
    }, Math.max(0, this.next - this.now()))
  }
  close() { clearTimeout(this.timer); this.timer = undefined }
}
