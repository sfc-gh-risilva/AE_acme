import { EMPTY, formatCompact, formatNumber, formatPercent } from '@/lib/format';
import { num, toDate } from '@/lib/sv';

export function usd(value: unknown): string {
  const n = num(value);
  if (Number.isNaN(n)) return EMPTY;
  return `${n < 0 ? '-' : ''}$${formatCompact(Math.abs(n))}`;
}

export function pct(value: unknown, digits = 1): string {
  return Number.isNaN(num(value)) ? EMPTY : formatPercent(num(value), digits);
}

export function count(value: unknown): string {
  return Number.isNaN(num(value)) ? EMPTY : formatNumber(num(value), 0);
}

export function change(current: unknown, previous: unknown): number | null {
  const a = num(current);
  const b = num(previous);
  if (Number.isNaN(a) || Number.isNaN(b) || b === 0) return null;
  return a / b - 1;
}

export function signedPct(value: number | null): string {
  return value === null ? EMPTY : `${value >= 0 ? '+' : ''}${(value * 100).toFixed(1)}%`;
}

/** "2026-11" from any date-like cell, in UTC so a bare DATE never shifts a day. */
export function monthKey(value: unknown): string {
  const d = toDate(value);
  return d ? d.toISOString().slice(0, 7) : '';
}

const MONTH = new Intl.DateTimeFormat('en-US', { month: 'short', year: '2-digit', timeZone: 'UTC' });
const MONTH_LONG = new Intl.DateTimeFormat('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' });

export function monthLabel(key: string, long = false): string {
  const d = new Date(`${key}-01T00:00:00Z`);
  return Number.isNaN(d.getTime()) ? key : (long ? MONTH_LONG : MONTH).format(d);
}
