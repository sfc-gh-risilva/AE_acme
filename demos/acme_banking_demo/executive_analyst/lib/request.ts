import { cached } from '@/lib/cache';
import { loadBranches, loadWho, type Branch, type Who } from '@/lib/loaders';
import { callersRightsActive, type SnowflakeQuery } from '@/lib/run-as';
import { asCaller, snowflake } from '@/lib/snowflake';
import type { Scope } from '@/lib/sv';
import { fixtureClient, fixturesEnabled } from '@/lib/fixtures';
import { cache } from 'react';

/**
 * One caller view per request, shared by every block of the page. Under React's request-scoped
 * cache it never outlives the request, and a missing caller token throws instead of running as
 * the owner.
 */
export const getClient = cache(async (): Promise<SnowflakeQuery> => {
  if (fixturesEnabled()) return fixtureClient();
  return callersRightsActive() ? await asCaller() : snowflake;
});

/** The app's own identity (owner's rights), for the few panels that compare it with the viewer. */
export const getOwner = cache(async (): Promise<SnowflakeQuery> => (fixturesEnabled() ? fixtureClient() : snowflake));

export const getWho = cache(async (): Promise<Who | null> => loadWho(await getClient()));

/** Cache key prefix: results are only ever shared with the same user in the same role. */
function viewerKey(who: Who): string {
  return `${who.user}|${who.role}`;
}

export type LoadOptions<T> = { fresh?: boolean; ok?: (value: T) => boolean };

/** Run a loader for the current viewer, reusing a result kept for up to five minutes. */
export async function viewerCached<T>(
  name: string,
  args: unknown,
  load: (client: SnowflakeQuery) => Promise<T>,
  { fresh = false, ok }: LoadOptions<T> = {},
): Promise<T> {
  const client = await getClient();
  const who = await getWho();
  if (!who) return load(client);
  return cached(`${viewerKey(who)}|${name}|${JSON.stringify(args)}`, () => load(client), { fresh, ok });
}

/** A page result is kept only when every panel loaded. */
export const noErrors = (value: { errors?: string[] }) => !value.errors || value.errors.length === 0;

export const getBranches = cache(async (fresh: boolean): Promise<{ branches: Branch[]; error?: string }> =>
  viewerCached('branches', null, loadBranches, { fresh, ok: (v) => !v.error }),
);

/** The scope for the page: a requested branch the viewer cannot see falls back to all. */
export const getScope = cache(async (requested: number | null, fresh: boolean): Promise<Scope> => {
  if (requested === null) return { branch: null };
  const { branches } = await getBranches(fresh);
  return { branch: branches.some((b) => b.id === requested) ? requested : null };
});
