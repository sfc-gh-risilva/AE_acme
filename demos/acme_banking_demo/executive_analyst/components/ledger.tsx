import { cn } from '@/lib/utils';
import {
  AlertTriangle,
  Building2,
  CircleDollarSign,
  HandCoins,
  Hash,
  Info,
  Landmark,
  Layers,
  Lock,
  MessageSquareWarning,
  Scale,
  ShieldAlert,
  Ticket,
  Timer,
  TrendingDown,
  Trophy,
  Users,
  type LucideIcon,
} from 'lucide-react';
import type React from 'react';

/** A titled card. */
export function Block({
  title,
  note,
  children,
  className,
  delay = 0,
}: {
  title: string;
  note?: string;
  children: React.ReactNode;
  className?: string;
  delay?: number;
}) {
  return (
    <section
      className={cn('animate-rise min-w-0 rounded-xl border bg-card p-5 shadow-sm sm:p-6', className)}
      style={{ animationDelay: `${delay}ms` }}
    >
      <h2 className="text-lg font-semibold leading-snug tracking-tight">{title}</h2>
      {note ? <p className="mt-0.5 mb-4 text-sm text-muted-foreground">{note}</p> : <div className="mb-4" />}
      {children}
    </section>
  );
}

export type Stat = { label: string; value: string; hint?: string; tone?: 'good' | 'bad' };

const ICONS: [RegExp, LucideIcon][] = [
  [/revenue|income/i, CircleDollarSign],
  [/deposit/i, Landmark],
  [/loan to deposit|ratio/i, Scale],
  [/loans?|pipeline|exposure/i, HandCoins],
  [/customer/i, Users],
  [/sla|handling|late|timeliness/i, Timer],
  [/npl|default|churn/i, TrendingDown],
  [/aml|alert|kyc/i, ShieldAlert],
  [/ticket/i, Ticket],
  [/win/i, Trophy],
  [/complaint/i, MessageSquareWarning],
  [/branch/i, Building2],
  [/polic|column/i, Lock],
  [/product|channel/i, Layers],
];

function iconFor(label: string): LucideIcon {
  return ICONS.find(([re]) => re.test(label))?.[1] ?? Hash;
}

/** Figures as tiles, each with a faint watermark icon. */
export function StatStrip({ stats }: { stats: Stat[] }) {
  return (
    <dl className="grid grid-cols-2 gap-3 lg:grid-cols-4">
      {stats.map((s, i) => {
        const Icon = iconFor(s.label);
        return (
          <div
            key={s.label}
            className="animate-rise relative min-w-0 overflow-hidden rounded-xl border bg-card p-4 shadow-sm transition-[transform,box-shadow] duration-200 hover:-translate-y-0.5 hover:shadow-md"
            style={{ animationDelay: `${i * 70}ms` }}
          >
            <Icon className="absolute right-3 top-3 h-9 w-9 text-brand/20 sm:h-12 sm:w-12" aria-hidden strokeWidth={1.25} />
            <dt className="pr-9 text-[11px] sm:pr-12 font-medium uppercase tracking-[0.12em] text-muted-foreground">
              {s.label}
            </dt>
            <dd className="font-display tnum mt-2 text-3xl font-semibold leading-none">{s.value}</dd>
            {s.hint ? (
              <p
                className={cn(
                  'mt-2 text-xs',
                  s.tone === 'good' && 'text-success',
                  s.tone === 'bad' && 'text-destructive',
                  !s.tone && 'text-muted-foreground',
                )}
              >
                {s.hint}
              </p>
            ) : null}
          </div>
        );
      })}
    </dl>
  );
}

export function Notice({
  children,
  tone = 'info',
}: {
  children: React.ReactNode;
  tone?: 'info' | 'warn';
}) {
  const Icon = tone === 'warn' ? AlertTriangle : Info;
  return (
    <p
      role={tone === 'warn' ? 'alert' : undefined}
      className={cn(
        'flex items-start gap-2 border-l-2 py-1.5 pl-3 text-sm',
        tone === 'warn' ? 'border-warning text-warning' : 'border-brand text-muted-foreground',
      )}
    >
      <Icon className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
      <span>{children}</span>
    </p>
  );
}

export function Empty({ children }: { children: React.ReactNode }) {
  return <p className="py-6 text-sm text-muted-foreground">{children}</p>;
}

export function PanelErrors({ errors }: { errors: string[] }) {
  if (errors.length === 0) return null;
  return (
    <div className="space-y-1">
      {[...new Set(errors)].map((e) => (
        <Notice key={e} tone="warn">
          A panel could not load: {e}
        </Notice>
      ))}
    </div>
  );
}

export type BarDatum = { label: string; values: number[] };

/**
 * Horizontal bars with the figure written at the end of each bar. One series is a plain
 * bar; several series sit one under the other for the same label.
 */
export function HBars({
  data,
  series,
  format,
  summary,
}: {
  data: BarDatum[];
  series: string[];
  format: (n: number) => string;
  summary: string;
}) {
  const max = Math.max(1e-9, ...data.flatMap((d) => d.values.filter(Number.isFinite)));
  const colors = ['bg-chart-1', 'bg-chart-2', 'bg-chart-3'];
  return (
    <figure aria-label={summary}>
      {series.length > 1 ? (
        <figcaption className="mb-3 flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
          {series.map((s, i) => (
            <span key={s} className="flex items-center gap-1.5">
              <span className={cn('h-2.5 w-2.5 rounded-sm', colors[i])} aria-hidden />
              {s}
            </span>
          ))}
        </figcaption>
      ) : null}
      <ul className="space-y-3">
        {data.map((d) => (
          <li key={d.label} className="grid grid-cols-[minmax(5rem,11rem)_1fr] items-center gap-3 text-sm">
            <span className="truncate" title={d.label.replace(/_/g, ' ')}>
              {d.label.replace(/_/g, ' ')}
            </span>
            <div className="space-y-1">
              {d.values.map((v, i) => (
                <div key={series[i] ?? i} className="flex items-center gap-2">
                  <div
                    className={cn('animate-grow-x h-3 rounded-sm', colors[i % colors.length])}
                    style={{ width: `${Math.max(0, (v / max) * 100) * 0.7}%`, minWidth: v > 0 ? 2 : 0 }}
                  />
                  <span className="tnum text-xs text-muted-foreground">{format(v)}</span>
                </div>
              ))}
            </div>
          </li>
        ))}
      </ul>
    </figure>
  );
}
