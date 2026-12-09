import { GOLD } from '@/lib/constants';
import type { SnowflakeQuery } from '@/lib/run-as';

export type Row = Record<string, unknown>;
export type Panel = { rows: Row[]; error?: string };

export function num(value: unknown): number {
  if (value === null || value === undefined || value === '') return Number.NaN;
  return Number(value);
}

/** DATE and TIMESTAMP cells arrive as ISO strings or epoch seconds; return a Date or null. */
export function toDate(value: unknown): Date | null {
  if (value instanceof Date) return value;
  if (typeof value === 'number' || (typeof value === 'string' && /^\d+(\.\d+)?$/.test(value))) {
    const n = Number(value);
    return new Date(n > 1e11 ? n : n * 1000);
  }
  if (typeof value === 'string') {
    const d = new Date(value);
    return Number.isNaN(d.getTime()) ? null : d;
  }
  return null;
}

/** Message safe to show: Snowflake's first line only. */
export function shortError(error: unknown): string {
  const text = error instanceof Error ? error.message : String(error);
  return text.split('\n')[0] || 'Query failed';
}

/** Run a viewer query. A policy can block it, so the failure becomes a panel warning, not a crash. */
export async function panel(
  client: SnowflakeQuery,
  sql: string,
  binds: unknown[] = [],
): Promise<Panel> {
  try {
    const { rows } = await client.query<Row>(sql, binds.length ? { binds: binds as never } : undefined);
    return { rows };
  } catch (error) {
    console.error('[panel]', error);
    return { rows: [], error: shortError(error) };
  }
}

export type Scope = { branch: number | null };

/** Query a semantic view for the scope. Metrics in `select` must use AGG(). */
export function sv(
  client: SnowflakeQuery,
  view: string,
  select: string,
  scope: Scope,
  opts: { by?: string; order?: string } = {},
): Promise<Panel> {
  const where = scope.branch === null ? '' : 'WHERE BRANCH_ID = ?';
  let sql = `SELECT ${select} FROM ${GOLD}.${view} ${where}`;
  if (opts.by) sql += ` GROUP BY ${opts.by}`;
  if (opts.order) sql += ` ORDER BY ${opts.order}`;
  return panel(client, sql, scope.branch === null ? [] : [scope.branch]);
}
