/** The answers of the pages opened lately, so a page opens at once while it refreshes. */
export class Recent<V> {
  private readonly items = new Map<string, V>();

  constructor(private readonly limit: number) {}

  get(key: string): V | undefined {
    return this.items.get(key);
  }

  /** Returns the key that was dropped to make room, if one was. */
  set(key: string, value: V): string | undefined {
    this.items.delete(key);
    this.items.set(key, value);
    if (this.items.size <= this.limit) return undefined;
    const oldest = this.items.keys().next().value as string;
    this.items.delete(oldest);
    return oldest;
  }

  /** Rewrites every answer without changing which is the oldest. */
  update(change: (value: V) => V): void {
    for (const [key, value] of this.items) this.items.set(key, change(value));
  }

  clear(): void {
    this.items.clear();
  }
}
