/** Per-viewer result cache. Keys must start with the viewer's user and role (see lib/request.ts). */

export const TTL_MS = 5 * 60_000;
const MAX_ENTRIES = 300;

type Entry = { at: number; value: unknown };
const store = new Map<string, Entry>();
const inflight = new Map<string, Promise<unknown>>();

export type CacheOptions<T> = {
  /** Skip the stored value and load again. */
  fresh?: boolean;
  /** Store the result only when this returns true, so a failed panel is never kept. */
  ok?: (value: T) => boolean;
  ttl?: number;
  now?: () => number;
};

export async function cached<T>(
  key: string,
  load: () => Promise<T>,
  { fresh = false, ok = () => true, ttl = TTL_MS, now = Date.now }: CacheOptions<T> = {},
): Promise<T> {
  if (!fresh) {
    const hit = store.get(key);
    if (hit && now() - hit.at < ttl) return hit.value as T;
    const pending = inflight.get(key);
    if (pending) return pending as Promise<T>;
  }
  const promise: Promise<T> = load()
    .then((value) => {
      if (ok(value)) {
        store.delete(key);
        store.set(key, { at: now(), value });
        while (store.size > MAX_ENTRIES) store.delete(store.keys().next().value as string);
      }
      return value;
    })
    .finally(() => {
      if (inflight.get(key) === promise) inflight.delete(key);
    });
  inflight.set(key, promise);
  return promise;
}

export function clearCache(): void {
  store.clear();
  inflight.clear();
}
