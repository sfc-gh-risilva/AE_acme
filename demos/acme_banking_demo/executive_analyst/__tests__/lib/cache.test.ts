import { beforeEach, describe, expect, it, vi } from 'vitest';
import { cached, clearCache, TTL_MS } from '../../lib/cache';

describe('per-viewer cache', () => {
  beforeEach(() => clearCache());

  it('reuses a result inside the window and loads again after it', async () => {
    let t = 1_000;
    const load = vi.fn(async () => ({ n: 1 }));
    await cached('a|r|x', load, { now: () => t });
    await cached('a|r|x', load, { now: () => (t += TTL_MS - 1) });
    expect(load).toHaveBeenCalledTimes(1);
    await cached('a|r|x', load, { now: () => (t += 2) });
    expect(load).toHaveBeenCalledTimes(2);
  });

  it('never shares a result between two viewers', async () => {
    const ana = vi.fn(async () => 'ana rows');
    const carlos = vi.fn(async () => 'carlos rows');
    expect(await cached('ANA|FR_BRANCH_MANAGER|summary', ana)).toBe('ana rows');
    expect(await cached('CARLOS|FR_BRANCH_MANAGER|summary', carlos)).toBe('carlos rows');
    expect(await cached('ANA|FR_BRANCH_MANAGER|summary', ana)).toBe('ana rows');
    expect(ana).toHaveBeenCalledTimes(1);
    expect(carlos).toHaveBeenCalledTimes(1);
  });

  it('does not keep a result that failed the check', async () => {
    const load = vi.fn(async () => ({ errors: ['blocked'] }));
    const ok = (v: { errors: string[] }) => v.errors.length === 0;
    await cached('a|r|y', load, { ok });
    await cached('a|r|y', load, { ok });
    expect(load).toHaveBeenCalledTimes(2);
  });

  it('shares one load between simultaneous requests', async () => {
    const load = vi.fn(async () => {
      await new Promise((r) => setTimeout(r, 10));
      return 'v';
    });
    const out = await Promise.all([cached('a|r|z', load), cached('a|r|z', load), cached('a|r|z', load)]);
    expect(out).toEqual(['v', 'v', 'v']);
    expect(load).toHaveBeenCalledTimes(1);
  });

  it('bypasses the stored result when asked to refresh', async () => {
    const load = vi.fn(async () => 'v');
    await cached('a|r|w', load);
    await cached('a|r|w', load, { fresh: true });
    expect(load).toHaveBeenCalledTimes(2);
  });
});
